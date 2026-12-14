# frozen_string_literal: true

require "fileutils"
require "json"
require "tmpdir"

RSpec.describe Kettle::Family::ReleaseStateCheck do
  around do |example|
    Dir.mktmpdir("kettle-family-release-state-spec") do |dir|
      @tmpdir = dir
      example.run
    end
  end

  it "collects release state JSON for each member using the active kettle-dev API" do
    member = member("alpha")
    state = {
      "gem_name" => "alpha",
      "version" => "1.2.4",
      "latest_released" => "1.2.3",
      "latest_changelog_version" => "1.2.4",
      "ahead" => 3,
      "unreleased_entries" => false,
      "prepared_release_pending" => true,
      "pending_release" => true
    }
    allow(Open3).to receive(:capture3).and_return([JSON.generate(state), "", status(0, true)])

    result = described_class.new(members: [member]).results.fetch(0)

    expect(result).to be_ok
    expect(result.command).to eq(changelog_command(member))
    expect(result.workdir).to eq(member.root)
    expect(result.state).to include("latest_released" => "1.2.3", "ahead" => 3, "pending_release" => true, "bump_release_pending" => false)
  end

  it "includes the current member state alongside configured branch states" do
    member = member("alpha")
    branch_state = release_state_result("alpha", {"version" => "0.9.0"}, branch: "1-4-stable")
    branch_config = instance_double(Kettle::Family::Config, release_target_branches: ["1-4-stable"])
    branch_check = instance_double(described_class, results: [branch_state])
    check = described_class.new(config: nil, members: [member])
    allow(check).to receive(:member_local_release_config).with(member).and_return(branch_config)
    allow(check).to receive(:check_member).with(member, event_handler: nil).and_return(release_state_result("alpha", {"version" => "1.5.0"}))
    allow(described_class).to receive(:new).and_return(branch_check)

    results = check.results

    expect(results.map(&:branch)).to eq([nil, "1-4-stable"])
    expect(results.map { |result| result.state.fetch("version") }).to eq(["1.5.0", "0.9.0"])
  end

  it "uses the checked-out stack branch for the current row while retaining branch rows" do
    member = member("alpha")
    branch_config = instance_double(Kettle::Family::Config, release_target_branches: ["1-4-stable"])
    branch_state = release_state_result("alpha", {"version" => "1.4.12"}, branch: "1-4-stable")
    branch_check = instance_double(described_class, results: [branch_state])
    check = described_class.new(config: nil, members: [member])
    allow(check).to receive_messages(
      member_local_release_config: branch_config,
      current_branch_for: "1-4-stable",
      branch_filtered_state: {"latest_released" => "1.4.11"},
      enrich_github_release: {"latest_released" => "1.4.11"}
    )
    allow(check).to receive(:enrich_git_state).and_call_original
    allow(Open3).to receive(:capture3).and_return([JSON.generate("version" => "1.4.12"), "", status(0, true)])
    allow(described_class).to receive(:new).and_return(branch_check)

    results = check.results

    expect(results.map(&:branch)).to eq([nil, "1-4-stable"])
    expect(check).to have_received(:branch_filtered_state).with(member, anything, "1-4-stable")
    expect(check).to have_received(:enrich_git_state).with(member.root, anything, branch: "1-4-stable", member: member)
    expect(check).to have_received(:enrich_github_release).with(member.root, anything, branch: "1-4-stable", member: member)
  end

  it "checks configured branches even when the current member state fails" do
    member = member("alpha")
    current_state = release_state_result("alpha", {"version" => "1.5.0"}, success: false)
    branch_state = release_state_result("alpha", {"version" => "0.9.0"}, branch: "1-4-stable")
    branch_config = instance_double(Kettle::Family::Config, release_target_branches: ["1-4-stable"])
    branch_check = instance_double(described_class, results: [branch_state])
    check = described_class.new(config: nil, members: [member])
    allow(check).to receive(:member_local_release_config).with(member).and_return(branch_config)
    allow(check).to receive(:check_member).with(member, event_handler: nil).and_return(current_state)
    allow(described_class).to receive(:new).and_return(branch_check)

    results = check.results

    expect(results.map(&:branch)).to eq([nil, "1-4-stable"])
    expect(results.first).not_to be_ok
    expect(results.last).to be_ok
  end

  it "resolves release-state worktrees from origin tracking refs" do
    repo = File.join(@tmpdir, "remote-branch")
    FileUtils.mkdir_p(repo)
    run_git(repo, "init", "--quiet")
    run_git(repo, "config", "user.email", "kettle-family@example.test")
    run_git(repo, "config", "user.name", "Kettle Family")
    File.write(File.join(repo, "README"), "branch target\n")
    run_git(repo, "add", "README")
    run_git(repo, "commit", "--quiet", "-m", "Initial")
    run_git(repo, "update-ref", "refs/remotes/origin/1-4-stable", "HEAD")
    check = described_class.new(config: nil, members: [])

    expect(check.send(:resolvable_branch_ref, repo, "1-4-stable")).to eq("refs/remotes/origin/1-4-stable")
  end

  it "runs the standalone changelog probe outside the parent Bundler environment" do
    member = member("alpha")
    state = {"gem_name" => "alpha", "pending_release" => false}
    allow(Bundler).to receive(:with_unbundled_env).and_yield
    allow(Open3).to receive(:capture3).and_return([JSON.generate(state), "", status(0, true)])

    result = described_class.new(members: [member]).results.fetch(0)

    expect(result).to be_ok
    expect(Bundler).to have_received(:with_unbundled_env)
  end

  it "falls back to PATH when kettle-changelog is absent from the active bundle" do
    member = member("alpha")
    state = {"gem_name" => "alpha", "pending_release" => false}
    allow(Gem).to receive(:bin_path).and_raise(Gem::Exception, "kettle-changelog is not bundled")
    allow(Open3).to receive(:capture3).and_return([JSON.generate(state), "", status(0, true)])

    result = described_class.new(members: [member]).results.fetch(0)

    expect(result).to be_ok
    expect(result.command).to eq([RbConfig.ruby, "-S", "kettle-changelog", "--version", member.version, "--release-state", "--json"])
  end

  it "runs state checks in parallel with explicit jobs while preserving order" do
    check = described_class.new(members: [member("alpha"), member("beta")], jobs: 2)
    started = Queue.new
    release = Queue.new

    worker = Thread.new do # rubocop:disable ThreadSafety/NewThread -- this spec verifies concurrent state checks.
      check.send(:parallel_map, %w[alpha beta]) do |name|
        started << name
        release.pop
        name
      end
    end

    expect([started.pop, started.pop]).to contain_exactly("alpha", "beta")
    release << true
    release << true
    expect(worker.value).to eq(%w[alpha beta])
  end

  it "leaves release state unchanged when the member root is not a Git worktree" do
    state = {"version" => "1.2.4", "latest_released" => "1.2.3"}
    check = described_class.new(members: [])

    expect(check.send(:enrich_git_state, @tmpdir, state)).to eq(state)
  end

  it "does not infer a GitHub repository for a root without Git remotes" do
    check = described_class.new(members: [])

    expect(check.send(:github_repo_slug, @tmpdir)).to be_nil
  end

  it "defaults state checks to half the available CPUs" do
    allow(Etc).to receive(:nprocessors).and_return(22)
    check = described_class.new(members: Array.new(6) { |index| member("member-#{index}") })

    expect(check.send(:state_jobs, check.send(:members))).to eq(6)
  end

  it "marks bump release pending when unreleased entries exist without a version bump" do
    member = member("alpha")
    state = {
      "gem_name" => "alpha",
      "version" => "1.2.3",
      "latest_released" => "1.2.3",
      "unreleased_entries" => true,
      "prepared_release_pending" => false,
      "pending_release" => true
    }
    allow(Open3).to receive(:capture3).and_return([JSON.generate(state), "", status(0, true)])

    result = described_class.new(members: [member]).results.fetch(0)

    expect(result.state).to include("bump_release_pending" => true)
  end

  it "does not mark bump release pending when unreleased entries already have a version bump" do
    member = member("alpha")
    state = {
      "gem_name" => "alpha",
      "version" => "1.2.4",
      "latest_released" => "1.2.3",
      "unreleased_entries" => true,
      "prepared_release_pending" => false,
      "pending_release" => true
    }
    allow(Open3).to receive(:capture3).and_return([JSON.generate(state), "", status(0, true)])

    result = described_class.new(members: [member]).results.fetch(0)

    expect(result.state).to include("bump_release_pending" => false)
  end

  it "computes bump release state for shared changelog members" do
    member = member("alpha")
    config = instance_double(Kettle::Family::Config,
      shared_changelog?: true,
      release_target_branches: [],
      root: @tmpdir,
      changelog_env: {},
      changelog_path: "CHANGELOG.md",
      release_aggregate_validation_excluded_members: [],
      release_version_series_independent_members: [],
      independent_version_series_member?: false)
    state = {
      "gem_name" => "alpha",
      "version" => "1.2.3",
      "latest_released" => "1.2.3",
      "unreleased_entries" => true,
      "prepared_release_pending" => false,
      "pending_release" => true
    }
    allow(Open3).to receive(:capture3).and_return([JSON.generate(state), "", status(0, true)])
    allow(config).to receive(:changelog_env).and_return({})

    result = described_class.new(members: [member], config: config).results.fetch(0)

    expect(result.state).to include("bump_release_pending" => true)
  end

  it "propagates a required bump to every shared-version member" do
    check = described_class.new(members: [member("alpha"), member("beta")])
    results = [
      release_state_result("alpha", "version" => "1.2.3", "latest_released" => "1.2.3", "unreleased_entries" => true, "bump_release_pending" => true),
      release_state_result("beta", "version" => "1.2.4", "latest_released" => "1.2.3", "unreleased_entries" => true, "bump_release_pending" => false)
    ]

    normalized = check.send(:normalize_shared_version_bump, results)

    expect(normalized.map { |result| result.state["bump_release_pending"] }).to eq([true, true])
  end

  it "propagates a required bump to version-locked siblings, including never-released members" do
    config = instance_double(Kettle::Family::Config, release_aggregate_validation_excluded_members: ["independent"], release_version_series_independent_members: [], independent_version_series_member?: false)
    check = described_class.new(members: [member("alpha"), member("beta"), member("independent")], config: config)
    results = [
      release_state_result("alpha", "version" => "1.2.3", "latest_released" => "1.2.3", "unreleased_entries" => true, "bump_release_pending" => true),
      release_state_result("beta", "version" => "1.2.3", "latest_released" => "", "unreleased_entries" => false, "bump_release_pending" => false),
      release_state_result("independent", "version" => "9.9.0", "latest_released" => "9.9.0", "unreleased_entries" => false, "bump_release_pending" => false)
    ]

    normalized = check.send(:normalize_lockstep_version_bump, results)

    expect(normalized.map { |result| result.state["bump_release_pending"] }).to eq([true, true, false])
  end

  it "catches up a version-locked sibling left behind after the cohort bumped" do
    config = instance_double(Kettle::Family::Config, release_aggregate_validation_excluded_members: ["independent"], release_version_series_independent_members: [], independent_version_series_member?: false)
    check = described_class.new(members: [member("alpha"), member("beta"), member("independent")], config: config)
    results = [
      release_state_result("alpha", "version" => "1.2.4", "latest_released" => "1.2.3", "unreleased_entries" => true, "bump_release_pending" => false),
      release_state_result("beta", "version" => "1.2.3", "latest_released" => "", "unreleased_entries" => false, "bump_release_pending" => false),
      release_state_result("independent", "version" => "9.9.0", "latest_released" => "9.9.0", "unreleased_entries" => false, "bump_release_pending" => false)
    ]

    normalized = check.send(:normalize_lockstep_version_bump, results)

    expect(normalized.map { |result| result.state["bump_release_pending"] }).to eq([false, true, false])
  end

  it "does not double-bump a version-locked sibling whose version already moved past its release" do
    config = instance_double(Kettle::Family::Config, release_aggregate_validation_excluded_members: ["independent"], release_version_series_independent_members: [], independent_version_series_member?: false)
    check = described_class.new(members: [member("alpha"), member("beta")], config: config)
    results = [
      release_state_result("alpha", "version" => "1.2.3", "latest_released" => "1.2.3", "unreleased_entries" => true, "bump_release_pending" => true),
      release_state_result("beta", "version" => "1.2.4", "latest_released" => "1.2.3", "unreleased_entries" => false, "bump_release_pending" => false)
    ]

    normalized = check.send(:normalize_lockstep_version_bump, results)

    expect(normalized.map { |result| result.state["bump_release_pending"] }).to eq([true, false])
  end

  it "leaves results unchanged when no independently releasable members are declared" do
    config = instance_double(Kettle::Family::Config, release_aggregate_validation_excluded_members: [], release_version_series_independent_members: [], independent_version_series_member?: false)
    check = described_class.new(members: [member("alpha"), member("beta")], config: config)
    results = [
      release_state_result("alpha", "version" => "1.2.3", "latest_released" => "1.2.3", "unreleased_entries" => true, "bump_release_pending" => true),
      release_state_result("beta", "version" => "1.2.3", "latest_released" => "1.2.3", "unreleased_entries" => false, "bump_release_pending" => false)
    ]

    normalized = check.send(:normalize_lockstep_version_bump, results)

    expect(normalized).to eq(results)
  end

  it "keeps member-local changelog bump state independent from a shared version" do
    alpha = member("alpha")
    beta = member("beta")
    local = member("local")
    File.write(File.join(local.root, "CHANGELOG.md"), "## [Unreleased]\n")
    check = described_class.new(members: [alpha, beta, local])
    results = [
      release_state_result("alpha", "version" => "1.2.3", "latest_released" => "1.2.3", "unreleased_entries" => true, "bump_release_pending" => true),
      release_state_result("beta", "version" => "1.2.3", "latest_released" => "1.2.3", "unreleased_entries" => false, "bump_release_pending" => false),
      release_state_result("local", "version" => "1.2.4", "latest_released" => "1.2.3", "unreleased_entries" => true, "bump_release_pending" => false)
    ]

    normalized = check.send(:normalize_shared_version_bump, results)

    expect(normalized.map { |result| result.state["bump_release_pending"] }).to eq([true, true, false])
  end

  it "reports command failures without treating pending release work as an error" do
    member = member("alpha")
    allow(Open3).to receive(:capture3).and_return(["", "boom", status(1, false)])

    result = described_class.new(members: [member]).results.fetch(0)

    expect(result).not_to be_ok
    expect(result.reason).to eq("release state check failed")
    expect(result.stderr).to eq("boom")
  end

  it "reports invalid release state JSON as a failed result" do
    member = member("alpha")
    allow(Open3).to receive(:capture3).and_return(["not-json", "", status(0, true)])

    result = described_class.new(members: [member]).results.fetch(0)

    expect(result).not_to be_ok
    expect(result.status).to eq(1)
    expect(result.reason).to start_with("invalid release-state JSON:")
    expect(result.stdout).to eq("not-json")
  end

  it "emits phase events while deriving a member state" do
    member = member("alpha")
    state = {
      "gem_name" => "alpha",
      "version" => "1.2.4",
      "latest_released" => "1.2.3",
      "unreleased_entries" => false
    }
    events = []
    allow(Open3).to receive(:capture3).and_return([JSON.generate(state), "", status(0, true)])
    check = described_class.new(members: [member])
    allow(check).to receive(:enrich_git_state) { |_root, value, branch:, **| value }
    allow(check).to receive(:enrich_github_release) { |_root, value, **| value }
    allow(check).to receive(:enrich_transfer_changelog_lag) { |_root, value| value }

    result = check.results(event_handler: ->(event) { events << event }).fetch(0)

    expect(result).to be_ok
    expect(events.map { |event| event.fetch("action") }).to eq([
      "member_start",
      "changelog_command",
      "changelog_command",
      "computed_booleans",
      "computed_booleans",
      "git_state",
      "git_state",
      "github_release",
      "github_release",
      "transfer_changelog",
      "transfer_changelog",
      "member_complete"
    ])
    expect(events).to all(include("member" => "alpha"))
    expect(events.last).to include("status" => "ok")
  end

  it "checks each configured release target branch independently" do
    member = member("alpha")
    config = release_state_config(release_target_branches: %w[r1 r2])
    check = described_class.new(config: config, members: [member], jobs: 1)
    branch_members = [member]
    allow(check).to receive_messages(git_root: @tmpdir, discover_branch_members: branch_members)
    allow(check).to receive(:with_branch_worktrees) do |root:, branches:, &block|
      block.call(branches.map { |branch| {branch: branch, worktree_root: @tmpdir} })
    end
    allow(check).to receive(:branch_latest_released).and_return("1.0.0", "1.0.1")
    allow(check).to receive(:commits_ahead_of_release).and_return(2, 3)
    allow(Open3).to receive(:capture3).and_return(
      [JSON.generate("gem_name" => "alpha", "version" => "1.0.1", "latest_released" => "9.0.0", "latest_changelog_version" => "1.0.0", "pending_release" => false), "", status(0, true)],
      [JSON.generate("gem_name" => "alpha", "version" => "1.0.2", "latest_released" => "9.0.0", "latest_changelog_version" => "1.0.1", "pending_release" => true), "", status(0, true)]
    )

    results = check.results

    expect(results.map(&:branch)).to eq(%w[r1 r2])
    expect(results.map { |result| result.state.fetch("version") }).to eq(%w[1.0.1 1.0.2])
    expect(results.map { |result| result.state.fetch("latest_released") }).to eq(%w[1.0.0 1.0.1])
    expect(results.map { |result| result.state.fetch("ahead") }).to eq([2, 3])
  end

  # A per-branch release decision must never consult the whole stack: with
  # `main` holding unreleased entries, every other branch used to inherit it.
  it "scopes a single-branch check to that branch when the checkout is already on it" do
    member = member("alpha")
    config = release_state_config(release_target_branches: %w[r1 r2 main])
    check = described_class.new(config: config, members: [member], branches: ["r1"], jobs: 1)
    allow(check).to receive_messages(current_branch_for: "r1", branch_latest_released: "1.0.0", commits_ahead_of_release: 4)
    allow(Open3).to receive(:capture3).and_return(
      [JSON.generate("gem_name" => "alpha", "version" => "1.0.1", "latest_released" => "9.0.0", "latest_changelog_version" => "1.0.0", "unreleased_entries" => false), "", status(0, true)]
    )
    expect(check).not_to receive(:with_branch_worktrees)

    results = check.results

    expect(results.map(&:branch)).to eq(["r1"])
    expect(results.first.state).to include("unreleased_entries" => false, "latest_released" => "1.0.0", "ahead" => 4)
  end

  it "uses a worktree when the scoped branch is not the checked-out branch" do
    member = member("alpha")
    config = release_state_config(release_target_branches: %w[r1 r2])
    check = described_class.new(config: config, members: [member], branches: ["r2"], jobs: 1)
    allow(check).to receive_messages(current_branch_for: "r1", git_root: @tmpdir, discover_branch_members: [member])
    allow(check).to receive(:with_branch_worktrees) do |root:, branches:, &block|
      block.call(branches.map { |branch| {branch: branch, worktree_root: @tmpdir} })
    end
    allow(Open3).to receive(:capture3).and_return(
      [JSON.generate("gem_name" => "alpha", "version" => "1.0.2", "latest_released" => "1.0.1", "unreleased_entries" => true), "", status(0, true)]
    )

    results = check.results

    expect(results.map(&:branch)).to eq(["r2"])
  end

  it "checks independent release target worktrees concurrently within the requested job budget" do
    member = member("alpha")
    config = release_state_config(release_target_branches: %w[r1 r2])
    check = described_class.new(config: config, members: [member], jobs: 2)
    started = Queue.new
    release = Queue.new
    active = 0
    maximum_active = 0
    mutex = Mutex.new
    result_for = lambda do |branch|
      Kettle::Family::ReleaseStateResult.new(
        member_name: "alpha",
        command: [],
        workdir: @tmpdir,
        status: 0,
        success: true,
        stdout: "",
        stderr: "",
        elapsed_seconds: 0.0,
        state: {},
        branch: branch
      )
    end

    allow(check).to receive(:git_root).and_return(@tmpdir)
    allow(check).to receive(:with_branch_worktrees) do |root:, branches:, &block|
      block.call(branches.map { |branch| {branch: branch, worktree_root: @tmpdir} })
    end
    allow(check).to receive(:branch_results_for_worktree) do |branch:, **|
      mutex.synchronize do
        active += 1
        maximum_active = [maximum_active, active].max
      end
      started << branch
      release.pop
      mutex.synchronize { active -= 1 }
      [result_for.call(branch)]
    end

    worker = Thread.new { check.results } # rubocop:disable ThreadSafety/NewThread -- the spec exercises concurrent branch checks
    2.times { started.pop }
    2.times { release << true }
    results = worker.value

    expect(maximum_active).to eq(2)
    expect(results.map(&:branch)).to eq(%w[r1 r2])
  end

  it "selects the latest release tag from the branch changelog major line" do
    repo = File.join(@tmpdir, "repo")
    run_git(repo, "init", "--quiet")
    run_git(repo, "config", "user.email", "kettle-family@example.test")
    run_git(repo, "config", "user.name", "Kettle Family")
    run_git(repo, "branch", "-M", "main")
    File.write(File.join(repo, "README.md"), "test\n")
    run_git(repo, "add", ".")
    run_git(repo, "commit", "--quiet", "-m", "Initial")
    %w[v2.0.0 v2.3.1 v24.0.2 v24.2.0].each { |tag| run_git(repo, "tag", "-m", tag, tag) }
    member = Kettle::Family::Member.new(name: "alpha", root: repo, gemspec_path: nil, version_file: nil, version: "2.4.0", dependencies: [])
    check = described_class.new(members: [member])

    expect(check.send(:branch_latest_released, member, "2.4.0")).to eq("2.3.1")
  end

  it "counts commits ahead of the release tag on the checked-out HEAD" do
    repo = File.join(@tmpdir, "repo")
    run_git(repo, "init", "--quiet")
    run_git(repo, "config", "user.email", "kettle-family@example.test")
    run_git(repo, "config", "user.name", "Kettle Family")
    File.write(File.join(repo, "README.md"), "main\n")
    run_git(repo, "add", ".")
    run_git(repo, "commit", "--quiet", "-m", "Initial")
    run_git(repo, "branch", "-M", "main")
    run_git(repo, "tag", "-m", "v1.0.0", "v1.0.0")
    run_git(repo, "checkout", "--quiet", "-b", "release-branch")
    File.write(File.join(repo, "README.md"), "release branch\n")
    run_git(repo, "commit", "--quiet", "-am", "Release branch change")
    File.write(File.join(repo, "README.md"), "release branch again\n")
    run_git(repo, "commit", "--quiet", "-am", "Second release branch change")
    run_git(repo, "checkout", "--quiet", "main")
    File.write(File.join(repo, "README.md"), "main branch\n")
    run_git(repo, "commit", "--quiet", "-am", "Main branch change")
    run_git(repo, "checkout", "--quiet", "release-branch")
    check = described_class.new(members: [])

    expect(check.send(:commits_ahead_of_release, repo, "1.0.0")).to eq(2)
  end

  it "does not count the release flow's own post-tag checksum commits as ahead" do
    repo = File.join(@tmpdir, "repo")
    run_git(repo, "init", "--quiet")
    run_git(repo, "config", "user.email", "kettle-family@example.test")
    run_git(repo, "config", "user.name", "Kettle Family")
    File.write(File.join(repo, "README.md"), "main\n")
    run_git(repo, "add", ".")
    run_git(repo, "commit", "--quiet", "-m", "chore(release): prepare release v1.0.0")
    run_git(repo, "tag", "-m", "v1.0.0", "v1.0.0")
    File.write(File.join(repo, "README.md"), "checksums\n")
    run_git(repo, "commit", "--quiet", "-am", "chore(checksums): update checksums for v1.0.0")
    check = described_class.new(members: [])

    expect(check.send(:commits_ahead_of_release, repo, "1.0.0")).to eq(0)

    File.write(File.join(repo, "README.md"), "real work\n")
    run_git(repo, "commit", "--quiet", "-am", "Add a feature")

    expect(check.send(:commits_ahead_of_release, repo, "1.0.0")).to eq(1)
    expect(check.send(:release_counts_for_ref, repo, "1.0.0", "HEAD")).to eq(behind: 0, ahead: 1)
  end

  it "enriches release state with current branch and local default ahead/behind counts" do
    repo = File.join(@tmpdir, "repo")
    run_git(repo, "init", "--quiet")
    run_git(repo, "config", "user.email", "kettle-family@example.test")
    run_git(repo, "config", "user.name", "Kettle Family")
    File.write(File.join(repo, "README.md"), "initial\n")
    run_git(repo, "add", ".")
    run_git(repo, "commit", "--quiet", "-m", "Initial")
    run_git(repo, "branch", "-M", "main")
    run_git(repo, "tag", "-m", "v1.0.0", "v1.0.0")
    File.write(File.join(repo, "README.md"), "main\n")
    run_git(repo, "commit", "--quiet", "-am", "Main change")
    run_git(repo, "switch", "--quiet", "-c", "feature")
    check = described_class.new(members: [])

    state = check.send(:enrich_git_state, repo, {
      "latest_released" => "1.0.0",
      "ahead" => 99
    })

    expect(state).to include(
      "current_branch" => "feature",
      "default_branch" => "main",
      "ahead" => 1,
      "behind" => 0
    )
  end

  it "uses the requested release target instead of main for branch checkout state" do
    repo = File.join(@tmpdir, "repo")
    run_git(repo, "init", "--quiet")
    run_git(repo, "config", "user.email", "kettle-family@example.test")
    run_git(repo, "config", "user.name", "Kettle Family")
    File.write(File.join(repo, "README.md"), "initial\n")
    run_git(repo, "add", ".")
    run_git(repo, "commit", "--quiet", "-m", "Initial")
    run_git(repo, "branch", "-M", "main")
    run_git(repo, "tag", "-m", "v1.0.0", "v1.0.0")
    run_git(repo, "switch", "--quiet", "-c", "release-branch")
    File.write(File.join(repo, "README.md"), "release\n")
    run_git(repo, "commit", "--quiet", "-am", "Release change")
    run_git(repo, "switch", "--quiet", "main")
    File.write(File.join(repo, "README.md"), "main\n")
    run_git(repo, "commit", "--quiet", "-am", "Main change")
    check = described_class.new(members: [])

    state = check.send(:enrich_git_state, repo, {"latest_released" => "1.0.0"}, branch: "release-branch")

    expect(state).to include("current_branch" => "release-branch", "default_branch" => "release-branch", "ahead" => 1, "behind" => 0)
  end

  it "enriches release state with divergent remote default ahead/behind counts" do
    repo = File.join(@tmpdir, "repo")
    remote = File.join(@tmpdir, "origin.git")
    run_git(remote, "init", "--quiet", "--bare")
    run_git(repo, "init", "--quiet")
    run_git(repo, "config", "user.email", "kettle-family@example.test")
    run_git(repo, "config", "user.name", "Kettle Family")
    File.write(File.join(repo, "README.md"), "initial\n")
    run_git(repo, "add", ".")
    run_git(repo, "commit", "--quiet", "-m", "Initial")
    run_git(repo, "branch", "-M", "main")
    run_git(repo, "tag", "-m", "v1.0.0", "v1.0.0")
    run_git(repo, "remote", "add", "origin", remote)
    run_git(repo, "push", "--quiet", "-u", "origin", "main")
    run_git(repo, "remote", "set-head", "origin", "main")
    File.write(File.join(repo, "README.md"), "local main\n")
    run_git(repo, "commit", "--quiet", "-am", "Local main change")
    check = described_class.new(members: [])

    state = check.send(:enrich_git_state, repo, {
      "latest_released" => "1.0.0"
    })

    expect(state).to include(
      "default_branch" => "main",
      "remote_default_branch" => "origin/main",
      "ahead" => 1,
      "behind" => 0,
      "remote_ahead" => 0,
      "remote_behind" => 0
    )
  end

  it "enriches release state with the latest GitHub release tag" do
    check = described_class.new(members: [])
    allow(Open3).to receive(:capture3) do |*args, **kwargs|
      case args
      when ["git", "remote", "-v"]
        expect(kwargs).to eq(chdir: @tmpdir)
        ["origin\tgit@github.com:kettle-dev/kettle-family.git (fetch)\n", "", status(0, true)]
      when ["gh", "release", "view", "--repo", "kettle-dev/kettle-family", "--json", "tagName", "--jq", ".tagName"]
        expect(kwargs).to be_empty
        ["v1.1.7\n", "", status(0, true)]
      else
        raise "unexpected command: #{args.inspect} #{kwargs.inspect}"
      end
    end

    state = check.send(:enrich_github_release, @tmpdir, {})

    expect(state).to include("github_latest_release" => "v1.1.7")
  end

  it "looks up the expected tag for a shared-root monorepo member" do
    member = member("alpha")
    config = instance_double(Kettle::Family::Config, shared_changelog?: true, independent_version_series_member?: false)
    check = described_class.new(members: [], config: config)
    allow(check).to receive(:github_repo_slug).with(@tmpdir).and_return("structuredmerge/structuredmerge-ruby")
    allow(Open3).to receive(:capture3).with(
      "gh", "release", "view", "v7.1.3", "--repo", "structuredmerge/structuredmerge-ruby", "--json", "tagName", "--jq", ".tagName"
    ).and_return(["v7.1.3\n", "", status(0, true)])

    state = check.send(:enrich_github_release, @tmpdir, {"latest_released" => "7.1.3"}, member: member)

    expect(state).to include("github_latest_release" => "v7.1.3")
  end

  it "looks up the branch release version instead of the repository-wide latest release" do
    check = described_class.new(members: [])
    allow(check).to receive(:github_repo_slug).with(@tmpdir).and_return("kettle-dev/kettle-family")
    allow(Open3).to receive(:capture3).with(
      "gh", "release", "view", "v1.1.7", "--repo", "kettle-dev/kettle-family", "--json", "tagName", "--jq", ".tagName"
    ).and_return(["v1.1.7\n", "", status(0, true)])

    state = check.send(:enrich_github_release, @tmpdir, {"latest_released" => "1.1.7"}, branch: "release-branch")

    expect(state).to include("github_latest_release" => "v1.1.7")
  end

  it "keeps an independent monorepo member on its own release when the cohort publishes later" do
    member = member("independent")
    File.write(File.join(member.root, "CHANGELOG.md"), "# Independent changelog\n")
    config = instance_double(Kettle::Family::Config, shared_changelog?: true, independent_version_series_member?: false)
    check = described_class.new(members: [member], config: config)
    allow(check).to receive(:github_repo_slug).and_return("example/monorepo")
    allow(Open3).to receive(:capture3).with(
      "gh", "release", "view", "v7.1.26", "--repo", "example/monorepo", "--json", "tagName", "--jq", ".tagName"
    ).and_return(["v7.1.26\n", "", status(0, true)])

    state = check.send(:enrich_github_release, member.root, {"latest_released" => "7.1.26"}, member: member)

    expect(state.fetch("github_latest_release")).to eq("v7.1.26")
  end

  it "normalizes GitHub release tags with a v prefix" do
    check = described_class.new(members: [])

    expect(check.send(:normalize_github_release_tag, "1.1.7\n")).to eq("v1.1.7")
    expect(check.send(:normalize_github_release_tag, "v1.1.7\n")).to eq("v1.1.7")
  end

  {"release not found\n" => "missing", "HTTP 403: rate limit exceeded" => "error"}.each do |message, expected|
    it "reports #{expected} for an exact GitHub release lookup without substituting another release" do
      check = described_class.new(members: [])
      allow(check).to receive(:github_repo_slug).and_return("structuredmerge/structuredmerge-ruby")
      allow(Open3).to receive(:capture3).with(
        "gh", "release", "view", "v7.1.9", "--repo", "structuredmerge/structuredmerge-ruby", "--json", "tagName", "--jq", ".tagName"
      ).and_return(["", message, status(1, false)])

      state = check.send(:enrich_github_release, @tmpdir, {"latest_released" => "7.1.9"}, branch: "main")

      expect(state).to include("github_release_status" => expected, "github_expected_release" => "v7.1.9")
      expect(state).not_to have_key("github_latest_release")
    end
  end

  it "enriches release state with kettle-jem transfer changelog lag" do
    root = File.join(@tmpdir, "alpha")
    FileUtils.mkdir_p(File.join(root, ".structuredmerge"))
    File.write(File.join(root, ".structuredmerge", "kettle-jem.yml"), <<~YAML)
      kettle-jem:
        changelog_replay:
          last_entry_key: "kettle-jem-template-20260725-001"
        checksums: {}
    YAML
    kettle_jem = Module.new do
      def self.transfer_changelog_lag(last_entry_key)
        {"last_entry_key" => last_entry_key, "missing_count" => last_entry_key ? 3 : 8}
      end
    end
    stub_const("Kettle::Jem", kettle_jem)
    check = described_class.new(members: [])
    allow(check).to receive(:transfer_changelog_status).with(root).and_return(nil)

    state = check.send(:enrich_transfer_changelog_lag, root, {})

    expect(state).to include("transfer_changelog_lag" => 3, "transfer_changelog_total" => 8)
  end

  it "uses filter-aware kettle-jem transfer changelog status when available" do
    root = File.join(@tmpdir, "alpha")
    FileUtils.mkdir_p(File.join(root, ".structuredmerge"))
    File.write(File.join(root, ".structuredmerge", "kettle-jem.lock"), "---\ntemplate_state: {}\n")
    kettle_jem = Module.new do
      def self.transfer_changelog_status(root)
        raise "unexpected root" unless File.directory?(root)

        {"total_count" => 28, "applicable_count" => 9, "missing_count" => 2, "excluded_present_count" => 1}
      end
    end
    stub_const("Kettle::Jem", kettle_jem)
    check = described_class.new(members: [])

    state = check.send(:enrich_transfer_changelog_lag, root, {})

    expect(state).to include(
      "transfer_changelog_lag" => 2,
      "transfer_changelog_applicable" => 9,
      "transfer_changelog_excluded_present" => 1,
      "transfer_changelog_total" => 28
    )
  end

  it "reads transfer changelog replay state from the kettle-jem lockfile before config" do
    root = File.join(@tmpdir, "alpha")
    FileUtils.mkdir_p(File.join(root, ".structuredmerge"))
    File.write(File.join(root, ".structuredmerge", "kettle-jem.yml"), <<~YAML)
      project_emoji: "kettle"
      tokens: {}
    YAML
    File.write(File.join(root, ".structuredmerge", "kettle-jem.lock"), <<~YAML)
      ---
      version: 1
      template_state:
        version: 7.1.0
        changelog_replay:
          last_entry_key: "kettle-jem-template-20260730-001"
        checksums: {}
    YAML
    kettle_jem = Module.new do
      def self.transfer_changelog_lag(last_entry_key)
        {"last_entry_key" => last_entry_key, "missing_count" => last_entry_key ? 0 : 23}
      end
    end
    stub_const("Kettle::Jem", kettle_jem)
    check = described_class.new(members: [])
    allow(check).to receive(:transfer_changelog_status).with(root).and_return(nil)

    state = check.send(:enrich_transfer_changelog_lag, root, {})

    expect(state).to include("transfer_changelog_lag" => 0, "transfer_changelog_total" => 23)
  end

  it "queries the total kettle-jem transfer changelog count once per checker" do
    roots = %w[alpha beta].map do |name|
      root = File.join(@tmpdir, name)
      FileUtils.mkdir_p(File.join(root, ".structuredmerge"))
      File.write(File.join(root, ".structuredmerge", "kettle-jem.yml"), <<~YAML)
        kettle-jem:
          changelog_replay:
            last_entry_key: "kettle-jem-template-20260725-00#{(name == "alpha") ? 1 : 2}"
          checksums: {}
      YAML
      root
    end
    calls = []
    kettle_jem = Module.new do
      define_singleton_method(:transfer_changelog_lag) do |last_entry_key|
        calls << last_entry_key
        {"last_entry_key" => last_entry_key, "missing_count" => last_entry_key ? 2 : 12}
      end
    end
    stub_const("Kettle::Jem", kettle_jem)
    check = described_class.new(members: [])
    allow(check).to receive(:transfer_changelog_status).and_return(nil)

    roots.each { |root| check.send(:enrich_transfer_changelog_lag, root, {}) }

    expect(calls.count(nil)).to eq(1)
  end

  it "runs the external kettle-jem transfer changelog query outside the active bundle" do
    check = described_class.new(members: [])
    status = instance_double(Process::Status, success?: true)
    allow(check).to receive(:in_process_transfer_changelog_lag).and_return(nil)
    allow(Bundler).to receive(:with_unbundled_env).and_yield
    allow(Open3).to receive(:capture3)
      .with(RbConfig.ruby, "-rjson", "-rkettle/jem", "-e", kind_of(String), "")
      .and_return([JSON.generate("missing_count" => 23), "", status])

    lag = check.send(:transfer_changelog_lag, nil)

    expect(lag).to include("missing_count" => 23)
    expect(Bundler).to have_received(:with_unbundled_env)
    expect(Open3).to have_received(:capture3)
      .with(RbConfig.ruby, "-rjson", "-rkettle/jem", "-e", kind_of(String), "")
  end

  it "leaves branch release state unchanged when the line version is unavailable" do
    member = member("alpha")
    check = described_class.new(members: [member])
    state = {"latest_released" => "9.0.0"}

    expect(check.send(:branch_filtered_state, member, state, "r1")).to eq(state)
  end

  it "delegates to member-local release target branches when the active family config has none" do
    member = member("alpha")
    parent_config = release_state_config
    member_config = release_state_config(root: member.root, path: File.join(member.root, ".kettle-family.yml"), release_target_branches: %w[r1 r2])
    branch_result = instance_double(Kettle::Family::ReleaseStateResult)
    check = described_class.new(config: parent_config, members: [member])

    allow(Kettle::Family::Config).to receive(:load).with(root: member.root).and_return(member_config)
    member_check = instance_double(described_class, results: [branch_result])
    current_result = release_state_result("alpha", {"version" => "1.0.0"})
    allow(check).to receive(:check_member).with(member, event_handler: nil).and_return(current_result)
    allow(described_class).to receive(:new).with(config: member_config, members: [member]).and_return(member_check)

    expect(check.results).to eq([current_result, branch_result])
  end

  it "uses root member release target branches before member-local release target branches" do
    member = member("alpha")
    parent_config = Kettle::Family::Config.new(
      root: @tmpdir,
      path: File.join(@tmpdir, ".kettle-family.yml"),
      data: {
        "release" => {
          "member_target_branches" => {
            "alpha" => %w[root-r1 root-r2]
          }
        }
      }
    )
    check = described_class.new(config: parent_config, members: [member])

    member_config = check.send(:member_local_release_config, member)

    expect(member_config.release_target_branches).to eq(%w[root-r1 root-r2])
    expect(member_config.root).to eq(member.root)
  end

  it "loads member-local release target branches from another local branch when the active branch lacks config" do
    repo = File.join(@tmpdir, "repo")
    member_root = File.join(repo, "alpha")
    FileUtils.mkdir_p(member_root)
    run_git(repo, "init", "--quiet")
    run_git(repo, "config", "user.email", "kettle-family@example.test")
    run_git(repo, "config", "user.name", "Kettle Family")
    File.write(File.join(member_root, "alpha.gemspec"), "Gem::Specification.new { |spec| spec.name = 'alpha' }\n")
    run_git(repo, "add", ".")
    run_git(repo, "commit", "--quiet", "-m", "Initial")
    run_git(repo, "switch", "--quiet", "-c", "branch-stack-config")
    FileUtils.mkdir_p(File.join(member_root, ".kettle"))
    File.write(File.join(member_root, ".kettle", "family.yml"), <<~YAML)
      release:
        target_branches:
          - r1
          - r2
    YAML
    run_git(repo, "add", ".")
    run_git(repo, "commit", "--quiet", "-m", "Add member branch stack")
    run_git(repo, "switch", "--quiet", "-")

    member = Kettle::Family::Member.new(name: "alpha", root: member_root, gemspec_path: nil, version_file: nil, version: "1.0.0", dependencies: [])
    parent_config = release_state_config(root: repo)
    check = described_class.new(config: parent_config, members: [member])

    member_config = check.send(:member_local_release_config, member)

    expect(member_config.path).to eq("branch-stack-config:alpha/.kettle/family.yml")
    expect(member_config.release_target_branches).to eq(%w[r1 r2])
  end

  it "reports configured branch worktree failures as branch results" do
    member = member("alpha")
    config = release_state_config(release_target_branches: %w[r1])
    check = described_class.new(config: config, members: [member])
    allow(check).to receive(:git_root).and_return(@tmpdir)
    allow(check).to receive(:with_worktree_registry_lock) { |root:, &block| block.call }
    allow(check).to receive(:add_branch_worktree).and_raise(Kettle::Family::Error, "missing branch")

    result = check.results.fetch(0)

    expect(result.member_name).to eq("r1")
    expect(result.branch).to eq("r1")
    expect(result.reason).to eq("branch release state failed")
    expect(result.stderr).to eq("missing branch")
  end

  it "computes git roots and reports git failures" do
    config = release_state_config
    check = described_class.new(config: config, members: [])
    allow(Open3).to receive(:capture3).and_return(["#{@tmpdir}\n", "", status(0, true)])

    expect(check.send(:git_root)).to eq(File.realpath(@tmpdir))

    allow(Open3).to receive(:capture3).and_return(["", "not a git repo", status(128, false)])
    expect {
      check.send(:git_root)
    }.to raise_error(Kettle::Family::Error, /could not determine git root/)
  end

  it "adds and removes temporary branch worktrees" do
    config = release_state_config
    check = described_class.new(config: config, members: [])
    allow(check).to receive(:with_worktree_registry_lock) { |root:, &block| block.call }
    allow(SecureRandom).to receive(:hex).and_return("abc123")
    allow(check).to receive(:add_branch_worktree)
    allow(check).to receive(:remove_branch_worktree)

    yielded = nil
    check.send(:with_branch_worktrees, root: @tmpdir, branches: ["main"]) do |entries|
      yielded = entries.first.fetch(:worktree_root)
    end

    expect(yielded).to end_with("tmp/kettle-family-release-state/worktree-#{Process.pid}-abc123")
    expect(check).to have_received(:add_branch_worktree).with(root: @tmpdir, branch: "main", worktree_root: yielded)
    expect(check).to have_received(:remove_branch_worktree).with(root: @tmpdir, worktree_root: yielded)
  end

  it "serializes Git worktree metadata mutations across branch probes" do
    check = described_class.new(config: release_state_config, members: [], jobs: 2)
    active_commands = 0
    max_active_commands = 0
    counter_mutex = Mutex.new
    allow(Open3).to receive(:capture3) do
      counter_mutex.synchronize do
        active_commands += 1
        max_active_commands = [max_active_commands, active_commands].max
      end
      sleep 0.01
      counter_mutex.synchronize { active_commands -= 1 }
      ["", "", status(0, true)]
    end

    check.send(:parallel_map, [0, 1]) do |index|
      path = File.join(@tmpdir, "worktree-#{index}")
      check.send(:add_branch_worktree, root: @tmpdir, branch: "branch-#{index}", worktree_root: path)
      FileUtils.mkdir_p(path)
      check.send(:remove_branch_worktree, root: @tmpdir, worktree_root: path)
    end

    expect(max_active_commands).to eq(1)
  end

  it "creates and removes branch worktrees outside the parallel probe phase" do
    check = described_class.new(config: release_state_config(release_target_branches: %w[r1 r2]), members: [], jobs: 2)
    operations = []
    allow(check).to receive(:git_root).and_return(@tmpdir)
    allow(check).to receive(:with_worktree_registry_lock) { |root:, &block| block.call }
    allow(check).to receive(:add_branch_worktree) do |branch:, **|
      operations << [:add, branch]
    end
    allow(check).to receive(:branch_results_for_worktree) do |branch:, **|
      operations << [:probe, branch]
      []
    end
    allow(check).to receive(:remove_branch_worktree) do |worktree_root:, **|
      operations << [:remove, File.basename(worktree_root)]
    end

    check.results

    expect(operations.first(2).map(&:first)).to eq(%i[add add])
    expect(operations.drop(2).take(2).map(&:first)).to contain_exactly(:probe, :probe)
    expect(operations.last(2).map(&:first)).to eq(%i[remove remove])
  end

  it "holds a repository-scoped lock while using the worktree registry" do
    run_git(@tmpdir, "init", "--quiet")
    check = described_class.new(members: [])
    yielded = false

    check.send(:with_worktree_registry_lock, root: @tmpdir) { yielded = true }

    expect(yielded).to be(true)
    expect(File.file?(File.join(@tmpdir, ".git", "kettle-family-worktree.lock"))).to be(true)
  end

  it "checks registered worktree owner PIDs as integers" do
    check = described_class.new(members: [])
    allow(Process).to receive(:kill).with(0, Process.pid).and_return(1)

    expect(check.send(:process_alive?, Process.pid.to_s)).to be(true)
    expect(Process).to have_received(:kill).with(0, Process.pid)
  end

  it "checks a shared root changelog once per monorepo member" do
    alpha = member("alpha", version_file: File.join(@tmpdir, "gems", "alpha", "lib", "alpha", "version.rb"))
    beta = member("beta", version_file: File.join(@tmpdir, "gems", "beta", "lib", "beta", "version.rb"))
    config = release_state_config(shared_changelog: true, changelog_env: {
      "K_CHANGELOG_GEM_NAME" => "family",
      "K_CHANGELOG_VERSION_FILE" => File.join(@tmpdir, "VERSION.rb")
    })
    allow(Open3).to receive(:capture3) do |env, *_command, chdir:|
      next ["", "", status(0, true)] unless env.is_a?(Hash)

      state = if env.fetch("K_CHANGELOG_GEM_NAME") == "alpha"
        {"gem_name" => "alpha", "version" => "1.0.0", "latest_released" => "1.0.0", "pending_release" => false}
      else
        {"gem_name" => "beta", "version" => "2.0.0", "latest_released" => "1.9.0", "pending_release" => true}
      end
      [JSON.generate(state), "", status(0, true)]
    end

    events = []
    results = described_class.new(config: config, members: [alpha, beta], jobs: 1).results(event_handler: ->(event) { events << event })

    %w[alpha beta].each do |name|
      completed = events.select { |event| event["member"] == name && event["status"] == "ok" }
      expect(completed.map { |event| event["action"] }).to eq(%w[changelog_command computed_booleans git_state github_release transfer_changelog member_complete])
    end

    expect(results.map(&:member_name)).to eq(%w[alpha beta])
    expect(results.map { |result| result.state.fetch("gem_name") }).to eq(%w[alpha beta])
    expect(Open3).to have_received(:capture3).with(
      hash_including(
        "K_CHANGELOG_GEM_NAME" => "alpha",
        "K_CHANGELOG_VERSION_FILE" => alpha.version_file
      ),
      *changelog_command(alpha),
      chdir: @tmpdir
    )
    expect(Open3).to have_received(:capture3).with(
      hash_including(
        "K_CHANGELOG_GEM_NAME" => "beta",
        "K_CHANGELOG_VERSION_FILE" => beta.version_file
      ),
      *changelog_command(beta),
      chdir: @tmpdir
    )
  end

  it "prefers member-local changelogs inside a shared root changelog monorepo" do
    alpha = member("alpha", version_file: File.join(@tmpdir, "gems", "alpha", "lib", "alpha", "version.rb"))
    kettle_jem = member("kettle-jem", version_file: File.join(@tmpdir, "gems", "kettle-jem", "lib", "kettle", "jem", "version.rb"))
    File.write(File.join(kettle_jem.root, "CHANGELOG.md"), "## [Unreleased]\n")
    config = release_state_config(shared_changelog: true, changelog_env: {
      "K_CHANGELOG_GEM_NAME" => "family",
      "K_CHANGELOG_VERSION_FILE" => File.join(@tmpdir, "VERSION.rb")
    })
    allow(Open3).to receive(:capture3).and_return(
      [JSON.generate("gem_name" => "alpha", "version" => "1.0.0", "latest_released" => "1.0.0", "pending_release" => false), "", status(0, true)],
      [JSON.generate("gem_name" => "kettle-jem", "version" => "7.1.0", "latest_released" => "7.0.0", "pending_release" => true), "", status(0, true)]
    )

    results = described_class.new(config: config, members: [alpha, kettle_jem]).results

    expect(results.map(&:member_name)).to eq(%w[alpha kettle-jem])
    expect(Open3).to have_received(:capture3).with(
      hash_including("K_CHANGELOG_GEM_NAME" => "alpha"),
      *changelog_command(alpha),
      chdir: @tmpdir
    )
    expect(Open3).to have_received(:capture3).with(
      hash_including(
        "K_CHANGELOG_GEM_NAME" => "kettle-jem",
        "K_CHANGELOG_PATH" => File.join(kettle_jem.root, "CHANGELOG.md"),
        "K_CHANGELOG_VERSION_FILE" => kettle_jem.version_file
      ),
      *changelog_command(kettle_jem),
      chdir: kettle_jem.root
    )
  end

  it "checks shared root changelog members across configured release target branches" do
    member = member("alpha", version_file: File.join(@tmpdir, "worktree", "alpha", "lib", "alpha", "version.rb"))
    config = release_state_config(shared_changelog: true, release_target_branches: %w[r1])
    check = described_class.new(config: config, members: [member])
    allow(check).to receive_messages(git_root: @tmpdir, discover_branch_members: [member])
    allow(check).to receive(:with_branch_worktrees) do |root:, branches:, &block|
      block.call(branches.map { |branch| {branch: branch, worktree_root: File.join(@tmpdir, "worktree")} })
    end
    allow(check).to receive_messages(branch_latest_released: "1.0.0", commits_ahead_of_release: 4)
    allow(Open3).to receive(:capture3).and_return(
      [JSON.generate("gem_name" => "alpha", "version" => "1.1.0", "latest_released" => "9.0.0", "latest_changelog_version" => "1.1.0", "pending_release" => true), "", status(0, true)]
    )

    result = check.results.fetch(0)

    expect(result.member_name).to eq("alpha")
    expect(result.branch).to eq("r1")
    expect(result.state).to include("latest_released" => "1.0.0", "ahead" => 4)
  end

  it "raises when git cannot add a branch worktree" do
    check = described_class.new(members: [])
    allow(Open3).to receive(:capture3).and_return(["", "unknown revision", status(128, false)])

    expect {
      check.send(:add_branch_worktree, root: @tmpdir, branch: "missing", worktree_root: File.join(@tmpdir, "worktree"))
    }.to raise_error(Kettle::Family::Error, /could not add worktree for missing/)
  end

  it "removes existing branch worktrees and ignores missing ones" do
    check = described_class.new(members: [])
    worktree_root = File.join(@tmpdir, "worktree")
    allow(Open3).to receive(:capture3)

    check.send(:remove_branch_worktree, root: @tmpdir, worktree_root: worktree_root)
    expect(Open3).not_to have_received(:capture3)

    FileUtils.mkdir_p(worktree_root)
    check.send(:remove_branch_worktree, root: @tmpdir, worktree_root: worktree_root)
    expect(Open3).to have_received(:capture3).with("git", "worktree", "remove", "--force", worktree_root, chdir: @tmpdir)
  end

  it "computes config roots relative to the git root" do
    git_root = File.join(@tmpdir, "repo")
    subdir = File.join(git_root, "gems")
    outside = File.join(@tmpdir, "outside")
    FileUtils.mkdir_p([subdir, outside])

    root_config = release_state_config(root: git_root)
    root_check = described_class.new(config: root_config, members: [])
    allow(root_check).to receive(:git_root).and_return(File.realpath(git_root))
    expect(root_check.send(:relative_config_root)).to eq(".")

    subdir_config = release_state_config(root: subdir)
    subdir_check = described_class.new(config: subdir_config, members: [])
    allow(subdir_check).to receive(:git_root).and_return(File.realpath(git_root))
    expect(subdir_check.send(:relative_config_root)).to eq("gems")

    outside_config = release_state_config(root: outside)
    outside_check = described_class.new(config: outside_config, members: [])
    allow(outside_check).to receive(:git_root).and_return(File.realpath(git_root))
    expect {
      outside_check.send(:relative_config_root)
    }.to raise_error(Kettle::Family::Error, /is outside git root/)
  end

  def member(name, version_file: nil)
    root = File.join(@tmpdir, name)
    FileUtils.mkdir_p(root)
    Kettle::Family::Member.new(name: name, root: root, gemspec_path: nil, version_file: version_file, version: "1.0.0", dependencies: [])
  end

  describe "GitHub release lookup for the released version" do
    let(:config) do
      Kettle::Family::Config.new(
        root: @tmpdir,
        path: nil,
        data: {"release" => {"version_series" => {"independent_members" => ["kettle-jem"]}}}
      )
    end
    let(:found) { status(0, true) }
    let(:not_found) { status(1, false) }

    def check_for(*members)
      described_class.new(members: members, config: config).tap do |check|
        allow(check).to receive(:github_repo_slug).and_return("structuredmerge/structuredmerge-ruby")
      end
    end

    it "looks up an independent-series member's namespaced release tag" do
      jem = member("kettle-jem")
      check = check_for(jem)
      allow(check).to receive(:gh_release_view).with("kettle-jem-v8.0.4", anything).and_return(["kettle-jem-v8.0.4\n", "", found])

      expect(check.send(:github_release_for_version, @tmpdir, "8.0.4", member: jem)).to eq("github_latest_release" => "kettle-jem-v8.0.4")
    end

    it "looks up a lockstep member's shared v tag" do
      tree = member("tree_haver")
      check = check_for(tree)
      allow(check).to receive(:gh_release_view).with("v8.0.3", anything).and_return(["v8.0.3\n", "", found])

      expect(check.send(:github_release_for_version, @tmpdir, "8.0.3", member: tree)).to eq("github_latest_release" => "v8.0.3")
    end

    it "uses a pre-namespacing shared tag only when it is verifiably the independent member's" do
      jem = member("kettle-jem")
      check = check_for(jem)
      allow(check).to receive(:gh_release_view).with("kettle-jem-v8.0.1", anything).and_return(["", "release not found\n", not_found])
      allow(check).to receive(:gh_release_view).with("v8.0.1", anything).and_return(["v8.0.1\n", "", found])
      allow(check).to receive(:legacy_member_tag?).with(@tmpdir, "v8.0.1", jem).and_return(true)

      expect(check.send(:github_release_for_version, @tmpdir, "8.0.1", member: jem)).to eq("github_latest_release" => "v8.0.1")
    end

    it "reports the namespaced tag as missing instead of borrowing a cohort release" do
      jem = member("kettle-jem")
      check = check_for(jem)
      allow(check).to receive(:gh_release_view).with("kettle-jem-v8.0.5", anything).and_return(["", "release not found\n", not_found])
      allow(check).to receive(:legacy_member_tag?).and_return(false)

      expect(check.send(:github_release_for_version, @tmpdir, "8.0.5", member: jem)).to include(
        "github_release_status" => "missing",
        "github_expected_release" => "kettle-jem-v8.0.5"
      )
      expect(check).not_to have_received(:gh_release_view).with("v8.0.5", anything)
    end
  end

  it "classifies clean, staged, untracked, unstaged, and conflict git working trees" do
    repo = File.join(@tmpdir, "dirty-repo")
    run_git(repo, "init", "--quiet")
    run_git(repo, "config", "user.email", "kettle-family@example.test")
    run_git(repo, "config", "user.name", "Kettle Family")
    File.write(File.join(repo, "README.md"), "initial\n")
    run_git(repo, "add", ".")
    run_git(repo, "commit", "--quiet", "-m", "Initial")
    run_git(repo, "branch", "-M", "main")

    # Clean tree (also verifies enrichment runs even without latest_released / latest_changelog_version).
    clean = described_class.new(members: []).send(:enrich_git_state, repo, {})
    expect(clean).to include(
      "git_dirty" => false,
      "git_state" => "clean",
      "git_staged_count" => 0,
      "git_unstaged_count" => 0,
      "git_untracked_count" => 0,
      "git_conflict_count" => 0,
      "git_worktree" => false,
      "git_linked_worktrees" => 0
    )

    # All changes staged (pure rename emits an R entry with an extra NUL-terminated source path).
    run_git(repo, "mv", "README.md", "DOCS.md")
    staged = described_class.new(members: []).send(:enrich_git_state, repo, {})
    expect(staged).to include(
      "git_dirty" => true,
      "git_state" => "staged",
      "git_staged_count" => 1,
      "git_unstaged_count" => 0,
      "git_untracked_count" => 0
    )

    # Staged + untracked -> not all staged ("untracked").
    File.write(File.join(repo, "scratch.txt"), "hi\n")
    untracked = described_class.new(members: []).send(:enrich_git_state, repo, {})
    expect(untracked).to include(
      "git_dirty" => true,
      "git_state" => "untracked",
      "git_staged_count" => 1,
      "git_untracked_count" => 1
    )

    # Unstaged tracked modification takes precedence over staged and untracked.
    File.write(File.join(repo, "DOCS.md"), "unstaged\n")
    unstaged = described_class.new(members: []).send(:enrich_git_state, repo, {})
    expect(unstaged).to include(
      "git_dirty" => true,
      "git_state" => "unstaged",
      "git_unstaged_count" => 1
    )

    # Unmerged / conflict entries take highest precedence.
    conflict = described_class.new(members: []).send(:parse_git_status_porcelain, "UU README.md\0 M other.rb\0?? new.rb\0")
    expect(conflict).to eq(
      "git_dirty" => true,
      "git_state" => "conflict",
      "git_staged_count" => 0,
      "git_unstaged_count" => 1,
      "git_untracked_count" => 1,
      "git_conflict_count" => 1
    )
  end

  it "detects linked worktrees, ignores prunable entries, and excludes temporary branch-inspection worktrees" do
    repo = File.join(@tmpdir, "wt-repo")
    linked = File.join(@tmpdir, "wt-linked")
    run_git(repo, "init", "--quiet")
    run_git(repo, "config", "user.email", "kettle-family@example.test")
    run_git(repo, "config", "user.name", "Kettle Family")
    File.write(File.join(repo, "README.md"), "initial\n")
    run_git(repo, "add", ".")
    run_git(repo, "commit", "--quiet", "-m", "Initial")
    run_git(repo, "branch", "-M", "main")
    run_git(repo, "branch", "other")
    run_git(repo, "worktree", "add", "--quiet", linked, "other")

    primary_state = described_class.new(members: []).send(:enrich_git_state, repo, {})
    expect(primary_state).to include("git_worktree" => false, "git_linked_worktrees" => 1, "git_state" => "clean")

    File.write(File.join(linked, "README.md"), "edited in linked\n")
    linked_state = described_class.new(members: []).send(:enrich_git_state, linked, {})
    expect(linked_state).to include("git_worktree" => true, "git_linked_worktrees" => 1, "git_state" => "unstaged")

    # Prunable worktrees are ignored by parse_git_worktree_list.
    parsed = described_class.new(members: []).send(
      :parse_git_worktree_list,
      "worktree /a\nHEAD 111\nbranch refs/heads/main\n\nworktree /b\nHEAD 222\nprunable gitdir file points to non-existent location\n"
    )
    expect(parsed.length).to eq(1)
    expect(parsed.first[:branch]).to eq("main")

    # Branch-stack inspection snapshots real worktrees before adding temporary
    # --detach worktrees, so dirty state on checked-out branches is preserved
    # and temporary worktrees are not counted as user worktrees.
    run_git(repo, "branch", "unmounted")
    File.write(File.join(repo, "README.md"), "staged on main\n")
    run_git(repo, "add", "README.md")
    check = described_class.new(members: [])
    observed = {}
    check.send(:with_branch_worktrees, root: repo, branches: %w[main other unmounted]) do |entries|
      entries.each do |entry|
        observed[entry[:branch]] = check.send(:enrich_git_state, entry[:worktree_root], {}, branch: entry[:branch])
      end
    end

    expect(observed["main"]).to include("git_state" => "staged", "git_worktree" => false, "git_linked_worktrees" => 1)
    expect(observed["other"]).to include("git_state" => "unstaged", "git_worktree" => true, "git_linked_worktrees" => 1)
    expect(observed["unmounted"]).to include("git_worktree" => false, "git_linked_worktrees" => 1)
    expect(observed["unmounted"]).not_to have_key("git_state")
  end

  def changelog_command(member)
    [RbConfig.ruby, Gem.bin_path("kettle-changelog", "kettle-changelog"), "--version", member.version, "--release-state", "--json"]
  rescue Gem::Exception
    [RbConfig.ruby, "-S", "kettle-changelog", "--version", member.version, "--release-state", "--json"]
  end

  def release_state_result(member_name, state = nil, branch: nil, success: true, **state_data)
    state ||= state_data
    Kettle::Family::ReleaseStateResult.new(
      member_name: member_name,
      command: [],
      workdir: member_name,
      status: success ? 0 : 1,
      success: success,
      stdout: "",
      stderr: "",
      elapsed_seconds: 0.0,
      state: state,
      branch: branch
    )
  end

  def status(exitstatus, success)
    instance_double(Process::Status, exitstatus: exitstatus, success?: success)
  end

  def release_state_config(root: @tmpdir, path: nil, release_target_branches: [], shared_changelog: false, changelog_env: {})
    instance_double(
      Kettle::Family::Config,
      root: root,
      path: path,
      release_target_branches: release_target_branches,
      shared_changelog?: shared_changelog,
      changelog_workdir: nil,
      changelog_env: changelog_env,
      release_aggregate_validation_excluded_members: [],
      release_version_series_independent_members: [],
      independent_version_series_member?: false
    )
  end

  def run_git(path, *args)
    FileUtils.mkdir_p(path)
    stdout, stderr, status = Open3.capture3("git", *args, chdir: path)
    raise "git #{args.join(" ")} failed: #{stderr}#{stdout}" unless status.success?

    stdout
  end
end
