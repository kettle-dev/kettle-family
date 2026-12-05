# frozen_string_literal: true

require "tmpdir"
require "fileutils"
require "json"

RSpec.describe Kettle::Family::ForumActivity do
  let(:tmp) { Dir.mktmpdir }
  let(:config) { instance_double(Kettle::Family::Config, root: File.join(tmp, "family")) }

  after { FileUtils.remove_entry(tmp) }

  def member(name, project_tag: nil, family_tag: nil)
    root = File.join(tmp, name)
    FileUtils.mkdir_p(File.join(root, ".structuredmerge"))
    rubyforum = {"project_tag" => project_tag, "family_tag" => family_tag}.compact
    File.write(File.join(root, ".structuredmerge", "kettle-jem.yml"), {"rubyforum" => rubyforum}.to_yaml) unless rubyforum.empty?
    Kettle::Family::Member.new(name: name, root: root, gemspec_path: nil, version_file: nil, version: nil, dependencies: [])
  end

  def topics(count, offset: 0)
    Array.new(count) { |index| {"id" => offset + index, "title" => "t#{offset + index}", "slug" => "t-#{offset + index}", "posts_count" => 2, "reply_count" => 1, "last_posted_at" => "2026-12-01T00:00:00Z"} }
  end

  def http_with(pages_by_tag)
    urls = []
    callable = lambda do |url|
      urls << url
      query = URI.decode_www_form(URI(url).query).to_h
      tag = query.fetch("q")[/tag:(\S+)/, 1]
      pages = pages_by_tag.fetch(tag)
      page = pages[query.fetch("page").to_i]
      page.nil? ? [200, {"topic_list" => {"topics" => []}}.to_json] : [200, {"topic_list" => {"topics" => page}}.to_json]
    end
    [callable, urls]
  end

  it "prefers the project tag, falls back to the family tag, and reports a shared tag once on its first member" do
    a = member("a", project_tag: "a-gem", family_tag: "fam")
    b = member("b", family_tag: "fam")
    c = member("c", family_tag: "fam")
    http, urls = http_with("a-gem" => [topics(2)], "fam" => [topics(5)])

    counts = described_class.new(config: config, members: [a, b, c], http_get: http).counts

    expect(counts).to eq("a" => {"rf" => 2}, "b" => {"rf" => 5})
    expect(urls.length).to eq(2)
    expect(urls.first).to include("filter.json", "status%3Aopen")
  end

  it "pages until a short page and counts every open topic" do
    a = member("a", family_tag: "fam")
    http, urls = http_with("fam" => [topics(30), topics(30, offset: 30), topics(4, offset: 60)])

    expect(described_class.new(config: config, members: [a], http_get: http).counts).to eq("a" => {"rf" => 64})
    expect(urls.length).to eq(3)
  end

  it "reports nil, never 0, when a request fails" do
    a = member("a", family_tag: "fam")

    failing = described_class.new(config: config, members: [a], http_get: ->(_url) { [429, ""] })
    broken = described_class.new(config: config, members: [a], http_get: ->(_url) { [200, "not json"] })

    expect(failing.counts).to eq("a" => {"rf" => nil})
    expect(broken.counts).to eq("a" => {"rf" => nil})
  end

  it "skips members with no tag or an unsafe tag and makes no request" do
    untagged = member("untagged")
    unsafe = member("unsafe", family_tag: "x y&z")

    expect(described_class.new(config: config, members: [untagged, unsafe], http_get: ->(_url) { raise "must not be called" }).counts).to eq({})
  end

  it "falls back to the family root's kettle-jem.yml" do
    FileUtils.mkdir_p(File.join(tmp, "family", ".structuredmerge"))
    File.write(File.join(tmp, "family", ".structuredmerge", "kettle-jem.yml"), {"rubyforum" => {"family_tag" => "rootfam"}}.to_yaml)
    a = member("a")
    http, = http_with("rootfam" => [topics(1)])

    expect(described_class.new(config: config, members: [a], http_get: http).counts).to eq("a" => {"rf" => 1})
  end

  it "flags a tag the forum does not have, only when the count is 0" do
    a = member("a", project_tag: "typo", family_tag: "fam")
    b = member("b", family_tag: "real")
    urls = []
    http = lambda do |url|
      urls << url
      next [404, ""] if url.include?("/tag/typo.json")
      next [200, "{}"] if url.include?("/tag/real.json")

      [200, {"topic_list" => {"topics" => []}}.to_json]
    end
    events = []

    listings = described_class.new(config: config, members: [a, b], http_get: http, verify_tags: true, event_handler: events.method(:push)).listings

    expect(listings.map { |listing| [listing["target"].tag, listing["count"], listing["tag_exists"]] }).to eq([["typo", 0, false], ["real", 0, true]])
    expect(events.select { |event| event["action"] == "tag" }.map { |event| event["tag_exists"] }).to eq([false, true])
  end

  it "does not check tag existence unless asked (the state column stays at one request per tag)" do
    a = member("a", family_tag: "fam")
    http, urls = http_with("fam" => [[]])

    listing = described_class.new(config: config, members: [a], http_get: http).listings.first

    expect(urls.grep(%r{/tag/})).to be_empty
    expect(listing).not_to have_key("tag_exists")
  end

  it "does not check tag existence when topics are open, even if asked" do
    a = member("a", family_tag: "fam")
    http, urls = http_with("fam" => [topics(1)])

    described_class.new(config: config, members: [a], http_get: http, verify_tags: true).counts

    expect(urls.grep(%r{/tag/})).to be_empty
  end

  it "returns topic items with urls for the listing and emits events" do
    a = member("a", family_tag: "fam")
    http, = http_with("fam" => [topics(1)])
    events = []

    listing = described_class.new(config: config, members: [a], http_get: http, event_handler: events.method(:push)).listings.first

    expect(listing.fetch("items").first).to include("url" => "https://www.rubyforum.org/t/t-0/0")
    expect(events.map { |event| event["action"] }).to eq(%w[fetch_start tag fetch_complete])
    expect(events.map { |event| event["type"] }.uniq).to eq(["forum_activity"])
  end
end
