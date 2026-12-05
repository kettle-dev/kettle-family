# frozen_string_literal: true

require "tmpdir"
require "fileutils"

RSpec.describe Kettle::Family::RepoActivity do
  let(:config) { instance_double(Kettle::Family::Config, family_name: "fam", root: "/repo") }
  let(:tmp) { Dir.mktmpdir }

  after { FileUtils.remove_entry(tmp) }

  def repo(name, remote: "https://github.com/acme/#{name}.git")
    dir = File.join(tmp, name)
    FileUtils.mkdir_p(dir)
    system("git", "init", "-q", dir)
    system("git", "-C", dir, "remote", "add", "origin", remote) if remote
    dir
  end

  def member(name, root)
    Kettle::Family::Member.new(name: name, root: root, gemspec_path: nil, version_file: nil, version: nil, dependencies: [])
  end

  def gh_returning(data, errors = [])
    queries = []
    callable = lambda do |query|
      queries << query
      [data, errors]
    end
    [callable, queries]
  end

  it "asks once for every repository and returns counts keyed by the first member" do
    alpha = member("alpha", repo("alpha"))
    beta = member("beta", repo("beta"))
    gh, queries = gh_returning(
      "r0" => {"issues" => {"totalCount" => 2}, "vulnerabilityAlerts" => {"totalCount" => 0}}, "p0" => {"issueCount" => 5},
      "r1" => {"issues" => {"totalCount" => 0}, "vulnerabilityAlerts" => {"totalCount" => 1}}, "p1" => {"issueCount" => 0}
    )

    counts = described_class.new(config: config, members: [alpha, beta], gh: gh).counts

    expect(queries.length).to eq(1)
    expect(queries.first).to include('owner: "acme", name: "alpha"', "draft:false")
    expect(counts).to eq(
      "alpha" => {"prs" => 5, "issues" => 2, "sec" => 0},
      "beta" => {"prs" => 0, "issues" => 0, "sec" => 1}
    )
  end

  it "reports a shared repository once, on its first member" do
    root = repo("mono")
    one = member("one", root)
    two = member("two", root)
    gh, queries = gh_returning("r0" => {"issues" => {"totalCount" => 1}, "vulnerabilityAlerts" => {"totalCount" => 0}}, "p0" => {"issueCount" => 1})

    counts = described_class.new(config: config, members: [one, two], gh: gh).counts

    expect(queries.length).to eq(1)
    expect(counts.keys).to eq(["one"])
  end

  it "reports a field GitHub could not return as nil, never 0" do
    alpha = member("alpha", repo("alpha"))
    gh, = gh_returning(
      {"r0" => {"issues" => {"totalCount" => 4}, "vulnerabilityAlerts" => nil}, "p0" => {"issueCount" => 0}},
      [{"path" => %w[r0 vulnerabilityAlerts], "message" => "Resource not accessible"}]
    )

    expect(described_class.new(config: config, members: [alpha], gh: gh).counts).to eq("alpha" => {"prs" => 0, "issues" => 4, "sec" => nil})
  end

  it "reports every count as nil when the whole query fails" do
    alpha = member("alpha", repo("alpha"))
    gh = ->(_query) { raise "boom" }

    expect(described_class.new(config: config, members: [alpha], gh: gh).counts).to eq("alpha" => {"prs" => nil, "issues" => nil, "sec" => nil})
  end

  it "skips repositories without a GitHub remote and makes no request" do
    alpha = member("alpha", repo("alpha", remote: "https://gitlab.com/acme/alpha.git"))
    gh = ->(_query) { raise "must not be called" }

    expect(described_class.new(config: config, members: [alpha], gh: gh).counts).to eq({})
  end

  it "only asks for the requested kinds" do
    alpha = member("alpha", repo("alpha"))
    gh, queries = gh_returning("p0" => {"issueCount" => 2})

    counts = described_class.new(config: config, members: [alpha], kinds: [:prs], gh: gh).counts

    expect(queries.first).not_to include("vulnerabilityAlerts")
    expect(queries.first).not_to include("issues(")
    expect(counts).to eq("alpha" => {"prs" => 2})
  end

  it "includes drafts and item detail when asked, and drops bot items on request" do
    alpha = member("alpha", repo("alpha"))
    nodes = [
      {"number" => 1, "title" => "human", "url" => "u1", "isDraft" => true, "author" => {"login" => "me", "__typename" => "User"}},
      {"number" => 2, "title" => "bump", "url" => "u2", "isDraft" => false, "author" => {"login" => "dependabot", "__typename" => "Bot"}}
    ]
    gh, queries = gh_returning("p0" => {"issueCount" => 2, "nodes" => nodes})

    listing = described_class.new(config: config, members: [alpha], kinds: [:prs], detail: true, include_drafts: true, no_bots: true, gh: gh).listings.first

    expect(queries.first).not_to include("draft:false")
    expect(queries.first).to include("first: 100")
    expect(listing.fetch("prs").fetch("items").map { |item| item["number"] }).to eq([1])
    expect(listing.fetch("prs").fetch("bots_hidden")).to eq(1)
  end

  it "emits start, per-repository and completion events" do
    alpha = member("alpha", repo("alpha"))
    gh, = gh_returning("r0" => {"issues" => {"totalCount" => 0}, "vulnerabilityAlerts" => {"totalCount" => 0}}, "p0" => {"issueCount" => 0})
    events = []

    described_class.new(config: config, members: [alpha], gh: gh, event_handler: events.method(:push)).counts

    expect(events.map { |event| event["action"] }).to eq(%w[fetch_start fetch_chunk repo fetch_complete])
    expect(events.map { |event| event["type"] }.uniq).to eq(["repo_activity"])
    expect(events.last).to include("status" => "ok", "unknown" => 0)
  end

  it "follows cursors in detail mode, aggregating every page, and never in count mode" do
    alpha = member("alpha", repo("alpha"))
    node = ->(number) { {"number" => number, "title" => "t#{number}", "url" => "u", "author" => {"login" => "me", "__typename" => "User"}} }
    queries = []
    gh = lambda do |query|
      queries << query
      if query.include?("after:")
        [{"n0" => {"issues" => {"totalCount" => 3, "nodes" => [node.call(3)], "pageInfo" => {"hasNextPage" => false, "endCursor" => "c2"}}}}, []]
      else
        [{"r0" => {"issues" => {"totalCount" => 3, "nodes" => [node.call(1), node.call(2)], "pageInfo" => {"hasNextPage" => true, "endCursor" => "c1"}}}}, []]
      end
    end

    listing = described_class.new(config: config, members: [alpha], kinds: [:issues], detail: true, gh: gh).listings.first

    expect(listing.fetch("issues").fetch("items").map { |item| item["number"] }).to eq([1, 2, 3])
    expect(queries.length).to eq(2)
    expect(queries.last).to include('after: "c1"')

    count_queries = []
    counter = lambda do |query|
      count_queries << query
      [{"r0" => {"issues" => {"totalCount" => 3}}}, []]
    end
    described_class.new(config: config, members: [alpha], kinds: [:issues], gh: counter).counts
    expect(count_queries.length).to eq(1)
    expect(count_queries.first).not_to include("pageInfo")
  end

  it "pins gh to github.com so GH_HOST cannot redirect the query" do
    alpha = member("alpha", repo("alpha"))
    allow(Open3).to receive(:capture3).and_call_original
    allow(Open3).to receive(:capture3).with("gh", "api", "graphql", "--hostname", "github.com", "-f", anything).and_return(["{\"data\":{}}", "", nil])

    described_class.new(config: config, members: [alpha]).counts

    expect(Open3).to have_received(:capture3).with("gh", "api", "graphql", "--hostname", "github.com", "-f", anything)
  end
end
