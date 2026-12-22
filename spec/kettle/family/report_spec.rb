# frozen_string_literal: true

RSpec.describe Kettle::Family::Report do
  def member(name)
    Kettle::Family::Member.new(name: name, root: "/repo/#{name}", gemspec_path: nil, version_file: nil, version: "1.0.0", dependencies: [])
  end

  def result(member_name, phase: "release_publish", success: true, skipped: false, reason: nil, elapsed_seconds: 1.0, stdout: "", stderr: "")
    Kettle::Family::CommandResult.new(
      member_name,
      phase,
      ["release"],
      "/repo/#{member_name}",
      success ? 0 : 1,
      success,
      stdout,
      stderr,
      elapsed_seconds,
      skipped,
      reason
    )
  end

  it "reports branch-stack template failures and retries by exact unfinished branches" do
    succeeded = result("rubocop-lts", phase: "template", success: true)
    succeeded.branch = "r1_8-even-v0"
    failed = result("rubocop-lts", phase: "template", success: false, reason: "appraisal failed")
    failed.branch = "r2_2-even-v8"
    report = described_class.new(
      family_name: "rubocop-lts",
      order_mode: "dependency",
      members: [member("rubocop-lts")],
      selected_members: [member("rubocop-lts")],
      config_path: nil,
      command: "template",
      results: [succeeded, failed],
      member_release_target_branches: {
        "rubocop-lts" => %w[r1_8-even-v0 r1_9-even-v2 r2_2-even-v8 r2_3-even-v10]
      }
    )

    expect(report.to_text).to include("failed rubocop-lts@r2_2-even-v8 template")
    resume_hint = "kettle-family template --only rubocop-lts@r1_9-even-v2,rubocop-lts@r2_2-even-v8,rubocop-lts@r2_3-even-v10"
    expect(report.to_text).to include("resume: #{resume_hint}")
    expect(report.to_text).not_to include("resume: kettle-family template --only rubocop-lts@r2_2-even-v8")
    expect(report.to_h.dig("summary", "succeeded")).to eq(["rubocop-lts@r1_8-even-v0"])
    expect(report.to_h.dig("summary", "failed")).to eq([
      {"member" => "rubocop-lts@r2_2-even-v8", "phase" => "template", "reason" => "appraisal failed"}
    ])
    expect(report.to_h.dig("summary", "pending")).to eq([
      {"member" => "rubocop-lts@r1_9-even-v2", "phase" => "template", "reason" => "not run after earlier failure"},
      {"member" => "rubocop-lts@r2_3-even-v10", "phase" => "template", "reason" => "not run after earlier failure"}
    ])
    expect(report.to_h.fetch("resume_hints")).to eq([resume_hint])
  end

  it "prints the loaded kettle-family version in text reports" do
    report = described_class.new(
      family_name: "rubocop-lts",
      order_mode: "dependency",
      members: [],
      selected_members: [],
      config_path: nil,
      command: "discover"
    )

    expect(report.to_text.lines.first).to eq("kettle-family: #{Kettle::Family::VERSION}\n")
  end

  it "distinguishes missing GitHub releases from failed and unavailable lookups" do
    report = described_class.new(family_name: "test", order_mode: "dependency", members: [], selected_members: [], config_path: nil, command: "release-state")

    expect(report.send(:release_state_github_release, {"github_release_status" => "missing"})).to eq("missing")
    expect(report.send(:release_state_github_release, {"github_release_status" => "error"})).to eq("error")
    expect(report.send(:release_state_github_release, {})).to eq("unknown")
  end

  it "matches an independent-series member's namespaced GitHub release tag to its released version" do
    report = described_class.new(family_name: "test", order_mode: "dependency", members: [], selected_members: [], config_path: nil, command: "release-state")
    state = {"gem_name" => "kettle-jem", "latest_released" => "8.0.4"}

    expect(report.send(:release_state_github_release, state.merge("github_latest_release" => "kettle-jem-v8.0.4"))).to eq("kettle-jem-v8.0.4")
    expect(report.send(:release_state_github_release, state.merge("github_latest_release" => "kettle-jem-v8.0.3"))).to eq("🔴 kettle-jem-v8.0.3")
    expect(report.send(:release_state_github_release, state.merge("github_latest_release" => "v8.0.4"))).to eq("v8.0.4")
    expect(report.send(:release_state_github_release, state.merge("github_latest_release" => "other-gem-v8.0.4"))).to eq("🔴 other-gem-v8.0.4")
  end

  it "tracks every command that reports selected member results" do
    expected = (
      Kettle::Family::CLI::WORKFLOW_COMMANDS +
      %w[add-changelog bump bump-version clean-blockers clean-installed clean-unreleased install reconcile-releases release-state]
    ).sort

    expect(described_class::MEMBER_RESULT_COMMANDS.sort).to eq(expected)
  end

  it "prints redundant shared-family cells once without hiding independent members or JSON state" do
    results = %w[alpha beta independent].map do |name|
      state = {"version" => "1.0.0", "latest_released" => "1.0.0", "latest_changelog_version" => "1.0.0", "current_branch" => "main", "github_latest_release" => "v1.0.0", "ahead" => 5, "behind" => 0}
      state["shared_changelog_root"] = "/repo" unless name == "independent"
      Kettle::Family::ReleaseStateResult.new(member_name: name, command: [], workdir: "/repo/#{name}", status: 0, success: true, stdout: "", stderr: "", elapsed_seconds: 0, state: state)
    end
    report = described_class.new(family_name: "example", order_mode: "dependency", members: [], selected_members: [], config_path: nil, command: "release-state", results: results)

    text = report.to_text
    expect(text).to include("br: main")
    expect(text).to include("-: shared family value reported on the first matching cohort row")
    alpha = text.lines.find { |line| line.strip.start_with?("alpha ") }.split
    beta = text.lines.find { |line| line.strip.start_with?("beta ") }.split
    independent = text.lines.find { |line| line.strip.start_with?("independent ") }.split
    expect(alpha).to eq(%w[alpha 1.0.0 ← ← ← ^5 -])
    expect(beta).to eq(%w[beta 1.0.0 ← ← ← - -])
    expect(independent).to eq(%w[independent 1.0.0 ← ← ← ^5 -])
    expect(results[1].state.fetch("github_latest_release")).to eq("v1.0.0")
  end

  it "renders release-state results with a branch column, br header for non-default checkouts, version chaining, and T(n) when lag exists" do
    result = Kettle::Family::ReleaseStateResult.new(
      member_name: "rubocop-lts",
      command: ["internal", "release-state"],
      workdir: "/repo/rubocop-lts",
      status: 0,
      success: true,
      stdout: "",
      stderr: "",
      elapsed_seconds: 0.1,
      state: {
        "gem_name" => "rubocop-lts",
        "current_branch" => "feature/release-state-compaction",
        "version" => "24.2.0",
        "latest_released" => "24.2.0",
        "github_latest_release" => "v24.2.0",
        "transfer_changelog_lag" => 2,
        "transfer_changelog_total" => 9,
        "transfer_changelog_applicable" => 6,
        "transfer_changelog_excluded_present" => 1,
        "latest_changelog_version" => "24.2.0",
        "unreleased_entries" => false,
        "prepared_release_pending" => true,
        "pending_release" => true,
        "bump_release_pending" => false
      },
      branch: "r3_2-even-v24"
    )

    report = described_class.new(
      family_name: "rubocop-lts",
      order_mode: "dependency",
      members: [],
      selected_members: [],
      config_path: nil,
      command: "release-state",
      results: [result]
    )

    text = report.to_text

    expect(text).to include("legend:")
    expect(text).to include("versions: V.rb, ch (changelog), rel (RubyGems), GH (GitHub); ← matches column to left")
    expect(text).to include("state: bump (unrel at rel), unrel (unreleased entries), prep (ready to publish), prep+ (prep + unrel), - (clean)")
    expect(text).to include("br: checkout branch (- main)")
    expect(text).to include("T(n): filter-aware kettle-jem transfer changelog lag")
    expect(text).to include("branch")
    expect(text).to include("T(9)")
    expect(text).to include("2/6 x1")
    expect(text).to include("r3_2-even-v24")
    expect(text).to include("feature/re")
    expect(text).not_to include("feature/release-state-compaction")
    expect(text).to include("rubocop-lts")
    header = text.lines.find { |line| line.include?("gem") && line.include?("V.rb") }
    expect(header.split).to eq(%w[branch gem br V.rb ch rel GH T(9) git state])
    row = text.lines.find { |line| line.include?("rubocop-lts") && line.include?("24.2.0") }
    expect(row).to include("24.2.0", "←", "2/6 x1", "prep")
  end

  it "chains version columns with left arrows, collapses mixed checkout branches, and supports ANSI coloring" do
    rows = [
      ["synced", {"current_branch" => "main", "version" => "2.0.3", "latest_changelog_version" => "2.0.3", "latest_released" => "2.0.3", "github_latest_release" => "v2.0.3", "ahead" => 0, "behind" => 0, "git_state" => "clean", "ci_state" => "P"}],
      ["bumped", {"current_branch" => "feat/ci-slice", "version" => "4.0.3", "latest_changelog_version" => "4.0.2", "latest_released" => "4.0.2", "github_latest_release" => "v4.0.2", "ahead" => 3, "behind" => 0, "git_state" => "unstaged", "unreleased_entries" => true, "ci_state" => "R"}],
      ["prepared", {"current_branch" => "main", "version" => "1.2.4", "latest_changelog_version" => "1.2.4", "latest_released" => "1.2.3", "github_latest_release" => "v1.2.3", "ahead" => 1, "behind" => 0, "git_state" => "clean", "prepared_release_pending" => true, "unreleased_entries" => true, "ci_state" => "F"}],
      ["unreleased-gem", {"current_branch" => "main", "version" => "0.1.0", "latest_changelog_version" => nil, "latest_released" => nil, "github_release_status" => "missing", "ahead" => 1, "behind" => 0, "git_state" => "conflict", "bump_release_pending" => true, "unreleased_entries" => true, "ci_state" => "U"}],
      ["errored", {"current_branch" => "main", "version" => "0.2.0", "latest_changelog_version" => "0.2.0", "latest_released" => "0.2.0", "github_release_status" => "error", "ahead" => 0, "behind" => 0, "git_state" => "clean", "pending_release" => true, "ci_state" => "?"}]
    ].map do |name, state|
      Kettle::Family::ReleaseStateResult.new(member_name: name, command: [], workdir: "/repo/#{name}", status: 0, success: true, stdout: "", stderr: "", elapsed_seconds: 0.0, state: {"gem_name" => name}.merge(state))
    end
    report = described_class.new(family_name: "example", order_mode: "dependency", members: [], selected_members: [], config_path: nil, command: "release-state", results: rows)

    plain = report.to_text
    expect(plain).not_to include("\e[")
    expect(plain).not_to include("T(")
    header = plain.lines.find { |line| line.include?("gem") && line.include?("V.rb") }
    expect(header.split).to eq(%w[gem br V.rb ch rel GH git state CI])
    expect(plain.lines.find { |line| line.strip.start_with?("synced ") }.split).to eq(%w[synced - 2.0.3 ← ← ← - - ✅])
    expect(plain.lines.find { |line| line.strip.start_with?("bumped ") }.split).to eq(%w[bumped feat/ci-sl 4.0.3 4.0.2 ← ← ^3 * unrel ⏳])
    expect(plain.lines.find { |line| line.strip.start_with?("prepared ") }.split).to eq(%w[prepared - 1.2.4 ← 1.2.3 ← ^1 prep+ ❌])
    expect(plain.lines.find { |line| line.strip.start_with?("unreleased-gem ") }.split).to eq(%w[unreleased-gem - 0.1.0 none unknown missing ^1 ! bump 🔼])
    expect(plain.lines.find { |line| line.strip.start_with?("errored ") }.split).to eq(%w[errored - 0.2.0 ← ← error - pend ❓])

    colored = report.to_text(color: true)
    expect(colored).to include("\e[2m←\e[0m")
    expect(colored).to include("\e[31mmissing\e[0m")
    expect(colored).to include("\e[32mprep+\e[0m")
    expect(colored).to include("\e[33mbump\e[0m")
    expect(colored).to include("\e[36munrel\e[0m")
    expect(colored.gsub(/\e\[[0-9;]*m/, "")).to eq(plain)
  end

  it "marks GitHub release values that do not match the RubyGems release" do
    result = Kettle::Family::ReleaseStateResult.new(
      member_name: "alpha",
      command: ["internal", "release-state"],
      workdir: "/repo/alpha",
      status: 0,
      success: true,
      stdout: "",
      stderr: "",
      elapsed_seconds: 0.1,
      state: {
        "gem_name" => "alpha",
        "current_branch" => "main",
        "version" => "1.2.4",
        "latest_released" => "1.2.3",
        "github_latest_release" => "v1.2.2",
        "latest_changelog_version" => "1.2.4",
        "unreleased_entries" => true,
        "prepared_release_pending" => false,
        "pending_release" => true,
        "bump_release_pending" => false
      }
    )
    report = described_class.new(
      family_name: "kettle-dev",
      order_mode: "dependency",
      members: [],
      selected_members: [],
      config_path: nil,
      command: "release-state",
      results: [result]
    )

    expect(report.to_text).to include("🔴 v1.2.2")
  end

  it "renders compact git states and omits wt, T(n), and uniform br when not needed" do
    rows = [
      ["clean-gem", {"ahead" => 0, "behind" => 0, "git_state" => "clean"}],
      ["staged-gem", {"ahead" => 2, "behind" => 0, "git_state" => "staged"}],
      ["untracked-gem", {"ahead" => 1, "behind" => 0, "git_state" => "untracked"}],
      ["unstaged-gem", {"ahead" => 3, "behind" => 1, "remote_ahead" => 2, "git_state" => "unstaged"}],
      ["conflict-gem", {"ahead" => 1, "behind" => 2, "git_state" => "conflict"}],
      ["new-gem", {"git_state" => "unstaged"}]
    ].map do |name, state|
      Kettle::Family::ReleaseStateResult.new(
        member_name: name,
        command: [],
        workdir: "/repo/#{name}",
        status: 0,
        success: true,
        stdout: "",
        stderr: "",
        elapsed_seconds: 0.0,
        state: {"gem_name" => name, "current_branch" => "main", "version" => "1.0.0"}.merge(state)
      )
    end
    report = described_class.new(family_name: "example", order_mode: "dependency", members: [], selected_members: [], config_path: nil, command: "release-state", results: rows)

    text = report.to_text

    expect(text).to include("br: main")
    expect(text).to include("git: ^ahead vbehind the release tag, ignoring release-flow chore(checksums)/chore(release) commits (remote in parens if different), and dirty (+ staged, ? untracked, * unstaged, ! conflict); - clean")
    expect(text).not_to include("wt: linked git worktrees")
    expect(text).not_to include("T(")
    expect(text.lines.find { |line| line.strip.start_with?("clean-gem ") }.split).to eq(%w[clean-gem 1.0.0 none unknown unknown - -])
    expect(text.lines.find { |line| line.include?("staged-gem") }).to include("^2 +")
    expect(text.lines.find { |line| line.include?("untracked-gem") }).to include("^1 ?")
    expect(text.lines.find { |line| line.include?("unstaged-gem") }).to include("^3(2) v1 *")
    expect(text.lines.find { |line| line.include?("conflict-gem") }).to include("^1 v2 !")
    expect(text.lines.find { |line| line.include?("new-gem") }).to include("unknown *")
  end

  it "renders the conditional wt column and deduplicates it across shared-changelog cohorts" do
    rows = [
      ["alpha", {"ahead" => 1, "behind" => 0, "git_state" => "clean", "git_worktree" => false, "git_linked_worktrees" => 2, "shared_changelog_root" => "/repo"}],
      ["beta", {"ahead" => 1, "behind" => 0, "git_state" => "clean", "git_worktree" => false, "git_linked_worktrees" => 2, "shared_changelog_root" => "/repo"}],
      ["solo-wt", {"ahead" => 0, "behind" => 0, "git_state" => "staged", "git_worktree" => true, "git_linked_worktrees" => 1}],
      ["multi-wt", {"ahead" => 0, "behind" => 0, "git_state" => "unstaged", "git_worktree" => true, "git_linked_worktrees" => 3}],
      ["plain", {"ahead" => 0, "behind" => 0, "git_state" => "clean", "git_worktree" => false, "git_linked_worktrees" => 0}]
    ].map do |name, state|
      Kettle::Family::ReleaseStateResult.new(
        member_name: name,
        command: [],
        workdir: "/repo/#{name}",
        status: 0,
        success: true,
        stdout: "",
        stderr: "",
        elapsed_seconds: 0.0,
        state: {
          "gem_name" => name,
          "current_branch" => "main",
          "version" => "1.0.0",
          "latest_released" => "1.0.0",
          "latest_changelog_version" => "1.0.0",
          "github_latest_release" => "v1.0.0",
          "unreleased_entries" => false
        }.merge(state)
      )
    end
    report = described_class.new(family_name: "example", order_mode: "dependency", members: [], selected_members: [], config_path: nil, command: "release-state", results: rows)

    text = report.to_text
    header = text.lines.find { |line| line.include?("gem") && line.include?("V.rb") }
    expect(header.split).to eq(%w[gem V.rb ch rel GH git wt state])
    expect(text).to include("wt: linked git worktrees (- none, N count, @ inside linked worktree, @+N inside one with N others)")

    expect(text.lines.find { |line| line.strip.start_with?("alpha ") }.split).to eq(%w[alpha 1.0.0 ← ← ← ^1 2 -])
    expect(text.lines.find { |line| line.strip.start_with?("beta ") }.split).to eq(%w[beta 1.0.0 ← ← ← - - -])
    expect(text.lines.find { |line| line.strip.start_with?("solo-wt ") }.split).to eq(%w[solo-wt 1.0.0 ← ← ← + @ -])
    expect(text.lines.find { |line| line.strip.start_with?("multi-wt ") }.split).to eq(%w[multi-wt 1.0.0 ← ← ← * @+2 -])
    expect(text.lines.find { |line| line.strip.start_with?("plain ") }.split).to eq(%w[plain 1.0.0 ← ← ← - - -])
  end

  it "renders the CI column and legend in release-state reports when ci_state is present" do
    rows = [
      ["pass-gem", "P"],
      ["run-gem", "R"],
      ["fail-gem", "F"],
      ["unpushed-gem", "U"],
      ["na-gem", "-"]
    ].map do |name, ci_state|
      Kettle::Family::ReleaseStateResult.new(
        member_name: name,
        command: [],
        workdir: "/repo/#{name}",
        status: 0,
        success: true,
        stdout: "",
        stderr: "",
        elapsed_seconds: 0.0,
        state: {
          "gem_name" => name,
          "current_branch" => "main",
          "version" => "1.0.0",
          "latest_released" => "1.0.0",
          "latest_changelog_version" => "1.0.0",
          "github_latest_release" => "v1.0.0",
          "unreleased_entries" => false,
          "ci_state" => ci_state
        }
      )
    end
    report = described_class.new(family_name: "example", order_mode: "dependency", members: [], selected_members: [], config_path: nil, command: "release-state", results: rows)

    text = report.to_text
    header = text.lines.find { |line| line.include?("gem") && line.include?("V.rb") }
    expect(header.split).to eq(%w[gem V.rb ch rel GH git state CI])
    expect(text).to include("CI: GitHub Actions snapshot (✅ pass, ⏳ run, ❌ fail, 🔼 unpushed, ❓ error, - n/a)")
    expect(text.lines.find { |line| line.strip.start_with?("pass-gem ") }.split.last).to eq("✅")
    expect(text.lines.find { |line| line.strip.start_with?("run-gem ") }.split.last).to eq("⏳")
    expect(text.lines.find { |line| line.strip.start_with?("fail-gem ") }.split.last).to eq("❌")
    expect(text.lines.find { |line| line.strip.start_with?("unpushed-gem ") }.split.last).to eq("🔼")
    expect(text.lines.find { |line| line.strip.start_with?("na-gem ") }.split.last).to eq("-")
  end

  it "renders member-local release target branches" do
    report = described_class.new(
      family_name: "rubocop-lts",
      order_mode: "dependency",
      members: [],
      selected_members: [],
      config_path: nil,
      command: "release",
      member_release_target_branches: {"rubocop-lts" => ["r1", "r2"]}
    )

    expect(report.to_text).to include("member release targets:\n  rubocop-lts: r1, r2")
    expect(report.to_h.fetch("member_release_target_branches")).to eq("rubocop-lts" => ["r1", "r2"])
  end

  it "renders release wave markers separately from command results" do
    wave = Kettle::Family::CommandResult.new(
      "wave 1",
      "release_wave",
      ["internal", "release-wave"],
      "/repo",
      0,
      true,
      "alpha, gamma",
      "",
      0.0,
      false,
      "jobs=2 total=2"
    )
    release = Kettle::Family::CommandResult.new(
      "alpha",
      "release_build",
      ["bundle", "exec", "kettle-release"],
      "/repo/alpha",
      0,
      true,
      "",
      "",
      1.0,
      false,
      nil
    )
    report = described_class.new(
      family_name: "rubocop-lts",
      order_mode: "dependency",
      members: [],
      selected_members: [],
      config_path: nil,
      command: "release",
      results: [wave, release]
    )

    text = report.to_text

    expect(text).to include("release waves:\n  wave 1: alpha, gamma (jobs=2 total=2)")
    expect(text).to include("results:\n  ok alpha release_build")
    expect(text).not_to include("ok wave 1 release_wave")
  end

  it "summarizes failed template NDJSON without dumping the raw event stream" do
    selected_member = member("alpha")
    stdout = [
      JSON.generate(event_version: 1, type: "phase_start", phase: "install", status: "started"),
      JSON.generate(event_version: 1, type: "diagnostic", message: "bundle install failed"),
      JSON.generate(event_version: 1, type: "summary", changed_count: 3)
    ].join("\n")
    template_result = Kettle::Family::CommandResult.new(
      "alpha",
      "template",
      ["kettle-jem", "install", "--events"],
      "/repo/alpha",
      1,
      false,
      stdout,
      "Bundler::GitError\n",
      1.0,
      false,
      "command failed"
    )
    report = described_class.new(
      family_name: "rubocop-lts",
      order_mode: "dependency",
      members: [selected_member],
      selected_members: [selected_member],
      config_path: nil,
      command: "template",
      results: [template_result]
    )

    text = report.to_text

    expect(text).to include("diagnostic: bundle install failed")
    expect(text).to include("template event stream omitted from text report")
    expect(text).to include("Bundler::GitError")
    expect(text).to include("3 files changed")
    expect(text).not_to include("\"event_version\"")
    expect(text).not_to include("\"phase_start\"")
  end

  it "strips interleaved test_progress NDJSON lines from test stdout in the text report" do
    selected_member = member("alpha")
    stdout = [
      "11 processes for 57 specs, ~ 5 specs per process",
      ".",
      JSON.generate(kind: "tick", source: "turbo_tests2", examples: 1, failures: 0, pending: 0, elapsed: 1.26, type: "test_progress", event_version: 1),
      "...",
      JSON.generate(kind: "final", source: "turbo_tests2", examples: 4, failures: 0, pending: 0, elapsed: 2.0, type: "test_progress", event_version: 1),
      "4 examples, 0 failures"
    ].join("\n") + "\n"
    test_result = Kettle::Family::CommandResult.new(
      "alpha",
      "test",
      ["bundle", "exec", "kettle-test"],
      "/repo/alpha",
      0,
      true,
      stdout,
      "",
      2.0,
      false,
      nil
    )
    report = described_class.new(
      family_name: "structuredmerge-ruby",
      order_mode: "dependency",
      members: [selected_member],
      selected_members: [selected_member],
      config_path: nil,
      command: "test",
      results: [test_result]
    )

    text = report.to_text

    expect(text).to include("11 processes for 57 specs, ~ 5 specs per process")
    expect(text).to include("4 examples, 0 failures")
    expect(text).not_to include('"test_progress"')
    expect(text).not_to include('"event_version"')
  end

  it "summarizes failed template preparation NDJSON without dumping the raw event stream" do
    selected_member = member("alpha")
    stdout = [
      JSON.generate(event_version: 1, type: "phase_start", phase: "facts", status: "started"),
      JSON.generate(event_version: 1, type: "diagnostic", message: "cannot load such file -- ast/merge/file_analyzable")
    ].join("\n")
    prepare_result = Kettle::Family::CommandResult.new(
      "alpha",
      "prepare_template_dependencies",
      ["bundle", "exec", "kettle-jem", "prepare", "--events"],
      "/repo/alpha",
      1,
      false,
      stdout,
      "LoadError: cannot load such file -- ast/merge/file_analyzable\n",
      1.0,
      false,
      "command failed"
    )
    report = described_class.new(
      family_name: "rubocop-lts",
      order_mode: "dependency",
      members: [selected_member],
      selected_members: [selected_member],
      config_path: nil,
      command: "template",
      results: [prepare_result]
    )

    text = report.to_text

    expect(text).to include("diagnostic: cannot load such file -- ast/merge/file_analyzable")
    expect(text).to include("template event stream omitted from text report")
    expect(text).to include("LoadError: cannot load such file -- ast/merge/file_analyzable")
    expect(text).not_to include("\"event_version\"")
    expect(text).not_to include("\"phase_start\"")
  end

  it "counts unique template changed files across duplicate NDJSON summaries" do
    selected_member = member("alpha")
    stdout = [
      JSON.generate(event_version: 1, type: "summary", changed_files: ["Gemfile", "Rakefile"], changed_count: 2),
      JSON.generate(event_version: 1, type: "summary", changed_files: ["Gemfile", "Rakefile", ".yard-lint.yml"], changed_count: 3),
      JSON.generate(event_version: 1, type: "summary", changed_files: ["Rakefile", ".yard-lint.yml"], changed_count: 2)
    ].join("\n")
    template_result = Kettle::Family::CommandResult.new(
      "alpha",
      "template",
      ["kettle-jem", "install", "--events"],
      "/repo/alpha",
      0,
      true,
      stdout,
      "",
      1.0,
      false,
      nil
    )
    report = described_class.new(
      family_name: "rubocop-lts",
      order_mode: "dependency",
      members: [selected_member],
      selected_members: [selected_member],
      config_path: nil,
      command: "template",
      results: [template_result]
    )

    text = report.to_text

    expect(text).to include("3 files changed")
    expect(text).not_to include("7 files changed")
  end

  it "reports checksum hits and unchanged template files from NDJSON summaries" do
    selected_member = member("alpha")
    stdout = JSON.generate(
      event_version: 1,
      type: "summary",
      changed_count: 3,
      checksum_hit_count: 17,
      checksum_protected_count: 2,
      unchanged_count: 12
    )
    template_result = Kettle::Family::CommandResult.new(
      "alpha", "template", ["kettle-jem", "install", "--events"], "/repo/alpha",
      0, true, stdout, "", 1.0, false, nil
    )
    report = described_class.new(
      family_name: "rubocop-lts", order_mode: "dependency", members: [selected_member],
      selected_members: [selected_member], config_path: nil, command: "template", results: [template_result]
    )

    text = report.to_text

    expect(text).to include("17 checksum hits")
    expect(text).to include("2 checksum-protected changes")
    expect(text).to include("12 unchanged")
    expect(text).to include("3 files changed")
  end

  it "uses the last template changed count when NDJSON summaries omit changed files" do
    selected_member = member("alpha")
    stdout = [
      JSON.generate(event_version: 1, type: "summary", changed_count: 2),
      JSON.generate(event_version: 1, type: "summary", changed_count: 3)
    ].join("\n")
    template_result = Kettle::Family::CommandResult.new(
      "alpha",
      "template",
      ["kettle-jem", "install", "--events"],
      "/repo/alpha",
      0,
      true,
      stdout,
      "",
      1.0,
      false,
      nil
    )
    report = described_class.new(
      family_name: "rubocop-lts",
      order_mode: "dependency",
      members: [selected_member],
      selected_members: [selected_member],
      config_path: nil,
      command: "template",
      results: [template_result]
    )

    text = report.to_text

    expect(text).to include("3 files changed")
    expect(text).not_to include("5 files changed")
  end

  it "summarizes failed release NDJSON without dumping the raw event stream" do
    selected_member = member("alpha")
    stdout = [
      JSON.generate(event_version: 1, type: "run_start", command: "release"),
      JSON.generate(event_version: 1, type: "diagnostic", kind: "remote_fetch", message: "cb unavailable"),
      JSON.generate(event_version: 1, type: "summary", status: "failed", error_message: "Command failed")
    ].join("\n")
    result = Kettle::Family::CommandResult.new(
      "alpha",
      "release_publish",
      ["bundle", "exec", "kettle-release", "--events"],
      "/repo/alpha",
      1,
      false,
      stdout,
      "",
      1.0,
      false,
      "command failed"
    )
    report = described_class.new(
      family_name: "kettle-dev",
      order_mode: "dependency",
      members: [selected_member],
      selected_members: [selected_member],
      config_path: nil,
      command: "release",
      release_mode: "publish",
      results: [result]
    )

    text = report.to_text

    expect(text).to include("diagnostic: cb unavailable")
    expect(text).to include("summary: failed: Command failed")
    expect(text).to include("release event stream omitted from text report")
    expect(text).not_to include("\"event_version\"")
    expect(text).not_to include("\"run_start\"")
  end

  def streamed_failure_report(stdout)
    selected_member = member("alpha")
    result = Kettle::Family::CommandResult.new(
      "alpha", "release_publish", ["bundle", "exec", "kettle-release"], "/repo/alpha", 1, false,
      stdout, "", 1.0, false, "command failed", nil, true, "/repo/alpha/tmp/release_publish.log"
    )
    described_class.new(
      family_name: "kettle-dev", order_mode: "dependency", members: [selected_member],
      selected_members: [selected_member], config_path: nil, command: "release",
      release_mode: "publish", results: [result]
    )
  end

  it "reports the root-cause error header, not a backtrace frame, and attaches a known fix" do
    stdout = <<~TEXT
      bundler: failed to load command: kettle-test (/gems/bin/kettle-test)
      /gems/bundler-4.1.0/lib/bundler/source/metadata.rb:14:in 'block in Bundler::Source::Metadata#specs': The running version of Bundler (4.1.0) does not match the version of the specification installed for it (4.1.1). Reinstalling Ruby from scratch should fix the problem. (Bundler::CorruptBundlerInstallError)
      \tfrom /gems/bundler-4.1.0/lib/bundler/friendly_errors.rb:118:in 'Bundler.with_friendly_errors'
      kettle-changelog: unexpected error: RuntimeError: Failed to get coverage data: bundle exec kettle-test failed
      /gems/bundler-4.1.0/lib/bundler/friendly_errors.rb:118:in 'Bundler.with_friendly_errors'
    TEXT

    text = streamed_failure_report(stdout).to_text

    expect(text).to include("summary: Bundler::CorruptBundlerInstallError: The running version of Bundler (4.1.0) does not match")
    expect(text).not_to include("summary: /gems/bundler-4.1.0/lib/bundler/friendly_errors.rb")
    expect(text).to include("recommended fix: kettle-family update-bundler --execute")
  end

  it "never picks a backtrace frame as the summary even when it matches the failure words" do
    stdout = <<~TEXT
      Something exploded: build failed for alpha
      /gems/bundler-4.1.0/lib/bundler/friendly_errors.rb:118:in 'Bundler.with_friendly_errors'
      /gems/bundler-4.1.0/exe/bundle:20:in '<top (required)>'
    TEXT

    text = streamed_failure_report(stdout).to_text

    expect(text).to include("summary: Something exploded: build failed for alpha")
    expect(text).not_to include("summary: /gems")
  end

  it "summarizes streamed failure output without replaying the transcript" do
    selected_member = member("alpha")
    stdout = <<~TEXT
      == kettle-release v2.3.8 ==
      Running pre-release checks via kettle-pre-release...
      GitHub Actions SHA pin validation failed
      Recommended fix: kettle-gha-pins --write --upgrade major
      kettle-release: exited (status=1, msg=GitHub Actions SHA pin validation failed)
    TEXT
    result = Kettle::Family::CommandResult.new(
      "alpha",
      "release_publish",
      ["bundle", "exec", "kettle-release"],
      "/repo/alpha",
      1,
      false,
      stdout,
      "",
      1.0,
      false,
      "command failed",
      nil,
      true,
      "/repo/alpha/tmp/kettle-family/release/alpha-release_publish.log"
    )
    report = described_class.new(
      family_name: "kettle-dev",
      order_mode: "dependency",
      members: [selected_member],
      selected_members: [selected_member],
      config_path: nil,
      command: "release",
      release_mode: "publish",
      results: [result]
    )

    text = report.to_text

    expect(text).to include("summary: kettle-release: exited (status=1, msg=GitHub Actions SHA pin validation failed)")
    expect(text).to include("recommended fix: kettle-gha-pins --write --upgrade major")
    expect(text).to include("log: /repo/alpha/tmp/kettle-family/release/alpha-release_publish.log")
    expect(text).to include("output: omitted because it was already streamed")
    expect(text).not_to include("Running pre-release checks via kettle-pre-release")
    expect(report.to_h.fetch("results").first.fetch("output_streamed")).to be(true)
    expect(report.to_h.fetch("results").first.fetch("log_path")).to eq("/repo/alpha/tmp/kettle-family/release/alpha-release_publish.log")
  end

  it "reports unique pin updates without dumping discovery payloads or event streams" do
    selected_member = member("alpha")
    discovery = result("alpha", phase: "gha_sha_pins_list", stdout: '{"pins":[{"path":"many files"}]}')
    update = result("alpha", phase: "gha-sha-pins", stdout: %( {"event_version":1,"type":"gha_sha_pins_summary","updates":2}\n), stderr: <<~OUTPUT)
      kettle-gha-pins report
      Outdated actions (2):
      Action Current Latest Location Reason
      actions/checkout v4 v5 /repo/a.yml:1 upgrade
      actions/checkout v4 v5 /repo/b.yml:1 upgrade

      Planned changes (2):
    OUTPUT
    report = described_class.new(
      family_name: "family", order_mode: "dependency", members: [selected_member],
      selected_members: [selected_member], config_path: nil, command: "gha-sha-pins",
      results: [discovery, update]
    )

    text = report.to_text
    expect(text).to include("alpha: actions/checkout v4 -> v5")
    expect(text.scan("actions/checkout").length).to eq(1)
    expect(text).not_to include("many files", "event_version", "Planned changes")
  end

  it "keeps centralized action-pin JSON in its log instead of the text report" do
    selected_member = member("alpha")
    payload = JSON.generate(
      "repositories" => Array.new(40) { |index| {"repository" => "actions/cache", "ref" => index.to_s} }
    )
    list_result = Kettle::Family::CommandResult.new(
      "alpha",
      "gha_sha_pins_list",
      ["bundle", "exec", "kettle-gha-pins", "--list"],
      "/repo/alpha",
      0,
      true,
      payload,
      "",
      1.0,
      false,
      nil,
      nil,
      false,
      "/repo/tmp/kettle-family/gha-sha-pins-list.log"
    )
    review_result = Kettle::Family::CommandResult.new(
      "alpha",
      "gha_sha_pins_review",
      ["bundle", "exec", "kettle-gha-pins", "--review"],
      "/repo/alpha",
      1,
      false,
      payload,
      "kettle-gha-pins: GitHub refresh timed out for codecov/codecov-action",
      1.0,
      false,
      "command failed",
      nil,
      false,
      "/repo/tmp/kettle-family/gha-sha-pins-review.log"
    )
    report = described_class.new(
      family_name: "kettle-dev",
      order_mode: "dependency",
      members: [selected_member],
      selected_members: [selected_member],
      config_path: nil,
      command: "release",
      release_mode: "publish",
      results: [list_result, review_result]
    )

    text = report.to_text

    expect(text).not_to include('"repositories"')
    expect(text).not_to include('"ref"')
    expect(text).to include("log: /repo/tmp/kettle-family/gha-sha-pins-review.log")
    expect(text).to include("kettle-gha-pins: GitHub refresh timed out for codecov/codecov-action")
  end

  it "uses the last useful streamed line when no explicit failure line is present" do
    selected_member = member("alpha")
    result = Kettle::Family::CommandResult.new(
      "alpha",
      "release_publish",
      ["bundle", "exec", "kettle-release"],
      "/repo/alpha",
      1,
      false,
      "Fetching metadata\nCould not find json-2.21.2 in locally installed gems\n",
      "",
      1.0,
      false,
      "command failed",
      nil,
      true
    )
    report = described_class.new(
      family_name: "kettle-dev",
      order_mode: "dependency",
      members: [selected_member],
      selected_members: [selected_member],
      config_path: nil,
      command: "release",
      release_mode: "publish",
      results: [result]
    )

    expect(report.to_text).to include("summary: Could not find json-2.21.2 in locally installed gems")
  end

  it "prints a release log path for failed release commands with no captured output" do
    selected_member = member("alpha")
    result = Kettle::Family::CommandResult.new(
      "alpha",
      "release_publish",
      ["bundle", "exec", "kettle-release"],
      "/repo/alpha",
      1,
      false,
      "",
      "",
      1.0,
      false,
      "command failed",
      nil,
      false,
      "/repo/alpha/tmp/kettle-family/release/alpha-release_publish.log"
    )
    report = described_class.new(
      family_name: "kettle-dev",
      order_mode: "dependency",
      members: [selected_member],
      selected_members: [selected_member],
      config_path: nil,
      command: "release",
      release_mode: "publish",
      results: [result]
    )

    expect(report.to_text).to include("log: /repo/alpha/tmp/kettle-family/release/alpha-release_publish.log")
  end

  it "uses a full release resume hint for failed publish releases" do
    result = Kettle::Family::CommandResult.new(
      "rubocop-ruby3_2",
      "release_publish",
      ["bundle", "exec", "kettle-release"],
      "/repo/rubocop-ruby3_2",
      1,
      false,
      "",
      "CI failed",
      1.0,
      false,
      "Workflow failed"
    )
    report = described_class.new(
      family_name: "rubocop-lts",
      order_mode: "dependency",
      members: [],
      selected_members: [],
      config_path: nil,
      command: "release",
      release_mode: "publish",
      results: [result]
    )

    expect(report.to_text).to include("resume: kettle-family release --execute --publish --only rubocop-ruby3_2")
    expect(report.to_text).not_to include("--start-at rubocop-ruby3_2")
    expect(report.to_h.fetch("resume_hint")).to eq("kettle-family release --execute --publish --only rubocop-ruby3_2")
  end

  it "retries family-root bundle failures without an invalid member selector" do
    failed = result("structuredmerge-ruby", phase: "family_root_bup", success: false, reason: "bundle update failed")
    selected_member = member("alpha")
    report = described_class.new(
      family_name: "structuredmerge-ruby",
      order_mode: "dependency",
      members: [selected_member],
      selected_members: [selected_member],
      config_path: nil,
      command: "bup",
      results: [failed]
    )

    expect(report.to_h.fetch("resume_hint")).to eq("kettle-family bup")
    expect(report.to_text).to include("resume: kettle-family bup")
    expect(report.to_text).not_to include("--start-at structuredmerge-ruby")
  end

  it "uses the child release step for a member-scoped publish retry" do
    failed = result("alpha", success: false, reason: "OTP failed")
    failed.resume_step = 15
    report = described_class.new(
      family_name: "example",
      order_mode: "dependency",
      members: [member("alpha")],
      selected_members: [member("alpha")],
      config_path: nil,
      command: "release",
      release_mode: "publish",
      results: [failed]
    )

    expect(report.to_text).to include("resume: kettle-family release --execute --publish --only alpha --start-step 15")
    expect(report.to_h.fetch("resume_hints")).to eq(["kettle-family release --execute --publish --only alpha --start-step 15"])
  end

  it "does not point a family changelog failure at its already released anchor member" do
    changelog = result("anchor", success: false, reason: "coverage failed")
    changelog.phase = "family_changelog"
    members = %w[anchor beta gamma].map { |n| member(n) }
    report = described_class.new(
      family_name: "example", order_mode: "dependency", members: members, selected_members: members,
      config_path: nil, command: "release", release_mode: "publish", results: [changelog]
    )

    expect(report.to_h.fetch("resume_hints")).to eq(["kettle-family release --execute --publish --only beta,gamma"])
  end

  it "merges release failures sharing a resume step into one --only hint" do
    a = result("alpha", success: false, reason: "OTP failed")
    b = result("beta", success: false, reason: "build failed")
    c = result("gamma", success: false, reason: "OTP failed")
    a.resume_step = 15
    c.resume_step = 15
    members = %w[alpha beta gamma].map { |n| member(n) }
    report = described_class.new(
      family_name: "example", order_mode: "dependency", members: members, selected_members: members,
      config_path: nil, command: "release", release_mode: "publish", results: [a, b, c]
    )

    expect(report.to_h.fetch("resume_hints")).to eq([
      "kettle-family release --execute --publish --only alpha,gamma --start-step 15",
      "kettle-family release --execute --publish --only beta"
    ])
  end

  it "replays relevant release options in member-scoped publish retries" do
    failed = result("alpha", success: false, reason: "OTP failed")
    failed.resume_step = 15
    report = described_class.new(
      family_name: "example",
      order_mode: "dependency",
      members: [member("alpha")],
      selected_members: [member("alpha")],
      config_path: nil,
      command: "release",
      release_mode: "publish",
      release_resume_arguments: ["--secrets-provider", "op", "--skip-ci", "--env", "RELEASE_CHANNEL=stable"],
      results: [failed]
    )

    expect(report.to_h.fetch("resume_hint")).to eq("kettle-family release --execute --publish --secrets-provider op --skip-ci --env RELEASE_CHANNEL=stable --only alpha --start-step 15")
  end

  it "preserves --start-step 10 in per-result and final resume hints when CI monitoring times out" do
    failed = result(
      "kettle-paths",
      success: false,
      reason: "command failed",
      stdout: [
        JSON.generate(type: "ci_monitor", event_version: 1, action: "start", phase: "release", status: "started", restart_hint: "bundle exec kettle-release --start-step 10"),
        JSON.generate(type: "ci_monitor", event_version: 1, action: "finish", phase: "release", status: "failed", restart_hint: "bundle exec kettle-release --start-step 10", reason: "Timed out after 300s"),
        "kettle-release: exited (status=1, msg=Timed out after 300s waiting for GitHub Actions workflows to start. Confirm GitHub Actions started, then restart this tool from CI validation with: bundle exec kettle-release --start-step 10)"
      ].join("\n")
    )
    failed.output_streamed = true
    members = %w[kettle-paths kettle-test].map { |name| member(name) }
    report = described_class.new(
      family_name: "kettle-dev",
      order_mode: "dependency",
      members: members,
      selected_members: members,
      config_path: nil,
      command: "release",
      release_mode: "publish",
      release_resume_arguments: ["--secrets-provider", "op"],
      results: [failed]
    )

    expected_failed_hint = "kettle-family release --execute --publish --secrets-provider op --only kettle-paths --start-step 10"
    expected_pending_hint = "kettle-family release --execute --publish --secrets-provider op --only kettle-test"
    expect(report.to_text).to include("    resume: #{expected_failed_hint}")
    expect(report.to_h.fetch("resume_hints")).to eq([expected_failed_hint, expected_pending_hint])
  end

  it "does not attach --start-step 10 when CI monitoring succeeded before a later failure" do
    failed = result(
      "kettle-paths",
      success: false,
      reason: "command failed",
      stdout: [
        JSON.generate(type: "ci_monitor", event_version: 1, action: "start", phase: "release", status: "started", restart_hint: "bundle exec kettle-release --start-step 10"),
        JSON.generate(type: "ci_monitor", event_version: 1, action: "finish", phase: "release", status: "ok", restart_hint: "bundle exec kettle-release --start-step 10"),
        "kettle-release: exited (status=1, msg=git push failed)"
      ].join("\n")
    )
    failed.output_streamed = true
    report = described_class.new(
      family_name: "kettle-dev",
      order_mode: "dependency",
      members: [member("kettle-paths")],
      selected_members: [member("kettle-paths")],
      config_path: nil,
      command: "release",
      release_mode: "publish",
      release_resume_arguments: ["--secrets-provider", "op"],
      results: [failed]
    )

    expected_hint = "kettle-family release --execute --publish --secrets-provider op --only kettle-paths"
    expect(report.to_h.fetch("resume_hints")).to eq([expected_hint])
    expect(report.to_text).not_to include("--start-step 10")
  end

  it "does not generate member selectors for synthetic aggregate release failures" do
    aggregate_failure = result("structuredmerge-ruby", phase: "aggregate_github_release", success: false, reason: "mixed versions")
    report = described_class.new(
      family_name: "structuredmerge-ruby",
      order_mode: "dependency",
      members: [member("alpha")],
      selected_members: [member("alpha")],
      config_path: nil,
      command: "release",
      release_mode: "publish",
      results: [result("alpha"), aggregate_failure]
    )

    expect(report.to_h.fetch("resume_hints")).to be_empty
    expect(report.to_text).not_to include("--only structuredmerge-ruby")
  end

  it "uses an aggregate release's explicit direct recovery command" do
    aggregate_failure = result("structuredmerge-ruby", phase: "aggregate_github_release", success: false, reason: "GitHub API failed")
    aggregate_failure.resume_command = "env K_CHANGELOG_GEM_NAME=structuredmerge-ruby bundle exec kettle-gh-release --release-version 7.1.6"
    report = described_class.new(
      family_name: "structuredmerge-ruby",
      order_mode: "dependency",
      members: [member("alpha")],
      selected_members: [member("alpha")],
      config_path: nil,
      command: "release",
      release_mode: "publish",
      results: [result("alpha"), aggregate_failure]
    )

    expect(report.to_h.fetch("resume_hints")).to eq([aggregate_failure.resume_command])
    expect(report.to_text).to include("resume: #{aggregate_failure.resume_command}")
  end

  it "renders a final summary for successful commands" do
    report = described_class.new(
      family_name: "rubocop-lts",
      order_mode: "dependency",
      members: [member("alpha")],
      selected_members: [member("alpha")],
      config_path: nil,
      command: "test",
      results: [result("alpha", phase: "test")]
    )

    expect(report.to_text).to include("summary:")
    expect(report.to_text).to include("outcome: success")
    expect(report.to_text).to include("succeeded: alpha")
    expect(report.to_h.fetch("summary").fetch("outcome")).to eq("success")
  end

  it "repeats command context in the final summary footer" do
    report = described_class.new(
      family_name: "structuredmerge-ruby",
      family_mode: "monorepo",
      order_mode: "dependency",
      members: [member("alpha")],
      selected_members: [member("alpha")],
      config_path: "/repo/.kettle-family.yml",
      command: "release",
      release_mode: "publish",
      release_target_branches: ["main"],
      member_release_target_branches: {"alpha" => ["r1", "r2"]},
      results: [result("alpha", phase: "release_publish")]
    )

    footer = report.to_text.split("\ncontext:\n").fetch(1)

    expect(footer).to include("  kettle-family: #{Kettle::Family::VERSION}")
    expect(footer).to include("  family: structuredmerge-ruby")
    expect(footer).to include("  mode: monorepo")
    expect(footer).to include("  config: /repo/.kettle-family.yml")
    expect(footer).to include("  order: dependency")
    expect(footer).to include("  command: release")
    expect(footer).to include("  release mode: publish")
    expect(footer).to include("  release targets: main")
    expect(footer).to include("  member release targets:\n    alpha: r1, r2")
    expect(footer).to include("summary:\n  outcome: success")
    expect(footer).to include("  elapsed: 00:01")
  end

  it "includes total visible result elapsed time in the summary" do
    report = described_class.new(
      family_name: "structuredmerge-ruby",
      order_mode: "dependency",
      members: [member("alpha")],
      selected_members: [member("alpha")],
      config_path: nil,
      command: "release",
      results: [
        result("alpha", phase: "release_wave", elapsed_seconds: 300),
        result("alpha", phase: "release_changelog", elapsed_seconds: 65.4),
        result("alpha", phase: "release_publish", elapsed_seconds: 3601.2)
      ]
    )

    expect(report.to_text).to include("  elapsed: 1:01:07")
    expect(report.to_h.fetch("summary").fetch("elapsed_seconds")).to eq(3666.6)
  end

  it "includes release transcript log directories in successful release summaries" do
    release_result = result("alpha", phase: "release_publish")
    release_result.log_path = "/repo/alpha/tmp/kettle-family/release-20260731-101010-123/alpha-release_publish.log"
    report = described_class.new(
      family_name: "structuredmerge-ruby",
      order_mode: "dependency",
      members: [member("alpha")],
      selected_members: [member("alpha")],
      config_path: nil,
      command: "release",
      results: [release_result]
    )

    expect(report.to_text).to include("  logs: /repo/alpha/tmp/kettle-family/release-20260731-101010-123")
    expect(report.to_h.fetch("summary").fetch("release_log_dirs")).to eq(
      ["/repo/alpha/tmp/kettle-family/release-20260731-101010-123"]
    )
  end

  it "summarizes successful bump members with their commit phases" do
    report = described_class.new(
      family_name: "rubocop-lts",
      order_mode: "dependency",
      members: [member("alpha"), member("beta")],
      selected_members: [member("alpha"), member("beta")],
      config_path: nil,
      command: "bump",
      results: [
        result("alpha", phase: "bump"),
        result("beta", phase: "bump"),
        result("alpha", phase: "commit_version_bump"),
        result("beta", phase: "commit_version_bump")
      ]
    )

    expect(report.to_text).to include("succeeded: alpha, beta")
    expect(report.to_h.fetch("summary").fetch("succeeded")).to eq(%w[alpha beta])
  end

  it "renders failed and pending members in the final summary" do
    report = described_class.new(
      family_name: "rubocop-lts",
      order_mode: "dependency",
      members: [member("alpha"), member("beta"), member("gamma")],
      selected_members: [member("alpha"), member("beta"), member("gamma")],
      config_path: nil,
      command: "release",
      release_mode: "publish",
      results: [
        result("alpha", phase: "release_publish", success: false, reason: "Workflow failed"),
        result("beta", phase: "release_publish")
      ]
    )

    text = report.to_text
    summary = report.to_h.fetch("summary")

    expect(report).not_to be_success
    expect(text).to include("outcome: failure")
    expect(text).to include("succeeded: beta")
    expect(text).to include("failed: alpha release_publish (Workflow failed)")
    expect(text).to include("pending: gamma release (not run after earlier failure)")
    expect(text).to include("resume:")
    expect(text).to include("kettle-family release --execute --publish --only alpha")
    expect(text).to include("kettle-family release --execute --publish --only gamma")
    expect(summary.fetch("pending")).to eq([
      {"member" => "gamma", "phase" => "release", "reason" => "not run after earlier failure"}
    ])
  end

  it "does not count template-sync-only members as templated" do
    report = described_class.new(
      family_name: "galtzo-floss",
      order_mode: "dependency",
      members: [member("alpha"), member("beta"), member("gamma")],
      selected_members: [member("alpha"), member("beta"), member("gamma")],
      config_path: nil,
      command: "template",
      results: [
        result("alpha", phase: "template"),
        result("beta", phase: "prepare_template_dependencies", success: false, reason: "command failed"),
        result("gamma", phase: "template_sync")
      ]
    )

    summary = report.to_h.fetch("summary")
    text = report.to_text

    expect(summary.fetch("succeeded")).to eq(["alpha"])
    expect(summary.fetch("failed")).to eq([
      {"member" => "beta", "phase" => "prepare_template_dependencies", "reason" => "command failed"}
    ])
    expect(summary.fetch("pending")).to eq([
      {"member" => "gamma", "phase" => "template", "reason" => "not run after earlier failure"}
    ])
    expect(text).to include("  1/3 members ok")
    expect(text).to include("pending: gamma template (not run after earlier failure)")
  end

  it "does not report a member as succeeded when template materialization fails" do
    report = described_class.new(
      family_name: "structuredmerge-ruby",
      order_mode: "dependency",
      members: [member("alpha"), member("beta")],
      selected_members: [member("alpha"), member("beta")],
      config_path: nil,
      command: "template",
      results: [
        result("alpha", phase: "template"),
        result("alpha", phase: "template_worktree_materialize", success: false, reason: "template member worktree failed")
      ]
    )

    summary = report.to_h.fetch("summary")
    text = report.to_text

    expect(summary.fetch("succeeded")).to be_empty
    expect(summary.fetch("failed")).to eq([
      {"member" => "alpha", "phase" => "template_worktree_materialize", "reason" => "template member worktree failed"}
    ])
    expect(summary.fetch("pending")).to eq([
      {"member" => "beta", "phase" => "template", "reason" => "not run after earlier failure"}
    ])
    # template dispatches in dependency waves, so resume is set-based (--only)
    # rather than positional (--start-at); see the pending-set spec below.
    expect(summary.fetch("resume_hints")).to eq(["kettle-family template --only alpha,beta"])
    expect(text).to include("  0/2 members ok")
    expect(text).to include("  0 files changed")
  end

  # The real kettle-dev failure that motivated set-based resume. template groups
  # members into waves derived from gemspec dependencies (NOT the configured
  # release.waves, which only affect release), runs each wave concurrently, and a
  # failure merely sets a stop flag that prevents threads from popping further
  # work. Members already in flight finish; later waves never run. So pending
  # members are interleaved through the configured order, not a suffix of it.
  #
  # Measured: nomono failed in wave 1 while kettle-dev, kettle-changelog,
  # kettle-family and kettle-soup-cover sat pending at ordered positions 6, 8, 9
  # and 11 -- and kettle-drift (7) and kettle-wash (10) had already succeeded.
  # `--start-at nomono` is positional, so it dropped all four and the resumed run
  # reported outcome success having never templated them.
  it "resumes wave-dispatched commands by name because pending is not a suffix" do
    ordered = %w[kettle-paths kettle-rb kettle-ndjson kettle-gha-pins kettle-test
      kettle-dev kettle-drift kettle-changelog kettle-family kettle-wash
      kettle-soup-cover nomono token-resolver]
    all = ordered.map { |name| member(name) }

    report = described_class.new(
      family_name: "kettle-dev",
      order_mode: "dependency",
      members: all,
      selected_members: all,
      config_path: nil,
      command: "template",
      results: [
        # Wave 1 members that completed before the stop flag took effect.
        result("kettle-paths", phase: "template"),
        result("kettle-rb", phase: "template"),
        result("kettle-ndjson", phase: "template"),
        result("kettle-gha-pins", phase: "template"),
        result("kettle-test", phase: "template"),
        result("kettle-drift", phase: "template"),
        result("kettle-wash", phase: "template"),
        result("token-resolver", phase: "template"),
        result("nomono", phase: "prepare_template_dependencies", success: false, reason: "command failed")
      ]
    )

    summary = report.to_h.fetch("summary")

    # Pending members are ordered AHEAD of the failure, so they are not a suffix:
    # no --start-at value can select them without also dropping finished work.
    # Pending (like every summary list) displays alphabetically, but the set is
    # still interleaved through the plan order, which is what bans --start-at.
    pending = summary.fetch("pending").map { |entry| entry.fetch("member") }
    expect(pending).to eq(%w[kettle-changelog kettle-dev kettle-family kettle-soup-cover])
    plan_positions = pending.map { |name| ordered.index(name) }
    expect(plan_positions).to eq([7, 5, 8, 10])
    expect(plan_positions.sort).not_to eq(((ordered.length - pending.length)...ordered.length).to_a)
    expect(summary.fetch("resume_hints")).to eq([
      "kettle-family template --only kettle-changelog,kettle-dev,kettle-family,kettle-soup-cover,nomono"
    ])
  end

  # test shares template's concurrent stop-flag dispatch, so it must resume by
  # name for the same reason.
  it "resumes test by name rather than position" do
    all = %w[alpha beta gamma].map { |name| member(name) }

    report = described_class.new(
      family_name: "kettle-dev",
      order_mode: "dependency",
      members: all,
      selected_members: all,
      config_path: nil,
      command: "test",
      results: [
        result("alpha", phase: "test"),
        result("beta", phase: "test", success: false, reason: "1 example, 1 failure")
      ]
    )

    summary = report.to_h.fetch("summary")

    expect(summary.fetch("pending").map { |entry| entry.fetch("member") }).to eq(%w[gamma])
    expect(summary.fetch("resume_hints")).to eq([
      "kettle-family test --only beta",
      "kettle-family test --only gamma"
    ])
  end

  # Sequential commands abort at the first failure, so pending genuinely is a
  # suffix and positional --start-at remains correct and cheaper to read.
  it "keeps positional --start-at for sequentially dispatched commands" do
    all = %w[alpha beta gamma].map { |name| member(name) }

    %w[lint bup check docs install sync push pull].each do |command|
      report = described_class.new(
        family_name: "kettle-dev",
        order_mode: "dependency",
        members: all,
        selected_members: all,
        config_path: nil,
        command: command,
        results: [
          result("alpha", phase: command),
          result("beta", phase: command, success: false, reason: "command failed")
        ]
      )

      summary = report.to_h.fetch("summary")

      expect(summary.fetch("pending").map { |entry| entry.fetch("member") }).to eq(%w[gamma])
      expect(summary.fetch("resume_hints")).to eq(["kettle-family #{command} --start-at beta"])
    end
  end

  # A failed family-root phase aborts the whole run rather than one member, so it
  # restarts the command outright even for wave-dispatched commands.
  it "keeps the family-root restart hint for wave-dispatched commands" do
    all = %w[alpha beta].map { |name| member(name) }

    report = described_class.new(
      family_name: "kettle-dev",
      order_mode: "dependency",
      members: all,
      selected_members: all,
      config_path: nil,
      command: "template",
      results: [
        result("alpha", phase: "family_root_bundle", success: false, reason: "command failed")
      ]
    )

    expect(report.to_h.fetch("summary").fetch("resume_hints")).to eq(["kettle-family template"])
  end

  it "does not count dependency floor-only members as released in release summaries" do
    report = described_class.new(
      family_name: "galtzo-floss",
      order_mode: "dependency",
      members: [member("alpha"), member("beta"), member("gamma")],
      selected_members: [member("alpha"), member("beta"), member("gamma")],
      config_path: nil,
      command: "release",
      release_mode: "publish",
      results: [
        result("alpha", phase: "release_publish"),
        result("beta", phase: "dependency_floor"),
        result("gamma", phase: "dependency_floor"),
        result("beta", phase: "dependency_floor_lockfiles", success: false, reason: "dependency floor lockfile refresh failed")
      ]
    )

    summary = report.to_h.fetch("summary")
    text = report.to_text

    expect(report).not_to be_success
    expect(summary.fetch("succeeded")).to eq(["alpha"])
    expect(summary.fetch("failed")).to eq([
      {"member" => "beta", "phase" => "dependency_floor_lockfiles", "reason" => "dependency floor lockfile refresh failed"}
    ])
    expect(summary.fetch("pending")).to eq([
      {"member" => "gamma", "phase" => "release", "reason" => "not run after earlier failure"}
    ])
    expect(text).to include("succeeded: alpha")
    expect(text).to include("pending: gamma release (not run after earlier failure)")
  end

  it "orders summary lists alphabetically regardless of completion order" do
    roster = %w[zulu mid alpha].map { |name| member(name) }
    report = described_class.new(
      family_name: "example",
      order_mode: "dependency",
      members: roster,
      selected_members: roster,
      config_path: nil,
      command: "release",
      release_mode: "publish",
      results: [
        # Completion order (parallel jobs): zulu failed first, mid succeeded,
        # alpha failed last. The summary still lists members alphabetically.
        result("zulu", phase: "release_publish", success: false, reason: "OTP failed"),
        result("mid", phase: "release_publish"),
        result("alpha", phase: "release_publish", success: false, reason: "CI failed")
      ]
    )

    summary = report.to_h.fetch("summary")

    expect(summary.fetch("succeeded")).to eq(%w[mid])
    expect(summary.fetch("failed").map { |entry| entry.fetch("member") }).to eq(%w[alpha zulu])
    expect(report.to_text).to include("failed: alpha release_publish (CI failed)")
  end

  it "shows a conditional remote column and remote warnings in state reports only when mismatches exist" do
    ok_state = Kettle::Family::ReleaseStateResult.new(
      member_name: "kettle-rb",
      command: ["internal", "release-state"],
      workdir: "/repo/kettle-rb",
      status: 0,
      success: true,
      stdout: "",
      stderr: "",
      elapsed_seconds: 0.1,
      state: {
        "gem_name" => "kettle-rb",
        "version" => "0.1.22",
        "latest_changelog_version" => "0.1.22",
        "latest_released" => "0.1.22",
        "git_remote_org" => "kettle-dev",
        "git_remote_issues" => []
      }
    )
    stale_state = Kettle::Family::ReleaseStateResult.new(
      member_name: "kettle-paths",
      command: ["internal", "release-state"],
      workdir: "/repo/kettle-paths",
      status: 0,
      success: true,
      stdout: "",
      stderr: "",
      elapsed_seconds: 0.1,
      state: {
        "gem_name" => "kettle-paths",
        "version" => "0.1.6",
        "latest_changelog_version" => "0.1.6",
        "latest_released" => "0.1.5",
        "git_remote_org" => "pboling",
        "git_remote_issues" => [
          {
            "remote" => "origin",
            "host" => "github.com",
            "url" => "git@github.com:pboling/kettle-paths.git",
            "owner" => "pboling",
            "repo" => "kettle-paths",
            "expected_org" => "kettle-dev",
            "reason" => "remote org 'pboling' differs from family majority 'kettle-dev' on github.com",
            "recommended_command" => "git remote set-url origin git@github.com:kettle-dev/kettle-paths.git"
          }
        ]
      }
    )

    clean_report = described_class.new(
      family_name: "kettle-dev",
      order_mode: "dependency",
      members: [member("kettle-rb")],
      selected_members: [member("kettle-rb")],
      config_path: nil,
      command: "release-state",
      results: [ok_state]
    )
    expect(clean_report.to_text).not_to include("remote warnings:")
    expect(clean_report.to_text).not_to include("remote: git remote org mismatches")

    warn_report = described_class.new(
      family_name: "kettle-dev",
      order_mode: "dependency",
      members: [member("kettle-rb"), member("kettle-paths")],
      selected_members: [member("kettle-rb"), member("kettle-paths")],
      config_path: nil,
      command: "release-state",
      results: [ok_state, stale_state]
    )
    text = warn_report.to_text
    expect(text).to include("remote: git remote org mismatches (- ok, !<org> mismatched org)")
    expect(text).to include("!pboling")
    expect(text).to include("remote warnings:")
    expect(text).to include("git remote set-url origin git@github.com:kettle-dev/kettle-paths.git")
    expect(text).to include("kettle-family fix-remotes --execute")
  end

  it "counts monorepo siblings covered by a deduplicated git sync (up/pull/push) as succeeded rather than pending" do
    Dir.mktmpdir do |dir|
      system("git", "init", "-q", dir, exception: true)
      alpha_root = File.join(dir, "gems", "alpha")
      beta_root = File.join(dir, "gems", "beta")
      FileUtils.mkdir_p(alpha_root)
      FileUtils.mkdir_p(beta_root)
      alpha = Kettle::Family::Member.new("alpha", alpha_root, "1.0.0", [], [], [], [])
      beta = Kettle::Family::Member.new("beta", beta_root, "1.0.0", [], [], [], [])
      pull_ok = Kettle::Family::CommandResult.new("alpha", "pull", %w[git pull], alpha_root, 0, true, "Already up to date.\n", "", 0.1)
      push_ok = Kettle::Family::CommandResult.new("alpha", "push", %w[git push], alpha_root, 0, true, "", "", 0.1)

      report = described_class.new(
        family_name: "structuredmerge-ruby",
        family_mode: "monorepo",
        order_mode: "dependency",
        members: [alpha, beta],
        selected_members: [alpha, beta],
        config_path: nil,
        command: "up",
        results: [pull_ok, push_ok]
      )

      summary = report.to_h.fetch("summary")
      expect(summary.fetch("outcome")).to eq("success")
      expect(summary.fetch("succeeded")).to eq(%w[alpha beta])
      expect(summary.fetch("pending")).to be_empty
    end
  end

  it "reports members that only passed rebase_check as pending (not succeeded) when bup fails during bootstrap" do
    alpha = member("alpha")
    beta = member("beta")
    rebase_alpha = Kettle::Family::CommandResult.new("alpha", "rebase_check", %w[git status], alpha.root, 0, true, "", "", 0.0)
    rebase_beta = Kettle::Family::CommandResult.new("beta", "rebase_check", %w[git status], beta.root, 0, true, "", "", 0.0)
    failed_bootstrap = Kettle::Family::CommandResult.new("alpha", "bup_bootstrap_dependencies", %w[bundle update nomono], alpha.root, 1, false, "", "This Bundle hasn't been installed yet", 0.1, false, "command failed")

    report = described_class.new(
      family_name: "kettle-dev",
      order_mode: "dependency",
      members: [alpha, beta],
      selected_members: [alpha, beta],
      config_path: nil,
      command: "bup",
      results: [rebase_alpha, rebase_beta, failed_bootstrap]
    )

    summary = report.to_h.fetch("summary")
    expect(summary.fetch("outcome")).to eq("failure")
    expect(summary.fetch("succeeded")).to be_empty
    expect(summary.fetch("pending").map { |entry| entry.fetch("member") }).to eq(["beta"])
  end

  describe "branch rows" do
    def branch_result(branch, current_branch:, git_state: "clean", ahead: 1)
      state = {"gem_name" => "oauth2", "current_branch" => current_branch, "version" => "1.4.12", "latest_released" => "1.4.11", "latest_changelog_version" => "1.4.12", "ahead" => ahead, "behind" => 0, "git_state" => git_state, "prepared_release_pending" => true}
      Kettle::Family::ReleaseStateResult.new(member_name: "oauth2", command: [], workdir: "/repo/oauth2", status: 0, success: true, stdout: "", stderr: "", elapsed_seconds: 0.0, state: state, branch: branch)
    end

    def branch_text(*results)
      described_class.new(family_name: "example", order_mode: "dependency", members: [], selected_members: [], config_path: nil, command: "release-state", results: results).to_text
    end

    it "does not repeat a branch row identical to the checked-out current row" do
      text = branch_text(branch_result(nil, current_branch: "1-4-stable"), branch_result("1-4-stable", current_branch: "1-4-stable"))

      expect(text.lines.count { |line| line.include?("oauth2") && line.include?("1.4.12") }).to eq(1)
      expect(text).to include("not repeated: oauth2@1-4-stable")
    end

    it "keeps a branch row that differs from the current row" do
      text = branch_text(branch_result(nil, current_branch: "1-4-stable", git_state: "unstaged"), branch_result("1-4-stable", current_branch: "1-4-stable"))

      expect(text.lines.count { |line| line.include?("oauth2") && line.include?("1.4.12") }).to eq(2)
      expect(text).not_to include("not repeated")
    end

    it "keeps the branch row when the checkout is on another branch" do
      text = branch_text(branch_result(nil, current_branch: "main"), branch_result("1-4-stable", current_branch: "1-4-stable"))

      expect(text.lines.count { |line| line.include?("oauth2") && line.include?("1.4.12") }).to eq(2)
    end
  end

  describe "wave column" do
    def wave_result(name, wave)
      state = {"gem_name" => name, "current_branch" => "main", "version" => "1.0.0", "latest_released" => "1.0.0", "latest_changelog_version" => "1.0.0"}
      state["wave"] = wave if wave
      Kettle::Family::ReleaseStateResult.new(member_name: name, command: [], workdir: "/repo/#{name}", status: 0, success: true, stdout: "", stderr: "", elapsed_seconds: 0.0, state: state)
    end

    def wave_text(*results)
      described_class.new(family_name: "example", order_mode: "dependency", members: [], selected_members: [], config_path: nil, command: "release-state", results: results).to_text
    end

    it "is the first column and shows each member's wave" do
      text = wave_text(wave_result("alpha", 1), wave_result("beta", 3))

      header = text.lines.find { |line| line.include?("gem") && line.include?("V.rb") }
      expect(header.split.first).to eq("🌊")
      expect(text.lines.find { |line| line.strip.match?(/\A1\s+alpha/) }).not_to be_nil
      expect(text.lines.find { |line| line.strip.match?(/\A3\s+beta/) }).not_to be_nil
      expect(text).to include("🌊 release wave")
    end

    it "does not render when no wave is known" do
      text = wave_text(wave_result("alpha", nil))

      expect(text).not_to include("🌊")
    end
  end

  describe "open activity columns" do
    def state_result(name, activity)
      state = {"gem_name" => name, "current_branch" => "main", "version" => "1.0.0", "latest_released" => "1.0.0", "latest_changelog_version" => "1.0.0"}
      state["activity"] = activity if activity
      Kettle::Family::ReleaseStateResult.new(member_name: name, command: [], workdir: "/repo/#{name}", status: 0, success: true, stdout: "", stderr: "", elapsed_seconds: 0.0, state: state)
    end

    def text_for(*results)
      described_class.new(family_name: "example", order_mode: "dependency", members: [], selected_members: [], config_path: nil, command: "release-state", results: results).to_text
    end

    it "self-hides when every count is zero or nothing was fetched" do
      text = text_for(state_result("alpha", {"prs" => 0, "issues" => 0, "sec" => 0}), state_result("beta", nil))

      expect(text).not_to include("🔀")
      expect(text).not_to include("🐛")
      expect(text).not_to include("🔓")
    end

    it "shows only the columns with open items, renders 0 as - and unknown as ?" do
      text = text_for(state_result("alpha", {"prs" => 3, "issues" => 0, "sec" => nil}), state_result("beta", {"prs" => 0, "issues" => 0, "sec" => 0}))

      header = text.lines.find { |line| line.include?("gem") && line.include?("V.rb") }
      expect(header.split).to include("🔀", "🔓")
      expect(header.split).not_to include("🐛")
      expect(text.lines.find { |line| line.strip.start_with?("alpha ") }.split.last(2)).to eq(%w[3 ?])
      expect(text.lines.find { |line| line.strip.start_with?("beta ") }.split.last(2)).to eq(%w[- -])
      expect(text).to include("shared by several members is reported once")
    end
  end
end
