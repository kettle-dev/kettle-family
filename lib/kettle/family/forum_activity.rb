# frozen_string_literal: true

require "json"
require "net/http"
require "openssl"
require "uri"
require "yaml"

module Kettle
  module Family
    # Open topics on the Ruby Users Forum (a public Discourse) for the tags the
    # family's projects are linked to.
    #
    # A member's tag comes from its own `.structuredmerge/kettle-jem.yml`:
    # `rubyforum.project_tag` when present, else `rubyforum.family_tag` (which
    # templating writes into every project from KJ_RUBYFORUM_FAMILY_TAG in the
    # family mise config). The family root's own kettle-jem.yml is the last
    # fallback. The environment variable itself is deliberately not read here:
    # a developer shell that exports it would turn every spec and every member
    # into a live forum request. This mirrors how kettle-jem writes the
    # README's `https://www.rubyforum.org/tag/<tag>` link.
    #
    # Members are deduplicated by tag: a family tag shared by sixteen gems is
    # one request, and its count is reported once, on the first member.
    #
    # "Open" is Discourse's own notion: the topic is neither closed (including
    # the automatic close after a period without replies) nor archived. The
    # `/filter.json` endpoint applies `status:open` server side, so only open
    # topics are paged; no API key or login is needed.
    #
    # Counts are Integer or nil (could not be determined: network error, rate
    # limit, unexpected response), never conflated with 0.
    class ForumActivity
      BASE_URL = "https://www.rubyforum.org"
      PER_PAGE = 30
      MAX_PAGES = 20
      TAG = /\A[A-Za-z0-9_-]+\z/
      CONFIG_PATH = File.join(".structuredmerge", "kettle-jem.yml")

      Target = Struct.new(:tag, :members)

      # @param http_get [#call, nil] ->(url) { [status_integer, body_string] }
      # @param event_handler [#call, nil] receives event hashes
      # @param verify_tags [Boolean] when a tag has no open topics, make one more
      #   request to tell "no open topics" from "the tag does not exist"
      def initialize(config:, members:, http_get: nil, event_handler: nil, clock: nil, debug: false, verify_tags: false, **options)
        @config = config
        @members = Array(members)
        @http_get = http_get || method(:default_get)
        @event_handler = event_handler
        @clock = clock || -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
        @debug = debug
        @verify_tags = verify_tags
      end

      # @return [Hash{String=>Hash{String=>Integer,nil}}] {"rf" => count} keyed
      #   by the first member of each tag.
      def counts
        fetch.each_with_object({}) do |(target, data), memo|
          memo[target.members.first.name] = {"rf" => data["count"]}
        end
      end

      # @return [Array<Hash>] {"target"=>Target, "count"=>n|nil, "items"=>[...]}
      def listings
        fetch.map { |target, data| data.merge("target" => target) }
      end

      def targets
        @targets ||= build_targets
      end

      # Tag for one member, or nil when nothing configures one.
      def tag_for(member)
        project_tag, family_tag = rubyforum_tags(File.join(member.root, CONFIG_PATH))
        root_family_tag = rubyforum_tags(File.join(@config.root, CONFIG_PATH)).last
        [project_tag, family_tag, root_family_tag].map { |tag| tag.to_s.strip }.find { |tag| !tag.empty? }
      end

      private

      def fetch
        @fetched ||= fetch_all
      end

      def fetch_all
        return {} if targets.empty?

        started = @clock.call
        emit("fetch_start", "status" => "running", "tags" => targets.map(&:tag))
        result = targets.to_h do |target|
          tag_started = @clock.call
          data = fetch_tag(target.tag)
          # The filter endpoint answers 200 with no topics for a tag that does
          # not exist, indistinguishable from a real tag with nothing open. The
          # forum owner creates tags up front, so a missing one is a typo or an
          # uncreated tag. Telling them apart costs a request per empty tag, so
          # it is opt-in (verify_tags): `rf` asks, the `state` column does not.
          data["tag_exists"] = tag_exists?(target.tag) if @verify_tags && data["count"] == 0
          emit("tag", "status" => data["count"].nil? ? "failed" : "ok", "member" => target.members.first.name, "tag" => target.tag,
            "count" => data["count"], "tag_exists" => data["tag_exists"], "elapsed_seconds" => (@clock.call - tag_started).round(3))
          [target, data]
        end
        unknown = result.values.count { |data| data["count"].nil? }
        emit("fetch_complete", "status" => unknown.zero? ? "ok" : "partial", "tags" => targets.length, "unknown" => unknown, "elapsed_seconds" => (@clock.call - started).round(3))
        result
      end

      def emit(action, attributes)
        @event_handler&.call({"type" => "forum_activity", "action" => action, "member" => "family"}.merge(attributes))
      end

      def build_targets
        grouped = @members.each_with_object({}) do |member, memo|
          tag = tag_for(member)
          (memo[tag] ||= []) << member if tag&.match?(TAG)
        end
        grouped.map { |tag, members| Target.new(tag, members) }
      end

      def rubyforum_tags(path)
        return [nil, nil] unless File.file?(path)

        section = (YAML.safe_load(File.read(path), aliases: true) || {})["rubyforum"]
        section.is_a?(Hash) ? [section["project_tag"], section["family_tag"]] : [nil, nil]
      rescue Psych::Exception, SystemCallError
        [nil, nil]
      end

      # All open topics for +tag+, paged. A failed page makes the whole count
      # unknown: a partial count would read as a real (too low) number.
      def fetch_tag(tag)
        items = []
        MAX_PAGES.times do |page|
          topics = fetch_page(tag, page)
          return {"count" => nil, "items" => []} if topics.nil?

          items.concat(topics.map { |topic| normalize(topic) })
          return {"count" => items.length, "items" => items} if topics.length < PER_PAGE
        end
        # Page cap reached: report what was counted as a floor, flagged.
        {"count" => items.length, "items" => items, "truncated" => true}
      end

      # true / false / nil (could not tell: only a definite 404 means missing).
      def tag_exists?(tag)
        status, = @http_get.call("#{BASE_URL}/tag/#{tag}.json")
        return true if status == 200
        return false if status == 404

        nil
      rescue SystemCallError, Timeout::Error, SocketError, OpenSSL::SSL::SSLError
        nil
      end

      def fetch_page(tag, page)
        query = URI.encode_www_form(q: "tag:#{tag} status:open", page: page)
        status, body = @http_get.call("#{BASE_URL}/filter.json?#{query}")
        return nil unless status == 200

        topics = JSON.parse(body).dig("topic_list", "topics")
        topics.is_a?(Array) ? topics : nil
      rescue JSON::ParserError, SystemCallError, Timeout::Error, SocketError, OpenSSL::SSL::SSLError => error
        warn("forum_activity: #{tag}: #{error.class}: #{error.message}") if @debug
        nil
      end

      def normalize(topic)
        {
          "id" => topic["id"],
          "title" => topic["title"],
          "url" => "#{BASE_URL}/t/#{topic["slug"]}/#{topic["id"]}",
          "posts_count" => topic["posts_count"],
          "reply_count" => topic["reply_count"],
          "last_posted_at" => topic["last_posted_at"]
        }
      end

      def default_get(url)
        uri = URI(url)
        request = Net::HTTP::Get.new(uri, "Accept" => "application/json", "User-Agent" => "kettle-family")
        response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 10, read_timeout: 20) { |http| http.request(request) }
        [response.code.to_i, response.body.to_s]
      end
    end
  end
end
