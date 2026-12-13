# frozen_string_literal: true

RSpec.describe Kettle::Family::BranchStackRequirement do
  around do |example|
    Dir.mktmpdir("kettle-family-branch-stack") do |dir|
      @tmpdir = dir
      example.run
    end
  end

  let(:runner) { Kettle::Family::CommandRunner.new(execute: true, accept: true) }
  let(:paths) { Kettle::Family::Config::LEGACY_PATHS + [Kettle::Family::Config::CANONICAL_PATH] }

  def git(root, *args)
    system("git", "-C", root, *args, out: File::NULL, err: File::NULL) || raise("git #{args.join(" ")} failed")
  end

  def capture(root, *args)
    stdout, _stderr, _status = Open3.capture3("git", "-C", root, *args)
    stdout.strip
  end

  # A clone of a bare origin with main + target branches, each tracking
  # .kettle-family.yml and pushed with upstreams.
  def make_member(branches:)
    origin = File.join(@tmpdir, "origin.git")
    root = File.join(@tmpdir, "alpha")
    system("git", "init", "--bare", "--initial-branch=main", origin, out: File::NULL, err: File::NULL) || raise("init")
    system("git", "clone", origin, root, out: File::NULL, err: File::NULL) || raise("clone")
    git(root, "config", "user.email", "spec@example.test")
    git(root, "config", "user.name", "Spec")
    git(root, "switch", "-c", "main")
    File.write(File.join(root, ".kettle-family.yml"), "release:\n  target_branches: [#{branches.join(", ")}]\n")
    git(root, "add", ".kettle-family.yml")
    git(root, "commit", "-m", "initial")
    git(root, "push", "-u", "origin", "main")
    branches.each do |branch|
      git(root, "switch", "-c", branch, "main")
      git(root, "push", "-u", "origin", branch)
    end
    git(root, "switch", "main")
    Kettle::Family::Member.new(name: "alpha", root: root, gemspec_path: File.join(root, "alpha.gemspec"), version: "1.0.0", dependencies: [])
  end

  def run(member, branches)
    described_class.call(
      member: member, branches: branches, runner: runner,
      phase: "template_config_migration", message: "migrate", paths: paths
    ) { |branch_member| Kettle::Family::Config.migrate!(root: branch_member.root) }
  end

  it "commits the requirement on every branch, syncs, and restores the original branch" do
    member = make_member(branches: %w[r1 r2])
    # Config.load already migrated the checked-out branch: dirty, uncommitted.
    Kettle::Family::Config.migrate!(root: member.root)

    results = run(member, %w[r1 r2])

    expect(results).to all(be_ok)
    expect(capture(member.root, "branch", "--show-current")).to eq("main")
    expect(capture(member.root, "status", "--porcelain")).to eq("")
    %w[main r1 r2].each do |branch|
      expect(capture(member.root, "log", "-1", "--format=%s", branch)).to eq("migrate")
      tree = capture(member.root, "ls-tree", "-r", "--name-only", branch)
      expect(tree).to include(".kettle/family.yml")
      expect(tree).not_to include(".kettle-family.yml")
    end
    expect(results.map(&:phase)).to include("template_config_migration_sync")
  end

  it "makes no commits when every branch already satisfies the requirement" do
    member = make_member(branches: %w[r1])
    FileUtils.rm(File.join(member.root, ".kettle-family.yml"))
    git(member.root, "commit", "-qam", "drop legacy")
    git(member.root, "switch", "r1")
    git(member.root, "rm", "-q", ".kettle-family.yml")
    git(member.root, "commit", "-qm", "drop legacy")
    git(member.root, "switch", "main")
    before = %w[main r1].to_h { |branch| [branch, capture(member.root, "rev-parse", branch)] }

    results = run(member, %w[r1])

    expect(results).to all(be_ok)
    expect(results.map(&:phase)).not_to include("template_config_migration_commit")
    expect(%w[main r1].to_h { |branch| [branch, capture(member.root, "rev-parse", branch)] }).to eq(before)
  end

  it "leaves unrelated dirt alone and restores the original branch after a failure" do
    member = make_member(branches: %w[r1])
    Kettle::Family::Config.migrate!(root: member.root)
    File.write(File.join(member.root, "notes.txt"), "wip\n")

    results = run(member, %w[missing-branch])

    expect(results.last).not_to be_ok
    expect(capture(member.root, "branch", "--show-current")).to eq("main")
    expect(capture(member.root, "log", "-1", "--format=%s", "main")).to eq("migrate")
    expect(capture(member.root, "status", "--porcelain")).to eq("?? notes.txt")
  end
end
