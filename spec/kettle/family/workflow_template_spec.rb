# frozen_string_literal: true

require "fileutils"
require "open3"
require "shellwords"
require "tmpdir"
require "yaml"

RSpec.describe Kettle::Family::Workflow do
  # Hermetic default: no mise binary in spec runs (mise is operational glue,
  # absent in CI). Trust phases skip and member commands pass through
  # unwrapped; examples asserting wrapped argv shapes opt into an available
  # adapter locally.
  before do
    Kettle::Family.mise_adapter = build_mise_adapter(executable: nil)
    # These workflow fixtures use synthetic member Gemfiles; source probing is
    # exercised separately against real Gemfiles and sibling repositories.
    allow(Kettle::Family::GemfileProbe).to receive(:call).and_return({"paths" => []})
  end

  around do |example|
    Dir.mktmpdir("kettle-family-template-workflow-spec") do |dir|
      @tmpdir = dir
      FileUtils.mkdir_p(File.join(@tmpdir, ".kettle"))
      example.run
    end
  end

  it "refreshes the sibling family root tasks after successful member templating" do
    skip_for(engine: "ruby", versions: "head", reason: "Ruby head is permanently unsupported by tree_sitter_language_pack's released-ABI-only native gem policy")
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), "family:\n  mode: sibling_repos\n")
    File.write(File.join(@tmpdir, "mise.toml"), "[tasks.bupb]\nrun = \"old bundler command\"\n")
    File.write(File.join(@tmpdir, "mise-family.tasks.toml"), "# old placeholder\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "template", config: config, members: [], execute: true)
    allow(workflow).to receive_messages(
      branch_checkout_dirty_preflight_results: [],
      template_dirty_worktree_preflight_results: [],
      template_worktree_sync_results: [[], []],
      current_branch_results: [],
      restore_template_autostashes: []
    )

    results = nil
    expect { results = workflow.results }.to output(/task "bupb" is defined in both/).to_stderr
    expect(results).to all(be_ok)
    expect(File.read(File.join(@tmpdir, "mise-family.tasks.toml"))).to include("kettle-family update-bundler --execute --commit")
    # Root redefinitions are preserved (they shadow the managed definition
    # under mise precedence) and reported, never silently removed.
    expect(File.read(File.join(@tmpdir, "mise.toml"))).to include("old bundler command")
  end

  it "runs family root mise trust when the mise executable is available" do
    skip_for(engine: "ruby", versions: "head", reason: "Ruby head is permanently unsupported by tree_sitter_language_pack's released-ABI-only native gem policy")
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), "family:\n  mode: sibling_repos\n")
    File.write(File.join(@tmpdir, "mise.toml"), "[tasks.bupb]\nrun = \"old bundler command\"\n")
    File.write(File.join(@tmpdir, "mise-family.tasks.toml"), "# old placeholder\n")
    Kettle::Family.mise_adapter = build_mise_adapter(executable: "mise")
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "template", config: config, members: [], execute: true)
    fake_runner = recording_template_runner
    allow(workflow).to receive_messages(
      branch_checkout_dirty_preflight_results: [],
      template_dirty_worktree_preflight_results: [],
      template_worktree_sync_results: [[], []],
      current_branch_results: [],
      restore_template_autostashes: [],
      command_runner: fake_runner
    )

    expect(workflow.results).to all(be_ok)
    trust_call = fake_runner.calls.find { |call| call[:phase] == "family_mise_trust" }
    expect(trust_call).not_to be_nil
    expect(trust_call[:command]).to eq(["mise", "trust", "-C", @tmpdir])
  end

  it "skips family root mise trust when the mise executable is unavailable" do
    skip_for(engine: "ruby", versions: "head", reason: "Ruby head is permanently unsupported by tree_sitter_language_pack's released-ABI-only native gem policy")
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), "family:\n  mode: sibling_repos\n")
    File.write(File.join(@tmpdir, "mise.toml"), "[tasks.bupb]\nrun = \"old bundler command\"\n")
    File.write(File.join(@tmpdir, "mise-family.tasks.toml"), "# old placeholder\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "template", config: config, members: [], execute: true)
    allow(workflow).to receive_messages(
      branch_checkout_dirty_preflight_results: [],
      template_dirty_worktree_preflight_results: [],
      template_worktree_sync_results: [[], []],
      current_branch_results: [],
      restore_template_autostashes: []
    )

    results = workflow.results
    expect(results).to all(be_ok)
    expect(results.map(&:command).flatten.compact.map(&:to_s)).not_to include("mise")
    expect(File.read(File.join(@tmpdir, "mise-family.tasks.toml"))).to include("kettle-family update-bundler --execute --commit")
    expect(File.read(File.join(@tmpdir, "mise.toml"))).to include("old bundler command")
  end

  it "commits migrated monorepo root tasks without leaving generated files dirty" do
    skip_for(engine: "ruby", versions: "head", reason: "Ruby head is permanently unsupported by tree_sitter_language_pack's released-ABI-only native gem policy")
    FileUtils.mkdir_p(File.join(@tmpdir, ".kettle"))
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), "family:\n  mode: monorepo\n")
    File.write(File.join(@tmpdir, "mise.toml"), "[tasks.bupb]\nrun = \"old bundler command\"\n")
    File.write(File.join(@tmpdir, "mise-family.tasks.toml"), "# old placeholder\n")
    initialize_git_repo(@tmpdir, branches: [])
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "template", config: config, members: [], execute: true)
    allow(workflow).to receive_messages(
      branch_checkout_dirty_preflight_results: [],
      template_dirty_worktree_preflight_results: [],
      template_worktree_sync_results: [[], []],
      current_branch_results: [],
      restore_template_autostashes: []
    )

    results = workflow.results
    expect(results).to all(be_ok), results.map(&:stderr).join("\n")
    expect(git_output(@tmpdir, "status", "--short")).to eq("")
    expect(git_output(@tmpdir, "log", "-1", "--format=%s")).to include("Refresh managed family mise tasks")
    expect(File.read(File.join(@tmpdir, "mise-family.tasks.toml"))).to include("kettle-family update-bundler --execute --commit")
    # The custom root bupb task is preserved (shadows the managed one) and
    # reported as a redefinition; only `--clean` removes it.
    expect(File.read(File.join(@tmpdir, "mise.toml"))).to include("old bundler command")
  end

  it "normalizes paths from git status lines" do
    expect(Kettle::Family::GitStatus.path_from_status_line(" M lib/example.rb")).to eq("lib/example.rb")
    expect(Kettle::Family::GitStatus.path_from_status_line("?? spec/example_spec.rb")).to eq("spec/example_spec.rb")
    expect(Kettle::Family::GitStatus.path_from_status_line("R  old.rb -> lib/new.rb")).to eq("lib/new.rb")
    expect(Kettle::Family::GitStatus.path_from_status_line("Gemfile.lock")).to eq("Gemfile.lock")
    expect(Kettle::Family::GitStatus.path_from_status_line("x")).to eq("x")
  end

  it "reports clean and dirty git worktrees" do
    member = member_at("alpha")
    initialize_git_repo(member.root, branches: [])

    expect(Kettle::Family::GitStatus.dirty?(member.root)).to be(false)

    FileUtils.mkdir_p(File.join(member.root, "lib"))
    File.write(File.join(member.root, "lib", "scratch.rb"), "dirty\n")

    expect(Kettle::Family::GitStatus.dirty?(member.root)).to be(true)
  end

  it "allows member templating commits by default and adds lockfile normalization" do
    write_template_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    results = described_class.new(command: "template", config: config, members: [member]).results

    expect(results.map(&:phase)).to eq(%w[prepare_lockfiles template normalize_lockfiles])
    expect(results.fetch(1).command).not_to include("--skip-commit")
    expect(results.fetch(1).command).not_to include("--quiet")
    expect(results).to all(satisfy(&:skipped))
  end

  it "passes skip-commit to member templating when commits are disabled" do
    write_template_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    results = described_class.new(command: "template", config: config, members: [member], commit: false).results

    expect(results.map(&:phase)).to eq(%w[prepare_lockfiles template normalize_lockfiles])
    expect(results.fetch(1).command).to end_with("--skip-commit")
  end

  it "commits final sibling Gemfile.lock normalization after the template commit" do
    write_template_config(
      command: ["sh", "-c", "printf 'local\\n' > Gemfile.lock; git add Gemfile.lock; git commit --quiet -m template"],
      normalize_lockfiles: true
    )
    config_hash = YAML.load_file(File.join(@tmpdir, ".kettle", "family.yml"))
    config_hash.fetch("template")["normalize_lockfiles_command"] = ["sh", "-c", "printf 'released\\n' > Gemfile.lock"]
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), YAML.dump(config_hash))
    member = member_at("alpha")
    initialize_git_repo(member.root, branches: [])

    results = described_class.new(
      command: "template",
      config: Kettle::Family::Config.load(root: @tmpdir),
      members: [member],
      execute: true
    ).results

    expect(results).to all(be_ok)
    expect(results.map(&:phase)).to eq(%w[prepare_lockfiles template normalize_lockfiles commit_normalized_lockfiles])
    expect(File.read(File.join(member.root, "Gemfile.lock"))).to eq("released\n")
    expect(git_output(member.root, "status", "--short")).to be_empty
    expect(git_output(member.root, "show", "--format=", "--name-only", "HEAD")).to eq("Gemfile.lock\n")
    expect(git_output(member.root, "log", "-1", "--format=%s")).to eq("🔒️ Normalize lockfiles after templating\n")
  end

  it "commits final lockfile normalization inside a template branch worktree" do
    write_template_config(
      command: ["sh", "-c", "printf 'local\\n' > Gemfile.lock; git add Gemfile.lock; git commit --quiet -m template"],
      normalize_lockfiles: true
    )
    config_hash = YAML.load_file(File.join(@tmpdir, ".kettle", "family.yml"))
    config_hash.fetch("template")["normalize_lockfiles_command"] = ["sh", "-c", "printf 'released\\n' > Gemfile.lock"]
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), YAML.dump(config_hash))
    member = member_at("alpha")
    initialize_git_repo(member.root, branches: [])
    workflow = described_class.new(
      command: "template",
      config: Kettle::Family::Config.load(root: @tmpdir),
      members: [member],
      execute: true
    )

    results = workflow.send(
      :template_branch_worktree_entry_results,
      {branch: "r1", member: member, worktree_root: member.root}
    )

    expect(results).to all(be_ok)
    expect(results.map(&:phase)).to eq(%w[prepare_lockfiles template normalize_lockfiles commit_normalized_lockfiles])
    expect(results).to all(have_attributes(branch: "r1"))
    expect(File.read(File.join(member.root, "Gemfile.lock"))).to eq("released\n")
    expect(git_output(member.root, "status", "--short")).to be_empty
  end

  it "defers kettle-jem bootstrap commits during executed monorepo templating" do
    write_template_config(command: ["bundle", "exec", "kettle-jem", "install"], normalize_lockfiles: false)
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    workflow = described_class.new(command: "template", config: config, members: [member], execute: true)
    installed_exe = installed_kettle_jem_executable
    allow(workflow).to receive(:installed_gem_executable).with("kettle-jem", "kettle-jem").and_return(installed_exe)

    expect(workflow.send(:template_command, member)).to eq(%w[bundle exec kettle-jem install --quiet --events --skip-commit])
    expect(workflow.send(:template_prepare_command, member)).to eq([
      RbConfig.ruby,
      installed_exe,
      "prepare",
      "--quiet",
      "--events",
      "--skip-commit"
    ])
  end

  it "runs the local kettle-jem executable directly before its local bundle is prepared" do
    write_template_config(command: ["bundle", "exec", "kettle-jem", "install"], normalize_lockfiles: false)
    local_stack = File.join(@tmpdir, "gems")
    local_exe = File.join(local_stack, "kettle-jem", "exe", "kettle-jem")
    FileUtils.mkdir_p(File.dirname(local_exe))
    File.write(local_exe, "#!/usr/bin/env ruby\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    workflow = described_class.new(
      command: "template",
      config: config,
      members: [member],
      execute: true,
      env_overrides: {"STRUCTUREDMERGE_DEV" => local_stack}
    )

    expect(workflow.send(:template_command, member)).to eq([
      RbConfig.ruby,
      local_exe,
      "install",
      "--quiet",
      "--events",
      "--skip-commit"
    ])
    expect(workflow.send(:template_prepare_command, member)).to eq([
      RbConfig.ruby,
      local_exe,
      "prepare",
      "--quiet",
      "--events",
      "--skip-commit"
    ])

    expect(workflow.send(:localize_kettle_jem_template_command, "bundle exec kettle-jem install", member: member)).to eq([
      RbConfig.ruby,
      local_exe,
      "install"
    ])
  end

  it "uses the family-root bundle for standalone bootstrap with a stale released member lockfile" do
    write_template_config(command: ["bundle", "exec", "kettle-jem", "install"], normalize_lockfiles: false)
    local_stack = File.join(@tmpdir, "gems")
    local_executable = File.join(local_stack, "kettle-jem", "exe", "kettle-jem")
    FileUtils.mkdir_p(File.dirname(local_executable))
    File.write(local_executable, "#!/usr/bin/env ruby\n")
    family_gemfile = File.join(@tmpdir, "Gemfile")
    File.write(family_gemfile, "source \"https://gem.coop\"\n")
    member = member_at("alpha")
    File.write(File.join(member.root, "Gemfile"), "source \"https://gem.coop\"\n")
    File.write(File.join(member.root, "Gemfile.lock"), <<~LOCK)
      GEM
        remote: https://gem.coop/
        specs:
          kettle-jem (7.0.0)

      DEPENDENCIES
        kettle-jem (>= 7.0)
    LOCK
    workflow = described_class.new(
      command: "template",
      config: Kettle::Family::Config.load(root: @tmpdir),
      members: [member],
      execute: true,
      env_overrides: {
        "STRUCTUREDMERGE_DEV" => local_stack,
        "RUBYOPT" => "-rbundler/setup",
        "BUNDLE_GEMFILE" => family_gemfile
      }
    )

    expect(workflow.send(:template_prepare_env, member: member)).to include(
      "RUBYOPT" => "-rbundler/setup",
      "BUNDLE_GEMFILE" => family_gemfile
    )
  end

  it "uses the family-root bundle for standalone prepare on a cold-start member" do
    write_template_config(command: ["bundle", "exec", "kettle-jem", "install"], normalize_lockfiles: false)
    local_stack = File.join(@tmpdir, "gems")
    local_executable = File.join(local_stack, "kettle-jem", "exe", "kettle-jem")
    FileUtils.mkdir_p(File.dirname(local_executable))
    File.write(local_executable, "#!/usr/bin/env ruby\n")
    family_gemfile = File.join(@tmpdir, "Gemfile")
    File.write(family_gemfile, "source \"https://gem.coop\"\n")
    member = member_at("alpha")
    File.write(File.join(member.root, "Gemfile"), "source \"https://gem.coop\"\ngemspec\n")
    workflow = described_class.new(
      command: "template",
      config: Kettle::Family::Config.load(root: @tmpdir),
      members: [member],
      execute: true,
      env_overrides: {
        "STRUCTUREDMERGE_DEV" => local_stack,
        "RUBYOPT" => "-rbundler/setup",
        "BUNDLE_GEMFILE" => "Gemfile"
      }
    )

    env = workflow.send(:template_prepare_env, member: member)

    expect(env).to include("BUNDLE_GEMFILE" => family_gemfile, "RUBYOPT" => "-rbundler/setup")
  end

  it "uses the member bundle for local kettle-jem after its path dependency is locked" do
    write_template_config(command: ["bundle", "exec", "kettle-jem", "install"], normalize_lockfiles: false)
    local_stack = File.join(@tmpdir, "gems")
    local_exe = File.join(local_stack, "kettle-jem", "exe", "kettle-jem")
    FileUtils.mkdir_p(File.dirname(local_exe))
    File.write(local_exe, "#!/usr/bin/env ruby\n")
    member = member_at("alpha")
    File.write(File.join(member.root, "Gemfile.lock"), <<~LOCK)
      PATH
        remote: #{File.join(local_stack, "kettle-jem")}
        specs:
          kettle-jem (7.1.29)

      DEPENDENCIES
        kettle-jem!
    LOCK
    workflow = described_class.new(
      command: "template",
      config: Kettle::Family::Config.load(root: @tmpdir),
      members: [member],
      execute: true,
      env_overrides: {"STRUCTUREDMERGE_DEV" => local_stack}
    )

    expect(workflow.send(:template_prepare_command, member)).to eq(%w[bundle exec kettle-jem prepare --quiet --events --skip-commit])
    expect(workflow.send(:template_command, member)).to eq(%w[bundle exec kettle-jem install --quiet --events --skip-commit])
  end

  it "serializes deferred monorepo template commits with member-scoped pathspecs" do
    write_template_config(
      command: [RbConfig.ruby, "-e", "File.write('templated.txt', File.basename(Dir.pwd))"],
      normalize_lockfiles: false
    )
    config_hash = YAML.load_file(File.join(@tmpdir, ".kettle", "family.yml"))
    config_hash.fetch("template")["command"] = "bundle exec kettle-jem install"
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), YAML.dump(config_hash))
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = member_at("alpha")
    beta = member_at("beta")
    initialize_git_repo(@tmpdir, branches: [])
    commands = Queue.new
    runner = lambda do |command, chdir:, env:, quiet:|
      command_text = Array(command).join(" ")
      if command_text.include?("kettle-jem prepare") && command_text.include?("--skip-commit")
        {success: true, exitstatus: 0, stdout: "", stderr: ""}
      elsif command_text.include?("kettle-jem install") && command_text.include?("--skip-commit")
        File.write(File.join(chdir, "templated.txt"), File.basename(chdir))
        {success: true, exitstatus: 0, stdout: "", stderr: ""}
      else
        commands << command
        stdout, stderr, status = Open3.capture3(*command, chdir: chdir)
        {success: status.success?, exitstatus: status.exitstatus, stdout: stdout, stderr: stderr}
      end
    end
    command_runner = instance_double(Kettle::Family::CommandRunner)
    allow(Kettle::Family::CommandRunner).to receive(:new).and_return(command_runner)
    allow(command_runner).to receive(:call) do |member:, phase:, command:, env: {}, **_args|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      result = runner.call(command, chdir: member.root, env: env, quiet: true)
      Kettle::Family::CommandResult.new(
        member.name,
        phase,
        command,
        member.root,
        result.fetch(:exitstatus),
        result.fetch(:success),
        result.fetch(:stdout),
        result.fetch(:stderr),
        (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round(3),
        false,
        result.fetch(:success) ? nil : "command failed"
      )
    end

    results = described_class.new(command: "template", config: config, members: [alpha, beta], execute: true, jobs: 1).results

    expect(results).to all(be_ok)
    expect(results.map(&:phase)).to eq(%w[prepare_template_dependencies template commit_template prepare_template_dependencies template commit_template])
    expect(commands.size).to eq(2)
    commands.size.times do
      command = commands.pop
      expect(command[0, 2]).to eq(["sh", "-c"])
      expect(command.fetch(2)).to include("git status --porcelain -- .")
      expect(command.fetch(2)).to include("git add -A -- .")
      expect(command.fetch(2)).to match(/git commit -m .*Template\\ (alpha|beta)\\ by\\ kettle-family/)
    end
    expect(git_output(@tmpdir, "status", "--short")).to eq("")
    log = git_output(@tmpdir, "log", "--format=%s")
    expect(log).to include("🎨 Template alpha by kettle-family")
    expect(log).to include("🎨 Template beta by kettle-family")
  end

  it "templates ready monorepo siblings in detached worktrees and materializes member-scoped changes" do
    alpha = member_at("alpha")
    beta = member_at("beta")
    File.write(File.join(alpha.root, "marker"), "alpha\n")
    File.write(File.join(beta.root, "marker"), "beta\n")
    File.write(File.join(alpha.root, "Gemfile.lock"), "alpha released dependencies\n")
    File.write(File.join(beta.root, "Gemfile.lock"), "beta released dependencies\n")
    barrier = File.join(@tmpdir, "template-barrier")
    executable = File.join(@tmpdir, "bin", "kettle-jem")
    FileUtils.mkdir_p(File.dirname(executable))
    File.write(executable, <<~RUBY)
      require "fileutils"

      case ARGV.first
      when "prepare"
        exit 0
      when "install"
        barrier = ENV.fetch("KETTLE_FAMILY_TEMPLATE_BARRIER")
        abort "dirty lockfile was not seeded" unless File.read("Gemfile.lock").include?("local dependency state")

        FileUtils.mkdir_p(barrier)
        File.write(File.join(barrier, Process.pid.to_s), "started\n")
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 3
        until Dir.children(barrier).length >= 2
          abort "template workers did not overlap" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

          sleep 0.01
        end
        File.write("templated.txt", Dir.pwd)
        exit 0
      end
      abort "unexpected command: \#{ARGV.inspect}"
    RUBY
    write_template_config(command: [RbConfig.ruby, executable, "install"], normalize_lockfiles: false)
    initialize_git_repo(@tmpdir, branches: [])
    File.write(File.join(alpha.root, "Gemfile.lock"), "alpha local dependency state\n")
    File.write(File.join(beta.root, "Gemfile.lock"), "beta local dependency state\n")
    config = Kettle::Family::Config.load(root: @tmpdir)

    workflow = described_class.new(
      command: "template",
      config: config,
      members: [alpha, beta],
      execute: true,
      jobs: 2,
      env_overrides: {"KETTLE_FAMILY_TEMPLATE_BARRIER" => barrier}
    )
    expect(workflow.send(:template_dependency_waves, [alpha, beta])).to eq([[alpha, beta]])

    results = workflow.results

    expect(results).to all(be_ok)
    expect(results.count { |result| result.phase == "template" }).to eq(2)
    expect(results.count { |result| result.phase == "template_worktree_materialize" }).to eq(2)
    expect(results.count { |result| result.phase == "commit_template" }).to eq(2)
    expect(File.read(File.join(alpha.root, "templated.txt"))).to include("template-member-worktrees/alpha")
    expect(File.read(File.join(beta.root, "templated.txt"))).to include("template-member-worktrees/beta")
    expect(File.read(File.join(alpha.root, "Gemfile.lock"))).to eq("alpha local dependency state\n")
    expect(File.read(File.join(beta.root, "Gemfile.lock"))).to eq("beta local dependency state\n")
    FileUtils.rm_rf(barrier)
    expect(git_output(@tmpdir, "status", "--short")).to eq("")
  end

  describe "local-template external PATH lockfile relock" do
    def write_member_lockfile(member, *remotes)
      File.write(File.join(member.root, "Gemfile.lock"), remotes.map { |remote| "PATH\n  remote: #{remote}\n  specs:\n\n" }.join)
    end

    let(:alpha) { member_at("gems/alpha") }
    let(:external_root) { File.join(@tmpdir, "elsewhere", "kettle-dev") }

    def template_workflow
      write_template_config(command: "bundle exec kettle-jem install", normalize_lockfiles: false, family_mode: "monorepo")
      config_path = File.join(@tmpdir, ".kettle", "family.yml")
      config_hash = YAML.load_file(config_path)
      config_hash.fetch("family")["members_root"] = "gems"
      File.write(config_path, YAML.dump(config_hash))
      described_class.new(command: "template", config: Kettle::Family::Config.load(root: @tmpdir), members: [alpha], execute: true, jobs: 1)
    end

    it "re-locks a member lockfile with an external PATH remote before the template commit" do
      write_member_lockfile(alpha, ".", "../beta", external_root)
      calls = []
      stub_successful_runner(calls)
      workflow = template_workflow
      allow(workflow).to receive(:validate_reset_gemfile_lock)

      phases = workflow.results.map(&:phase)

      expect(phases).to include("relock_template_lockfile", "commit_template")
      expect(phases.index("relock_template_lockfile")).to be < phases.index("commit_template")
      relock = calls.find { |call| call[:phase] == "relock_template_lockfile" }
      expect(relock.fetch(:command)).to include("release-lockfiles")
      expect(workflow).to have_received(:validate_reset_gemfile_lock).with(
        hash_including(phase: "relock_template_lockfile", allowed_local_path_roots: [Kettle::Family::Paths.canonical(File.join(@tmpdir, "gems"))])
      )
    end

    it "re-locks inside an isolated worktree worker without committing" do
      write_member_lockfile(alpha, ".", external_root)
      calls = []
      stub_successful_runner(calls)
      workflow = template_workflow
      allow(workflow).to receive(:validate_reset_gemfile_lock)

      phases = workflow.send(:template_results_for_member, alpha, commit_changes: false, relock_lockfile: true).map(&:phase)

      expect(phases).to include("relock_template_lockfile")
      expect(phases).not_to include("commit_template")
    end

    it "leaves a lockfile alone when every PATH remote is inside the family" do
      write_member_lockfile(alpha, ".", "../beta")
      calls = []
      stub_successful_runner(calls)

      phases = template_workflow.results.map(&:phase)

      expect(phases).to include("commit_template")
      expect(phases).not_to include("relock_template_lockfile")
    end

    it "reports only the external PATH remotes" do
      write_member_lockfile(alpha, ".", "../beta", external_root)

      expect(template_workflow.send(:template_external_path_remotes, alpha)).to eq([Kettle::Family::Paths.canonical(external_root)])
    end

    it "accepts in-family PATH remotes but rejects external ones when validating the re-lock" do
      lockfile = File.join(alpha.root, "Gemfile.lock")
      write_member_lockfile(alpha, "../beta", external_root)
      allowed = [File.join(@tmpdir, "gems")]

      diagnostics = template_workflow.send(:reset_lockfile_diagnostics, lockfile, allowed_local_path_roots: allowed, base: alpha.root)

      expect(diagnostics.grep(/local path remote/)).to eq(["Gemfile.lock has local path remote at line 6"])
    end
  end

  describe "monorepo family root template pass" do
    def write_monorepo_root(profile:)
      kettle_jem = File.join(@tmpdir, "bin", "kettle-jem")
      FileUtils.mkdir_p(File.dirname(kettle_jem))
      File.write(kettle_jem, "exit 0\n")
      File.write(File.join(@tmpdir, ".kettle", "family.yml"), YAML.dump(
        "family" => {"mode" => "monorepo", "members_root" => "gems"},
        "template" => {"command" => [RbConfig.ruby, kettle_jem, "install"], "normalize_lockfiles" => false}
      ))
      FileUtils.mkdir_p(File.join(@tmpdir, ".structuredmerge"))
      File.write(File.join(@tmpdir, ".structuredmerge", "kettle-jem.yml"), YAML.dump("templates" => {"profile" => profile}))
    end

    # Stands in for `kettle-jem apply .`: a root output, plus a member file and
    # a dirtied root lockfile that the root commit must leave alone.
    def stub_root_apply
      script = File.join(@tmpdir, "bin", "root-apply")
      File.write(script, <<~RUBY)
        File.write("ROOT.md", "templated root\\n")
        File.write("gems/alpha/member.txt", "member change\\n")
        File.write("Gemfile.lock", "local path remotes\\n")
      RUBY
      stub_const("#{described_class}::FAMILY_ROOT_TEMPLATE_COMMAND", [RbConfig.ruby, script])
    end

    let(:alpha) { member_at("gems/alpha") }
    let(:beta) { member_at("gems/beta") }

    it "templates the root on a whole-family run and commits only root files" do
      write_monorepo_root(profile: "monorepo-root")
      [alpha, beta]
      stub_root_apply
      initialize_git_repo(@tmpdir, branches: [])
      config = Kettle::Family::Config.load(root: @tmpdir)
      workflow = described_class.new(command: "template", config: config, members: [alpha, beta], execute: true)

      results = workflow.send(:template_family_root_results)

      expect(results.map(&:phase)).to eq(%w[template_root commit_template_root])
      expect(results).to all(be_ok)
      expect(git_output(@tmpdir, "show", "--name-only", "--format=%s", "HEAD").split("\n").reject(&:empty?))
        .to eq(["🎨 Template #{Kettle::Family::FamilyRoot.name(config, [alpha, beta])} by kettle-family", "ROOT.md"])
      expect(git_output(@tmpdir, "status", "--short")).to include("Gemfile.lock", "gems/")
    end

    it "leaves the root alone on an --only run" do
      write_monorepo_root(profile: "monorepo-root")
      config = Kettle::Family::Config.load(root: @tmpdir)
      workflow = described_class.new(command: "template", config: config, members: [alpha], family_members: [alpha, beta], execute: true)

      expect(workflow.send(:template_family_root_results)).to be_empty
    end

    it "leaves the root alone when its kettle-jem config is not a monorepo-root profile" do
      write_monorepo_root(profile: "full")
      workflow = described_class.new(command: "template", config: Kettle::Family::Config.load(root: @tmpdir), members: [alpha, beta], execute: true)

      expect(workflow.send(:template_family_root_results)).to be_empty
    end

    it "clears the member profile and topology inside mise before applying" do
      expect(described_class::FAMILY_ROOT_TEMPLATE_COMMAND.first(5)).to eq(["env", "-u", "KETTLE_JEM_TEMPLATE_PROFILE", "-u", "KJ_REPOSITORY_TOPOLOGY"])
    end

    it "renders a family root progress row while templating the monorepo root" do
      write_monorepo_root(profile: "monorepo-root")
      [alpha, beta]
      stub_root_apply
      initialize_git_repo(@tmpdir, branches: [])
      config = Kettle::Family::Config.load(root: @tmpdir)
      io = StringIO.new
      workflow = described_class.new(command: "template", config: config, members: [alpha, beta], execute: true, progress_io: io)
      root = Kettle::Family::FamilyRoot.member(config, [alpha, beta])
      progress = workflow.send(:start_template_progress, [alpha, beta], extra_members: [root])

      results = workflow.send(:template_family_root_results, progress: progress)

      expect(results).to all(be_ok)
      expect(io.string).to include(root.name)
      expect(io.string).to include("template_root")
    end
  end

  it "routes configured repository-root template outputs for a nested single member" do
    member = member_at("packages/ruby")
    FileUtils.mkdir_p(member.root)
    File.write(File.join(member.root, "marker"), "member\n")
    FileUtils.mkdir_p(File.join(@tmpdir, ".kettle"))
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), <<~YAML)
      family:
        mode: monorepo
      members:
        roots:
          - packages/ruby
      template:
        root_outputs:
          - .github/workflows/generated.yml
    YAML
    executable = File.join(@tmpdir, "bin", "kettle-jem")
    FileUtils.mkdir_p(File.dirname(executable))
    File.write(executable, <<~RUBY)
      require "fileutils"
      FileUtils.mkdir_p(".github/workflows")
      File.write(".github/workflows/generated.yml", "workflow\\n")
      File.write(".github/workflows/unrelated.yml", "unsafe\\n")
      FileUtils.mkdir_p("packages/ruby")
      File.write("packages/ruby/member-output.txt", "member\\n")
      File.write("unrelated.txt", "unsafe\\n")
    RUBY
    config_hash = YAML.load_file(File.join(@tmpdir, ".kettle", "family.yml"))
    config_hash["template"]["command"] = [RbConfig.ruby, executable]
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), YAML.dump(config_hash))
    initialize_git_repo(@tmpdir, branches: [])
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "template", config: config, members: [member], execute: true)

    results = workflow.results

    expect(results.any? { |result| !result.ok? }).to be(true)
    expect(results.map(&:phase)).to include("template_worktree_materialize")
    expect(File.exist?(File.join(@tmpdir, ".github/workflows/generated.yml"))).to be(false)
    expect(File.exist?(File.join(@tmpdir, "unrelated.txt"))).to be(false)
    expect(File.exist?(File.join(member.root, "member-output.txt"))).to be(false)
  end

  describe "member-declared root outputs" do
    let(:executable_source) do
      <<~RUBY
        require "fileutils"
        Dir.chdir(`git rev-parse --show-toplevel`.strip)
        FileUtils.mkdir_p(".github/workflows")
        File.write(".github/workflows/ruby--heads.yml", "workflow\\n")
        File.write(".github/workflows/unrelated.yml", "unsafe\\n") if ENV["WRITE_UNRELATED"]
        FileUtils.mkdir_p("packages/ruby/.kettle")
        File.write("packages/ruby/.kettle/root_outputs.yml", { "paths" => [".github/workflows/ruby--heads.yml"], "removed" => [] }.to_yaml)
        File.write("packages/ruby/member-output.txt", "member\\n")
      RUBY
    end

    def prepare_member_declared_run(extra_template: {})
      member = member_at("packages/ruby")
      File.write(File.join(member.root, "marker"), "member\n")
      executable = File.join(@tmpdir, "bin", "kettle-jem")
      FileUtils.mkdir_p(File.dirname(executable))
      File.write(executable, "require \"yaml\"\n#{executable_source}")
      FileUtils.mkdir_p(File.join(@tmpdir, ".kettle"))
      File.write(File.join(@tmpdir, ".kettle", "family.yml"), {
        "family" => {"mode" => "monorepo"},
        "members" => {"roots" => ["packages/ruby"]},
        "template" => {"command" => [RbConfig.ruby, executable], "normalize_lockfiles" => false}.merge(extra_template)
      }.to_yaml)
      initialize_git_repo(@tmpdir, branches: [])
      member
    end

    it "commits root files a member run declares, without a hand-kept root_outputs list" do
      member = prepare_member_declared_run
      config = Kettle::Family::Config.load(root: @tmpdir)

      results = described_class.new(command: "template", config: config, members: [member], execute: true).results

      expect(results).to all(be_ok), results.map { |result| [result.phase, result.stderr, result.stdout] }.inspect
      expect(git_output(@tmpdir, "ls-files", ".github/workflows/ruby--heads.yml").strip).to eq(".github/workflows/ruby--heads.yml")
      expect(git_output(@tmpdir, "status", "--short")).to eq("")
    end

    it "builds a commit command that works from the member directory, where `mise exec -C` runs it" do
      member = prepare_member_declared_run
      FileUtils.mkdir_p(File.join(@tmpdir, ".github/workflows"))
      File.write(File.join(@tmpdir, ".github/workflows/ruby--heads.yml"), "workflow\n")
      FileUtils.mkdir_p(File.join(member.root, ".kettle"))
      File.write(File.join(member.root, ".kettle", "root_outputs.yml"), {"paths" => [".github/workflows/ruby--heads.yml"], "removed" => []}.to_yaml)
      File.write(File.join(member.root, "member-output.txt"), "member\n")
      config = Kettle::Family::Config.load(root: @tmpdir)
      workflow = described_class.new(command: "template", config: config, members: [member], execute: true)
      recorded = []
      runner = Object.new
      runner.define_singleton_method(:call) do |**call|
        recorded << call
        Struct.new(:ok?, :phase).new(true, call[:phase])
      end

      workflow.send(:commit_template_changes, member: member, runner: runner, memo: [])

      # `mise exec -C <member root>` overrides any chdir, so run the script from the member directory.
      _out, err, status = Open3.capture3(*recorded.fetch(0).fetch(:command), chdir: member.root)
      expect(status).to be_success, err
      expect(git_output(@tmpdir, "ls-files", ".github/workflows/ruby--heads.yml").strip).to eq(".github/workflows/ruby--heads.yml")
      expect(git_output(@tmpdir, "ls-files", "packages/ruby/member-output.txt").strip).to eq("packages/ruby/member-output.txt")
      expect(git_output(@tmpdir, "status", "--short")).to eq("")
    end

    it "materializes declared root files from an isolated worktree but still rejects undeclared ones" do
      member = prepare_member_declared_run(extra_template: {"root_outputs" => ["unused-output.txt"]})
      config = Kettle::Family::Config.load(root: @tmpdir)

      results = described_class.new(command: "template", config: config, members: [member], execute: true, commit: false).results

      expect(results).to all(be_ok), results.map { |result| [result.phase, result.stderr, result.stdout] }.inspect
      expect(File.read(File.join(@tmpdir, ".github/workflows/ruby--heads.yml"))).to eq("workflow\n")

      ENV["WRITE_UNRELATED"] = "1"
      FileUtils.rm_rf(File.join(@tmpdir, ".github"))
      git_output(@tmpdir, "checkout", "--", ".")
      failing = described_class.new(command: "template", config: config, members: [member], execute: true, commit: false).results
      expect(failing.any? { |result| !result.ok? }).to be(true)
      expect(File.exist?(File.join(@tmpdir, ".github/workflows/unrelated.yml"))).to be(false)
    ensure
      ENV.delete("WRITE_UNRELATED")
    end
  end

  it "seeds and materializes sponsors for nested monorepo root outputs" do
    member = member_at("packages/ruby")
    File.write(File.join(member.root, "marker"), "member\n")
    executable = File.join(@tmpdir, "bin", "kettle-jem")
    FileUtils.mkdir_p(File.dirname(executable))
    File.write(executable, <<~RUBY)
      require "yaml"
      if ARGV.first == "install"
        sponsors = YAML.safe_load_file(".kettle/sponsors.yml").fetch("sponsors")
        File.write("root-output.txt", sponsors.map { |sponsor| sponsor.fetch("name") }.join(","))
      end
    RUBY
    FileUtils.mkdir_p(File.join(@tmpdir, ".kettle"))
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), {
      "family" => {"mode" => "monorepo"},
      "members" => {"roots" => ["packages/ruby"]},
      "template" => {"root_outputs" => ["root-output.txt"], "command" => [RbConfig.ruby, executable, "install"], "normalize_lockfiles" => false}
    }.to_yaml)
    File.write(File.join(@tmpdir, ".kettle", "sponsors.yml"), {
      "sponsors" => [{"name" => "Family", "target_href" => "https://family.example", "logo" => "https://family.example/logo.svg"}]
    }.to_yaml)
    initialize_git_repo(@tmpdir, branches: [])
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "template", config: config, members: [member], execute: true, commit: false)

    results = workflow.results

    expect(results).to all(be_ok), results.map { |result| [result.phase, result.stderr, result.stdout] }.inspect
    expect(File.read(File.join(@tmpdir, "root-output.txt"))).to eq("Family")
    [@tmpdir, member.root].each do |root|
      sponsors = YAML.safe_load_file(File.join(root, ".kettle", "sponsors.yml")).fetch("sponsors")
      expect(sponsors.map { |sponsor| sponsor.fetch("name") }).to eq(["Family"])
    end
  end

  it "trusts root and member mise configs before running a detached template worktree" do
    Kettle::Family.mise_adapter = build_mise_adapter(executable: "mise")
    alpha = member_at("alpha")
    FileUtils.mkdir_p(alpha.root)
    File.write(File.join(@tmpdir, "mise.toml"), "[env]\n")
    File.write(File.join(alpha.root, "mise.toml"), "[env]\n")
    initialize_git_repo(@tmpdir, branches: [])
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "template", config: config, members: [alpha], execute: true)
    worktree_root = File.join(@tmpdir, "tmp", "mise-worktree")
    run_git(@tmpdir, "worktree", "add", "--detach", worktree_root, "HEAD")
    entry = {
      member: workflow.send(:relocate_member_to_worktree, alpha, worktree_root, source_root: @tmpdir),
      original_member: alpha,
      worktree_root: worktree_root
    }
    success = Kettle::Family::CommandResult.new(alpha.name, "mise_trust", ["mise"], alpha.root, 0, true, "", "", 0.0, false, nil)
    runner = double
    allow(runner).to receive(:call)
    allow(runner).to receive(:call).and_return(success)

    results = workflow.send(:worktree_mise_trust_results, entry, runner: runner, phase: "template_member_worktree_mise_trust")

    expect(results).to all(be_ok)
    expect(runner).to have_received(:call).with(
      member: entry.fetch(:member),
      phase: "template_member_worktree_mise_trust",
      command: ["mise", "trust", "-C", Kettle::Family::Paths.canonical(worktree_root)],
      raw: true
    ).ordered
    expect(runner).to have_received(:call).with(
      member: entry.fetch(:member),
      phase: "template_member_worktree_mise_trust",
      command: ["mise", "trust", "-C", Kettle::Family::Paths.canonical(entry.fetch(:member).root)],
      raw: true
    ).ordered
  ensure
    run_git(@tmpdir, "worktree", "remove", "--force", worktree_root) if worktree_root && Dir.exist?(worktree_root)
  end

  it "does not invoke mise trust for a worktree without a mise configuration" do
    Kettle::Family.mise_adapter = build_mise_adapter(executable: "mise")
    alpha = member_at("alpha")
    worktree_root = File.join(@tmpdir, "worktree")
    FileUtils.mkdir_p(File.join(worktree_root, "alpha"))
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "template", config: config, members: [alpha], execute: true)
    worktree_member = alpha.dup.tap { |member| member.root = File.join(worktree_root, "alpha") }
    runner = double
    allow(runner).to receive(:call)

    results = workflow.send(
      :worktree_mise_trust_results,
      {member: worktree_member, original_member: alpha, worktree_root: worktree_root},
      runner: runner,
      phase: "template_member_worktree_mise_trust"
    )

    expect(results).to be_empty
    expect(runner).not_to have_received(:call)
  end

  it "uses the worktree member as the result owner when no original member is supplied" do
    Kettle::Family.mise_adapter = build_mise_adapter(executable: "mise")
    alpha = member_at("alpha")
    worktree_root = File.join(@tmpdir, "worktree")
    member_root = File.join(worktree_root, "alpha")
    FileUtils.mkdir_p(member_root)
    File.write(File.join(member_root, "mise.toml"), "[env]\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "template", config: config, members: [alpha], execute: true)
    worktree_member = alpha.dup.tap { |member| member.root = member_root }
    success = Kettle::Family::CommandResult.new(alpha.name, "mise_trust", ["mise"], member_root, 0, true, "", "", 0.0, false, nil)
    runner = double
    allow(runner).to receive(:call).and_return(success)

    results = workflow.send(
      :worktree_mise_trust_results,
      {member: worktree_member, worktree_root: worktree_root},
      runner: runner,
      phase: "template_member_worktree_mise_trust"
    )

    expect(results).to all(be_ok)
    expect(results.first.member_name).to eq(alpha.name)
  end

  it "trusts a .mise.toml when the member is rooted at the disposable worktree" do
    Kettle::Family.mise_adapter = build_mise_adapter(executable: "mise")
    alpha = member_at("alpha")
    worktree_root = File.join(@tmpdir, "worktree")
    FileUtils.mkdir_p(worktree_root)
    File.write(File.join(worktree_root, ".mise.toml"), "[env]\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "template", config: config, members: [alpha], execute: true)
    worktree_member = alpha.dup.tap { |member| member.root = worktree_root }
    success = Kettle::Family::CommandResult.new(alpha.name, "mise_trust", ["mise"], worktree_root, 0, true, "", "", 0.0, false, nil)
    runner = double
    allow(runner).to receive(:call).and_return(success)

    results = workflow.send(
      :worktree_mise_trust_results,
      {member: worktree_member, original_member: alpha, worktree_root: worktree_root},
      runner: runner,
      phase: "template_member_worktree_mise_trust"
    )

    expect(results).to all(be_ok)
    expect(runner).to have_received(:call).with(
      member: worktree_member,
      phase: "template_member_worktree_mise_trust",
      command: ["mise", "trust", "-C", Kettle::Family::Paths.canonical(worktree_root)],
      raw: true
    )
  end

  it "rebases worktree-relative lockfile PATH remotes onto the primary checkout when materializing" do
    FileUtils.mkdir_p(File.join(@tmpdir, "gems", "beta"))
    worktree_root = File.join(@tmpdir, "tmp", "wt")
    worker_alpha = File.join(worktree_root, "gems", "alpha")
    FileUtils.mkdir_p(File.join(worktree_root, "gems", "beta"))
    FileUtils.mkdir_p(worker_alpha)
    FileUtils.mkdir_p(File.join(@tmpdir, "gems", "alpha"))
    File.write(File.join(worker_alpha, "Gemfile.lock"), <<~LOCK)
      GEM
        remote: https://gem.coop/
        specs:

      PATH
        remote: ../../../../gems/beta
        specs:

      PATH
        remote: ../beta
        specs:

      PATH
        remote: #{File.join(worktree_root, "gems", "beta")}
        specs:

      PATH
        remote: /elsewhere/kettle-dev
        specs:

      PATH
        remote: .
        specs:
    LOCK
    workflow = described_class.new(command: "template", config: Kettle::Family::Config.load(root: @tmpdir), members: [], execute: true)

    workflow.send(:sync_monorepo_template_paths, worktree_root, @tmpdir, ["gems/alpha/Gemfile.lock"])

    remotes = File.read(File.join(@tmpdir, "gems", "alpha", "Gemfile.lock")).scan(/^  remote: (.+)$/).flatten
    expect(remotes).to eq(["https://gem.coop/", "../beta", "../beta", File.join(Kettle::Family::Paths.canonical(@tmpdir), "gems", "beta"), "/elsewhere/kettle-dev", "."])
  end

  it "keeps lockfile PATH remotes byte-for-byte identical when seeding a disposable worktree" do
    worktree_root = File.join(@tmpdir, "tmp", "wt")
    primary_lock = File.join(@tmpdir, "gems", "alpha", "Gemfile.lock")
    FileUtils.mkdir_p(File.dirname(primary_lock))
    original = <<~LOCK
      PATH
        remote: #{File.join(@tmpdir, "gems", "beta")}
        specs:

      PATH
        remote: ../beta
        specs:
    LOCK
    File.write(primary_lock, original)
    workflow = described_class.new(command: "template", config: Kettle::Family::Config.load(root: @tmpdir), members: [], execute: true)

    workflow.send(:sync_monorepo_template_paths, @tmpdir, worktree_root, ["gems/alpha/Gemfile.lock"], rebase_lockfiles: false)

    expect(File.read(File.join(worktree_root, "gems", "alpha", "Gemfile.lock"))).to eq(original)
  end

  it "refuses to trust a member path outside the disposable worktree" do
    Kettle::Family.mise_adapter = build_mise_adapter(executable: "mise")
    alpha = member_at("alpha")
    worktree_root = File.join(@tmpdir, "worktree")
    FileUtils.mkdir_p(worktree_root)
    File.write(File.join(@tmpdir, "mise.toml"), "[env]\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "template", config: config, members: [alpha], execute: true)
    runner = double
    allow(runner).to receive(:call)

    results = workflow.send(
      :worktree_mise_trust_results,
      {member: alpha, original_member: alpha, worktree_root: worktree_root},
      runner: runner,
      phase: "template_member_worktree_mise_trust"
    )

    expect(results).to be_empty
    expect(runner).not_to have_received(:call)
  end

  it "tolerates a worktree removed before mise trust begins" do
    Kettle::Family.mise_adapter = build_mise_adapter(executable: "mise")
    alpha = member_at("alpha")
    worktree_root = File.join(@tmpdir, "removed-worktree")
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "template", config: config, members: [alpha], execute: true)
    worktree_member = alpha.dup.tap { |member| member.root = File.join(worktree_root, "alpha") }
    runner = double
    allow(runner).to receive(:call)

    results = workflow.send(
      :worktree_mise_trust_results,
      {member: worktree_member, original_member: alpha, worktree_root: worktree_root},
      runner: runner,
      phase: "template_member_worktree_mise_trust"
    )

    expect(results).to be_empty
    expect(runner).not_to have_received(:call)
  end

  it "refuses to materialize a monorepo template worker change outside its member root" do
    alpha = member_at("alpha")
    File.write(File.join(alpha.root, "marker"), "alpha\n")
    write_template_config(normalize_lockfiles: false)
    initialize_git_repo(@tmpdir, branches: [])
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "template", config: config, members: [alpha], execute: true)
    worktree_root = File.join(@tmpdir, "tmp", "template-scope-refusal")
    run_git(@tmpdir, "worktree", "add", "--detach", worktree_root, "HEAD")
    entry = {
      member: workflow.send(:relocate_member_to_worktree, alpha, worktree_root, source_root: @tmpdir),
      original_member: alpha,
      worktree_root: worktree_root
    }
    File.write(File.join(worktree_root, "shared.txt"), "must not escape alpha\n")

    result = workflow.send(:materialize_monorepo_template_changes, entry)

    expect(result).not_to be_ok
    expect(result.stderr).to include("shared.txt")
    expect(File.exist?(File.join(@tmpdir, "shared.txt"))).to be(false)
  ensure
    run_git(@tmpdir, "worktree", "remove", "--force", worktree_root) if worktree_root && Dir.exist?(worktree_root)
  end

  it "seeds and materializes a dirty monorepo member without patch conflicts" do
    alpha = member_at("alpha")
    marker = File.join(alpha.root, "marker")
    removed = File.join(alpha.root, "removed")
    local = File.join(alpha.root, "local.txt")
    generated = File.join(alpha.root, "generated.txt")
    File.write(marker, "before\n")
    File.write(removed, "before\n")
    write_template_config(normalize_lockfiles: false)
    initialize_git_repo(@tmpdir, branches: [])
    File.write(marker, "local dependency state\n")
    FileUtils.rm_f(removed)
    File.write(local, "local only\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "template", config: config, members: [alpha], execute: true)
    worktree_root = File.join(@tmpdir, "tmp", "template-tracked-materialization")
    run_git(@tmpdir, "worktree", "add", "--detach", worktree_root, "HEAD")
    entry = {
      member: workflow.send(:relocate_member_to_worktree, alpha, worktree_root, source_root: @tmpdir),
      original_member: alpha,
      worktree_root: worktree_root
    }
    workflow.send(:prepare_monorepo_template_worktree, entry)

    expect(File.read(File.join(worktree_root, "alpha", "marker"))).to eq("local dependency state\n")
    expect(File.exist?(File.join(worktree_root, "alpha", "removed"))).to be(false)
    expect(File.read(File.join(worktree_root, "alpha", "local.txt"))).to eq("local only\n")

    File.write(File.join(worktree_root, "alpha", "marker"), "after\n")
    FileUtils.rm_f(File.join(worktree_root, "alpha", "local.txt"))
    File.write(File.join(worktree_root, "alpha", "generated.txt"), "generated\n")

    result = workflow.send(:materialize_monorepo_template_changes, entry)

    expect(result).to be_ok
    expect(File.read(marker)).to eq("after\n")
    expect(File.exist?(removed)).to be(false)
    expect(File.exist?(local)).to be(false)
    expect(File.read(generated)).to eq("generated\n")
  ensure
    run_git(@tmpdir, "worktree", "remove", "--force", worktree_root) if worktree_root && Dir.exist?(worktree_root)
  end

  it "keeps the primary checkout unchanged when tracked worktree materialization cannot apply" do
    alpha = member_at("alpha")
    marker = File.join(alpha.root, "marker")
    File.write(marker, "before\n")
    write_template_config(normalize_lockfiles: false)
    initialize_git_repo(@tmpdir, branches: [])
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "template", config: config, members: [alpha], execute: true)
    worktree_root = File.join(@tmpdir, "tmp", "template-materialization-conflict")
    run_git(@tmpdir, "worktree", "add", "--detach", worktree_root, "HEAD")
    entry = {
      member: workflow.send(:relocate_member_to_worktree, alpha, worktree_root, source_root: @tmpdir),
      original_member: alpha,
      worktree_root: worktree_root
    }
    workflow.send(:prepare_monorepo_template_worktree, entry)
    File.write(File.join(worktree_root, "alpha", "marker"), "worker\n")
    File.write(marker, "primary\n")

    result = workflow.send(:materialize_monorepo_template_changes, entry)

    expect(result).not_to be_ok
    expect(result.stderr).to include("primary member changed while isolated template worker ran")
    expect(File.read(marker)).to eq("primary\n")
  ensure
    run_git(@tmpdir, "worktree", "remove", "--force", worktree_root) if worktree_root && Dir.exist?(worktree_root)
  end

  it "serializes template waves for members sharing a git checkout" do
    write_template_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = member_at("alpha")
    beta = member_at("beta")
    independent = member_at("independent")
    workflow = described_class.new(command: "template", config: config, members: [alpha, beta, independent])

    allow(workflow).to receive(:git_root_for).with(alpha).and_return("/repo/shared")
    allow(workflow).to receive(:git_root_for).with(beta).and_return("/repo/shared")
    allow(workflow).to receive(:git_root_for).with(independent).and_return("/repo/independent")

    waves = workflow.send(:template_dependency_waves, [alpha, beta, independent])

    expect(waves.map { |wave| wave.map(&:name) }).to eq([["alpha", "independent"], ["beta"]])
  end

  it "schedules dependent sibling repos into one flat worker pool without dependency wave barriers" do
    write_template_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = member_at("alpha")
    beta = Kettle::Family::Member.new(
      name: "beta",
      root: File.join(@tmpdir, "beta"),
      gemspec_path: File.join(@tmpdir, "beta", "beta.gemspec"),
      version: "1.0.0",
      dependencies: ["alpha"]
    )
    gamma = Kettle::Family::Member.new(
      name: "gamma",
      root: File.join(@tmpdir, "gamma"),
      gemspec_path: File.join(@tmpdir, "gamma", "gamma.gemspec"),
      version: "1.0.0",
      dependencies: ["beta"]
    )
    workflow = described_class.new(command: "template", config: config, members: [alpha, beta, gamma])

    allow(workflow).to receive(:git_root_for).with(alpha).and_return("/repo/alpha")
    allow(workflow).to receive(:git_root_for).with(beta).and_return("/repo/beta")
    allow(workflow).to receive(:git_root_for).with(gamma).and_return("/repo/gamma")

    waves = workflow.send(:template_dependency_waves, [alpha, beta, gamma])

    expect(waves.map { |wave| wave.map(&:name) }).to eq([["alpha", "beta", "gamma"]])
  end

  it "registers template member starts in queue order before concurrent work runs" do
    write_template_config(command: "kettle-jem install", normalize_lockfiles: false)
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = member_at("alpha")
    beta = member_at("beta")
    workflow = described_class.new(command: "template", config: config, members: [alpha, beta], execute: true, jobs: 2)
    output = StringIO.new
    progress = Kettle::Family::WorkflowProgress.new(io: output, label: "templating", total: 2, jobs: 2, members: [alpha, beta])
    allow(workflow).to receive(:monorepo_template_worktrees?).and_return(false)
    allow(workflow).to receive(:template_results_for_member) do |member, progress:, progress_started: false, **|
      sleep 0.05 if member == alpha
      unless progress_started
        progress.start_member(member, total: 1, status: "template")
      end
      result = Kettle::Family::CommandResult.new(member.name, "template", [], member.root, 0, true, "", "", 0.0, false, nil)
      progress.finish_member(member, success: true, status: "complete")
      [result]
    end

    progress.start
    workflow.send(:template_results_for_wave, [alpha, beta], progress: progress)

    starts = output.string.lines.select { |line| line.include?(" > ") }
    expect(starts.first).to include("[alpha]")
    expect(starts.last).to include("[beta]")
  end

  it "templates only branch sub-members selected by name" do
    write_template_config(normalize_lockfiles: false)
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    initialize_git_repo(member.root, branches: %w[r1 r2 r3])
    workflow = described_class.new(
      command: "template",
      config: config,
      members: [member],
      execute: true,
      template_branch_selection: {"alpha" => ["r2"]}
    )
    member_config = instance_double(Kettle::Family::Config, release_target_branches: %w[r1 r2 r3])
    observed_branches = nil
    allow(workflow).to receive(:member_local_release_config).with(member).and_return(member_config)
    allow(workflow).to receive(:template_branch_worktree_entries_results) do |entries, progress:|
      observed_branches = entries.map { |entry| entry.fetch(:branch) }
      []
    end

    workflow.send(:template_branch_worktree_results, member: member, member_config: member_config)

    expect(observed_branches).to eq(["r2"])
    expect(git_output(member.root, "worktree", "list", "--porcelain").scan(/^worktree /).length).to eq(1)
  end

  it "keeps shared-checkout template scheduling serial when only one worker is requested" do
    write_template_config(command: "kettle-jem install", normalize_lockfiles: false)
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = member_at("alpha")
    beta = member_at("beta")
    workflow = described_class.new(command: "template", config: config, members: [alpha, beta], execute: true, jobs: 1)

    expect(workflow.send(:monorepo_template_worktrees_enabled?)).to be(false)
  end

  it "does not create a worktree for a singleton ready monorepo wave" do
    write_template_config(command: "kettle-jem install", normalize_lockfiles: false)
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = member_at("alpha")
    beta = member_at("beta")
    workflow = described_class.new(command: "template", config: config, members: [alpha, beta], execute: true, jobs: 2)

    expect(workflow.send(:monorepo_template_worktrees?, [alpha])).to be(false)
  end

  it "keeps ordinary template members in one scheduler batch when another member has release target branches" do
    write_template_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    target = member_at("alpha")
    beta = member_at("beta")
    gamma = member_at("gamma")
    workflow = described_class.new(command: "template", config: config, members: [target, beta, gamma], execute: true)
    result = Kettle::Family::CommandResult.new("beta", "template", [], beta.root, 0, true, "", "", 0.0, false, nil)
    branch_config = instance_double(Kettle::Family::Config, release_target_branches: ["r1"])
    batches = []

    allow(workflow).to receive(:member_local_release_config) do |member|
      if member == target
        branch_config
      end
    end
    allow(workflow).to receive(:current_branch_results) do |members|
      batches << members
      [result]
    end
    allow(workflow).to receive(:template_config_migration_results).and_return([])
    allow(workflow).to receive(:template_branch_worktree_results).with(member: target, member_config: branch_config).and_return([result])

    expect(workflow.send(:member_local_branch_target_results)).to all(be_ok)
    expect(batches).to eq([[beta, gamma]])
  end

  it "does not start an empty scheduler batch when only a branch-target template member is selected" do
    write_template_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    target = member_at("alpha")
    workflow = described_class.new(command: "template", config: config, members: [target], execute: true)
    result = Kettle::Family::CommandResult.new("alpha", "template", [], target.root, 0, true, "", "", 0.0, false, nil)
    branch_config = instance_double(Kettle::Family::Config, release_target_branches: ["r1"])

    allow(workflow).to receive(:member_local_release_config).with(target).and_return(branch_config)
    allow(workflow).to receive(:current_branch_results)
    allow(workflow).to receive(:template_config_migration_results).and_return([])
    allow(workflow).to receive(:template_branch_worktree_results).with(member: target, member_config: branch_config).and_return([result])

    expect(workflow.send(:member_local_branch_target_results)).to eq([result])
    expect(workflow).not_to have_received(:current_branch_results)
  end

  it "uses the requested worker budget for independent template branch worktrees" do
    write_template_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "template", config: config, members: [], execute: true, jobs: 2)
    alpha = member_at("alpha")
    beta = member_at("beta")
    entries = [
      {branch: "r1", member: alpha, worktree_root: File.join(@tmpdir, "r1")},
      {branch: "r2", member: beta, worktree_root: File.join(@tmpdir, "r2")}
    ]
    started = Queue.new
    release = Queue.new
    active = 0
    max_active = 0
    mutex = Mutex.new
    result = Kettle::Family::CommandResult.new("alpha", "template", [], alpha.root, 0, true, "", "", 0.0, false, nil)

    allow(workflow).to receive(:template_branch_worktree_entry_results) do |_entry, **|
      mutex.synchronize do
        active += 1
        max_active = [max_active, active].max
      end
      started << true
      release.pop
      mutex.synchronize { active -= 1 }
      [result]
    end

    worker = Thread.new { workflow.send(:template_branch_worktree_entries_results, entries) } # rubocop:disable ThreadSafety/NewThread -- asserts branch worktree parallelism.
    started.pop
    started.pop
    2.times { release << true }
    expect(worker.value).to eq([result, result])
    expect(max_active).to eq(2)
  end

  it "runs branch worktrees through the same bootstrap boundary as regular template members" do
    write_template_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = member_at("alpha")
    beta = member_at("beta")
    workflow = described_class.new(command: "template", config: config, members: [], execute: true, jobs: 2)
    entries = [
      {branch: "r1", member: alpha, worktree_root: File.join(@tmpdir, "r1")},
      {branch: "r2", member: beta, worktree_root: File.join(@tmpdir, "r2")}
    ]
    alpha_bootstrap = Kettle::Family::CommandResult.new("alpha", "template_bootstrap_dependencies", [], alpha.root, 0, true, "", "", 0.0, false, nil)
    beta_bootstrap = Kettle::Family::CommandResult.new("beta", "template_bootstrap_dependencies", [], beta.root, 0, true, "", "", 0.0, false, nil)
    alpha_template = Kettle::Family::CommandResult.new("alpha", "template", [], alpha.root, 0, true, "", "", 0.0, false, nil)
    beta_template = Kettle::Family::CommandResult.new("beta", "template", [], beta.root, 0, true, "", "", 0.0, false, nil)

    allow(workflow).to receive(:git_upstream_for).and_return(nil)
    allow(workflow).to receive(:template_member_bootstrap_results).with([alpha, beta]).and_return([alpha_bootstrap, beta_bootstrap])
    branch_progress = instance_double(Kettle::Family::WorkflowProgress)
    allow(branch_progress).to receive(:start_member)
    allow(workflow).to receive(:template_results_for_member) do |member, progress:, progress_key:, progress_label:, progress_started:, wave_jobs:|
      expect(progress_started).to be(true)
      expect(wave_jobs).to eq(2)
      expect(progress).to be(branch_progress)
      expect(progress_key).to eq("#{member.name}@#{(member == alpha) ? "r1" : "r2"}")
      expect(progress_label).to eq(progress_key)
      (member == alpha) ? [alpha_template] : [beta_template]
    end

    results = workflow.send(:template_branch_worktree_entries_results, entries, progress: branch_progress)

    expect(workflow).to have_received(:template_member_bootstrap_results).with([alpha, beta]).once
    expect(results).to eq([alpha_bootstrap, beta_bootstrap, alpha_template, beta_template])
    expect(alpha_bootstrap.branch).to eq("r1")
    expect(beta_bootstrap.branch).to eq("r2")
    expect(alpha_template.branch).to eq("r1")
    expect(beta_template.branch).to eq("r2")
  end

  it "does not enter branch member bodies when the shared bootstrap boundary fails" do
    write_template_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = member_at("alpha")
    workflow = described_class.new(command: "template", config: config, members: [], execute: true)
    entry = {branch: "r1", member: alpha, worktree_root: File.join(@tmpdir, "r1")}
    failure = Kettle::Family::CommandResult.new("alpha", "template_bootstrap_dependencies", [], alpha.root, 1, false, "", "bootstrap failed", 0.0, false, "bootstrap failed")

    allow(workflow).to receive(:git_upstream_for).with(alpha).and_return(nil)
    allow(workflow).to receive(:template_member_bootstrap_results).with([alpha]).and_return([failure])
    allow(workflow).to receive(:template_results_for_member)

    expect(workflow.send(:template_branch_worktree_entries_results, [entry])).to eq([failure])
    expect(failure.branch).to eq("r1")
    expect(workflow).not_to have_received(:template_results_for_member)
  end

  it "does not sync or dirty-check an unrelated primary checkout before templating configured branch worktrees" do
    write_template_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    target = member_at("alpha")
    workflow = described_class.new(command: "template", config: config, members: [target], execute: true)
    branch_config = instance_double(Kettle::Family::Config, release_target_branches: %w[r1 r2])

    allow(workflow).to receive(:member_local_release_config).with(target).and_return(branch_config)
    allow(workflow).to receive(:template_current_branch).with(target).and_return("feature/unrelated")

    expect(workflow.send(:template_sync_members)).to be_empty
    expect(workflow.send(:branch_checkout_preflight_members)).to be_empty
  end

  it "initializes the template commit mutex before worker threads can race" do
    write_template_config(command: ["bundle", "exec", "kettle-jem", "install"])
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "template", config: config, members: [member_at("alpha")], execute: true)

    expect(workflow.instance_variable_get(:@template_commit_mutex)).to be_a(Mutex)

    active = 0
    max_active = 0
    state_mutex = Mutex.new
    start_queue = Queue.new
    # rubocop:disable ThreadSafety/NewThread -- the race regression requires concurrent callers.
    threads = Array.new(8) do
      Thread.new do
        start_queue.pop
        workflow.send(:synchronize_template_commit) do
          state_mutex.synchronize do
            active += 1
            max_active = [max_active, active].max
          end
          sleep 0.01
          state_mutex.synchronize { active -= 1 }
        end
      end
    end
    # rubocop:enable ThreadSafety/NewThread
    threads.length.times { start_queue << true }
    threads.each(&:join)

    expect(max_active).to eq(1)
  end

  it "removes Bundler-reported stale checksum entries and retries pre-template lockfile normalization" do
    normalize_script = <<~RUBY
      lockfile = File.read("Gemfile.lock")
      if lockfile.include?("sha256=bad")
        warn "Bundler found mismatched checksums. This is a potential security risk."
        warn "token-resolver (2.0.6)"
        warn "    from the lockfile CHECKSUMS at Gemfile.lock:9:26"
        exit 1
      end
      File.write("normalized.txt", "ok")
    RUBY
    write_template_config(command: [RbConfig.ruby, "-e", "puts 'templated'"])
    config_hash = YAML.load_file(File.join(@tmpdir, ".kettle", "family.yml"))
    config_hash.fetch("template")["normalize_lockfiles_command"] = [RbConfig.ruby, "-e", normalize_script]
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), YAML.dump(config_hash))
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    File.write(File.join(member.root, "Gemfile.lock"), <<~LOCK)
      GEM
        remote: https://gem.coop/
        specs:
          token-resolver (2.0.6)

      CHECKSUMS
        rake (13.3.1) sha256=good
        rspec (3.13.1) sha256=good
        token-resolver (2.0.6) sha256=bad
    LOCK

    results = described_class.new(command: "template", config: config, members: [member], execute: true).results

    expect(results.fetch(0).phase).to eq("prepare_lockfiles")
    expect(results.fetch(0)).to be_ok
    expect(File.read(File.join(member.root, "Gemfile.lock"))).not_to include("token-resolver (2.0.6) sha256=bad")
    expect(File.read(File.join(member.root, "normalized.txt"))).to eq("ok")
  end

  it "updates locked template bootstrap gems before running template preparation for legacy members" do
    write_template_config(
      command: "bundle exec kettle-jem install",
      normalize_lockfiles: true
    )
    config_hash = YAML.load_file(File.join(@tmpdir, ".kettle", "family.yml"))
    config_hash.fetch("template")["normalize_lockfiles_command"] = "bundle update --bundler"
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), YAML.dump(config_hash))
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    File.write(File.join(member.root, "Gemfile.lock"), <<~LOCK)
      GEM
        remote: https://gem.coop/
        specs:
          kettle-dev (2.5.0)
          nomono (1.1.0)
    LOCK

    results = described_class.new(command: "template", config: config, members: [member], execute: false).results

    expect(results.fetch(0).phase).to eq("prepare_lockfiles")
    expect(results.fetch(0).command).to eq(["sh", "-c", "bundle update nomono kettle-dev --bundler"])
    expect(results.fetch(3).phase).to eq("normalize_lockfiles")
    expect(results.fetch(3).command).to eq(["sh", "-c", "bundle update --bundler"])
  end

  it "installs the bundle before template preparation when the member has no lockfile" do
    write_template_config(
      command: "bundle exec kettle-jem install",
      normalize_lockfiles: true
    )
    config_hash = YAML.load_file(File.join(@tmpdir, ".kettle", "family.yml"))
    config_hash.fetch("template")["normalize_lockfiles_command"] = "bundle update --bundler"
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), YAML.dump(config_hash))
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    results = described_class.new(command: "template", config: config, members: [member], execute: false).results

    expect(results.fetch(0).phase).to eq("prepare_lockfiles")
    expect(results.fetch(0).command).to eq(%w[bundle install])
    expect(results.fetch(3).phase).to eq("normalize_lockfiles")
    expect(results.fetch(3).command).to eq(["sh", "-c", "bundle update --bundler"])
  end

  it "does not update nomono before a legacy member declares it" do
    write_template_config(command: "bundle exec kettle-jem install", normalize_lockfiles: true)
    config_hash = YAML.load_file(File.join(@tmpdir, ".kettle", "family.yml"))
    config_hash.fetch("template")["normalize_lockfiles_command"] = "bundle update nomono --bundler"
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), YAML.dump(config_hash))
    member = member_at("alpha")
    File.write(File.join(member.root, "Gemfile"), "source \"https://rubygems.org\"\n")
    File.write(File.join(member.root, "Gemfile.lock"), "GEM\n")

    results = described_class.new(
      command: "template",
      config: Kettle::Family::Config.load(root: @tmpdir),
      members: [member],
      execute: false
    ).results

    expect(results.fetch(0).command).to eq(["sh", "-c", "bundle update --bundler"])
  end

  it "passes template profile and repository topology environment when executing" do
    write_template_config(
      command: [
        RbConfig.ruby,
        "-e",
        "puts [ENV['KETTLE_JEM_TEMPLATE_PROFILE'], ENV['KJ_REPOSITORY_TOPOLOGY']].join('/')",
        "--",
        "--skip-commit"
      ]
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    results = described_class.new(command: "template", config: config, members: [member], execute: true).results

    expect(results.fetch(1).stdout.chomp).to eq("full/standalone")
  end

  it "passes the active template wave width to member commands" do
    allow(Etc).to receive(:nprocessors).and_return(22)
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "template", config: config, members: [member_at("alpha"), member_at("beta")], jobs: 2)

    expect(workflow.send(:template_command_env, wave_jobs: 2)).to include(
      "KETTLE_FAMILY_WAVE_JOBS" => "2",
      "BUNDLE_DISABLE_CHECKSUM_VALIDATION" => "true"
    )
    expect(workflow.send(:workflow_env)).not_to have_key("KETTLE_JEM_THREAD_WORKERS")
  end

  it "keeps the selected family bundle for Nomono bootstrap instead of substituting another Gemfile" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("nomono")
    File.write(File.join(member.root, "Gemfile.lock"), <<~LOCK)
      PATH
        remote: .
        specs:
          nomono (1.1.6)

      DEPENDENCIES
        nomono!
    LOCK
    family_gemfile = File.join(@tmpdir, "Gemfile")
    File.write(family_gemfile, "source \"https://gem.coop\"\n")
    local_stack = File.join(@tmpdir, "structuredmerge", "ruby", "gems")
    local_kettle_jem = File.join(local_stack, "kettle-jem")
    FileUtils.mkdir_p(File.join(local_kettle_jem, "exe"))
    File.write(File.join(local_kettle_jem, "exe", "kettle-jem"), "")
    workflow = described_class.new(
      command: "template",
      config: config,
      members: [member],
      env_overrides: {
        "STRUCTUREDMERGE_DEV" => local_stack,
        "BUNDLE_GEMFILE" => family_gemfile
      }
    )

    expect(workflow.send(:template_prepare_env, member: member)).to include(
      "BUNDLE_GEMFILE" => family_gemfile
    )
  end

  it "does not inject an implicit family local path env for no-config single-member templating" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = Kettle::Family::Member.new(
      name: File.basename(@tmpdir),
      root: @tmpdir,
      gemspec_path: File.join(@tmpdir, "#{File.basename(@tmpdir)}.gemspec"),
      version: "1.0.0",
      dependencies: []
    )
    File.write(File.join(@tmpdir, "mise.toml"), "[env]\nK_JEM_TEMPLATING = \"false\"\n")
    File.write(File.join(@tmpdir, "Gemfile"), <<~RUBY)
      eval_gemfile "gemfiles/modular/templating.gemfile" if ENV.fetch("K_JEM_TEMPLATING", "false").casecmp("true").zero?
    RUBY

    results = described_class.new(
      command: "template",
      config: config,
      members: [member],
      env_overrides: {
        "K_JEM_TEMPLATING" => "true",
        "STRUCTUREDMERGE_DEV" => "/workspace/structuredmerge/ruby/gems"
      }
    ).results

    template_command = results.find { |result| result.phase == "template" }.command
    expect(template_command).not_to include("#{family_local_env_name}=#{@tmpdir}")
    expect(template_command).to include("K_JEM_TEMPLATING=true")
    expect(template_command).to include("STRUCTUREDMERGE_DEV=/workspace/structuredmerge/ruby/gems")
  end

  it "passes a shared git operation lock to monorepo kettle-jem templating" do
    write_template_config(command: ["bundle", "exec", "kettle-jem", "install"])
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\n")

    results = described_class.new(command: "template", config: config, members: [member]).results

    expect(results.fetch(1).command).to include(
      "KETTLE_JEM_GIT_LOCK=#{File.join(@tmpdir, ".git", "kettle-family-template-commit.lock")}"
    )
    expect(results.fetch(1).command).to include(
      "KETTLE_JEM_GIT_COMMIT_LOCK=#{File.join(@tmpdir, ".git", "kettle-family-template-commit.lock")}"
    )
  end

  it "does not serialize git commits for sibling repository templating" do
    write_template_config(command: ["bundle", "exec", "kettle-jem", "install"], family_mode: "sibling_repos")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\n")

    results = described_class.new(command: "template", config: config, members: [member]).results

    expect(results.fetch(1).command.join(" ")).not_to include("KETTLE_JEM_GIT_COMMIT_LOCK")
  end

  it "syncs family sponsors into member .kettle/sponsors.yml without overriding local fields" do
    write_template_config(command: "kettle-jem install", normalize_lockfiles: false)
    FileUtils.mkdir_p(File.join(@tmpdir, ".kettle"))
    File.write(File.join(@tmpdir, ".kettle", "sponsors.yml"), {
      "theme" => {"coin_metal" => "silver"},
      "sponsors" => [
        {"name" => "Family", "target_href" => "https://family.example", "logo" => "https://family.example/logo.svg", "kind" => "compute"},
        {"name" => "Shared", "target_href" => "https://family.example/shared", "description" => "Family desc"}
      ]
    }.to_yaml)
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    path = File.join(member.root, ".kettle", "sponsors.yml")
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, <<~YAML)
      theme:
        coin_metal: gold
      sponsors:
        - name: Shared
          target_href: https://local.example
        - name: Local
          target_href: https://local.example
    YAML
    workflow = described_class.new(command: "template", config: config, members: [member], execute: true)

    workflow.send(:sync_member_corporate_sponsors, member)
    content = File.read(path)
    data = YAML.safe_load(content)
    sponsors = data.fetch("sponsors")
    expect(sponsors.map { |sponsor| sponsor.fetch("name") }).to contain_exactly("Family", "Shared", "Local")
    shared = sponsors.find { |sponsor| sponsor["name"] == "Shared" }
    expect(shared.fetch("target_href")).to eq("https://local.example")
    expect(shared.fetch("description")).to eq("Family desc")
    expect(data.fetch("theme").fetch("coin_metal")).to eq("gold")

    # Idempotent on repeat run
    workflow.send(:sync_member_corporate_sponsors, member)
    expect(File.read(path)).to eq(content)

    # Works when member .kettle/sponsors.yml is empty or absent
    File.write(path, "sponsors: []\n")
    workflow.send(:sync_member_corporate_sponsors, member)
    expect(YAML.safe_load_file(path).fetch("sponsors").size).to eq(2)
    File.delete(path)
    workflow.send(:sync_member_corporate_sponsors, member)
    expect(YAML.safe_load_file(path).fetch("sponsors").size).to eq(2)
  end

  it "executes custom non-kettle-jem template commands without prepare dependency results" do
    write_template_config(
      command: [RbConfig.ruby, "-e", "puts 'custom templated'"],
      normalize_lockfiles: false
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    results = described_class.new(command: "template", config: config, members: [member], execute: true).results

    expect(results.map(&:phase)).to eq(["template"])
    expect(results.fetch(0).stdout.chomp).to eq("custom templated")
  end

  it "streams custom non-kettle-jem template commands without prepare dependency results" do
    write_template_config(
      command: [RbConfig.ruby, "-e", "puts 'custom templated'"],
      normalize_lockfiles: false
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    members = [member_at("alpha"), member_at("beta")]

    results = described_class.new(command: "template", config: config, members: members, execute: true, jobs: 2).results

    expect(results.map(&:phase)).to eq(%w[template template])
    expect(results.map { |result| result.stdout.chomp }).to eq(["custom templated", "custom templated"])
  end

  it "adds quiet JSON flags and disables noisy debug environment for kettle-jem family templating" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    File.write(File.join(member.root, "Gemfile"), <<~RUBY)
      eval_gemfile "gemfiles/modular/templating.gemfile" if ENV.fetch("K_JEM_TEMPLATING", "false").casecmp("true").zero?
    RUBY

    workflow = described_class.new(command: "template", config: config, members: [member])
    installed_exe = installed_kettle_jem_executable
    allow(workflow).to receive(:installed_gem_executable).with("kettle-jem", "kettle-jem").and_return(installed_exe)
    results = workflow.results

    expect(results.fetch(0).phase).to eq("prepare_template_dependencies")
    expect(results.fetch(0).command).to eq(["sh", "-c", "kettle-jem prepare --quiet --events"])
    expect(results.fetch(1).command).to eq(["sh", "-c", "kettle-jem install --quiet --events"])
  end

  it "passes verbose mode through to kettle-jem templating while keeping event output" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    File.write(File.join(member.root, "Gemfile"), <<~RUBY)
      eval_gemfile "gemfiles/modular/templating.gemfile" if ENV.fetch("K_JEM_TEMPLATING", "false").casecmp("true").zero?
    RUBY

    workflow = described_class.new(command: "template", config: config, members: [member], verbose: true)
    installed_exe = installed_kettle_jem_executable
    allow(workflow).to receive(:installed_gem_executable).with("kettle-jem", "kettle-jem").and_return(installed_exe)
    results = workflow.results

    expect(results.fetch(0).command).to eq(["sh", "-c", "kettle-jem prepare --verbose --events"])
    expect(results.fetch(1).command).to eq(["sh", "-c", "kettle-jem install --verbose --events"])
    expect(results.fetch(1).command.join(" ")).not_to include("--quiet")
    expect(results.fetch(1).command.join(" ")).to include("--events")
  end

  it "preserves the configured family local path env during template prepare" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\n")
    File.write(File.join(member.root, "Gemfile"), <<~RUBY)
      eval_gemfile "gemfiles/modular/templating.gemfile" if ENV.fetch("K_JEM_TEMPLATING", "false").casecmp("true").zero?
    RUBY

    results = described_class.new(command: "template", config: config, members: [member]).results

    expect(results.fetch(0).phase).to eq("prepare_template_dependencies")
    expect(results.fetch(0).command).to include("#{family_local_env_name}=#{@tmpdir}")
  end

  it "preserves an explicit family local path env during template prepare" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\n")
    File.write(File.join(member.root, "Gemfile"), <<~RUBY)
      eval_gemfile "gemfiles/modular/templating.gemfile" if ENV.fetch("K_JEM_TEMPLATING", "false").casecmp("true").zero?
    RUBY

    results = described_class.new(
      command: "template",
      config: config,
      members: [member],
      env_overrides: {family_local_env_name => "/explicit/family"}
    ).results

    expect(results.fetch(0).phase).to eq("prepare_template_dependencies")
    expect(results.fetch(0).command).to include("#{family_local_env_name}=/explicit/family")
    expect(results.fetch(0).command).not_to include("#{family_local_env_name}=false")
  end

  it "preserves an inherited family local path env during template prepare and recovery" do
    allow(ENV).to receive(:key?).and_call_original
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:each).and_wrap_original do |original, &block|
      original.call(&block)
      block.call(family_local_env_name, "/workspace/family")
    end
    allow(ENV).to receive(:key?).with(family_local_env_name).and_return(true)
    allow(ENV).to receive(:fetch).with(family_local_env_name).and_return("/workspace/family")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    workflow = described_class.new(command: "template", config: config, members: [member])

    expect(workflow.send(:template_prepare_env)).to include(
      family_local_env_name => "/workspace/family",
      "K_JEM_TEMPLATING" => "true"
    )
    expect(workflow.send(:template_lockfile_recovery_env, member)).to include(
      family_local_env_name => "/workspace/family",
      "K_JEM_TEMPLATING" => "true"
    )
    expect(workflow.send(:template_lockfile_recovery_env, member)).not_to include(
      family_local_env_name => "false"
    )
    expect(workflow.send(:template_execution_profile).name).to eq(:template_local)
  end

  it "keeps eager Bundler setup for Kettle Jem but targets the member Gemfile without eager setup for nomono bootstraps" do
    write_template_config(command: ["bundle", "exec", "kettle-jem", "install"], normalize_lockfiles: false)
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("nomono")
    env_overrides = {
      "KETTLE_DEV_DEV" => "/workspace/kettle-dev",
      "STRUCTUREDMERGE_DEV" => "/workspace/structuredmerge/ruby/gems",
      "K_JEM_TEMPLATING" => "true",
      "RUBYOPT" => "-W:deprecated -rbundler/setup",
      "BUNDLE_GEMFILE" => "Gemfile"
    }
    workflow = described_class.new(
      command: "template",
      config: config,
      members: [member],
      env_overrides: env_overrides
    )

    expect(workflow.send(:template_prepare_env)).to include(
      "KETTLE_DEV_DEV" => "/workspace/kettle-dev",
      "STRUCTUREDMERGE_DEV" => "/workspace/structuredmerge/ruby/gems",
      "K_JEM_TEMPLATING" => "true",
      "RUBYOPT" => "-W:deprecated -rbundler/setup",
      "BUNDLE_GEMFILE" => "Gemfile"
    )
    expect(workflow.send(:template_lockfile_recovery_env, member)).to include("RUBYOPT" => "-W:deprecated")
    expect(workflow.send(:template_bootstrap_dependency_env, member)).to include(
      "RUBYOPT" => "-W:deprecated",
      "BUNDLE_GEMFILE" => File.join(member.root, "Gemfile")
    )
    expect(workflow.send(:template_bundler_update_env, workflow.send(:template_prepare_env), member)).to include(
      "RUBYOPT" => "-W:deprecated",
      "BUNDLE_GEMFILE" => File.join(member.root, "Gemfile")
    )

    other = member_at("alpha")
    expect(workflow.send(:template_prepare_env)).to include(
      "RUBYOPT" => "-W:deprecated -rbundler/setup"
    )
    expect(workflow.send(:template_bundler_update_env, workflow.send(:template_prepare_env), other)).to include(
      "RUBYOPT" => "-W:deprecated",
      "BUNDLE_GEMFILE" => File.join(other.root, "Gemfile")
    )
    expect(workflow.send(:template_bootstrap_dependency_env, other)).to include(
      "RUBYOPT" => "-W:deprecated",
      "BUNDLE_GEMFILE" => File.join(other.root, "Gemfile")
    )
  end

  it "uses the template profile for real Bundler preparation, application, and normalization" do
    write_template_config
    config_hash = YAML.load_file(File.join(@tmpdir, ".kettle", "family.yml"))
    bundler_executable = File.join(File.dirname(RbConfig.ruby), "bundle")
    config_hash.fetch("template")["normalize_lockfiles_command"] = [bundler_executable, "lock", "--local"]
    member = member_at("alpha")
    fixture_root = File.join(member.root, "template-fixture")
    FileUtils.mkdir_p(fixture_root)
    File.write(File.join(fixture_root, "template-fixture.gemspec"), <<~RUBY)
      Gem::Specification.new do |spec|
        spec.name = "template-fixture"
        spec.version = "1.0.0"
        spec.summary = "template profile fixture"
        spec.authors = ["Kettle"]
        spec.files = []
      end
    RUBY
    File.write(File.join(member.root, "Gemfile"), <<~RUBY)
      source "https://rubygems.org"
      if ENV.fetch("K_JEM_TEMPLATING", "false") == "true"
        gem "template-fixture", path: "template-fixture"
      else
        gem "template-fixture", "= 9.9.9"
      end
    RUBY
    config_hash.fetch("template")["command"] = [
      RbConfig.ruby,
      "-e",
      'abort "template profile missing" unless ENV.fetch("K_JEM_TEMPLATING", "false") == "true"'
    ]
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), YAML.dump(config_hash))
    config = Kettle::Family::Config.load(root: @tmpdir)

    results = described_class.new(command: "template", config: config, members: [member], execute: true).results

    expect(results).to all(be_ok), results.reject(&:ok?).map { |result| [result.phase, result.stdout, result.stderr].join("\n") }.join("\n")
    expect(results.map(&:phase)).to eq(%w[prepare_lockfiles template normalize_lockfiles commit_normalized_lockfiles])
    expect(File.read(File.join(member.root, "Gemfile.lock"))).to include("remote: template-fixture")
  end

  it "aligns stale nomono bootstrap dependencies in the configured family environment" do
    write_template_config(
      command: ["bundle", "exec", "kettle-jem", "install"],
      normalize_lockfiles: false,
      family_mode: "sibling_repos"
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = member_at("alpha")
    beta = member_at("beta")
    write_nomono_bundle(alpha, floor: "1.1.0", locked: "1.1.0")
    write_nomono_bundle(beta, floor: "1.1.1", locked: "1.1.1")
    captured_calls = []
    stub_stable_bundler_version
    stub_latest_nomono("1.1.1")
    stub_successful_runner(captured_calls)

    results = described_class.new(command: "template", config: config, members: [alpha, beta], execute: true, jobs: 1).results

    expect(results).to all(be_ok)
    expect(results.map { |result| [result.member_name, result.phase] }).to eq([
      ["alpha", "template_bootstrap_dependencies"],
      ["alpha", "template_bootstrap_dependencies"],
      ["alpha", "prepare_template_dependencies"],
      ["alpha", "template"],
      ["beta", "prepare_template_dependencies"],
      ["beta", "template"]
    ])
    bundle_update = captured_calls.find do |call|
      call.fetch(:phase) == "template_bootstrap_dependencies" && call.fetch(:command) == pinned_bundler_update_argv("nomono")
    end
    expect(bundle_update).not_to be_nil
    expect(bundle_update.fetch(:env)).to include(family_local_env_name => @tmpdir)
    expect(File.read(File.join(alpha.root, "Gemfile"))).to include('gem "nomono", "~> 1.1", ">= 1.1.1", require: false')
  end

  it "uses the template dependency graph during nomono bootstrap" do
    write_template_config(
      command: ["bundle", "exec", "kettle-jem", "install"],
      normalize_lockfiles: false,
      family_mode: "sibling_repos"
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = member_at("alpha")
    write_nomono_bundle(alpha, floor: "1.1.0", locked: "1.1.0")
    captured_calls = []
    stub_stable_bundler_version
    stub_latest_nomono("1.1.1")
    stub_successful_runner(captured_calls)

    described_class.new(
      command: "template",
      config: config,
      members: [alpha],
      execute: true,
      jobs: 1,
      env_overrides: {family_local_env_name => "/workspace/family"}
    ).results

    bundle_update = captured_calls.find do |call|
      call.fetch(:phase) == "template_bootstrap_dependencies" && call.fetch(:command) == pinned_bundler_update_argv("nomono")
    end
    expect(bundle_update.fetch(:env)).to include(family_local_env_name => "/workspace/family")
    expect(bundle_update.fetch(:env)).to include("KETTLE_DEV_SKIP_CHANGELOG_DEPENDENCY" => "false")
    expect(bundle_update.fetch(:env)).to include("K_JEM_TEMPLATING" => "true")
    expect(bundle_update.fetch(:env)).to include("BUNDLE_DISABLE_CHECKSUM_VALIDATION" => "true")
  end

  it "honors an explicit changelog dependency opt-out during nomono bootstrap" do
    skip_for(engine: "ruby", versions: "head", reason: "requires an installed stable Bundler version")

    write_template_config(
      command: ["bundle", "exec", "kettle-jem", "install"],
      normalize_lockfiles: false,
      family_mode: "sibling_repos"
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = member_at("alpha")
    write_nomono_bundle(alpha, floor: "1.1.0", locked: "1.1.0")
    captured_calls = []
    stub_latest_nomono("1.1.1")
    stub_successful_runner(captured_calls)

    described_class.new(
      command: "template",
      config: config,
      members: [alpha],
      execute: true,
      jobs: 1,
      env_overrides: {"KETTLE_DEV_SKIP_CHANGELOG_DEPENDENCY" => "true"}
    ).results

    bundle_update = captured_calls.find { |call| call.fetch(:phase) == "template_bootstrap_dependencies" }
    expect(bundle_update.fetch(:env)).to include(
      "KETTLE_DEV_SKIP_CHANGELOG_DEPENDENCY" => "true",
      "K_JEM_TEMPLATING" => "true"
    )
  end

  it "uses the configured family selector for declared sibling dependencies during nomono bootstrap" do
    write_template_config(
      command: ["bundle", "exec", "kettle-jem", "install"],
      normalize_lockfiles: false,
      family_mode: "sibling_repos"
    )
    config_hash = YAML.load_file(File.join(@tmpdir, ".kettle", "family.yml"))
    config_hash.fetch("family").merge!("name" => "example-family", "local_path_env" => "EXAMPLE_FAMILY_DEV")
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), YAML.dump(config_hash))
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = member_at("alpha")
    beta = member_at("beta")
    alpha.dependencies = ["beta"]
    write_nomono_bundle(alpha, floor: "1.1.0", locked: "1.1.0")
    captured_calls = []
    stub_stable_bundler_version
    stub_latest_nomono("1.1.1")
    stub_successful_runner(captured_calls)

    described_class.new(
      command: "template",
      config: config,
      members: [alpha],
      family_members: [alpha, beta],
      execute: true
    ).results

    bundle_update = captured_calls.find do |call|
      call.fetch(:phase) == "template_bootstrap_dependencies" && call.fetch(:command) == pinned_bundler_update_argv("nomono")
    end
    expect(bundle_update.fetch(:env)).to include(
      "EXAMPLE_FAMILY_DEV" => @tmpdir,
      "K_JEM_TEMPLATING" => "true"
    )
  end

  it "honors an explicit configured family selector override during nomono bootstrap" do
    skip_for(engine: "ruby", versions: "head", reason: "requires an installed stable Bundler version")

    write_template_config(
      command: ["bundle", "exec", "kettle-jem", "install"],
      normalize_lockfiles: false,
      family_mode: "sibling_repos"
    )
    config_hash = YAML.load_file(File.join(@tmpdir, ".kettle", "family.yml"))
    config_hash.fetch("family").merge!("name" => "example-family", "local_path_env" => "EXAMPLE_FAMILY_DEV")
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), YAML.dump(config_hash))
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = member_at("alpha")
    beta = member_at("beta")
    alpha.dependencies = ["beta"]
    write_nomono_bundle(alpha, floor: "1.1.0", locked: "1.1.0")
    captured_calls = []
    stub_latest_nomono("1.1.1")
    stub_successful_runner(captured_calls)

    described_class.new(
      command: "template",
      config: config,
      members: [alpha],
      family_members: [alpha, beta],
      execute: true,
      env_overrides: {"EXAMPLE_FAMILY_DEV" => "false"}
    ).results

    bundle_update = captured_calls.find { |call| call.fetch(:phase) == "template_bootstrap_dependencies" }
    expect(bundle_update.fetch(:env)).to include("EXAMPLE_FAMILY_DEV" => "false")
  end

  it "fails before member bundles run when an already activated nomono is stale" do
    write_template_config(command: ["bundle", "exec", "kettle-jem", "install"], normalize_lockfiles: false)
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    write_nomono_bundle(member, floor: "1.1.0", locked: "1.1.0")
    stub_latest_nomono("1.1.1")
    allow(Gem).to receive(:loaded_specs).and_return(
      "nomono" => instance_double(Gem::Specification, version: Gem::Version.new("1.1.0"))
    )
    command_runner = instance_double(Kettle::Family::CommandRunner)
    allow(Kettle::Family::CommandRunner).to receive(:new).and_return(command_runner)
    expect(command_runner).not_to receive(:call)

    results = described_class.new(command: "template", config: config, members: [member], execute: true, jobs: 1).results

    expect(results.length).to eq(1)
    expect(results.first).not_to be_ok
    expect(results.first.phase).to eq("template_bootstrap_dependencies")
    expect(results.first.stderr).to include("activated nomono 1.1.0 is older than latest released 1.1.1")
  end

  it "passes explicit environment overrides through member mise execution" do
    Kettle::Family.mise_adapter = build_mise_adapter(executable: "mise")
    write_template_config(command: ["bundle", "exec", "kettle-jem", "install"])
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\nK_JEM_TEMPLATING = \"false\"\n")
    installed_exe = installed_kettle_jem_executable
    workflow = described_class.new(
      command: "template",
      config: config,
      members: [member],
      env_overrides: {
        "K_JEM_TEMPLATING" => "true",
        "STRUCTUREDMERGE_DEV" => "/workspace/structuredmerge/ruby/gems",
        "RUBOCOP_LTS_LOCAL" => "/workspace/rubocop-lts"
      }
    )
    allow(workflow).to receive(:installed_gem_executable).with("kettle-jem", "kettle-jem").and_return(installed_exe)

    results = workflow.results

    expect(results.fetch(1).phase).to eq("prepare_template_dependencies")
    expect(results.fetch(1).command.last(3)).to eq(["prepare", "--quiet", "--events"])
    expect(results.fetch(1).command).to include(RbConfig.ruby)
    expect(results.fetch(1).command).to include(a_string_ending_with("/kettle-jem"))
    template_command = results.fetch(2).command
    if Gem.win_platform?
      expect(template_command).to start_with(
        "mise", "exec", "-C", member.root, "--", "ruby", "--disable=rubyopt", "-e",
        Kettle::Family::CommandRunner::WINDOWS_ENV_EXEC_SCRIPT
      )
      expect(template_command).to include(
        "DEBUG", "DEBUG_RESOLVER", "DEBUG_RESOLVER_TREE", "BUNDLER_DEBUG_RESOLVER",
        "BUNDLER_DEBUG_RESOLVER_TREE", "DEBUG_COMPACT_INDEX", "MOLINILLO_DEBUG",
        "#{family_local_env_name}=#{@tmpdir}",
        "STRUCTUREDMERGE_DEV=/workspace/structuredmerge/ruby/gems",
        "RUBOCOP_LTS_LOCAL=/workspace/rubocop-lts", "--"
      )
      expect(template_command.last(6)).to eq(["bundle", "exec", "kettle-jem", "install", "--quiet", "--events"])
    else
      expect(template_command).to eq(
        [
          "mise",
          "exec",
          "-C",
          member.root,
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
          "#{family_local_env_name}=#{@tmpdir}",
          "BUNDLE_DISABLE_CHECKSUM_VALIDATION=true",
          "KETTLE_JEM_TEMPLATE_PROFILE=full",
          "KJ_REPOSITORY_TOPOLOGY=standalone",
          "KETTLE_JEM_GIT_LOCK=#{File.join(@tmpdir, ".git", "kettle-family-template-commit.lock")}",
          "KETTLE_JEM_GIT_COMMIT_LOCK=#{File.join(@tmpdir, ".git", "kettle-family-template-commit.lock")}",
          "K_JEM_TEMPLATING=true",
          "STRUCTUREDMERGE_DEV=/workspace/structuredmerge/ruby/gems",
          "RUBOCOP_LTS_LOCAL=/workspace/rubocop-lts",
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
          "bundle",
          "exec",
          "kettle-jem",
          "install",
          "--quiet",
          "--events"
        ]
      )
    end

    [results.fetch(0), results.fetch(3)].each do |result|
      expect(result.command).to include(
        "K_JEM_TEMPLATING=true",
        "#{family_local_env_name}=#{@tmpdir}",
        "STRUCTUREDMERGE_DEV=/workspace/structuredmerge/ruby/gems",
        "RUBOCOP_LTS_LOCAL=/workspace/rubocop-lts",
        "BUNDLE_QUIET=true"
      )
      expect(result.command.last(3)).to eq([RbConfig.ruby, "-e", "puts 'normalized'"])
    end
  end

  it "overrides noisy template debug environment unless debug is enabled" do
    Kettle::Family.mise_adapter = build_mise_adapter(executable: "mise")
    write_template_config(command: ["bundle", "exec", "kettle-jem", "install"])
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\nDEBUG = \"true\"\n")

    quiet_results = described_class.new(
      command: "template",
      config: config,
      members: [member],
      env_overrides: {
        "DEBUG" => "true",
        "BUNDLE_DEBUG" => "true",
        "BUNDLER_DEBUG" => "true",
        "DEBUG_RESOLVER" => "true",
        "STRUCTUREDMERGE_DEBUG" => "true"
      }
    ).results
    debug_results = described_class.new(
      command: "template",
      config: config,
      members: [member],
      env_overrides: {
        "DEBUG" => "true",
        "BUNDLE_DEBUG" => "true",
        "BUNDLER_DEBUG" => "true",
        "DEBUG_RESOLVER" => "true",
        "STRUCTUREDMERGE_DEBUG" => "true"
      },
      debug: true
    ).results

    quiet_command = quiet_results.find { |result| result.phase == "template" }.command
    quiet_env = quiet_command.grep(/DEBUG|RESOLVER/)
    debug_env = debug_results.find { |result| result.phase == "template" }.command.grep(/DEBUG|RESOLVER/)
    if Gem.win_platform?
      expect(quiet_command).to include(
        "DEBUG",
        "DEBUG_RESOLVER",
        "BUNDLE_DEBUG=false",
        "BUNDLER_DEBUG=false",
        "STRUCTUREDMERGE_DEBUG=false"
      )
      expect(quiet_command).to start_with("mise", "exec", "-C", member.root, "--", "ruby", "--disable=rubyopt", "-e")
    else
      expect(quiet_command).to include(
        "-u",
        "DEBUG",
        "-u",
        "DEBUG_RESOLVER",
        "BUNDLE_DEBUG=false",
        "BUNDLER_DEBUG=false",
        "STRUCTUREDMERGE_DEBUG=false"
      )
    end
    expect(quiet_env).not_to include(
      "DEBUG=true",
      "DEBUG=false",
      "BUNDLE_DEBUG=true",
      "BUNDLER_DEBUG=true",
      "DEBUG_RESOLVER=true",
      "DEBUG_RESOLVER=false",
      "STRUCTUREDMERGE_DEBUG=true"
    )
    expect(debug_env).to include(
      "DEBUG=true",
      "BUNDLE_DEBUG=true",
      "BUNDLER_DEBUG=true",
      "DEBUG_RESOLVER=true",
      "STRUCTUREDMERGE_DEBUG=true"
    )
  end

  it "sets KETTLE_JEM_VERBOSE and does not force quiet environment in verbose mode" do
    write_template_config(command: ["bundle", "exec", "kettle-jem", "install"])
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\n")

    results = described_class.new(command: "template", config: config, members: [member], verbose: true).results

    command_env = results.find { |result| result.phase == "template" }.command.grep(/KETTLE_JEM|BUNDLE_QUIET/)
    expect(command_env).to include("KETTLE_JEM_VERBOSE=true")
    expect(command_env).not_to include("KETTLE_JEM_QUIET=true")
    expect(command_env).not_to include("BUNDLE_QUIET=true")
  end

  it "runs executed templating members in parallel and emits member progress" do
    write_template_config(command: [
      RbConfig.ruby,
      "-e",
      "puts '{\"changed_files\":[\"Gemfile\"]}'"
    ])
    config = Kettle::Family::Config.load(root: @tmpdir)
    members = [member_at("alpha"), member_at("beta")]
    progress = StringIO.new

    results = described_class.new(
      command: "template",
      config: config,
      members: members,
      execute: true,
      jobs: 2,
      progress_io: progress
    ).results

    expect(results.count { |result| result.phase == "template" }).to eq(2)
    expect(progress.string).to include("templating 2 members with 2 jobs:")
    expect(progress.string).to match(/\[alpha\]\s+\(0\/3\)\s+\d{2}:\d{2}\s+>\s+prepare_lockfiles/)
    expect(progress.string).to match(/\[beta\]\s+\(0\/3\)\s+\d{2}:\d{2}\s+>\s+prepare_lockfiles/)
    expect(progress.string).to match(/\[alpha\]\s+\(2\/3\)\s+\d{2}:\d{2}\s+\.\s+template/)
    expect(progress.string).to match(/\[beta\]\s+\(2\/3\)\s+\d{2}:\d{2}\s+\.\s+template/)
    expect(progress.string).to include("template summary: 2/2 members ok, 2 files changed")
  end

  it "counts selected members, including pending members, in the template summary" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    members = [member_at("alpha"), member_at("beta"), member_at("gamma")]
    progress = instance_double(Kettle::Family::WorkflowProgress)
    summary = []
    allow(progress).to receive(:stop)
    allow(progress).to receive(:summary) { |label| summary << label }
    result = Kettle::Family::CommandResult.new(
      "alpha",
      "template",
      ["kettle-jem", "install"],
      members.first.root,
      0,
      true,
      JSON.generate(changed_files: ["Gemfile"]),
      "",
      1.0,
      false,
      nil
    )
    workflow = described_class.new(command: "template", config: config, members: members, execute: true)

    workflow.send(:emit_template_progress_summary, [result], progress: progress)

    expect(summary).to eq(["template summary: 1/3 members ok, 1 file changed"])
  end

  it "does not count an inner template success when worktree materialization fails" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    members = [member_at("alpha"), member_at("beta")]
    progress = instance_double(Kettle::Family::WorkflowProgress)
    summary = []
    allow(progress).to receive(:stop)
    allow(progress).to receive(:summary) { |label| summary << label }
    template = Kettle::Family::CommandResult.new(
      "alpha",
      "template",
      ["kettle-jem", "install"],
      members.first.root,
      0,
      true,
      JSON.generate(changed_files: ["Gemfile.lock"]),
      "",
      1.0,
      false,
      nil
    )
    materialize = Kettle::Family::CommandResult.new(
      "alpha",
      "template_worktree_materialize",
      ["internal", "template-worktree-materialize"],
      members.first.root,
      1,
      false,
      "",
      "patch does not apply",
      0.0,
      false,
      "template member worktree failed"
    )
    workflow = described_class.new(command: "template", config: config, members: members, execute: true)

    workflow.send(:emit_template_progress_summary, [template, materialize], progress: progress)

    expect(summary).to eq(["template summary: 0/2 members ok, 0 files changed"])
  end

  it "keeps kettle-jem NDJSON template events summarized by default" do
    event_script = [
      "require 'json';",
      "puts JSON.generate(event_version: 1, type: 'phase_start', phase: 'recipes', status: 'started');",
      "puts JSON.generate(event_version: 1, type: 'phase_finish', phase: 'recipes', status: 'ok');",
      "puts JSON.generate(event_version: 1, type: 'recipe', path: 'Gemfile', changed: true, mark: '*');",
      "puts JSON.generate(event_version: 1, type: 'post_apply_step', phase: 'post_apply', name: 'git_hooks_executable', status: 'updated', mark: '*');",
      "puts JSON.generate(event_version: 1, type: 'command_step', phase: 'install', name: 'bundle_install', status: 'started', mark: '>');",
      "puts JSON.generate(event_version: 1, type: 'diagnostic', message: 'example warning');",
      "puts JSON.generate(event_version: 1, type: 'summary', changed_count: 1, checksum_hit_count: 2, checksum_protected_count: 4, unchanged_count: 3);"
    ].join(" ")
    write_template_config(command: [RbConfig.ruby, "-e", event_script])
    config = Kettle::Family::Config.load(root: @tmpdir)
    members = [member_at("alpha"), member_at("beta")]
    progress = StringIO.new

    results = described_class.new(
      command: "template",
      config: config,
      members: members,
      execute: true,
      jobs: 2,
      progress_io: progress
    ).results

    expect(results.find { |result| result.phase == "template" }.stdout).to include("\"type\":\"recipe\"")
    expect(progress.string).to include("templating 2 members with 2 jobs:")
    expect(progress.string).to match(/\[alpha\]\s+\(2\/3\)\s+\d{2}:\d{2}\s+\.\s+template/)
    expect(progress.string).not_to include("[alpha] > recipes")
    expect(progress.string).not_to include("[alpha] * Gemfile")
    expect(progress.string).not_to include("[alpha] ! example warning")
    expect(progress.string).to match(/\[alpha\]\s+\(3\/3\)\s+\d{2}:\d{2}\s+done\s+2 checksum hits, 4 checksum-protected changes, 3 unchanged, 1 file changed/)
    expect(progress.string).to include("template summary: 2/2 members ok, 4 checksum hits, 8 checksum-protected changes, 6 unchanged, 2 files changed")
  end

  it "deduplicates changed files from repeated kettle-jem NDJSON summaries" do
    event_script = [
      "require 'json';",
      "puts JSON.generate(event_version: 1, type: 'summary', changed_files: ['Gemfile', 'Rakefile'], changed_count: 2);",
      "puts JSON.generate(event_version: 1, type: 'summary', changed_files: ['Gemfile', 'Rakefile', '.yard-lint.yml'], changed_count: 3);",
      "puts JSON.generate(event_version: 1, type: 'summary', changed_files: ['Rakefile', '.yard-lint.yml'], changed_count: 2);"
    ].join(" ")
    write_template_config(command: [RbConfig.ruby, "-e", event_script])
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    progress = StringIO.new

    described_class.new(
      command: "template",
      config: config,
      members: [member],
      execute: true,
      jobs: 1,
      progress_io: progress
    ).results

    expect(progress.string).to match(/\[alpha\]\s+\(3\/3\)\s+\d{2}:\d{2}\s+done\s+3 files changed/)
    expect(progress.string).to include("template summary: 1/1 members ok, 3 files changed")
    expect(progress.string).not_to include("7 files changed")
  end

  it "uses the last kettle-jem NDJSON changed count when changed files are unavailable" do
    event_script = [
      "require 'json';",
      "puts JSON.generate(event_version: 1, type: 'summary', changed_count: 2);",
      "puts JSON.generate(event_version: 1, type: 'summary', changed_count: 3);"
    ].join(" ")
    write_template_config(command: [RbConfig.ruby, "-e", event_script])
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    progress = StringIO.new

    described_class.new(
      command: "template",
      config: config,
      members: [member],
      execute: true,
      jobs: 1,
      progress_io: progress
    ).results

    expect(progress.string).to match(/\[alpha\]\s+\(3\/3\)\s+\d{2}:\d{2}\s+done\s+3 files changed/)
    expect(progress.string).to include("template summary: 1/1 members ok, 3 files changed")
    expect(progress.string).not_to include("5 files changed")
  end

  it "streams kettle-jem NDJSON template events as member progress lines when verbose" do
    event_script = [
      "require 'json';",
      "puts JSON.generate(event_version: 1, type: 'phase_start', phase: 'recipes', status: 'started');",
      "puts JSON.generate(event_version: 1, type: 'phase_finish', phase: 'recipes', status: 'ok');",
      "puts JSON.generate(event_version: 1, type: 'recipe', path: 'Gemfile', changed: true, mark: '*');",
      "puts JSON.generate(event_version: 1, type: 'post_apply_step', phase: 'post_apply', name: 'git_hooks_executable', status: 'updated', mark: '*');",
      "puts JSON.generate(event_version: 1, type: 'command_step', phase: 'install', name: 'bundle_install', status: 'started', mark: '>');",
      "puts JSON.generate(event_version: 1, type: 'diagnostic', message: 'example warning');",
      "puts JSON.generate(event_version: 1, type: 'summary', changed_count: 1);"
    ].join(" ")
    write_template_config(command: [RbConfig.ruby, "-e", event_script])
    config = Kettle::Family::Config.load(root: @tmpdir)
    members = [member_at("alpha"), member_at("beta")]
    progress = StringIO.new

    described_class.new(
      command: "template",
      config: config,
      members: members,
      execute: true,
      jobs: 2,
      progress_io: progress,
      verbose: true
    ).results

    expect(progress.string).to include("[alpha] > recipes")
    expect(progress.string).to include("[alpha] . recipes")
    expect(progress.string).to include("[alpha] * Gemfile")
    expect(progress.string).to include("[alpha] * post_apply:git_hooks_executable")
    expect(progress.string).to include("[alpha] > install:bundle_install")
    expect(progress.string).to include("[alpha] ! example warning")
    expect(progress.string).to include("[alpha] done 1 file changed")
    expect(progress.string).to include("template summary: 2/2 members ok, 2 files changed")
  end

  it "summarizes structured template diagnostics for TTY progress rows" do
    write_template_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    updates = []
    progress = Class.new do
      define_method(:initialize) { |target| @target = target }
      define_method(:tty?) { true }
      define_method(:update) do |_member, status:, mark:|
        @target << [status, mark]
      end
    end.new(updates)
    workflow = described_class.new(command: "template", config: config, members: [member], progress_io: StringIO.new)

    handler = workflow.send(:template_event_line_handler, member, progress: progress)
    handler.call(JSON.generate(
      event_version: 1,
      type: "diagnostic",
      message: {
        kind: "plugin_lifecycle",
        configured_plugins: ["kettle-drift"],
        registered_hooks: [{plugin_name: "kettle-drift", phase: "remaining_files"}]
      }
    ))

    expect(updates).to include(["plugin_lifecycle", "!"])
  end

  it "keeps kettle-jem NDJSON template events summarized for single-job templating" do
    event_script = [
      "require 'json';",
      "puts JSON.generate(event_version: 1, type: 'recipe', path: 'Gemfile', changed: true, mark: '*');",
      "puts JSON.generate(event_version: 1, type: 'summary', changed_count: 1);"
    ].join(" ")
    write_template_config(command: [RbConfig.ruby, "-e", event_script])
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    progress = StringIO.new

    results = described_class.new(
      command: "template",
      config: config,
      members: [member],
      execute: true,
      jobs: 1,
      progress_io: progress
    ).results

    expect(results.find { |result| result.phase == "template" }.stdout).to include("\"type\":\"recipe\"")
    expect(progress.string).to include("templating 1 member with 1 job:")
    expect(progress.string).to match(/\[alpha\]\s+\(2\/3\)\s+\d{2}:\d{2}\s+\.\s+template/)
    expect(progress.string).not_to include("[alpha] * Gemfile")
    expect(progress.string).to match(/\[alpha\]\s+\(3\/3\)\s+\d{2}:\d{2}\s+done\s+1 file changed/)
    expect(progress.string).to include("template summary: 1/1 members ok, 1 file changed")
  end

  it "plans templating across configured release target branches" do
    write_template_config(
      release_target_branches: %w[r1_8-even-v0 r1_9-even-v2]
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    results = described_class.new(command: "template", config: config, members: [member]).results

    expect(results.map(&:phase)).to eq(
      %w[
        release_checkout
        prepare_lockfiles
        template
        normalize_lockfiles
        commit_normalized_lockfiles
        release_checkout
        prepare_lockfiles
        template
        normalize_lockfiles
        commit_normalized_lockfiles
      ]
    )
    expect(results.fetch(0).command).to eq(["git", "checkout", "r1_8-even-v0"])
    expect(results.fetch(5).command).to eq(["git", "checkout", "r1_9-even-v2"])
  end

  it "plans member workflow commands across configured release target branches" do
    write_template_config(
      release_target_branches: %w[r1_8-even-v0 r1_9-even-v2]
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    workflow = described_class.new(command: "test", config: config, members: [member])
    allow(workflow).to receive(:rediscovered_selected_members).and_return([member])

    results = workflow.results

    expect(results.map(&:phase)).to eq(%w[
      release_checkout test
      release_checkout test
    ])
    expect(results.select { |result| result.phase == "release_checkout" }.map(&:command)).to eq([
      ["git", "checkout", "r1_8-even-v0"],
      ["git", "checkout", "r1_9-even-v2"]
    ])
  end

  it "restores lockfiles generated by a branch test before the next target checkout" do
    write_template_config(release_target_branches: %w[r1 r2])
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    initialize_git_repo(member.root, branches: %w[r1 r2])
    calls = []
    stub_successful_runner(calls)
    dirty_path_checks = 0
    allow(Kettle::Family::GitStatus).to receive(:dirty_paths) do |root|
      next [] unless Kettle::Family::Paths.same?(root, member.root)

      dirty_path_checks += 1
      (dirty_path_checks == 2) ? [" M Gemfile.lock"] : []
    end

    results = described_class.new(command: "test", config: config, members: [member], execute: true).results

    expect(results.map(&:phase)).to eq([
      "release_checkout", "test", "branch_generated_lockfile_recovery",
      "release_checkout", "test"
    ])
    recovery = calls.find { |call| call[:phase] == "branch_generated_lockfile_recovery" }
    expect(recovery.fetch(:command).last).to include("git restore --source=HEAD --staged --worktree -- Gemfile.lock")
  end

  it "runs bup on the default branch and every target branch, then returns to the default branch" do
    fake_bin = File.join(@tmpdir, "bin")
    FileUtils.mkdir_p(fake_bin)
    write_fake_ruby_executable(fake_bin, "bundle", <<~RUBY)
      File.open(File.join(#{@tmpdir.inspect}, "bup-branches.txt"), "a") { |file| file.puts(`git branch --show-current`.strip) }
    RUBY
    write_template_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    write_template_config(root: member.root, release_target_branches: %w[r1 r2])
    initialize_git_repo(member.root, branches: %w[r1 r2])
    default = `git -C #{member.root} branch --show-current`.strip
    # A previous run left the checkout on a target lane.
    run_git(member.root, "switch", "--quiet", "r1")

    results = described_class.new(
      command: "bup", config: config, members: [member], execute: true, commit: false,
      env_overrides: {"PATH" => prepend_path(fake_bin)}
    ).results

    expect(results).to all(be_ok)
    expect(File.readlines(File.join(@tmpdir, "bup-branches.txt"), chomp: true)).to eq([default, "r1", "r2"])
    expect(`git -C #{member.root} branch --show-current`.strip).to eq(default)
    expect(results.map(&:phase)).to include("branch_stack_restore")
  end

  it "templates the branch stack without touching a dirty primary checkout on an unrelated branch" do
    write_template_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    write_template_config(root: member.root, release_target_branches: %w[r1 r2])
    initialize_git_repo(member.root, branches: %w[r1 r2])
    default = `git -C #{member.root} branch --show-current`.strip
    run_git(member.root, "switch", "--quiet", "-c", "wip")
    File.write(File.join(member.root, "scratch.txt"), "dirty\n")

    results = described_class.new(command: "template", config: config, members: [member], execute: true, autostash: false).results

    expect(results).to all(be_ok)
    expect(results.map(&:phase)).not_to include("release_checkout_preflight")
    expect(File.read(File.join(member.root, "scratch.txt"))).to eq("dirty\n")
    added = results.select { |result| result.phase == "template_worktree_add" }.map(&:branch)
    expect(added).to eq([default, "r1", "r2"])
  end

  it "commits a legacy config migration on every target branch before branch worktrees start" do
    write_template_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    File.write(File.join(member.root, ".kettle-family.yml"), "release:\n  target_branches: [r1, r2]\n")
    initialize_git_repo(member.root, branches: %w[r1 r2])
    original = `git -C #{member.root} branch --show-current`.strip
    workflow = described_class.new(command: "template", config: config, members: [member], execute: true)
    branch_config = instance_double(Kettle::Family::Config, release_target_branches: %w[r1 r2])

    results = workflow.send(:template_config_migration_results, member: member, member_config: branch_config)

    expect(results).to all(be_ok)
    expect(`git -C #{member.root} branch --show-current`.strip).to eq(original)
    expect(`git -C #{member.root} status --porcelain`).to eq("")
    [original, "r1", "r2"].each do |branch|
      tree = `git -C #{member.root} ls-tree -r --name-only #{branch}`
      expect(tree).to include(".kettle/family.yml")
      expect(tree).not_to include(".kettle-family.yml")
    end
  end

  it "resets a sole local-path Gemfile.lock before template branch worktree setup" do
    write_template_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    write_template_config(root: member.root, release_target_branches: %w[r1 r2])
    File.write(File.join(member.root, "Gemfile.lock"), <<~LOCK)
      PATH
        remote: /workspace/alpha
        specs:
    LOCK

    calls = []
    stub_successful_runner(calls)
    allow(Kettle::Family::GitStatus).to receive(:dirty_paths).with(member.root).and_return([" M Gemfile.lock"], [])

    workflow = described_class.new(command: "template", config: config, members: [member], execute: true)
    allow(workflow).to receive(:validate_reset_gemfile_lock)
    allow(workflow).to receive(:template_config_migration_results).and_return([])

    results = workflow.results

    expect(results.map(&:phase)).to include("template_lockfile_recovery", "template_branch_fetch")
    expect(calls.find { |call| call[:phase] == "template_lockfile_recovery" }.fetch(:env)).to include(
      "K_JEM_TEMPLATING" => "true"
    )
  end

  it "commits a sole released-dependency Gemfile.lock before template branch worktree setup" do
    write_template_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    write_template_config(root: member.root, release_target_branches: %w[r1 r2])
    File.write(File.join(member.root, "Gemfile.lock"), <<~LOCK)
      GEM
        remote: https://gem.coop/
        specs:
    LOCK

    calls = []
    stub_successful_runner(calls)
    allow(Kettle::Family::GitStatus).to receive(:dirty_paths).with(member.root).and_return([" M Gemfile.lock"], [])

    workflow = described_class.new(command: "template", config: config, members: [member], execute: true)
    allow(workflow).to receive(:template_config_migration_results).and_return([])
    results = workflow.results

    expect(results.map(&:phase)).to include("commit_normalized_lockfiles", "template_branch_fetch")
    commit_command = calls.find { |call| call[:phase] == "commit_normalized_lockfiles" }.fetch(:command).join(" ")
    expect(commit_command).to include("Normalize\\ lockfiles\\ after\\ templating")
    expect(calls.map { |call| call[:phase] }).not_to include("template_lockfile_recovery")
  end

  it "retries template preparation once when Bundler reads a broken cached gemspec" do
    write_template_config(command: "bundle exec kettle-jem install")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    calls = []
    runner = instance_double(Kettle::Family::CommandRunner)
    allow(Kettle::Family::CommandRunner).to receive(:new).and_return(runner)
    allow(runner).to receive(:call) do |member:, phase:, command:, env: {}, **_args|
      calls << {phase: phase, command: command, env: env}
      failure = phase == "prepare_template_dependencies" && calls.count { |call| call[:phase] == phase } == 1
      output = if failure
        <<~ERROR
          [/path/to/rubocop-packaging.gemspec] isn't a Gem::Specification (NilClass instead).
          The gemspec for rubocop-packaging-0.6.0 was missing or broken. (Bundler::GemspecError)
        ERROR
      else
        ""
      end
      Kettle::Family::CommandResult.new(
        member.name,
        phase,
        command,
        member.root,
        failure ? 1 : 0,
        !failure,
        "",
        output,
        0.0,
        false,
        nil
      )
    end

    workflow = described_class.new(command: "template", config: config, members: [member], execute: true)

    results = workflow.results

    expect(results).to all(be_ok)
    expect(calls.map { |call| call[:phase] }).to include(
      "prepare_template_dependencies",
      "prepare_template_dependencies_retry"
    )
    expect(calls.map { |call| call[:phase] }).not_to include("prepare_template_dependencies_recovery")
  end

  it "resets and retries template preparation when its bundled executable cannot boot" do
    write_template_config(command: "bundle exec kettle-jem install")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    calls = []
    runner = instance_double(Kettle::Family::CommandRunner)
    allow(Kettle::Family::CommandRunner).to receive(:new).and_return(runner)
    allow(runner).to receive(:call) do |member:, phase:, command:, env: {}, **_args|
      calls << {phase: phase, command: command, env: env}
      failure = phase == "prepare_template_dependencies" && calls.count { |call| call[:phase] == phase } == 1
      Kettle::Family::CommandResult.new(
        member.name,
        phase,
        command,
        member.root,
        failure ? 1 : 0,
        !failure,
        "",
        failure ? "Bundler::GemNotFound: Could not find kettle-soup-cover-3.0.0.rc6" : "",
        0.0,
        false,
        nil
      )
    end

    workflow = described_class.new(command: "template", config: config, members: [member], execute: true)
    allow(workflow).to receive(:validate_reset_gemfile_lock)

    results = workflow.results

    expect(results).to all(be_ok)
    expect(calls.map { |call| call[:phase] }).to include(
      "prepare_template_dependencies",
      "prepare_template_dependencies_recovery",
      "commit_normalized_lockfiles"
    )
    expect(calls.count { |call| call[:phase] == "prepare_template_dependencies" }).to eq(2)
  end

  it "installs the member bundle and retries when preparation crashes at boot on uninstalled locked gems" do
    write_template_config(command: "bundle exec kettle-jem install")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    calls = []
    runner = instance_double(Kettle::Family::CommandRunner)
    allow(Kettle::Family::CommandRunner).to receive(:new).and_return(runner)
    allow(runner).to receive(:call) do |member:, phase:, command:, env: {}, **_args|
      calls << {phase: phase, command: command, env: env}
      failure = phase == "prepare_template_dependencies" && calls.count { |call| call[:phase] == phase } == 1
      output = if failure
        <<~ERROR
          /path/to/bundler/definition.rb:736:in 'Bundler::Definition#materialize': Could not find actionmailer-8.0.5.2, railties-8.0.5.2, actionpack-8.0.5.2 in locally installed gems (Bundler::GemNotFound)
                  from /path/to/bundler/setup.rb:32:in '<top (required)>'
        ERROR
      else
        ""
      end
      Kettle::Family::CommandResult.new(
        member.name,
        phase,
        command,
        member.root,
        failure ? 1 : 0,
        !failure,
        "",
        output,
        0.0,
        false,
        nil
      )
    end

    results = described_class.new(command: "template", config: config, members: [member], execute: true).results

    expect(results).to all(be_ok)
    expect(calls.map { |call| call[:phase] }).to include("prepare_template_dependencies_install")
    expect(calls.map { |call| call[:phase] }).not_to include("prepare_template_dependencies_recovery")
    expect(calls.count { |call| call[:phase] == "prepare_template_dependencies" }).to eq(2)
    install_call = calls.find { |call| call[:phase] == "prepare_template_dependencies_install" }
    expect(install_call.fetch(:command)).to eq(%w[bundle install])
    expect(install_call.fetch(:env)["BUNDLE_GEMFILE"]).to eq(File.join(member.root, "Gemfile"))
    expect(install_call.fetch(:env)["RUBYOPT"].to_s).not_to include("-rbundler/setup")
  end

  it "stops when the self-healing install cannot repair the boot crash" do
    write_template_config(command: "bundle exec kettle-jem install")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    calls = []
    runner = instance_double(Kettle::Family::CommandRunner)
    allow(Kettle::Family::CommandRunner).to receive(:new).and_return(runner)
    allow(runner).to receive(:call) do |member:, phase:, command:, env: {}, **_args|
      calls << {phase: phase, command: command}
      failure = ["prepare_template_dependencies", "prepare_template_dependencies_install"].include?(phase)
      output = if phase == "prepare_template_dependencies"
        "Could not find railties-8.0.5.2 in locally installed gems (Bundler::GemNotFound)\n"
      else
        ""
      end
      Kettle::Family::CommandResult.new(
        member.name,
        phase,
        command,
        member.root,
        failure ? 1 : 0,
        !failure,
        "",
        output,
        0.0,
        false,
        nil
      )
    end

    results = described_class.new(command: "template", config: config, members: [member], execute: true).results

    expect(results.last).not_to be_ok
    expect(results.last.phase).to eq("prepare_template_dependencies_install")
    expect(results.last.stderr).to include("Self-healing bundle install could not repair the boot-time Bundler::GemNotFound")
    expect(calls.count { |call| call[:phase] == "prepare_template_dependencies" }).to eq(1)
    expect(calls.map { |call| call[:phase] }).not_to include("prepare_template_dependencies_recovery")
  end

  it "uses bundle lock --update syntax for nomono template recovery targets" do
    write_template_config(command: "bundle exec kettle-jem install")
    config_hash = YAML.load_file(File.join(@tmpdir, ".kettle", "family.yml"))
    config_hash.fetch("template")["normalize_lockfiles_command"] = "bundle lock"
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), YAML.dump(config_hash))
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("nomono")
    File.write(File.join(member.root, "Gemfile"), <<~RUBY)
      gem "nomono"
      gem "kettle-dev"
    RUBY
    File.write(File.join(member.root, "Gemfile.lock"), <<~LOCK)
      GEM
        specs:
          kettle-dev (3.1.0)
          nomono (1.1.5)
    LOCK
    workflow = described_class.new(command: "template", config: config, members: [member], execute: true)

    expect(workflow.send(:normalize_lockfiles_command, member: member, phase: "prepare_lockfiles")).to eq(
      "bundle lock --update nomono kettle-dev"
    )
  end

  it "retries template lockfile normalization once after a Bundler materialization failure" do
    write_template_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    calls = []
    runner = instance_double(Kettle::Family::CommandRunner)
    allow(Kettle::Family::CommandRunner).to receive(:new).and_return(runner)
    allow(runner).to receive(:call) do |member:, phase:, command:, env: {}, **_args|
      calls << {phase: phase, command: command, env: env}
      failure = phase == "prepare_lockfiles" && calls.count { |call| call[:phase] == "prepare_lockfiles" } == 1
      Kettle::Family::CommandResult.new(
        member.name,
        phase,
        command,
        member.root,
        failure ? 1 : 0,
        !failure,
        "",
        failure ? "Bundler::GemNotFound: Could not find stale-gem-1.0.0" : "",
        0.0,
        false,
        nil
      )
    end

    workflow = described_class.new(command: "template", config: config, members: [member], execute: true)
    allow(workflow).to receive(:validate_reset_gemfile_lock)

    results = workflow.results

    expect(results).to all(be_ok)
    expect(calls.map { |call| call[:phase] }).to start_with(
      "prepare_lockfiles",
      "prepare_lockfiles_recovery",
      "commit_normalized_lockfiles",
      "prepare_lockfiles"
    )
    expect(calls.count { |call| call[:phase] == "prepare_lockfiles" }).to eq(2)
    expect(calls.select { |call| call[:phase] == "prepare_lockfiles" }).to all(
      satisfy { |call| call.fetch(:env).fetch("K_JEM_TEMPLATING") == "true" }
    )
    expect(calls.find { |call| call[:phase] == "prepare_lockfiles_recovery" }.fetch(:env)).to include(
      "K_JEM_TEMPLATING" => "true"
    )
  end

  it "stops template lockfile recovery when the template graph cannot resolve" do
    write_template_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    calls = []
    runner = instance_double(Kettle::Family::CommandRunner)
    allow(Kettle::Family::CommandRunner).to receive(:new).and_return(runner)
    allow(runner).to receive(:call) do |member:, phase:, command:, env: {}, **_args|
      calls << {phase: phase, command: command, env: env}
      failure = %w[prepare_lockfiles prepare_lockfiles_recovery].include?(phase)
      Kettle::Family::CommandResult.new(
        member.name,
        phase,
        command,
        member.root,
        failure ? 1 : 0,
        !failure,
        "",
        failure ? "Bundler::VersionConflict: Could not resolve local family gem" : "",
        0.0,
        false,
        nil
      )
    end

    results = described_class.new(command: "template", config: config, members: [member], execute: true).results

    expect(results.last).to have_attributes(phase: "prepare_lockfiles_recovery", ok?: false)
    expect(calls.map { |call| call[:phase] }).to eq(%w[prepare_lockfiles prepare_lockfiles_recovery])
  end

  it "updates Bundler and retries checksum-aware template normalization when required" do
    stub_stable_bundler_version
    write_template_config(command: [RbConfig.ruby, "-e", "puts 'templated'"])
    config_hash = YAML.load_file(File.join(@tmpdir, ".kettle", "family.yml"))
    config_hash.fetch("template")["normalize_lockfiles_command"] = %w[bundle lock --update --add-checksums]
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), YAML.dump(config_hash))
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    calls = []
    runner = instance_double(Kettle::Family::CommandRunner)
    allow(Kettle::Family::CommandRunner).to receive(:new).and_return(runner)
    allow(runner).to receive(:call) do |member:, phase:, command:, env: {}, **_args|
      calls << {phase: phase, command: command, env: env}
      unsupported = phase == "prepare_lockfiles" && calls.count { |call| call[:phase] == "prepare_lockfiles" } == 1
      Kettle::Family::CommandResult.new(
        member.name,
        phase,
        command,
        member.root,
        unsupported ? 1 : 0,
        !unsupported,
        "",
        unsupported ? "Unknown switches \"--add-checksums\"" : "",
        0.0,
        false,
        nil
      )
    end

    results = described_class.new(command: "template", config: config, members: [member], execute: true).results

    expect(results).to all(be_ok)
    expect(calls.map { |call| call[:phase] }).to start_with(
      "prepare_lockfiles",
      "prepare_lockfiles_bundler_recovery",
      "prepare_lockfiles"
    )
    expect(calls.fetch(1).fetch(:command)).to eq(pinned_bundler_update_argv)
    expect(calls.fetch(2).fetch(:command)).to eq(%w[bundle lock --update])
    expect(calls.count { |call| call[:phase] == "prepare_lockfiles" }).to eq(2)
  end

  it "preserves shell operators when retrying a checksum-aware compound command" do
    skip_for(engine: "ruby", versions: "head", reason: "requires an installed stable Bundler version")

    write_template_config(command: [RbConfig.ruby, "-e", "puts 'templated'"])
    config_hash = YAML.load_file(File.join(@tmpdir, ".kettle", "family.yml"))
    config_hash.fetch("template")["normalize_lockfiles_command"] = "bundle update nomono --bundler && bundle lock --add-checksums"
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), YAML.dump(config_hash))
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    File.write(File.join(member.root, "Gemfile.lock"), <<~LOCK)
      GEM
        specs:
          kettle-dev (2.5.14)
          nomono (1.1.2)

      BUNDLED WITH
       2.0.0
    LOCK
    stub_latest_nomono("1.1.2")
    calls = []
    runner = instance_double(Kettle::Family::CommandRunner)
    allow(Kettle::Family::CommandRunner).to receive(:new).and_return(runner)
    allow(runner).to receive(:call) do |member:, phase:, command:, env: {}, **_args|
      calls << {phase: phase, command: command, env: env}
      unsupported = phase == "prepare_lockfiles" && calls.count { |call| call[:phase] == "prepare_lockfiles" } == 1
      Kettle::Family::CommandResult.new(
        member.name, phase, command, member.root, unsupported ? 1 : 0, !unsupported,
        "", unsupported ? "Unknown switches \"--add-checksums\"" : "", 0.0, false, nil
      )
    end

    results = described_class.new(command: "template", config: config, members: [member], execute: true).results

    expect(results).to all(be_ok)
    expect(calls.fetch(0).fetch(:command)).to eq("bundle update nomono kettle-dev --bundler && bundle lock --add-checksums")
    expect(calls.fetch(2).fetch(:command)).to eq("bundle update nomono kettle-dev --bundler && bundle lock")
  end

  it "autostashes permitted changes before member target branch worktree setup" do
    write_template_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    write_template_config(root: member.root, release_target_branches: %w[r1 r2])
    initialize_git_repo(member.root, branches: %w[r1 r2])
    FileUtils.mkdir_p(File.join(member.root, "lib"))
    File.write(File.join(member.root, "lib", "scratch.rb"), "dirty\n")

    results = described_class.new(
      command: "template",
      config: config,
      members: [member],
      execute: true
    ).results

    expect(results.map(&:phase)).to include("template_branch_fetch", "template_worktree_add")
    expect(results.map(&:phase)).not_to include("release_checkout_preflight")
    expect(results).to all(be_ok)
  end

  it "blocks template sync on a dirty worktree when autostash is disabled" do
    write_template_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    initialize_git_repo(member.root, branches: [])
    File.write(File.join(member.root, "scratch.txt"), "dirty\n")

    results = described_class.new(command: "template", config: config, members: [member], execute: true, autostash: false).results

    expect(results).to contain_exactly(have_attributes(phase: "template_sync_preflight", success: false))
    expect(results.first.stderr).to include("automatic template autostash is disabled")
  end

  it "rejects disallowed dirty files for every member before creating any autostash" do
    write_template_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = member_at("alpha")
    beta = member_at("beta")
    [alpha, beta].each { |member| initialize_git_repo(member.root, branches: []) }
    FileUtils.mkdir_p(File.join(alpha.root, "lib"))
    File.write(File.join(alpha.root, "lib", "scratch.rb"), "allowed\n")
    File.write(File.join(beta.root, "README.md"), "disallowed\n")

    results = described_class.new(command: "template", config: config, members: [alpha, beta], execute: true, jobs: 1).results

    expect(results.map(&:member_name)).to eq(["beta"])
    expect(results.first.stderr).to include("README.md")
    expect(results.first.stderr).not_to include("lib/scratch.rb")
    expect(git_output(alpha.root, "stash", "list")).to be_empty
    expect(git_output(beta.root, "stash", "list")).to be_empty
  end

  it "restores completed autostashes when template synchronization fails" do
    write_template_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    initialize_git_repo(member.root, branches: [])
    workflow = described_class.new(command: "template", config: config, members: [member], execute: true)
    failure = Kettle::Family::CommandResult.new(
      member.name,
      "template_sync",
      ["git", "pull", "--rebase"],
      member.root,
      1,
      false,
      "",
      "pull failed",
      0.0,
      false,
      "command failed"
    )
    stashes = [{member: member, ref: "stash@{0}"}]
    allow(workflow).to receive_messages(
      template_worktree_sync_results: [[failure], stashes],
      restore_template_autostashes: []
    )

    results = workflow.results

    expect(results).to contain_exactly(failure)
    expect(workflow).to have_received(:restore_template_autostashes).with(
      stashes,
      runner: anything,
      preserve_members: []
    )
  end

  it "tags branch worktree results by filesystem path identity" do
    write_template_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    workflow = described_class.new(command: "template", config: config, members: [member], execute: true)
    result = Kettle::Family::CommandResult.new(member.name, "template_branch_sync", [], "/alternate/alpha", 0, true, "", "", 0.0, false, nil)
    entries = [{member: member, branch: "main"}]
    allow(Kettle::Family::Paths).to receive(:same?).with(member.root, "/alternate/alpha").and_return(true)

    workflow.send(:tag_template_worktree_results, [result], entries)

    expect(result.branch).to eq("main")
  end

  it "autostashes changes under lib, spec, and test and restores them afterward" do
    write_template_config(command: [RbConfig.ruby, "-e", "File.write('templated.txt', 'ok')"], normalize_lockfiles: false)
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    initialize_git_repo(member.root, branches: [])
    %w[lib spec test].each do |directory|
      FileUtils.mkdir_p(File.join(member.root, directory))
      File.write(File.join(member.root, directory, "scratch.rb"), "dirty\n")
    end

    workflow = described_class.new(command: "template", config: config, members: [member], execute: true)
    runner = Kettle::Family::CommandRunner.new(execute: true, accept: true)
    results, stashes = workflow.send(:template_worktree_sync_results, runner: runner)

    expect(results).to all(be_ok)
    expect(stashes).to contain_exactly(include(member: member))
    %w[lib spec test].each do |directory|
      expect(File).not_to exist(File.join(member.root, directory, "scratch.rb"))
    end

    restores = workflow.send(:restore_template_autostashes, stashes, runner: runner)

    expect(restores).to all(be_ok)
    %w[lib spec test].each do |directory|
      expect(File.read(File.join(member.root, directory, "scratch.rb"))).to eq("dirty\n")
    end
  end

  it "allows generated lockfiles and modular local Gemfiles to remain in place" do
    write_template_config(normalize_lockfiles: false)
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    initialize_git_repo(member.root, branches: [])
    FileUtils.mkdir_p(File.join(member.root, "gemfiles", "modular"))
    File.write(File.join(member.root, "Gemfile.lock"), "recorded\n")
    File.write(File.join(member.root, "gemfiles", "modular", "templating_local.gemfile"), "recorded\n")
    run_git(member.root, "add", "Gemfile.lock", "gemfiles/modular/templating_local.gemfile")
    run_git(member.root, "commit", "--quiet", "-m", "Add generated template outputs")
    File.write(File.join(member.root, "Gemfile.lock"), "local\n")
    File.write(File.join(member.root, "gemfiles", "modular", "templating_local.gemfile"), "local\n")

    workflow = described_class.new(command: "template", config: config, members: [member], execute: true)
    runner = Kettle::Family::CommandRunner.new(execute: true, accept: true)
    results, stashes = workflow.send(:template_worktree_sync_results, runner: runner)

    expect(workflow.send(:template_blocking_dirty_paths, Kettle::Family::GitStatus.dirty_paths(member.root))).to be_empty
    expect(workflow.send(:template_blocking_dirty_paths, [" M ../beta/Gemfile.lock", " M ../beta/gemfiles/modular/style_local.gemfile"])).to be_empty
    expect(results).to all(be_ok)
    expect(stashes).to be_empty
    expect(git_output(member.root, "stash", "list")).to be_empty
  end

  it "uses Git autostash while synchronizing retained managed template outputs" do
    write_template_config(normalize_lockfiles: false)
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    initialize_git_repo(member.root, branches: [])
    File.write(File.join(member.root, "Gemfile.lock"), "recorded\n")
    run_git(member.root, "add", "Gemfile.lock")
    run_git(member.root, "commit", "--quiet", "-m", "Add generated lockfile")
    File.write(File.join(member.root, "Gemfile.lock"), "local\n")

    workflow = described_class.new(command: "template", config: config, members: [member], execute: true)
    runner = instance_double(Kettle::Family::CommandRunner)
    result = Kettle::Family::CommandResult.new(member.name, "template_sync", [], member.root, 0, true, "", "", 0.0, false, nil)
    allow(workflow).to receive(:git_upstream_for).with(member).and_return("origin/main")
    allow(runner).to receive(:call).and_return(result)

    results, stashes = workflow.send(:template_worktree_sync_results, runner: runner)

    expect(results).to eq([result])
    expect(stashes).to be_empty
    expect(runner).to have_received(:call).with(
      member: member,
      phase: "template_sync",
      command: ["git", "pull", "--rebase", "--autostash"]
    )
  end

  it "rolls back failed template output before restoring an autostash" do
    write_template_config(command: [RbConfig.ruby, "-e", "File.write('templated.txt', 'partial'); exit 1"], normalize_lockfiles: false)
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    initialize_git_repo(member.root, branches: [])
    FileUtils.mkdir_p(File.join(member.root, "lib"))
    File.write(File.join(member.root, "lib", "scratch.rb"), "dirty\n")

    results = described_class.new(command: "template", config: config, members: [member], execute: true).results

    expect(results.map(&:phase)).to include("template_autostash_rollback")
    expect(results.find { |result| result.phase == "template_autostash_rollback" }).to be_ok
    expect(File.read(File.join(member.root, "lib", "scratch.rb"))).to eq("dirty\n")
    expect(File).not_to exist(File.join(member.root, "templated.txt"))
    expect(git_output(member.root, "stash", "list")).to be_empty
  end

  it "preserves failed template output and its autostash when cleanup is disabled" do
    write_template_config(command: [RbConfig.ruby, "-e", "File.write('templated.txt', 'partial'); exit 1"], normalize_lockfiles: false)
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    initialize_git_repo(member.root, branches: [])
    FileUtils.mkdir_p(File.join(member.root, "lib"))
    File.write(File.join(member.root, "lib", "scratch.rb"), "dirty\n")

    results = described_class.new(
      command: "template",
      config: config,
      members: [member],
      execute: true,
      template_cleanup: false
    ).results

    preserved = results.find { |result| result.phase == "template_autostash_preserved" }
    expect(preserved).to be_ok
    expect(preserved.skipped).to be(true)
    expect(results.map(&:phase)).not_to include("template_autostash_rollback")
    expect(File).to exist(File.join(member.root, "templated.txt"))
    expect(File).not_to exist(File.join(member.root, "lib", "scratch.rb"))
    expect(git_output(member.root, "stash", "list")).to include("kettle-family-template-alpha")
  end

  it "restores non-failed member autostashes when cleanup is disabled" do
    write_template_config(
      command: [
        RbConfig.ruby,
        "-e",
        "if File.basename(Dir.pwd) == 'alpha'; File.write('templated.txt', 'partial'); exit 1; end"
      ],
      normalize_lockfiles: false
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    alpha = member_at("alpha")
    beta = member_at("beta")
    [alpha, beta].each do |member|
      initialize_git_repo(member.root, branches: [])
      FileUtils.mkdir_p(File.join(member.root, "lib"))
      File.write(File.join(member.root, "lib", "scratch.rb"), "dirty\n")
    end

    results = described_class.new(
      command: "template",
      config: config,
      members: [alpha, beta],
      execute: true,
      jobs: 1,
      template_cleanup: false
    ).results

    expect(results.count { |result| result.phase == "template_autostash_preserved" }).to eq(1)
    expect(git_output(alpha.root, "stash", "list")).to include("kettle-family-template-alpha")
    expect(git_output(beta.root, "stash", "list")).to be_empty
    expect(File).not_to exist(File.join(alpha.root, "lib", "scratch.rb"))
    expect(File.read(File.join(beta.root, "lib", "scratch.rb"))).to eq("dirty\n")
  end

  it "recognizes generated lockfiles below a monorepo root" do
    write_template_config(normalize_lockfiles: false)
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    workflow = described_class.new(command: "template", config: config, members: [member])

    expect(workflow.send(:template_generated_lockfile_path?, " M gems/alpha/Gemfile.lock")).to be(true)
    expect(workflow.send(:template_generated_lockfile_path?, " M gems/alpha/.structuredmerge/kettle-jem.lock")).to be(true)
    expect(workflow.send(:template_generated_lockfile_path?, " M gems/alpha/README.md")).to be(false)
  end

  it "pulls an upstream branch before a clean template run" do
    write_template_config
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")
    initialize_git_repo(member.root, branches: [])
    remote = File.join(@tmpdir, "alpha-origin.git")
    run_git(@tmpdir, "init", "--bare", "--quiet", remote)
    run_git(member.root, "remote", "add", "origin", remote)
    run_git(member.root, "push", "--quiet", "--set-upstream", "origin", "HEAD")

    workflow = described_class.new(command: "template", config: config, members: [member], execute: true)
    runner = Kettle::Family::CommandRunner.new(execute: true, accept: true)
    results, = workflow.send(:template_worktree_sync_results, runner: runner)

    expect(results).to contain_exactly(have_attributes(phase: "template_sync", success: true))
  end

  it "bootstraps legacy members without bundle exec when templating wiring is absent" do
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = member_at("alpha")

    results = described_class.new(command: "template", config: config, members: [member]).results

    expect(results.fetch(0).command).to eq(["sh", "-c", "kettle-jem prepare --quiet --events"])
    expect(results.fetch(1).command).to eq(["sh", "-c", "kettle-jem install --quiet --events"])
  end

  it "runs default templating outside the member bundle when templating wiring is present" do
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), YAML.dump("template" => {"normalize_lockfiles" => false}))
    member = member_at("alpha")
    File.write(
      File.join(member.root, "Gemfile"),
      %(eval_gemfile "gemfiles/modular/templating.gemfile" if ENV.fetch("K_JEM_TEMPLATING", "false").casecmp("true").zero?\n)
    )
    config = Kettle::Family::Config.load(root: @tmpdir)
    workflow = described_class.new(command: "template", config: config, members: [member])

    expect(workflow.send(:default_template_command, member)).to eq("kettle-jem install")
    expect(workflow.send(:template_command, member)).to eq("kettle-jem install --quiet --events")
  end

  def write_template_config(root: @tmpdir, command: [RbConfig.ruby, "-e", "puts 'templated'"], release_target_branches: nil, normalize_lockfiles: true, family_mode: nil)
    config = {
      "template" => {
        "command" => command,
        "profile" => "full",
        "repository_topology" => "standalone",
        "normalize_lockfiles" => normalize_lockfiles,
        "normalize_lockfiles_command" => [RbConfig.ruby, "-e", "puts 'normalized'"]
      }
    }
    config["family"] = {"mode" => family_mode} if family_mode
    config["release"] = {"target_branches" => release_target_branches} if release_target_branches
    FileUtils.mkdir_p(File.join(root, ".kettle"))
    File.write(
      File.join(root, ".kettle", "family.yml"),
      YAML.dump(config)
    )
  end

  def family_local_env_name
    "#{File.basename(@tmpdir).gsub(/[^A-Za-z0-9]+/, "_").upcase}_DEV"
  end

  def installed_kettle_jem_executable
    File.join(@tmpdir, "installed", "kettle-jem", "exe", "kettle-jem")
  end

  def member_at(name)
    root = File.join(@tmpdir, name)
    FileUtils.mkdir_p(root)
    Kettle::Family::Member.new(name: name, root: root, gemspec_path: File.join(root, "#{name}.gemspec"), version: "1.0.0", dependencies: [])
  end

  def git_output(root, *arguments)
    stdout, stderr, status = Open3.capture3("git", "-C", root, *arguments)
    raise stderr unless status.success?

    stdout
  end

  def write_nomono_bundle(member, floor:, locked:)
    File.write(File.join(member.root, "Gemfile"), <<~RUBY)
      source "https://gem.coop"

      gem "nomono", "~> 1.1", ">= #{floor}", require: false
    RUBY
    File.write(File.join(member.root, "Gemfile.lock"), <<~LOCK)
      GEM
        remote: https://gem.coop/
        specs:
          nomono (#{locked})

      DEPENDENCIES
        nomono (~> 1.1, >= #{floor})
    LOCK
  end

  def stub_latest_nomono(version)
    allow(Kettle::Dev::RubyGemsVersions).to receive(:fetch).with("nomono").and_return([{"number" => version}])
  end

  def stub_stable_bundler_version(version = "4.0.22")
    loaded_specs = {"bundler" => double(version: Gem::Version.new(version))}
    allow(Gem).to receive_messages(loaded_specs: loaded_specs, path: [])
    allow(Gem::Specification).to receive(:find_all_by_name).and_call_original
    allow(Gem::Specification).to receive(:find_all_by_name).with("bundler").and_return([double(version: Gem::Version.new(version))])
  end

  def pinned_bundler_update_argv(*extra_gems, version: "4.0.22")
    ["bundle", "_#{version}_", "update", *extra_gems, "--bundler=#{version}"]
  end

  def stub_successful_runner(captured_calls)
    command_runner = instance_double(Kettle::Family::CommandRunner)
    allow(Kettle::Family::CommandRunner).to receive(:new).and_return(command_runner)
    allow(command_runner).to receive(:call) do |member:, phase:, command:, env: {}, **_args|
      captured_calls << {member: member.name, phase: phase, command: command, env: env}
      Kettle::Family::CommandResult.new(
        member.name,
        phase,
        command,
        member.root,
        0,
        true,
        (phase == "template") ? "{\"event_version\":1,\"type\":\"summary\",\"changed_count\":0}\n" : "",
        "",
        0.0,
        false,
        nil
      )
    end
  end

  def initialize_git_repo(root, branches:)
    run_git(root, "init", "--quiet")
    run_git(root, "config", "user.email", "kettle-family@example.test")
    run_git(root, "config", "user.name", "Kettle Family")
    File.write(File.join(root, "Gemfile.lock"), "clean\n")
    run_git(root, "add", ".")
    run_git(root, "commit", "--quiet", "-m", "Initial")
    branches.each { |branch| run_git(root, "branch", branch) }
  end

  def run_git(root, *args)
    system("git", *args, chdir: root, exception: true)
  end
end
