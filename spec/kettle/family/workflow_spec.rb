# frozen_string_literal: true

require "fileutils"
require "gitmoji/regex"
require "tmpdir"

RSpec.describe Kettle::Family::Workflow do
  around do |example|
    Dir.mktmpdir("kettle-family-workflow-spec") do |dir|
      @tmpdir = dir
      example.run
    end
  end

  it "pushes and continues after preserving a conflicting lockfile stash" do
    write_config(command: ["ruby", "-e", "true"])
    remote = File.join(@tmpdir, "remote.git")
    seed = File.join(@tmpdir, "seed")
    git = lambda do |*args|
      output, status = Open3.capture2e("git", *args)
      raise output unless status.success?
      output
    end
    git.call("init", "--bare", remote)
    git.call("clone", remote, seed)
    git.call("-C", seed, "config", "user.email", "test@example.test")
    git.call("-C", seed, "config", "user.name", "Test")
    File.write(File.join(seed, "Gemfile.lock"), "original\n")
    git.call("-C", seed, "add", "Gemfile.lock")
    git.call("-C", seed, "commit", "-m", "initial")
    git.call("-C", seed, "push", "-u", "origin", "HEAD")
    alpha = member_at("alpha")
    beta = member_at("beta")
    [alpha, beta].each do |member|
      git.call("clone", remote, member.root)
      git.call("-C", member.root, "config", "user.email", "test@example.test")
      git.call("-C", member.root, "config", "user.name", "Test")
    end
    File.write(File.join(alpha.root, "committed.txt"), "local commit\n")
    git.call("-C", alpha.root, "add", "committed.txt")
    git.call("-C", alpha.root, "commit", "-m", "local commit")
    File.write(File.join(alpha.root, "Gemfile.lock"), "local\n")
    File.write(File.join(seed, "Gemfile.lock"), "upstream\n")
    git.call("-C", seed, "commit", "-am", "upstream")
    git.call("-C", seed, "push")
    config = Kettle::Family::Config.load(root: @tmpdir)

    results = described_class.new(command: "up", config: config, members: [alpha, beta], execute: true).results

    expect(results).to all(be_ok)
    expect(results.map { |result| [result.member_name, result.phase] }).to include(["alpha", "push"], ["alpha", "sync_stash_warning"], ["beta", "push"])
    expect(results.find { |result| result.phase == "sync_stash_warning" }.reason).to include("warning", "stash")
    expect(File.read(File.join(alpha.root, "Gemfile.lock"))).to eq("upstream\n")
    expect(git.call("-C", alpha.root, "status", "--porcelain")).to be_empty
    expect(git.call("-C", alpha.root, "stash", "show", "-p")).to include("+local")
    git.call("-C", seed, "fetch")
    branch = git.call("-C", seed, "branch", "--show-current").strip
    expect(git.call("-C", seed, "show", "origin/#{branch}:committed.txt")).to eq("local commit\n")
  end

  it "returns merged feature branches home and excludes blocked members before up" do
    write_config(command: ["ruby", "-e", "true"])
    allow(Open3).to receive(:capture3).and_call_original
    allow(Open3).to receive(:capture3).with("gh", any_args).and_return(["", "", instance_double(Process::Status, success?: false)])
    remote = File.join(@tmpdir, "remote.git")
    git = lambda do |*args|
      output, status = Open3.capture2e("git", *args)
      raise output unless status.success?
      output
    end
    git.call("init", "--bare", "--initial-branch=main", remote)
    alpha = member_at("alpha")
    beta = member_at("beta")
    [alpha, beta].each_with_index do |member, index|
      git.call("clone", remote, member.root)
      git.call("-C", member.root, "config", "user.email", "test@example.test")
      git.call("-C", member.root, "config", "user.name", "Test")
      git.call("-C", member.root, "config", "commit.gpgsign", "false")
      next unless index.zero?

      git.call("-C", member.root, "switch", "-c", "main")
      File.write(File.join(member.root, "README.md"), "seed\n")
      git.call("-C", member.root, "add", "README.md")
      git.call("-C", member.root, "commit", "-m", "seed")
      git.call("-C", member.root, "push", "-u", "origin", "main")
    end
    git.call("-C", beta.root, "fetch", "origin")
    git.call("-C", beta.root, "switch", "main")
    git.call("-C", alpha.root, "remote", "set-head", "origin", "main")
    git.call("-C", beta.root, "remote", "set-head", "origin", "main")
    # alpha: feature branch merged upstream, remote branch deleted.
    git.call("-C", alpha.root, "switch", "-c", "feat/done")
    File.write(File.join(alpha.root, "done.txt"), "done\n")
    git.call("-C", alpha.root, "add", "done.txt")
    git.call("-C", alpha.root, "commit", "-m", "done")
    git.call("-C", alpha.root, "push", "-u", "origin", "feat/done")
    git.call("-C", alpha.root, "push", "origin", "feat/done:main")
    git.call("-C", alpha.root, "push", "origin", "--delete", "feat/done")
    # beta: local-only branch that was never pushed.
    git.call("-C", beta.root, "switch", "-c", "feat/local")
    config = Kettle::Family::Config.load(root: @tmpdir)

    results = described_class.new(command: "up", config: config, members: [alpha, beta], execute: true).results

    merged = results.select { |result| result.phase == "merged_branch_check" }
    expect(merged.map { |result| [result.member_name, result.ok?] }).to eq([["alpha", true], ["beta", false]])
    expect(git.call("-C", alpha.root, "branch", "--show-current").strip).to eq("main")
    expect(git.call("-C", beta.root, "branch", "--show-current").strip).to eq("feat/local")
    expect(results.map { |result| [result.member_name, result.phase] }).to include(["alpha", "pull"], ["alpha", "push"])
    expect(results.map(&:member_name).count("beta")).to eq(1)
  end

  it "runs push once for members sharing a single git root" do
    write_config(command: ["ruby", "-e", "true"])
    repo = File.join(@tmpdir, "mono")
    FileUtils.mkdir_p(repo)
    Open3.capture2e("git", "init", repo)
    alpha = member_at("mono/alpha")
    beta = member_at("mono/beta")
    config = Kettle::Family::Config.load(root: @tmpdir)

    results = described_class.new(command: "push", config: config, members: [alpha, beta], execute: false).results

    expect(results.map(&:member_name).uniq).to eq(["mono/alpha"])
    expect(results.count { |result| result.phase == "push" }).to eq(1)
  end

  it "commits reset lockfiles once per git root with every member's pathspecs" do
    write_config(command: ["ruby", "-e", "true"])
    system("git", "init", "-q", File.join(@tmpdir, "mono"), exception: true)
    system("git", "init", "-q", File.join(@tmpdir, "solo"), exception: true)
    members = [member_at("mono/alpha"), member_at("mono/beta"), member_at("solo")]
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "reset", reset_target: "Gemfile.lock", config: config, members: members, execute: true)
    calls = []
    runner = lambda do |member:, phase:, command:, **|
      calls << [member.name, member.root, command.last]
      Kettle::Family::CommandResult.new(member.name, phase, command, member.root, 0, true, "", "", 0.0)
    end

    workflow.send(:commit_reset_lockfiles, members, runner: runner, memo: [])

    expect(calls.map(&:first)).to eq(%w[mono/alpha solo])
    expect(calls.first[1]).to eq(File.realpath(File.join(@tmpdir, "mono")))
    expect(calls.first.last).to include("alpha/Gemfile.lock", "beta/Gemfile.lock")
    expect(calls.last.last).to include("Gemfile.lock")
    expect(calls.last.last).not_to include("alpha")
  end

  describe "release upstream sync preflight" do
    def release_workflow(members:, release: nil)
      write_config(command: ["ruby", "-e", "true"])
      File.write(File.join(@tmpdir, ".kettle-family.yml"), File.read(File.join(@tmpdir, ".kettle-family.yml")) + "release:\n#{release}") if release
      described_class.new(command: "release", config: Kettle::Family::Config.load(root: @tmpdir), members: members, execute: true)
    end

    def labels(workflow)
      workflow.send(:release_preflight_phases).map { |phase| phase[:label] }
    end

    it "syncs git members to their upstream before any other release preflight phase" do
      system("git", "init", "-q", File.join(@tmpdir, "alpha"), exception: true)

      expect(labels(release_workflow(members: [member_at("alpha")])).first).to eq("upstream sync")
    end

    it "skips members outside a git work tree" do
      expect(labels(release_workflow(members: [member_at("plain")]))).not_to include("upstream sync")
    end

    it "skips branch-stack releases that sync their own target lanes" do
      system("git", "init", "-q", File.join(@tmpdir, "alpha"), exception: true)
      workflow = release_workflow(members: [member_at("alpha")], release: "  target_branches:\n    - main\n")

      expect(labels(workflow)).not_to include("upstream sync")
    end

    it "returns only failed rebase results" do
      system("git", "init", "-q", File.join(@tmpdir, "alpha"), exception: true)
      workflow = release_workflow(members: [member_at("alpha")])
      ok = Kettle::Family::CommandResult.new(member_name: "a", phase: "rebase_check", success: true)
      failed = Kettle::Family::CommandResult.new(member_name: "b", phase: "rebase_check", success: false)
      allow(Kettle::Family::RebaseCheck).to receive(:call).and_return([ok, failed])

      expect(workflow.send(:release_preflight_rebase_results)).to eq([failed])
    end
  end

  it "uses configured commands and stops on first execution failure" do
    write_config(command: [RbConfig.ruby, "-e", "exit 3"])
    alpha = member_at("alpha")
    beta = member_at("beta")
    config = Kettle::Family::Config.load(root: @tmpdir)

    results = described_class.new(command: "test", config: config, members: [alpha, beta], execute: true).results

    expect(results.size).to eq(1)
    expect(results.first.member_name).to eq("alpha")
    expect(results.first.status).to eq(3)
  end

  it "runs sibling repository test commands concurrently with a shared inclusive process ceiling" do
    barrier = File.join(@tmpdir, "test-barrier")
    command = [
      RbConfig.ruby,
      "-e",
      <<~RUBY
        require "fileutils"
        barrier = ENV.fetch("KETTLE_FAMILY_TEST_BARRIER")
        FileUtils.mkdir_p(barrier)
        File.write(File.join(barrier, Process.pid.to_s), ENV.fetch("TURBO_TESTS2_MAX_PROCESSES"))
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 3
        until Dir.children(barrier).length >= 2
          abort "test workers did not overlap" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
          sleep 0.01
        end
      RUBY
    ]
    File.write(File.join(@tmpdir, ".kettle-family.yml"), YAML.dump({
      "family" => {"mode" => "sibling_repos"},
      "commands" => {"test" => command}
    }))
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = member_at("alpha")
    beta = member_at("beta")

    results = described_class.new(
      command: "test",
      config: config,
      members: [alpha, beta],
      execute: true,
      jobs: 2,
      env_overrides: {"KETTLE_FAMILY_TEST_BARRIER" => barrier}
    ).results

    expect(results.map(&:stderr)).to all(eq(""))
    expect(results).to all(be_ok)
    expect(Dir.children(barrier)).to have_attributes(length: 2)
    expect(Dir.children(barrier).map { |name| File.read(File.join(barrier, name)) }.uniq).to eq([
      Kettle::Family::Concurrency.test_process_ceiling(wave_jobs: 2).to_s
    ])
  end

  it "runs an aggregate monorepo test suite once and reports remaining selected members as skipped" do
    command = [RbConfig.ruby, "-e", "File.write('test-ran', 'yes')"]
    File.write(File.join(@tmpdir, ".kettle-family.yml"), YAML.dump({
      "family" => {"mode" => "monorepo"},
      "test" => {"aggregate_member" => "beta"},
      "commands" => {"test" => command}
    }))
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = member_at("alpha")
    beta = member_at("beta")

    results = described_class.new(command: "test", config: config, members: [alpha, beta], execute: true).results

    expect(File).not_to exist(File.join(alpha.root, "test-ran"))
    expect(File).to exist(File.join(beta.root, "test-ran"))
    expect(results.map(&:member_name)).to eq(%w[beta alpha])
    expect(results.last.skipped).to be(true)
    expect(results.last.reason).to eq("shared monorepo suite owned by beta")
  end

  it "uses disposable worktrees for configured member-scoped monorepo tests" do
    barrier = File.join(@tmpdir, "worktree-test-barrier")
    command = [
      RbConfig.ruby,
      "-e",
      <<~RUBY
        require "fileutils"
        barrier = ENV.fetch("KETTLE_FAMILY_TEST_BARRIER")
        FileUtils.mkdir_p(barrier)
        File.write(File.join(barrier, Process.pid.to_s), Dir.pwd)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 3
        until Dir.children(barrier).length >= 2
          abort "test worktrees did not overlap" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
          sleep 0.01
        end
        File.write("test-artifact", "discard me")
      RUBY
    ]
    File.write(File.join(@tmpdir, ".kettle-family.yml"), YAML.dump({
      "family" => {"mode" => "monorepo", "members_root" => "."},
      "test" => {"monorepo_mode" => "worktrees"},
      "commands" => {"test" => command}
    }))
    alpha = member_at("alpha")
    beta = member_at("beta")
    File.write(File.join(alpha.root, "member.txt"), "alpha\n")
    File.write(File.join(beta.root, "member.txt"), "beta\n")
    [["init"], ["config", "user.email", "kettle-family@example.test"], ["config", "user.name", "Kettle Family"], ["add", "."], ["commit", "-m", "initial"]].each do |arguments|
      expect(system("git", "-C", @tmpdir, *arguments, out: File::NULL, err: File::NULL)).to be(true)
    end
    config = Kettle::Family::Config.load(root: @tmpdir)

    results = described_class.new(
      command: "test",
      config: config,
      members: [alpha, beta],
      execute: true,
      jobs: 2,
      env_overrides: {"KETTLE_FAMILY_TEST_BARRIER" => barrier}
    ).results

    expect(results.map(&:stderr)).to all(eq(""))
    expect(results).to all(be_ok)
    expect(Dir.children(barrier).map { |name| File.read(File.join(barrier, name)) }).to all(include("test-member-worktrees"))
    expect(File).not_to exist(File.join(alpha.root, "test-artifact"))
    expect(File).not_to exist(File.join(beta.root, "test-artifact"))
  end

  it "rejects an unknown monorepo test execution mode" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), YAML.dump({
      "test" => {"monorepo_mode" => "shared-checkout"}
    }))
    config = Kettle::Family::Config.load(root: @tmpdir)

    expect { config.test_monorepo_mode }.to raise_error(Kettle::Family::Error, /aggregate or worktrees/)
  end

  it "does not allocate test workers when no members are selected" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "test", config: config, members: [], execute: true)

    expect(workflow.send(:test_member_workflow_results, [])).to be_empty
  end

  it "preserves an explicit TurboTests2 ceiling for a direct family test run" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(
      command: "test",
      config: config,
      members: [],
      env_overrides: {"TURBO_TESTS2_MAX_PROCESSES" => "2"}
    )

    expect(workflow.send(:test_command_env, wave_jobs: 6)).to include("TURBO_TESTS2_MAX_PROCESSES" => "2")
  end

  it "plans default commands without executing them" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    results = described_class.new(command: "lint", config: config, members: [member]).results

    expect(results.first.skipped).to be(true)
    expect(results.first.command).to eq(["sh", "-c", "bundle exec rake rubocop_gradual"])
  end

  it "plans template preparation outside the member bundle when templating wiring is present" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    File.write(File.join(member.root, "Gemfile"), <<~RUBY)
      source "https://gem.coop"
      gemspec
      eval_gemfile "gemfiles/modular/templating.gemfile" if ENV.fetch("K_JEM_TEMPLATING", "false") == "true"
    RUBY

    workflow = described_class.new(command: "template", config: config, members: [member])
    installed_exe = File.join(@tmpdir, "installed", "kettle-jem", "exe", "kettle-jem")
    allow(workflow).to receive(:installed_gem_executable).with("kettle-jem", "kettle-jem").and_return(installed_exe)
    results = workflow.results

    expect(results.first.phase).to eq("prepare_template_dependencies")
    expect(results.first.command).to eq(["sh", "-c", "kettle-jem prepare --quiet --events"])
  end

  it "uses gitmoji-valid generated commit subjects" do
    # Commit subjects are embedded in shell command literals, so scan only the
    # generated command source rather than trying to parse shell with Ruby AST.
    subjects = %w[workflow cli].flat_map do |source|
      File.read(File.expand_path("../../../lib/kettle/family/#{source}.rb", __dir__))
        .scan(/git commit -m '([^']+)'/)
        .flatten
    end

    expect(subjects).not_to be_empty
    expect(subjects).to all(match(Gitmoji::Regex::REGEX))
    expect(subjects.map { |subject| subject =~ Gitmoji::Regex::REGEX }).to all(eq(0))
  end

  it "runs internal check results" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    results = described_class.new(command: "check", config: config, members: [member]).results

    expect(results.first.phase).to eq("check")
    expect(results.first.command).to eq(["internal", "readiness"])
  end

  it "plans Gemfile.lock resets with checksum-gap updates" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    write_lockfile(member.root, <<~LOCK)
      GEM
        remote: https://gem.coop/
        specs:
          alpha (1.0.0)
          beta (2.0.0)

      CHECKSUMS
        alpha (1.0.0)
        beta (2.0.0) sha256=abc123
    LOCK

    results = described_class.new(command: "reset", reset_target: "Gemfile.lock", config: config, members: [member], commit: false).results

    expect(results.map(&:phase)).to eq(["reset_gemfile_lock"])
    expect(results.first.command).to eq(expected_reset_command)
    expect(results.first.command).not_to include("bundle", "exec", "kettle-reset")
    expect(results.first.command.join("\n")).to include("bundler/inline", "gem \"kettle-dev\"", "https://gem.coop")
    expect(results.first.command.join("\n")).not_to include("gem install")
    expect(results.first.skipped).to be(true)
  end

  it "omits the member changelog dependency for a shared root changelog reset" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      changelog:
        mode: root
    YAML
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    workflow = described_class.new(command: "reset", reset_target: "Gemfile.lock", config: config, members: [member], commit: false)

    expect(workflow.results.first.command).to include("--skip-changelog-dependency")
  end

  it "executes Gemfile.lock resets with local path environments disabled" do
    skip "Windows .cmd wrappers cannot preserve the multiline Ruby -e argument used by the real reset command" if Gem.win_platform?

    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      family:
        local_path_env: KETTLE_DEV_DEV
      release:
        disable_local_path_env:
          - K_JEM_TEMPLATING
    YAML
    fake_bin = File.join(@tmpdir, "bin")
    FileUtils.mkdir_p(fake_bin)
    fake_ruby = write_fake_reset_ruby(fake_bin)
    write_fake_ruby_executable(fake_bin, "bundle", <<~RUBY)
      File.write("bundle-reset.txt", [ARGV.join(" "), ENV["KETTLE_DEV_DEV"], ENV["BUNDLE_GEMFILE"]].join("\\n"))
      File.write("Gemfile.lock", <<~LOCK)
        GEM
          remote: https://gem.coop/
          specs:
            alpha (1.0.0)

        CHECKSUMS
          alpha (1.0.0) sha256=abc123
      LOCK
      exit(0)
    RUBY
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    write_gemfile(member.root)
    write_lockfile(member.root, <<~LOCK)
      PATH
        remote: #{@tmpdir}/beta
        specs:
          beta (2.0.0)

      GEM
        remote: https://gem.coop/
        specs:
          alpha (1.0.0)

      CHECKSUMS
        alpha (1.0.0)
    LOCK

    results = described_class.new(
      command: "reset",
      reset_target: "Gemfile.lock",
      config: config,
      members: [member],
      execute: true,
      commit: false,
      env_overrides: {
        "KETTLE_FAMILY_RESET_RUBY" => fake_ruby,
        "PATH" => prepend_path(fake_bin)
      }
    ).results

    expect(results.map(&:phase)).to eq(["reset_gemfile_lock"])
    expect(results.first).to be_ok
    expect(File.read(File.join(member.root, "bundle-reset.txt"))).to eq("lock --update --add-checksums\nfalse\n#{Kettle::Family::Paths.canonical(File.join(member.root, "Gemfile"))}")
    expect(results.first.command).to include("release-lockfiles")
    expect(File.read(File.join(member.root, "reset-helper.txt"))).to include("true", "\n")
  end

  it "executes Gemfile.lock resets without materializing the broken member bundle" do
    skip "Windows .cmd wrappers cannot preserve the multiline Ruby -e argument used by the real reset command" if Gem.win_platform?

    fake_bin = File.join(@tmpdir, "bin")
    FileUtils.mkdir_p(fake_bin)
    fake_ruby = write_fake_reset_ruby(fake_bin)
    write_fake_ruby_executable(fake_bin, "bundle", <<~RUBY)
      File.write("bundle-reset.txt", [ARGV.join(" "), ENV["BUNDLE_GEMFILE"]].join("\\n"))
      File.write("Gemfile.lock", <<~LOCK)
        GEM
          remote: https://gem.coop/
          specs:
            kettle-dev (2.3.10)

        CHECKSUMS
          kettle-dev (2.3.10) sha256=abc123
      LOCK
      exit(0)
    RUBY
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    write_gemfile(member.root)
    write_lockfile(member.root, <<~LOCK)
      PATH
        remote: .
        specs:
          alpha (1.0.0)

      GEM
        remote: https://gem.coop/
        specs:
          kettle-dev (999.999.999)

      CHECKSUMS
        kettle-dev (999.999.999)
    LOCK

    results = described_class.new(
      command: "reset",
      reset_target: "Gemfile.lock",
      config: config,
      members: [member],
      execute: true,
      commit: false,
      env_overrides: {
        "KETTLE_FAMILY_RESET_RUBY" => fake_ruby,
        "PATH" => prepend_path(fake_bin)
      }
    ).results

    expect(results.map(&:phase)).to eq(["reset_gemfile_lock"])
    expect(results.first).to be_ok
    expect(File.read(File.join(member.root, "bundle-reset.txt"))).to eq("lock --update --add-checksums\n#{Kettle::Family::Paths.canonical(File.join(member.root, "Gemfile"))}")
    expect(results.first.command).to include("release-lockfiles")
    expect(File.read(File.join(member.root, "reset-helper.txt"))).to include("true", "\n")
  end

  it "fails Gemfile.lock resets that leave release-invalid lockfiles" do
    fake_bin = File.join(@tmpdir, "bin")
    FileUtils.mkdir_p(fake_bin)
    fake_ruby = write_fake_reset_ruby(fake_bin)
    write_fake_ruby_executable(fake_bin, "bundle", <<~RUBY)
      File.write("Gemfile.lock", <<~LOCK)
        PATH
          remote: #{@tmpdir}/beta
          specs:
            beta (2.0.0)

        GEM
          remote: https://gem.coop/
          specs:
            alpha (1.0.0)

        CHECKSUMS
          alpha (1.0.0) sha256=abc123
      LOCK
      exit(0)
    RUBY
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    write_gemfile(member.root)
    write_lockfile(member.root, <<~LOCK)
      GEM
        remote: https://gem.coop/
        specs:
          alpha (1.0.0)

      CHECKSUMS
        alpha (1.0.0)
    LOCK

    results = described_class.new(
      command: "reset",
      reset_target: "Gemfile.lock",
      config: config,
      members: [member],
      execute: true,
      commit: false,
      env_overrides: {
        "KETTLE_FAMILY_RESET_RUBY" => fake_ruby,
        "PATH" => prepend_path(fake_bin)
      }
    ).results

    expect(results.map(&:phase)).to eq(%w[reset_gemfile_lock reset_gemfile_lock_readiness])
    expect(results.last).not_to be_ok
    expect(results.last.stderr).to include("Gemfile.lock has local path remote")
  end

  it "plans GitHub Actions SHA pin writes with the default patch upgrade" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    results = described_class.new(command: "gha-sha-pins", config: config, members: [member]).results

    expect(results.first.phase).to eq("gha-sha-pins")
    expect(results.first.command.first).to eq(RbConfig.ruby)
    expect(results.first.command[1]).to end_with("/exe/kettle-gha-pins")
    expect(results.first.command).to include("--write", "--upgrade", "patch", "--events")
  end

  it "uses the standalone GHA executable for member pin commands" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    workflow = described_class.new(command: "gha-sha-pins", config: config, members: [member], execute: true)
    executable = File.join(@tmpdir, "kettle-gha-pins")
    allow(workflow).to receive(:standalone_gha_sha_pins_command).and_return([RbConfig.ruby, executable])

    expect(workflow.send(:workflow_command, member)).to eq(
      [RbConfig.ruby, executable, "--write", "--upgrade", "patch", "--offline", "--events"]
    )
  end

  it "reviews family action metadata once before running member pin updates offline" do
    fake_bin = File.join(@tmpdir, "bin")
    FileUtils.mkdir_p(fake_bin)
    gha_executable = File.join(fake_bin, "kettle-gha-pins")
    File.write(gha_executable, <<~RUBY)
      #!/usr/bin/env ruby
      require "json"
      File.open("gha-calls.log", "a") { |file| file.puts(ARGV.join(" ")) }
      if ARGV.include?("--list")
        puts JSON.generate("schema_version" => 1, "repositories" => ["actions/checkout"])
      elsif ARGV.include?("--review")
        puts JSON.generate("mode" => "review", "repositories" => [{"repository" => "actions/checkout"}])
      end
    RUBY
    FileUtils.chmod("+x", gha_executable)
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = member_at("alpha")
    beta = member_at("beta")

    workflow = described_class.new(
      command: "gha-sha-pins",
      config: config,
      members: [alpha, beta],
      execute: true,
      commit: false,
      env_overrides: {"PATH" => prepend_path(fake_bin)}
    )
    allow(workflow).to receive(:standalone_gha_sha_pins_command).and_return([RbConfig.ruby, gha_executable])
    allow(workflow).to receive(:command_for).with("gha-sha-pins").and_return([RbConfig.ruby, gha_executable])

    results = workflow.results

    expect(results.map(&:phase)).to eq(%w[gha_sha_pins_list gha_sha_pins_list gha_sha_pins_review gha-sha-pins gha-sha-pins])
    member_commands = results.select { |result| result.phase == "gha-sha-pins" }.map(&:command)
    expect(member_commands).to all(satisfy { |command| command.join(" ").include?("--offline") })
    expect(File.read(File.join(alpha.root, "gha-calls.log")).lines.grep(/--list/).length).to eq(1)
    expect(File.read(File.join(beta.root, "gha-calls.log")).lines.grep(/--list/).length).to eq(1)
    expect(File.read(File.join(alpha.root, "gha-calls.log")).lines.grep(/--review/).length).to eq(1)
  end

  it "plans full bundle updates by default" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    results = described_class.new(command: "bup", config: config, members: [member]).results

    expect(results.first.phase).to eq("bup")
    expect(results.first.command).to eq(%w[bundle update --all])
    expect(results.fetch(1).phase).to eq("commit_bundle_update")
  end

  it "reports bup phase progress and identifies completed, failed and unfinished members" do
    fake_bin = File.join(@tmpdir, "bin")
    FileUtils.mkdir_p(fake_bin)
    write_fake_ruby_executable(fake_bin, "bundle", 'exit(Dir.pwd.end_with?("beta") ? 1 : 0)')
    config = Kettle::Family::Config.load(root: @tmpdir)
    members = %w[alpha beta gamma].map { |name| member_at(name) }
    progress = StringIO.new
    workflow = described_class.new(command: "bup", config: config, members: members, execute: true, commit: false, jobs: 1,
      progress_io: progress, env_overrides: {"PATH" => prepend_path(fake_bin)})

    results = workflow.results

    expect(results.map(&:ok?)).to eq([true, false])
    expect(progress.string).to include("bup started", "bup ok", "bup failed", "completed: alpha; failed: beta; unfinished: ; unstarted: gamma")
  end

  it "reports unfinished members when bup is interrupted" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    members = %w[alpha beta].map { |name| member_at(name) }
    progress = StringIO.new
    runner = instance_double(Kettle::Family::CommandRunner)
    allow(Kettle::Family::CommandRunner).to receive(:new).and_return(runner)
    allow(runner).to receive(:call).and_raise(Interrupt)
    workflow = described_class.new(command: "bup", config: config, members: members, execute: true, jobs: 1, progress_io: progress)

    expect { workflow.results }.to raise_error(Interrupt)
    expect(progress.string).to include("bup interrupted", "completed: ; failed: -; unfinished: alpha; unstarted: beta")
  end

  it "runs sibling-repo bup concurrently within the network-throttled jobs cap" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    members = %w[alpha beta].map { |name| member_at(name) }
    barrier = Queue.new
    release = Queue.new
    runner = instance_double(Kettle::Family::CommandRunner)
    allow(Kettle::Family::CommandRunner).to receive(:new).and_return(runner)
    allow(runner).to receive(:call) do |member:, phase:, **|
      barrier << member.name
      release.pop
      Kettle::Family::CommandResult.new(member.name, phase, %w[bundle update --all], member.root, 0, true, "", "", 0.0, false, nil)
    end
    workflow = described_class.new(command: "bup", config: config, members: members, execute: true, commit: false, jobs: 2)

    worker = Thread.new { workflow.results } # rubocop:disable ThreadSafety/NewThread -- verifies concurrent sibling-repo bup scheduling.
    expect(2.times.map { barrier.pop }.sort).to eq(%w[alpha beta])
    2.times { release << true }
    results = worker.value

    expect(results.map(&:member_name)).to eq(%w[alpha beta])
    expect(results).to all(be_ok)
  end

  it "updates a sibling-family root before members without committing the root lockfile" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), YAML.dump({"family" => {"mode" => "sibling_repos"}}))
    write_gemfile(@tmpdir)
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    results = described_class.new(command: "bup", config: config, members: [member]).results

    expect(results.map(&:phase)).to eq(%w[family_root_bup bup commit_bundle_update])
    expect(results.first).to have_attributes(member_name: config.family_name, workdir: @tmpdir)
    expect(results.none? { |result| result.phase == "commit_family_root_bundle_update" }).to be(true)
  end

  it "executes sibling-family root and member bundle updates in root-first order" do
    fake_bin = File.join(@tmpdir, "bin")
    call_log = File.join(@tmpdir, "bundle-calls.log")
    FileUtils.mkdir_p(fake_bin)
    write_fake_ruby_executable(fake_bin, "bundle", <<~RUBY)
      File.open(ENV.fetch("BUNDLE_CALL_LOG"), "a") do |file|
        file.puts([Dir.pwd, *ARGV].join("|"))
      end
    RUBY
    File.write(File.join(@tmpdir, ".kettle-family.yml"), YAML.dump({"family" => {"mode" => "sibling_repos"}}))
    write_gemfile(@tmpdir)
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    results = described_class.new(
      command: "bup",
      config: config,
      members: [member],
      execute: true,
      commit: false,
      env_overrides: {
        "BUNDLE_CALL_LOG" => call_log,
        "PATH" => prepend_path(fake_bin)
      }
    ).results

    expect(results.map(&:phase)).to eq(%w[family_root_bup bup])
    expect(File.readlines(call_log, chomp: true)).to eq([
      "#{Kettle::Family::Paths.canonical(@tmpdir)}|update|--all",
      "#{Kettle::Family::Paths.canonical(member.root)}|update|--all"
    ])
  end

  describe "bundler version preflight", :real_bundler_version_check do
    def bundler_check_result(ok:)
      Kettle::Family::CommandResult.new(
        member_name: "spec",
        phase: Kettle::Family::BundlerVersionCheck::PHASE,
        command: ["internal", Kettle::Family::BundlerVersionCheck::PHASE],
        workdir: @tmpdir,
        status: ok ? 0 : 1,
        success: ok,
        stdout: "",
        stderr: "",
        elapsed_seconds: 0.0,
        skipped: false,
        reason: ok ? nil : "Bundler drifted from the latest stable"
      )
    end

    it "stops an executing bup run at the preflight when Bundler drifted" do
      config = Kettle::Family::Config.load(root: @tmpdir)
      member = member_at("alpha")
      failing = bundler_check_result(ok: false)
      allow(Kettle::Family::BundlerVersionCheck).to receive(:call).and_return(failing)
      workflow = described_class.new(command: "bup", config: config, members: [member], execute: true)
      allow(workflow).to receive(:current_branch_results).and_return([])

      results = workflow.results

      expect(results).to eq([failing])
      expect(workflow).not_to have_received(:current_branch_results)
    end

    it "stops an executing template run at the preflight when Bundler drifted" do
      config = Kettle::Family::Config.load(root: @tmpdir)
      member = member_at("alpha")
      failing = bundler_check_result(ok: false)
      allow(Kettle::Family::BundlerVersionCheck).to receive(:call).and_return(failing)
      workflow = described_class.new(command: "template", config: config, members: [member], execute: true)
      allow(workflow).to receive(:template_with_worktree_sync_results).and_return([])

      results = workflow.results

      expect(results).to eq([failing])
      expect(workflow).not_to have_received(:template_with_worktree_sync_results)
    end

    it "runs the gated command when the preflight passes" do
      config = Kettle::Family::Config.load(root: @tmpdir)
      member = member_at("alpha")
      allow(Kettle::Family::BundlerVersionCheck).to receive(:call).and_return(bundler_check_result(ok: true))
      workflow = described_class.new(command: "bup", config: config, members: [member], execute: true)
      downstream = bundler_check_result(ok: true)
      allow(workflow).to receive(:current_branch_results).and_return([downstream])

      results = workflow.results

      expect(results).to eq([downstream])
      expect(Kettle::Family::BundlerVersionCheck).to have_received(:call)
    end

    it "does not run the check for plan (non-execute) runs of gated commands" do
      config = Kettle::Family::Config.load(root: @tmpdir)
      member = member_at("alpha")
      allow(Kettle::Family::BundlerVersionCheck).to receive(:call).and_return(bundler_check_result(ok: false))
      workflow = described_class.new(command: "bup", config: config, members: [member])
      allow(workflow).to receive(:current_branch_results).and_return([])

      workflow.results

      expect(Kettle::Family::BundlerVersionCheck).not_to have_received(:call)
    end

    it "never gates the remedy command" do
      config = Kettle::Family::Config.load(root: @tmpdir)
      member = member_at("alpha")
      allow(Kettle::Family::BundlerVersionCheck).to receive(:call).and_return(bundler_check_result(ok: false))
      workflow = described_class.new(command: "update-bundler", config: config, members: [member], execute: true)
      allow(workflow).to receive(:current_branch_results).and_return([])

      workflow.results

      expect(Kettle::Family::BundlerVersionCheck).not_to have_received(:call)
    end

    it "surfaces Bundler drift in the read-only check command without gating it" do
      config = Kettle::Family::Config.load(root: @tmpdir)
      member = member_at("alpha")
      failing = bundler_check_result(ok: false)
      allow(Kettle::Family::BundlerVersionCheck).to receive(:call).and_return(failing)
      allow(Kettle::Family::ReadinessCheck).to receive(:call).and_return(bundler_check_result(ok: true))
      workflow = described_class.new(command: "check", config: config, members: [member])

      results = workflow.send(:check_results, [member])

      expect(results).to include(failing)
    end
  end

  describe "branch checkout preflight" do
    def branch_check_result(ok:)
      Kettle::Family::CommandResult.new(
        member_name: "spec",
        phase: Kettle::Family::BranchCheckoutCheck::PHASE,
        command: ["internal", Kettle::Family::BranchCheckoutCheck::PHASE],
        workdir: @tmpdir,
        status: ok ? 0 : 1,
        success: ok,
        stdout: "",
        stderr: "",
        elapsed_seconds: 0.0,
        skipped: false,
        reason: ok ? nil : "members checked out on unexpected branches"
      )
    end

    it "stops an executing template run at the preflight on an unexpected branch" do
      config = Kettle::Family::Config.load(root: @tmpdir)
      member = member_at("alpha")
      failing = branch_check_result(ok: false)
      allow(Kettle::Family::BranchCheckoutCheck).to receive(:call).and_return(failing)
      workflow = described_class.new(command: "template", config: config, members: [member], execute: true)
      allow(workflow).to receive(:template_with_worktree_sync_results).and_return([])

      results = workflow.results

      expect(results).to eq([failing])
      expect(workflow).not_to have_received(:template_with_worktree_sync_results)
    end

    it "stops an executing bup run at the preflight on an unexpected branch" do
      config = Kettle::Family::Config.load(root: @tmpdir)
      member = member_at("alpha")
      failing = branch_check_result(ok: false)
      allow(Kettle::Family::BranchCheckoutCheck).to receive(:call).and_return(failing)
      workflow = described_class.new(command: "bup", config: config, members: [member], execute: true)
      allow(workflow).to receive(:current_branch_results).and_return([])

      results = workflow.results

      expect(results).to eq([failing])
      expect(workflow).not_to have_received(:current_branch_results)
    end

    it "forwards branch overrides to the check" do
      config = Kettle::Family::Config.load(root: @tmpdir)
      member = member_at("alpha")
      allow(Kettle::Family::BranchCheckoutCheck).to receive(:call).and_return(branch_check_result(ok: true))
      workflow = described_class.new(command: "bup", config: config, members: [member], execute: true, branch_overrides: {"alpha" => "feat/wip"})
      allow(workflow).to receive(:current_branch_results).and_return([])

      workflow.results

      expect(Kettle::Family::BranchCheckoutCheck).to have_received(:call).with(hash_including(overrides: {"alpha" => "feat/wip"}))
    end

    it "checks the actual template environment before running member commands" do
      config = Kettle::Family::Config.load(root: @tmpdir)
      member = member_at("alpha")
      allow(Kettle::Family::BranchCheckoutCheck).to receive(:call).and_return(branch_check_result(ok: true))
      workflow = described_class.new(command: "template", config: config, members: [member], execute: true, env_overrides: {"K_JEM_TEMPLATING" => "false"})

      workflow.send(:branch_checkout_preflight_results)

      expect(Kettle::Family::BranchCheckoutCheck).to have_received(:call).with(hash_including(env: hash_including("K_JEM_TEMPLATING" => "true")))
    end

    it "passes the current Gemfile preparation environment to the branch check" do
      config = Kettle::Family::Config.load(root: @tmpdir)
      alpha = member_at("alpha")
      beta = member_at("beta")
      allow(Kettle::Family::BranchCheckoutCheck).to receive(:call).and_return(branch_check_result(ok: true))
      workflow = described_class.new(command: "template", config: config, members: [alpha, beta], execute: true, env_overrides: {"KETTLE_JEM_LOCAL_GEM_EXCLUSIONS" => "shared"})
      workflow.send(:branch_checkout_preflight_results)

      expect(Kettle::Family::BranchCheckoutCheck).to have_received(:call).with(hash_including(member_envs: hash_including("alpha" => hash_including("BUNDLE_GEMFILE" => File.join(alpha.root, "Gemfile")), "beta" => hash_including("BUNDLE_GEMFILE" => File.join(beta.root, "Gemfile")))))
    end

    it "does not run the check for plan (non-execute) runs of gated commands" do
      config = Kettle::Family::Config.load(root: @tmpdir)
      member = member_at("alpha")
      allow(Kettle::Family::BranchCheckoutCheck).to receive(:call).and_return(branch_check_result(ok: false))
      workflow = described_class.new(command: "bup", config: config, members: [member])
      allow(workflow).to receive(:current_branch_results).and_return([])

      workflow.results

      expect(Kettle::Family::BranchCheckoutCheck).not_to have_received(:call)
    end

    it "never gates commands that do not mutate member bundles or history" do
      config = Kettle::Family::Config.load(root: @tmpdir)
      member = member_at("alpha")
      allow(Kettle::Family::BranchCheckoutCheck).to receive(:call).and_return(branch_check_result(ok: false))
      workflow = described_class.new(command: "test", config: config, members: [member], execute: true)
      allow(workflow).to receive(:current_branch_results).and_return([])

      workflow.results

      expect(Kettle::Family::BranchCheckoutCheck).not_to have_received(:call)
    end

    it "surfaces unexpected branches in the read-only check command without gating it" do
      config = Kettle::Family::Config.load(root: @tmpdir)
      member = member_at("alpha")
      failing = branch_check_result(ok: false)
      allow(Kettle::Family::BranchCheckoutCheck).to receive(:call).and_return(failing)
      allow(Kettle::Family::ReadinessCheck).to receive(:call).and_return(branch_check_result(ok: true))
      workflow = described_class.new(command: "check", config: config, members: [member])

      results = workflow.send(:check_results, [member])

      expect(results).to include(failing)
    end
  end

  describe "rebase preflight", :real_rebase_check do
    def rebase_result(member_name, ok:)
      Kettle::Family::CommandResult.new(
        member_name: member_name,
        phase: Kettle::Family::RebaseCheck::PHASE,
        command: ["internal", Kettle::Family::RebaseCheck::PHASE],
        workdir: @tmpdir,
        status: ok ? 0 : 1,
        success: ok,
        stdout: "",
        stderr: "",
        elapsed_seconds: 0.0,
        skipped: false,
        reason: ok ? nil : "checkout not synced to upstream"
      )
    end

    it "excludes only the member whose rebase failed and continues with the rest" do
      config = Kettle::Family::Config.load(root: @tmpdir)
      alpha = member_at("alpha")
      beta = member_at("beta")
      failing = rebase_result("alpha", ok: false)
      synced = rebase_result("beta", ok: true)
      allow(Kettle::Family::RebaseCheck).to receive(:call).and_return([failing, synced])
      downstream = rebase_result("beta", ok: true)
      workflow = described_class.new(command: "bup", config: config, members: [alpha, beta], execute: true)
      allow(workflow).to receive(:current_branch_results) do |members|
        expect(members).to eq([beta])
        [downstream]
      end

      results = workflow.results

      expect(results).to eq([failing, synced, downstream])
    end

    it "stops before the command body when every member failed to sync" do
      config = Kettle::Family::Config.load(root: @tmpdir)
      alpha = member_at("alpha")
      failing = rebase_result("alpha", ok: false)
      allow(Kettle::Family::GemfileProbe).to receive(:call).and_return({"paths" => []})
      allow(Kettle::Family::RebaseCheck).to receive(:call).and_return([failing])
      workflow = described_class.new(command: "template", config: config, members: [alpha], execute: true)
      allow(workflow).to receive(:template_with_worktree_sync_results).and_return([])

      results = workflow.results

      expect(results).to eq([failing])
      expect(workflow).not_to have_received(:template_with_worktree_sync_results)
    end

    it "passes the event tape through to the check" do
      config = Kettle::Family::Config.load(root: @tmpdir)
      alpha = member_at("alpha")
      tape = ->(event) {}
      allow(Kettle::Family::RebaseCheck).to receive(:call).and_return([rebase_result("alpha", ok: true)])
      workflow = described_class.new(command: "bup", config: config, members: [alpha], execute: true, event_tape: tape)
      allow(workflow).to receive(:current_branch_results).and_return([])

      workflow.results

      expect(Kettle::Family::RebaseCheck).to have_received(:call).with(hash_including(event_tape: tape))
    end

    it "does not run the check for plan (non-execute) runs of gated commands" do
      config = Kettle::Family::Config.load(root: @tmpdir)
      member = member_at("alpha")
      allow(Kettle::Family::RebaseCheck).to receive(:call).and_return([rebase_result("alpha", ok: false)])
      workflow = described_class.new(command: "bup", config: config, members: [member])
      allow(workflow).to receive(:current_branch_results).and_return([])

      workflow.results

      expect(Kettle::Family::RebaseCheck).not_to have_received(:call)
    end

    it "never gates release or the bundler remedy" do
      %w[release update-bundler].each do |cmd|
        config = Kettle::Family::Config.load(root: @tmpdir)
        member = member_at("alpha")
        allow(Kettle::Family::RebaseCheck).to receive(:call).and_return([rebase_result("alpha", ok: false)])
        workflow = described_class.new(command: cmd, config: config, members: [member], execute: true)
        allow(workflow).to receive(:current_branch_results).and_return([])

        workflow.results

        expect(Kettle::Family::RebaseCheck).not_to have_received(:call)
      end
    end

    it "marks member-command env as nested after its own preflight" do
      config = Kettle::Family::Config.load(root: @tmpdir)
      workflow = described_class.new(command: "template", config: config, members: [member_at("alpha")], execute: true)

      expect(workflow.send(:workflow_env)).to include("KETTLE_REBASE_NESTED" => "true")
    end

    it "does not mark member-command env when the command is ungated and nothing outer nested" do
      hide_env("KETTLE_REBASE_NESTED")
      config = Kettle::Family::Config.load(root: @tmpdir)
      workflow = described_class.new(command: "test", config: config, members: [member_at("alpha")], execute: true)

      expect(workflow.send(:workflow_env)).not_to have_key("KETTLE_REBASE_NESTED")
    end
  end

  describe "family root local-path lockfile" do
    def root_bup_workflow(adapter:, env_overrides: {"ALPHA_DEV" => "false"}, commit: true)
      File.write(File.join(@tmpdir, ".kettle-family.yml"), YAML.dump({"family" => {"mode" => "monorepo", "members_root" => "gems"}}))
      write_gemfile(@tmpdir)
      config = Kettle::Family::Config.load(root: @tmpdir)
      described_class.new(command: "bup", config: config, members: [member_at("alpha")], commit: commit, env_overrides: env_overrides, mise_adapter: adapter)
    end

    def recorded_root_calls(workflow)
      calls = []
      allow_any_instance_of(Kettle::Family::CommandRunner).to receive(:call) do |_runner, member:, phase:, command:, env: {}, **| # rubocop:disable RSpec/AnyInstance
        calls << {phase: phase, env: env}
        Kettle::Family::CommandResult.new(member.name, phase, command, member.root, 0, true, "", "", 0.0, false, nil)
      end
      workflow.send(:update_family_root_bundle, runner: Kettle::Family::CommandRunner.new(execute: false), memo: [])
      calls
    end

    let(:mise) { instance_double(Kettle::Family::MiseAdapter, trust_argv: %w[mise trust]) }

    it "refreshes Gemfile.local.lock under the root's own env after the release-mode update" do
      File.write(File.join(@tmpdir, "Gemfile.local.lock"), "local\n")
      workflow = root_bup_workflow(adapter: mise)

      calls = recorded_root_calls(workflow)

      expect(calls.map { |call| call[:phase] }).to eq(%w[family_root_bup commit_family_root_bundle_update family_root_bup_local])
      expect(calls.first[:env]).to include("ALPHA_DEV" => "false")
      expect(calls.last[:env]).to eq({})
    end

    it "refreshes Gemfile.local.lock without --commit" do
      File.write(File.join(@tmpdir, "Gemfile.local.lock"), "local\n")
      workflow = root_bup_workflow(adapter: mise, commit: false)

      expect(recorded_root_calls(workflow).map { |call| call[:phase] }).to eq(%w[family_root_bup family_root_bup_local])
    end

    it "skips the local refresh when the root has no Gemfile.local.lock" do
      workflow = root_bup_workflow(adapter: mise)

      expect(recorded_root_calls(workflow).map { |call| call[:phase] }).not_to include("family_root_bup_local")
    end

    it "skips the local refresh when mise is unavailable to reproduce the root env" do
      File.write(File.join(@tmpdir, "Gemfile.local.lock"), "local\n")
      workflow = root_bup_workflow(adapter: instance_double(Kettle::Family::MiseAdapter, trust_argv: nil))

      expect(recorded_root_calls(workflow).map { |call| call[:phase] }).not_to include("family_root_bup_local")
    end
  end

  it "updates and commits a monorepo root before member bundle updates" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), YAML.dump({"family" => {"mode" => "monorepo", "members_root" => "gems"}}))
    write_gemfile(@tmpdir)
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    results = described_class.new(command: "bup", config: config, members: [member]).results

    expect(results.map(&:phase)).to eq(%w[family_root_bup commit_family_root_bundle_update bup commit_bundle_update])
    root_commit = results.fetch(1)
    expect(root_commit).to have_attributes(member_name: config.family_name, workdir: @tmpdir)
    expect(root_commit.command.join(" ")).to include("git commit --only")
    expect(root_commit.command.join(" ")).to include("-- Gemfile.lock")
  end

  it "plans a nomono floor reconciliation before member bundle updates without editing files" do
    stub_stable_bundler_version
    member = member_at("alpha")
    File.write(File.join(member.root, "Gemfile"), <<~RUBY)
      source "https://gem.coop"
      gem "nomono", "~> 1.1", ">= 1.1.8", require: false
    RUBY
    config = Kettle::Family::Config.load(root: @tmpdir)

    workflow = described_class.new(command: "bup", config: config, members: [member])
    allow(workflow).to receive(:latest_released_nomono_version).and_return(Gem::Version.new("1.1.13"))

    results = workflow.results

    expect(results.map(&:phase)).to eq(
      %w[bup_bootstrap_dependencies bup_bootstrap_dependencies commit_bup_bootstrap bup commit_bundle_update]
    )
    expect(results.fetch(2)).to have_attributes(skipped: true)
    expect(File.read(File.join(member.root, "Gemfile"))).to include(">= 1.1.8")
  end

  it "bumps a stale nomono floor and reconciles its lockfile before the member bundle update" do
    stub_stable_bundler_version
    fake_bin = File.join(@tmpdir, "bin")
    call_log = File.join(@tmpdir, "bundle-calls.log")
    FileUtils.mkdir_p(fake_bin)
    write_fake_ruby_executable(fake_bin, "bundle", <<~RUBY)
      File.open(ENV.fetch("BUNDLE_CALL_LOG"), "a") do |file|
        file.puts([Dir.pwd, *ARGV].join("|"))
      end
    RUBY
    member = member_at("alpha")
    File.write(File.join(member.root, "Gemfile"), <<~RUBY)
      source "https://gem.coop"
      gem "nomono", "~> 1.1", ">= 1.1.8", require: false
    RUBY
    File.write(File.join(member.root, "Gemfile.lock"), "GEM\n  specs:\n    nomono (1.1.8)\n")
    config = Kettle::Family::Config.load(root: @tmpdir)

    workflow = described_class.new(
      command: "bup",
      config: config,
      members: [member],
      execute: true,
      commit: false,
      env_overrides: {
        "BUNDLE_CALL_LOG" => call_log,
        "PATH" => prepend_path(fake_bin)
      }
    )
    allow(workflow).to receive(:latest_released_nomono_version).and_return(Gem::Version.new("1.1.13"))

    results = workflow.results

    expect(results.map(&:phase)).to eq(
      %w[bup_bootstrap_dependencies bup_bootstrap_dependencies bup]
    )
    expect(File.read(File.join(member.root, "Gemfile"))).to include('gem "nomono", "~> 1.1", ">= 1.1.13"')
    canonical_member_root = Kettle::Family::Paths.canonical(member.root)
    expect(File.readlines(call_log, chomp: true)).to eq([
      "#{canonical_member_root}|_4.0.22_|update|nomono|--bundler=4.0.22",
      "#{canonical_member_root}|update|--all"
    ])
  end

  it "runs bundle install during nomono bootstrap when Gemfile.lock is missing" do
    stub_stable_bundler_version
    fake_bin = File.join(@tmpdir, "bin")
    call_log = File.join(@tmpdir, "bundle-calls.log")
    FileUtils.mkdir_p(fake_bin)
    write_fake_ruby_executable(fake_bin, "bundle", <<~RUBY)
      File.open(ENV.fetch("BUNDLE_CALL_LOG"), "a") do |file|
        file.puts([Dir.pwd, *ARGV].join("|"))
      end
    RUBY
    member = member_at("alpha")
    File.write(File.join(member.root, "Gemfile"), <<~RUBY)
      source "https://gem.coop"
      gem "nomono", "~> 1.1", ">= 1.1.8", require: false
    RUBY
    config = Kettle::Family::Config.load(root: @tmpdir)

    workflow = described_class.new(
      command: "bup",
      config: config,
      members: [member],
      execute: true,
      commit: false,
      env_overrides: {
        "BUNDLE_CALL_LOG" => call_log,
        "PATH" => prepend_path(fake_bin)
      }
    )
    allow(workflow).to receive(:latest_released_nomono_version).and_return(Gem::Version.new("1.1.13"))

    results = workflow.results

    expect(results).to all(be_ok)
    canonical_member_root = Kettle::Family::Paths.canonical(member.root)
    expect(File.readlines(call_log, chomp: true)).to eq([
      "#{canonical_member_root}|install",
      "#{canonical_member_root}|update|--all"
    ])
  end

  it "commits nomono floor edits and its reconciled lockfile before the full member update" do
    stub_stable_bundler_version
    fake_bin = File.join(@tmpdir, "bin")
    FileUtils.mkdir_p(fake_bin)
    write_fake_ruby_executable(fake_bin, "bundle", <<~RUBY)
      if ARGV.include?("nomono")
        lockfile = File.read("Gemfile.lock")
        File.write("Gemfile.lock", lockfile.sub("nomono (1.1.13)", "nomono (1.1.14)"))
      end
    RUBY
    member = member_at("alpha")
    gemfile = File.join(member.root, "Gemfile")
    local_gemfile = File.join(member.root, "gemfiles/modular/templating_local.gemfile")
    lockfile = File.join(member.root, "Gemfile.lock")
    FileUtils.mkdir_p(File.dirname(local_gemfile))
    File.write(gemfile, <<~RUBY)
      source "https://gem.coop"
      gem "nomono", "~> 1.1", ">= 1.1.13"
    RUBY
    File.write(local_gemfile, <<~RUBY)
      nomono_activation_requirements = ["~> 1.1", ">= 1.1.13"]
    RUBY
    File.write(lockfile, <<~LOCK)
      GEM
        remote: https://gem.coop/
        specs:
          nomono (1.1.13)

      DEPENDENCIES
        nomono (~> 1.1, >= 1.1.13)
    LOCK
    system("git", "-C", member.root, "init", "--quiet", exception: true)
    system("git", "-C", member.root, "config", "user.email", "kettle-family@example.test", exception: true)
    system("git", "-C", member.root, "config", "user.name", "Kettle Family", exception: true)
    system("git", "-C", member.root, "add", ".", exception: true)
    system("git", "-C", member.root, "commit", "--quiet", "-m", "Initial", exception: true)
    config = Kettle::Family::Config.load(root: @tmpdir)

    workflow = described_class.new(
      command: "bup",
      config: config,
      members: [member],
      execute: true,
      env_overrides: {"PATH" => prepend_path(fake_bin)}
    )
    allow(workflow).to receive(:latest_released_nomono_version).and_return(Gem::Version.new("1.1.14"))

    results = workflow.results

    expect(results.map(&:phase)).to eq(
      %w[bup_bootstrap_dependencies bup_bootstrap_dependencies commit_bup_bootstrap bup bundle_update_readiness commit_bundle_update]
    )
    commit_subject = `git -C #{Shellwords.escape(member.root)} log -1 --format=%s`.strip
    expect(commit_subject).to eq("🔒️ Update nomono bootstrap")
    committed_paths = `git -C #{Shellwords.escape(member.root)} show --format= --name-only HEAD`.lines.map(&:strip)
    expect(committed_paths).to contain_exactly("Gemfile", "Gemfile.lock", "gemfiles/modular/templating_local.gemfile")
    expect(Kettle::Family::GitStatus.dirty_paths(member.root)).to be_empty
  end

  it "updates the family root with bupb before member Bundler updates" do
    stub_stable_bundler_version
    File.write(File.join(@tmpdir, ".kettle-family.yml"), YAML.dump({"family" => {"mode" => "sibling_repos"}}))
    write_gemfile(@tmpdir)
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    results = described_class.new(command: "bupb", config: config, members: [member]).results

    expect(results.map(&:phase)).to eq(%w[family_root_bupb bupb commit_bundle_update])
    expect_stable_bundler_update(results.first.command)
  end

  it "unlocks family gems the root locks for release-mode bupb, so stale unpublished pins re-resolve" do
    stub_stable_bundler_version
    File.write(File.join(@tmpdir, ".kettle-family.yml"), YAML.dump({"family" => {"mode" => "sibling_repos", "local_path_env" => "KETTLE_DEV_DEV"}}))
    write_gemfile(@tmpdir)
    File.write(File.join(@tmpdir, "Gemfile.lock"), <<~LOCK)
      GEM
        remote: https://gem.coop/
        specs:
          alpha (1.0.1)
          rake (13.3.0)

      PLATFORMS
        ruby

      DEPENDENCIES
        alpha
    LOCK
    stub_env("KETTLE_DEV_DEV" => "false")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    workflow = described_class.new(command: "bupb", config: config, members: [member])

    expect(workflow.send(:family_root_workflow_command)).to eq(["bundle", "_4.0.22_", "update", "alpha", "--bundler=4.0.22"])
  end

  it "keeps the plain pinned bupb for the family root outside release mode" do
    stub_stable_bundler_version
    File.write(File.join(@tmpdir, ".kettle-family.yml"), YAML.dump({"family" => {"mode" => "sibling_repos", "local_path_env" => "KETTLE_DEV_DEV"}}))
    write_gemfile(@tmpdir)
    File.write(File.join(@tmpdir, "Gemfile.lock"), "GEM\n  remote: https://gem.coop/\n  specs:\n    alpha (1.0.1)\n\n")
    stub_env("KETTLE_DEV_DEV" => "true")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    workflow = described_class.new(command: "bupb", config: config, members: [member], env_overrides: {"KETTLE_DEV_DEV" => "true"})

    expect_stable_bundler_update(workflow.send(:family_root_workflow_command))
  end

  it "uses the newest installed stable Bundler version even when an older version is active" do
    write_config(command: [RbConfig.ruby, "-e", "exit"])
    write_gemfile(@tmpdir)
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    active_version = Gem::Version.new("4.0.21")
    installed_versions = %w[4.0.21 4.0.22 4.1.0.beta1].map do |version|
      double(version: Gem::Version.new(version))
    end

    loaded_specs = {"bundler" => double(version: active_version)}
    allow(Gem).to receive_messages(loaded_specs: loaded_specs, path: [])
    allow(Gem::Specification).to receive(:find_all_by_name).with("bundler").and_return(installed_versions)

    results = described_class.new(command: "bupb", config: config, members: [member]).results

    expect(results.first.command).to eq(["bundle", "_4.0.22_", "update", "--bundler=4.0.22"])
  end

  it "rejects bupb when no stable Bundler version is installed" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    allow(Gem).to receive_messages(loaded_specs: {}, path: [])
    allow(Gem::Specification).to receive(:find_all_by_name).with("bundler").and_return([])

    expect { described_class.new(command: "bupb", config: config, members: [member]).results }
      .to raise_error(Kettle::Family::Error, "bupb requires an installed stable Bundler version")
  end

  it "does not update the family root twice when it is itself a member" do
    write_gemfile(@tmpdir)
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = Kettle::Family::Member.new(
      name: "alpha",
      root: @tmpdir,
      gemspec_path: File.join(@tmpdir, "alpha.gemspec"),
      version: "1.0.0",
      dependencies: []
    )

    results = described_class.new(command: "bup", config: config, members: [member]).results

    expect(results.map(&:phase)).to eq(%w[bup commit_bundle_update])
  end

  it "stops before member updates when the family-root bundle update fails" do
    fake_bin = File.join(@tmpdir, "bin")
    FileUtils.mkdir_p(fake_bin)
    write_fake_ruby_executable(fake_bin, "bundle", "exit 7\n")
    write_gemfile(@tmpdir)
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    results = described_class.new(
      command: "bup",
      config: config,
      members: [member],
      execute: true,
      env_overrides: {"PATH" => prepend_path(fake_bin)}
    ).results

    expect(results.map(&:phase)).to eq(%w[family_root_bup])
    expect(results.first).not_to be_ok
    expect(results.first.status).to eq(7)
  end

  it "validates a committed monorepo root lockfile before updating members" do
    external_root = File.join(File.dirname(@tmpdir), "external-family")
    fake_bin = File.join(@tmpdir, "bin")
    FileUtils.mkdir_p(fake_bin)
    write_fake_ruby_executable(fake_bin, "bundle", <<~RUBY)
      File.write("Gemfile.lock", "PATH\\n  remote: #{external_root}\\n")
    RUBY
    File.write(File.join(@tmpdir, ".kettle-family.yml"), YAML.dump({"family" => {"mode" => "monorepo", "members_root" => "gems"}}))
    write_gemfile(@tmpdir)
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    results = described_class.new(
      command: "bup",
      config: config,
      members: [member],
      execute: true,
      env_overrides: {"PATH" => prepend_path(fake_bin)}
    ).results

    expect(results.map(&:phase)).to eq(%w[family_root_bup family_root_bundle_update_readiness])
    expect(results.last).not_to be_ok
    expect(results.last.stdout).to include("bundle update lockfile has local path remote")
  end

  it "preserves explicitly requested local path environments for bundle updates" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      family:
        local_path_env: KETTLE_DEV_DEV
    YAML
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\n")
    stub_env("KETTLE_DEV_DEV" => "true")

    workflow = described_class.new(
      command: "bup",
      config: config,
      members: [member],
      env_overrides: {"KETTLE_DEV_DEV" => "true", "K_JEM_TEMPLATING" => "true"}
    )

    expect(workflow.send(:bundle_update_env).fetch("KETTLE_DEV_DEV")).to eq("true")
    expect(workflow.send(:bundle_update_env).fetch("K_JEM_TEMPLATING")).to eq("true")
  end

  it "disables family local path environments for bundle updates even when release env already disables them" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      family:
        local_path_env: STRUCTUREDMERGE_DEV
        members_root: gems
      release:
        env:
          STRUCTUREDMERGE_DEV: false
    YAML
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    stub_env("STRUCTUREDMERGE_DEV" => "false")

    workflow = described_class.new(command: "bup", config: config, members: [member])

    expect(config.family_local_path_env).to eq("STRUCTUREDMERGE_DEV" => File.join(@tmpdir, "gems"))
    expect(workflow.send(:bundle_update_env).fetch("STRUCTUREDMERGE_DEV")).to eq("false")
  end

  it "preserves explicitly requested local path environments for bundler updates" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      family:
        local_path_env: KETTLE_DEV_DEV
    YAML
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    stub_env("KETTLE_DEV_DEV" => "yes")

    workflow = described_class.new(
      command: "bupb",
      config: config,
      members: [member],
      env_overrides: {"KETTLE_DEV_DEV" => "yes"}
    )

    expect(workflow.send(:bundle_update_env).fetch("KETTLE_DEV_DEV")).to eq("yes")
  end

  it "does not commit bundle updates that produce unrequested local path lockfile remotes" do
    fake_bin = File.join(@tmpdir, "bin")
    FileUtils.mkdir_p(fake_bin)
    write_fake_ruby_executable(fake_bin, "bundle", <<~RUBY)
      File.write("Gemfile.lock", "PATH\\n  remote: #{@tmpdir}/beta\\n")
      exit(0)
    RUBY
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    results = described_class.new(
      command: "bup",
      config: config,
      members: [member],
      execute: true,
      env_overrides: {"PATH" => prepend_path(fake_bin)}
    ).results

    expect(results.map(&:phase)).to eq(%w[bup bundle_update_readiness])
    expect(results.last).not_to be_ok
    expect(results.last.reason).to eq("bundle update produced an unexpected local-path lockfile")
    expect(results.last.stdout).to include("bundle update lockfile has local path remote")
  end

  it "commits sibling bundle updates that retain the explicitly selected development graph" do
    local_root = File.join(@tmpdir, "rubocop-lts")
    FileUtils.mkdir_p(File.join(local_root, "standard-rubocop-lts"))
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      family:
        mode: sibling_repos
        local_path_env: RUBOCOP_LTS_DEV
        local_path_root: rubocop-lts
    YAML
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    write_lockfile(member.root, <<~LOCK)
      PATH
        remote: #{local_root}/standard-rubocop-lts
        specs:
          standard-rubocop-lts (1.0.0)
    LOCK
    workflow = described_class.new(
      command: "bup",
      config: config,
      members: [member],
      execute: true,
      env_overrides: {"RUBOCOP_LTS_DEV" => local_root}
    )

    expect(workflow.send(:bundle_update_lockfile_diagnostics, member)).to be_empty
  end

  it "commits monorepo bundle updates that retain paths inside the configured family root" do
    gems_root = File.join(@tmpdir, "gems")
    member_root = File.join(gems_root, "alpha")
    FileUtils.mkdir_p(member_root)
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      family:
        mode: monorepo
        members_root: gems
        local_path_env: STRUCTUREDMERGE_DEV
    YAML
    member = Kettle::Family::Member.new(
      name: "alpha",
      root: member_root,
      gemspec_path: File.join(member_root, "alpha.gemspec"),
      version: "1.0.0",
      dependencies: []
    )
    write_lockfile(member.root, <<~LOCK)
      PATH
        remote: #{gems_root}/beta
        specs:
          beta (1.0.0)
    LOCK
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "bup", config: config, members: [member], execute: true)

    expect(workflow.send(:bundle_update_lockfile_diagnostics, member)).to be_empty
  end

  it "plans named bundle updates when bup args are provided" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    results = described_class.new(command: "bup", config: config, members: [member], bup_args: ["rake"]).results

    expect(results.first.command).to eq(%w[bundle update rake])
  end

  it "plans the appraisal root bundle check with bup" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    File.write(File.join(member.root, "Appraisal.root.gemfile"), "gemspec\n")

    results = described_class.new(command: "bup", config: config, members: [member]).results

    expect(results.map(&:phase)).to eq(%w[bup bup_appraisal_bundle_check commit_bundle_update])
    expect(results.fetch(1).command).to eq(%w[bundle check])
  end

  describe "bup appraisal root bundle probe" do
    def probe_runner(outcomes, captured = nil)
      runner = instance_double(Kettle::Family::CommandRunner)
      allow(runner).to receive(:call) do |member:, phase:, command:, env: {}|
        captured&.push([phase, command, env])
        ok = outcomes.fetch(phase)
        Kettle::Family::CommandResult.new(member.name, phase, command, member.root, ok ? 0 : 1, ok, "", "", 0.0, false, nil)
      end
      runner
    end

    def probe(runner)
      config = Kettle::Family::Config.load(root: @tmpdir)
      member = member_at("alpha")
      File.write(File.join(member.root, "Appraisal.root.gemfile"), "gemspec\n")
      bup = Kettle::Family::CommandResult.new(member.name, "bup", [], member.root, 0, true, "", "", 0.0, false, nil)
      memo = [bup]
      described_class.new(command: "bup", config: config, members: [member]).send(:bup_appraisal_results, member: member, runner: runner, memo: memo)
      memo.drop(1)
    end

    it "does nothing without an Appraisal.root.gemfile" do
      config = Kettle::Family::Config.load(root: @tmpdir)
      member = member_at("alpha")
      runner = probe_runner({})
      memo = [Kettle::Family::CommandResult.new(member.name, "bup", [], member.root, 0, true, "", "", 0.0, false, nil)]

      described_class.new(command: "bup", config: config, members: [member]).send(:bup_appraisal_results, member: member, runner: runner, memo: memo)

      expect(memo.length).to eq(1)
      expect(runner).not_to have_received(:call)
    end

    it "passes with bundle check alone when the appraisal root bundle is satisfied" do
      results = probe(probe_runner("bup_appraisal_bundle_check" => true))

      expect(results.map(&:phase)).to eq(%w[bup_appraisal_bundle_check])
      expect(results).to all(be_ok)
    end

    it "updates the appraisal root bundle when the check fails, so stale unpublished pins re-resolve" do
      results = probe(probe_runner({"bup_appraisal_bundle_check" => false, "bup_appraisal_bundle_repair" => true}, captured = []))

      expect(results.map(&:phase)).to eq(%w[bup_appraisal_bundle_repair])
      expect(results.last).to be_ok
      expect(captured.map { |(_phase, command, env)| [command, env.fetch("BUNDLE_GEMFILE"), env.fetch("BUNDLE_LOCKFILE")] }).to eq([
        [["bundle", "check"], "Appraisal.root.gemfile", "Appraisal.root.gemfile.lock"],
        [["bundle", "update"], "Appraisal.root.gemfile", "Appraisal.root.gemfile.lock"]
      ])
    end

    it "retains the failure when updating the appraisal root bundle fails" do
      results = probe(probe_runner("bup_appraisal_bundle_check" => false, "bup_appraisal_bundle_repair" => false))

      expect(results.map(&:phase)).to eq(%w[bup_appraisal_bundle_check bup_appraisal_bundle_repair])
      expect(results).to all(have_attributes(success: false))
    end
  end

  it "skips bundle update commits when commits are disabled" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    results = described_class.new(command: "bup", config: config, members: [member], commit: false).results

    expect(results.map(&:phase)).to eq(["bup"])
  end

  it "plans bundler updates" do
    stub_stable_bundler_version
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    results = described_class.new(command: "bupb", config: config, members: [member]).results

    expect(results.first.phase).to eq("bupb")
    expect_stable_bundler_update(results.first.command)
    expect(results.fetch(1).phase).to eq("commit_bundle_update")
  end

  it "updates the appraisal root lockfile and resets appraisal lockfiles with bupb" do
    stub_stable_bundler_version
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    File.write(File.join(member.root, "Appraisal.root.gemfile"), "gemspec\n")

    results = described_class.new(command: "bupb", config: config, members: [member]).results

    expect(results.map(&:phase)).to eq(%w[bupb bupb_appraisal_lock bupb_appraisal_root bupb_appraisal_reset commit_bundle_update])
    expect(results.fetch(1).command).to eq(%w[bundle lock])
    expect_stable_bundler_update(results.fetch(2).command)
    expect(results.fetch(3).command).to eq(%w[bundle exec rake appraisal:reset])
  end

  it "skips bupb lock bootstraps when the lockfiles already exist" do
    stub_stable_bundler_version
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    write_gemfile(member.root)
    write_lockfile(member.root, "locked\n")
    File.write(File.join(member.root, "Appraisal.root.gemfile"), "gemspec\n")
    File.write(File.join(member.root, "Appraisal.root.gemfile.lock"), "locked\n")

    results = described_class.new(command: "bupb", config: config, members: [member]).results

    expect(results.map(&:phase)).to eq(%w[bupb bupb_appraisal_root bupb_appraisal_reset commit_bundle_update])
  end

  it "creates missing lockfiles before update-bundler pins Bundler" do
    stub_stable_bundler_version
    fake_bin = File.join(@tmpdir, "bin")
    FileUtils.mkdir_p(fake_bin)
    write_fake_ruby_executable(fake_bin, "bundle", <<~RUBY)
      gemfile = ENV.fetch("BUNDLE_GEMFILE", "Gemfile")
      lockfile = gemfile.end_with?("Appraisal.root.gemfile") ? "Appraisal.root.gemfile.lock" : "Gemfile.lock"
      File.open("bundle-calls.txt", "a") { |file| file.puts([ARGV.join(" "), File.basename(gemfile)].inspect) }
      if ARGV.first == "lock"
        File.write(lockfile, "locked\n")
      elsif ARGV.first == "update" && !File.file?(lockfile)
        warn "This Bundle hasn't been installed yet."
        exit 1
      end
    RUBY

    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    write_gemfile(member.root)
    File.write(File.join(member.root, "Appraisal.root.gemfile"), "gemspec\n")

    results = described_class.new(
      command: "update-bundler",
      config: config,
      members: [member],
      execute: true,
      commit: false,
      env_overrides: {"PATH" => prepend_path(fake_bin)}
    ).results

    expect(results).to all(be_ok)
    expect(results.map(&:phase)).to eq(%w[bupb_lock update-bundler bupb_appraisal_lock bupb_appraisal_root bupb_appraisal_reset])
    expect(File).to exist(File.join(member.root, "Gemfile.lock"))
    expect(File).to exist(File.join(member.root, "Appraisal.root.gemfile.lock"))
  end

  it "stops update-bundler when a missing lockfile cannot be created" do
    stub_stable_bundler_version
    fake_bin = File.join(@tmpdir, "bin")
    FileUtils.mkdir_p(fake_bin)
    write_fake_ruby_executable(fake_bin, "bundle", "exit 1\n")

    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    write_gemfile(member.root)

    results = described_class.new(
      command: "update-bundler",
      config: config,
      members: [member],
      execute: true,
      commit: false,
      env_overrides: {"PATH" => prepend_path(fake_bin)}
    ).results

    expect(results.map(&:phase)).to eq(%w[bupb_lock])
    expect(results.last).not_to be_ok
  end

  it "targets Appraisal.root.gemfile.lock only for the appraisal root bupb phase" do
    stub_stable_bundler_version
    fake_bin = File.join(@tmpdir, "bin")
    FileUtils.mkdir_p(fake_bin)
    write_fake_ruby_executable(fake_bin, "bundle", <<~RUBY)
      File.open("bupb-env.txt", "a") do |file|
        file.puts([ARGV.join(" "), ENV["BUNDLE_GEMFILE"], ENV["BUNDLE_LOCKFILE"]].inspect)
      end
    RUBY

    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    File.write(File.join(member.root, "Appraisal.root.gemfile"), "gemspec\n")

    results = described_class.new(
      command: "bupb",
      config: config,
      members: [member],
      execute: true,
      commit: false,
      env_overrides: {"PATH" => prepend_path(fake_bin)}
    ).results

    expect(results).to all(be_ok)
    calls = File.readlines(File.join(member.root, "bupb-env.txt"), chomp: true)
    expect(calls).to include(include("Appraisal.root.gemfile", "Appraisal.root.gemfile.lock"))
    expect(calls.count { |call| call.include?("appraisal:reset") }).to eq(1)
  end

  it "forwards explicit family.local_path_env into bupb_appraisal_root and bupb_appraisal_reset" do
    stub_stable_bundler_version
    fake_bin = File.join(@tmpdir, "bin")
    FileUtils.mkdir_p(fake_bin)
    write_fake_ruby_executable(fake_bin, "bundle", <<~RUBY)
      File.open("bupb-local-env.txt", "a") do |file|
        file.puts([ARGV.join(" "), ENV["BUNDLE_GEMFILE"], ENV["RUBYTHEMS_DEV"]].inspect)
      end
    RUBY

    FileUtils.mkdir_p(File.join(@tmpdir, ".kettle"))
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), <<~YAML)
      family:
        name: rubythems
        mode: sibling_repos
        local_path_env: RUBYTHEMS_DEV
      release:
        graph_contract: registry_only
      members:
        roots:
          - alpha
    YAML
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    File.write(File.join(member.root, "Appraisal.root.gemfile"), "gemspec\n")

    results = described_class.new(
      command: "update-bundler",
      config: config,
      members: [member],
      execute: true,
      commit: false,
      env_overrides: {"PATH" => prepend_path(fake_bin), "RUBYTHEMS_DEV" => @tmpdir}
    ).results

    expect(results).to all(be_ok)
    calls = File.readlines(File.join(member.root, "bupb-local-env.txt"), chomp: true)
    expect(calls).to include(include("Appraisal.root.gemfile", @tmpdir))
    expect(calls).to include(include("appraisal:reset", @tmpdir))
  end

  it "plans bundle exec commands with provided args" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    results = described_class.new(command: "bex", config: config, members: [member], bex_args: %w[rake spec]).results

    expect(results.first.phase).to eq("bex")
    expect(results.first.command).to eq(%w[bundle exec rake spec])
    expect(results.fetch(1).phase).to eq("commit_bex")
  end

  it "pins every bundler-update command in the workflow source to a stable version" do
    # Regression guard for the recurring prerelease-Bundler infection: bare
    # `bundle update --bundler` resolves to whatever RubyGems reports as
    # newest (including betas), and Bundler then auto-installs that version
    # everywhere the lockfile travels. Every bundler-update command string in
    # this file must carry an explicit `--bundler=<version>` pin. Commands
    # that interpolate the pin via pinned_bundler_update_command are exercised
    # by the bupb/recovery specs above.
    source = File.read(File.join(__dir__, "..", "..", "..", "lib", "kettle", "family", "workflow.rb"))
    call_sites = source.scan(/%w\[[^\]]*update[^\]]*--bundler\](?!.*bundler=)/)
    expect(call_sites).to be_empty,
      "unpinned bundler-update command found in workflow.rb: #{call_sites.inspect}. " \
      "Use pinned_bundler_update_command instead — a bare --bundler installs prereleases."
  end

  it "skips bundle exec commits when commits are disabled" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    results = described_class.new(command: "bex", config: config, members: [member], bex_args: %w[rake spec], commit: false).results

    expect(results.map(&:phase)).to eq(["bex"])
  end

  it "plans GitHub Actions SHA pin checks with the selected upgrade level" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    results = described_class.new(
      command: "gha-sha-pins",
      config: config,
      members: [member],
      gha_sha_pins_check: true,
      gha_sha_pins_upgrade: "minor"
    ).results

    expect(results.first.command.first).to eq(RbConfig.ruby)
    expect(results.first.command[1]).to end_with("/exe/kettle-gha-pins")
    expect(results.first.command).to include("--check", "--upgrade", "minor", "--events")
  end

  it "plans member workflow commands across member-local target branches" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    File.write(File.join(member.root, ".kettle-family.yml"), <<~YAML)
      release:
        target_branches:
          - r1
          - r2
    YAML

    results = described_class.new(command: "lint", config: config, members: [member]).results

    expect(results.map(&:phase)).to eq(%w[release_checkout lint release_checkout lint])
    expect(results.select { |result| result.phase == "release_checkout" }.map(&:command)).to eq([
      ["git", "checkout", "r1"],
      ["git", "checkout", "r2"]
    ])
  end

  it "passes the reset helper to Ruby as one argument rather than through a shell" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    workflow = described_class.new(command: "reset", reset_target: "Gemfile.lock", config: config, members: [member])

    expect(workflow.send(:reset_gemfile_lock_command, member)).to eq(expected_reset_command)
  end

  def write_config(command:)
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      commands:
        test:
          - #{command[0].dump}
          - #{command[1].dump}
          - #{command[2].dump}
    YAML
  end

  def member_at(name)
    root = File.join(@tmpdir, name)
    FileUtils.mkdir_p(root)
    Kettle::Family::Member.new(name: name, root: root, gemspec_path: File.join(root, "#{name}.gemspec"), version: "1.0.0", dependencies: [])
  end

  def write_lockfile(root, content)
    File.write(File.join(root, "Gemfile.lock"), content)
  end

  def write_gemfile(root)
    File.write(File.join(root, "Gemfile"), <<~RUBY)
      source "https://gem.coop"
      gemspec
    RUBY
  end

  def expected_reset_command
    [
      RbConfig.ruby,
      "-e",
      described_class::RESET_LOCKFILE_HELPER,
      "release-lockfiles"
    ]
  end

  def expect_stable_bundler_update(command)
    expect(command).to eq(["bundle", "_4.0.22_", "update", "--bundler=4.0.22"])
  end

  def stub_stable_bundler_version(version = "4.0.22")
    loaded_specs = {"bundler" => double(version: Gem::Version.new(version))}
    allow(Gem).to receive_messages(loaded_specs: loaded_specs, path: [])
    allow(Gem::Specification).to receive(:find_all_by_name).and_call_original
    allow(Gem::Specification).to receive(:find_all_by_name).with("bundler").and_return([double(version: Gem::Version.new(version))])
  end

  def write_fake_reset_ruby(fake_bin)
    write_fake_ruby_executable(fake_bin, "fake-reset-ruby", <<~RUBY)
      script = ARGV.fetch(1)
      File.write("reset-helper.txt", [ARGV.join(" "), script.include?("https://gem.coop"), ENV["BUNDLE_GEMFILE"].inspect].join("\\n"))
      ENV["BUNDLE_GEMFILE"] = File.expand_path("Gemfile", Dir.pwd)
      system("bundle", "lock", "--update", "--add-checksums")
      exit($?.exitstatus)
    RUBY
  end
end
