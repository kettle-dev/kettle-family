# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "stringio"
require "tmpdir"
require "yaml"

RSpec.describe Kettle::Family::CLI do
  # The mise exec prefix resolves through the family MiseAdapter; pin the
  # executable to bare "mise" so prefix-shape assertions stay literal.
  before do
    Kettle::Family.mise_adapter = build_mise_adapter(executable: "mise")
  end

  around do |example|
    Dir.mktmpdir("kettle-family-cli-spec") do |dir|
      @tmpdir = dir
      example.run
    end
  end

  it "lists every CLI command in the README command reference" do
    readme = File.read(File.expand_path("../../../README.md", __dir__))
    reference = readme.split("### Command reference", 2).last.split("Use `kettle-family help COMMAND`", 2).first
    documented = reference.scan(/^\| `([^`]+)` \|/).flatten

    expect(documented.sort).to eq((described_class::COMMANDS + ["help"]).sort)
  end

  it "prints a JSON discovery report" do
    write_gem("alpha")
    out = StringIO.new
    err = StringIO.new

    status = described_class.call(["discover", "--root", @tmpdir, "--json"], out: out, err: err)

    expect(status).to eq(0)
    expect(err.string).to eq("")
    report = JSON.parse(out.string)
    expect(report.fetch("family")).to eq(File.basename(@tmpdir))
    expect(report.fetch("selected_members")).to eq(["alpha"])
  end

  it "heals drifted root tooling as a pre-flight before running commands" do
    write_gem("alpha")
    FileUtils.mkdir_p(File.join(@tmpdir, ".github", ".git"))
    File.write(File.join(@tmpdir, ".github", "mise.toml"), "[tools]\n")
    File.write(File.join(@tmpdir, "mise.toml"), "stale\n")

    out = StringIO.new
    err = StringIO.new
    status = described_class.call(["discover", "--root", @tmpdir], out: out, err: err)

    expect(status).to eq(0)
    expect(File.read(File.join(@tmpdir, "mise.toml"))).to eq("[tools]\n")
    expect(err.string).to include("sync-root pre-flight healed drifted root tooling: mise.toml")
  end

  it "skips the root tooling pre-flight for sync-root and version" do
    FileUtils.mkdir_p(File.join(@tmpdir, ".github", ".git"))
    File.write(File.join(@tmpdir, ".github", "mise.toml"), "[tools]\n")
    File.write(File.join(@tmpdir, "mise.toml"), "stale\n")

    version_status = described_class.call(["version"], out: StringIO.new, err: StringIO.new)
    check_status = described_class.call(["sync-root", "--root", @tmpdir, "--check"], out: StringIO.new, err: StringIO.new)

    expect(version_status).to eq(0)
    expect(check_status).to eq(1)
    expect(File.read(File.join(@tmpdir, "mise.toml"))).to eq("stale\n")
  end

  context "with a stale canonical task file (predates the installed kettle-family)" do
    before do
      skip_for(engine: "ruby", versions: "head", reason: "Ruby head is permanently unsupported by tree_sitter_language_pack's released-ABI-only native gem policy")
      FileUtils.mkdir_p(File.join(@tmpdir, ".github", ".git"))
      FileUtils.mkdir_p(File.join(@tmpdir, ".github", ".kettle"))
      File.write(File.join(@tmpdir, ".github", ".kettle", "family.yml"), "family:\n  name: fam\n  mode: sibling_repos\n")
      File.write(File.join(@tmpdir, ".github", "mise-family.tasks.toml"), <<~TOML)
        [sync-root]
        description = "Sync canonical family-root tooling"
        raw = true
        run = "bundle exec kettle-family sync-root"
      TOML
    end

    it "sync-root warns about missing managed tasks but still exits 0" do
      out = StringIO.new

      status = described_class.call(["sync-root", "--root", @tmpdir], out: out, err: StringIO.new)

      expect(status).to eq(0)
      expect(out.string).to include("STALE: mise-family.tasks.toml")
      expect(out.string).to include("clone")
      expect(out.string).to include("kettle-family mise-tasks")
    end

    it "sync-root --check audits staleness and exits 1" do
      out = StringIO.new

      status = described_class.call(["sync-root", "--root", @tmpdir, "--check"], out: out, err: StringIO.new)

      expect(status).to eq(1)
      expect(out.string).to include("STALE: mise-family.tasks.toml")
    end

    it "the sync-root pre-flight warns about the stale task file before other commands" do
      write_gem("alpha")
      err = StringIO.new

      status = described_class.call(["discover", "--root", @tmpdir, "--json"], out: StringIO.new, err: err)

      expect(status).to eq(0)
      expect(err.string).to include("mise-family.tasks.toml is stale (missing managed tasks: ")
      expect(err.string).to include("kettle-family mise-tasks")
    end
  end

  it "selects exact template branch sub-members through --only" do
    write_gem("alpha")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      release:
        member_target_branches:
          alpha: [r1, r2, r3]
    YAML
    out = StringIO.new

    status = described_class.call(["template", "--root", @tmpdir, "--only", "alpha@r2", "--json"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    report = JSON.parse(out.string)
    expect(report.fetch("selected_members")).to eq(["alpha"])
    expect(report.fetch("member_release_target_branches")).to eq("alpha" => ["r2"])
  end

  it "slices template branch stacks from a branch-qualified --start-at" do
    write_gem("alpha")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      release:
        member_target_branches:
          alpha: [r1, r2, r3]
    YAML
    out = StringIO.new

    status = described_class.call(["template", "--root", @tmpdir, "--start-at", "alpha@r2", "--json"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    report = JSON.parse(out.string)
    expect(report.fetch("member_release_target_branches")).to eq("alpha" => %w[r2 r3])
  end

  it "rejects unknown template branch sub-members before dispatch" do
    write_gem("alpha")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      release:
        member_target_branches:
          alpha: [r1, r2]
    YAML
    err = StringIO.new

    status = described_class.call(["template", "--root", @tmpdir, "--only", "alpha@missing"], out: StringIO.new, err: err)

    expect(status).to eq(1)
    expect(err.string).to include("unknown branch target(s) for alpha: missing")
  end

  it "reports unlisted discovered members without excluding them from operation" do
    write_gem("alpha")
    write_gem("beta")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      members:
        roots:
          - alpha
    YAML
    out = StringIO.new

    status = described_class.call(["discover", "--root", @tmpdir, "--json"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    report = JSON.parse(out.string)
    expect(report.fetch("selected_members")).to eq(%w[alpha beta])
    expect(report.fetch("warnings")).to contain_exactly(
      include("kind" => "unlisted_discovered_member", "member" => "beta")
    )
  end

  it "prints a metadata table" do
    write_gem("alpha", license: "MIT", authors: ["Example Author"], required_ruby_version: ">= 3.2")
    out = StringIO.new

    status = described_class.call(["metadata", "--root", @tmpdir], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("metadata:")
    expect(out.string).to include("gem    version  ruby    licenses  authors")
    expect(out.string).to include("alpha  1.0.0    >= 3.2  MIT       Example Author")
  end

  it "writes JSON reports without forcing JSON stdout" do
    write_gem("alpha")
    out = StringIO.new
    report_path = File.join(@tmpdir, "tmp", "family-report.json")

    status = described_class.call(["plan", "--root", @tmpdir, "--report", report_path], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("family:")
    expect(JSON.parse(File.read(report_path)).fetch("selected_members")).to eq(["alpha"])
  end

  it "prints help" do
    out = StringIO.new

    status = described_class.call(["help"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("Usage: kettle-family")
    expect(out.string).to include("--root")
    expect(out.string).to include("--config")
    expect(out.string).to include("--json")
    expect(out.string).to include("--report")
    expect(out.string).to include("branch-lanes")
    expect(out.string).to include("bump")
    expect(out.string).to include("clean-unreleased")
    expect(out.string).not_to include("--only")
    expect(out.string).to include("reconcile-releases")
    expect(out.string).not_to include("--section")
  end

  it "documents release recovery options in release help" do
    out = StringIO.new

    status = described_class.call(["release", "--help"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("--fast-recovery MODE")
    expect(out.string).to include("--fast-recovery-members MEMBERS")
    expect(out.string).to include("--skip-ci")
    expect(out.string).to include("same release commit")
  end

  it "rejects unknown commands" do
    err = StringIO.new

    status = described_class.call(["unknown"], out: StringIO.new, err: err)

    expect(status).to eq(1)
    expect(err.string).to include("unknown command")
  end

  it "rejects invalid options" do
    err = StringIO.new

    status = described_class.call(["discover", "--bad"], out: StringIO.new, err: err)

    expect(status).to eq(1)
    expect(err.string).to include("invalid option")
  end

  it "runs through the executable entrypoint" do
    write_gem("alpha")

    stdout, stderr, status = Open3.capture3(
      clean_entrypoint_env,
      RbConfig.ruby,
      "-Ilib",
      "exe/kettle-family",
      "discover",
      "--root",
      @tmpdir,
      "--json"
    )

    expect(status).to be_success
    expect(stderr).to eq("")
    expect(JSON.parse(stdout).fetch("selected_members")).to eq(["alpha"])
  end

  it "plans workflow commands by default" do
    write_gem("alpha")
    out = StringIO.new

    status = described_class.call(["test", "--root", @tmpdir], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("skipped alpha test")
    expect(out.string).to include("pass --execute")
  end

  it "plans releases for comma-separated only members" do
    write_ready_gem("alpha")
    write_ready_gem("beta")
    write_ready_gem("gamma")
    out = StringIO.new

    status = described_class.call(["release", "--root", @tmpdir, "--only", "gamma,alpha"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("* alpha")
    expect(out.string).to include("- beta")
    expect(out.string).to include("* gamma")
    expect(out.string.scan("release_build").size).to eq(2)
    expect(out.string).to include("skipped alpha release_build")
    expect(out.string).not_to include("skipped beta release_build")
    expect(out.string).to include("skipped gamma release_build")
  end

  it "plans releases excluding comma-separated members" do
    write_ready_gem("alpha")
    write_ready_gem("beta")
    write_ready_gem("gamma")
    out = StringIO.new

    status = described_class.call(["release", "--root", @tmpdir, "--only", "alpha,beta,gamma", "--exclude", "beta,gamma"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("* alpha")
    expect(out.string).to include("- beta")
    expect(out.string).to include("- gamma")
    expect(out.string.scan("release_build").size).to eq(1)
    expect(out.string).to include("skipped alpha release_build")
    expect(out.string).not_to include("skipped beta release_build")
    expect(out.string).not_to include("skipped gamma release_build")
  end

  it "plans releases for only members matching release-state status tokens" do
    write_ready_gem("alpha")
    write_ready_gem("beta")
    write_ready_gem("gamma")
    release_state_results = [
      release_state_result("alpha", "unreleased_entries" => true, "prepared_release_pending" => false, "pending_release" => true),
      release_state_result("beta", "unreleased_entries" => false, "prepared_release_pending" => true, "pending_release" => true),
      release_state_result("gamma", "unreleased_entries" => false, "prepared_release_pending" => false, "pending_release" => false)
    ]
    checker = instance_double(Kettle::Family::ReleaseStateCheck, results: release_state_results)
    allow(Kettle::Family::ReleaseStateCheck).to receive(:new).and_return(checker)
    out = StringIO.new

    status = described_class.call(["release", "--root", @tmpdir, "--only", "pending,prepared"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("- alpha")
    expect(out.string).to include("* beta")
    expect(out.string).to include("- gamma")
    expect(out.string).not_to include("skipped alpha release_build")
    expect(out.string).to include("skipped beta release_build")
    expect(out.string).not_to include("skipped gamma release_build")
  end

  it "defaults releases to pending release-state members" do
    write_ready_gem("alpha")
    write_ready_gem("beta")
    release_state_results = [
      release_state_result("alpha", "pending_release" => true),
      release_state_result("beta", "pending_release" => false)
    ]
    checker = instance_double(Kettle::Family::ReleaseStateCheck, results: release_state_results)
    allow(Kettle::Family::ReleaseStateCheck).to receive(:new).and_return(checker)
    out = StringIO.new

    status = described_class.call(["release", "--root", @tmpdir], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("* alpha")
    expect(out.string).to include("- beta")
    expect(out.string).to include("skipped alpha release_build")
    expect(out.string).not_to include("skipped beta release_build")
  end

  it "plans releases for only members requiring a version bump" do
    write_ready_gem("alpha")
    write_ready_gem("beta")
    write_ready_gem("gamma")
    release_state_results = [
      release_state_result("alpha", "unreleased_entries" => true, "bump_release_pending" => true),
      release_state_result("beta", "unreleased_entries" => true, "bump_release_pending" => false),
      release_state_result("gamma", "unreleased_entries" => false, "bump_release_pending" => false)
    ]
    checker = instance_double(Kettle::Family::ReleaseStateCheck, results: release_state_results)
    allow(Kettle::Family::ReleaseStateCheck).to receive(:new).and_return(checker)
    out = StringIO.new

    status = described_class.call(["release", "--root", @tmpdir, "--only", "bump"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("* alpha")
    expect(out.string).to include("- beta")
    expect(out.string).to include("- gamma")
    expect(out.string).to include("skipped alpha release_build")
    expect(out.string).not_to include("skipped beta release_build")
    expect(out.string).not_to include("skipped gamma release_build")
  end

  it "defaults version bumps to members requiring a bump" do
    write_gem("alpha")
    write_gem("beta")
    release_state_results = [
      release_state_result("alpha", "bump_release_pending" => true),
      release_state_result("beta", "bump_release_pending" => false)
    ]
    checker = instance_double(Kettle::Family::ReleaseStateCheck, results: release_state_results)
    allow(Kettle::Family::ReleaseStateCheck).to receive(:new).and_return(checker)
    out = StringIO.new

    status = described_class.call(["bump", "1.1.0", "--root", @tmpdir, "--check"], out: out, err: StringIO.new)

    expect(status).to eq(1)
    expect(out.string).to include("* alpha")
    expect(out.string).to include("- beta")
    expect(out.string).to include("failed alpha bump")
    expect(out.string).not_to include("beta bump")
  end

  it "plans templating for shortened release-state status tokens" do
    write_ready_gem("alpha")
    write_ready_gem("beta")
    write_ready_gem("gamma")
    release_state_results = [
      release_state_result("alpha", "unreleased_entries" => true, "prepared_release_pending" => false, "pending_release" => true),
      release_state_result("beta", "unreleased_entries" => false, "prepared_release_pending" => true, "pending_release" => true),
      release_state_result("gamma", "unreleased_entries" => true, "prepared_release_pending" => true, "pending_release" => true)
    ]
    checker = instance_double(Kettle::Family::ReleaseStateCheck, results: release_state_results)
    allow(Kettle::Family::ReleaseStateCheck).to receive(:new).and_return(checker)
    out = StringIO.new

    status = described_class.call(["template", "--root", @tmpdir, "--only", "pend,prep"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("- alpha")
    expect(out.string).to include("* beta")
    expect(out.string).to include("* gamma")
    expect(out.string).not_to include("skipped alpha prepare_template_dependencies")
    expect(out.string).to include("skipped beta prepare_template_dependencies")
    expect(out.string).to include("skipped gamma prepare_template_dependencies")
  end

  it "plans templating for only members matching release-state status tokens" do
    write_ready_gem("alpha")
    write_ready_gem("beta")
    write_ready_gem("gamma")
    release_state_results = [
      release_state_result("alpha", "unreleased_entries" => true, "prepared_release_pending" => false, "pending_release" => true),
      release_state_result("beta", "unreleased_entries" => false, "prepared_release_pending" => true, "pending_release" => true),
      release_state_result("gamma", "unreleased_entries" => false, "prepared_release_pending" => false, "pending_release" => false)
    ]
    checker = instance_double(Kettle::Family::ReleaseStateCheck, results: release_state_results)
    allow(Kettle::Family::ReleaseStateCheck).to receive(:new).and_return(checker)
    out = StringIO.new

    status = described_class.call(["template", "--root", @tmpdir, "--only", "unreleased"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("* alpha")
    expect(out.string).to include("- beta")
    expect(out.string).to include("- gamma")
    expect(out.string).to include("skipped alpha prepare_template_dependencies")
    expect(out.string).not_to include("skipped beta prepare_template_dependencies")
    expect(out.string).not_to include("skipped gamma prepare_template_dependencies")
  end

  it "intersects release-state status tokens with explicit member names" do
    write_ready_gem("alpha")
    write_ready_gem("beta")
    release_state_results = [
      release_state_result("alpha", "pending_release" => true),
      release_state_result("beta", "pending_release" => true)
    ]
    checker = instance_double(Kettle::Family::ReleaseStateCheck, results: release_state_results)
    allow(Kettle::Family::ReleaseStateCheck).to receive(:new).and_return(checker)
    out = StringIO.new

    status = described_class.call(["release", "--root", @tmpdir, "--only", "pending,alpha"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("* alpha")
    expect(out.string).to include("- beta")
  end

  it "includes CI snapshots in state only for pre-filtered members and supports --no-ci" do
    write_ready_gem("alpha")
    write_ready_gem("beta")
    release_state_results = [
      release_state_result("alpha", "unreleased_entries" => true, "pending_release" => true),
      release_state_result("beta", "unreleased_entries" => false, "pending_release" => false)
    ]
    checker = instance_double(Kettle::Family::ReleaseStateCheck, results: release_state_results)
    allow(Kettle::Family::ReleaseStateCheck).to receive(:new).and_return(checker)

    queried_members = nil
    allow(Kettle::Family::CiMonitor).to receive(:new) do |**kwargs|
      queried_members = kwargs.fetch(:members).map(&:name)
      instance_double(Kettle::Family::CiMonitor, snapshots: {"alpha" => {code: "P", state: :ok, branch: "main", status: "all green"}})
    end

    out = StringIO.new
    status = described_class.call(["state", "--root", @tmpdir, "--only", "unrel"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(queried_members).to eq(["alpha"])
    expect(out.string).to include("CI: GitHub Actions snapshot")
    expect(out.string.lines.find { |line| line.strip.match?(/\A\d+\s+alpha\s/) }.split.last).to eq("✅")

    expect(Kettle::Family::CiMonitor).not_to receive(:new)
    no_ci_out = StringIO.new
    no_ci_status = described_class.call(["state", "--root", @tmpdir, "--no-ci"], out: no_ci_out, err: StringIO.new)
    expect(no_ci_status).to eq(0)
    expect(no_ci_out.string).not_to include("CI: GitHub Actions snapshot")

    err = StringIO.new
    conflict_status = described_class.call(["state", "--root", @tmpdir, "--no-ci", "--only", "ci:fail"], out: StringIO.new, err: err)
    expect(conflict_status).to eq(1)
    expect(err.string).to include("--no-ci cannot be combined with ci:* selection tokens")
  end

  it "defaults release to excluding known failing CI, defers dependent gems, and lets explicit selection override deferral" do
    write_ready_gem("alpha")
    write_ready_gem("beta", dependencies: ["alpha"])
    write_ready_gem("solo")
    release_state_results = [
      release_state_result("alpha", "pending_release" => true),
      release_state_result("beta", "pending_release" => true),
      release_state_result("solo", "pending_release" => true)
    ]
    checker = instance_double(Kettle::Family::ReleaseStateCheck, results: release_state_results)
    allow(Kettle::Family::ReleaseStateCheck).to receive(:new).and_return(checker)

    ci_snapshots = {
      "alpha" => {code: "F", state: :pending, failed: [["current.yml", "failure", "https://example.test/1"]]},
      "beta" => {code: "P", state: :ok},
      "solo" => {code: "R", state: :pending}
    }
    allow(Kettle::Family::CiMonitor).to receive(:new).and_return(instance_double(Kettle::Family::CiMonitor, snapshots: ci_snapshots))

    out = StringIO.new
    status = described_class.call(["release", "--root", @tmpdir], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("- alpha")
    expect(out.string).to include("- beta")
    expect(out.string).to include("* solo")
    expect(out.string).to include("skipped alpha (ci: F)")
    expect(out.string).to include("deferred beta: waiting on pending dependency alpha (ci: F)")

    # Explicit member selection overrides dependency deferral.
    override_out = StringIO.new
    override_status = described_class.call(["release", "--root", @tmpdir, "--only", "beta"], out: override_out, err: StringIO.new)
    expect(override_status).to eq(0)
    expect(override_out.string).to include("* beta")
    expect(override_out.string).not_to include("deferred beta")

    # --publish --skip-ci and --local-ci bypass CI snapshot lookup completely.
    expect(Kettle::Family::CiMonitor).not_to receive(:new)
    skip_ci_out = StringIO.new
    skip_ci_status = described_class.call(["release", "--root", @tmpdir, "--publish", "--skip-ci"], out: skip_ci_out, err: StringIO.new)
    expect(skip_ci_status).to eq(0)
    expect(skip_ci_out.string).to include("* alpha")
    expect(skip_ci_out.string).to include("* beta")
    expect(skip_ci_out.string).to include("* solo")

    local_ci_out = StringIO.new
    local_ci_status = described_class.call(["release", "--root", @tmpdir, "--local-ci"], out: local_ci_out, err: StringIO.new)
    expect(local_ci_status).to eq(0)
    expect(local_ci_out.string).to include("* alpha")
    expect(local_ci_out.string).to include("* beta")
    expect(local_ci_out.string).to include("* solo")
  end

  it "prints command-specific help for member selection options" do
    out = StringIO.new

    status = described_class.call(["release", "--help"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("--only")
    expect(out.string).to include("unreleased/unrel, prepared/prep, pending/pend, bump")
    expect(out.string).to include("--exclude")
    expect(out.string).to include("--execute")
    expect(out.string).to include("--publish")
  end

  it "plans full bundle updates with bup" do
    write_gem("alpha")
    out = StringIO.new

    status = described_class.call(["bup", "--root", @tmpdir, "--json"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    result = JSON.parse(out.string).fetch("results").first
    expect(result.fetch("phase")).to eq("bup")
    expect(result.fetch("command")).to eq(%w[bundle update --all])
  end

  it "plans named bundle updates with bup ARG" do
    write_gem("alpha")
    out = StringIO.new

    status = described_class.call(["bup", "rake", "--root", @tmpdir, "--json"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    result = JSON.parse(out.string).fetch("results").first
    expect(result.fetch("phase")).to eq("bup")
    expect(result.fetch("command")).to eq(%w[bundle update rake])
  end

  it "plans bundler updates with bupb" do
    allow(Gem).to receive(:loaded_specs).and_return({"bundler" => double(version: Gem::Version.new("4.0.22"))})
    write_gem("alpha")
    out = StringIO.new

    status = described_class.call(["bupb", "--root", @tmpdir, "--json"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    result = JSON.parse(out.string).fetch("results").first
    expect(result.fetch("phase")).to eq("bupb")
    command = result.fetch("command")
    expect(command).to match(["bundle", /\A_\d+\.\d+\.\d+_\z/, "update", /\A--bundler=\d+\.\d+\.\d+\z/])
    expect(command.fetch(3)).to eq("--bundler=#{command.fetch(1).delete("_")}")
  end

  it "plans update-bundler without installing gems" do
    skip_for(engine: "ruby", versions: "head", reason: "requires an installed stable Bundler version")

    write_gem("alpha")
    out = StringIO.new

    expect(Kettle::Dev::BundlerPinning).not_to receive(:install_stable)
    status = described_class.call(["update-bundler", "--root", @tmpdir, "--json"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    report = JSON.parse(out.string)
    expect(report.fetch("command")).to eq("update-bundler")
    expect(report.fetch("results").first.fetch("phase")).to eq("update-bundler")
  end

  it "delegates the Bundler install to Kettle::Dev::BundlerPinning" do
    command = described_class::UpdateBundler.new(stdout: StringIO.new, stderr: StringIO.new)

    expect(Kettle::Dev::BundlerPinning).to receive(:install_stable).with(no_args)

    command.send(:install_latest_stable_bundler)
  end

  it "wraps an install failure in a family Error" do
    command = described_class::UpdateBundler.new(stdout: StringIO.new, stderr: StringIO.new)
    allow(Kettle::Dev::BundlerPinning).to receive(:install_stable).and_raise(StandardError, "boom")

    expect { command.send(:install_latest_stable_bundler) }
      .to raise_error(Kettle::Family::Error, /could not install latest stable Bundler.*boom/)
  end

  it "plans bundle exec commands with bex" do
    write_gem("alpha")
    out = StringIO.new

    status = described_class.call(["bex", "rake", "spec", "--root", @tmpdir, "--json"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    result = JSON.parse(out.string).fetch("results").first
    expect(result.fetch("phase")).to eq("bex")
    expect(result.fetch("command")).to eq(%w[bundle exec rake spec])
  end

  it "preserves bundle exec command flags after the option separator" do
    write_gem("alpha")
    out = StringIO.new

    status = described_class.call(["bex", "--root", @tmpdir, "--json", "--", "rake", "spec", "--trace"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    result = JSON.parse(out.string).fetch("results").first
    expect(result.fetch("command")).to eq(%w[bundle exec rake spec --trace])
  end

  it "rejects bex without a command" do
    err = StringIO.new

    status = described_class.call(["bex", "--root", @tmpdir], out: StringIO.new, err: err)

    expect(status).to eq(1)
    expect(err.string).to include("bex requires COMMAND")
  end

  it "plans local dependency installs before selected family members" do
    write_gem("alpha")
    dep_root = File.join(@tmpdir, "deps", "token-resolver")
    write_gem_at(dep_root, "token-resolver")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      install:
        local_dependencies:
          - deps/token-resolver
    YAML
    out = StringIO.new

    status = described_class.call(["install", "--root", @tmpdir], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("skipped token-resolver install")
    expect(out.string).to include("skipped alpha install")
    expect(out.string.index("token-resolver install")).to be < out.string.index("alpha install")
  end

  it "plans local installs across configured release target branches" do
    write_gem("alpha")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      release:
        target_branches:
          - r1_8-even-v0
          - r1_9-even-v2
    YAML
    out = StringIO.new

    status = described_class.call(["install", "--root", @tmpdir], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string.scan("release_checkout").size).to eq(2)
    expect(out.string.scan("alpha install").size).to eq(2)
  end

  it "skips main when planning local installs across configured release target branches" do
    write_gem("alpha")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      release:
        target_branches:
          - main
          - r1_8-even-v0
    YAML
    out = StringIO.new

    status = described_class.call(["install", "--root", @tmpdir], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("release targets: r1_8-even-v0")
    expect(out.string).not_to include("git checkout main")
    expect(out.string.scan("release_checkout").size).to eq(1)
    expect(out.string.scan("alpha install").size).to eq(1)
  end

  it "returns failure status for readiness check failures" do
    write_gem("alpha")
    out = StringIO.new

    status = described_class.call(["check", "--root", @tmpdir], out: out, err: StringIO.new)

    expect(status).to eq(1)
    expect(out.string).to include("failed alpha check")
    expect(out.string).to include("resume: kettle-family check --start-at alpha")
  end

  it "includes branch lane auditing in readiness checks" do
    write_gem("alpha")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      branch_lanes:
        ruby18:
          branch: r1_8-even-v0
          version: "2"
          members:
            - alpha
    YAML
    out = StringIO.new

    status = described_class.call(["check", "--root", @tmpdir], out: out, err: StringIO.new)

    expect(status).to eq(1)
    expect(out.string).to include("ok ruby18 branch_lane_audit")
    expect(out.string).to include("failed alpha check")
  end

  it "plans template commands with member commits by default" do
    write_gem("alpha")
    out = StringIO.new

    status = described_class.call(["template", "--root", @tmpdir], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("skipped alpha template")
    expect(out.string).not_to include("family_commit")
  end

  it "includes main when planning templating across configured release target branches" do
    write_gem("alpha")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      release:
        target_branches:
          - main
          - r1_8-even-v0
    YAML
    out = StringIO.new

    status = described_class.call(["template", "--root", @tmpdir], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("release targets: main, r1_8-even-v0")
    expect(out.string.scan("release_checkout").size).to eq(2)
    expect(out.string.scan("alpha template").size).to eq(2)
  end

  it "includes main when planning GitHub Actions SHA pinning across configured release target branches" do
    write_gem("alpha")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      release:
        target_branches:
          - main
          - r1_8-even-v0
    YAML
    out = StringIO.new

    status = described_class.call(["gha-sha-pins", "--root", @tmpdir], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("release targets: main, r1_8-even-v0")
    expect(out.string.scan("release_checkout").size).to eq(2)
    expect(out.string.scan("alpha gha-sha-pins").size).to eq(2)
    expect(out.string.scan("alpha commit_gha_sha_pins").size).to eq(2)
  end

  it "passes GitHub Actions SHA pin check and upgrade options through the CLI" do
    write_gem("alpha")
    out = StringIO.new

    status = described_class.call(["gha-sha-pins", "--root", @tmpdir, "--check", "--upgrade", "minor", "--json"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    result = JSON.parse(out.string).fetch("results").first
    expect(result.fetch("phase")).to eq("gha-sha-pins")
    command = result.fetch("command")
    expect(command.first).to eq(RbConfig.ruby)
    expect(command[1]).to end_with("/exe/kettle-gha-pins")
    expect(command).to include("--check", "--upgrade", "minor", "--events")
  end

  it "plans workflow environment overrides after mise" do
    write_gem("alpha")
    File.write(File.join(@tmpdir, "alpha", "mise.toml"), "[env]\nK_JEM_TEMPLATING = \"false\"\n")
    out = StringIO.new

    status = described_class.call(
      [
        "template",
        "--root",
        @tmpdir,
        "--env",
        "K_JEM_TEMPLATING=true",
        "--env",
        "STRUCTUREDMERGE_DEV=/workspace/structuredmerge/ruby/gems",
        "--json"
      ],
      out: out,
      err: StringIO.new
    )

    expect(status).to eq(0)
    result = JSON.parse(out.string).fetch("results").find { |entry| entry.fetch("phase") == "template" }
    command = result.fetch("command")
    expected_command = [
      "mise",
      "exec",
      "-C",
      File.join(@tmpdir, "alpha"),
      "--",
      "env",
      "-u",
      "DEBUG",
      "-u",
      "DEBUG_RESOLVER",
      "-u",
      "DEBUG_RESOLVER_TREE",
      "-u",
      "BUNDLER_DEBUG_RESOLVER",
      "-u",
      "BUNDLER_DEBUG_RESOLVER_TREE",
      "-u",
      "DEBUG_COMPACT_INDEX",
      "-u",
      "MOLINILLO_DEBUG",
      "#{File.basename(@tmpdir).gsub(/[^A-Za-z0-9]+/, "_").upcase}_DEV=#{@tmpdir}",
      "BUNDLE_DISABLE_CHECKSUM_VALIDATION=true",
      "KETTLE_JEM_GIT_LOCK=#{File.join(@tmpdir, ".git", "kettle-family-template-commit.lock")}",
      "KETTLE_JEM_GIT_COMMIT_LOCK=#{File.join(@tmpdir, ".git", "kettle-family-template-commit.lock")}",
      "K_JEM_TEMPLATING=true",
      "STRUCTUREDMERGE_DEV=/workspace/structuredmerge/ruby/gems",
      "KETTLE_JEM_QUIET=true",
      "KETTLE_JEM_DEBUG=false",
      "KETTLE_DEV_DEBUG=false",
      "STRUCTUREDMERGE_DEBUG=false",
      "BUNDLE_QUIET=true",
      "BUNDLE_DEBUG=false",
      "BUNDLER_DEBUG=false",
      "BUNDLE_VERBOSE=false",
      "BUNDLE_SILENCE_DEPRECATIONS=true",
      "BUNDLE_SILENCE_ROOT_WARNING=true",
      "BUNDLE_SUPPRESS_INSTALL_USING_MESSAGES=true",
      "KETTLE_FAMILY_WAVE_JOBS=1",
      "sh",
      "-c",
      "kettle-jem install --quiet --events"
    ]
    if Gem.win_platform?
      expect(command[0...3]).to eq(["mise", "exec", "-C"])
      expect(Kettle::Family::Paths.same?(command.fetch(3), File.join(@tmpdir, "alpha"))).to be(true)
      expect(command[4...9]).to eq(["--", "ruby", "--disable=rubyopt", "-e", Kettle::Family::CommandRunner::WINDOWS_ENV_EXEC_SCRIPT])
      expect(command).to include(
        "DEBUG", "DEBUG_RESOLVER", "DEBUG_RESOLVER_TREE", "MOLINILLO_DEBUG",
        "#{File.basename(@tmpdir).gsub(/[^A-Za-z0-9]+/, "_").upcase}_DEV=#{@tmpdir}",
        "STRUCTUREDMERGE_DEV=/workspace/structuredmerge/ruby/gems", "--"
      )
      expect(command.last(3)).to eq(["sh", "-c", "kettle-jem install --quiet --events"])
    else
      expect(command.length).to eq(expected_command.length)
      expect(command[0...3]).to eq(expected_command[0...3])
      expect(Kettle::Family::Paths.same?(command.fetch(3), expected_command.fetch(3))).to be(true)
      expect(command.drop(4)).to eq(expected_command.drop(4))
    end
  end

  it "preserves template debug environment only when debug is enabled" do
    write_gem("alpha")
    File.write(File.join(@tmpdir, "alpha", "mise.toml"), "[env]\nDEBUG = \"false\"\n")
    out = StringIO.new

    status = described_class.call(
      [
        "template",
        "--root",
        @tmpdir,
        "--env",
        "DEBUG=true",
        "--env",
        "BUNDLE_DEBUG=true",
        "--debug",
        "--json"
      ],
      out: out,
      err: StringIO.new
    )

    expect(status).to eq(0)
    result = JSON.parse(out.string).fetch("results").find { |entry| entry.fetch("phase") == "prepare_template_dependencies" }
    command = result.fetch("command")
    expect(command).to include("DEBUG=true", "BUNDLE_DEBUG=true")
    expect(command).not_to include("DEBUG=false", "BUNDLE_DEBUG=false")
  end

  it "passes template verbose mode through to kettle-jem" do
    write_gem("alpha")
    File.write(File.join(@tmpdir, "alpha", "mise.toml"), "[env]\n")
    out = StringIO.new

    status = described_class.call(
      ["template", "--root", @tmpdir, "--verbose", "--json"],
      out: out,
      err: StringIO.new
    )

    expect(status).to eq(0)
    result = JSON.parse(out.string).fetch("results").find { |entry| entry.fetch("phase") == "template" }
    command = result.fetch("command")
    expect(command).to include("KETTLE_JEM_VERBOSE=true")
    expect(command.last(3)).to eq(["sh", "-c", "kettle-jem install --verbose --events"])
    expect(command).not_to include("KETTLE_JEM_QUIET=true")
    expect(command).not_to include("BUNDLE_QUIET=true")
  end

  it "rejects invalid workflow environment overrides" do
    write_gem("alpha")
    err = StringIO.new

    status = described_class.call(["template", "--root", @tmpdir, "--env", "not-valid"], out: StringIO.new, err: err)

    expect(status).to eq(1)
    expect(err.string).to include("--env requires KEY=VALUE")
  end

  it "rejects invalid --branch overrides" do
    write_gem("alpha")
    err = StringIO.new

    status = described_class.call(["template", "--root", @tmpdir, "--branch", "no-colon"], out: StringIO.new, err: err)

    expect(status).to eq(1)
    expect(err.string).to include("--branch requires MEMBER:BRANCH")
  end

  it "accepts --branch MEMBER:BRANCH overrides" do
    write_gem("alpha")

    status = described_class.call(
      ["template", "--root", @tmpdir, "--branch", "alpha:feat/wip", "--branch", "beta:1-4-stable"],
      out: StringIO.new,
      err: StringIO.new
    )

    expect(status).to eq(0)
  end

  it "rejects stray positional arguments after options" do
    write_gem("alpha")
    err = StringIO.new

    status = described_class.call(
      ["template", "--root", @tmpdir, "--env", "K_JEM_TEMPLATING=true", "STRUCTUREDMERGE_DEV=/workspace"],
      out: StringIO.new,
      err: err
    )

    expect(status).to eq(1)
    expect(err.string).to include("unexpected argument(s): STRUCTUREDMERGE_DEV=/workspace")
  end

  it "checks version bumps without writing", :prism do
    write_gem("alpha")
    out = StringIO.new

    status = described_class.call(["bump", "1.1.0", "--root", @tmpdir, "--only", "alpha", "--check"], out: out, err: StringIO.new)

    expect(status).to eq(1)
    expect(out.string).to include("failed alpha bump")
    expect(out.string).to include("version changes required")
  end

  it "accepts kettle-bump style version bump targets", :prism do
    write_gem("alpha")
    initialize_git_repo(@tmpdir)
    out = StringIO.new

    status = described_class.call(["bump", "patch", "--root", @tmpdir, "--only", "alpha", "--execute"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("alpha bump")
    expect(out.string).to include("alpha commit_version_bump")
    expect(File.read(File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb"))).to include('VERSION = "1.0.1"')
  end

  it "refuses to bump a mid-prep member whose version already leads its latest changelog release", :prism do
    write_gem("alpha")
    set_gem_version(File.join(@tmpdir, "alpha"), "alpha", "1.0.1")
    File.write(File.join(@tmpdir, "alpha", "CHANGELOG.md"), "## [Unreleased]\n\n- fix\n\n## [1.0.0] - 2026-01-01\n")
    initialize_git_repo(@tmpdir)
    out = StringIO.new

    status = described_class.call(["bump", "patch", "--root", @tmpdir, "--only", "alpha", "--execute"], out: out, err: StringIO.new)

    expect(status).to eq(1)
    expect(out.string).to include("failed alpha bump")
    expect(out.string).to include("already ahead of latest released 1.0.0")
    expect(File.read(File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb"))).to include('VERSION = "1.0.1"')
  end

  it "reports members a failed bump never reached as skipped in the event stream", :prism do
    write_gem("alpha")
    write_gem("beta")
    set_gem_version(File.join(@tmpdir, "alpha"), "alpha", "1.0.1")
    File.write(File.join(@tmpdir, "alpha", "CHANGELOG.md"), "## [Unreleased]\n\n- fix\n\n## [1.0.0] - 2026-01-01\n")
    initialize_git_repo(@tmpdir)
    out = StringIO.new

    described_class.call(["bump", "patch", "--root", @tmpdir, "--only", "alpha,beta", "--execute", "--events"], out: out, err: StringIO.new)

    completes = out.string.lines.select { |line| line.start_with?("{") }.map { |line| JSON.parse(line) }.select { |event| event["type"] == "member_complete" }
    expect(completes.to_h { |event| [event["member"], event["status"]] }).to eq("alpha" => "failed", "beta" => "skipped")
  end

  it "bumps a mid-prep member with --force", :prism do
    write_gem("alpha")
    set_gem_version(File.join(@tmpdir, "alpha"), "alpha", "1.0.1")
    File.write(File.join(@tmpdir, "alpha", "CHANGELOG.md"), "## [Unreleased]\n\n- fix\n\n## [1.0.0] - 2026-01-01\n")
    initialize_git_repo(@tmpdir)
    out = StringIO.new

    status = described_class.call(["bump", "patch", "--root", @tmpdir, "--only", "alpha", "--execute", "--force"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(File.read(File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb"))).to include('VERSION = "1.0.2"')
  end

  it "still checks a mid-prep member in --check mode without the guard blocking", :prism do
    write_gem("alpha")
    set_gem_version(File.join(@tmpdir, "alpha"), "alpha", "1.0.1")
    File.write(File.join(@tmpdir, "alpha", "CHANGELOG.md"), "## [Unreleased]\n\n- fix\n\n## [1.0.0] - 2026-01-01\n")
    out = StringIO.new

    status = described_class.call(["bump", "patch", "--root", @tmpdir, "--only", "alpha", "--check"], out: out, err: StringIO.new)

    expect(status).to eq(1)
    expect(out.string).to include("failed alpha bump")
    expect(out.string).to include("version changes required")
  end

  it "fails closed when another process holds the family bump lock", :prism do
    write_gem("alpha")
    initialize_git_repo(@tmpdir)
    lock_path = File.join(@tmpdir, "tmp", "kettle-family", "bump.lock")
    FileUtils.mkdir_p(File.dirname(lock_path))
    File.open(lock_path, File::RDWR | File::CREAT, 0o644) do |holder|
      holder.flock(File::LOCK_EX)
      holder.write("pid 999999, started 2026-01-01T00:00:00Z")
      holder.flush
      out = StringIO.new
      err = StringIO.new

      status = described_class.call(["bump", "patch", "--root", @tmpdir, "--only", "alpha", "--execute"], out: out, err: err)

      expect(status).to eq(1)
      expect(err.string).to include("another family bump is in progress")
      expect(err.string).to include("pid 999999")
      expect(File.read(File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb"))).to include('VERSION = "1.0.0"')
    end
  end

  it "bumps after the family bump lock is released", :prism do
    write_gem("alpha")
    initialize_git_repo(@tmpdir)
    lock_path = File.join(@tmpdir, "tmp", "kettle-family", "bump.lock")
    FileUtils.mkdir_p(File.dirname(lock_path))
    File.open(lock_path, File::RDWR | File::CREAT, 0o644) { |holder| holder.flock(File::LOCK_EX) }
    out = StringIO.new

    status = described_class.call(["bump", "patch", "--root", @tmpdir, "--only", "alpha", "--execute"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(File.read(File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb"))).to include('VERSION = "1.0.1"')
  end

  it "does not require the family bump lock in --check mode", :prism do
    write_gem("alpha")
    lock_path = File.join(@tmpdir, "tmp", "kettle-family", "bump.lock")
    FileUtils.mkdir_p(File.dirname(lock_path))
    File.open(lock_path, File::RDWR | File::CREAT, 0o644) do |holder|
      holder.flock(File::LOCK_EX)
      out = StringIO.new

      status = described_class.call(["bump", "patch", "--root", @tmpdir, "--only", "alpha", "--check"], out: out, err: StringIO.new)

      expect(status).to eq(1)
      expect(out.string).to include("version changes required")
    end
  end

  it "honors release-state latest_released over the changelog fallback in the mid-prep guard", :prism do
    write_gem("alpha")
    File.write(File.join(@tmpdir, "alpha", "CHANGELOG.md"), "## [Unreleased]\n\n- fix\n\n## [1.0.0] - 2026-01-01\n")
    initialize_git_repo(@tmpdir)
    allow(Kettle::Family::ReleaseStateCheck).to receive(:new).and_return(
      instance_double(
        Kettle::Family::ReleaseStateCheck,
        results: [release_state_result("alpha", "latest_released" => "1.0.0", "unreleased_entries" => true, "bump_release_pending" => true)]
      )
    )
    out = StringIO.new

    status = described_class.call(["bump", "patch", "--root", @tmpdir, "--only", "bump", "--execute"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(File.read(File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb"))).to include('VERSION = "1.0.1"')
  end

  it "bumps exact family dependency pins in release-wave order", :prism do
    write_gem("alpha")
    write_gem("beta")
    write_exact_development_dependency("alpha", "beta", "= 1.0.0")
    write_exact_development_dependency("beta", "alpha", "= 1.0.0")
    out = StringIO.new

    status = described_class.call(["bump", "patch", "--root", @tmpdir, "--only", "alpha,beta", "--execute", "--no-commit"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(File.read(File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb"))).to include('VERSION = "1.0.1"')
    expect(File.read(File.join(@tmpdir, "beta", "lib", "beta", "version.rb"))).to include('VERSION = "1.0.1"')
    expect(File.read(File.join(@tmpdir, "alpha", "alpha.gemspec"))).to include('add_development_dependency "beta", "= 1.0.0"')
    expect(File.read(File.join(@tmpdir, "beta", "beta.gemspec"))).to include('add_development_dependency "alpha", "= 1.0.1"')
  end

  it "bumps only the independent local-changelog member that needs a bump", :prism do
    write_gem("alpha")
    write_gem("beta")
    write_gem("gamma")
    alpha_root = File.join(@tmpdir, "alpha")
    beta_root = File.join(@tmpdir, "beta")
    set_gem_version(alpha_root, "alpha", "1.1.0")
    set_gem_version(beta_root, "beta", "1.1.0")
    File.write(File.join(@tmpdir, "CHANGELOG.md"), "## [Unreleased]\n")
    File.write(File.join(@tmpdir, "beta", "CHANGELOG.md"), "## [Unreleased]\n")
    File.write(File.join(@tmpdir, "gamma", "CHANGELOG.md"), "## [Unreleased]\n")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      family:
        mode: monorepo
      members:
        roots:
          - alpha
          - beta
          - gamma
      changelog:
        mode: root
        version_file: alpha/lib/alpha/version.rb
    YAML
    results = [
      release_state_result("alpha", {
        "version" => "1.1.0",
        "latest_released" => "1.0.0",
        "unreleased_entries" => true,
        "bump_release_pending" => false
      }),
      release_state_result("beta", {
        "version" => "1.1.0",
        "latest_released" => "1.1.0",
        "unreleased_entries" => true,
        "bump_release_pending" => true
      }),
      release_state_result("gamma", {
        "version" => "1.1.0",
        "latest_released" => "1.0.0",
        "unreleased_entries" => true,
        "bump_release_pending" => false
      })
    ]
    checker = instance_double(Kettle::Family::ReleaseStateCheck, results: results)
    allow(Kettle::Family::ReleaseStateCheck).to receive(:new).and_return(checker)
    out = StringIO.new

    status = described_class.call(["bump", "patch", "--root", @tmpdir, "--only", "bump", "--execute", "--no-commit"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).not_to include("alpha bump")
    expect(out.string).to include("beta bump\n    1.1.0 -> 1.1.1")
    expect(out.string).not_to include("gamma bump")
    expect(File.read(File.join(alpha_root, "lib", "alpha", "version.rb"))).to include('VERSION = "1.1.0"')
    expect(File.read(File.join(beta_root, "lib", "beta", "version.rb"))).to include('VERSION = "1.1.1"')
  end

  it "excludes an already-bumped local-changelog member when shared members need a bump", :prism do
    write_gem("alpha")
    write_gem("beta")
    write_gem("local")
    File.write(File.join(@tmpdir, "CHANGELOG.md"), "## [Unreleased]\n")
    File.write(File.join(@tmpdir, "local", "CHANGELOG.md"), "## [Unreleased]\n")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      family:
        mode: monorepo
      members:
        roots:
          - alpha
          - beta
          - local
      changelog:
        mode: root
        version_file: alpha/lib/alpha/version.rb
    YAML
    results = [
      release_state_result("alpha", "version" => "1.0.0", "latest_released" => "1.0.0", "unreleased_entries" => true, "bump_release_pending" => true),
      release_state_result("beta", "version" => "1.0.0", "latest_released" => "1.0.0", "unreleased_entries" => true, "bump_release_pending" => true),
      release_state_result("local", "version" => "1.1.0", "latest_released" => "1.0.0", "unreleased_entries" => true, "bump_release_pending" => false)
    ]
    checker = instance_double(Kettle::Family::ReleaseStateCheck, results: results)
    allow(Kettle::Family::ReleaseStateCheck).to receive(:new).and_return(checker)
    out = StringIO.new

    status = described_class.call(["bump", "patch", "--root", @tmpdir, "--only", "bump", "--check"], out: out, err: StringIO.new)

    expect(status).to eq(1)
    expect(out.string).to include("failed alpha bump", "failed beta bump")
    expect(out.string).not_to include("local bump")
  end

  it "keeps bump-version as a deprecated alias", :prism do
    write_gem("alpha")
    out = StringIO.new
    err = StringIO.new

    status = described_class.call(["bump-version", "1.1.0", "--root", @tmpdir, "--only", "alpha", "--check"], out: out, err: err)

    expect(status).to eq(1)
    expect(err.string).to include("bump-version is deprecated; use bump instead")
    expect(out.string).to include("failed alpha bump-version")
  end

  it "describes the accepted bump-version targets when omitted" do
    err = StringIO.new

    status = described_class.call(["bump"], out: StringIO.new, err: err)

    expect(status).to eq(1)
    expect(err.string).to include("bump requires VERSION, major, minor, patch, pre, or rec")
  end

  it "recommends a bump level without planning a bump", :prism do
    write_gem("alpha")
    system("git", "init", "--quiet", @tmpdir, exception: true)
    out = StringIO.new

    status = described_class.call(["bump", "rec", "--root", @tmpdir, "--only", "alpha", "--strategy", "zerover"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("ok alpha bump-rec", "no release tag found for alpha; nothing to compare with")
    expect(out.string).not_to include("bump-version")
  end

  it "accepts --strategy only with rec" do
    err = StringIO.new

    status = described_class.call(["bump", "patch", "--strategy", "zerover"], out: StringIO.new, err: err)

    expect(status).to eq(1)
    expect(err.string).to include("--strategy goes with rec")
  end

  it "plans version bumps across configured release target branches", :prism do
    write_gem("alpha")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      release:
        target_branches:
          - r1_8-even-v0
          - r1_9-even-v2
    YAML
    out = StringIO.new

    status = described_class.call(["bump-version", "1.1.0", "--root", @tmpdir, "--only", "alpha"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string.scan("release_checkout").size).to eq(2)
    expect(out.string.scan("alpha bump-version").size).to eq(2)
    expect(out.string.scan("alpha commit_version_bump").size).to eq(2)
  end

  it "plans version bump commits across configured release target branches", :prism do
    write_gem("alpha")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      release:
        target_branches:
          - r1
          - r2
    YAML
    initialize_git_repo(@tmpdir, branches: %w[r1 r2])
    out = StringIO.new

    status = described_class.call(["bump-version", "patch", "--root", @tmpdir, "--only", "alpha", "--execute"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string.scan("release_checkout").size).to eq(2)
    expect(out.string.scan("alpha bump-version").size).to eq(2)
    expect(out.string.scan("alpha commit_version_bump").size).to eq(2)
    expect(out.string).to include("1.0.0 -> 1.0.1")
    expect(out.string).to include("updated")
    expect(out.string).not_to include("would update")
  end

  it "plans version bumps across member-local release target branches", :prism do
    write_gem("alpha")
    File.write(File.join(@tmpdir, "alpha", ".kettle-family.yml"), <<~YAML)
      release:
        target_branches:
          - r1
          - r2
    YAML
    out = StringIO.new

    status = described_class.call(["bump-version", "patch", "--root", @tmpdir, "--only", "alpha"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("member release targets:")
    expect(out.string).to include("alpha: r1, r2")
    expect(out.string.scan("release_checkout").size).to eq(2)
    expect(out.string.scan("alpha bump-version").size).to eq(2)
    expect(out.string.scan("alpha commit_version_bump").size).to eq(2)
  end

  it "plans local installs across member-local release target branches" do
    write_gem("alpha")
    File.write(File.join(@tmpdir, "alpha", ".kettle-family.yml"), <<~YAML)
      release:
        target_branches:
          - main
          - r1
          - r2
    YAML
    out = StringIO.new

    status = described_class.call(["install", "--root", @tmpdir], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("member release targets:")
    expect(out.string).to include("alpha: r1, r2")
    expect(out.string).not_to include("git checkout main")
    expect(out.string.scan("release_checkout").size).to eq(2)
    expect(out.string.scan("alpha install").size).to eq(2)
  end

  it "plans local installs across root member release target branches" do
    write_gem("alpha")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      release:
        member_target_branches:
          alpha:
            - main
            - r1
            - r2
    YAML
    out = StringIO.new

    status = described_class.call(["install", "--root", @tmpdir], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("member release targets:")
    expect(out.string).to include("alpha: r1, r2")
    expect(out.string).not_to include("git checkout main")
    expect(out.string.scan("release_checkout").size).to eq(2)
    expect(out.string.scan("alpha install").size).to eq(2)
  end

  it "patch-bumps root-configured member target branches from each checked-out branch version", :prism do
    write_gem("alpha")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      family:
        mode: sibling_repos
      members:
        roots:
          - alpha
      release:
        member_target_branches:
          alpha:
            - r1
            - r2
    YAML
    alpha_root = File.join(@tmpdir, "alpha")
    initialize_git_repo(alpha_root, branches: %w[r1 r2])
    default_branch = run_git(alpha_root, "branch", "--show-current").strip
    set_gem_version(alpha_root, "alpha", "10.0.0")
    run_git(alpha_root, "add", ".")
    run_git(alpha_root, "commit", "--quiet", "-m", "Set default branch version")
    run_git(alpha_root, "switch", "--quiet", "r1")
    set_gem_version(alpha_root, "alpha", "0.1.0")
    run_git(alpha_root, "add", ".")
    run_git(alpha_root, "commit", "--quiet", "-m", "Set r1 version")
    run_git(alpha_root, "switch", "--quiet", "r2")
    set_gem_version(alpha_root, "alpha", "2.3.4")
    run_git(alpha_root, "add", ".")
    run_git(alpha_root, "commit", "--quiet", "-m", "Set r2 version")
    run_git(alpha_root, "switch", "--quiet", default_branch)
    out = StringIO.new

    status = described_class.call(["bump-version", "patch", "--root", @tmpdir, "--only", "alpha", "--execute"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("0.1.0 -> 0.1.1")
    expect(out.string).to include("2.3.4 -> 2.3.5")
    expect(out.string).not_to include("10.0.0 -> 10.0.1")
    expect(run_git(alpha_root, "show", "r1:lib/alpha/version.rb")).to include('VERSION = "0.1.1"')
    expect(run_git(alpha_root, "show", "r2:lib/alpha/version.rb")).to include('VERSION = "2.3.5"')
    expect(run_git(alpha_root, "show", "#{default_branch}:lib/alpha/version.rb")).to include('VERSION = "10.0.0"')
  end

  it "plans local installs from member-local release target config on another branch" do
    write_gem("alpha")
    initialize_git_repo(@tmpdir)
    run_git(@tmpdir, "switch", "--quiet", "-c", "branch-stack-config")
    FileUtils.mkdir_p(File.join(@tmpdir, "alpha", ".kettle"))
    File.write(File.join(@tmpdir, "alpha", ".kettle", "family.yml"), <<~YAML)
      release:
        target_branches:
          - r1
          - r2
    YAML
    run_git(@tmpdir, "add", ".")
    run_git(@tmpdir, "commit", "--quiet", "-m", "Add branch stack config")
    run_git(@tmpdir, "switch", "--quiet", "-")
    out = StringIO.new

    status = described_class.call(["install", "--root", @tmpdir], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("alpha: r1, r2")
    expect(out.string.scan("release_checkout").size).to eq(2)
    expect(out.string.scan("alpha install").size).to eq(2)
  end

  it "plans changelog entry additions per member" do
    write_gem("alpha")
    out = StringIO.new

    status = described_class.call(
      ["add-changelog", "--root", @tmpdir, "--section", "Changed", "--entry", "Added support for JRuby 10.1.", "--json"],
      out: out,
      err: StringIO.new
    )

    expect(status).to eq(0)
    result = JSON.parse(out.string).fetch("results").first
    expect(result.fetch("phase")).to eq("add-changelog")
    expect(result.fetch("command")).to eq([
      File.join(Gem.bindir, "kettle-changelog"),
      "--add-unreleased-entry",
      "--section",
      "Changed",
      "--entry",
      "Added support for JRuby 10.1."
    ])
  end

  it "plans changelog entry additions across configured release target branches" do
    write_gem("alpha")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      release:
        target_branches:
          - r1_8-even-v0
          - r1_9-even-v2
    YAML
    out = StringIO.new

    status = described_class.call(
      ["add-changelog", "--root", @tmpdir, "--section", "Changed", "--entry", "Added support for JRuby 10.1."],
      out: out,
      err: StringIO.new
    )

    expect(status).to eq(0)
    expect(out.string.scan("release_checkout").size).to eq(2)
    expect(out.string.scan("alpha add-changelog").size).to eq(2)
    expect(out.string.scan("commit_changelog").size).to eq(2)
  end

  it "plans changelog entry additions across member-local release target branches" do
    write_gem("alpha")
    File.write(File.join(@tmpdir, "alpha", ".kettle-family.yml"), <<~YAML)
      release:
        target_branches:
          - r1
          - r2
    YAML
    out = StringIO.new

    status = described_class.call(
      ["add-changelog", "--root", @tmpdir, "--section", "Changed", "--entry", "Added support for JRuby 10.1."],
      out: out,
      err: StringIO.new
    )

    expect(status).to eq(0)
    expect(out.string).to include("alpha: r1, r2")
    expect(out.string.scan("release_checkout").size).to eq(2)
    expect(out.string.scan("alpha add-changelog").size).to eq(2)
  end

  # A branch stack must be bumped per branch: a branch already released with
  # nothing pending has nothing to bump, and bumping the whole stack is how
  # released branches got version bumps they never needed.
  describe "per-branch bump filtering" do
    let(:member) { Kettle::Family::Member.new(name: "alpha", root: "alpha", version: "1.0.0") }
    let(:results) do
      [
        branch_state("alpha", "r1_8-even-v0", "unreleased_entries" => false, "bump_release_pending" => false),
        branch_state("alpha", "r2_1-even-v6", "unreleased_entries" => true, "bump_release_pending" => true),
        branch_state("alpha", "main", "unreleased_entries" => true, "bump_release_pending" => false)
      ]
    end

    it "skips stack branches with no pending bump and bumps the rest" do
      cli = described_class.allocate

      expect(cli.send(:branch_bump_skip_result, member: member, branch: "r2_1-even-v6", command: "bump", options: {only: "bump"}, release_state_results: results)).to be_nil
      skipped = cli.send(:branch_bump_skip_result, member: member, branch: "main", command: "bump", options: {only: "bump"}, release_state_results: results)
      expect(skipped).to be_ok
      expect(skipped.skipped).to be(true)
      expect(skipped.branch).to eq("main")
      expect(skipped.reason).to eq("no version bump pending on main")
    end

    it "honors an explicit member request without per-branch filtering" do
      cli = described_class.allocate

      expect(cli.send(:branch_bump_skip_result, member: member, branch: "r1_8-even-v0", command: "bump", options: {only: "alpha"}, release_state_results: results)).to be_nil
    end

    it "does not filter commands that are not bumps" do
      cli = described_class.allocate

      expect(cli.send(:branch_bump_skip_result, member: member, branch: "r1_8-even-v0", command: "install", options: {only: "bump"}, release_state_results: results)).to be_nil
    end

    it "bumps every branch when no branch state was collected" do
      cli = described_class.allocate

      expect(cli.send(:branch_bump_skip_result, member: member, branch: "r1_8-even-v0", command: "bump", options: {only: "bump"}, release_state_results: nil)).to be_nil
    end
  end

  def branch_state(member_name, branch, state)
    Kettle::Family::ReleaseStateResult.new(
      member_name: member_name,
      command: %w[kettle-changelog --release-state --json],
      workdir: member_name,
      status: 0,
      success: true,
      stdout: "",
      stderr: "",
      elapsed_seconds: 0.0,
      state: state,
      branch: branch
    )
  end

  it "plans releases in fixed configured order" do
    write_ready_gem("alpha")
    write_ready_gem("beta")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      members:
        order:
          mode: fixed
          hints:
            - beta
            - alpha
    YAML
    out = StringIO.new

    status = described_class.call(["release", "--root", @tmpdir, "--only", "alpha,beta"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("release mode: build-only")
    expect(out.string.index("* beta")).to be < out.string.index("* alpha")
    expect(out.string).to include("skipped beta release_build")
  end

  it "lists release members in planned wave order" do
    write_ready_gem("alpha", dependencies: ["beta"])
    write_ready_gem("beta")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      members:
        order:
          mode: fixed
          hints:
            - alpha
            - beta
    YAML
    out = StringIO.new

    status = described_class.call(["release", "--root", @tmpdir, "--only", "alpha,beta"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string.index("* beta")).to be < out.string.index("* alpha")
  end

  it "prints publish mode when release publishing is requested" do
    write_ready_gem("alpha")
    out = StringIO.new

    status = described_class.call(["release", "--root", @tmpdir, "--only", "alpha", "--publish"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("release mode: publish")
    expect(out.string).to include("skipped alpha release_publish")
  end

  it "prints configured release target branches in release plans" do
    write_ready_gem("alpha")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      release:
        target_branches:
          - r1_8-even-v0
          - r1_9-even-v2
    YAML
    out = StringIO.new

    status = described_class.call(["release", "--root", @tmpdir, "--only", "alpha"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("release targets: r1_8-even-v0, r1_9-even-v2")
    expect(out.string).to include("skipped #{File.basename(@tmpdir)} release_checkout")
  end

  it "skips main when planning releases across configured release target branches" do
    write_ready_gem("alpha")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      release:
        target_branches:
          - main
          - r1_8-even-v0
    YAML
    out = StringIO.new

    status = described_class.call(["release", "--root", @tmpdir, "--only", "alpha"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("release targets: r1_8-even-v0")
    expect(out.string).not_to include("git checkout main")
    expect(out.string.scan("release_checkout").size).to eq(1)
    expect(out.string.scan("alpha release_build").size).to eq(1)
  end

  it "plans standalone git sync commands per member" do
    write_gem("alpha")
    write_gem("beta")
    out = StringIO.new

    status = described_class.call(["up", "--root", @tmpdir, "--json"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    results = JSON.parse(out.string).fetch("results")
    expect(results.map { |result| [result.fetch("member"), result.fetch("phase"), result.fetch("command")] }).to eq([
      ["alpha", "pull", %w[git pull --rebase]],
      ["alpha", "push", %w[git push]],
      ["beta", "pull", %w[git pull --rebase]],
      ["beta", "push", %w[git push]]
    ])
  end

  it "streams per-member NDJSON events for up --execute --events" do
    write_gem("alpha")
    out = StringIO.new

    described_class.call(["up", "--root", @tmpdir, "--execute", "--events"], out: out, err: StringIO.new)

    events = out.string.lines.map { |line| JSON.parse(line) }
    alpha = events.select { |event| event["member"] == "alpha" }
    expect(alpha.map { |event| [event["type"], event["status"]] }).to include(["member_start", "started"], ["member_complete", "failed"]).or include(["member_start", "started"], ["member_complete", "ok"])
    expect(alpha.map { |event| event["phase"] }.compact).to include("pull")
  end

  it "relays live test_progress events from a member's test command" do
    write_gem("alpha")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      commands:
        test: |-
          #{RbConfig.ruby} -rjson -e 'puts "dots"; puts JSON.generate(type: "test_progress", event_version: 1, kind: "tick", examples: 7, failures: 1, pending: 0, elapsed: 1.0)'
    YAML
    out = StringIO.new
    err = StringIO.new

    described_class.call(["test", "--root", @tmpdir, "--execute", "--events"], out: out, err: err)

    events = out.string.lines.select { |line| line.start_with?("{") }.map { |line| JSON.parse(line) }
    progress = events.find { |event| event["type"] == "test_progress" }
    expect(progress).to include("member" => "alpha", "command" => "test", "examples" => 7, "failures" => 1)
  end

  it "strips relayed test_progress NDJSON lines from the final text report output" do
    write_gem("alpha")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      commands:
        test: |-
          #{RbConfig.ruby} -rjson -e 'puts "."; puts JSON.generate(kind: "tick", source: "turbo_tests2", examples: 1, failures: 0, pending: 0, elapsed: 1.0, type: "test_progress", event_version: 1); puts "1 example, 0 failures"; puts JSON.generate(kind: "final", source: "turbo_tests2", examples: 1, failures: 0, pending: 0, elapsed: 1.1, type: "test_progress", event_version: 1)'
    YAML
    out = StringIO.new
    err = StringIO.new

    status = described_class.call(["test", "--root", @tmpdir, "--execute"], out: out, err: err)

    expect(status).to eq(0)
    expect(out.string).to include("1 example, 0 failures")
    expect(out.string).not_to include('"test_progress"')
    expect(out.string).not_to include('"event_version"')
  end

  {"sync" => [], "test" => [], "lint" => [], "docs" => [], "bex" => %w[true], "check" => [], "reset" => %w[Gemfile.lock], "clean-unreleased" => [], "clean-blockers" => [], "clean-installed" => [], "bump" => %w[patch --only alpha --force], "bump-version" => %w[patch --only alpha --force], "add-changelog" => %w[--section Added --entry x], "mise-trust" => [], "reconcile-releases" => [], "bup" => [], "bupb" => [], "update-bundler" => [], "gha-sha-pins" => [], "template" => []}.each do |name, extra|
    it "streams per-member NDJSON events for #{name} --execute --events" do
      write_gem("alpha")
      out = StringIO.new
      err = StringIO.new
      # Keep these hermetic: CI may lack mise or kettle-gha-pins, and bupb /
      # update-bundler would otherwise really install the latest Bundler into the
      # shared gem home, racing parallel workers that are running `bundle`.
      # Without the real install there may be no stable Bundler on the runner (ruby-head
      # ships a prerelease), so pin the version the commands ask for.
      if %w[bupb update-bundler].include?(name)
        allow(Kettle::Dev::BundlerPinning).to receive_messages(install_stable: nil, installed_stable: Gem::Version.new("4.0.24"))
      end
      allow(Kettle::Family).to receive(:mise_adapter).and_return(instance_double(Kettle::Family::MiseAdapter, trust_argv: nil)) if name == "mise-trust"
      allow_any_instance_of(Kettle::Family::Workflow).to receive(:review_gha_sha_pins).and_return(true) if name == "gha-sha-pins" # rubocop:disable RSpec/AnyInstance

      described_class.call([name, "--root", @tmpdir, *((name == "mise-trust") ? [] : ["--execute"]), "--events", *extra], out: out, err: err)

      events = out.string.lines.select { |line| line.start_with?("{") }.map { |line| JSON.parse(line) }
      alpha = events.select { |event| event["member"] == "alpha" }
      expect(alpha.map { |event| event["type"] }).to include("member_start", "command_step", "member_complete"), "stderr: #{err.string}"
    end
  end

  it "streams per-member NDJSON events for install --execute --events" do
    write_gem("alpha")
    out = StringIO.new

    described_class.call(["install", "--root", @tmpdir, "--execute", "--events"], out: out, err: StringIO.new)

    events = out.string.lines.map { |line| JSON.parse(line) }
    types = events.select { |event| event["member"] == "alpha" }.map { |event| event["type"] }
    expect(types).to include("member_start", "command_step", "member_complete")
  end

  it "plans standalone default-branch sync commands per member" do
    write_gem("alpha")
    out = StringIO.new

    status = described_class.call(["sync", "--root", @tmpdir, "--json"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    result = JSON.parse(out.string).fetch("results").first
    expect(result.fetch("member")).to eq("alpha")
    expect(result.fetch("phase")).to eq("sync")
    expect(result.fetch("command")).to start_with("sh", "-c")
    expect(result.fetch("command").last).to include('git fetch origin "$default_branch"')
    expect(result.fetch("command").last).to include('git rebase "origin/$default_branch"')
    expect(result.fetch("command").last).to include('git rebase "$default_branch"')
  end

  it "plans standalone git sync commands across member-local release target branches" do
    write_gem("alpha")
    File.write(File.join(@tmpdir, "alpha", ".kettle-family.yml"), <<~YAML)
      release:
        target_branches:
          - main
          - r1
    YAML
    out = StringIO.new

    status = described_class.call(["up", "--root", @tmpdir], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("alpha: main, r1")
    expect(out.string.scan("release_checkout").size).to eq(2)
    expect(out.string.scan("alpha pull").size).to eq(2)
    expect(out.string.scan("alpha push").size).to eq(2)
  end

  it "fails hard when an executed standalone git sync command fails" do
    write_gem("alpha")
    write_gem("beta")
    out = StringIO.new

    status = described_class.call(["pull", "--root", @tmpdir, "--execute", "--jobs", "1", "--json"], out: out, err: StringIO.new)

    expect(status).to eq(1)
    results = JSON.parse(out.string).fetch("results")
    expect(results.size).to eq(1)
    expect(results.first.fetch("member")).to eq("alpha")
    expect(results.first.fetch("phase")).to eq("pull")
    expect(results.first.fetch("success")).to be(false)
  end

  it "prints and plans member-local release target branches in root release plans" do
    write_ready_gem("alpha")
    File.write(File.join(@tmpdir, "alpha", ".kettle-family.yml"), <<~YAML)
      release:
        target_branches:
          - r1
          - r2
    YAML
    out = StringIO.new

    status = described_class.call(["release", "--root", @tmpdir, "--only", "alpha"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("member release targets:")
    expect(out.string).to include("alpha: r1, r2")
    expect(out.string.scan("release_checkout").size).to eq(2)
    expect(out.string.scan("alpha release_build").size).to eq(3)
  end

  it "starts member-local release target branches at MEMBER@BRANCH" do
    write_ready_gem("alpha")
    File.write(File.join(@tmpdir, "alpha", ".kettle-family.yml"), <<~YAML)
      release:
        target_branches:
          - r1_8-even-v0
          - r1_9-even-v2
          - r2_0-even-v4
    YAML
    out = StringIO.new

    status = described_class.call(["release", "--root", @tmpdir, "--only", "alpha", "--start-at", "alpha@r1_9-even-v2"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("alpha: r1_9-even-v2, r2_0-even-v4")
    expect(out.string).not_to include("git checkout r1_8-even-v0")
    expect(out.string.scan("release_checkout").size).to eq(2)
    expect(out.string.scan("alpha release_build").size).to eq(2)
  end

  it "rejects unknown member-local start branches" do
    write_ready_gem("alpha")
    File.write(File.join(@tmpdir, "alpha", ".kettle-family.yml"), <<~YAML)
      release:
        target_branches:
          - r1_8-even-v0
    YAML
    err = StringIO.new

    status = described_class.call(["release", "--root", @tmpdir, "--only", "alpha", "--start-at", "alpha@missing"], out: StringIO.new, err: err)

    expect(status).to eq(1)
    expect(err.string).to include("unknown branch target \"missing\"")
  end

  it "passes release resume options through the CLI" do
    write_ready_gem("alpha")
    out = StringIO.new

    status = described_class.call(
      ["release", "--root", @tmpdir, "--only", "alpha", "--publish", "--start-step", "10", "--skip-steps", "10", "--ci-workflows", "current,style.yml", "--local-ci", "--continue-ci-failures", "--skip-bundle-audit", "--skip-remotes", "cb", "--required-remotes", "origin", "--json"],
      out: out,
      err: StringIO.new
    )

    expect(status).to eq(0)
    report = JSON.parse(out.string)
    release = report.fetch("results").find { |result| result.fetch("phase") == "release_publish" }
    expect(release.fetch("command")).to eq(["sh", "-c", "bundle exec kettle-release --version=1.0.0 start_step=10 skip_steps=10 --ci-workflows=current,style.yml --local-ci --skip-bundle-audit --skip-remotes=cb --required-remotes=origin --yes --events"])
  end

  it "passes named fast recovery options through the CLI" do
    write_ready_gem("alpha")
    out = StringIO.new

    status = described_class.call(
      ["release", "--root", @tmpdir, "--only", "alpha", "--publish", "--fast-recovery", "skip-ci", "--fast-recovery-members", "alpha", "--json"],
      out: out,
      err: StringIO.new
    )

    expect(status).to eq(0)
    report = JSON.parse(out.string)
    release = report.fetch("results").find { |result| result.fetch("phase") == "release_publish" }
    expect(release.fetch("command").join(" ")).to include("start_step=11")
  end

  it "passes global skip-ci through the CLI" do
    write_ready_gem("alpha")
    out = StringIO.new

    status = described_class.call(
      ["release", "--root", @tmpdir, "--only", "alpha", "--publish", "--skip-ci", "--json"],
      out: out,
      err: StringIO.new
    )

    expect(status).to eq(0)
    report = JSON.parse(out.string)
    release = report.fetch("results").find { |result| result.fetch("phase") == "release_publish" }
    expect(release.fetch("command").join(" ")).to include("skip_steps=10")
  end

  it "passes appraisal-only skip through the CLI" do
    write_ready_gem("alpha")
    out = StringIO.new

    status = described_class.call(
      ["release", "--root", @tmpdir, "--only", "alpha", "--publish", "--skip-appraisals", "--json"],
      out: out,
      err: StringIO.new
    )

    expect(status).to eq(0)
    report = JSON.parse(out.string)
    release = report.fetch("results").find { |result| result.fetch("phase") == "release_publish" }
    expect(release.fetch("command").join(" ")).to include("--skip-appraisals")
  end

  it "accepts a release secrets provider override" do
    write_ready_gem("alpha")
    out = StringIO.new

    status = described_class.call(
      ["release", "--root", @tmpdir, "--only", "alpha", "--publish", "--secrets-provider", "interactive", "--json"],
      out: out,
      err: StringIO.new
    )

    expect(status).to eq(0)
    report = JSON.parse(out.string)
    expect(report.fetch("results").map { |result| result.fetch("phase") }).to include("release_publish")
  end

  it "replays release options in a failed publish resume hint" do
    write_ready_gem("alpha")
    failed_result = Kettle::Family::CommandResult.new(
      "alpha",
      "release_publish",
      ["bundle", "exec", "kettle-release"],
      File.join(@tmpdir, "alpha"),
      1,
      false,
      "",
      "",
      0.0,
      false,
      "command failed"
    )
    workflow = instance_double(Kettle::Family::Workflow, results: [failed_result])
    allow(Kettle::Family::Workflow).to receive(:new).and_return(workflow)
    out = StringIO.new

    status = described_class.call(
      ["release", "--root", @tmpdir, "--only", "alpha", "--publish", "--secrets-provider", "op", "--skip-ci", "--env", "RELEASE_CHANNEL=stable", "--json"],
      out: out,
      err: StringIO.new
    )

    expect(status).to eq(1)
    report = JSON.parse(out.string)
    expect(report.fetch("resume_hint")).to eq("kettle-family release --execute --publish --secrets-provider op --skip-ci --env RELEASE_CHANNEL=stable --only alpha")
  end

  it "prints release execution intent before release preflight progress" do
    write_ready_gem("alpha")
    File.write(
      File.join(@tmpdir, ".kettle-family.yml"),
      YAML.dump("release" => {"build_command" => [RbConfig.ruby, "-e", "puts 'built'"]})
    )
    out = StringIO.new
    stub_env("KETTLE_FAMILY_RELEASE_COUNTDOWN" => "0")

    status = described_class.call(["release", "--root", @tmpdir, "--only", "alpha", "--execute"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("release intent:")
    expect(out.string).to include("  family: #{File.basename(@tmpdir)}")
    expect(out.string).to include("  mode: build-only")
    expect(out.string).to include("  selected: 1 member")
    expect(out.string).to include("  members: alpha")
    expect(out.string.index("release intent:")).to be < out.string.index("release preflight")
  end

  it "does not query release state for an executed build-only release" do
    write_ready_gem("alpha")
    File.write(
      File.join(@tmpdir, ".kettle-family.yml"),
      YAML.dump("release" => {"build_command" => [RbConfig.ruby, "-e", "puts 'built'"]})
    )
    checker = instance_double(Kettle::Family::ReleaseStateCheck)
    allow(Kettle::Family::ReleaseStateCheck).to receive(:new).and_return(checker)

    status = described_class.call(
      ["release", "--root", @tmpdir, "--only", "alpha", "--execute"],
      out: StringIO.new,
      err: StringIO.new
    )

    expect(status).to eq(0)
    expect(Kettle::Family::ReleaseStateCheck).not_to have_received(:new)
  end

  it "prints release execution intent in planned wave order" do
    write_ready_gem("alpha", dependencies: ["beta"])
    write_ready_gem("beta")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      members:
        order:
          mode: fixed
          hints:
            - alpha
            - beta
    YAML
    workflow = instance_double(Kettle::Family::Workflow, results: [])
    allow(Kettle::Family::Workflow).to receive(:new).and_return(workflow)
    out = StringIO.new
    stub_env("KETTLE_FAMILY_RELEASE_COUNTDOWN" => "0")

    status = described_class.call(["release", "--root", @tmpdir, "--only", "alpha,beta", "--execute"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("  members: beta, alpha")
  end

  it "keeps release execution intent and progress out of JSON output" do
    write_ready_gem("alpha")
    File.write(
      File.join(@tmpdir, ".kettle-family.yml"),
      YAML.dump("release" => {"build_command" => [RbConfig.ruby, "-e", "puts 'built'"]})
    )
    out = StringIO.new

    status = described_class.call(["release", "--root", @tmpdir, "--only", "alpha", "--execute", "--json"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).not_to include("release intent:")
    expect(out.string).not_to include("release preflight")
    expect(JSON.parse(out.string).fetch("results").map { |result| result.fetch("phase") }).to include("release_build")
  end

  it "does not resolve configured release secrets for non-release commands" do
    write_ready_gem("alpha")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      release:
        secrets:
          provider: nope
    YAML
    out = StringIO.new

    status = described_class.call(["test", "--root", @tmpdir, "--only", "alpha", "--json"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    report = JSON.parse(out.string)
    expect(report.fetch("results").first.fetch("phase")).to eq("test")
  end

  it "rejects unsafe release ci workflow subset values" do
    write_ready_gem("alpha")
    err = StringIO.new

    status = described_class.call(
      ["release", "--root", @tmpdir, "--only", "alpha", "--publish", "--ci-workflows", "current; echo injected"],
      out: StringIO.new,
      err: err
    )

    expect(status).to eq(1)
    expect(err.string).to include("invalid --ci-workflows value")
  end

  it "passes interactive accept mode through release workflows" do
    write_ready_gem("alpha")
    workflow = instance_double(Kettle::Family::Workflow, results: [])
    allow(Kettle::Family::Workflow).to receive(:new).and_return(workflow)

    status = described_class.call(["release", "--root", @tmpdir, "--only", "alpha", "--no-accept"], out: StringIO.new, err: StringIO.new)

    expect(status).to eq(0)
    expect(Kettle::Family::Workflow).to have_received(:new).with(hash_including(accept: false))
  end

  it "passes release dependency floor opt-out through release workflows" do
    write_ready_gem("alpha")
    workflow = instance_double(Kettle::Family::Workflow, results: [])
    allow(Kettle::Family::Workflow).to receive(:new).and_return(workflow)

    status = described_class.call(["release", "--root", @tmpdir, "--only", "alpha", "--no-auto-floors"], out: StringIO.new, err: StringIO.new)

    expect(status).to eq(0)
    expect(Kettle::Family::Workflow).to have_received(:new).with(hash_including(auto_dependency_floors: false))
  end

  it "passes CI bundle validation through release workflows" do
    write_ready_gem("alpha")
    workflow = instance_double(Kettle::Family::Workflow, results: [])
    allow(Kettle::Family::Workflow).to receive(:new).and_return(workflow)

    status = described_class.call(["release", "--root", @tmpdir, "--only", "alpha", "--validate-ci-bundles"], out: StringIO.new, err: StringIO.new)

    expect(status).to eq(0)
    expect(Kettle::Family::Workflow).to have_received(:new).with(hash_including(validate_ci_bundles: true))
  end

  it "enables template autostash and cleanup by default with explicit opt-outs" do
    write_gem("alpha")
    workflow = instance_double(Kettle::Family::Workflow, results: [])
    allow(Kettle::Family::Workflow).to receive(:new).and_return(workflow)

    described_class.call(["template", "--root", @tmpdir, "--only", "alpha"], out: StringIO.new, err: StringIO.new)
    expect(Kettle::Family::Workflow).to have_received(:new).with(hash_including(autostash: true))
    expect(Kettle::Family::Workflow).to have_received(:new).with(hash_including(template_cleanup: true))

    described_class.call(["template", "--root", @tmpdir, "--only", "alpha", "--no-autostash"], out: StringIO.new, err: StringIO.new)
    expect(Kettle::Family::Workflow).to have_received(:new).with(hash_including(autostash: false))

    described_class.call(["template", "--root", @tmpdir, "--only", "alpha", "--no-cleanup"], out: StringIO.new, err: StringIO.new)
    expect(Kettle::Family::Workflow).to have_received(:new).with(hash_including(template_cleanup: false))
  end

  it "documents template failure-state preservation in template help" do
    out = StringIO.new

    status = described_class.call(["template", "--help"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("--no-cleanup")
    expect(out.string).to include("failed template output")
  end

  it "prints a release-state table" do
    write_gem("alpha")
    result = Kettle::Family::ReleaseStateResult.new(
      member_name: "alpha",
      command: %w[bundle exec kettle-changelog --release-state --json],
      workdir: File.join(@tmpdir, "alpha"),
      status: 0,
      success: true,
      stdout: "",
      stderr: "",
      elapsed_seconds: 0.1,
      state: {
        "gem_name" => "alpha",
        "current_branch" => "feature/release-state-compaction",
        "version" => "1.2.4",
        "latest_released" => "1.2.3",
        "latest_changelog_version" => "1.2.4",
        "ahead" => 5,
        "behind" => 1,
        "remote_ahead" => 7,
        "remote_behind" => 1,
        "github_latest_release" => "v1.2.2",
        "transfer_changelog_lag" => 4,
        "transfer_changelog_total" => 11,
        "unreleased_entries" => false,
        "prepared_release_pending" => true,
        "pending_release" => true,
        "bump_release_pending" => false
      }
    )
    checker = instance_double(Kettle::Family::ReleaseStateCheck, results: [result])
    allow(Kettle::Family::ReleaseStateCheck).to receive(:new).and_return(checker)
    out = StringIO.new

    status = described_class.call(["release-state", "--root", @tmpdir], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("release state:")
    expect(out.string).to include("legend:")
    expect(out.string).to include("versions: V.rb, ch (changelog), rel (RubyGems), GH (GitHub); ← matches column to left")
    expect(out.string).to include("state: bump (unrel at rel), unrel (unreleased entries), prep (ready to publish), prep+ (prep + unrel), - (clean)")
    expect(out.string).to include("T(n): filter-aware kettle-jem transfer changelog lag")
    expect(out.string).to include("br")
    expect(out.string).to include("T(11)")
    expect(out.string).to include("alpha")
    expect(out.string).to include("feature/re")
    expect(out.string).not_to include("feature/release-state-compaction")
    expect(out.string).to include("1.2.3")
    expect(out.string).to include("🔴 v1.2.2")
    expect(out.string).to include("^5(7) v1")
    expect(out.string).to include("prep")
  end

  it "lists open pull requests per repository with the prs command" do
    write_gem("alpha")
    member = Kettle::Family::Member.new(name: "alpha", root: File.join(@tmpdir, "alpha"), gemspec_path: nil, version_file: nil, version: nil, dependencies: [])
    target = Kettle::Family::RepoActivity::Target.new(member.root, "acme", "alpha", [member])
    items = [{"number" => 7, "title" => "Add thing", "url" => "https://github.com/acme/alpha/pull/7", "isDraft" => false, "author" => "me"}]
    activity = instance_double(Kettle::Family::RepoActivity, listings: [{"target" => target, "prs" => {"count" => 1, "items" => items}}])
    allow(Kettle::Family::RepoActivity).to receive(:new).and_return(activity)
    out = StringIO.new

    status = described_class.call(["prs", "--root", @tmpdir], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(Kettle::Family::RepoActivity).to have_received(:new).with(hash_including(kinds: [:prs], detail: true, include_drafts: false, no_bots: true))
    expect(out.string).to include("alpha prs 1 open")
    expect(out.string).to include("#7 Add thing (me) https://github.com/acme/alpha/pull/7")
  end

  it "numbers a member's wave over the whole family when --only narrows discovery" do
    write_ready_gem("alpha")
    write_ready_gem("beta")
    FileUtils.mkdir_p(File.join(@tmpdir, ".kettle"))
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), <<~YAML)
      family:
        name: example
        mode: sibling_repos
      release:
        waves:
          - [alpha]
          - [beta]
    YAML
    checker = instance_double(Kettle::Family::ReleaseStateCheck, results: [release_state_result("beta", "unreleased_entries" => false, "pending_release" => false)])
    allow(Kettle::Family::ReleaseStateCheck).to receive(:new).and_return(checker)
    out = StringIO.new

    status = described_class.call(["state", "--root", @tmpdir, "--only", "beta", "--no-ci"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string.lines.find { |line| line.strip.match?(/\A\d+\s+beta\s/) }.split.first).to eq("2")
  end

  it "keeps state as a release-state alias" do
    write_gem("alpha")
    checker = instance_double(Kettle::Family::ReleaseStateCheck, results: [])
    allow(Kettle::Family::ReleaseStateCheck).to receive(:new).and_return(checker)
    out = StringIO.new

    status = described_class.call(["state", "--root", @tmpdir], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("command: release-state")
  end

  it "passes --jobs through to release-state checks" do
    write_ready_gem("alpha")
    checker = instance_double(Kettle::Family::ReleaseStateCheck, results: [])
    allow(Kettle::Family::ReleaseStateCheck).to receive(:new).and_return(checker)

    status = described_class.call(["state", "--root", @tmpdir, "--jobs", "2", "--json"], out: StringIO.new, err: StringIO.new)

    expect(status).to eq(0)
    expect(Kettle::Family::ReleaseStateCheck).to have_received(:new).with(hash_including(jobs: 2))
  end

  it "streams the final family report as NDJSON using kettle-ndjson" do
    member = Kettle::Family::Member.new(name: "kettle-jem", root: @tmpdir, version: "7.1.41", dependencies: [])
    result = Kettle::Family::CommandResult.new(
      member_name: "kettle-jem",
      phase: "dependency_floor",
      command: ["internal", "dependency-floor", "kettle-deps-floor"],
      workdir: @tmpdir,
      status: 0,
      success: true,
      stdout: "updated dependency floor",
      stderr: "",
      elapsed_seconds: 0.01,
      skipped: false,
      reason: nil
    )
    report = Kettle::Family::Report.new(
      family_name: "test-family",
      family_mode: "sibling_repos",
      order_mode: "dependency",
      members: [member],
      selected_members: [member],
      config_path: File.join(@tmpdir, ".kettle-family.yml"),
      command: "bex",
      results: [result]
    )
    out = StringIO.new
    err = StringIO.new
    cli = described_class.new(stdout: out, stderr: err)
    allow(cli).to receive(:build_report).and_return(report)
    allow(cli).to receive(:write_report)

    allow(Kettle::Ndjson).to receive(:emit_summary_event).and_call_original
    status = cli.run_command("release", events: true)

    events = out.string.lines(chomp: true).map { |line| JSON.parse(line) }
    expect(status).to eq(0), err.string
    expect(Kettle::Ndjson).to have_received(:emit_summary_event).with(anything, report: report.to_h)
    expect(events).to contain_exactly(include("event_version" => 1, "type" => "summary", "report" => include("command" => "bex")))
  end

  it "emits family command results through the kettle-ndjson event tape" do
    result = Kettle::Family::CommandResult.new(
      member_name: "kettle-jem",
      phase: "dependency_floor",
      command: ["internal", "dependency-floor", "kettle-deps-floor"],
      workdir: @tmpdir,
      status: 0,
      success: true,
      stdout: "updated dependency floor",
      stderr: "",
      elapsed_seconds: 0.01,
      skipped: false,
      reason: nil
    )
    tape = Kettle::Family::ReleaseStateEventTape.new(root: @tmpdir)
    cli = described_class.new(stdout: StringIO.new, stderr: StringIO.new)

    cli.send(:emit_command_result_events, tape, "bex", [result])

    event_path = File.join(tape.directory, "kettle-jem.ndjson")
    event = JSON.parse(File.read(event_path).lines.fetch(0))
    expect(event).to include(
      "event_version" => 1,
      "type" => "command_step",
      "command" => "bex",
      "member" => "kettle-jem",
      "phase" => "dependency_floor",
      "status" => "ok"
    )
  end

  it "streams state analysis and its final report as NDJSON when events are requested" do
    write_gem("alpha")
    result = Kettle::Family::ReleaseStateResult.new(
      member_name: "alpha",
      command: %w[bundle exec kettle-changelog --release-state --json],
      workdir: File.join(@tmpdir, "alpha"),
      status: 0,
      success: true,
      stdout: "",
      stderr: "",
      elapsed_seconds: 0.1,
      state: {"gem_name" => "alpha", "version" => "1.0.0", "latest_released" => "1.0.0"}
    )
    checker = instance_double(Kettle::Family::ReleaseStateCheck, results: [result])
    allow(checker).to receive(:results) do |event_handler: nil|
      event_handler&.call("member" => "alpha", "action" => "member_start", "status" => "running")
      [result]
    end
    allow(Kettle::Family::ReleaseStateCheck).to receive(:new).and_return(checker)
    out = StringIO.new
    err = StringIO.new

    status = described_class.call(["state", "--root", @tmpdir, "--events"], out: out, err: err)

    expect(status).to eq(0)
    events = out.string.lines(chomp: true).map { |line| JSON.parse(line) }
    expect(events).to include(include("type" => "release_state", "member" => "alpha"))
    expect(events.last).to include("type" => "summary", "report" => include("command" => "release-state"))
    expect(err.string).to eq("")
  end

  it "renders state progress rows before the final state table on a TTY" do
    write_gem("alpha")
    result = Kettle::Family::ReleaseStateResult.new(
      member_name: "alpha",
      command: %w[bundle exec kettle-changelog --release-state --json],
      workdir: File.join(@tmpdir, "alpha"),
      status: 0,
      success: true,
      stdout: "",
      stderr: "",
      elapsed_seconds: 0.1,
      state: {"gem_name" => "alpha", "version" => "1.0.0", "latest_released" => "1.0.0"}
    )
    checker = instance_double(Kettle::Family::ReleaseStateCheck, results: [result])
    allow(checker).to receive(:results) do |event_handler: nil|
      event_handler&.call("member" => "alpha", "action" => "member_start", "status" => "running")
      event_handler&.call("member" => "alpha", "action" => "changelog_command", "status" => "ok")
      event_handler&.call("member" => "alpha", "action" => "member_complete", "status" => "ok")
      [result]
    end
    allow(Kettle::Family::ReleaseStateCheck).to receive(:new).and_return(checker)
    out = StringIO.new
    allow(out).to receive(:tty?).and_return(true)

    status = described_class.call(["state", "--root", @tmpdir], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include("release state 1 target:")
    expect(out.string).to include("alpha")
    expect(out.string.index("release state 1 target:")).to be < out.string.index("release state:\n")
    expect(out.string).to include("\e[1G\e[s\nkettle-family:")
  end

  it "does not require dependency ordering for release-state reports" do
    write_gem("alpha", dependencies: ["beta"])
    write_gem("beta", dependencies: ["alpha"])
    results = %w[alpha beta].map do |name|
      Kettle::Family::ReleaseStateResult.new(
        member_name: name,
        command: %w[bundle exec kettle-changelog --release-state --json],
        workdir: File.join(@tmpdir, name),
        status: 0,
        success: true,
        stdout: "",
        stderr: "",
        elapsed_seconds: 0.1,
        state: {
          "gem_name" => name,
          "version" => "1.0.0",
          "latest_released" => "1.0.0",
          "latest_changelog_version" => "1.0.0",
          "unreleased_entries" => false,
          "prepared_release_pending" => false,
          "pending_release" => false
        }
      )
    end
    checker = instance_double(Kettle::Family::ReleaseStateCheck, results: results)
    allow(Kettle::Family::ReleaseStateCheck).to receive(:new).and_return(checker)

    status = described_class.call(["release-state", "--root", @tmpdir], out: StringIO.new, err: StringIO.new)

    expect(status).to eq(0)
  end

  it "honors dependency ordering for state when the graph is acyclic" do
    write_gem("alpha", dependencies: ["zeta"])
    write_gem("zeta")
    checker = instance_double(Kettle::Family::ReleaseStateCheck, results: [])
    allow(Kettle::Family::ReleaseStateCheck).to receive(:new).and_return(checker)
    out = StringIO.new

    status = described_class.call(["state", "--root", @tmpdir, "--json"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(JSON.parse(out.string).fetch("selected_members")).to eq(%w[zeta alpha])
  end

  def write_gem(name, dependencies: [], license: nil, authors: [], required_ruby_version: nil)
    root = File.join(@tmpdir, name)
    write_gem_at(root, name, dependencies: dependencies, license: license, authors: authors, required_ruby_version: required_ruby_version)
  end

  def write_gem_at(root, name, dependencies: [], license: nil, authors: [], required_ruby_version: nil)
    FileUtils.mkdir_p(File.join(root, "lib", name))
    File.write(File.join(root, "lib", name, "version.rb"), <<~RUBY)
      module #{name.capitalize}
        VERSION = "1.0.0"
      end
    RUBY
    metadata_lines = []
    metadata_lines << %(spec.required_ruby_version = "#{required_ruby_version}") if required_ruby_version
    metadata_lines << %(spec.licenses = ["#{license}"]) if license
    metadata_lines << %(spec.authors = #{authors.inspect}) unless authors.empty?
    File.write(File.join(root, "#{name}.gemspec"), <<~RUBY)
      Gem::Specification.new do |spec|
        spec.name = "#{name}"
        spec.version = "1.0.0"
        spec.summary = "#{name} fixture"
        #{dependencies.map { |dependency| %(spec.add_dependency "#{dependency}") }.join("\n")}
        #{metadata_lines.join("\n")}
      end
    RUBY
  end

  def write_exact_development_dependency(name, dependency, requirement)
    root = File.join(@tmpdir, name)
    File.write(File.join(root, "#{name}.gemspec"), <<~RUBY)
      Gem::Specification.new do |spec|
        spec.name = "#{name}"
        spec.version = "1.0.0"
        spec.summary = "#{name} fixture"
        spec.add_development_dependency "#{dependency}", "#{requirement}"
      end
    RUBY
  end

  def set_gem_version(root, name, version)
    File.write(File.join(root, "lib", name, "version.rb"), <<~RUBY)
      module #{name.capitalize}
        VERSION = "#{version}"
      end
    RUBY
    File.write(File.join(root, "#{name}.gemspec"), <<~RUBY)
      Gem::Specification.new do |spec|
        spec.name = "#{name}"
        spec.version = "#{version}"
        spec.summary = "#{name} fixture"
      end
    RUBY
  end

  def write_ready_gem(name, dependencies: [])
    write_gem(name, dependencies: dependencies)
    root = File.join(@tmpdir, name)
    FileUtils.mkdir_p(File.join(root, "bin"))
    %w[Gemfile Rakefile README.md LICENSE.md].each do |path|
      File.write(File.join(root, path), "stub\n")
    end
    File.write(File.join(root, "CHANGELOG.md"), "## [Unreleased]\n")
    %w[bin/rake bin/rspec].each do |path|
      full_path = File.join(root, path)
      File.write(full_path, "#!/bin/sh\n")
      FileUtils.chmod("u+x", full_path)
    end
  end

  def release_state_result(member_name, state)
    Kettle::Family::ReleaseStateResult.new(
      member_name: member_name,
      command: %w[kettle-changelog --release-state --json],
      workdir: File.join(@tmpdir, member_name),
      status: 0,
      success: true,
      stdout: "",
      stderr: "",
      elapsed_seconds: 0.0,
      state: state
    )
  end

  def initialize_git_repo(path, branches: [])
    run_git(path, "init", "--quiet")
    run_git(path, "config", "user.email", "kettle-family@example.test")
    run_git(path, "config", "user.name", "Kettle Family")
    run_git(path, "add", ".")
    run_git(path, "commit", "--quiet", "-m", "Initial fixture")
    branches.each { |branch| run_git(path, "branch", branch) }
  end

  def run_git(path, *args)
    stdout, stderr, status = Open3.capture3("git", *args, chdir: path)
    raise "git #{args.join(" ")} failed: #{stderr}#{stdout}" unless status.success?

    stdout
  end

  describe "#changelog_target_env" do
    let(:cli) { described_class.allocate }

    it "targets the family root changelog for shared-changelog families" do
      config = instance_double(
        Kettle::Family::Config,
        shared_changelog?: true,
        member_local_changelog?: false,
        independent_version_series_member?: false,
        changelog_path: "CHANGELOG.md",
        root: "/fam"
      )
      member = instance_double(Kettle::Family::Member, root: "/fam/gems/alpha")

      env = cli.send(:changelog_target_env, config: config, member: member)

      expect(env).to eq("K_CHANGELOG_PATH" => "/fam/CHANGELOG.md")
    end

    it "targets the member's own changelog for independent-series and local-changelog members in a shared-changelog family" do
      member = instance_double(Kettle::Family::Member, root: "/fam/gems/kettle-jem")

      independent_config = instance_double(
        Kettle::Family::Config,
        shared_changelog?: true,
        member_local_changelog?: false,
        independent_version_series_member?: true
      )
      expect(cli.send(:changelog_target_env, config: independent_config, member: member)).to eq(
        "K_CHANGELOG_PATH" => "/fam/gems/kettle-jem/CHANGELOG.md"
      )

      local_changelog_config = instance_double(
        Kettle::Family::Config,
        shared_changelog?: true,
        member_local_changelog?: true,
        independent_version_series_member?: false
      )
      expect(cli.send(:changelog_target_env, config: local_changelog_config, member: member)).to eq(
        "K_CHANGELOG_PATH" => "/fam/gems/kettle-jem/CHANGELOG.md"
      )
    end

    it "targets each member's own changelog for member-local families" do
      config = instance_double(Kettle::Family::Config, shared_changelog?: false)
      member = instance_double(Kettle::Family::Member, root: "/fam/alpha")

      env = cli.send(:changelog_target_env, config: config, member: member)

      expect(env).to eq("K_CHANGELOG_PATH" => "/fam/alpha/CHANGELOG.md")
    end

    it "falls back to the member changelog when config is absent" do
      member = instance_double(Kettle::Family::Member, root: "/fam/alpha")

      env = cli.send(:changelog_target_env, config: nil, member: member)

      expect(env).to eq("K_CHANGELOG_PATH" => "/fam/alpha/CHANGELOG.md")
    end
  end

  it "runs fix-remotes through the CLI in plan mode" do
    write_ready_gem("alpha")
    out = StringIO.new

    status = described_class.call(["fix-remotes", "--root", @tmpdir, "--only", "alpha", "--json"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    payload = JSON.parse(out.string)
    expect(payload.fetch("command")).to eq("fix-remotes")
    expect(payload.fetch("results").first.fetch("phase")).to eq("fix_remotes")
  end

  it "slices members by wave number through --only using configured release.waves" do
    write_ready_gem("alpha")
    write_ready_gem("beta")
    write_ready_gem("gamma")
    FileUtils.mkdir_p(File.join(@tmpdir, ".kettle"))
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), <<~YAML)
      family:
        name: example
        mode: sibling_repos
      release:
        waves:
          - [alpha]
          - [beta]
          - [gamma]
    YAML
    out = StringIO.new

    status = described_class.call(["plan", "--root", @tmpdir, "--only", "wave1,wave3", "--json"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    payload = JSON.parse(out.string)
    expect(payload.fetch("selected_members")).to eq(%w[alpha gamma])
  end

  it "slices members by inferred dependency waves through --only when release.waves is unconfigured" do
    write_ready_gem("alpha")
    write_ready_gem("beta", dependencies: ["alpha"])
    write_ready_gem("gamma", dependencies: ["beta"])
    out = StringIO.new

    status = described_class.call(["plan", "--root", @tmpdir, "--only", "wave2", "--json"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    payload = JSON.parse(out.string)
    expect(payload.fetch("selected_members")).to eq(["beta"])
  end

  def clean_entrypoint_env
    {
      "DEBUG" => nil,
      "DEBUG_RESOLVER" => nil,
      "DEBUG_RESOLVER_TREE" => nil,
      "BUNDLER_DEBUG_RESOLVER" => nil,
      "BUNDLER_DEBUG_RESOLVER_TREE" => nil,
      "DEBUG_COMPACT_INDEX" => nil,
      "MOLINILLO_DEBUG" => nil
    }
  end
end
