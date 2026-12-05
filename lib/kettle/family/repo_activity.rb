# frozen_string_literal: true

require "json"
require "open3"
require "kettle/dev/ci_helpers"

module Kettle
  module Family
    # Open pull requests, open issues, and open Dependabot alerts for the GitHub
    # repositories behind a family's members.
    #
    # One GraphQL request carries every repository (aliased, chunked at CHUNK),
    # not one call per repository per kind. Counts need no pagination or
    # payload: `totalCount` / `issueCount` come back directly. Repositories are
    # deduplicated by canonical git root, like CiMonitor, so a monorepo is asked
    # about once and its counts belong to the repository, not to each member.
    #
    # Every count is Integer or nil. nil means "could not be determined" (no
    # `gh`, an auth or scope failure, a repository the token cannot see) and is
    # never conflated with 0: callers render it as `?`.
    #
    # Pull requests are non-draft unless +include_drafts+. Security means open
    # Dependabot alerts (GraphQL `vulnerabilityAlerts`), which needs a token
    # with access to them; repository advisories (GHSA drafts) have no GraphQL
    # surface and are not counted.
    class RepoActivity
      KINDS = %i[prs issues sec].freeze
      CHUNK = 20
      LIST_LIMIT = 100
      # Detail mode follows connection cursors; this caps pages per repository and kind.
      MAX_PAGES = 10
      CONNECTION_FIELDS = {issues: "issues", sec: "vulnerabilityAlerts"}.freeze
      NAME = /\A[A-Za-z0-9_.-]+\z/

      Target = Struct.new(:root, :owner, :repo, :members)

      # @param gh [#call, nil] ->(query) { [data_hash_or_nil, errors_array] }; defaults to `gh api graphql`
      # @param event_handler [#call, nil] receives event hashes (see ReleaseStateEventTape)
      def initialize(config:, members:, kinds: KINDS, detail: false, include_drafts: false, no_bots: false, gh: nil, event_handler: nil, clock: nil, **options)
        @config = config
        @members = Array(members)
        @kinds = KINDS & Array(kinds).map(&:to_sym)
        @detail = detail
        @include_drafts = include_drafts
        @no_bots = no_bots
        @gh = gh || method(:default_gh)
        @event_handler = event_handler
        @clock = clock || -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
      end

      # @return [Hash{String=>Hash{String=>Integer,nil}}] counts keyed by the
      #   first member of each repository; other members of a shared repository
      #   are absent (the repository is reported once).
      def counts
        fetch.each_with_object({}) do |(target, data), memo|
          memo[target.members.first.name] = @kinds.to_h { |kind| [kind.to_s, data.dig(kind.to_s, "count")] }
        end
      end

      # @return [Array<Hash>] one entry per repository:
      #   {"target"=>Target, "prs"=>{"count"=>n,"items"=>[...]}|nil, ...}
      def listings
        fetch.map { |target, data| data.merge("target" => target) }
      end

      def targets
        @targets ||= build_targets
      end

      private

      def fetch
        return {} if targets.empty?

        started = @clock.call
        emit("fetch_start", "status" => "running", "repos" => targets.length, "kinds" => @kinds.map(&:to_s))
        result = targets.each_slice(CHUNK).each_with_object({}) do |chunk, memo|
          chunk_started = @clock.call
          data, errors = safely_query(build_query(chunk))
          paginate(chunk, data) if @detail && data
          chunk.each_with_index { |target, index| memo[target] = parse_target(data, errors, index) }
          emit("fetch_chunk", "status" => data ? "ok" : "failed", "repos" => chunk.length, "elapsed_seconds" => (@clock.call - chunk_started).round(3))
        end
        unknown = result.values.sum { |data| @kinds.count { |kind| data.dig(kind.to_s, "count").nil? } }
        result.each do |target, data|
          emit("repo", "status" => "ok", "member" => target.members.first.name, "repo" => "#{target.owner}/#{target.repo}",
            "counts" => @kinds.to_h { |kind| [kind.to_s, data.dig(kind.to_s, "count")] })
        end
        emit("fetch_complete", "status" => unknown.zero? ? "ok" : "partial", "repos" => targets.length, "unknown" => unknown, "elapsed_seconds" => (@clock.call - started).round(3))
        result
      end

      def emit(action, attributes)
        @event_handler&.call({"type" => "repo_activity", "action" => action, "member" => "family"}.merge(attributes))
      end

      def build_targets
        GitRoots.group(@members).filter_map do |root, group|
          owner, repo = github_owner_repo(root)
          next unless owner && repo && owner.match?(NAME) && repo.match?(NAME)

          Target.new(root, owner, repo, group)
        end
      end

      def github_owner_repo(root)
        out, _err, status = Open3.capture3("git", "remote", "-v", chdir: root)
        return [nil, nil] unless status.success?

        remotes = out.each_line.each_with_object({}) do |line, memo|
          name, url = line.strip.split(/\s+/, 3)
          memo[name] ||= url if name && url && url.include?("github.com")
        end
        name = %w[github gh origin].find { |candidate| remotes.key?(candidate) } || remotes.keys.first
        return [nil, nil] unless name

        Kettle::Dev::CIHelpers.parse_hosted_repo(remotes.fetch(name), "github.com") || [nil, nil]
      rescue SystemCallError
        [nil, nil]
      end

      def safely_query(query)
        @gh.call(query)
      rescue => error
        [nil, [{"message" => "#{error.class}: #{error.message}"}]]
      end

      def build_query(chunk)
        body = chunk.each_with_index.map do |target, index|
          fields = []
          fields << "issues(states: OPEN#{list_args}) { totalCount#{issue_nodes} }" if @kinds.include?(:issues)
          fields << "vulnerabilityAlerts(states: OPEN#{list_args}) { totalCount#{alert_nodes} }" if @kinds.include?(:sec)
          repository = "r#{index}: repository(owner: #{target.owner.to_json}, name: #{target.repo.to_json}) { #{fields.join(" ")} }"
          prs = "p#{index}: search(query: #{pr_search(target).to_json}, type: ISSUE#{search_args}) { issueCount#{pr_nodes} }"
          [(repository unless fields.empty?), (prs if @kinds.include?(:prs))].compact.join("\n  ")
        end.join("\n  ")
        "query {\n  #{body}\n}"
      end

      # Detail mode only: follows each connection's cursor, batching one request
      # per round across every repository still having pages, and appends the
      # nodes. Count-only requests never paginate. A failed page stops that
      # round and keeps what was already fetched (the listing then reports the
      # remainder as not shown).
      def paginate(chunk, data)
        (MAX_PAGES - 1).times do
          pending = pending_pages(chunk, data)
          break if pending.empty?

          page, = safely_query(page_query(pending))
          pending.each_with_index { |(_target, kind, node), index| merge_page(node, page && page["n#{index}"], kind) }
          break unless page
        end
      end

      def pending_pages(chunk, data)
        chunk.each_with_index.flat_map do |target, index|
          @kinds.filter_map do |kind|
            node = connection_node(data, index, kind)
            [target, kind, node] if node.is_a?(Hash) && node.dig("pageInfo", "hasNextPage")
          end
        end
      end

      def connection_node(data, index, kind)
        case kind
        when :prs then data["p#{index}"]
        when :issues then data.dig("r#{index}", "issues")
        when :sec then data.dig("r#{index}", "vulnerabilityAlerts")
        end
      end

      def page_query(pending)
        body = pending.each_with_index.map do |(target, kind, node), index|
          after = ", after: #{node.dig("pageInfo", "endCursor").to_json}"
          repository = "repository(owner: #{target.owner.to_json}, name: #{target.repo.to_json})"
          case kind
          when :prs then "n#{index}: search(query: #{pr_search(target).to_json}, type: ISSUE, first: #{LIST_LIMIT}#{after}) { issueCount#{pr_nodes} }"
          when :issues then "n#{index}: #{repository} { issues(states: OPEN, first: #{LIST_LIMIT}#{after}) { totalCount#{issue_nodes} } }"
          when :sec then "n#{index}: #{repository} { vulnerabilityAlerts(states: OPEN, first: #{LIST_LIMIT}#{after}) { totalCount#{alert_nodes} } }"
          end
        end.join("\n  ")
        "query {\n  #{body}\n}"
      end

      def merge_page(node, page_data, kind)
        fresh = page_data
        fresh = page_data && page_data[CONNECTION_FIELDS.fetch(kind)] unless kind == :prs
        if fresh.is_a?(Hash)
          node["nodes"] = Array(node["nodes"]) + Array(fresh["nodes"])
          node["pageInfo"] = fresh["pageInfo"]
        else
          node["pageInfo"] = {"hasNextPage" => false}
        end
      end

      def pr_search(target)
        "repo:#{target.owner}/#{target.repo} is:pr is:open#{" draft:false" unless @include_drafts} sort:updated-desc"
      end

      def list_args
        @detail ? ", first: #{LIST_LIMIT}" : ""
      end

      def search_args
        @detail ? ", first: #{LIST_LIMIT}" : ""
      end

      def issue_nodes
        return "" unless @detail

        " nodes { number title url updatedAt author { login __typename } } pageInfo { hasNextPage endCursor }"
      end

      def pr_nodes
        return "" unless @detail

        " nodes { ... on PullRequest { number title url isDraft updatedAt author { login __typename } } } pageInfo { hasNextPage endCursor }"
      end

      def alert_nodes
        return "" unless @detail

        " nodes { number createdAt securityAdvisory { ghsaId summary } securityVulnerability { severity package { name } } } pageInfo { hasNextPage endCursor }"
      end

      # A field GitHub could not return (no scope, repository not visible) comes
      # back null alongside an entry in +errors+, so a missing count is the
      # "unknown" signal; the error text itself adds nothing per cell.
      def parse_target(data, _errors, index)
        repo = data && data["r#{index}"]
        search = data && data["p#{index}"]
        found = {
          prs: kind_data(search, "issueCount", :pr),
          issues: kind_data(repo && repo["issues"], "totalCount", :issue),
          sec: kind_data(repo && repo["vulnerabilityAlerts"], "totalCount", :alert)
        }
        @kinds.to_h { |kind| [kind.to_s, found[kind] || {"count" => nil, "items" => []}] }
      end

      def kind_data(node, count_key, type)
        return nil unless node.is_a?(Hash) && node[count_key].is_a?(Integer)

        items = Array(node["nodes"]).compact.map { |item| normalize(item, type) }
        bots = (@no_bots && type != :alert) ? items.select { |item| item["bot"] } : []
        {"count" => node[count_key], "items" => items - bots, "bots_hidden" => bots.length}
      end

      def normalize(item, type)
        return item.merge("severity" => item.dig("securityVulnerability", "severity"), "package" => item.dig("securityVulnerability", "package", "name"), "summary" => item.dig("securityAdvisory", "summary")) if type == :alert

        author = item["author"] || {}
        item.merge("author" => author["login"], "bot" => author["__typename"] == "Bot")
      end

      # [data, errors]. `gh api graphql` prints the JSON body even when the
      # response carries errors (and exits non-zero), so the body is parsed
      # regardless of status; unparseable output means the whole chunk is unknown.
      def default_gh(query)
        out, err, _status = Open3.capture3("gh", "api", "graphql", "--hostname", "github.com", "-f", "query=#{query}")
        body = JSON.parse(out)
        [body["data"], Array(body["errors"])]
      rescue JSON::ParserError
        [nil, [{"message" => err.to_s.strip.empty? ? "gh api graphql returned no JSON" : err.to_s.strip}]]
      rescue Errno::ENOENT
        [nil, [{"message" => "gh executable not found"}]]
      end
    end
  end
end
