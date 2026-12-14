# frozen_string_literal: true

require "fileutils"
require "shellwords"
require "stringio"
require "tmpdir"
require "yaml"

RSpec.describe Kettle::Family::Workflow do
  around do |example|
    Dir.mktmpdir("kettle-family-release-workflow-spec") do |dir|
      @tmpdir = dir
      # The dependency floor gate runs PublishedVersionCheck, whose REGISTRY_MEMO
      # is process-global. Examples stub the registry differently, so leaking
      # answers between them would make ordering matter.
      Kettle::Family::PublishedVersionCheck::REGISTRY_MEMO.clear
      example.run
      Kettle::Family::PublishedVersionCheck::REGISTRY_MEMO.clear
    end
  end

  # PublishedVersionCheck reads kettle-release's on-disk release marker, which
  # is real accumulated state on this machine (every release ever run here).
  # Stubbing it keeps these specs hermetic; examples that exercise marker
  # behavior override this with their own stub.
  #
  # `before` rather than inside the `around` hook, because RSpec only makes the
  # mocking framework available to examples and before/after hooks.
  before do
    allow(Kettle::Dev::RubyGemsVersions).to receive(:recently_released?).and_return(false)
    allow(Kettle::Dev::BundlerPinning).to receive(:published_stable).and_return(nil) # no registry access in specs
    # Parallel release waves prewarm Bundler with a real `gem install bundler`
    # when the runner lacks the BUNDLED WITH version, which races parallel spec
    # workers. The prewarm examples below exercise it with their own stubs.
    allow_any_instance_of(described_class).to receive(:ensure_bundler_installed!) unless RSpec.current_example.metadata[:real_prewarm] # rubocop:disable RSpec/AnyInstance
    # The mise exec prefix resolves through the family MiseAdapter; pin the
    # executable to bare "mise" so prefix-shape assertions stay literal.
    Kettle::Family.mise_adapter = build_mise_adapter(executable: "mise")
  end

  it "plans build releases with readiness and changelog checks" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")

    results = described_class.new(command: "release", config: config, members: [member]).results

    expect(results.map(&:phase)).to eq(%w[check published_version_check release_changelog release_build])
    expect(results.last.skipped).to be(true)
  end

  describe "Bundler prewarm before parallel waves", :real_prewarm do
    let(:status) { instance_double(Process::Status, success?: true) }

    def prewarm_workflow
      write_release_config
      config = Kettle::Family::Config.load(root: @tmpdir)
      member = ready_member("alpha")
      File.write(File.join(member.root, "Gemfile.lock"), "GEM\n\nBUNDLED WITH\n   4.0.23\n")
      FileUtils.mkdir_p(File.join(member.root, "gemfiles/modular/x"))
      File.write(File.join(member.root, "gemfiles/modular/x/deep.gemfile.lock"), "BUNDLED WITH\n   4.0.24\n")
      workflow = described_class.new(command: "release", config: config, members: [member])
      allow(workflow).to receive_messages(stable_bundler_version: Gem::Version.new("4.0.24"), published_bundler_version: nil)
      [workflow, member]
    end

    it "installs each BUNDLED WITH version (including nested lockfiles) once, only for parallel waves" do
      workflow, member = prewarm_workflow
      installed = []
      complete = {}
      allow(workflow).to receive(:bundler_install_complete?) { |v| complete.fetch(v, false) }
      allow(Open3).to receive(:capture3) do |*args|
        installed << args.last(2).first
        complete[args[4]] = true
        ["", "", status]
      end

      workflow.send(:prewarm_bundlers_once, [member], 1)
      expect(installed).to be_empty

      workflow.send(:prewarm_bundlers_once, [member], 2)
      workflow.send(:prewarm_bundlers_once, [member], 2)
      expect(workflow.send(:bundled_with_versions, member)).to contain_exactly("4.0.23", "4.0.24")
      expect(complete.keys).to contain_exactly("4.0.23", "4.0.24")
    end

    it "also pre-installs the registry-latest stable Bundler a member would otherwise install mid-wave" do
      workflow, member = prewarm_workflow
      allow(workflow).to receive(:published_bundler_version).and_return(Gem::Version.new("4.0.25"))
      complete = {}
      allow(workflow).to receive(:bundler_install_complete?) { |v| complete.fetch(v, false) }
      allow(Open3).to receive(:capture3) do |*args|
        complete[args[4]] = true
        ["", "", status]
      end
      workflow.send(:prewarm_bundlers_once, [member], 2)
      expect(complete.keys).to include("4.0.25")
    end

    it "treats an unreachable registry as no extra version" do
      workflow, _member = prewarm_workflow
      allow(workflow).to receive(:published_bundler_version).and_call_original
      allow(Kettle::Dev::BundlerPinning).to receive(:published_stable).and_raise(SocketError)
      expect(workflow.send(:published_bundler_version)).to be_nil
    end

    it "skips install when the version is already complete" do
      workflow, member = prewarm_workflow
      allow(workflow).to receive(:bundler_install_complete?).and_return(true)
      expect(Open3).not_to receive(:capture3)
      workflow.send(:prewarm_bundlers_once, [member], 2)
    end

    it "fails before fan-out when a Bundler version is still incomplete after install" do
      workflow, member = prewarm_workflow
      allow(workflow).to receive(:bundler_install_complete?).and_return(false)
      allow(Open3).to receive(:capture3).and_return(["", "network down", status])
      expect { workflow.send(:prewarm_bundlers_once, [member], 2) }
        .to raise_error(Kettle::Family::Error, /not completely installed.*network down/)
    end

    it "treats an installed spec with missing files as incomplete" do
      workflow, _member = prewarm_workflow
      gems = File.join(@tmpdir, "g")
      FileUtils.mkdir_p(File.join(gems, "specifications"))
      File.write(File.join(gems, "specifications", "bundler-9.9.9.gemspec"), "")
      allow(Gem).to receive(:path).and_return([gems])
      expect(workflow.send(:bundler_install_complete?, "9.9.9")).to be(false)
      %w[exe/bundle lib/bundler.rb lib/bundler/setup.rb].each do |f|
        FileUtils.mkdir_p(File.dirname(File.join(gems, "gems/bundler-9.9.9", f)))
        File.write(File.join(gems, "gems/bundler-9.9.9", f), "")
      end
      expect(workflow.send(:bundler_install_complete?, "9.9.9")).to be(true)
    end
  end

  describe "advisory database update before parallel waves" do
    let(:member) { ready_member("alpha") }
    let(:status_ok) { instance_double(Process::Status, success?: true) }
    let(:status_bad) { instance_double(Process::Status, success?: false) }

    def build_workflow
      write_release_config
      config = Kettle::Family::Config.load(root: @tmpdir)
      described_class.new(command: "release", config: config, members: [member])
    end

    it "updates once, serially, only for parallel waves" do
      workflow = build_workflow
      expect(Open3).to receive(:capture3).with("bundle", "audit", "update", chdir: member.root).once.and_return(["", "", status_ok])
      workflow.send(:update_advisory_db_once, [member], 1)
      workflow.send(:update_advisory_db_once, [member], 2)
      workflow.send(:update_advisory_db_once, [member], 2)
    end

    it "warns instead of raising when the update fails" do
      workflow = build_workflow
      allow(Open3).to receive(:capture3).and_return(["", "boom", status_bad])
      expect { workflow.send(:update_advisory_db_once, [member], 2) }.to output(/advisory database update failed.*boom/).to_stderr
    end

    it "is skippable via the env switch" do
      workflow = build_workflow
      stub_const("ENV", ENV.to_h.merge("KETTLE_FAMILY_SKIP_AUDIT_UPDATE" => "true"))
      expect(Open3).not_to receive(:capture3)
      workflow.send(:update_advisory_db_once, [member], 2)
      expect(workflow.send(:release_env_for_member, member, wave_jobs: 2)).not_to have_key("KETTLE_DEV_SKIP_AUDIT_UPDATE")
    end

    it "passes KETTLE_DEV_SKIP_AUDIT_UPDATE to members only in parallel waves" do
      workflow = build_workflow
      expect(workflow.send(:release_env_for_member, member, wave_jobs: 2)["KETTLE_DEV_SKIP_AUDIT_UPDATE"]).to eq("true")
      expect(workflow.send(:release_env_for_member, member, wave_jobs: 1)).not_to have_key("KETTLE_DEV_SKIP_AUDIT_UPDATE")
    end
  end

  describe "gem signing key preflight" do
    def key_signed_member(name)
      member = ready_member(name)
      gemspec = File.join(member.root, "#{name}.gemspec")
      File.write(gemspec, "Gem::Specification.new do |spec|\n  spec.signing_key = File.join(Gem.user_home, '.ssh', 'gem-private_key.pem')\nend\n")
      Kettle::Family::Member.new(name: name, root: member.root, gemspec_path: gemspec, version_file: nil, version: member.version, dependencies: [])
    end

    def key_workflow(home, member)
      write_release_config
      allow(Gem).to receive(:user_home).and_return(home)
      described_class.new(command: "release", config: Kettle::Family::Config.load(root: @tmpdir), members: [member], execute: true)
    end

    it "fails before release prep when the signing key is missing" do
      Dir.mktmpdir do |home|
        workflow = key_workflow(home, key_signed_member("alpha"))

        expect(workflow.send(:release_preflight_phases).map { |phase| phase[:label] }).to include("gem signing key")
        results = workflow.send(:release_preflight_signing_key_results)
        expect(results.map(&:phase)).to eq(["gem_signing_key"])
        expect(results.first).not_to be_ok
        expect(results.first.stderr).to include(File.join(home, ".ssh", "gem-private_key.pem"), "SKIP_GEM_SIGNING=true")
      end
    end

    it "passes when the signing key exists" do
      Dir.mktmpdir do |home|
        FileUtils.mkdir_p(File.join(home, ".ssh"))
        File.write(File.join(home, ".ssh", "gem-private_key.pem"), "key")

        expect(key_workflow(home, key_signed_member("alpha")).send(:release_preflight_signing_key_results)).to be_empty
      end
    end

    it "is skipped when signing is disabled or no gemspec uses the default key" do
      Dir.mktmpdir do |home|
        stub_env("SKIP_GEM_SIGNING" => "true")
        expect(key_workflow(home, key_signed_member("alpha")).send(:release_preflight_phases).map { |phase| phase[:label] }).not_to include("gem signing key")
        stub_env("SKIP_GEM_SIGNING" => nil)
        expect(key_workflow(home, ready_member("beta")).send(:release_preflight_phases).map { |phase| phase[:label] }).not_to include("gem signing key")
      end
    end
  end

  it "omits the pre-release maintenance phase when no commands are configured" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "release", config: config, members: [ready_member("alpha")])

    expect(workflow.send(:release_preflight_phases).map { |phase| phase[:label] }).not_to include("pre-release maintenance")
  end

  it "runs family pre-release maintenance commands first, in declaration order" do
    write_release_config(preflight_commands: [
      {"name" => "floors", "command" => [RbConfig.ruby, "-e", "puts 'floors'"]},
      {"name" => "pins", "command" => [RbConfig.ruby, "-e", "puts 'pins'"]}
    ])
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "release", config: config, members: [ready_member("alpha")], execute: true)
    runner = recording_template_runner
    allow(workflow).to receive(:command_runner).and_return(runner)

    phases = workflow.send(:release_preflight_phases).map { |phase| phase[:label] }
    expect(phases.first).to eq("pre-release maintenance")

    workflow.results

    maintenance_calls = runner.calls.select { |call| call[:phase] == "release_preflight_command" }
    expect(maintenance_calls.length).to eq(2)
    expect(maintenance_calls.map { |call| call[:command] }).to eq([
      [RbConfig.ruby, "-e", "puts 'floors'"],
      [RbConfig.ruby, "-e", "puts 'pins'"]
    ])
    expect(maintenance_calls.map { |call| call[:raw] }).to eq([true, true])
  end

  it "blocks the release when a pre-release maintenance command fails" do
    write_release_config(
      preflight_commands: [{"name" => "floors", "command" => [RbConfig.ruby, "-e", "abort 'floors failed'"]}],
      family_changelog: {"enabled" => true, "command" => [RbConfig.ruby, "-e", "abort 'should not run'"]}
    )
    config = Kettle::Family::Config.load(root: @tmpdir)

    results = described_class.new(command: "release", config: config, members: [ready_member("alpha")], execute: true).results

    expect(results.map(&:phase)).to eq(["release_preflight_command"])
    expect(results.first).not_to be_ok
  end

  it "plans pre-release maintenance commands without executing them in dry-run" do
    write_release_config(preflight_commands: [
      {"name" => "floors", "command" => [RbConfig.ruby, "-e", "abort 'must not run'"]}
    ])
    config = Kettle::Family::Config.load(root: @tmpdir)

    # The command would abort if executed; a clean dry-run proves it was not.
    results = described_class.new(command: "release", config: config, members: [ready_member("alpha")]).results

    expect(results).to all(be_ok)
  end

  it "blocks release before changelog work when a selected member requires a version bump" do
    write_release_config(family_changelog: {"enabled" => true, "command" => [RbConfig.ruby, "-e", "abort 'should not run'"]})
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    release_state = Kettle::Family::ReleaseStateResult.new(
      member_name: "alpha",
      command: %w[kettle-changelog --release-state --json],
      workdir: member.root,
      status: 0,
      success: true,
      stdout: "",
      stderr: "",
      elapsed_seconds: 0.0,
      state: {"bump_release_pending" => true}
    )

    results = described_class.new(
      command: "release",
      config: config,
      members: [member],
      execute: true,
      release_state_results: [release_state]
    ).results

    expect(results.map(&:phase)).to eq(["release_version_bump"])
    expect(results.first).not_to be_ok
    expect(results.first.stderr).to include("kettle-family bump --execute patch")
  end

  it "plans publish, tag, and push only when explicitly requested" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")

    workflow = described_class.new(command: "release", config: config, members: [member], publish: true, tag: true, push: true)
    results = workflow.results

    expect(results.map(&:phase)).to eq(%w[check published_version_check release_changelog release_publish release_tag release_push])
    expect(workflow.send(:release_progress_label)).to eq("publishing")
  end

  it "keeps ordinary sibling releases in the normal scheduler when one member has release targets" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    target = ready_member("alpha")
    beta = ready_member("beta")
    gamma = ready_member("gamma")
    workflow = described_class.new(command: "release", config: config, members: [target, beta, gamma], execute: true)
    branch_config = instance_double(Kettle::Family::Config, release_target_branches: ["legacy"])
    current_result = Kettle::Family::CommandResult.new("beta", "release_publish", [], beta.root, 0, true, "", "", 0.0, false, nil)
    target_result = Kettle::Family::CommandResult.new("alpha", "release_publish", [], target.root, 0, true, "", "", 0.0, false, nil)
    target_workflow = instance_double(described_class, results: [target_result])
    scheduled_batches = []

    allow(workflow).to receive(:member_local_release_config) do |member|
      branch_config if member == target
    end
    allow(workflow).to receive(:current_branch_results) do |members|
      scheduled_batches << members
      [current_result]
    end
    allow(workflow).to receive(:member_local_workflow).with(member: target, member_config: branch_config).and_return(target_workflow)

    expect(workflow.send(:release_member_local_branch_target_results)).to all(be_ok)
    expect(scheduled_batches).to eq([[target, beta, gamma]])
  end

  it "lets a standalone default-mode gem create its own GitHub Release" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member])

    expect(workflow.send(:release_env_for_member, member)).not_to have_key("KETTLE_RELEASE_SKIP_GITHUB_RELEASE")
  end

  it "budgets the complete TurboTests2 process pool for the active release wave" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member])

    env = workflow.send(:release_env_for_member, member, wave_jobs: 6)

    expect(env.fetch("TURBO_TESTS2_MAX_PROCESSES")).to eq(
      Kettle::Family::Concurrency.test_process_ceiling(wave_jobs: 6).to_s
    )
  end

  it "targets template prepare changelog entries at the family changelog" do
    write_release_config(changelog: {"mode" => "root", "path" => "CHANGELOG.md"})
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "template", config: config, members: [member])

    env = workflow.send(:template_prepare_env, member: member)

    expect(env.fetch("K_CHANGELOG_PATH")).to eq(File.join(@tmpdir, "CHANGELOG.md"))
  end

  it "targets template prepare changelog entries at the member changelog for member-local families" do
    write_release_config(changelog: {"mode" => "member_local", "path" => "CHANGELOG.md"})
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "template", config: config, members: [member])

    env = workflow.send(:template_prepare_env, member: member)

    expect(env.fetch("K_CHANGELOG_PATH")).to eq(File.join(member.root, "CHANGELOG.md"))
  end

  it "executes the release tool from the family root bundle in release mode" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member])
    family_gemfile = File.join(@tmpdir, "Gemfile")
    File.write(family_gemfile, "source 'https://gem.coop/'\ngem 'kettle-dev'\n")

    expect(workflow.send(:release_tool_gemfile_path, "")).to eq(family_gemfile)
  end

  it "returns nil for the release tool bundle when the family root has no Gemfile" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member])

    expect(workflow.send(:release_tool_gemfile_path, "")).to be_nil
  end

  it "prefers the local kettle-dev checkout bundle in local development" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member])
    local_root = File.join(@tmpdir, "kettle-dev")
    local_gemfile = File.join(local_root, "Gemfile")
    FileUtils.mkdir_p(local_root)
    File.write(local_gemfile, "source 'https://gem.coop/'\n")

    expect(workflow.send(:release_tool_gemfile_path, local_root)).to eq(local_gemfile)
  end

  it "preserves an explicit TurboTests2 release process ceiling" do
    write_release_config(release_env: {"TURBO_TESTS2_MAX_PROCESSES" => "2"})
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member])

    expect(workflow.send(:release_env_for_member, member, wave_jobs: 6)).to include("TURBO_TESTS2_MAX_PROCESSES" => "2")
  end

  it "disables a selected sibling development graph for child kettle-release" do
    write_release_config(
      family: {
        "mode" => "sibling_repos",
        "local_path_env" => "RUBOCOP_LTS_DEV",
        "local_path_root" => "rubocop-lts"
      }
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [member],
      start_step: 10,
      env_overrides: {"RUBOCOP_LTS_DEV" => File.join(@tmpdir, "rubocop-lts")}
    )

    expect(workflow.send(:release_env_for_member, member)).to include("RUBOCOP_LTS_DEV" => "false")
  end

  it "does not reconcile dependency floors during a step resume" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [member],
      execute: true,
      start_step: 10
    )

    expect(workflow).not_to receive(:published_family_dependencies_for)
    expect(workflow.send(:release_dependency_floor_reconciliation_results, [member])).to be_empty
  end

  it "does not reconcile a later wave during a step resume" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [member],
      execute: true,
      start_step: 10
    )

    expect(workflow).not_to receive(:dependency_floor_refresh_ready?)
    memo = []
    workflow.send(
      :append_dependency_floor_results,
      released_members: [member],
      dependent_members: [member],
      runner: instance_double(Kettle::Family::CommandRunner),
      memo: memo
    )
    expect(memo).to be_empty
  end

  it "defers GitHub Release creation for selected members of an explicit multi-gem monorepo" do
    write_release_config
    File.write(
      File.join(@tmpdir, ".kettle-family.yml"),
      YAML.dump("family" => {"name" => "example", "mode" => "monorepo", "members_root" => "gems"})
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha")
    beta = ready_member("beta")
    workflow = described_class.new(command: "release", config: config, members: [alpha], family_members: [alpha, beta])

    expect(workflow.send(:release_env_for_member, alpha)).to include("KETTLE_RELEASE_SKIP_GITHUB_RELEASE" => "true")
  end

  it "uses isolated workers for an aggregate monorepo despite its shared Git root" do
    write_release_config(
      publish_command: "bundle exec kettle-release",
      family: {"name" => "example", "mode" => "monorepo", "members_root" => "gems"}
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha")
    beta = ready_member("beta")
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [alpha, beta],
      family_members: [alpha, beta],
      execute: true,
      publish: true,
      jobs: 2
    )

    allow(workflow).to receive(:truffleruby?).and_return(false)
    allow(workflow).to receive(:distinct_git_roots?).with([alpha, beta]).and_return(false)

    expect(workflow.send(:monorepo_release_workers?)).to be(true)
    expect(workflow.send(:parallel_release_members?, [alpha, beta])).to be(true)
  end

  it "remaps the monorepo release graph into a release worktree" do
    write_release_config(
      publish_command: "bundle exec kettle-release",
      family: {"name" => "example", "mode" => "monorepo", "members_root" => "gems"}
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    worktree_root = File.join(@tmpdir, "tmp", "release-worktree")
    workflow = described_class.new(command: "release", config: config, members: [member], family_members: [member], publish: true)

    env = workflow.send(:release_env_for_member, member, family_root: worktree_root)

    worktree_gems = File.join(worktree_root, "gems")
    expect(env).to include("EXAMPLE_DEV" => File.expand_path(worktree_gems), "K_RELEASE_CI_ROOT" => File.expand_path(worktree_root))
    expect(JSON.parse(env.fetch("KETTLE_RELEASE_GRAPH_CONTRACT_JSON")).fetch("local_path_roots")).to eq([Kettle::Family::Paths.canonical(worktree_gems)])
  end

  it "runs aggregate monorepo waves through workers then serial finalization" do
    write_release_config(
      publish_command: "bundle exec kettle-release",
      family: {"name" => "example", "mode" => "monorepo", "members_root" => "gems"},
      release_waves: [["alpha", "beta"]]
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha")
    beta = ready_member("beta")
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], family_members: [alpha, beta], execute: true, publish: true, jobs: 2)
    result = ->(member, phase = "release_publish") { Kettle::Family::CommandResult.new(member.name, phase, ["internal"], member.root, 0, true, "", "", 0.0, false, nil) }

    allow(workflow).to receive(:start_release_progress).and_return(nil)
    allow(workflow).to receive(:run_monorepo_release_wave).with([alpha, beta], wave_jobs: 2).and_return([[result.call(alpha)], [result.call(beta)]])
    allow(workflow).to receive(:finalize_monorepo_release_wave).with([alpha, beta]).and_return([result.call(alpha, "release_finalize"), result.call(beta, "release_finalize")])
    allow(workflow).to receive(:append_dependency_floor_results)

    results = workflow.send(:parallel_monorepo_release_member_results, [alpha, beta], [])

    expect(results.map(&:phase)).to include("release_wave", "release_publish", "release_finalize")
  end

  it "finalizes successful workers before stopping an interrupted aggregate wave" do
    write_release_config(publish_command: "bundle exec kettle-release", family: {"name" => "example", "mode" => "monorepo"}, release_waves: [["alpha", "beta"]])
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha")
    beta = ready_member("beta")
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, publish: true, jobs: 2)
    success = Kettle::Family::CommandResult.new(alpha.name, "release_publish", [], alpha.root, 0, true, "", "", 0.0, false, nil)
    failure = Kettle::Family::CommandResult.new(beta.name, "release_publish", [], beta.root, 1, false, "", "failed", 0.0, false, "failed")
    allow(workflow).to receive_messages(start_release_progress: nil, run_monorepo_release_wave: [[success], [failure]])
    allow(workflow).to receive(:finalize_monorepo_release_wave).with([alpha]).and_return([success])
    expect(workflow).not_to receive(:append_dependency_floor_results)

    expect(workflow.send(:parallel_monorepo_release_member_results, [alpha, beta], [])).to include(failure)
    expect(workflow).to have_received(:finalize_monorepo_release_wave).with([alpha])
  end

  describe "central probe dispatcher" do
    def dispatcher_workflow(**options)
      write_release_config(publish_command: "bundle exec kettle-release")
      config = Kettle::Family::Config.load(root: @tmpdir)
      alpha = ready_member("alpha")
      beta = ready_member("beta")
      described_class.new(command: "release", config: config, members: [alpha, beta], family_members: [alpha, beta], jobs: 2, **options)
    end

    it "serves children through one dispatcher for the duration of a publishing run and cleans up" do
      stub_env("KETTLE_DEV_RELEASE_PROBE_MODE" => nil)
      workflow = dispatcher_workflow(execute: true, publish: true)
      skip "needs a kettle-dev that ships the probe dispatcher" unless workflow.send(:probe_dispatch_available?)

      seen = nil
      workflow.send(:with_probe_dispatcher) do
        seen = workflow.instance_variable_get(:@probe_dispatch_dir)
        expect(File.directory?(seen)).to be(true)
      end
      expect(File.exist?(seen)).to be(false)
      expect(workflow.instance_variable_get(:@probe_dispatcher)).to be_nil
    end

    it "does not start for dry runs or when the legacy install probe is selected" do
      stub_env("KETTLE_DEV_RELEASE_PROBE_MODE" => nil)
      expect(dispatcher_workflow(execute: false, publish: true).send(:probe_dispatcher_enabled?)).to be(false)
      stub_env("KETTLE_DEV_RELEASE_PROBE_MODE" => "install")
      expect(dispatcher_workflow(execute: true, publish: true).send(:probe_dispatcher_enabled?)).to be(false)
    end
  end

  describe "dependency-driven release scheduling" do
    let(:ok) { ->(member, phase) { Kettle::Family::CommandResult.new(member.name, phase, ["internal"], member.root, 0, true, "", "", 0.0, false, nil) } }
    let(:bad) { ->(member, phase) { Kettle::Family::CommandResult.new(member.name, phase, ["internal"], member.root, 1, false, "", "boom", 0.0, false, "boom") } }

    before { stub_env("KETTLE_FAMILY_RELEASE_SCHEDULER" => "dependency") }

    def scheduler_workflow(members, waves, jobs: 3)
      write_release_config(publish_command: "bundle exec kettle-release", family: {"name" => "example", "mode" => "monorepo"}, release_waves: waves)
      config = Kettle::Family::Config.load(root: @tmpdir)
      described_class.new(command: "release", config: config, members: members, family_members: members, execute: true, publish: true, jobs: jobs).tap do |workflow|
        allow(workflow).to receive_messages(start_release_progress: nil, aggregate_release_member?: true)
        allow(workflow).to receive(:append_dependency_floor_results)
      end
    end

    it "gates only on dependencies in earlier waves" do
      alpha = ready_member("alpha")
      beta = ready_member("beta")
      gamma = ready_member("gamma", dependencies: %w[alpha beta], release_dependencies: %w[alpha beta late])
      late = ready_member("late", dependencies: %w[gamma])
      workflow = scheduler_workflow([alpha, beta, gamma, late], [%w[alpha beta], %w[gamma], %w[late]])

      gates = workflow.send(:dependency_gates, workflow.send(:release_waves, [alpha, beta, gamma, late]))

      expect(gates).to eq("alpha" => [], "beta" => [], "gamma" => %w[alpha beta], "late" => %w[gamma])
    end

    it "starts a dependent as soon as its own dependencies finish, without waiting for the rest of the wave" do
      alpha = ready_member("alpha")
      beta = ready_member("beta")
      gamma = ready_member("gamma", dependencies: %w[alpha])
      workflow = scheduler_workflow([alpha, beta, gamma], [%w[alpha beta], %w[gamma]])
      beta_release = Queue.new
      gamma_started = Queue.new
      order = Queue.new
      allow(workflow).to receive(:run_monorepo_release_wave) do |members, **|
        name = members.first.name
        order << "start #{name}"
        if name == "beta"
          gamma_started.pop # beta only finishes once gamma has started
        elsif name == "gamma"
          gamma_started << true
        end
        [[ok.call(members.first, "release_publish")]]
      end
      allow(workflow).to receive(:finalize_monorepo_release_wave) { |members| [ok.call(members.first, "release_finalize")] }

      results = Timeout.timeout(10) { workflow.send(:parallel_monorepo_release_member_results, [alpha, beta, gamma], []) }

      expect(results.select { |result| result.phase == "release_publish" }.map(&:member_name)).to contain_exactly("alpha", "beta", "gamma")
      expect(results).to all(be_ok)
      expect(beta_release).to be_empty
    end

    it "never starts a member before its dependencies are released" do
      alpha = ready_member("alpha")
      gamma = ready_member("gamma", dependencies: %w[alpha])
      workflow = scheduler_workflow([alpha, gamma], [%w[alpha], %w[gamma]])
      released = []
      allow(workflow).to receive(:run_monorepo_release_wave) do |members, **|
        name = members.first.name
        expect(released).to include("alpha") if name == "gamma"
        [[ok.call(members.first, "release_publish")]]
      end
      allow(workflow).to receive(:finalize_monorepo_release_wave) do |members|
        released << members.first.name
        [ok.call(members.first, "release_finalize")]
      end

      results = workflow.send(:parallel_monorepo_release_member_results, [alpha, gamma], [])

      expect(released).to eq(%w[alpha gamma])
      expect(results).to all(be_ok)
    end

    it "finalizes what published, starts nothing new, and reports the failure" do
      alpha = ready_member("alpha")
      beta = ready_member("beta")
      gamma = ready_member("gamma", dependencies: %w[alpha beta])
      workflow = scheduler_workflow([alpha, beta, gamma], [%w[alpha beta], %w[gamma]])
      allow(workflow).to receive(:run_monorepo_release_wave) do |members, **|
        member = members.first
        [[(member.name == "beta") ? bad.call(member, "release_publish") : ok.call(member, "release_publish")]]
      end
      allow(workflow).to receive(:finalize_monorepo_release_wave) { |members| [ok.call(members.first, "release_finalize")] }

      results = workflow.send(:parallel_monorepo_release_member_results, [alpha, beta, gamma], [])

      expect(results.reject(&:ok?).map(&:member_name)).to eq(["beta"])
      expect(workflow).to have_received(:finalize_monorepo_release_wave).with([alpha])
      expect(workflow).not_to have_received(:run_monorepo_release_wave).with([gamma], anything)
    end

    it "reports unsatisfiable gates instead of hanging" do
      alpha = ready_member("alpha")
      gamma = ready_member("gamma", dependencies: %w[alpha])
      workflow = scheduler_workflow([alpha, gamma], [%w[alpha], %w[gamma]])
      allow(workflow).to receive_messages(
        run_monorepo_release_wave: [[ok.call(alpha, "release_publish")]],
        finalize_monorepo_release_wave: [bad.call(alpha, "release_finalize")]
      )

      results = Timeout.timeout(10) { workflow.send(:parallel_monorepo_release_member_results, [alpha, gamma], []) }

      expect(results.reject(&:ok?)).not_to be_empty
    end

    it "keeps the wave barrier unless the dependency scheduler is selected" do
      stub_env("KETTLE_FAMILY_RELEASE_SCHEDULER" => nil)
      alpha = ready_member("alpha")
      workflow = scheduler_workflow([alpha], [%w[alpha]])
      expect(workflow.send(:release_scheduler)).to eq("waves")
    end
  end

  it "updates the shared release after each finalized member and propagates upload failure" do
    write_release_config(publish_command: "bundle exec kettle-release", family: {"name" => "example", "mode" => "monorepo"})
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha")
    beta = ready_member("beta")
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, publish: true)
    success = Kettle::Family::CommandResult.new(alpha.name, "release_finalize", [], alpha.root, 0, true, "", "", 0.0, false, nil)
    failure = Kettle::Family::CommandResult.new("example", "aggregate_github_release", [], @tmpdir, 1, false, "", "upload failed", 0.0, false, "failed")
    runner = double(call: success)
    allow(workflow).to receive_messages(release_command_runner: runner, ensure_monorepo_release_tag: success)
    expect(workflow).to receive(:aggregate_monorepo_github_release).with([alpha]).ordered.and_return(success)
    expect(workflow).to receive(:aggregate_monorepo_github_release).with([beta]).ordered.and_return(failure)

    results = workflow.send(:finalize_monorepo_release_wave, [alpha, beta])

    expect(results.last).to eq(failure)
    expect(runner).to have_received(:call).with(hash_including(phase: "release_shared_push")).twice
  end

  it "updates the shared release before a later sequential member fails" do
    write_release_config(publish_command: "bundle exec kettle-release", family: {"name" => "example", "mode" => "monorepo"})
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha")
    beta = ready_member("beta")
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, publish: true, jobs: 1)
    success = Kettle::Family::CommandResult.new(alpha.name, "release_publish", [], alpha.root, 0, true, "", "", 0.0, false, nil)
    failure = Kettle::Family::CommandResult.new(beta.name, "release_publish", [], beta.root, 1, false, "", "failed", 0.0, false, "failed")
    allow(workflow).to receive(:start_release_progress).and_return(nil)
    allow(workflow).to receive(:append_dependency_floor_results)
    expect(workflow).to receive(:release_results_for_member).with(alpha, anything).ordered.and_return([success])
    expect(workflow).to receive(:aggregate_monorepo_github_release).with([alpha]).ordered.and_return(success)
    expect(workflow).to receive(:release_results_for_member).with(beta, anything).ordered.and_return([failure])

    expect(workflow.send(:release_member_results, [alpha, beta]).last).to eq(failure)
  end

  it "materializes successful worker artifacts and always cleans up their worktrees" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha", version: "1.2.3")
    worktree_root = File.join(@tmpdir, "worker")
    worktree_member = member.dup.tap { |entry| entry.root = worktree_root }
    FileUtils.mkdir_p(File.join(worktree_root, "pkg"))
    File.write(File.join(worktree_root, "pkg", "alpha-1.2.3.gem"), "artifact")
    workflow = described_class.new(command: "release", config: config, members: [member], execute: true, publish: true)
    success = Kettle::Family::CommandResult.new(member.name, "release_publish", ["internal"], member.root, 0, true, "", "", 0.0, false, nil)
    entry = {member: worktree_member, original_member: member, worktree_root: worktree_root}

    allow(workflow).to receive_messages(
      monorepo_release_worktree_entries: [[entry], [success]],
      run_monorepo_release_worktree_entries: [[success]]
    )
    expect(workflow).to receive(:cleanup_monorepo_release_worktrees).with([entry])

    results = workflow.send(:run_monorepo_release_wave, [member]).flatten

    expect(results.map(&:phase)).to include("release_artifact_materialize")
    expect(File.read(File.join(member.root, "pkg", "alpha-1.2.3.gem"))).to eq("artifact")
  end

  it "creates and cleans isolated worktrees while preserving monorepo member paths" do
    write_release_config(family: {"name" => "example", "mode" => "monorepo", "members_root" => "gems"})
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    member.root = File.join(@tmpdir, "gems", "alpha")
    FileUtils.mkdir_p(member.root)
    workflow = described_class.new(command: "release", config: config, members: [member], execute: true, publish: true)
    success = Kettle::Family::CommandResult.new("example", "release_worktree_add", ["git"], @tmpdir, 0, true, "", "", 0.0, false, nil)
    runner = double
    allow(runner).to receive(:call).and_return(success)
    allow(workflow).to receive(:command_runner).and_return(runner)

    entries, results = workflow.send(:monorepo_release_worktree_entries, [member])

    expect(results).to all(be_ok)
    expect(entries.first.fetch(:member).root).to end_with("gems/alpha")
    allow(Dir).to receive(:exist?).with(entries.first.fetch(:worktree_root)).and_return(true)
    workflow.send(:cleanup_monorepo_release_worktrees, entries)
    expect(runner).to have_received(:call).at_least(:twice)
  end

  it "records worker failures and missing artifacts without continuing the wave" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha", version: "1.2.3")
    workflow = described_class.new(command: "release", config: config, members: [member], execute: true, publish: true)
    entry = {member: member, original_member: member, worktree_root: File.join(@tmpdir, "missing-worker")}
    failure = Kettle::Family::CommandResult.new(member.name, "release_publish", ["internal"], member.root, 1, false, "", "failed", 0.0, false, "failed")

    allow(workflow).to receive(:release_results_for_monorepo_worktree).and_return([failure])
    results = workflow.send(:run_monorepo_release_worktree_entries, [entry])

    expect(results.flatten).to contain_exactly(failure)
    missing = workflow.send(:copy_monorepo_release_artifact, entry)
    expect(missing).not_to be_ok
    expect(missing.stderr).to include("worker did not produce")
  end

  it "serializes finalization and stops before the shared push after a failure" do
    write_release_config(publish_command: "bundle exec kettle-release")
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha", version: "1.2.3")
    beta = ready_member("beta", version: "1.2.3")
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, publish: true)
    success = Kettle::Family::CommandResult.new(alpha.name, "release_shared_tag", ["internal"], alpha.root, 0, true, "", "", 0.0, false, nil)
    failure = Kettle::Family::CommandResult.new(alpha.name, "release_finalize", ["internal"], alpha.root, 1, false, "", "failed", 0.0, false, "failed")
    runner = double
    allow(runner).to receive(:call).and_return(failure)
    allow(workflow).to receive(:release_command_runner).and_return(runner)
    allow(workflow).to receive(:ensure_monorepo_release_tag).with(alpha, runner: runner).and_return(success)

    results = workflow.send(:finalize_monorepo_release_wave, [alpha, beta])

    expect(results).to eq([success, failure])
    expect(runner).to have_received(:call).once
  end

  it "only enables monorepo workers for executable aggregate publish releases" do
    write_release_config(publish_command: "bundle exec kettle-release", family: {"name" => "example", "mode" => "monorepo"})
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha")
    beta = ready_member("beta")

    expect(described_class.new(command: "release", config: config, members: [alpha, beta], family_members: [alpha, beta], publish: true).send(:monorepo_release_workers?)).to be(false)
    expect(described_class.new(command: "release", config: config, members: [alpha, beta], family_members: [alpha, beta], execute: true).send(:monorepo_release_workers?)).to be(false)
    expect(described_class.new(command: "release", config: config, members: [alpha], family_members: [alpha], execute: true, publish: true).send(:monorepo_release_workers?)).to be(false)
  end

  it "pushes once after successful serial member finalization" do
    write_release_config(publish_command: "bundle exec kettle-release")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha", version: "1.2.3")
    workflow = described_class.new(command: "release", config: config, members: [member], execute: true, publish: true)
    tag = Kettle::Family::CommandResult.new(member.name, "release_shared_tag", ["internal"], member.root, 0, true, "", "", 0.0, false, nil)
    finalized = Kettle::Family::CommandResult.new(member.name, "release_finalize", ["internal"], member.root, 0, true, "", "", 0.0, false, nil)
    pushed = Kettle::Family::CommandResult.new(member.name, "release_shared_push", ["internal"], member.root, 0, true, "", "", 0.0, false, nil)
    runner = double
    allow(runner).to receive(:call).and_return(finalized, pushed)
    allow(workflow).to receive(:release_command_runner).and_return(runner)
    allow(workflow).to receive(:ensure_monorepo_release_tag).with(member, runner: runner).and_return(tag)

    results = workflow.send(:finalize_monorepo_release_wave, [member])

    expect(results).to eq([tag, finalized, pushed])
    expect(runner).to have_received(:call).twice
  end

  it "returns setup failures without starting workers and tolerates an already removed worktree" do
    write_release_config(family: {"name" => "example", "mode" => "monorepo", "members_root" => "gems"})
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member], execute: true, publish: true)
    failure = Kettle::Family::CommandResult.new(member.name, "release_worktree_add", ["git"], @tmpdir, 1, false, "", "failed", 0.0, false, "failed")
    runner = double
    allow(runner).to receive(:call).and_return(failure)
    allow(workflow).to receive_messages(command_runner: runner, monorepo_release_worktree_entries: [[], [failure]])

    entries, results = workflow.send(:monorepo_release_worktree_entries, [member])
    expect(entries).to be_empty
    expect(results).to eq([failure])

    expect(workflow).not_to receive(:run_monorepo_release_worktree_entries)
    expect(workflow).to receive(:cleanup_monorepo_release_worktrees).with([])
    expect(workflow.send(:run_monorepo_release_wave, [member])).to eq([[failure]])
  end

  it "skips an already published member before starting a worktree release command" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member], execute: true, publish: true)
    entry = {member: member, original_member: member, worktree_root: File.join(@tmpdir, "worker")}
    skipped = Kettle::Family::CommandResult.new(member.name, "release_publish", ["internal"], member.root, nil, true, "published", "", 0.0, true, "already released")

    allow(workflow).to receive(:skip_already_released?).with(member).and_return(true)
    allow(workflow).to receive(:already_released_result).with(member).and_return(skipped)
    expect(workflow).not_to receive(:release_command_runner)

    expect(workflow.send(:release_results_for_monorepo_worktree, entry)).to eq([skipped])
  end

  it "does not invoke git worktree removal when cleanup has already occurred" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member], execute: true, publish: true)
    runner = double
    expect(runner).not_to receive(:call)
    allow(workflow).to receive(:command_runner).and_return(runner)
    absent_root = File.join(@tmpdir, "absent-worker")
    allow(Dir).to receive(:exist?).with(absent_root).and_return(false)

    workflow.send(:cleanup_monorepo_release_worktrees, [{worktree_root: absent_root}])
  end

  it "skips family and member changelog commands when requested" do
    write_release_config(
      publish_command: "bundle exec kettle-release",
      family_changelog: {"enabled" => true, "command" => "bundle exec kettle-changelog"}
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")

    results = described_class.new(
      command: "release",
      config: config,
      members: [member],
      publish: true,
      skip_changelog: true
    ).results

    expect(results.map(&:phase)).to eq(%w[check published_version_check release_changelog release_publish])
    expect(results.map(&:command).join(" ")).to include("--skip-changelog")
    expect(results.map(&:phase)).not_to include("family_changelog")
  end

  it "does not execute the aggregate monorepo release during a dry-run" do
    write_release_config(
      changelog: {
        "mode" => "root",
        "path" => "CHANGELOG.md",
        "version_file" => "alpha/lib/alpha/version.rb"
      }
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member], publish: true)

    result = workflow.send(:aggregate_monorepo_github_release, [member])

    expect(result).to be_ok
    expect(result.skipped).to be(true)
    expect(result.reason).to eq("dry-run; pass --execute to run")
  end

  it "streams aggregate GitHub Release events through CommandRunner", :aggregate_failures do
    write_release_config(
      changelog: {
        "mode" => "root",
        "path" => "CHANGELOG.md",
        "version_file" => "alpha/lib/alpha/version.rb"
      }
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    progress = StringIO.new
    member = ready_member("alpha", version: "1.2.3")
    workflow = described_class.new(command: "release", config: config, members: [member], execute: true, progress_io: progress)
    runner = instance_double(Kettle::Family::CommandRunner)
    aggregate_result = Kettle::Family::CommandResult.new(
      config.family_name,
      "aggregate_github_release",
      [],
      config.root,
      0,
      true,
      "",
      "",
      0.1,
      false,
      nil
    )
    allow(workflow).to receive(:command_runner).and_return(runner)
    expect(runner).to receive(:call) do |member:, phase:, command:, stdout_line_handler:, **_options|
      expect(member.name).to eq(config.family_name)
      expect(phase).to eq("aggregate_github_release")
      expect(command).to include("--events", "--release-version", "1.2.3")
      stdout_line_handler.call(JSON.generate(event_version: 1, type: "github_release", action: "asset_upload", status: "retrying", asset: "alpha-1.2.3.gem", attempt: 1, attempts: 3))
      aggregate_result
    end

    result = workflow.send(:aggregate_monorepo_github_release, [member])

    expect(result).to be_ok
    expect(progress.string).to include("github_release:asset_upload:alpha-1.2.3.gem:1/3")
  end

  it "lists release progress members in wave execution order" do
    # Queueing order (alpha, beta, gamma) disagrees with execution order
    # (gamma in wave 1; alpha, beta in wave 2). The pane is a schedule view,
    # so rows must follow the wave plan, not the raw member list.
    write_release_config(release_waves: [["gamma"], %w[alpha beta]])
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha")
    beta = ready_member("beta")
    gamma = ready_member("gamma")
    progress = StringIO.new
    allow(progress).to receive(:tty?).and_return(true)
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta, gamma], progress_io: progress)

    workflow.send(:start_release_progress, [alpha, beta, gamma])

    text = progress.string
    gamma_at = text.index("1.gamma")
    alpha_at = text.index("2.alpha")
    beta_at = text.index("2.beta")
    expect([gamma_at, alpha_at, beta_at]).to all(be_a(Integer))
    expect(gamma_at).to be < alpha_at
    expect(alpha_at).to be < beta_at
  end

  it "keeps raw kettle-release output in the transcript by default" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "release", config: config, members: [ready_member("alpha")])

    expect(workflow.send(:release_command_passthrough_output?)).to be(false)
  end

  it "streams raw kettle-release output when verbose output is requested" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "release", config: config, members: [ready_member("alpha")], verbose: true)

    expect(workflow.send(:release_command_passthrough_output?)).to be(true)
  end

  it "plans a configured family changelog phase and shared root changelog checks" do
    write_release_config(
      build_command: [RbConfig.ruby, "-e", "puts 'build'"],
      family_changelog: {"enabled" => true, "command" => [RbConfig.ruby, "-e", "puts 'changelog'"]},
      check: {
        "required_files" => %w[Gemfile Rakefile README.md LICENSE.md],
        "required_bins" => %w[bin/rake bin/rspec],
        "root_required_files" => ["CHANGELOG.md"]
      },
      changelog: {
        "mode" => "root",
        "path" => "CHANGELOG.md",
        "version_file" => "alpha/lib/alpha/version.rb"
      },
      release_env: {"KETTLE_DEV_DEV" => false}
    )
    File.write(File.join(@tmpdir, "CHANGELOG.md"), "## [Unreleased]\n")
    File.write(File.join(@tmpdir, "mise.toml"), "[env]\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha", changelog: false, version_file: File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb"))

    workflow = described_class.new(command: "release", config: config, members: [member], publish: true)
    results = workflow.results

    expect(results.map(&:phase)).to eq(%w[family_changelog check published_version_check release_changelog release_publish])
    expect(results.first.command).to end_with(RbConfig.ruby, "-e", "puts 'changelog'")
    expect(results.first.workdir).to eq(member.root)
    expect(results.first.skipped).to be(true)
    expect(workflow.send(:family_changelog_env)).to include(
      "K_CHANGELOG_GEM_NAME" => config.family_name,
      "K_CHANGELOG_COVERAGE_ROOT" => @tmpdir,
      "K_CHANGELOG_PATH" => File.join(@tmpdir, "CHANGELOG.md"),
      "K_CHANGELOG_VERSION_FILE" => File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb")
    )
    expect(workflow.send(:release_env_for_member, member)).to include(
      "K_CHANGELOG_GEM_NAME" => "alpha",
      "K_CHANGELOG_PATH" => File.join(@tmpdir, "CHANGELOG.md"),
      "K_CHANGELOG_VERSION_FILE" => File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb"),
      "K_RELEASE_CI_ROOT" => @tmpdir,
      "K_RELEASE_CI_WORKFLOWS" => "current.yml"
    )
    expect(results.last.command).to eq([RbConfig.ruby, "-e", "puts 'publish'"])
  end

  it "commits the updated root CHANGELOG.md and regenerated docs immediately after family_changelog when executing" do
    system("git", "init", "-q", "-b", "main", @tmpdir, exception: true)
    system("git", "-C", @tmpdir, "config", "user.email", "test@example.com", exception: true)
    system("git", "-C", @tmpdir, "config", "user.name", "Test User", exception: true)
    File.write(File.join(@tmpdir, "CHANGELOG.md"), "## [Unreleased]\n")
    FileUtils.mkdir_p(File.join(@tmpdir, "alpha", "docs"))
    File.write(File.join(@tmpdir, "alpha", "docs", "Version.html"), "1.2.2\n")
    system("git", "-C", @tmpdir, "add", "CHANGELOG.md", "alpha/docs/Version.html", exception: true)
    system("git", "-C", @tmpdir, "commit", "-q", "-m", "initial", exception: true)

    changelog_writer = [
      RbConfig.ruby,
      "-e",
      "File.write(ENV.fetch('K_CHANGELOG_PATH'), \"## [Unreleased]\\n\\n## [1.2.3]\\n\"); " \
        "File.write(File.join(ENV.fetch('K_CHANGELOG_COVERAGE_ROOT'), 'alpha/docs/Version.html'), \"1.2.3\\n\")"
    ]
    write_release_config(
      build_command: [RbConfig.ruby, "-e", "puts 'build'"],
      family_changelog: {"enabled" => true, "command" => changelog_writer},
      changelog: {
        "mode" => "root",
        "path" => "CHANGELOG.md",
        "version_file" => "alpha/lib/alpha/version.rb"
      }
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha", version: "1.2.3", changelog: false, version_file: File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb"))

    workflow = described_class.new(command: "release", config: config, members: [member], execute: true, commit: true, publish: false)
    results = []
    workflow.send(:append_family_changelog_result, runner: workflow.send(:release_command_runner), memo: results)

    expect(results.map(&:phase)).to eq(%w[family_changelog commit_family_changelog])
    expect(results).to all(be_ok)
    status = `git -C #{Shellwords.escape(@tmpdir)} status --porcelain -- CHANGELOG.md alpha/docs/Version.html`.strip
    expect(status).to eq("")
    last_subject = `git -C #{Shellwords.escape(@tmpdir)} log -1 --format=%s`.strip
    expect(last_subject).to eq("docs(changelog): 📝 update CHANGELOG.md for v1.2.3")
  end

  it "updates and commits shared-changelog member README KLOC badges from root coverage.json after family_changelog" do
    system("git", "init", "-q", "-b", "main", @tmpdir, exception: true)
    system("git", "-C", @tmpdir, "config", "user.email", "test@example.com", exception: true)
    system("git", "-C", @tmpdir, "config", "user.name", "Test User", exception: true)

    alpha = ready_member("alpha", version: "1.2.3", changelog: false, version_file: File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb"))
    beta = ready_member("beta", version: "1.2.3", changelog: false, version_file: File.join(@tmpdir, "beta", "lib", "beta", "version.rb"))
    indy = ready_member("indy", version: "2.0.0", changelog: true, version_file: File.join(@tmpdir, "indy", "lib", "indy", "version.rb"))

    File.write(File.join(@tmpdir, "CHANGELOG.md"), "## [Unreleased]\n")
    File.write(File.join(alpha.root, "README.md"), "[🧮kloc-img]: https://img.shields.io/badge/KLOC-0.000-FFDD67.svg?style=for-the-badge\n")
    File.write(File.join(beta.root, "README.md"), "[🧮kloc-img]: https://img.shields.io/badge/KLOC-5.053-FFDD67.svg?style=for-the-badge\n")
    File.write(File.join(indy.root, "README.md"), "[🧮kloc-img]: https://img.shields.io/badge/KLOC-9.999-FFDD67.svg?style=for-the-badge\n")
    system("git", "-C", @tmpdir, "add", "CHANGELOG.md", "alpha/README.md", "beta/README.md", "indy/README.md", exception: true)
    system("git", "-C", @tmpdir, "commit", "-q", "-m", "initial", exception: true)

    changelog_writer = [
      RbConfig.ruby,
      "-rjson",
      "-rfileutils",
      "-e",
      <<~RUBY
        root = ENV.fetch("K_CHANGELOG_COVERAGE_ROOT")
        File.write(ENV.fetch("K_CHANGELOG_PATH"), "## [Unreleased]\\n\\n## [1.2.3]\\n- COVERAGE: 80.00% -- 4000/5000 lines in 3 files\\n")
        FileUtils.mkdir_p(File.join(root, "coverage"))
        File.write(File.join(root, "coverage", "coverage.json"), JSON.generate({
          "coverage" => {
            File.join(root, "alpha", "lib", "alpha.rb") => {"lines" => Array.new(1250, 1)},
            File.join(root, "beta", "lib", "beta.rb") => {"lines" => []},
            File.join(root, "indy", "lib", "indy.rb") => {"lines" => Array.new(3750, 1)}
          }
        }))
      RUBY
    ]
    write_release_config(
      build_command: [RbConfig.ruby, "-e", "puts 'build'"],
      family_changelog: {"enabled" => true, "command" => changelog_writer},
      changelog: {
        "mode" => "root",
        "path" => "CHANGELOG.md",
        "version_file" => "alpha/lib/alpha/version.rb"
      }
    )
    config = Kettle::Family::Config.load(root: @tmpdir)

    workflow = described_class.new(
      command: "release",
      config: config,
      members: [alpha, beta, indy],
      execute: true,
      commit: true,
      publish: false
    )
    results = []
    workflow.send(:append_family_changelog_result, runner: workflow.send(:release_command_runner), memo: results)

    expect(results.map(&:phase)).to eq(%w[family_changelog commit_family_changelog])
    expect(results).to all(be_ok)
    expect(File.read(File.join(alpha.root, "README.md"))).to include("KLOC-1.250-FFDD67.svg?style=for-the-badge")
    # 0 tracked lines for beta must not overwrite its existing badge with 0.000
    expect(File.read(File.join(beta.root, "README.md"))).to include("KLOC-5.053-FFDD67.svg?style=for-the-badge")
    # Independent member-local changelog member must not be touched by shared changelog
    expect(File.read(File.join(indy.root, "README.md"))).to include("KLOC-9.999-FFDD67.svg?style=for-the-badge")
    committed = `git -C #{Shellwords.escape(@tmpdir)} show --name-only --pretty=format: HEAD`.lines.map(&:strip).reject(&:empty?)
    expect(committed).to include("CHANGELOG.md", "alpha/README.md")
    expect(committed).not_to include("beta/README.md", "indy/README.md")
  end

  it "delegates shared-changelog member KLOC updates to Kettle::Dev::KlocBadge when available" do
    alpha = ready_member("alpha", version: "1.2.3", changelog: false, version_file: File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb"))
    indy = ready_member("indy", version: "2.0.0", changelog: true, version_file: File.join(@tmpdir, "indy", "lib", "indy", "version.rb"))
    coverage_path = File.join(@tmpdir, "coverage", "coverage.json")
    FileUtils.mkdir_p(File.dirname(coverage_path))
    File.write(coverage_path, '{"coverage":{}}')

    write_release_config(
      changelog: {
        "mode" => "root",
        "path" => "CHANGELOG.md",
        "version_file" => "alpha/lib/alpha/version.rb"
      }
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    calls = []
    kloc_badge = Module.new
    kloc_badge.define_singleton_method(:update_members_from_coverage_json) do |member_roots:, coverage_path:|
      calls << [member_roots, coverage_path]
    end
    stub_const("Kettle::Dev::KlocBadge", kloc_badge)

    workflow = described_class.new(command: "release", config: config, members: [alpha, indy], execute: true)
    workflow.send(:update_shared_changelog_member_kloc_badges)

    expect(calls).to eq([[[alpha.root], coverage_path]])
  end

  it "skips the shared family changelog for an independent member-local release" do
    write_release_config(
      publish_command: [RbConfig.ruby, "-e", "puts 'publish'"],
      family_changelog: {"enabled" => true, "command" => [RbConfig.ruby, "-e", "puts 'changelog'"]},
      changelog: {
        "mode" => "root",
        "path" => "CHANGELOG.md",
        "version_file" => "alpha/lib/alpha/version.rb"
      }
    )
    File.write(File.join(@tmpdir, "CHANGELOG.md"), "## [Unreleased]\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha", changelog: true, version_file: File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb"))

    results = described_class.new(command: "release", config: config, members: [member], publish: true).results

    expect(results.map(&:phase)).to eq(%w[check published_version_check release_changelog release_publish])
  end

  it "keeps local monorepo siblings available to the shared changelog suite" do
    write_release_config(
      changelog: {
        "mode" => "root",
        "path" => "CHANGELOG.md",
        "version_file" => "alpha/lib/alpha/version.rb"
      },
      release_env: {"STRUCTUREDMERGE_DEV" => false}
    )
    File.write(
      File.join(@tmpdir, ".kettle-family.yml"),
      YAML.dump(
        "family" => {
          "name" => "structuredmerge-ruby",
          "mode" => "monorepo",
          "local_path_env" => "STRUCTUREDMERGE_DEV",
          "members_root" => "alpha"
        },
        "release" => {"env" => {"STRUCTUREDMERGE_DEV" => false}},
        "changelog" => {
          "mode" => "root",
          "path" => "CHANGELOG.md",
          "version_file" => "alpha/lib/alpha/version.rb"
        }
      )
    )
    File.write(File.join(@tmpdir, "CHANGELOG.md"), "## [Unreleased]\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member(
      "alpha",
      changelog: false,
      version_file: File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb")
    )
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [member],
      env_overrides: {"STRUCTUREDMERGE_DEV" => File.join(@tmpdir, "gems")}
    )

    expect(workflow.send(:family_changelog_env)).to include(
      "STRUCTUREDMERGE_DEV" => File.join(@tmpdir, "gems")
    )
  end

  it "derives a structured CI-resident monorepo graph for member releases" do
    monorepo_gems = File.join(@tmpdir, "gems")
    FileUtils.mkdir_p(monorepo_gems)
    File.write(
      File.join(@tmpdir, ".kettle-family.yml"),
      YAML.dump(
        "family" => {
          "name" => "structuredmerge-ruby",
          "mode" => "monorepo",
          "local_path_env" => "STRUCTUREDMERGE_DEV",
          "members_root" => "gems"
        }
      )
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member], publish: true)

    environment = workflow.send(:release_env_for_member, member)

    expect(environment).to include("STRUCTUREDMERGE_DEV" => monorepo_gems)
    expect(JSON.parse(environment.fetch("KETTLE_RELEASE_GRAPH_CONTRACT_JSON"))).to eq(
      "name" => "monorepo_ci_local",
      "ci_root" => Kettle::Family::Paths.canonical(@tmpdir),
      "local_path_roots" => [Kettle::Family::Paths.canonical(monorepo_gems)],
      "selector_env" => {"STRUCTUREDMERGE_DEV" => File.expand_path(monorepo_gems)}
    )
    expect(workflow.send(:release_allowed_local_path_roots)).to eq([Kettle::Family::Paths.canonical(monorepo_gems)])
  end

  it "disables template mode while retaining the declared monorepo release graph" do
    monorepo_gems = File.join(@tmpdir, "gems")
    FileUtils.mkdir_p(monorepo_gems)
    File.write(
      File.join(@tmpdir, ".kettle-family.yml"),
      YAML.dump(
        "family" => {
          "name" => "structuredmerge-ruby",
          "mode" => "monorepo",
          "local_path_env" => "STRUCTUREDMERGE_DEV",
          "members_root" => "gems"
        },
        "release" => {"disable_local_path_env" => ["K_JEM_TEMPLATING"]}
      )
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [ready_member("alpha")],
      env_overrides: {"K_JEM_TEMPLATING" => "true"}
    )

    environment = workflow.send(:release_lockfile_env)
    expect(environment).to include("K_JEM_TEMPLATING" => "false")
    expect(JSON.parse(environment.fetch("KETTLE_RELEASE_GRAPH_CONTRACT_JSON")).fetch("selector_env"))
      .to eq("STRUCTUREDMERGE_DEV" => File.expand_path(monorepo_gems))
    expect(workflow.send(:release_lockfile_execution_profile).name).to eq(:release_monorepo)
  end

  it "uses a terminal registry graph for branch targets rather than the family graph" do
    local_root = File.join(@tmpdir, "siblings")
    FileUtils.mkdir_p(local_root)
    write_release_config(release_env: {family_local_env_name => local_root})
    config_data = YAML.load_file(File.join(@tmpdir, ".kettle-family.yml"))
    config_data["release"].merge!(
      "graph_contract" => "wave_transition",
      "branch_target_graph_contract" => "branch_terminal",
      "target_branches" => ["legacy"]
    )
    File.write(File.join(@tmpdir, ".kettle-family.yml"), YAML.dump(config_data))
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha", dependencies: ["beta"])
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [member],
      env_overrides: {family_local_env_name => local_root}
    )

    graph = workflow.send(:release_graph_for, member)

    expect(graph.name).to eq("branch_terminal")
    expect(graph.local_path_roots).to be_empty
    expect(workflow.send(:release_env_for_member, member)).to include(family_local_env_name => "false")
  end

  it "retains the selected graph profile when resuming a release" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "release", config: config, members: [ready_member("alpha")], start_step: 10)

    expect(workflow.send(:release_lockfile_execution_profile).name).to eq(:release_registry)
  end

  it "accepts allowed monorepo path specs during dependency-floor validation" do
    monorepo_gems = File.join(@tmpdir, "gems")
    alpha_path = File.join(monorepo_gems, "alpha")
    FileUtils.mkdir_p(alpha_path)
    File.write(
      File.join(@tmpdir, ".kettle-family.yml"),
      YAML.dump(
        "family" => {
          "name" => "structuredmerge-ruby",
          "mode" => "monorepo",
          "local_path_env" => "STRUCTUREDMERGE_DEV",
          "members_root" => "gems"
        }
      )
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    File.write(File.join(member.root, "Gemfile.lock"), <<~LOCK)
      PATH
        remote: #{alpha_path}
        specs:
          alpha (1.0.0)

      DEPENDENCIES
        alpha!
    LOCK
    workflow = described_class.new(command: "release", config: config, members: [member])

    diagnostics = workflow.send(:dependency_floor_lockfile_diagnostics, member: member, released_members: [member])

    expect(diagnostics).to be_empty
  end

  it "launches monorepo member releases from the member's own environment in release mode" do
    File.write(File.join(@tmpdir, "Gemfile"), "source \"https://gem.coop\"\n")
    monorepo_gems = File.join(@tmpdir, "gems")
    FileUtils.mkdir_p(monorepo_gems)
    File.write(
      File.join(@tmpdir, ".kettle-family.yml"),
      YAML.dump(
        "family" => {
          "name" => "structuredmerge-ruby",
          "mode" => "monorepo",
          "local_path_env" => "STRUCTUREDMERGE_DEV",
          "members_root" => "gems"
        }
      )
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member], publish: true)

    # The family root Gemfile is the version-managed home for the release
    # tool: children execute kettle-release from it, so a stale member
    # worktree lock can never resolve an ancient kettle-release.
    expect(workflow.send(:release_env_for_member, member)).to include(
      "BUNDLE_GEMFILE" => File.join(@tmpdir, "Gemfile")
    )
  end

  it "uses the configured monorepo member root for the shared changelog suite by default" do
    write_release_config(
      changelog: {
        "mode" => "root",
        "path" => "CHANGELOG.md",
        "version_file" => "alpha/lib/alpha/version.rb"
      },
      release_env: {"STRUCTUREDMERGE_DEV" => false}
    )
    File.write(
      File.join(@tmpdir, ".kettle-family.yml"),
      YAML.dump(
        "family" => {
          "name" => "structuredmerge-ruby",
          "mode" => "monorepo",
          "local_path_env" => "STRUCTUREDMERGE_DEV",
          "members_root" => "alpha"
        },
        "release" => {"env" => {"STRUCTUREDMERGE_DEV" => false}},
        "changelog" => {
          "mode" => "root",
          "path" => "CHANGELOG.md",
          "version_file" => "alpha/lib/alpha/version.rb"
        }
      )
    )
    File.write(File.join(@tmpdir, "CHANGELOG.md"), "## [Unreleased]\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member(
      "alpha",
      changelog: false,
      version_file: File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb")
    )
    workflow = described_class.new(command: "release", config: config, members: [member])

    expect(workflow.send(:family_changelog_env)).to include(
      "STRUCTUREDMERGE_DEV" => File.join(@tmpdir, "alpha")
    )
  end

  it "preserves explicitly selected local kettle-dev tooling for the shared changelog suite" do
    local_kettle_dev = File.join(@tmpdir, "kettle-dev-workspace")
    stub_env("KETTLE_DEV_DEV" => local_kettle_dev)
    write_release_config(
      changelog: {
        "mode" => "root",
        "path" => "CHANGELOG.md",
        "version_file" => "alpha/lib/alpha/version.rb"
      },
      release_env: {"KETTLE_DEV_DEV" => false}
    )
    File.write(File.join(@tmpdir, "CHANGELOG.md"), "## [Unreleased]\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member(
      "alpha",
      changelog: false,
      version_file: File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb")
    )
    workflow = described_class.new(command: "release", config: config, members: [member])

    expect(workflow.send(:family_changelog_env)).to include(
      "KETTLE_DEV_DEV" => local_kettle_dev
    )
  end

  it "passes accept mode through configured kettle-changelog family changelog commands" do
    write_release_config(
      family_changelog: {"enabled" => true, "command" => "bundle exec kettle-changelog"},
      changelog: {
        "mode" => "root",
        "path" => "CHANGELOG.md",
        "version_file" => "alpha/lib/alpha/version.rb"
      }
    )
    File.write(File.join(@tmpdir, "CHANGELOG.md"), "## [Unreleased]\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha", changelog: false, version_file: File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb"))

    workflow = described_class.new(command: "release", config: config, members: [member], publish: true)
    stub_standalone_kettle_changelog(workflow)
    results = workflow.results

    expect(results.first.command.first).to eq(RbConfig.ruby)
    expect(results.first.command[1]).to end_with("/exe/kettle-changelog")
    expect(results.first.command).to include("--yes")
    expect(results.first.command).not_to include("bundle", "exec")
  end

  it "does not duplicate accept mode for configured kettle-changelog family changelog commands" do
    write_release_config(
      family_changelog: {"enabled" => true, "command" => "bundle exec kettle-changelog --yes"},
      changelog: {
        "mode" => "root",
        "path" => "CHANGELOG.md",
        "version_file" => "alpha/lib/alpha/version.rb"
      }
    )
    File.write(File.join(@tmpdir, "CHANGELOG.md"), "## [Unreleased]\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha", changelog: false, version_file: File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb"))

    workflow = described_class.new(command: "release", config: config, members: [member], publish: true)
    stub_standalone_kettle_changelog(workflow)
    results = workflow.results

    expect(results.first.command.first).to eq(RbConfig.ruby)
    expect(results.first.command[1]).to end_with("/exe/kettle-changelog")
    expect(results.first.command).to include("--yes")
    expect(results.first.command).not_to include("bundle", "exec")
  end

  it "does not pass accept mode to kettle-changelog when accept mode is disabled" do
    write_release_config(
      family_changelog: {"enabled" => true, "command" => "bundle exec kettle-changelog"},
      changelog: {
        "mode" => "root",
        "path" => "CHANGELOG.md",
        "version_file" => "alpha/lib/alpha/version.rb"
      }
    )
    File.write(File.join(@tmpdir, "CHANGELOG.md"), "## [Unreleased]\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha", changelog: false, version_file: File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb"))

    workflow = described_class.new(command: "release", config: config, members: [member], publish: true, accept: false)
    stub_standalone_kettle_changelog(workflow)
    results = workflow.results

    expect(results.first.command.first).to eq(RbConfig.ruby)
    expect(results.first.command[1]).to end_with("/exe/kettle-changelog")
    expect(results.first.command).not_to include("bundle", "exec", "--yes")
  end

  it "falls back to a selected member version file for partial shared root releases" do
    write_release_config(
      family_changelog: {"enabled" => true, "command" => "bundle exec kettle-changelog"},
      changelog: {
        "mode" => "root",
        "path" => "CHANGELOG.md",
        "version_file" => "gems/tree_haver/lib/tree_haver/version.rb"
      }
    )
    File.write(File.join(@tmpdir, "CHANGELOG.md"), "## [Unreleased]\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member(
      "alpha",
      changelog: false,
      version_file: File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb")
    )

    results = described_class.new(command: "release", config: config, members: [member], publish: true).results

    expect(results.first).to be_ok
  end

  it "uses the selected member version file when a shared root version file is unset" do
    write_release_config(
      family_changelog: {"enabled" => true, "command" => "bundle exec kettle-changelog"},
      changelog: {"mode" => "root", "path" => "CHANGELOG.md"}
    )
    File.write(File.join(@tmpdir, "CHANGELOG.md"), "## [Unreleased]\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member(
      "alpha",
      changelog: false,
      version_file: File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb")
    )
    workflow = described_class.new(command: "release", config: config, members: [member], publish: true)

    expect(workflow.send(:family_changelog_member)).to eq(member)
    expect(workflow.send(:family_changelog_env).fetch("K_CHANGELOG_VERSION_FILE"))
      .to end_with("alpha/lib/alpha/version.rb")
  end

  it "rejects an out-of-selection shared version file when no selected member has one" do
    write_release_config(
      family_changelog: {"enabled" => true, "command" => "bundle exec kettle-changelog"},
      changelog: {
        "mode" => "root",
        "path" => "CHANGELOG.md",
        "version_file" => "gems/tree_haver/lib/tree_haver/version.rb"
      }
    )
    File.write(File.join(@tmpdir, "CHANGELOG.md"), "## [Unreleased]\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha", changelog: false)
    workflow = described_class.new(command: "release", config: config, members: [member], publish: true)

    expect { workflow.send(:family_changelog_member) }
      .to raise_error(Kettle::Family::Error, /shared root changelog release requires changelog.version_file/)
  end

  it "keeps the configured shared root version file when its member was released earlier" do
    write_release_config(
      family_changelog: {"enabled" => true, "command" => "bundle exec kettle-changelog"},
      changelog: {
        "mode" => "root",
        "path" => "CHANGELOG.md",
        "version_file" => "alpha/lib/alpha/version.rb"
      }
    )
    File.write(File.join(@tmpdir, "CHANGELOG.md"), "## [Unreleased]\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    anchor = ready_member(
      "alpha",
      changelog: false,
      version_file: File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb")
    )
    selected = ready_member("beta", changelog: false)
    kettle_jem = ready_member("kettle-jem")
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [selected, kettle_jem],
      family_members: [anchor, selected, kettle_jem],
      publish: true
    )

    expect(workflow.send(:family_changelog_member)).to eq(anchor)
    expect(workflow.send(:family_changelog_env).fetch("K_CHANGELOG_VERSION_FILE"))
      .to eq(File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb"))
  end

  it "plans releases across configured target branches" do
    write_release_config(target_branches: %w[r1_8-even-v0 r1_9-even-v2])
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member])
    allow(workflow).to receive(:rediscovered_selected_members).and_return([member])

    results = workflow.results

    expect(results.map(&:phase)).to eq(%w[
      release_checkout check published_version_check release_changelog release_build
      release_checkout check published_version_check release_changelog release_build
    ])
    expect(results.select { |result| result.phase == "release_checkout" }.map(&:command)).to eq([
      ["git", "checkout", "r1_8-even-v0"],
      ["git", "checkout", "r1_9-even-v2"]
    ])
  end

  it "applies a release resume step only to the first configured target branch" do
    write_release_config(
      publish_command: "bundle exec kettle-release",
      target_branches: %w[r1_8-even-v0 r1_9-even-v2]
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [member],
      publish: true,
      start_step: 10
    )
    allow(workflow).to receive(:rediscovered_selected_members).and_return([member])

    commands = workflow.results.select { |result| result.phase == "release_publish" }.map(&:command)

    expect(commands.first.to_s).to include("start_step=10")
    expect(commands.last.to_s).not_to include("start_step=")
  end

  it "uses a member-local changelog inside a shared-changelog monorepo" do
    write_release_config(
      changelog: {
        "mode" => "root",
        "path" => "CHANGELOG.md",
        "version_file" => "alpha/lib/alpha/version.rb"
      }
    )
    File.write(File.join(@tmpdir, "CHANGELOG.md"), "## [Unreleased]\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("kettle-jem", version_file: File.join(@tmpdir, "kettle-jem", "lib", "kettle", "jem", "version.rb"))

    workflow = described_class.new(command: "release", config: config, members: [member])

    expect(workflow.send(:release_env_for_member, member)).to include(
      "K_CHANGELOG_GEM_NAME" => "kettle-jem",
      "K_CHANGELOG_PATH" => File.join(member.root, "CHANGELOG.md"),
      "K_CHANGELOG_VERSION_FILE" => member.version_file
    )
    expect(Kettle::Family::ChangelogCheck.call(member: member, config: config)).to be_ok
  end

  it "starts configured target branch releases at the requested branch" do
    write_release_config(target_branches: %w[r1_8-even-v0 r1_9-even-v2 r2_0-even-v4])
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member], start_branch: "r1_9-even-v2")
    allow(workflow).to receive(:rediscovered_selected_members).and_return([member])

    results = workflow.results

    expect(results.select { |result| result.phase == "release_checkout" }.map(&:command)).to eq([
      ["git", "checkout", "r1_9-even-v2"],
      ["git", "checkout", "r2_0-even-v4"]
    ])
    expect(results.map(&:branch).uniq).to eq(%w[r1_9-even-v2 r2_0-even-v4])
  end

  it "passes kettle-release resume and local-ci options through release commands" do
    write_release_config(publish_command: "bundle exec kettle-release")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")

    results = described_class.new(
      command: "release",
      config: config,
      members: [member],
      publish: true,
      start_step: 10,
      skip_steps: "10",
      local_ci: true,
      continue_ci_failures: true,
      ci_workflows: "current,style.yml",
      skip_bundle_audit: true,
      skip_remotes: "cb",
      required_remotes: "origin"
    ).results

    expect(results.last.command).to eq(["sh", "-c", "bundle exec kettle-release --version=1.0.0 start_step=10 skip_steps=10 --ci-workflows=current,style.yml --local-ci --skip-bundle-audit --skip-remotes=cb --required-remotes=origin --yes --events"])
  end

  it "passes the appraisal-only skip through release commands" do
    write_release_config(publish_command: "bundle exec kettle-release")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")

    results = described_class.new(
      command: "release",
      config: config,
      members: [member],
      publish: true,
      skip_appraisals: true
    ).results

    expect(results.last.command.join(" ")).to include("--skip-appraisals")
  end

  it "records an explicit failed child release step for a member-scoped retry" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "release", config: config, members: [ready_member("alpha")], publish: true)
    state = {}
    handler = workflow.send(:release_event_line_handler, ready_member("alpha"), state: state)

    expect(handler.call(JSON.generate(type: "command_step", event_version: 1, phase: "release", index: 17, resume_step: 15, status: "failed"))).to be(true)
    expect(state).to eq(failed_step: 15)
  end

  it "does not treat a child command event index as a kettle-release resume step" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "release", config: config, members: [ready_member("alpha")], publish: true)
    state = {}
    handler = workflow.send(:release_event_line_handler, ready_member("alpha"), state: state)

    expect(handler.call(JSON.generate(type: "command_step", event_version: 1, phase: "release", index: 17, status: "failed"))).to be(true)
    expect(state).to be_empty
  end

  it "records the resume step from a failed ci_monitor event restart_hint" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "release", config: config, members: [ready_member("alpha")], publish: true)
    state = {}
    handler = workflow.send(:release_event_line_handler, ready_member("alpha"), state: state)

    expect(handler.call(JSON.generate(
      type: "ci_monitor",
      event_version: 1,
      action: "start",
      phase: "release",
      status: "started",
      restart_hint: "bundle exec kettle-release --start-step 10"
    ))).to be(true)
    expect(state).to be_empty

    expect(handler.call(JSON.generate(
      type: "ci_monitor",
      event_version: 1,
      action: "finish",
      phase: "release",
      status: "failed",
      restart_hint: "bundle exec kettle-release --start-step 10",
      reason: "Timed out after 300s waiting for GitHub Actions workflows to start"
    ))).to be(true)
    expect(state).to eq(failed_step: 10)
  end

  it "ignores non-failed ci_monitor events and summary input start_step" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "release", config: config, members: [ready_member("alpha")], publish: true)
    state = {}
    handler = workflow.send(:release_event_line_handler, ready_member("alpha"), state: state)

    expect(handler.call(JSON.generate(
      type: "ci_monitor",
      event_version: 1,
      action: "finish",
      phase: "release",
      status: "continued",
      restart_hint: "bundle exec kettle-release --start-step 10"
    ))).to be(true)
    expect(handler.call(JSON.generate(
      type: "diagnostic",
      event_version: 1,
      kind: "release_note",
      blocking: false,
      message: "hint: bundle exec kettle-release --start-step 10"
    ))).to be(true)
    expect(handler.call(JSON.generate(
      type: "summary",
      event_version: 1,
      start_step: 10,
      status: "failed",
      error_message: "git push failed"
    ))).to be(true)
    expect(state).to be_empty
  end

  it "records the resume step from failed summary error_message or blocking diagnostic and preserves earlier command_step resume_step" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "release", config: config, members: [ready_member("alpha")], publish: true)

    summary_state = {}
    summary_handler = workflow.send(:release_event_line_handler, ready_member("alpha"), state: summary_state)
    expect(summary_handler.call(JSON.generate(
      type: "summary",
      event_version: 1,
      status: "failed",
      error_message: "Workflow failed. Fix and restart with: bundle exec kettle-release --start-step=10"
    ))).to be(true)
    expect(summary_state).to eq(failed_step: 10)

    diagnostic_state = {}
    diagnostic_handler = workflow.send(:release_event_line_handler, ready_member("alpha"), state: diagnostic_state)
    expect(diagnostic_handler.call(JSON.generate(
      type: "diagnostic",
      event_version: 1,
      kind: "release_exit",
      blocking: true,
      message: "Restart with: bundle exec kettle-release start_step=10"
    ))).to be(true)
    expect(diagnostic_state).to eq(failed_step: 10)

    command_state = {}
    command_handler = workflow.send(:release_event_line_handler, ready_member("alpha"), state: command_state)
    expect(command_handler.call(JSON.generate(
      type: "command_step",
      event_version: 1,
      phase: "release",
      index: 8,
      resume_step: 15,
      status: "failed"
    ))).to be(true)
    expect(command_handler.call(JSON.generate(
      type: "summary",
      event_version: 1,
      status: "failed",
      error_message: "Command failed: bundle exec rake release"
    ))).to be(true)
    expect(command_state).to eq(failed_step: 15)
  end

  it "extracts a resume step from plain failure output without false positives from earlier non-failed NDJSON events" do
    ci_timeout = Kettle::Family::CommandResult.new(
      "kettle-paths",
      "release_publish",
      ["bundle", "exec", "kettle-release"],
      @tmpdir,
      1,
      false,
      "",
      "kettle-release: exited (status=1, msg=Timed out after 300s waiting for GitHub Actions workflows to start. Confirm GitHub Actions started, then restart this tool from CI validation with: bundle exec kettle-release --start-step 10)\n",
      1.0,
      false,
      "command failed"
    )
    expect(described_class.extract_release_resume_step(ci_timeout)).to eq(10)

    later_failure = Kettle::Family::CommandResult.new(
      "kettle-paths",
      "release_publish",
      ["bundle", "exec", "kettle-release"],
      @tmpdir,
      1,
      false,
      [
        "Checking...\r#{JSON.generate(type: "ci_monitor", event_version: 1, action: "start", phase: "release", status: "started", restart_hint: "bundle exec kettle-release --start-step 10")}",
        JSON.generate(type: "ci_monitor", event_version: 1, action: "finish", phase: "release", status: "ok", restart_hint: "bundle exec kettle-release --start-step 10"),
        JSON.generate(type: "summary", event_version: 1, start_step: 10, status: "failed", error_message: "git push failed")
      ].join("\n"),
      "kettle-release: exited (status=1, msg=git push failed)\n",
      1.0,
      false,
      "command failed"
    )
    expect(described_class.extract_release_resume_step(later_failure)).to be_nil
  end

  it "lets kettle-release own release lockfile normalization" do
    write_release_config(
      publish_command: "bundle exec kettle-release",
      release_normalize_lockfiles: true
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member], publish: true, execute: true)

    expect(workflow.send(:normalize_release_lockfiles?, member)).to be(false)
    expect(workflow.send(:release_phase_total, member)).to eq(4)
  end

  it "lets kettle-release normalize existing local path remotes before readiness" do
    write_release_config(publish_command: "bundle exec kettle-release")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    local_root = File.join(@tmpdir, "local-family")
    FileUtils.mkdir_p(File.join(local_root, "beta"))
    File.write(File.join(member.root, "Gemfile.lock"), "PATH\n  remote: #{File.join(local_root, "beta")}\n")

    results = described_class.new(
      command: "release",
      config: config,
      members: [member],
      publish: true
    ).results

    expect(results.map(&:phase)).to eq(%w[check published_version_check release_changelog release_publish])
    expect(results.first).to be_ok
  end

  it "does not elevate an ambient family root into a release graph" do
    local_root = File.join(@tmpdir, "gems")
    FileUtils.mkdir_p(File.join(local_root, "beta"))
    write_release_config(
      publish_command: "bundle exec kettle-release",
      release_env: {
        family_local_env_name => false,
        "KETTLE_DEV_DEV" => false
      },
      release_allowed_local_path_roots: [local_root]
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    File.write(File.join(member.root, "Gemfile.lock"), "PATH\n  remote: #{File.join(local_root, "beta")}\n")
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [member],
      publish: true,
      execute: true,
      env_overrides: {
        family_local_env_name => local_root,
        "KETTLE_DEV_DEV" => File.join(@tmpdir, "kettle-dev")
      }
    )

    expect(workflow.send(:release_allowed_local_path_roots)).to be_empty
    expect(workflow.send(:normalize_release_lockfiles?, member)).to be(false)
    memo = []
    workflow.send(:append_release_internal_checks, member: member, memo: memo)
    expect(memo.first).to be_ok
  end

  it "passes configured required release remotes through kettle-release commands" do
    write_release_config(
      publish_command: "bundle exec kettle-release",
      required_remotes: %w[origin github]
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")

    results = described_class.new(
      command: "release",
      config: config,
      members: [member],
      publish: true
    ).results

    expect(results.last.command).to eq(["sh", "-c", "bundle exec kettle-release --version=1.0.0 --required-remotes=origin,github --yes --events"])
  end

  it "delegates configured 1Password secrets to kettle-release by default" do
    write_release_config(
      publish_command: "bundle exec kettle-release",
      secrets: {
        "provider" => "1password",
        "cli" => "/opt/1Password/op",
        "item" => "Rubygems",
        "rubygems_otp_field" => "one-time password"
      }
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member], publish: true)
    workflow.instance_variable_set(:@gem_signing_password, "cached-secret")
    workflow.instance_variable_set(:@secrets_provider, Kettle::Family::Secrets::OnePassword.new(config.release_secrets))
    allow(workflow).to receive(:kettle_release_supports_direct_secrets?).and_return(true)

    results = workflow.results

    expect(results.last.command).to eq(["sh", "-c", "bundle exec kettle-release --version=1.0.0 --secrets-provider=1password --yes --events"])
    expect(results.last.command).not_to include("cached-secret")
    expect(results.last.command).not_to include("one-time password")
    release_env = workflow.send(:release_env)
    expect(release_env).to include(
      "KETTLE_RELEASE_SECRETS_PROVIDER" => "1password",
      "KETTLE_RELEASE_GEM_SIGNING_PASSPHRASE_SOURCE" => "cached",
      "KETTLE_RELEASE_GEM_SIGNING_PASSPHRASE" => "cached-secret",
      "KETTLE_RELEASE_1PASSWORD_CLI" => "/opt/1Password/op",
      "KETTLE_RELEASE_1PASSWORD_ITEM" => "Rubygems",
      "KETTLE_RELEASE_1PASSWORD_RUBYGEMS_OTP_FIELD" => "one-time password"
    )
  end

  it "does not create a family OTP coordinator for delegated kettle-release commands" do
    write_release_config(
      publish_command: "bundle exec kettle-release",
      secrets: {"provider" => "1password"}
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    provider = Kettle::Family::Secrets::OnePassword.new(config.release_secrets)
    workflow = described_class.new(command: "release", config: config, members: [member], publish: true, secrets_provider: provider)
    workflow.instance_variable_set(:@gem_signing_password, "cached-secret")

    runner = workflow.send(:release_command_runner)

    expect(runner.instance_variable_get(:@gem_signing_password)).to be_nil
    expect(runner.instance_variable_get(:@otp_coordinator)).to be_nil
  end

  it "disables child stdin forwarding when the family secrets broker owns prompts under kettle-release --yes" do
    write_release_config(
      publish_command: "bundle exec kettle-release",
      secrets: {"provider" => "1password"}
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    provider = Kettle::Family::Secrets::OnePassword.new(config.release_secrets)
    prompter = Kettle::Family::Secrets::TerminalPrompter.new(input: StringIO.new, output: StringIO.new, remind_every: nil)
    broker = instance_double(Kettle::Family::Secrets::Broker, path: File.join(@tmpdir, "secrets.sock"))

    workflow = described_class.new(command: "release", config: config, members: [member], publish: true, accept: true, secrets_provider: provider)
    workflow.instance_variable_set(:@release_secrets_broker, broker)
    workflow.instance_variable_set(:@release_secrets_prompter, prompter)

    runner = workflow.send(:release_command_runner)

    expect(runner.instance_variable_get(:@forward_stdin)).to be(false)
    expect(runner.instance_variable_get(:@stdin_gate)).to eq(prompter)

    manual_workflow = described_class.new(command: "release", config: config, members: [member], publish: true, accept: false, secrets_provider: provider)
    manual_workflow.instance_variable_set(:@release_secrets_broker, broker)
    manual_workflow.instance_variable_set(:@release_secrets_prompter, prompter)

    manual_runner = manual_workflow.send(:release_command_runner)

    expect(manual_runner.instance_variable_get(:@forward_stdin)).to be(true)
    expect(manual_runner.instance_variable_get(:@stdin_gate)).to eq(prompter)
  end

  it "uses one family-owned secrets broker for delegated kettle-release commands" do
    write_release_config(
      publish_command: "bundle exec kettle-release",
      secrets: {"provider" => "1password"}
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "release", config: config, members: [ready_member("alpha")], publish: true)
    broker = instance_double(Kettle::Family::Secrets::Broker, path: File.join(@tmpdir, "secrets.sock"))
    workflow.instance_variable_set(:@release_secrets_broker, broker)
    workflow.instance_variable_set(:@gem_signing_password, "cached-secret")
    workflow.instance_variable_set(:@secrets_provider, Kettle::Family::Secrets::OnePassword.new(config.release_secrets))

    command = workflow.send(:append_kettle_release_args, ["bundle", "exec", "kettle-release"])

    expect(command).to include("--secrets-provider=family")
    expect(workflow.send(:release_env)).to include(
      "KETTLE_RELEASE_SECRETS_PROVIDER" => "family",
      "KETTLE_RELEASE_SECRETS_BROKER" => broker.path,
      "KETTLE_RELEASE_GEM_SIGNING_PASSPHRASE" => "cached-secret"
    )
  end

  it "passes the discovered member version to kettle-release" do
    write_release_config(publish_command: "bundle exec kettle-release")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member], publish: true)

    command = workflow.send(:append_kettle_release_args, ["bundle", "exec", "kettle-release"], member: member)

    expect(command).to include("--version=#{member.version}")
  end

  it "applies fast recovery only to the named release member" do
    write_release_config(publish_command: "bundle exec kettle-release")
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha")
    beta = ready_member("beta")
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [alpha, beta],
      family_members: [alpha, beta],
      publish: true,
      fast_recovery: "skip-ci",
      fast_recovery_members: "alpha"
    )

    alpha_command = workflow.send(:release_command_for, alpha)
    beta_command = workflow.send(:release_command_for, beta)

    expect(alpha_command.to_s).to include("start_step=11")
    expect(beta_command.to_s).not_to include("start_step=")
  end

  it "supports retrying CI as a named fast recovery mode" do
    write_release_config(publish_command: "bundle exec kettle-release")
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha")
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [alpha],
      publish: true,
      fast_recovery: "retry-ci"
    )

    expect(workflow.send(:release_command_for, alpha).to_s).to include("start_step=10")
  end

  it "skips remote CI for every selected member without skipping release preparation" do
    write_release_config(publish_command: "bundle exec kettle-release")
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha")
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [alpha],
      publish: true,
      skip_ci: true
    )

    command = workflow.send(:release_command_for, alpha)

    expect(command.to_s).to include("skip_steps=10")
    expect(command.to_s).not_to include("start_step=")
  end

  it "merges configured and generated child release skip steps" do
    write_release_config(
      publish_command: "bundle exec kettle-release skip_steps=1"
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [alpha], publish: true, skip_ci: true)

    command = workflow.send(:release_command_for, alpha).to_s

    expect(command.scan("skip_steps=").length).to eq(1)
    expect(command).to include("skip_steps=1,10")
  end

  it "still cuts the changelog of an independent-series member that rides the shared cohort" do
    write_release_config(
      publish_command: "bundle exec kettle-release",
      family_changelog: {"enabled" => true, "command" => "bundle exec kettle-changelog"},
      aggregate_validation: {"enabled" => true},
      version_series: {"independent_members" => ["kettle-jem"]},
      family: {"name" => "example", "mode" => "monorepo", "members_root" => "gems"},
      changelog: {"mode" => "root", "path" => "CHANGELOG.md", "version_file" => "alpha/lib/alpha/version.rb"}
    )
    File.write(File.join(@tmpdir, "CHANGELOG.md"), "## [Unreleased]\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha", changelog: false, version: "7.1.6", version_file: File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb"))
    kettle_jem = ready_member("kettle-jem", version: "7.1.13")
    workflow = described_class.new(command: "release", config: config, members: [alpha, kettle_jem], publish: true)

    expect(workflow.send(:release_command_for, alpha).to_s).to include("--skip-changelog")
    expect(workflow.send(:release_command_for, kettle_jem).to_s).not_to include("--skip-changelog")
  end

  it "uses the shared-version cohort for aggregate validation and release" do
    write_release_config(
      publish_command: "bundle exec kettle-release",
      family_changelog: {"enabled" => true, "command" => "bundle exec kettle-changelog"},
      aggregate_validation: {"enabled" => true, "exclude_members" => ["kettle-jem"]},
      family: {"name" => "example", "mode" => "monorepo", "members_root" => "gems"},
      changelog: {
        "mode" => "root",
        "path" => "CHANGELOG.md",
        "version_file" => "alpha/lib/alpha/version.rb"
      }
    )
    File.write(File.join(@tmpdir, "CHANGELOG.md"), "## [Unreleased]\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha", changelog: false, version: "7.1.6", version_file: File.join(@tmpdir, "alpha", "lib", "alpha", "version.rb"))
    beta = ready_member("beta", changelog: false, version: "7.1.6")
    kettle_jem = ready_member("kettle-jem", version: "7.1.13")
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta, kettle_jem], publish: true)

    expect(workflow.send(:release_command_for, alpha).to_s).to include("skip_steps=4", "--skip-changelog")
    expect(workflow.send(:release_command_for, alpha).to_s).not_to include("skip_steps=4,10")
    expect(workflow.send(:release_env_for_member, alpha)).to include("KETTLE_RELEASE_FAMILY_CI_MODE" => "validation")

    expect(workflow.send(:release_command_for, beta).to_s).to include("skip_steps=4,10", "--skip-changelog")
    expect(workflow.send(:release_env_for_member, beta)).to include("KETTLE_RELEASE_FAMILY_CI_MODE" => "member")

    expect(workflow.send(:release_command_for, kettle_jem).to_s).not_to include("skip_steps=4")
    expect(workflow.send(:release_command_for, kettle_jem).to_s).not_to include("--skip-changelog")
    expect(workflow.send(:release_env_for_member, kettle_jem)).not_to have_key("KETTLE_RELEASE_FAMILY_CI_MODE")
    expect(workflow.send(:release_env_for_member, alpha)).to include("KETTLE_RELEASE_SKIP_GITHUB_RELEASE" => "true")
    expect(workflow.send(:release_env_for_member, kettle_jem)).not_to have_key("KETTLE_RELEASE_SKIP_GITHUB_RELEASE")

    aggregate_result = workflow.send(:aggregate_monorepo_github_release, workflow.send(:aggregate_release_members))

    expect(aggregate_result).to be_ok
    expect(aggregate_result.command).to include("--events", "--release-version", "7.1.6")
  end

  it "collects aggregate assets from the full shared cohort during a partial release resume" do
    write_release_config(
      family_changelog: {"enabled" => true, "command" => "bundle exec kettle-changelog"},
      aggregate_validation: {"enabled" => true, "exclude_members" => ["kettle-jem"]},
      changelog: {"mode" => "root", "path" => "CHANGELOG.md", "version_file" => "alpha/lib/alpha/version.rb"}
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha", version: "7.1.6")
    beta = ready_member("beta", version: "7.1.6")
    kettle_jem = ready_member("kettle-jem", version: "7.1.13")
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [beta, kettle_jem],
      family_members: [alpha, beta, kettle_jem],
      publish: true
    )

    expect(workflow.send(:aggregate_release_members)).to eq([beta])
    expect(workflow.send(:aggregate_github_release_members)).to eq([alpha, beta])
  end

  it "runs the closing full-cohort aggregate GitHub release on an execute resume" do
    write_release_config(
      family: {"name" => "example", "mode" => "monorepo", "members_root" => "gems"},
      family_changelog: {"enabled" => true, "command" => "bundle exec kettle-changelog"},
      aggregate_validation: {"enabled" => true, "exclude_members" => ["kettle-jem"]},
      changelog: {"mode" => "root", "path" => "CHANGELOG.md", "version_file" => "alpha/lib/alpha/version.rb"}
    )
    File.write(File.join(@tmpdir, "CHANGELOG.md"), "## [Unreleased]\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha", version: "7.1.6")
    beta = ready_member("beta", version: "7.1.6")
    kettle_jem = ready_member("kettle-jem", version: "7.1.13")
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [beta, kettle_jem],
      family_members: [alpha, beta, kettle_jem],
      execute: true,
      publish: true
    )
    published = Kettle::Family::CommandResult.new("beta", "release_publish", ["internal"], beta.root, 0, true, "", "", 0.0, false, nil)
    aggregate = Kettle::Family::CommandResult.new("example", "aggregate_github_release", ["internal"], @tmpdir, 0, true, "", "", 0.0, false, nil)

    allow(workflow).to receive_messages(
      release_preflight_results: [],
      release_dependency_floor_reconciliation_results: [],
      release_member_results: [published]
    )
    allow(workflow).to receive(:aggregate_monorepo_github_release).and_return(aggregate)

    expect(workflow.results.last).to eq(aggregate)
    expect(workflow).to have_received(:aggregate_monorepo_github_release).with([alpha, beta])
  end

  it "skips the closing aggregate on an execute run without publish" do
    write_release_config(
      family: {"name" => "example", "mode" => "monorepo", "members_root" => "gems"},
      family_changelog: {"enabled" => true, "command" => "bundle exec kettle-changelog"},
      aggregate_validation: {"enabled" => true, "exclude_members" => ["kettle-jem"]},
      changelog: {"mode" => "root", "path" => "CHANGELOG.md", "version_file" => "alpha/lib/alpha/version.rb"}
    )
    File.write(File.join(@tmpdir, "CHANGELOG.md"), "## [Unreleased]\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha", version: "7.1.6")
    beta = ready_member("beta", version: "7.1.6")
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [beta],
      family_members: [alpha, beta],
      execute: true
    )
    built = Kettle::Family::CommandResult.new("beta", "release_build", ["internal"], beta.root, 0, true, "", "", 0.0, false, nil)

    allow(workflow).to receive_messages(
      release_preflight_results: [],
      release_dependency_floor_reconciliation_results: [],
      release_member_results: [built]
    )
    expect(workflow).not_to receive(:aggregate_monorepo_github_release)

    expect(workflow.results.last).to eq(built)
  end

  it "rejects fast recovery members that are not selected" do
    write_release_config(publish_command: "bundle exec kettle-release")
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha")
    beta = ready_member("beta")

    expect {
      described_class.new(
        command: "release",
        config: config,
        members: [alpha],
        family_members: [alpha, beta],
        publish: true,
        fast_recovery: "skip-ci",
        fast_recovery_members: "beta"
      )
    }.to raise_error(Kettle::Family::Error, /must be selected/)
  end

  it "delegates secrets to kettle-release when the publish command explicitly includes a secrets provider" do
    write_release_config(
      publish_command: "bundle exec kettle-release --secrets-provider=1password",
      secrets: {
        "provider" => "1password",
        "item" => "Rubygems"
      }
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member], publish: true)
    workflow.instance_variable_set(:@gem_signing_password, "cached-secret")
    workflow.instance_variable_set(:@secrets_provider, Kettle::Family::Secrets::OnePassword.new(config.release_secrets))
    allow(workflow).to receive(:kettle_release_supports_direct_secrets?).and_return(true)

    results = workflow.results

    expect(results.last.command).to eq(["sh", "-c", "bundle exec kettle-release --secrets-provider=1password --version=1.0.0 --yes --events"])
    expect(results.last.command).not_to include("cached-secret")
    expect(workflow.send(:release_env)).to include(
      "KETTLE_RELEASE_SECRETS_PROVIDER" => "1password",
      "KETTLE_RELEASE_GEM_SIGNING_PASSPHRASE_SOURCE" => "cached",
      "KETTLE_RELEASE_GEM_SIGNING_PASSPHRASE" => "cached-secret"
    )
  end

  it "does not pass --yes to kettle-release when accept mode is disabled" do
    write_release_config(publish_command: "bundle exec kettle-release")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")

    results = described_class.new(
      command: "release",
      config: config,
      members: [member],
      publish: true,
      accept: false
    ).results

    expect(results.last.command).to eq(["sh", "-c", "bundle exec kettle-release --version=1.0.0 --events"])
  end

  it "rejects unsafe ci workflow subset values before building release commands" do
    write_release_config(publish_command: "bundle exec kettle-release")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")

    expect {
      described_class.new(
        command: "release",
        config: config,
        members: [member],
        publish: true,
        ci_workflows: "current; echo injected"
      ).results
    }.to raise_error(Kettle::Family::Error, /invalid --ci-workflows value/)
  end

  it "rejects unsafe release remote skip values before building release commands" do
    write_release_config(publish_command: "bundle exec kettle-release")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")

    expect {
      described_class.new(
        command: "release",
        config: config,
        members: [member],
        publish: true,
        skip_remotes: "cb; echo injected"
      ).results
    }.to raise_error(Kettle::Family::Error, /invalid --skip-remotes value/)
  end

  it "passes bundle audit skip through release command environment" do
    write_release_config(publish_command: "bundle exec kettle-release")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\n")

    results = described_class.new(
      command: "release",
      config: config,
      members: [member],
      publish: true,
      skip_bundle_audit: true
    ).results

    expect(results.last.command).to include("KETTLE_DEV_SKIP_BUNDLE_AUDIT=true")
  end

  it "passes remote skip list through release command environment" do
    write_release_config(publish_command: "bundle exec kettle-release")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\n")

    results = described_class.new(
      command: "release",
      config: config,
      members: [member],
      publish: true,
      skip_remotes: "cb"
    ).results

    expect(results.last.command).to include("K_RELEASE_SKIP_REMOTES=cb")
  end

  it "disables noisy Bundler, debug, and implicit family-local environment for release commands" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\nDEBUG = \"true\"\n")

    results = described_class.new(command: "release", config: config, members: [member]).results

    release_command = results.find { |result| result.phase == "release_build" }.command
    expected_release_tokens = [
      "KETTLE_FAMILY_CONFIG=#{File.join(@tmpdir, ".kettle", "family.yml")}",
      "BUNDLE_QUIET=true",
      "BUNDLE_DEBUG=false",
      "BUNDLER_DEBUG=false",
      "BUNDLE_VERBOSE=false",
      "BUNDLE_SUPPRESS_INSTALL_USING_MESSAGES=true"
    ]
    if Gem.win_platform?
      expect(release_command).to include(Kettle::Family::CommandRunner::WINDOWS_ENV_EXEC_SCRIPT)
      expect(release_command).to include("DEBUG", "DEBUG_RESOLVER")
      expected_release_tokens.each { |token| expect(release_command).to include(token) }
    else
      expect(release_command).to include(*expected_release_tokens, "-u", "DEBUG", "-u", "DEBUG_RESOLVER")
    end
    expect(release_command).not_to include(
      "#{family_local_env_name}=#{@tmpdir}",
      "DEBUG=true",
      "DEBUG=false",
      "BUNDLE_DEBUG=true",
      "BUNDLER_DEBUG=true",
      "BUNDLE_VERBOSE=true",
      "DEBUG_RESOLVER=true",
      "DEBUG_RESOLVER=false"
    )
  end

  it "does not allow a sibling local environment without a release graph contract" do
    write_release_config(release_env: {family_local_env_name => @tmpdir})
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\n")

    results = described_class.new(command: "release", config: config, members: [member]).results

    release_command = results.find { |result| result.phase == "release_build" }.command
    expect(release_command).to include("#{family_local_env_name}=false")
  end

  it "keeps local kettle-dev tooling available to member release commands" do
    local_kettle_dev = File.join(@tmpdir, "kettle-dev-workspace")
    FileUtils.mkdir_p(File.join(local_kettle_dev, "kettle-dev"))
    File.write(File.join(local_kettle_dev, "kettle-dev", "Gemfile"), "source 'https://gem.coop'\n")
    stub_env("KETTLE_DEV_DEV" => local_kettle_dev)
    write_release_config(
      publish_command: "bundle exec kettle-release",
      release_env: {"KETTLE_DEV_DEV" => false}
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member], publish: true)

    expect(workflow.send(:release_env_for_member, member)).to include(
      "KETTLE_DEV_DEV" => local_kettle_dev,
      "BUNDLE_GEMFILE" => File.join(local_kettle_dev, "kettle-dev", "Gemfile")
    )
  end

  it "launches sibling member releases from the member's own environment in release mode" do
    File.write(File.join(@tmpdir, "Gemfile"), "source 'https://gem.coop'\n")
    write_release_config(publish_command: "bundle exec kettle-release")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member], publish: true)

    # The family root Gemfile is the version-managed home for the release
    # tool: children execute kettle-release from it, so a stale member
    # worktree lock can never resolve an ancient kettle-release.
    expect(workflow.send(:release_env_for_member, member)).to include(
      "BUNDLE_GEMFILE" => File.join(@tmpdir, "Gemfile")
    )
    expect(workflow.send(:release_bootstrap_execution_profile).name).to eq(:release_bootstrap)
  end

  it "shrinks the family-local release environment after selected dependencies complete" do
    write_release_config(
      release_env: {family_local_env_name => @tmpdir}
    )
    File.write(
      File.join(@tmpdir, ".kettle-family.yml"),
      YAML.load_file(File.join(@tmpdir, ".kettle-family.yml")).merge(
        "release" => {
          "env" => {family_local_env_name => @tmpdir},
          "local_path_strategy" => "waves"
        }
      ).to_yaml
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha", dependencies: ["beta"])
    beta = ready_member("beta")
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [beta, alpha],
      env_overrides: {family_local_env_name => @tmpdir}
    )

    expect(workflow.send(:release_env_for_member, alpha)).to include(family_local_env_name => @tmpdir)

    workflow.instance_variable_set(:@release_completed_member_names, ["beta"])

    expect(workflow.send(:release_env_for_member, alpha)).to include(family_local_env_name => "false")
  end

  it "uses released paths for dependencies outside the selected release set" do
    write_release_config(
      release_env: {family_local_env_name => @tmpdir}
    )
    File.write(
      File.join(@tmpdir, ".kettle-family.yml"),
      YAML.load_file(File.join(@tmpdir, ".kettle-family.yml")).merge(
        "release" => {
          "env" => {family_local_env_name => @tmpdir},
          "local_path_strategy" => "waves"
        }
      ).to_yaml
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha", dependencies: ["released-dependency"])
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [member],
      env_overrides: {family_local_env_name => @tmpdir}
    )

    expect(workflow.send(:release_env_for_member, member)).to include(family_local_env_name => "false")
  end

  it "preserves release debug environment when debug is enabled" do
    write_release_config(
      release_env: {
        "DEBUG" => "true",
        "BUNDLE_DEBUG" => "true",
        "BUNDLER_DEBUG" => "true",
        "BUNDLE_VERBOSE" => "true",
        "DEBUG_RESOLVER" => "true"
      }
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\nDEBUG = \"false\"\n")

    results = described_class.new(command: "release", config: config, members: [member], debug: true).results

    release_command = results.find { |result| result.phase == "release_build" }.command
    expect(release_command).to include(
      "DEBUG=true",
      "BUNDLE_DEBUG=true",
      "BUNDLER_DEBUG=true",
      "BUNDLE_VERBOSE=true",
      "DEBUG_RESOLVER=true"
    )
  end

  it "prompts once for gem signing before executed build releases" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = signed_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member], execute: true)
    allow(workflow).to receive(:prompt_for_gem_signing_password)

    workflow.results

    expect(workflow).to have_received(:prompt_for_gem_signing_password).once
  end

  it "uses the cached gem signing password for executed build prompts" do
    write_release_config(
      build_command: [
        RbConfig.ruby,
        "-e",
        "print 'Enter PEM pass phrase:'; $stdout.flush; exit(STDIN.gets&.chomp == 'secret' ? 0 : 1)"
      ]
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = signed_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member], execute: true)
    allow(workflow).to receive(:prompt_for_gem_signing_password) do
      workflow.instance_variable_set(:@gem_signing_password, "secret")
    end

    results = workflow.results

    expect(results).to all(be_ok)
    expect(results.last.stdout).to include("Enter PEM pass phrase:")
  end

  it "uses a configured secrets provider for the gem signing password" do
    write_release_config(
      build_command: [
        RbConfig.ruby,
        "-e",
        "print 'Enter PEM pass phrase:'; $stdout.flush; exit(STDIN.gets&.chomp == 'secret' ? 0 : 1)"
      ]
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = signed_member("alpha")
    provider = instance_double(Kettle::Family::Secrets::Provider, gem_signing_passphrase: "secret")
    workflow = described_class.new(command: "release", config: config, members: [member], execute: true, secrets_provider: provider)

    results = workflow.results

    expect(results).to all(be_ok)
    expect(provider).to have_received(:gem_signing_passphrase).once
  end

  it "authorizes configured release secrets during the first release preflight phase" do
    write_release_config(
      publish_command: [RbConfig.ruby, "-e", "puts 'publish'"],
      secrets: {
        "provider" => "1password",
        "item" => "Rubygems"
      }
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    provider = Kettle::Family::Secrets::OnePassword.new(config.release_secrets)
    progress = StringIO.new
    allow(progress).to receive(:tty?).and_return(true)
    workflow = described_class.new(command: "release", config: config, members: [member], execute: true, publish: true, secrets_provider: provider, progress_io: progress)
    allow(provider).to receive(:authorize!).and_return("secret")
    allow(workflow).to receive(:released_version?).and_return(false)

    results = workflow.results

    expect(results).to all(be_ok)
    expect(provider).to have_received(:authorize!).once
    expect(progress.string).to include("release preflight 4 phases:")
    expect(progress.string).to include("preflight")
    expect(progress.string).to include(">.>.>.>.")
    expect(progress.string).to include("ok")
    expect(progress.string).not_to include("[release preflight] (1/3) > secrets provider authorization")
    expect(progress.string).not_to include("[release preflight] . secrets provider authorization")
    expect(progress.string).not_to include("release preflight summary")
  end

  it "stops release execution when configured release secret authorization fails" do
    write_release_config(
      publish_command: [RbConfig.ruby, "-e", "abort 'should not publish'"],
      secrets: {
        "provider" => "1password",
        "item" => "Rubygems"
      }
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    unselected_member = ready_member("kettle-dev")
    member = ready_member("kettle-family")
    provider = Kettle::Family::Secrets::OnePassword.new(config.release_secrets)
    progress = StringIO.new
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [member],
      family_members: [unselected_member, member],
      execute: true,
      publish: true,
      secrets_provider: provider,
      progress_io: progress
    )
    allow(provider).to receive(:authorize!).and_raise(Kettle::Family::Error, "not signed in")

    results = workflow.results

    expect(results.map(&:phase)).to eq(["secrets_provider_authorization"])
    expect(results.first).not_to be_ok
    expect(results.first.member_name).to eq("kettle-family")
    expect(results.first.workdir).to eq(member.root)
    expect(results.first.stderr).to eq("not signed in")
    expect(progress.string).to include("[preflight]   (1/4)")
    expect(progress.string).to include("F secrets provider authorization")
    expect(progress.string).not_to include("release preflight summary")
  end

  it "runs release preflight without progress output when progress rendering is disabled" do
    write_release_config(build_command: [RbConfig.ruby, "-e", "puts 'build'"])
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member], execute: true)

    results = workflow.results

    expect(results.map(&:phase)).to eq(%w[check published_version_check release_changelog release_build])
    expect(results).to all(be_ok)
  end

  it "validates action pins once in preflight and skips GHA pin checks in delegated releases" do
    fake_bin = File.join(@tmpdir, "fake-bin")
    FileUtils.mkdir_p(fake_bin)
    fake_executable = File.join(fake_bin, "kettle-gha-pins")
    File.write(fake_executable, <<~RUBY)
      #!/usr/bin/env ruby
      require "json"

      if ARGV.include?("--list")
        puts JSON.generate("schema_version" => 1, "repositories" => ["actions/checkout"])
      elsif ARGV.include?("--review")
        puts JSON.generate("mode" => "review", "repositories" => [{"repository" => "actions/checkout"}])
      elsif ARGV.include?("--check")
        exit(ARGV.include?("--upgrade") && ARGV.include?("major") && ARGV.include?("--offline") ? 0 : 2)
      else
        exit 0
      end
    RUBY
    FileUtils.chmod("u+x", fake_executable)
    write_release_config(publish_command: "bundle exec kettle-release")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [member],
      execute: true,
      publish: true,
      commit: false,
      gem_signing_password: "secret",
      env_overrides: {"PATH" => prepend_path(fake_bin)}
    )
    allow(workflow).to receive(:installed_gem_executable).with("kettle-gha-pins", "kettle-gha-pins").and_return(fake_executable)

    results = workflow.send(:release_preflight_gha_sha_pins_results)

    expect(results.map(&:phase)).to eq(%w[gha_sha_pins_list gha_sha_pins_review gha_sha_pins_check])
    expect(results).to all(be_ok)
    expect(results.first.command.first).to eq(RbConfig.ruby)
    expect(results.first.command).not_to include("bundle", "exec")
    expect(results.last.command).to include("--check", "--upgrade", "major", "--offline")
    expect(results.map(&:log_path)).to all(start_with(File.join(@tmpdir, "tmp", "kettle-family")))
    expect(results.map(&:log_path)).to all(satisfy { |path| File.file?(path) })
    expect(workflow.send(:release_preflight_results)).to be_empty
    expect(workflow.send(:release_env_for_member, member)).to include(
      "KETTLE_PRE_RELEASE_SKIP_GHA_SHA_PINS" => "true",
      "KETTLE_PRE_RELEASE_GHA_SHA_PINS_OFFLINE" => "true"
    )
  end

  it "blocks release preflight before wave 1 when a later member has outdated GHA SHA pins" do
    fake_bin = File.join(@tmpdir, "fake-bin")
    FileUtils.mkdir_p(fake_bin)
    fake_executable = File.join(fake_bin, "kettle-gha-pins")
    File.write(fake_executable, <<~RUBY)
      #!/usr/bin/env ruby
      require "json"

      member = File.basename(Dir.pwd)
      if ARGV.include?("--list")
        repos = (member == "beta") ? ["actions/checkout"] : []
        puts JSON.generate("schema_version" => 1, "repositories" => repos, "pins" => [])
      elsif ARGV.include?("--review")
        puts JSON.generate("mode" => "review", "repositories" => [{"repository" => "actions/checkout"}])
      elsif ARGV.include?("--check")
        puts "Outdated pins (1):"
        puts "Recommended fix: kettle-gha-pins --commit --push --upgrade major"
        exit 1
      end
    RUBY
    FileUtils.chmod("u+x", fake_executable)
    write_release_config(publish_command: "bundle exec kettle-release")
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha")
    beta = ready_member("beta")
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [alpha, beta],
      execute: true,
      publish: true,
      commit: false,
      gem_signing_password: "secret",
      env_overrides: {"PATH" => prepend_path(fake_bin)}
    )
    allow(workflow).to receive(:installed_gem_executable).with("kettle-gha-pins", "kettle-gha-pins").and_return(fake_executable)

    results = workflow.send(:release_preflight_results)

    expect(results.map { |entry| [entry.member_name, entry.phase, entry.ok?] }).to eq([
      ["alpha", "gha_sha_pins_list", true],
      ["beta", "gha_sha_pins_list", true],
      ["alpha", "gha_sha_pins_review", true],
      ["beta", "gha_sha_pins_check", false]
    ])
    expect(results.last.stdout).to include("Recommended fix: kettle-gha-pins --commit --push --upgrade major")
  end

  it "still checks GHA SHA pins offline during preflight when KETTLE_PRE_RELEASE_GHA_SHA_PINS_OFFLINE is true" do
    fake_bin = File.join(@tmpdir, "fake-bin")
    FileUtils.mkdir_p(fake_bin)
    fake_executable = File.join(fake_bin, "kettle-gha-pins")
    File.write(fake_executable, <<~RUBY)
      #!/usr/bin/env ruby
      require "json"

      if ARGV.include?("--list")
        puts JSON.generate("schema_version" => 1, "repositories" => ["actions/checkout"])
      elsif ARGV.include?("--review")
        warn "unexpected live review"
        exit 9
      elsif ARGV.include?("--check")
        exit(ARGV.include?("--offline") ? 0 : 2)
      end
    RUBY
    FileUtils.chmod("u+x", fake_executable)
    write_release_config(publish_command: "bundle exec kettle-release")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [member],
      execute: true,
      publish: true,
      commit: false,
      gem_signing_password: "secret",
      env_overrides: {
        "PATH" => prepend_path(fake_bin),
        "KETTLE_PRE_RELEASE_GHA_SHA_PINS_OFFLINE" => "true"
      }
    )
    allow(workflow).to receive(:installed_gem_executable).with("kettle-gha-pins", "kettle-gha-pins").and_return(fake_executable)

    results = workflow.send(:release_preflight_gha_sha_pins_results)

    expect(results.map(&:phase)).to eq(%w[gha_sha_pins_list gha_sha_pins_check])
    expect(results).to all(be_ok)
    expect(workflow.send(:release_env_for_member, member)).to include(
      "KETTLE_PRE_RELEASE_SKIP_GHA_SHA_PINS" => "true",
      "KETTLE_PRE_RELEASE_GHA_SHA_PINS_OFFLINE" => "true"
    )
  end

  it "renders a singular release preflight phase heading" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    progress = StringIO.new
    workflow = described_class.new(command: "release", config: config, members: [ready_member("alpha")], execute: true, progress_io: progress)

    progress_renderer = workflow.send(:start_release_preflight_progress, [{label: "check", method: :release_preflight_branch_checkout_dirty_results}])
    progress_renderer.start

    expect(progress.string).to include("release preflight 1 phase:")
  end

  it "passes the cached gem signing password to member-local branch workflows" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = signed_member("alpha")
    member_config_path = File.join(member.root, ".kettle-family.yml")
    File.write(member_config_path, <<~YAML)
      release:
        target_branches:
          - r1
          - r2
    YAML
    member_config = Kettle::Family::Config.load(root: member.root, path: member_config_path)
    workflow = described_class.new(command: "release", config: config, members: [member])
    workflow.instance_variable_set(:@gem_signing_password, "secret")

    child = workflow.send(:member_local_workflow, member: member, member_config: member_config)

    expect(child.instance_variable_get(:@gem_signing_password)).to eq("secret")
  end

  it "normalizes release lockfiles with local path env disabled before readiness" do
    write_release_config(
      build_command: [RbConfig.ruby, "-e", "puts 'build'"],
      template: {
        "normalize_lockfiles" => true,
        "normalize_lockfiles_command" => %w[bundle update nomono --bundler]
      }
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\nSTRUCTUREDMERGE_DEV = \"true\"\n")

    results = described_class.new(command: "release", config: config, members: [member]).results

    expect(results.map(&:phase)).to eq(%w[
      release_normalize_lockfiles
      commit_normalized_lockfiles
      check
      published_version_check
      release_changelog
      release_build
    ])
    if Gem.win_platform?
      expect(results.first.command).to start_with(
        "mise", "exec", "-C", member.root, "--", "ruby", "--disable=rubyopt", "-e",
        Kettle::Family::CommandRunner::WINDOWS_ENV_EXEC_SCRIPT
      )
    else
      expect(results.first.command).to start_with("mise", "exec", "-C", member.root, "--", "env")
    end
    expect(results.first.command).to include(
      "#{family_local_env_name}=false",
      "KETTLE_FAMILY_CONFIG=#{File.join(@tmpdir, ".kettle", "family.yml")}"
    )
    expect(results.first.command).not_to include("#{family_local_env_name}=#{@tmpdir}")
    expect(results.first.command.last(4)).to eq(%w[bundle update nomono --bundler])
  end

  it "auto-normalizes local path lockfiles before release readiness" do
    write_release_config(build_command: [RbConfig.ruby, "-e", "puts 'build'"])
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    File.write(File.join(member.root, "Gemfile.lock"), "PATH\n  remote: #{@tmpdir}/beta\n")

    results = described_class.new(
      command: "release",
      config: config,
      members: [member],
      execute: true,
      commit: false,
      env_overrides: fake_bundle_env
    ).results

    expect(results.map(&:phase)).to eq(%w[
      release_normalize_lockfiles
      release_bundle_install
      check
      published_version_check
      release_changelog
      release_build
    ])
    expect(results.first.command).to eq(["sh", "-c", Kettle::Family::Config::DEFAULT_NORMALIZE_LOCKFILES_COMMAND])
    expect(File.read(File.join(member.root, "Gemfile.lock"))).not_to include("PATH")
    expect(results).to all(be_ok)
  end

  it "recognizes drive-absolute local path lockfile remotes" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    File.write(File.join(member.root, "Gemfile.lock"), <<~LOCK)
      PATH
        remote: C:/workspace/dependency
        specs:
          dependency (1.0.0)
    LOCK
    workflow = described_class.new(command: "release", config: config, members: [member])

    expect(workflow.send(:release_lockfile_has_local_path_remote?, member)).to be(true)
  end

  it "skips dry-run release readiness when lockfiles require normalization first" do
    write_release_config(build_command: [RbConfig.ruby, "-e", "puts 'build'"])
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    external_root = File.join(Dir.home, ".cache", "kettle-family-spec-external")
    File.write(File.join(member.root, "Gemfile.lock"), "PATH\n  remote: #{external_root}/beta\n")

    results = described_class.new(
      command: "release",
      config: config,
      members: [member],
      execute: false,
      env_overrides: fake_bundle_env
    ).results

    expect(results.map(&:phase)).to eq(%w[
      release_normalize_lockfiles
      commit_normalized_lockfiles
      release_build
    ])
    expect(results).to all(be_ok)
    expect(results).to all(have_attributes(skipped: true))
    expect(results.last.reason).to eq("dry-run; release readiness requires lockfile normalization")
  end

  it "re-normalizes lockfiles dirtied by release commands before pushing" do
    write_release_config(
      build_command: [
        RbConfig.ruby,
        "-e",
        "File.write('Gemfile.lock', \"PATH\\n  remote: #{@tmpdir}/beta\\n\")"
      ]
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")

    results = described_class.new(
      command: "release",
      config: config,
      members: [member],
      execute: true,
      commit: false,
      push: true,
      env_overrides: fake_bundle_env
    ).results

    expect(results.map(&:phase)).to eq(%w[
      check
      published_version_check
      release_changelog
      release_build
      release_normalize_lockfiles
      release_bundle_install
      release_push
    ])
    expect(File.read(File.join(member.root, "Gemfile.lock"))).not_to include("PATH")
    expect(results).to all(be_ok)
  end

  it "forces configured local path envs off during lockfile normalization" do
    write_release_config(
      build_command: [RbConfig.ruby, "-e", "puts 'build'"],
      template: {
        "normalize_lockfiles" => true,
        "normalize_lockfiles_command" => %w[bundle update nomono --bundler]
      }
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\nSTRUCTUREDMERGE_DEV = \"true\"\nRUBOCOP_LTS_LOCAL = \"false\"\n")

    results = described_class.new(
      command: "release",
      config: config,
      members: [member],
      env_overrides: {
        "RUBOCOP_LTS_LOCAL" => "/workspace/rubocop-lts",
        "STRUCTUREDMERGE_DEV" => "/workspace/structuredmerge/ruby/gems",
        family_local_env_name => "/workspace/family"
      }
    ).results

    expect(results.first.command).to include(
      "RUBOCOP_LTS_LOCAL=false",
      "#{family_local_env_name}=false",
      "STRUCTUREDMERGE_DEV=false"
    )
    expect(results.first.command).not_to include("RUBOCOP_LTS_LOCAL=/workspace/rubocop-lts")
    expect(results.first.command).not_to include("#{family_local_env_name}=/workspace/family")
    expect(results.first.command).not_to include("STRUCTUREDMERGE_DEV=/workspace/structuredmerge/ruby/gems")
  end

  it "forces truthy local path toggles off during lockfile normalization" do
    write_release_config(
      build_command: [RbConfig.ruby, "-e", "puts 'build'"],
      template: {
        "normalize_lockfiles" => true,
        "normalize_lockfiles_command" => %w[bundle lock]
      }
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")

    workflow = described_class.new(
      command: "release",
      config: config,
      members: [member],
      env_overrides: {
        "SOME_TOOL_LOCAL" => "enabled",
        "SOME_TOOL_DEV" => "1",
        "OTHER_TOOL_DEV" => "./vendor/other"
      }
    )

    lockfile_env = workflow.send(:release_lockfile_env)

    expect(lockfile_env).to include("OTHER_TOOL_DEV" => "false")
    expect(lockfile_env).to include("SOME_TOOL_LOCAL" => "false", "SOME_TOOL_DEV" => "false")
  end

  it "keeps truthy local path toggles out of release readiness path roots" do
    write_release_config(build_command: [RbConfig.ruby, "-e", "puts 'build'"])
    config = Kettle::Family::Config.load(root: @tmpdir)
    local_root = File.join(@tmpdir, "rubocop-lts")
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [ready_member("alpha")],
      env_overrides: {
        "SOME_TOOL_LOCAL" => "enabled",
        "SOME_TOOL_DEV" => "1",
        "OTHER_TOOL_DEV" => local_root
      }
    )

    roots = workflow.send(:release_allowed_local_path_roots)
    expect(roots).not_to include(local_root)
    expect(roots).not_to include("enabled", "1")
  end

  it "infers local path env names from family roots found in lockfile remotes" do
    write_release_config(build_command: [RbConfig.ruby, "-e", "puts 'build'"])
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    other_family = File.join(@tmpdir, "families", "ruby-oauth")
    FileUtils.mkdir_p(File.join(other_family, "oauth2"))
    File.write(File.join(other_family, ".kettle-family.yml"), <<~YAML)
      family:
        name: ruby-oauth
        local_path_env: RUBY_OAUTH_DEV
    YAML
    File.write(File.join(member.root, "Gemfile.lock"), "PATH\n  remote: #{File.join(other_family, "oauth2")}\n")
    workflow = described_class.new(command: "release", config: config, members: [member])

    lockfile_env = workflow.send(:release_lockfile_env, member)

    expect(lockfile_env).to include("RUBY_OAUTH_DEV" => "false")
  end

  it "does not treat legacy allowed local roots as a release graph contract" do
    local_root = File.join(@tmpdir, "rubocop-lts")
    write_release_config(
      build_command: [RbConfig.ruby, "-e", "puts 'build'"],
      release_allowed_local_path_roots: [local_root]
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    FileUtils.mkdir_p(File.join(local_root, "rubocop-ruby3_2"))
    File.write(File.join(member.root, "Gemfile.lock"), "PATH\n  remote: #{File.join(local_root, "rubocop-ruby3_2")}\n")

    workflow = described_class.new(
      command: "release",
      config: config,
      members: [member],
      env_overrides: {"RUBOCOP_LTS_LOCAL" => local_root}
    )

    expect(workflow.send(:release_graph_for, member).name).to eq("registry_only")
    expect(workflow.send(:release_allowed_local_path_roots, member)).to be_empty
  end

  it "does not treat a legacy family-local lockfile exception as a contract" do
    write_release_config(
      build_command: [RbConfig.ruby, "-e", "puts 'build'"],
      release_allowed_local_path_roots: [@tmpdir]
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    File.write(File.join(member.root, "Gemfile.lock"), "PATH\n  remote: #{File.join(@tmpdir, "beta")}\n")

    workflow = described_class.new(command: "release", config: config, members: [member])

    expect(workflow.send(:release_graph_for, member).name).to eq("registry_only")
    expect(workflow.send(:release_allowed_local_path_roots, member)).to be_empty
  end

  it "skips already published versions during executed publish releases" do
    write_release_config(publish_command: [RbConfig.ruby, "-e", "abort 'should not run'"])
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member], execute: true, publish: true)
    allow(workflow).to receive(:prompt_for_gem_signing_password)
    allow(workflow).to receive(:released_version?).with("alpha", "1.0.0").and_return(true)
    allow(workflow).to receive(:current_member_branch).with(member).and_return(nil)
    allow(workflow).to receive(:no_releasable_changes_since_tag?).with(member, "v1.0.0").and_return(true)

    results = workflow.results

    expect(results.map(&:phase)).to eq(["release_skip"])
    expect(results.first.stdout).to include("already published")
  end

  it "checks published versions through the shared RubyGems version cache API" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member], execute: true, publish: true)
    allow(Kettle::Dev::RubyGemsVersions).to receive(:fetch)
      .with("alpha", version_hint: "1.0.0")
      .and_return([{"number" => "0.9.0"}, {"number" => "1.0.0"}])

    expect(workflow.send(:released_version?, "alpha", "1.0.0")).to be(true)
  end

  it "blocks, rather than skips, a published version whose own branch has unreleased changes" do
    write_release_config(publish_command: [RbConfig.ruby, "-e", "abort 'should not run'"])
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member], execute: true, publish: true)
    allow(workflow).to receive(:prompt_for_gem_signing_password)
    allow(workflow).to receive(:released_version?).with("alpha", "1.0.0").and_return(true)
    allow(workflow).to receive(:current_member_branch).with(member).and_return("r1_8-even-v0")
    allow(workflow).to receive(:no_releasable_changes_since_tag?).with(member, "v1.0.0").and_return(false)
    allow(workflow).to receive(:unreleased_changes_pending?).with(member, branch: "r1_8-even-v0").and_return(true)

    results = workflow.results

    expect(results.map(&:phase)).to eq(["release_blocked"])
    expect(results.first).not_to be_ok
    expect(results.first.skipped).to be(false)
    expect(results.first.branch).to eq("r1_8-even-v0")
    expect(results.first.reason).to eq("published version has unreleased changes")
    expect(results.first.stdout).to include("release-state reports unreleased changes on this branch")
    expect(results.first.stdout).to include("bump patch --execute --only alpha")
  end

  it "skips already published versions when this branch has no unreleased changes" do
    write_release_config(publish_command: [RbConfig.ruby, "-e", "abort 'should not run'"])
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member], execute: true, publish: true)
    allow(workflow).to receive(:prompt_for_gem_signing_password)
    allow(workflow).to receive(:released_version?).with("alpha", "1.0.0").and_return(true)
    allow(workflow).to receive(:current_member_branch).with(member).and_return("r1_8-even-v0")
    allow(workflow).to receive(:no_releasable_changes_since_tag?).with(member, "v1.0.0").and_return(false)
    allow(workflow).to receive(:unreleased_changes_pending?).with(member, branch: "r1_8-even-v0").and_return(false)

    results = workflow.results

    expect(results.map(&:phase)).to eq(["release_skip"])
    expect(results.first).to be_ok
    expect(results.first.skipped).to be(true)
    expect(results.first.branch).to eq("r1_8-even-v0")
    expect(results.first.reason).to eq("already released; no unreleased changes")
    expect(results.first.stdout).to include("no unreleased changes on this branch")
  end

  it "continues release after skipping an already published version with nothing releasable since its tag" do
    write_release_config(publish_command: [RbConfig.ruby, "-e", "puts 'publish'"])
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha")
    beta = ready_member("beta")
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, publish: true)
    allow(workflow).to receive(:prompt_for_gem_signing_password)
    allow(workflow).to receive(:released_version?).with("alpha", "1.0.0").and_return(true)
    allow(workflow).to receive(:released_version?).with("beta", "1.0.0").and_return(false)
    allow(workflow).to receive(:current_member_branch).with(alpha).and_return("r1_8-even-v0")
    allow(workflow).to receive(:no_releasable_changes_since_tag?).with(alpha, "v1.0.0").and_return(false)
    allow(workflow).to receive(:unreleased_changes_pending?).with(alpha, branch: "r1_8-even-v0").and_return(false)

    results = workflow.results

    expect(results.map(&:phase)).to include("release_skip", "check", "release_publish")
    alpha_skip = results.find { |result| result.member_name == "alpha" && result.phase == "release_skip" }
    expect(alpha_skip).to be_ok
    expect(alpha_skip.skipped).to be(true)
    expect(results.find { |result| result.member_name == "beta" && result.phase == "release_publish" }).to be_ok
  end

  # kettle-release commits checksums (and the family commits dependency-floor
  # lockfiles) *after* tagging, so HEAD never equals the release tag.
  it "treats post-tag maintenance commits as already released" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    git = lambda { |*args| system("git", *args, chdir: member.root, out: File::NULL, err: File::NULL) || raise("git #{args.first} failed") }
    git.call("init", "--initial-branch=r1_8-even-v0")
    git.call("config", "user.email", "spec@example.com")
    git.call("config", "user.name", "Spec")
    git.call("add", ".")
    git.call("commit", "-m", "release")
    git.call("tag", "-a", "v1.0.0", "-m", "v1.0.0")
    FileUtils.mkdir_p(File.join(member.root, "checksums"))
    File.write(File.join(member.root, "checksums", "SHA256SUMS"), "deadbeef\n")
    git.call("add", ".")
    git.call("commit", "-m", "Checksums for v1.0.0")
    workflow = described_class.new(command: "release", config: config, members: [member])

    expect(workflow.send(:current_member_branch, member)).to eq("r1_8-even-v0")
    expect(workflow.send(:no_releasable_changes_since_tag?, member, "v1.0.0")).to be(true)
  end

  it "treats a post-tag changelog entry as needing a release" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    git = lambda { |*args| system("git", *args, chdir: member.root, out: File::NULL, err: File::NULL) || raise("git #{args.first} failed") }
    git.call("init", "--initial-branch=r1_8-even-v0")
    git.call("config", "user.email", "spec@example.com")
    git.call("config", "user.name", "Spec")
    git.call("add", ".")
    git.call("commit", "-m", "release")
    git.call("tag", "-a", "v1.0.0", "-m", "v1.0.0")
    File.write(File.join(member.root, "CHANGELOG.md"), "## [Unreleased]\n\n### Fixed\n\n- a thing\n")
    git.call("add", ".")
    git.call("commit", "-m", "Update changelog")
    workflow = described_class.new(command: "release", config: config, members: [member])

    expect(workflow.send(:no_releasable_changes_since_tag?, member, "v1.0.0")).to be(false)
    expect(workflow.send(:releasable_changes_since_tag, member, "v1.0.0")).to eq(["CHANGELOG.md"])
  end

  it "rediscovers member metadata after each target branch checkout" do
    write_release_config(target_branches: %w[r1 r2])
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member])
    rediscovered = [
      [member_with_version("alpha", "1.0.1")],
      [member_with_version("alpha", "1.0.2")]
    ]
    allow(workflow).to receive(:rediscovered_selected_members).and_return(*rediscovered)

    results = workflow.results

    release_checks = results.select { |result| result.phase == "check" }
    expect(release_checks.map(&:workdir)).to eq(rediscovered.flatten.map(&:root))
  end

  it "plans releases across member-local target branches when the active family config has none" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    File.write(File.join(member.root, ".kettle-family.yml"), <<~YAML)
      release:
        target_branches:
          - r1
          - r2
    YAML

    results = described_class.new(command: "release", config: config, members: [member]).results

    expect(results.map(&:phase)).to eq(%w[
      check published_version_check release_changelog release_build
      release_checkout check published_version_check release_changelog release_build
      release_checkout check published_version_check release_changelog release_build
    ])
    expect(results.select { |result| result.phase == "release_checkout" }.map(&:command)).to eq([
      ["git", "checkout", "r1"],
      ["git", "checkout", "r2"]
    ])
  end

  it "applies a release resume step only to the first member-local target branch" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    File.write(File.join(member.root, ".kettle-family.yml"), <<~YAML)
      release:
        publish_command: bundle exec kettle-release
        target_branches:
          - r1
          - r2
    YAML

    commands = described_class.new(
      command: "release",
      config: config,
      members: [member],
      publish: true,
      start_step: 10
    ).results.select { |result| result.phase == "release_publish" && result.branch }.map(&:command)

    expect(commands.first.to_s).to include("start_step=10")
    expect(commands.last.to_s).not_to include("start_step=")
  end

  it "lets root member target branches override member-local target branches" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      release:
        member_target_branches:
          alpha:
            - root-r1
            - root-r2
    YAML
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    File.write(File.join(member.root, ".kettle-family.yml"), <<~YAML)
      release:
        target_branches:
          - local-r1
    YAML

    results = described_class.new(command: "release", config: config, members: [member]).results

    expect(results.select { |result| result.phase == "release_checkout" }.map(&:command)).to eq([
      ["git", "checkout", "root-r1"],
      ["git", "checkout", "root-r2"]
    ])
  end

  it "executes configured build command after checks" do
    marker = File.join(@tmpdir, "built")
    write_release_config(build_command: [RbConfig.ruby, "-e", "File.write(#{marker.dump}, 'built')"])
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")

    results = described_class.new(command: "release", config: config, members: [member], execute: true).results

    expect(results).to all(be_ok)
    expect(File.read(marker)).to eq("built")
  end

  it "executes independent release members in parallel when jobs allow it" do
    barrier = File.join(@tmpdir, "release-barrier")
    script = <<~RUBY
      barrier = ENV.fetch("RELEASE_BARRIER")
      File.open("\#{barrier}.lock", "w") do |lock|
        lock.flock(File::LOCK_EX)
        count = File.file?(barrier) ? File.read(barrier).to_i : 0
        File.write(barrier, (count + 1).to_s)
      end
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
      until File.read(barrier).to_i >= 2 || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
        sleep 0.05
      end
      exit(File.read(barrier).to_i >= 2 ? 0 : 7)
    RUBY
    write_release_config(
      build_command: [RbConfig.ruby, "-e", script],
      release_env: {"RELEASE_BARRIER" => barrier}
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    members = [ready_member("alpha"), ready_member("beta")]
    progress = StringIO.new

    workflow = described_class.new(command: "release", config: config, members: members, execute: true, jobs: 2, progress_io: progress)
    allow(workflow).to receive(:truffleruby?).and_return(false)

    results = workflow.results

    expect(results).to all(be_ok)
    expect(results.count { |result| result.phase == "release_build" }).to eq(2)
    expect(progress.string).to include("releasing 2 members with 2 jobs:")
    # Parallel wave-1 members render with their wave-number label.
    expect(progress.string).to match(/\[1\.alpha\]\s+\(4\/4\)\s+\d{2}:\d{2}\s+\.\s+release_build/)
    expect(progress.string).to match(/\[1\.beta\]\s+\(4\/4\)\s+\d{2}:\d{2}\s+\.\s+release_build/)
    expect(progress.string).to include("release summary: 2/2 members ok")
  end

  it "maps release NDJSON events to progress lines" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    progress = StringIO.new
    workflow = described_class.new(command: "release", config: config, members: [member], verbose: true, progress_io: progress)

    handler = workflow.send(:release_event_line_handler, member)
    [
      {event_version: 1, type: "run_start", command: "release"},
      {event_version: 1, type: "command_step", phase: "release", name: "bundle_lock", summary: "Gemfile", status: "started", mark: ">"},
      {event_version: 1, type: "secret_provider", action: "keepalive", purpose: "CI monitoring", status: "started", mark: ">"},
      {event_version: 1, type: "remote_parity", action: "fetch", remote: "cb", status: "started", mark: ">"},
      {event_version: 1, type: "ci_monitor", action: "github_wait", provider: "github", completed: 0, total: 2, status: "started", mark: ">"},
      {event_version: 1, type: "ci_monitor", action: "github_workflow", provider: "github", workflow: "ci.yml", status: "started", mark: ">"},
      {event_version: 1, type: "ci_monitor", action: "github_tick", provider: "github", workflow: "style.yml", completed: 1, total: 2, completed_workflow: "ci.yml", status: "started", mark: ">"},
      {event_version: 1, type: "pre_release", action: "check", check: "image_links", status: "started", mark: ">"},
      {event_version: 1, type: "changelog", action: "coverage", status: "started", mark: ">"},
      {
        event_version: 1,
        type: "release_lockfile",
        action: "reset",
        stage: "before release task bundle installs",
        attempt: 1,
        attempts: 2,
        status: "started",
        mark: ">"
      },
      {
        event_version: 1,
        type: "release_probe",
        action: "availability",
        gem: "alpha",
        version: "1.2.3",
        attempt: 1,
        attempts: 3,
        status: "started",
        mark: ">"
      },
      {event_version: 1, type: "diagnostic", kind: "remote_fetch", message: "cb unavailable"},
      {event_version: 1, type: "summary", status: "failed"}
    ].each { |event| handler.call(JSON.generate(event)) }

    expect(progress.string).to include("[alpha] > release")
    expect(progress.string).to include("[alpha] > release:bundle_lock:Gemfile")
    expect(progress.string).to include("[alpha] > secret:keepalive:CI monitoring")
    expect(progress.string).to include("[alpha] > remote:fetch:cb")
    expect(progress.string).to include("[alpha] > ci:github_wait:github:0/2")
    expect(progress.string).to include("[alpha] > ci:github_workflow:github:ci.yml")
    expect(progress.string).to include("[alpha] > ci:github_tick:github:style.yml:1/2:ci.yml")
    expect(progress.string).to include("[alpha] > pre:check:image_links")
    expect(progress.string).to include("[alpha] > changelog:coverage")
    expect(progress.string).to include("[alpha] > lockfile:reset:before_release_task_bundle_installs:1/2")
    expect(progress.string).to include("[alpha] > probe:availability:alpha-1.2.3:1/3")
    expect(progress.string).to include("[alpha] ! cb unavailable")
    expect(progress.string).to include("[alpha] F failed")
  end

  it "renders aggregate GitHub Release asset events as they arrive" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    progress = StringIO.new
    workflow = described_class.new(command: "release", config: config, members: [ready_member("alpha")], progress_io: progress)

    handled = workflow.send(:aggregate_github_release_event_line_handler, workflow.send(:family_member)).call(
      JSON.generate(
        event_version: 1,
        type: "github_release",
        action: "asset_upload",
        status: "retrying",
        asset: "alpha-1.2.3.gem",
        attempt: 1,
        attempts: 3
      )
    )

    expect(handled).to be(true)
    expect(progress.string).to include("[#{config.family_name}] > github_release:asset_upload:alpha-1.2.3.gem:1/3")
  end

  it "routes aggregate GitHub Release events into the TTY member row instead of raw lines" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    progress = StringIO.new
    workflow = described_class.new(command: "release", config: config, members: [ready_member("alpha")], progress_io: progress)
    tty_progress = Kettle::Family::WorkflowProgress.new(io: Class.new(StringIO) { def tty? = true }.new, label: "release", total: 1, jobs: 1)
    tty_progress.start
    workflow.instance_variable_set(:@release_progress, tty_progress)
    allow(tty_progress).to receive(:update).and_call_original

    handled = workflow.send(:aggregate_github_release_event_line_handler, workflow.send(:family_member)).call(
      JSON.generate(
        event_version: 1,
        type: "github_release",
        action: "asset_upload",
        status: "retrying",
        asset: "alpha-1.2.3.gem",
        attempt: 1,
        attempts: 3
      )
    )

    expect(handled).to be(true)
    expect(progress.string).not_to include("github_release:asset_upload")
    expect(tty_progress).to have_received(:update).with(
      anything,
      status: "github_release:asset_upload:alpha-1.2.3.gem",
      mark: ">",
      secondary: "(1/3)",
      key: config.family_name,
      label: config.family_name
    )
    expect(tty_progress.instance_variable_get(:@member_statuses).values.join(" ")).to include("github_release")
    expect(tty_progress.instance_variable_get(:@member_secondary)[config.family_name]).to eq("(1/3)")
  end

  it "consumes release NDJSON events when progress rendering is disabled" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member])

    handler = workflow.send(:release_event_line_handler, member)

    expect(handler.call(JSON.generate(event_version: 1, type: "summary", status: "ok"))).to be(true)
    expect(handler.call("plain release output")).to be(false)
  end

  it "maps release NDJSON events to TTY progress updates" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    updates = []
    secondary_updates = []
    notifications = []
    progress = Class.new do
      define_method(:initialize) { |target, notification_target, secondary_target|
        @secondary_target = secondary_target
        @target = target
        @notification_target = notification_target
      }
      define_method(:tty?) { true }
      define_method(:notification) { |message| @notification_target << message }
      define_method(:update) do |_member, status:, mark:, secondary: nil|
        @target << [status, mark]
        @secondary_target << [status, secondary]
      end
    end.new(updates, notifications, secondary_updates)
    workflow = described_class.new(command: "release", config: config, members: [member], progress_io: StringIO.new)

    handler = workflow.send(:release_event_line_handler, member, progress: progress)
    [
      {event_version: 1, type: "run_start", command: "release"},
      {event_version: 1, type: "command_step", phase: "release", name: "yard", summary: "documentation", status: "ok", mark: "."},
      {event_version: 1, type: "secret_provider", action: "prompt_request", label: "👀 🔒 watch for authorization prompt", source: "1Password", status: "started", mark: ">"},
      {event_version: 1, type: "secret_provider", action: "otp_queue", label: "RubyGems MFA prompts", queued: 1, total: 4, status: "queued", mark: ">"},
      {event_version: 1, type: "secret_provider", action: "prompt_response", label: "RubyGems MFA code", status: "ok", mark: "."},
      {event_version: 1, type: "remote_parity", action: "skip", remote: "cb", status: "skipped", mark: "."},
      {event_version: 1, type: "ci_monitor", action: "github_started", provider: "github", completed: 0, total: 2, started: 2, status: "ok", mark: "."},
      {event_version: 1, type: "ci_monitor", action: "github_workflow", provider: "github", workflow: "ci.yml", completed: 1, total: 2, status: "ok", mark: "."},
      {event_version: 1, type: "ci_monitor", action: "gitlab_pipeline", provider: "gitlab", status: "ok", mark: "."},
      {event_version: 1, type: "pre_release", action: "image_links", status: "ok", mark: "."},
      {event_version: 1, type: "changelog", action: "plan", plan: "create_release", status: "ok", mark: "."},
      {event_version: 1, type: "release_lockfile", action: "validate", stage: "before push", status: "ok", mark: "."},
      {event_version: 1, type: "release_lockfile", action: "reset", stage: "before push", attempt: 1, attempts: 2, status: "retrying", mark: ">"},
      {
        event_version: 1,
        type: "release_probe",
        action: "availability",
        gem: "alpha",
        version: "1.2.3",
        attempt: 2,
        attempts: 3,
        status: "ok",
        mark: "."
      },
      {event_version: 1, type: "diagnostic", kind: "remote_fetch", message: ""},
      {event_version: 1, type: "summary", status: "ok"}
    ].each { |event| handler.call(JSON.generate(event)) }

    expect(secondary_updates).to include(["ci:github_started:github", "(0/2)"])
    expect(secondary_updates).to include(["ci:github_workflow:github:ci.yml", "(1/2)"])
    expect(secondary_updates).to include(["ci:gitlab_pipeline:gitlab:pipeline", nil])
    expect(secondary_updates).to include(["lockfile:validate:before_push", nil])
    expect(secondary_updates).to include(["lockfile:reset:before_push", "(1/2)"])
    expect(secondary_updates).to include(["probe:availability:alpha-1.2.3", "(2/3)"])
    expect(updates).to include(["release", ">"])
    expect(updates).to include(["release:yard:documentation", "."])
    expect(notifications).to eq(["👀 🔒 watch for authorization prompt", ""])
    expect(updates).not_to include(["secret:prompt_request:👀 🔒 watch for authorization prompt", ">"])
    expect(updates).not_to include(["secret:otp_queue:RubyGems MFA prompts:1/4", ">"])
    expect(updates).not_to include(["secret:prompt_response:RubyGems MFA code", "."])
    expect(updates).to include(["remote:skip:cb", "."])
    expect(updates).to include(["ci:github_started:github", "."])
    expect(updates).to include(["ci:gitlab_pipeline:gitlab:pipeline", "."])
    expect(updates).to include(["pre:image_links", "."])
    expect(updates).to include(["changelog:plan:create_release", "."])
    expect(updates).to include(["lockfile:validate:before_push", "."])
    expect(updates).to include(["lockfile:reset:before_push", ">"])
    expect(updates).to include(["probe:availability:alpha-1.2.3", "."])
    expect(updates).not_to include(["lockfile:reset:before_push:1/2", ">"])
    expect(updates).not_to include(["probe:availability:alpha-1.2.3:2/3", "."])
    expect(updates).to include(["remote_fetch", "!"])
    expect(updates).to include(["ok", "."])
  end

  it "moves queued/total and attempt/attempts counters to the secondary column in emit_release_event_status" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    recorded = []
    progress = Class.new do
      define_method(:initialize) { |target| @target = target }
      define_method(:update) do |_member, status:, mark:, secondary: nil|
        @target << {status: status, mark: mark, secondary: secondary}
      end
    end.new(recorded)
    workflow = described_class.new(command: "release", config: config, members: [member], progress_io: StringIO.new)

    [
      {"type" => "secret_provider", "action" => "otp_queue", "label" => "RubyGems MFA prompts", "queued" => 1, "total" => 4, "status" => "queued", "mark" => ">"},
      {"type" => "release_lockfile", "action" => "reset", "stage" => "before publish", "attempt" => 2, "attempts" => 3, "status" => "retrying", "mark" => ">"},
      {"type" => "release_probe", "action" => "availability", "gem" => "alpha", "version" => "1.2.3", "attempt" => 1, "attempts" => 15, "status" => "retrying", "mark" => ">"},
      {"type" => "ci_monitor", "action" => "github_tick", "provider" => "github", "workflow" => "ci.yml", "completed" => 2, "total" => 5, "status" => "ok", "mark" => "."},
      {"type" => "ci_monitor", "action" => "github_tick", "provider" => "github", "workflow" => "truffle.yml", "remaining" => %w[jruby-10.0.yml jruby.yml], "completed" => 19, "total" => 21, "status" => "started", "mark" => ">"},
      {"type" => "ci_monitor", "action" => "github_tick", "provider" => "github", "workflow" => "jruby.yml", "remaining" => %w[jruby-10.0.yml], "completed" => 20, "total" => 21, "status" => "started", "mark" => ">"}
    ].each { |event| workflow.send(:emit_release_event_status, member, event, progress: progress) }

    expect(recorded).to eq([
      {status: "secret:otp_queue:RubyGems MFA prompts", mark: ">", secondary: "(1/4)"},
      {status: "lockfile:reset:before_publish", mark: ">", secondary: "(2/3)"},
      {status: "probe:availability:alpha-1.2.3", mark: ">", secondary: "(1/15)"},
      {status: "ci:github_tick:github:ci.yml", mark: ".", secondary: "(2/5)"},
      {status: "ci:wait:jruby-10.0.yml (+1)", mark: ">", secondary: "(19/21)"},
      {status: "ci:wait:jruby-10.0.yml", mark: ">", secondary: "(20/21)"}
    ])
  end

  it "emits release wave markers for parallel release groups" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha")
    beta = ready_member("beta", dependencies: ["alpha"])
    gamma = ready_member("gamma")
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta, gamma], execute: true, jobs: 3)

    allow(workflow).to receive(:truffleruby?).and_return(false)
    allow(workflow).to receive(:release_results_for_member) do |member, runner:, **_options|
      [
        Kettle::Family::CommandResult.new(
          member_name: member.name,
          phase: "release_build",
          command: ["release"],
          workdir: member.root,
          status: 0,
          success: true,
          stdout: "",
          stderr: "",
          elapsed_seconds: 0.0,
          skipped: false,
          reason: nil
        )
      ]
    end

    results = workflow.results
    wave_results = results.select { |result| result.phase == "release_wave" }

    expect(wave_results.map(&:stdout)).to eq(["alpha, gamma", "beta"])
    expect(wave_results.map(&:reason)).to eq(["jobs=2 total=2", "jobs=1 total=2"])
    expect(results.map(&:phase)).to start_with("release_wave")
  end

  it "runs release members sequentially on TruffleRuby" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    members = [ready_member("alpha"), ready_member("beta")]
    workflow = described_class.new(command: "release", config: config, members: members, execute: true, jobs: 2)

    allow(workflow).to receive(:truffleruby?).and_return(true)

    expect(workflow.send(:release_jobs, members)).to eq(1)
    expect(workflow.send(:parallel_release_members?, members)).to be(false)
  end

  it "honors configured release waves for sequential releases" do
    write_release_config(release_waves: [["beta"], ["alpha"]])
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha")
    beta = ready_member("beta")
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, jobs: 2)
    released = []

    allow(workflow).to receive(:release_results_for_member) do |member, runner:, **_options|
      released << member.name
      [
        Kettle::Family::CommandResult.new(
          member_name: member.name,
          phase: "release_build",
          command: ["release"],
          workdir: member.root,
          status: 0,
          success: true,
          stdout: "",
          stderr: "",
          elapsed_seconds: 0.0,
          skipped: false,
          reason: nil
        )
      ]
    end

    results = workflow.results
    wave_results = results.select { |result| result.phase == "release_wave" }

    expect(released).to eq(%w[beta alpha])
    expect(wave_results.map(&:stdout)).to eq(["beta", "alpha"])
    expect(wave_results.map(&:reason)).to eq(["jobs=1 total=2", "jobs=1 total=2"])
  end

  it "plans family dependency floor updates between sequential releases" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 1.0", ">= 1.0.0"]})

    results = described_class.new(command: "release", config: config, members: [alpha, beta]).results

    expect(results.map(&:phase)).to eq(%w[
      check published_version_check release_changelog release_build dependency_floor
      check published_version_check release_changelog release_build
    ])
    expect(results.find { |result| result.phase == "dependency_floor" }.stdout).to include("would update")
    expect(File.read(beta.gemspec_path)).to include('"alpha", "~> 1.0", ">= 1.0.0"')
  end

  it "refreshes just-published family dependencies before releasing dependents" do
    write_release_config(release_env: fake_bundle_env)
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 1.0", ">= 1.0.0"]})
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, publish: true, commit: false, jobs: 1)

    allow(workflow).to receive(:prompt_for_gem_signing_password)
    allow(workflow).to receive(:released_version?).and_return(false)
    allow(workflow).to receive(:sleep)

    results = workflow.results

    expect(results.map(&:phase)).to eq(%w[
      check published_version_check release_changelog release_publish dependency_floor dependency_floor_lockfiles dependency_floor_bundle_install
      check published_version_check release_changelog release_publish
    ])
    expect(results.find { |result| result.phase == "release_wait_for_registry" }).to be_nil
    lockfile_refresh = results.find { |result| result.phase == "dependency_floor_lockfiles" }
    expect(lockfile_refresh).to be_ok
    expect(lockfile_refresh.stdout).to include("refreshed dependency floor lockfiles after 1 attempt(s)")
    expect(workflow).not_to have_received(:sleep)
  end

  describe "release tool bundle probe" do
    def probe_runner(outcomes, captured = nil)
      runner = instance_double(Kettle::Family::CommandRunner)
      allow(runner).to receive(:call) do |member:, phase:, command:, env: {}|
        captured&.push([phase, command, env])
        ok = outcomes.fetch(phase)
        Kettle::Family::CommandResult.new(member.name, phase, command, member.root, ok ? 0 : 1, ok, "", "", 0.0, false, nil)
      end
      runner
    end

    it "does nothing when no local tooling gemfile is configured" do
      write_release_config
      stub_env("KETTLE_DEV_DEV" => "false")
      config = Kettle::Family::Config.load(root: @tmpdir)
      alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
      workflow = described_class.new(command: "release", config: config, members: [alpha])
      runner = probe_runner({})

      expect(workflow.send(:release_tool_bundle_probe, runner: runner, member: alpha)).to be_empty
      expect(runner).not_to have_received(:call)
    end

    it "passes with bundle check alone when the tooling bundle is satisfied" do
      write_release_config
      tooling = File.join(@tmpdir, "kettle-dev")
      FileUtils.mkdir_p(tooling)
      File.write(File.join(tooling, "Gemfile"), "source \"https://gem.coop\"\n")
      stub_env("KETTLE_DEV_DEV" => File.dirname(tooling))
      config = Kettle::Family::Config.load(root: @tmpdir)
      alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
      workflow = described_class.new(command: "release", config: config, members: [alpha])
      runner = probe_runner("release_tool_bundle_check" => true)

      results = workflow.send(:release_tool_bundle_probe, runner: runner, member: alpha)

      expect(results.map(&:phase)).to eq(%w[release_tool_bundle_check])
      expect(results).to all(be_ok)
    end

    it "repairs a stranded tooling bundle with bundle install" do
      write_release_config
      tooling = File.join(@tmpdir, "kettle-dev")
      FileUtils.mkdir_p(tooling)
      File.write(File.join(tooling, "Gemfile"), "source \"https://gem.coop\"\n")
      stub_env("KETTLE_DEV_DEV" => File.dirname(tooling))
      config = Kettle::Family::Config.load(root: @tmpdir)
      alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
      workflow = described_class.new(command: "release", config: config, members: [alpha])
      runner = probe_runner({"release_tool_bundle_check" => false, "release_tool_bundle_repair" => true}, captured = [])

      results = workflow.send(:release_tool_bundle_probe, runner: runner, member: alpha)

      expect(results.map(&:phase)).to eq(%w[release_tool_bundle_repair])
      expect(results.last).to be_ok
      expect(captured.map { |(_phase, command, env)| [command, env.fetch("BUNDLE_GEMFILE")] }).to eq([
        [["bundle", "check"], File.join(tooling, "Gemfile")],
        [["bundle", "install"], File.join(tooling, "Gemfile")]
      ])
    end

    it "retains the failure when repairing the tooling bundle fails" do
      write_release_config
      tooling = File.join(@tmpdir, "kettle-dev")
      FileUtils.mkdir_p(tooling)
      File.write(File.join(tooling, "Gemfile"), "source \"https://gem.coop\"\n")
      stub_env("KETTLE_DEV_DEV" => File.dirname(tooling))
      config = Kettle::Family::Config.load(root: @tmpdir)
      alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
      workflow = described_class.new(command: "release", config: config, members: [alpha])
      runner = probe_runner("release_tool_bundle_check" => false, "release_tool_bundle_repair" => false)

      results = workflow.send(:release_tool_bundle_probe, runner: runner, member: alpha)

      expect(results.map(&:phase)).to eq(%w[release_tool_bundle_check release_tool_bundle_repair])
      expect(results).to all(have_attributes(success: false))
    end
  end

  describe "release solve remediation" do
    def sequencing_runner(outcomes, captured = nil)
      runner = instance_double(Kettle::Family::CommandRunner)
      allow(runner).to receive(:call) do |member:, phase:, command:, env: {}, **_options|
        captured&.push([phase, command, env])
        ok, stdout = outcomes.fetch(phase).shift
        Kettle::Family::CommandResult.new(member.name, phase, command, member.root, ok ? 0 : 6, ok, stdout, "", 0.0, false, ok ? nil : "command failed")
      end
      runner
    end

    def solver_failure_output
      <<~OUTPUT
        Because ast-crispr-toml >= 8.0.2 depends on ast-crispr = 8.0.2,
        every version of ast-crispr-toml requires ast-crispr = 8.0.2.
        And because every version of ast-crispr-ruby-prism depends on ast-crispr = 8.0.3,
        every version of ast-crispr-toml is incompatible with kettle-family >= 0.
        So, because Gemfile depends on kettle-family >= 1.3.79, < 2.A,
          version solving has failed.
      OUTPUT
    end

    def remediation_workflow
      write_release_config
      config = Kettle::Family::Config.load(root: @tmpdir)
      member = ready_member_with_gemspec("alpha", version: "1.2.3")
      [described_class.new(command: "release", config: config, members: [member]), member]
    end

    def remediated_results(workflow, member, runner, env: {})
      workflow.send(:release_command_results_with_remediation, member: member, runner: runner, env: env, progress: nil, progress_member: member)
    end

    it "passes a successful release command through untouched" do
      workflow, member = remediation_workflow
      runner = sequencing_runner("release_build" => [[true, "built"]])

      results = remediated_results(workflow, member, runner)

      expect(results.map(&:phase)).to eq(%w[release_build])
      expect(results).to all(be_ok)
    end

    it "does not remediate non-solver failures" do
      workflow, member = remediation_workflow
      runner = sequencing_runner("release_build" => [[false, "rake aborted!"]])

      results = remediated_results(workflow, member, runner)

      expect(results.map(&:phase)).to eq(%w[release_build])
      expect(results.last).not_to be_ok
    end

    it "does not remediate an online solve that already fetched from the registry" do
      workflow, member = remediation_workflow
      runner = sequencing_runner("release_build" => [[false, "Fetching gem metadata from https://gem.coop/\n#{solver_failure_output}"]])

      results = remediated_results(workflow, member, runner)

      expect(results.map(&:phase)).to eq(%w[release_build])
      expect(results.last).not_to be_ok
    end

    it "installs the bundle online and retries once when the boot solve ran offline" do
      workflow, member = remediation_workflow
      captured = []
      runner = sequencing_runner({
        "release_build" => [[false, solver_failure_output], [true, "built"]],
        "release_solve_remediate" => [[true, "installed"]]
      }, captured)
      tooling_gemfile = File.join(@tmpdir, "tooling", "Gemfile")

      results = remediated_results(workflow, member, runner, env: {"BUNDLE_GEMFILE" => tooling_gemfile})

      expect(results.map(&:phase)).to eq(%w[release_solve_remediate release_build])
      expect(results).to all(be_ok)
      expect(results.last.attempts).to eq(2)
      _phase, command, env = captured.find { |(phase, *_rest)| phase == "release_solve_remediate" }
      expect(command).to eq(["bundle", "install"])
      expect(env.fetch("BUNDLE_GEMFILE")).to eq(tooling_gemfile)
      lockfile = env.fetch("BUNDLE_LOCKFILE")
      # Disposable copy seeded from the tracked lockfile, cleaned up after the
      # install so the tooling checkout is never dirtied mid-release.
      expect(lockfile).to include(File.join(@tmpdir, "tmp", "kettle-family", "solve-remediate-"))
      expect(File.exist?(lockfile)).to be(false)
    end

    it "defaults the remediation gemfile to the member's own Gemfile" do
      workflow, member = remediation_workflow
      captured = []
      runner = sequencing_runner({
        "release_build" => [[false, solver_failure_output], [true, "built"]],
        "release_solve_remediate" => [[true, "installed"]]
      }, captured)

      remediated_results(workflow, member, runner)

      env = captured.find { |(phase, *_rest)| phase == "release_solve_remediate" }.last
      expect(env.fetch("BUNDLE_GEMFILE")).to eq(File.join(member.root, "Gemfile"))
    end

    it "keeps the original solver failure when remediation fails" do
      workflow, member = remediation_workflow
      runner = sequencing_runner({
        "release_build" => [[false, solver_failure_output]],
        "release_solve_remediate" => [[false, "network down"]]
      })

      results = remediated_results(workflow, member, runner)

      expect(results.map(&:phase)).to eq(%w[release_build release_solve_remediate])
      expect(results).to all(have_attributes(success: false))
      expect(results.first.stdout).to include("version solving has failed")
    end
  end

  it "does not reconcile published family dependencies for monorepo releases" do
    write_release_config
    File.write(
      File.join(@tmpdir, ".kettle-family.yml"),
      YAML.dump(
        "family" => {"name" => "example", "mode" => "monorepo", "members_root" => "gems"}
      )
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 1.0", ">= 1.2.3"]})
    workflow = described_class.new(command: "release", config: config, members: [beta], family_members: [alpha, beta], execute: true, publish: true, commit: false)

    expect(workflow).not_to receive(:released_version?)
    expect(workflow.send(:release_dependency_floor_reconciliation_results, [beta])).to be_empty
  end

  it "excludes inactive conditional Gemfile dependencies from release lockfile refreshes" do
    write_release_config(release_env: {"KETTLE_DEV_DEV" => "false"})
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    optional = ready_member_with_gemspec("optional", version: "4.5.6")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => [">= 1.0.0"]})
    File.write(File.join(beta.root, "Gemfile"), <<~RUBY)
      source "https://gem.coop"
      gemspec
      gem "optional" unless ENV.fetch("KETTLE_DEV_DEV", "false") == "false"
    RUBY
    beta.release_dependencies = %w[alpha optional]
    workflow = described_class.new(command: "release", config: config, members: [alpha, optional, beta], execute: true, publish: true)

    expect(workflow.send(:active_release_dependencies_for, beta, [alpha, optional])).to eq([alpha])
  end

  it "does not probe inactive conditional Gemfile dependencies before a resumed publish" do
    write_release_config(release_env: {"KETTLE_DEV_DEV" => "false"})
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    optional = ready_member_with_gemspec("optional", version: "4.5.6")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => [">= 1.0.0"]})
    File.write(File.join(beta.root, "Gemfile"), <<~RUBY)
      source "https://gem.coop"
      gemspec
      gem "optional" unless ENV.fetch("KETTLE_DEV_DEV", "false") == "false"
    RUBY
    beta.release_dependencies = %w[alpha optional]
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [beta],
      family_members: [alpha, optional, beta],
      execute: true,
      publish: true
    )

    allow(workflow).to receive(:released_version?).with("alpha", "1.2.3").and_return(true)
    expect(workflow).not_to receive(:released_version?).with("optional", "4.5.6")

    expect(workflow.send(:published_family_dependencies_for, [beta])).to eq([alpha])
  end

  it "retries dependent bundle refreshes after just-published dependency floors" do
    write_release_config(
      release_env: fake_bundle_env(<<~BASH)
        attempts_file="$BUNDLE_ATTEMPTS_FILE"
        attempts=0
        if [ -f "$attempts_file" ]; then
          attempts="$(cat "$attempts_file")"
        fi
        attempts="$((attempts + 1))"
        printf '%s' "$attempts" > "$attempts_file"
        printf "Could not find gem 'alpha'.\\n" >&2
        printf 'bundle attempt %s: %s\\n' "$attempts" "$*"
        if [ "$attempts" -lt 3 ]; then
          exit 1
        fi
        cat > Gemfile.lock <<'LOCK'
        GEM
          specs:
            alpha (1.2.3)

        CHECKSUMS
          alpha (1.2.3) sha256=abc123
        LOCK
      BASH
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 1.0", ">= 1.0.0"]})
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, publish: true, commit: false, jobs: 1)

    allow(workflow).to receive(:prompt_for_gem_signing_password)
    allow(workflow).to receive(:released_version?).and_return(false)
    allow(workflow).to receive(:sleep)

    results = workflow.results

    expect(results.map(&:phase)).to eq(%w[
      check published_version_check release_changelog release_publish dependency_floor dependency_floor_lockfiles dependency_floor_bundle_install
      check published_version_check release_changelog release_publish
    ])
    lockfile_refresh = results.find { |result| result.phase == "dependency_floor_lockfiles" }
    expect(lockfile_refresh).to be_ok
    expect(lockfile_refresh.command).to eq(%w[bundle lock --update alpha --add-checksums])
    expect(lockfile_refresh.member_name).to eq("beta")
    expect(lockfile_refresh.stdout).to include("bundle attempt 3: lock --update alpha --add-checksums")
    expect(lockfile_refresh.stdout).to include("refreshed dependency floor lockfiles after 3 attempt(s)")
    expect(workflow).to have_received(:sleep).with(15).twice
  end

  it "renders startup dependency-floor retry progress before release waves begin" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 1.0", ">= 1.0.0"]})
    progress = StringIO.new
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [alpha, beta],
      execute: true,
      publish: true,
      commit: false,
      progress_io: progress
    )
    allow(workflow).to receive(:released_version?).with("alpha", "1.2.3").and_return(true)
    runner = lambda do |member:, phase:, command:, **_options|
      if phase == "dependency_floor_lockfiles"
        File.write(File.join(member.root, "Gemfile.lock"), <<~LOCK)
          GEM
            specs:
              alpha (1.2.3)

          CHECKSUMS
            alpha (1.2.3) sha256=abc123
        LOCK
      end
      Kettle::Family::CommandResult.new(member.name, phase, command, member.root, 0, true, "", "", 0.0, false, nil)
    end
    allow(workflow).to receive(:release_command_runner).and_return(runner)

    workflow.send(:release_dependency_floor_reconciliation_results, [beta])

    expect(progress.string).to include("reconciling dependency floors for 1 member with 1 job:")
    expect(progress.string).to include("dependency floors")
    expect(progress.string).to include("lockfiles").and include("(1/15)")
  end

  it "validates direct CI appraisal gemfiles after just-published dependency floors" do
    write_release_config(
      release_env: fake_bundle_env(<<~BASH)
        if [[ "$BUNDLE_GEMFILE" == *"gemfiles/dep_heads.gemfile" && "$BUNDLE_LOCKFILE" == *"dependency-floor-ci-bundles"* ]]; then
          printf 'ci bundle gemfile: %s\\n' "$BUNDLE_GEMFILE"
          printf 'ci bundle lockfile: %s\\n' "$BUNDLE_LOCKFILE"
          if [ "$*" != "lock --update alpha --add-checksums" ]; then
            printf 'unexpected bundle command: %s\\n' "$*" >&2
            exit 1
          fi
        fi
      BASH
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 1.0", ">= 1.0.0"]})
    write_direct_bundle_workflow(beta, "gemfiles/dep_heads.gemfile")
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, publish: true, commit: false, validate_ci_bundles: true, jobs: 1)

    allow(workflow).to receive(:prompt_for_gem_signing_password)
    allow(workflow).to receive(:released_version?).and_return(false)
    allow(workflow).to receive(:sleep)

    results = workflow.results

    expect(results.map(&:phase)).to eq(%w[
      check published_version_check release_changelog release_publish dependency_floor dependency_floor_lockfiles dependency_floor_bundle_install dependency_floor_ci_bundle
      check published_version_check release_changelog release_publish
    ])
    ci_bundle = results.find { |result| result.phase == "dependency_floor_ci_bundle" }
    expect(ci_bundle).to be_ok
    expect(ci_bundle.stdout).to include("ci bundle gemfile:")
    expect(ci_bundle.stdout).to include("gemfiles/dep_heads.gemfile")
    expect(ci_bundle.stdout).to include("validated CI bundle dep_heads.gemfile after 1 attempt(s)")
    expect(workflow).not_to have_received(:sleep)
  end

  it "validates CI job env BUNDLE_GEMFILE before releasing dependents" do
    write_release_config(
      release_env: fake_bundle_env(<<~BASH)
        if [[ "$BUNDLE_GEMFILE" == *"Appraisal.root.gemfile" && "$BUNDLE_LOCKFILE" == *"dependency-floor-ci-bundles"* ]]; then
          printf 'ci env bundle gemfile: %s\\n' "$BUNDLE_GEMFILE"
          if [ "$*" != "lock --update alpha --add-checksums" ]; then
            printf 'unexpected bundle command: %s\\n' "$*" >&2
            exit 1
          fi
        fi
      BASH
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 1.0", ">= 1.0.0"]})
    write_env_bundle_workflow(beta, "Appraisal.root.gemfile")
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, publish: true, commit: false, validate_ci_bundles: true, jobs: 1)

    allow(workflow).to receive(:prompt_for_gem_signing_password)
    allow(workflow).to receive(:released_version?).and_return(false)
    allow(workflow).to receive(:sleep)

    results = workflow.results

    expect(results.map(&:phase)).to eq(%w[
      check published_version_check release_changelog release_publish dependency_floor dependency_floor_lockfiles dependency_floor_bundle_install dependency_floor_ci_bundle
      check published_version_check release_changelog release_publish
    ])
    ci_bundle = results.find { |result| result.phase == "dependency_floor_ci_bundle" }
    expect(ci_bundle).to be_ok
    expect(ci_bundle.stdout).to include("ci env bundle gemfile:")
    expect(ci_bundle.stdout).to include("Appraisal.root.gemfile")
    expect(ci_bundle.stdout).to include("validated CI bundle Appraisal.root.gemfile after 1 attempt(s)")
    expect(workflow).not_to have_received(:sleep)
  end

  it "excludes root-Gemfile-only family dependencies from an appraisal CI bundle refresh" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    nomono = ready_member_with_gemspec("nomono", version: "1.2.3")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 1.0", ">= 1.0.0"]})
    beta.release_dependencies = %w[alpha nomono]
    File.write(File.join(beta.root, "Gemfile"), <<~RUBY)
      source "https://gem.coop"
      gemspec
      gem "nomono"
    RUBY
    appraisal_gemfile = File.join(beta.root, "Appraisal.root.gemfile")
    File.write(appraisal_gemfile, "source \"https://gem.coop\"\ngemspec\n")
    workflow = described_class.new(command: "release", config: config, members: [alpha, nomono, beta], execute: true, publish: true)

    active_members = workflow.send(:active_release_dependencies_for_gemfile, beta, appraisal_gemfile, [alpha, nomono])

    expect(active_members).to eq([alpha])
  end

  it "stops before releasing a dependent when direct CI appraisal gemfiles cannot resolve just-published floors" do
    write_release_config(
      release_env: fake_bundle_env(<<~BASH)
        if [[ "$BUNDLE_GEMFILE" == *"gemfiles/dep_heads.gemfile" && "$BUNDLE_LOCKFILE" == *"dependency-floor-ci-bundles"* ]]; then
          printf 'missing alpha from CI bundle\\n' >&2
          exit 1
        fi
      BASH
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 1.0", ">= 1.0.0"]})
    write_direct_bundle_workflow(beta, "gemfiles/dep_heads.gemfile")
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, publish: true, commit: false, validate_ci_bundles: true, jobs: 1)

    allow(workflow).to receive(:prompt_for_gem_signing_password)
    allow(workflow).to receive(:released_version?).and_return(false)
    allow(workflow).to receive(:sleep)

    results = workflow.results

    expect(results.map(&:phase)).to eq(%w[
      check published_version_check release_changelog release_publish dependency_floor dependency_floor_lockfiles dependency_floor_bundle_install dependency_floor_ci_bundle
    ])
    ci_bundle = results.last
    expect(ci_bundle).not_to be_ok
    expect(ci_bundle.stderr).to include("missing alpha from CI bundle")
    expect(ci_bundle.reason).to eq("dependency floor CI bundle validation failed for dep_heads.gemfile after 15 attempt(s)")
    expect(workflow).to have_received(:sleep).with(15).exactly(14).times
  end

  it "waits and refreshes dependent lockfiles before committing dependency floors" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 1.0", ">= 1.0.0"]})
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, publish: true, jobs: 1)
    phases = []
    runner = lambda do |member:, phase:, command:, **_options|
      phases << phase
      if phase == "dependency_floor_lockfiles"
        File.write(File.join(member.root, "Gemfile.lock"), <<~LOCK)
          GEM
            specs:
              alpha (1.2.3)

          CHECKSUMS
            alpha (1.2.3) sha256=abc123
        LOCK
      end
      Kettle::Family::CommandResult.new(
        member.name,
        phase,
        command,
        member.root,
        0,
        true,
        phase,
        "",
        0.0,
        false,
        nil
      )
    end

    memo = []
    workflow.send(:append_dependency_floor_results, released_members: [alpha], dependent_members: [beta], runner: runner, memo: memo)

    expect(memo.map(&:phase)).to eq(%w[
      dependency_floor dependency_floor_lockfiles dependency_floor_bundle_install published_version_check commit_dependency_floor
    ])
    # The gate runs PublishedVersionCheck directly rather than through the
    # runner, so the executed command sequence is unchanged.
    expect(phases).to eq(%w[dependency_floor_lockfiles dependency_floor_bundle_install commit_dependency_floor])
    expect(memo.last.command.join(" ")).to include("Gemfile.lock")
  end

  it "refreshes a dependent lockfile whenever it raises a gemspec floor" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 1.0", ">= 1.0.0"]})
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, publish: true, commit: false, jobs: 1)
    allow(workflow).to receive(:active_release_dependency_names).and_return([])
    runner = lambda do |member:, phase:, command:, **_options|
      if phase == "dependency_floor_lockfiles"
        File.write(File.join(member.root, "Gemfile.lock"), <<~LOCK)
          GEM
            specs:
              alpha (1.2.3)

          CHECKSUMS
            alpha (1.2.3) sha256=abc123
        LOCK
      end
      Kettle::Family::CommandResult.new(member.name, phase, command, member.root, 0, true, phase, "", 0.0, false, nil)
    end
    memo = []

    workflow.send(:append_dependency_floor_results, released_members: [alpha], dependent_members: [beta], runner: runner, memo: memo)

    expect(memo.map(&:phase)).to eq(%w[
      dependency_floor dependency_floor_lockfiles dependency_floor_bundle_install
    ])
    expect(memo.find { |result| result.phase == "dependency_floor_lockfiles" }.command).to eq(
      %w[bundle lock --update alpha --add-checksums]
    )
  end

  it "refreshes and commits dependent lockfiles when the dependency floor is already current" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 1.0", ">= 1.2.3"]})
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, publish: true, jobs: 1)
    phases = []
    runner = lambda do |member:, phase:, command:, **_options|
      phases << phase
      if phase == "dependency_floor_lockfiles"
        File.write(File.join(member.root, "Gemfile.lock"), <<~LOCK)
          GEM
            specs:
              alpha (1.2.3)

          CHECKSUMS
            alpha (1.2.3) sha256=abc123
        LOCK
      end
      Kettle::Family::CommandResult.new(member.name, phase, command, member.root, 0, true, phase, "", 0.0, false, nil)
    end

    memo = []
    workflow.send(:append_dependency_floor_results, released_members: [alpha], dependent_members: [beta], runner: runner, memo: memo)

    expect(memo.map(&:phase)).to eq(
      %w[dependency_floor_lockfiles dependency_floor_bundle_install published_version_check commit_dependency_floor]
    )
    expect(phases).to eq(%w[dependency_floor_lockfiles dependency_floor_bundle_install commit_dependency_floor])
    expect(memo.find { |result| result.phase == "dependency_floor_bundle_install" }.command).to eq(%w[bundle install])
    expect(memo.last.command.join(" ")).to include("Gemfile.lock")
  end

  # The reconcile commit records whatever the preceding bundle install
  # resolved, and that resolution runs against the local gem dir. Without this
  # gate a locally built unreleased version gets committed into the tracked
  # lockfile, and the failure only surfaces much later as an opaque bundler
  # error during release lockfile reset. Observed live: kettle-jem 7.1.28 ->
  # 7.1.29 committed by a release run that then aborted at step 0.
  it "blocks the dependency floor commit when the refreshed lockfile pins an unpublished version" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 1.0", ">= 1.2.3"]})
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, publish: true, jobs: 1)
    executed = []
    runner = lambda do |member:, phase:, command:, **_options|
      executed << phase
      if phase == "dependency_floor_lockfiles"
        # Models the real failure: the released member (alpha) is correct and
        # has its checksum, but a toolchain dependency that is NOT a family
        # member got pinned at a locally installed unreleased version. The
        # existing floor diagnostics only validate checksums for released
        # members, so nothing else catches this.
        File.write(File.join(member.root, "Gemfile.lock"), <<~LOCK)
          GEM
            remote: https://gem.coop/
            specs:
              alpha (1.2.3)
              kettle-jem (9.9.9)

          CHECKSUMS
            alpha (1.2.3) sha256=abc123
            kettle-jem (9.9.9) sha256=deadbeef
        LOCK
      end
      Kettle::Family::CommandResult.new(member.name, phase, command, member.root, 0, true, phase, "", 0.0, false, nil)
    end
    allow(Kettle::Dev::RubyGemsVersions).to receive(:published_version_numbers) do |name, **_opts|
      (name == "kettle-jem") ? ["7.1.28"] : ["1.2.3"]
    end

    memo = []
    workflow.send(:append_dependency_floor_results, released_members: [alpha], dependent_members: [beta], runner: runner, memo: memo)

    expect(executed).not_to include("commit_dependency_floor")
    expect(memo.map(&:phase)).to include("published_version_check")
    gate = memo.find { |result| result.phase == "published_version_check" }
    expect(gate).not_to be_ok
    expect(gate.stdout).to include("kettle-jem 9.9.9")
  end

  it "commits the dependency floor when the refreshed lockfile pins only published versions" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 1.0", ">= 1.2.3"]})
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, publish: true, jobs: 1)
    executed = []
    runner = lambda do |member:, phase:, command:, **_options|
      executed << phase
      if phase == "dependency_floor_lockfiles"
        File.write(File.join(member.root, "Gemfile.lock"), <<~LOCK)
          GEM
            remote: https://gem.coop/
            specs:
              alpha (1.2.3)

          CHECKSUMS
            alpha (1.2.3) sha256=abc123
        LOCK
      end
      Kettle::Family::CommandResult.new(member.name, phase, command, member.root, 0, true, phase, "", 0.0, false, nil)
    end
    allow(Kettle::Dev::RubyGemsVersions).to receive(:published_version_numbers)
      .and_return(["1.2.3"])

    memo = []
    workflow.send(:append_dependency_floor_results, released_members: [alpha], dependent_members: [beta], runner: runner, memo: memo)

    expect(executed).to include("commit_dependency_floor")
    expect(memo.find { |result| result.phase == "published_version_check" }).to be_ok
  end

  # A gem published during this very release must not be blocked: the on-disk
  # marker kettle-release writes after confirming availability is consulted
  # ahead of PublishedVersionCheck's process memo.
  it "does not block a version the release marker says was just published" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 1.0", ">= 1.2.3"]})
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, publish: true, jobs: 1)
    executed = []
    runner = lambda do |member:, phase:, command:, **_options|
      executed << phase
      if phase == "dependency_floor_lockfiles"
        File.write(File.join(member.root, "Gemfile.lock"), <<~LOCK)
          GEM
            remote: https://gem.coop/
            specs:
              alpha (1.2.3)

          CHECKSUMS
            alpha (1.2.3) sha256=abc123
        LOCK
      end
      Kettle::Family::CommandResult.new(member.name, phase, command, member.root, 0, true, phase, "", 0.0, false, nil)
    end
    # Registry has not propagated the just-published version yet, but the
    # marker says this machine released it, so the cache must be busted and the
    # gate must not fire on a stale answer.
    allow(Kettle::Dev::RubyGemsVersions).to receive(:recently_released?)
      .with("alpha", "1.2.3").and_return(true)
    allow(Kettle::Dev::RubyGemsVersions).to receive(:published_version_numbers)
      .and_return(["1.2.3"])

    memo = []
    workflow.send(:append_dependency_floor_results, released_members: [alpha], dependent_members: [beta], runner: runner, memo: memo)

    expect(executed).to include("commit_dependency_floor")
    expect(memo.find { |result| result.phase == "published_version_check" }).to be_ok
  end

  it "stops dependency reconciliation when installing a refreshed bundle fails" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 1.0", ">= 1.2.3"]})
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, publish: true, jobs: 1)
    runner = lambda do |member:, phase:, command:, **_options|
      if phase == "dependency_floor_lockfiles"
        File.write(File.join(member.root, "Gemfile.lock"), <<~LOCK)
          GEM
            specs:
              alpha (1.2.3)

          CHECKSUMS
            alpha (1.2.3) sha256=abc123
        LOCK
      end
      failed = phase == "dependency_floor_bundle_install"
      Kettle::Family::CommandResult.new(member.name, phase, command, member.root, failed ? 1 : 0, !failed, "", failed ? "bundle install failed" : "", 0.0, false, failed ? "bundle install failed" : nil)
    end

    memo = []
    workflow.send(:append_dependency_floor_results, released_members: [alpha], dependent_members: [beta], runner: runner, memo: memo)

    expect(memo.map(&:phase)).to eq(%w[dependency_floor_lockfiles dependency_floor_bundle_install])
    expect(memo.last).not_to be_ok
    expect(memo.last.command).to eq(%w[bundle install])
  end

  it "reconciles published family dependencies before a resumed release" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 1.0", ">= 1.0.0"]})
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [beta],
      family_members: [alpha, beta],
      execute: true,
      publish: true,
      commit: false,
      jobs: 1
    )
    allow(workflow).to receive(:released_version?).with("alpha", "1.2.3").and_return(true)
    runner = lambda do |member:, phase:, command:, **_options|
      if phase == "dependency_floor_lockfiles"
        File.write(File.join(member.root, "Gemfile.lock"), <<~LOCK)
          GEM
            specs:
              alpha (1.2.3)

          CHECKSUMS
            alpha (1.2.3) sha256=abc123
        LOCK
      end
      Kettle::Family::CommandResult.new(
        member.name,
        phase,
        command,
        member.root,
        0,
        true,
        phase,
        "",
        0.0,
        false,
        nil
      )
    end

    memo = []
    allow(workflow).to receive(:release_command_runner).and_return(runner)
    workflow.send(:release_dependency_floor_reconciliation_results, [beta]).each { |result| memo << result }

    expect(memo.map(&:phase)).to eq(%w[dependency_floor dependency_floor_lockfiles dependency_floor_bundle_install])
    expect(File.read(beta.gemspec_path)).to include('"alpha", "~> 1.0", ">= 1.2.3"')
  end

  it "defers dependent lockfile refreshes until all selected sibling dependencies are released" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    beta = ready_member_with_gemspec(
      "beta",
      dependencies: {
        "alpha" => ["~> 1.0", ">= 1.0.0"],
        "gamma" => ["~> 1.0", ">= 1.0.0"]
      }
    )
    gamma = ready_member_with_gemspec("gamma", version: "1.2.3")
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [alpha, beta, gamma],
      execute: true,
      publish: true,
      commit: false,
      jobs: 1
    )
    workflow.instance_variable_set(:@release_completed_member_names, ["alpha"])
    runner = ->(**_options) { raise "lockfile refresh should be deferred" }
    memo = []

    workflow.send(
      :append_dependency_floor_results,
      released_members: [alpha],
      dependent_members: [beta],
      runner: runner,
      memo: memo
    )

    expect(memo).to be_empty
    expect(File.read(beta.gemspec_path)).to include('"alpha", "~> 1.0", ">= 1.0.0"')
  end

  it "refreshes a raised runtime floor without waiting for a later Gemfile-only tool dependency" do
    write_release_config(release_env: fake_bundle_env)
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 1.0", ">= 1.0.0"]})
    gamma = ready_member_with_gemspec("gamma", version: "4.5.6")
    beta.release_dependencies = %w[alpha gamma]
    File.write(File.join(beta.root, "Gemfile"), <<~RUBY)
      source "https://gem.coop"
      gemspec
      gem "gamma", ">= 4.0"
    RUBY
    workflow = described_class.new(
      command: "release",
      config: config,
      members: [alpha, beta, gamma],
      execute: true,
      publish: true,
      commit: false,
      jobs: 1
    )
    workflow.instance_variable_set(:@release_completed_member_names, ["alpha"])
    memo = []

    workflow.send(
      :append_dependency_floor_results,
      released_members: [alpha],
      dependent_members: [beta],
      runner: workflow.send(:release_command_runner),
      memo: memo
    )

    expect(memo.map(&:phase)).to eq(%w[dependency_floor dependency_floor_lockfiles dependency_floor_bundle_install])
    expect(memo.find { |result| result.phase == "dependency_floor_lockfiles" }.command).to eq(
      %w[bundle lock --update alpha --add-checksums]
    )
  end

  it "uses a checksum-aware dependent lockfile refresh command" do
    write_release_config(
      release_env: fake_bundle_env(<<~BASH)
        if [ "$*" != "lock --update alpha --add-checksums" ]; then
          printf 'unexpected bundle command: %s\\n' "$*" >&2
          exit 1
        fi
        cat > Gemfile.lock <<'LOCK'
        GEM
          specs:
            alpha (1.2.3)

        CHECKSUMS
          alpha (1.2.3) sha256=abc123
        LOCK
      BASH
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 1.0", ">= 1.0.0"]})
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, publish: true, commit: false, jobs: 1)

    allow(workflow).to receive(:prompt_for_gem_signing_password)
    allow(workflow).to receive(:released_version?).and_return(false)
    allow(workflow).to receive(:sleep)

    results = workflow.results

    lockfile_refresh = results.find { |result| result.phase == "dependency_floor_lockfiles" }
    expect(lockfile_refresh).to be_ok
    expect(lockfile_refresh.command).to eq(%w[bundle lock --update alpha --add-checksums])
    expect(lockfile_refresh.stdout).to include("refreshed dependency floor lockfiles after 1 attempt(s)")
    expect(workflow).not_to have_received(:sleep)
  end

  it "rejects dependent lockfile refreshes that still resolve local path sources" do
    write_release_config(
      release_env: fake_bundle_env(<<~BASH)
        cat > Gemfile.lock <<'LOCK'
        PATH
          remote: /workspace/family/alpha
          specs:
            alpha (1.2.3)

        GEM
          specs:

        CHECKSUMS
          alpha (1.2.3) sha256=abc123
        LOCK
        exit 0
      BASH
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 1.0", ">= 1.0.0"]})
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, publish: true, commit: false, jobs: 1)

    allow(workflow).to receive(:prompt_for_gem_signing_password)
    allow(workflow).to receive(:released_version?).and_return(false)
    allow(workflow).to receive(:sleep)

    results = workflow.results

    lockfile_refresh = results.find { |result| result.phase == "dependency_floor_lockfiles" }
    expect(lockfile_refresh).not_to be_ok
    expect(lockfile_refresh.stderr).to include("Gemfile.lock has local path remote at line 2")
  end

  it "repairs stale checksums before retrying dependent lockfile refreshes" do
    write_release_config(
      release_env: fake_bundle_env(<<~BASH)
        attempts_file="$BUNDLE_ATTEMPTS_FILE"
        attempts=0
        if [ -f "$attempts_file" ]; then
          attempts="$(cat "$attempts_file")"
        fi
        attempts="$((attempts + 1))"
        printf '%s' "$attempts" > "$attempts_file"
        if [ "$attempts" -eq 1 ]; then
          cat > Gemfile.lock <<'LOCK'
        GEM
          specs:
            alpha (1.2.3)

        CHECKSUMS
          alpha (1.2.3) sha256=stale
        LOCK
          printf '%s\n' 'Bundler found mismatched checksums. This is a potential security risk.' >&2
          printf '%s\n' 'sha256=stale from the lockfile CHECKSUMS at Gemfile.lock:6:23' >&2
          exit 1
        fi
        cat > Gemfile.lock <<'LOCK'
        GEM
          specs:
            alpha (1.2.3)

        CHECKSUMS
          alpha (1.2.3) sha256=abc123
        LOCK
      BASH
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 1.0", ">= 1.0.0"]})
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, publish: true, commit: false, jobs: 1)

    allow(workflow).to receive(:prompt_for_gem_signing_password)
    allow(workflow).to receive(:released_version?).and_return(false)
    allow(workflow).to receive(:sleep)

    results = workflow.results

    lockfile_refresh = results.find { |result| result.phase == "dependency_floor_lockfiles" }
    expect(lockfile_refresh).to be_ok
    expect(lockfile_refresh.stdout).to include("refreshed dependency floor lockfiles after 2 attempt(s)")
    expect(File.read(File.join(beta.root, "Gemfile.lock"))).to include("alpha (1.2.3) sha256=abc123")
    expect(workflow).not_to have_received(:sleep)
  end

  it "retries dependent bundle refreshes when Bundler writes empty checksums for just-published floors" do
    write_release_config(
      release_env: fake_bundle_env(<<~BASH)
        attempts_file="$BUNDLE_ATTEMPTS_FILE"
        attempts=0
        if [ -f "$attempts_file" ]; then
          attempts="$(cat "$attempts_file")"
        fi
        attempts="$((attempts + 1))"
        printf '%s' "$attempts" > "$attempts_file"
        printf 'bundle attempt %s: %s\\n' "$attempts" "$*"
        if [ "$attempts" -lt 3 ]; then
          cat > Gemfile.lock <<'LOCK'
        GEM
          specs:
            alpha (1.2.3)

        CHECKSUMS
          alpha (1.2.3)
        LOCK
          exit 0
        fi
        cat > Gemfile.lock <<'LOCK'
        GEM
          specs:
            alpha (1.2.3)

        CHECKSUMS
          alpha (1.2.3) sha256=abc123
        LOCK
      BASH
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 1.0", ">= 1.0.0"]})
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, publish: true, commit: false, jobs: 1)

    allow(workflow).to receive(:prompt_for_gem_signing_password)
    allow(workflow).to receive(:released_version?).and_return(false)
    allow(workflow).to receive(:sleep)

    results = workflow.results

    expect(results.map(&:phase)).to eq(%w[
      check published_version_check release_changelog release_publish dependency_floor dependency_floor_lockfiles dependency_floor_bundle_install
      check published_version_check release_changelog release_publish
    ])
    lockfile_refresh = results.find { |result| result.phase == "dependency_floor_lockfiles" }
    expect(lockfile_refresh).to be_ok
    expect(lockfile_refresh.stdout).to include("bundle attempt 3: lock --update alpha --add-checksums")
    expect(lockfile_refresh.stdout).to include("refreshed dependency floor lockfiles after 3 attempt(s)")
    expect(workflow).to have_received(:sleep).with(15).twice
  end

  it "fails a non-registry dependent lockfile error without retrying" do
    write_release_config(
      release_env: fake_bundle_env("exit 1"),
      template: {
        "normalize_lockfiles" => true,
        "normalize_lockfiles_command" => [RbConfig.ruby, "-e", "puts 'normalized'"]
      },
      release_normalize_lockfiles: false
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 1.0", ">= 1.0.0"]})
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, publish: true, commit: false, jobs: 1)

    allow(workflow).to receive(:prompt_for_gem_signing_password)
    allow(workflow).to receive(:released_version?).and_return(false)
    allow(workflow).to receive(:sleep)

    results = workflow.results

    expect(results.map(&:phase)).to eq(%w[
      check published_version_check release_changelog release_publish dependency_floor dependency_floor_lockfiles
    ])
    refresh = results.last
    expect(refresh.phase).to eq("dependency_floor_lockfiles")
    expect(refresh).not_to be_ok
    expect(refresh.reason).to eq("dependency floor lockfile refresh failed after 1 attempt(s)")
    expect(workflow).not_to have_received(:sleep)
  end

  it "retries Bundler 4 PubGrub registry propagation errors for a just-released member" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "3.2.7")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 3.0", ">= 3.0.0"]})
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, publish: true, commit: false, jobs: 1)

    pubgrub_result = Kettle::Family::CommandResult.new(
      member_name: "beta",
      phase: "dependency_floor_lockfiles",
      status: 6,
      success: false,
      stdout: "",
      stderr: <<~ERR
        Because every version of beta depends on alpha >= 3.2.7
        and alpha >= 3.2.7, < 4.A could not be found in rubygems repository
        https://gem.coop/ or installed locally,
          every version of beta requires alpha >= 4.A.
      ERR
    )
    unrelated_result = Kettle::Family::CommandResult.new(
      member_name: "beta",
      phase: "dependency_floor_lockfiles",
      status: 6,
      success: false,
      stdout: "",
      stderr: "Because other >= 1.0 could not be found in rubygems repository https://gem.coop/,\n"
    )

    expect(workflow.send(:dependency_floor_registry_retryable?, result: pubgrub_result, released_members: [alpha])).to be(true)
    expect(workflow.send(:dependency_floor_registry_retryable?, result: unrelated_result, released_members: [alpha])).to be(false)
  end

  it "skips family dependency floor updates when disabled" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member_with_gemspec("alpha", version: "1.2.3")
    beta = ready_member_with_gemspec("beta", dependencies: {"alpha" => ["~> 1.0", ">= 1.0.0"]})

    results = described_class.new(command: "release", config: config, members: [alpha, beta], auto_dependency_floors: false).results

    expect(results.map(&:phase)).not_to include("dependency_floor")
  end

  it "stops assigning queued parallel release members after the first failure" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    members = %w[alpha beta gamma].map { |name| ready_member(name) }
    workflow = described_class.new(command: "release", config: config, members: members, execute: true, jobs: 1)
    released = []

    allow(workflow).to receive(:release_results_for_member) do |member, runner:, **_options|
      released << member.name
      [
        Kettle::Family::CommandResult.new(
          member_name: member.name,
          phase: "release_build",
          command: ["release"],
          workdir: member.root,
          status: (member.name == "alpha") ? 1 : 0,
          success: member.name != "alpha",
          stdout: "",
          stderr: "",
          elapsed_seconds: 0.0,
          skipped: false,
          reason: (member.name == "alpha") ? "command failed" : nil
        )
      ]
    end

    results = workflow.send(:run_release_wave, members)

    expect(released).to eq(["alpha"])
    expect(results.flatten.map(&:member_name)).to eq(["alpha"])
    expect(results.flatten.first).not_to be_ok
  end

  it "records release worker exceptions as failed member results" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    workflow = described_class.new(command: "release", config: config, members: [member], execute: true, jobs: 1)

    allow(workflow).to receive(:release_results_for_member).and_raise(Kettle::Family::Error, "1Password RubyGems OTP lookup failed: dismissed")

    results = workflow.send(:run_release_wave, [member]).flatten

    expect(results.size).to eq(1)
    expect(results.first.member_name).to eq("alpha")
    expect(results.first.phase).to eq("release_build")
    expect(results.first).not_to be_ok
    expect(results.first.reason).to eq("1Password RubyGems OTP lookup failed: dismissed")
    expect(results.first.stderr).to include("Kettle::Family::Error")
  end

  it "builds release waves from selected member dependencies" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha")
    beta = ready_member("beta", dependencies: ["alpha"])
    gamma = ready_member("gamma")
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta, gamma], execute: true, jobs: 3)

    waves = workflow.send(:release_waves, [alpha, beta, gamma])

    expect(waves.map { |wave| wave.map(&:name) }).to eq([%w[alpha gamma], %w[beta]])
  end

  it "builds release waves from release-only member dependencies" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    soup = ready_member("kettle-soup-cover")
    nomono = ready_member("nomono", release_dependencies: ["kettle-soup-cover"])
    workflow = described_class.new(command: "release", config: config, members: [soup, nomono], execute: true, jobs: 2)

    waves = workflow.send(:release_waves, [soup, nomono])

    expect(waves.map { |wave| wave.map(&:name) }).to eq([["kettle-soup-cover"], ["nomono"]])
  end

  it "keeps configured waves in order and slots an unconfigured dependency-free member into the first wave" do
    config = Kettle::Family::Config.new(
      root: @tmpdir,
      path: nil,
      data: {"release" => {"waves" => [["beta"], ["alpha"]]}}
    )
    alpha = ready_member("alpha")
    beta = ready_member("beta")
    gamma = ready_member("gamma")
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta, gamma], execute: true, jobs: 3)

    waves = workflow.send(:release_waves, [alpha, beta, gamma])

    expect(waves.map { |wave| wave.map(&:name) }).to eq([%w[beta gamma], ["alpha"]])
  end

  it "filters configured release waves to the selected members" do
    config = Kettle::Family::Config.new(
      root: @tmpdir,
      path: nil,
      data: {"release" => {"waves" => [["alpha"], ["beta"], ["gamma"]]}}
    )
    beta = ready_member("beta")
    gamma = ready_member("gamma")
    workflow = described_class.new(command: "release", config: config, members: [beta, gamma], execute: true, jobs: 2)

    waves = workflow.send(:release_waves, [beta, gamma])

    expect(waves.map { |wave| wave.map(&:name) }).to eq([["beta"], ["gamma"]])
  end

  it "rejects configured waves that place a runtime dependency later" do
    config = Kettle::Family::Config.new(
      root: @tmpdir,
      path: nil,
      data: {"release" => {"waves" => [["beta"], ["alpha"]]}}
    )
    alpha = ready_member("alpha")
    beta = ready_member("beta", dependencies: ["alpha"])
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, jobs: 2)

    expect { workflow.send(:release_waves, [alpha, beta]) }
      .to raise_error(
        Kettle::Family::Error,
        "configured release waves violate runtime dependency order: beta (wave 1) requires alpha (wave 2); move alpha to an earlier wave"
      )
  end

  it "rejects configured waves that place a runtime dependency in the same wave" do
    config = Kettle::Family::Config.new(
      root: @tmpdir,
      path: nil,
      data: {"release" => {"waves" => [["alpha", "beta"]]}}
    )
    alpha = ready_member("alpha")
    beta = ready_member("beta", dependencies: ["alpha"])
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, jobs: 2)

    expect { workflow.send(:release_waves, [alpha, beta]) }
      .to raise_error(Kettle::Family::Error, /beta \(wave 1\) requires alpha \(wave 1\)/)
  end

  it "rejects unresolved release-only dependency cycles" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = ready_member("alpha", release_dependencies: ["beta"])
    beta = ready_member("beta", release_dependencies: ["alpha"])
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, jobs: 2)

    expect { workflow.send(:release_waves, [alpha, beta]) }
      .to raise_error(Kettle::Family::Error, /configure release\.waves to break the cycle/)
  end

  it "uses a configured release wave to break a release-only dependency cycle" do
    config = Kettle::Family::Config.new(
      root: @tmpdir,
      path: nil,
      data: {"release" => {"waves" => [["beta"]]}}
    )
    alpha = ready_member("alpha", release_dependencies: ["beta"])
    beta = ready_member("beta", release_dependencies: ["alpha"])
    workflow = described_class.new(command: "release", config: config, members: [alpha, beta], execute: true, jobs: 2)

    waves = workflow.send(:release_waves, [alpha, beta])

    expect(waves.map { |wave| wave.map(&:name) }).to eq([["beta"], ["alpha"]])
  end

  it "rejects duplicate members in configured release waves" do
    alpha = ready_member("alpha")

    expect do
      Kettle::Family::ReleaseWaves.new(
        members: [alpha],
        configured_waves: [["alpha"], ["alpha"]]
      ).waves
    end.to raise_error(Kettle::Family::Error, /duplicate member\(s\): alpha/)
  end

  it "rejects cycles in hard runtime dependencies before considering release-only edges" do
    alpha = ready_member("alpha", dependencies: ["beta"])
    beta = ready_member("beta", dependencies: ["alpha"])

    expect { Kettle::Family::ReleaseWaves.new(members: [alpha, beta]).waves }
      .to raise_error(Kettle::Family::Error, /cyclic release dependency order/)
  end

  it "accepts configured runtime dependencies in earlier waves and ignores external dependencies" do
    alpha = ready_member("alpha")
    beta = ready_member("beta", dependencies: ["alpha", "external"])

    waves = Kettle::Family::ReleaseWaves.new(
      members: [alpha, beta],
      configured_waves: [["alpha"], ["beta"]]
    ).waves

    expect(waves.map { |wave| wave.map(&:name) }).to eq([["alpha"], ["beta"]])
  end

  it "slots members missing from the configured waves into the earliest wave after their dependencies" do
    root = ready_member("root")
    left = ready_member("left", dependencies: ["root"])
    right = ready_member("right", dependencies: ["root"])
    peer = ready_member("peer", dependencies: ["left"])
    # Not configured: depends on wave 2 (left) so it belongs beside peer in wave 3.
    extra = ready_member("extra", dependencies: ["left", "root"])
    # Not configured: depends on the unconfigured extra, so it follows it.
    after_extra = ready_member("after_extra", dependencies: ["extra"])
    # Not configured: no selected dependencies, so it joins the first wave.
    leaf = ready_member("leaf")

    waves = Kettle::Family::ReleaseWaves.new(
      members: [root, left, right, peer, extra, after_extra, leaf],
      configured_waves: [["root"], %w[left right], ["peer"]]
    ).waves

    expect(waves.map { |wave| wave.map(&:name) }).to eq([%w[root leaf], %w[left right], %w[peer extra], ["after_extra"]])
  end

  it "does not let a release-only edge to a later configured wave push an unconfigured member late" do
    root = ready_member("root")
    left = ready_member("left", dependencies: ["root"])
    tool = ready_member("tool", dependencies: ["left"])
    # Runtime deps are in wave 2; the Gemfile-level (release-only) edge to the
    # last-wave tool is soft, exactly as for configured members.
    extra = ready_member("extra", dependencies: ["root"], release_dependencies: %w[root tool])

    waves = Kettle::Family::ReleaseWaves.new(
      members: [root, left, tool, extra],
      configured_waves: [["root"], ["left"], ["tool"]]
    ).waves

    expect(waves.map { |wave| wave.map(&:name) }).to eq([["root"], %w[left extra], ["tool"]])
  end

  it "does not treat a reverse runtime edge as a release-only cycle" do
    root = ready_member("root")
    alpha = ready_member("alpha", dependencies: ["beta"])
    # beta only release-depends on alpha; alpha runtime-depends on beta, so
    # beta must come first. A soft edge may not override that.
    beta = ready_member("beta", dependencies: [], release_dependencies: ["alpha"])

    waves = Kettle::Family::ReleaseWaves.new(members: [root, alpha, beta], configured_waves: [["root"], ["alpha"]]).waves

    expect(waves.map { |wave| wave.map(&:name) }).to eq([%w[root beta], ["alpha"]])
  end

  it "places an unconfigured member after its gemspec development dependencies so floor refresh stays ready" do
    root = ready_member("root")
    tool = ready_member("tool", dependencies: ["root"])
    # Runtime dependency is in wave 1, but the gemspec also names tool (wave 3).
    extra = ready_member("extra", dependencies: ["root"])
    allow(Kettle::Family::DependencyFloor).to receive(:gemspec_dependency_names).and_call_original
    allow(Kettle::Family::DependencyFloor).to receive(:gemspec_dependency_names).with(extra).and_return(%w[root tool])

    waves = Kettle::Family::ReleaseWaves.new(members: [root, tool, extra], configured_waves: [["root"], ["tool"]]).waves

    expect(waves.map { |wave| wave.map(&:name) }).to eq([["root"], ["tool"], ["extra"]])
  end

  it "stops before release commands when readiness fails" do
    write_release_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = Kettle::Family::Member.new(name: "alpha", root: File.join(@tmpdir, "alpha"), gemspec_path: nil, version_file: nil, version: "1.0.0", dependencies: [])
    FileUtils.mkdir_p(member.root)

    results = described_class.new(command: "release", config: config, members: [member]).results

    expect(results.map(&:phase)).to eq(["check"])
    expect(results.first).not_to be_ok
  end

  def write_release_config(build_command: [RbConfig.ruby, "-e", "puts 'build'"], publish_command: [RbConfig.ruby, "-e", "puts 'publish'"], target_branches: nil, family: nil, family_changelog: nil, aggregate_validation: nil, version_series: nil, check: nil, changelog: nil, release_env: nil, template: nil, secrets: nil, required_remotes: nil, release_normalize_lockfiles: nil, release_waves: nil, release_allowed_local_path_roots: nil, preflight_commands: nil)
    release = {
      "build_command" => build_command,
      "publish_command" => publish_command,
      "tag_command" => [RbConfig.ruby, "-e", "puts 'tag'"],
      "push_command" => [RbConfig.ruby, "-e", "puts 'push'"]
    }
    release["target_branches"] = target_branches if target_branches
    release["preflight_commands"] = preflight_commands if preflight_commands
    release["family_changelog"] = family_changelog if family_changelog
    release["aggregate_validation"] = aggregate_validation if aggregate_validation
    release["version_series"] = version_series if version_series
    release["env"] = release_env if release_env
    release["secrets"] = secrets if secrets
    release["required_remotes"] = required_remotes if required_remotes
    release["normalize_lockfiles"] = release_normalize_lockfiles unless release_normalize_lockfiles.nil?
    release["waves"] = release_waves if release_waves
    release["allowed_local_path_roots"] = release_allowed_local_path_roots if release_allowed_local_path_roots
    config = {"release" => release}
    config["family"] = family if family
    config["template"] = template if template
    config["check"] = check if check
    config["changelog"] = changelog if changelog
    File.write(
      File.join(@tmpdir, ".kettle-family.yml"),
      YAML.dump(config)
    )
  end

  def fake_bundle_env(body = "")
    bin_dir = File.join(@tmpdir, "fake-bin")
    home_dir = File.join(@tmpdir, "fake-home")
    FileUtils.mkdir_p(bin_dir)
    FileUtils.mkdir_p(home_dir)
    File.write(File.join(home_dir, ".profile"), "PATH=#{Shellwords.escape(bin_dir)}:\"$PATH\"\nexport PATH\n")
    script_path = File.join(bin_dir, "bundle.sh")
    File.write(script_path, <<~BASH)
      #!/usr/bin/env bash
      #{body}
      cat > Gemfile.lock <<'LOCK'
      GEM
        specs:
          alpha (1.2.3)

      CHECKSUMS
        alpha (1.2.3) sha256=abc123
      LOCK
    BASH
    if Gem.win_platform?
      write_fake_ruby_executable(bin_dir, "bundle", <<~RUBY)
        exit(system("bash", #{script_path.inspect}, *ARGV) ? 0 : ($?.exitstatus || 1))
      RUBY
    else
      bundle_path = File.join(bin_dir, "bundle")
      FileUtils.cp(script_path, bundle_path)
      FileUtils.chmod("u+x", bundle_path)
    end
    {
      "PATH" => [bin_dir, ENV.fetch("PATH")].join(File::PATH_SEPARATOR),
      "HOME" => home_dir,
      "BUNDLE_ATTEMPTS_FILE" => File.join(@tmpdir, "bundle-attempts")
    }
  end

  def stub_standalone_kettle_changelog(workflow)
    allow(workflow).to receive(:installed_gem_executable)
      .with("kettle-changelog", "kettle-changelog")
      .and_return(File.join(@tmpdir, "kettle-changelog", "exe", "kettle-changelog"))
  end

  def ready_member(name, changelog: true, dependencies: [], release_dependencies: nil, version: "1.0.0", version_file: nil)
    root = File.join(@tmpdir, name)
    FileUtils.mkdir_p(File.join(root, "bin"))
    File.write(File.join(root, "Gemfile"), "source \"https://gem.coop\"\n")
    %w[Rakefile README.md LICENSE.md].each { |path| File.write(File.join(root, path), "stub\n") }
    File.write(File.join(root, "CHANGELOG.md"), "## [Unreleased]\n") if changelog
    %w[bin/rake bin/rspec].each do |path|
      full_path = File.join(root, path)
      File.write(full_path, "#!/bin/sh\n")
      FileUtils.chmod("u+x", full_path)
    end
    if version_file
      FileUtils.mkdir_p(File.dirname(version_file))
      File.write(version_file, "module #{name.split(/[-_]/).map(&:capitalize).join}; VERSION = \"1.0.0\"; end\n")
    end
    Kettle::Family::Member.new(name: name, root: root, gemspec_path: nil, version_file: version_file, version: version, dependencies: dependencies, release_dependencies: release_dependencies || dependencies)
  end

  def ready_member_with_gemspec(name, version: "1.0.0", dependencies: {})
    member = ready_member(name, dependencies: dependencies.keys)
    dependency_lines = dependencies.map do |dependency, requirements|
      %(  spec.add_dependency #{dependency.inspect}, #{Array(requirements).map(&:inspect).join(", ")})
    end
    gemspec = File.join(member.root, "#{name}.gemspec")
    File.write(gemspec, <<~RUBY)
      Gem::Specification.new do |spec|
        spec.name = #{name.inspect}
        spec.version = #{version.inspect}
        spec.summary = #{name.inspect}
        spec.authors = ["Kettle Family Spec"]
      #{dependency_lines.join("\n")}
      end
    RUBY
    File.write(File.join(member.root, "Gemfile"), "source \"https://gem.coop\"\ngemspec\n")
    Kettle::Family::Member.new(name: name, root: member.root, gemspec_path: gemspec, version_file: nil, version: version, dependencies: dependencies.keys)
  end

  def write_direct_bundle_workflow(member, bundle_gemfile)
    workflow_path = File.join(member.root, ".github", "workflows", "dep-heads.yml")
    gemfile_path = File.join(member.root, bundle_gemfile)
    FileUtils.mkdir_p(File.dirname(workflow_path))
    FileUtils.mkdir_p(File.dirname(gemfile_path))
    File.write(gemfile_path, <<~RUBY)
      source "https://gem.coop"
      gemspec path: "../"
    RUBY
    File.write(workflow_path, <<~YAML)
      name: Runtime Deps @ HEAD
      jobs:
        ruby:
          strategy:
            matrix:
              include:
                - ruby: "ruby"
                  appraisal: "dep-heads"
                  bundle_gemfile: #{bundle_gemfile.inspect}
                  direct_bundle: true
    YAML
  end

  def write_env_bundle_workflow(member, bundle_gemfile)
    workflow_path = File.join(member.root, ".github", "workflows", "truffleruby-24.2.yml")
    gemfile_path = File.join(member.root, bundle_gemfile)
    FileUtils.mkdir_p(File.dirname(workflow_path))
    File.write(gemfile_path, <<~RUBY)
      source "https://gem.coop"
      gemspec
    RUBY
    File.write(workflow_path, <<~YAML)
      name: TruffleRuby 24.2
      jobs:
        test:
          env:
            BUNDLE_GEMFILE: ${{ github.workspace }}/#{bundle_gemfile}
          steps:
            - uses: appraisal-rb/setup-ruby-flash@b22cb587431e9611d9e0a624a43872e2bbfbcd66
              with:
                bundler-cache: true
    YAML
  end

  def signed_member(name)
    member = ready_member(name)
    gemspec = File.join(member.root, "#{name}.gemspec")
    File.write(gemspec, "Gem::Specification.new do |spec|\n  spec.signing_key = 'key.pem'\nend\n")
    Kettle::Family::Member.new(name: name, root: member.root, gemspec_path: gemspec, version_file: nil, version: member.version, dependencies: [])
  end

  def family_local_env_name
    "#{File.basename(@tmpdir).gsub(/[^A-Za-z0-9]+/, "_").upcase}_DEV"
  end

  def member_with_version(name, version)
    root = File.join(@tmpdir, "#{name}-#{version}")
    FileUtils.mkdir_p(root)
    File.write(File.join(root, "Gemfile"), "stub\n")
    File.write(File.join(root, "Rakefile"), "stub\n")
    File.write(File.join(root, "README.md"), "stub\n")
    File.write(File.join(root, "LICENSE.md"), "stub\n")
    File.write(File.join(root, "CHANGELOG.md"), "## [Unreleased]\n")
    FileUtils.mkdir_p(File.join(root, "bin"))
    %w[bin/rake bin/rspec].each do |path|
      full_path = File.join(root, path)
      File.write(full_path, "#!/bin/sh\n")
      FileUtils.chmod("u+x", full_path)
    end
    Kettle::Family::Member.new(name: name, root: root, gemspec_path: nil, version_file: nil, version: version, dependencies: [])
  end
end
