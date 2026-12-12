# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "tmpdir"

RSpec.describe Kettle::Family::MergedBranchCheck do
  around do |example|
    Dir.mktmpdir("kettle-family-merged-branch-spec") do |dir|
      @tmpdir = dir
      example.run
    end
  end

  before do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), "family:\n  name: merged-spec\n")
    # No network: `gh` reports nothing unless a spec says otherwise.
    allow(Open3).to receive(:capture3).and_call_original
    allow(Open3).to receive(:capture3).with("gh", any_args).and_return(["", "gh unavailable", failed_status])
  end

  describe ".gated?" do
    it "gates sync and member-mutating commands, not release or read-only commands" do
      %w[up pull push sync bump bup template gha-sha-pins].each { |command| expect(described_class.gated?(command)).to be(true) }
      %w[release check test lint state].each { |command| expect(described_class.gated?(command)).to be(false) }
    end
  end

  it "does nothing on the default branch" do
    alpha = member("alpha", root: clone_repo("alpha"))

    expect(check(alpha)).to be_empty
  end

  it "does nothing on a configured release lane" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), "family:\n  name: merged-spec\nrelease:\n  member_target_branches:\n    alpha:\n      - 1-4-stable\n")
    root = clone_repo("alpha")
    git(root, "switch", "-c", "1-4-stable")

    expect(check(member("alpha", root: root))).to be_empty
  end

  it "returns home from a branch merged with a merge commit and deletes it" do
    root = clone_repo("alpha")
    publish_feature(root, "feat/done")
    merge_upstream(root, "feat/done", squash: false)

    results = check(member("alpha", root: root))

    expect(results.map(&:ok?)).to eq([true])
    expect(results.first.stdout).to include("feat/done was merged", "switched to main", "deleted feat/done")
    expect(current_branch(root)).to eq("main")
    expect(branch_exists?(root, "feat/done")).to be(false)
  end

  it "returns home from a squash-merged branch confirmed by a merged GitHub PR" do
    root = clone_repo("alpha")
    publish_feature(root, "feat/squashed")
    head = capture(root, "rev-parse", "HEAD")
    merge_upstream(root, "feat/squashed", squash: true)
    allow(Open3).to receive(:capture3).with("gh", "pr", "list", "--head", "feat/squashed", "--state", "merged", "--json", "number,headRefOid", chdir: root)
      .and_return([JSON.dump([{"number" => 7, "headRefOid" => head}]), "", ok_status])

    results = check(member("alpha", root: root))

    expect(results.first).to be_ok
    expect(results.first.stdout).to include("squash-merged in PR #7")
    expect(current_branch(root)).to eq("main")
    expect(branch_exists?(root, "feat/squashed")).to be(false)
  end

  it "keeps a squash-merged branch that gained local commits after the merge" do
    root = clone_repo("alpha")
    publish_feature(root, "feat/squashed")
    head = capture(root, "rev-parse", "HEAD")
    merge_upstream(root, "feat/squashed", squash: true)
    commit(root, "after.txt")
    allow(Open3).to receive(:capture3).with("gh", "pr", "list", "--head", "feat/squashed", "--state", "merged", "--json", "number,headRefOid", chdir: root)
      .and_return([JSON.dump([{"number" => 7, "headRefOid" => head}]), "", ok_status])

    results = check(member("alpha", root: root))

    expect(results.first).not_to be_ok
    expect(results.first.stderr).to include("upstream origin/feat/squashed is gone")
    expect(results.first.reason).to eq("member is on an unmerged feature branch")
    expect(branch_exists?(root, "feat/squashed")).to be(true)
  end

  it "carries uncommitted changes home from a merged branch, as up does across a pull" do
    root = clone_repo("alpha")
    publish_feature(root, "feat/done")
    merge_upstream(root, "feat/done", squash: false)
    File.write(File.join(root, "README.md"), "edited\n")
    File.write(File.join(root, "scratch.txt"), "untracked\n")

    results = check(member("alpha", root: root))

    expect(results.first).to be_ok
    expect(results.first.reason).to be_nil
    expect(results.first.stdout).to include("switched to main", "deleted feat/done", "carried uncommitted changes")
    expect(current_branch(root)).to eq("main")
    expect(File.read(File.join(root, "README.md"))).to eq("edited\n")
    expect(File.read(File.join(root, "scratch.txt"))).to eq("untracked\n")
    expect(capture(root, "stash", "list")).to be_empty
  end

  it "keeps and names the stash when carried changes conflict with the default branch" do
    root = clone_repo("alpha")
    publish_feature(root, "feat/done")
    merge_upstream(root, "feat/done", squash: false)
    advance_upstream_readme(root, "upstream\n")
    git(root, "fetch", "--quiet", "origin", "main:main")
    File.write(File.join(root, "README.md"), "local\n")

    results = check(member("alpha", root: root))

    expect(results.first).not_to be_ok
    expect(results.first.reason).to eq("could not return a merged feature branch to the default branch")
    stash = capture(root, "stash", "list", "--format=%H")
    expect(stash).not_to be_empty
    expect(results.first.stderr).to include("kept in stash #{stash}", "stash apply --index #{stash}")
  end

  it "leaves an unmerged branch with a live upstream alone" do
    root = clone_repo("alpha")
    publish_feature(root, "feat/wip")

    expect(check(member("alpha", root: root))).to be_empty
    expect(current_branch(root)).to eq("feat/wip")
  end

  it "blocks, but never deletes, an unmerged branch whose upstream is gone" do
    root = clone_repo("alpha")
    publish_feature(root, "feat/abandoned")
    git(root, "push", "--quiet", "origin", "--delete", "feat/abandoned")

    results = check(member("alpha", root: root))

    expect(results.first).not_to be_ok
    expect(results.first.stderr).to include("upstream origin/feat/abandoned is gone")
    expect(branch_exists?(root, "feat/abandoned")).to be(true)
  end

  it "blocks, but never deletes, a fresh branch that was never pushed" do
    root = clone_repo("alpha")
    git(root, "switch", "-c", "feat/new")

    results = check(member("alpha", root: root))

    expect(results.first).not_to be_ok
    expect(results.first.stderr).to include("never pushed", "push -u origin feat/new")
    expect(current_branch(root)).to eq("feat/new")
  end

  it "checks a monorepo once and reports each member" do
    root = clone_repo("mono")
    FileUtils.mkdir_p(File.join(root, "gems", "a"))
    FileUtils.mkdir_p(File.join(root, "gems", "b"))
    publish_feature(root, "feat/done")
    merge_upstream(root, "feat/done", squash: false)

    results = check(member("a", root: File.join(root, "gems", "a")), member("b", root: File.join(root, "gems", "b")))

    expect(results.map(&:member_name)).to eq(%w[a b])
    expect(results).to all(be_ok)
  end

  def check(*members)
    described_class.call(config: Kettle::Family::Config.load(root: @tmpdir), members: members)
  end

  def member(name, root:)
    Kettle::Family::Member.new(name: name, root: root, gemspec_path: nil, version_file: nil, version: "1.0.0", dependencies: [])
  end

  # A bare origin seeded with main, and a clone of it (origin/HEAD -> main).
  def clone_repo(name)
    origin = File.join(@tmpdir, "#{name}.git")
    seed = File.join(@tmpdir, "#{name}-seed")
    root = File.join(@tmpdir, name)
    sh("git", "init", "--quiet", "--bare", "--initial-branch=main", origin)
    sh("git", "init", "--quiet", "--initial-branch=main", seed)
    configure(seed)
    commit(seed, "README.md")
    git(seed, "remote", "add", "origin", origin)
    git(seed, "push", "--quiet", "origin", "main")
    sh("git", "clone", "--quiet", origin, root)
    configure(root)
    root
  end

  # Two commits, so a squash merge is not patch-equivalent to either one.
  def publish_feature(root, branch)
    git(root, "switch", "-c", branch)
    commit(root, "#{branch.tr("/", "-")}.txt")
    commit(root, "#{branch.tr("/", "-")}-2.txt")
    git(root, "push", "--quiet", "-u", "origin", branch)
  end

  # Merge +branch+ into origin/main from a scratch clone, then delete the
  # remote branch (as GitHub does after merging a PR).
  def merge_upstream(root, branch, squash:)
    scratch = File.join(@tmpdir, "scratch-#{rand(1_000_000)}")
    sh("git", "clone", "--quiet", git_url(root), scratch)
    configure(scratch)
    git(scratch, "fetch", "--quiet", "origin", branch)
    if squash
      git(scratch, "merge", "--squash", "origin/#{branch}")
      git(scratch, "commit", "--quiet", "-m", "squash #{branch}")
    else
      git(scratch, "merge", "--quiet", "--no-ff", "-m", "merge #{branch}", "origin/#{branch}")
    end
    git(scratch, "push", "--quiet", "origin", "main")
    git(scratch, "push", "--quiet", "origin", "--delete", branch)
  end

  def advance_upstream_readme(root, content)
    scratch = File.join(@tmpdir, "scratch-#{rand(1_000_000)}")
    sh("git", "clone", "--quiet", git_url(root), scratch)
    configure(scratch)
    File.write(File.join(scratch, "README.md"), content)
    git(scratch, "commit", "--quiet", "-am", "upstream readme")
    git(scratch, "push", "--quiet", "origin", "main")
  end

  def git_url(root)
    capture(root, "remote", "get-url", "origin")
  end

  def configure(root)
    git(root, "config", "user.email", "spec@example.test")
    git(root, "config", "user.name", "Spec")
    git(root, "config", "commit.gpgsign", "false")
  end

  def commit(root, file)
    File.write(File.join(root, file), "#{file}\n")
    git(root, "add", file)
    git(root, "commit", "--quiet", "-m", "add #{file}")
  end

  def current_branch(root)
    capture(root, "branch", "--show-current")
  end

  def branch_exists?(root, branch)
    system("git", "-C", root, "rev-parse", "--verify", "--quiet", "refs/heads/#{branch}", out: File::NULL, err: File::NULL)
  end

  def git(root, *args)
    sh("git", "-C", root, *args)
  end

  def sh(*args)
    system(*args, out: File::NULL, err: File::NULL) || raise("#{args.join(" ")} failed")
  end

  def capture(root, *args)
    out, status = Open3.capture2("git", "-C", root, *args)
    raise "git #{args.join(" ")} failed" unless status.success?

    out.strip
  end

  def ok_status
    instance_double(Process::Status, success?: true)
  end

  def failed_status
    instance_double(Process::Status, success?: false)
  end
end
