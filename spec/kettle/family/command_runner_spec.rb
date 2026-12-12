# frozen_string_literal: true

require "fileutils"
require "shellwords"
require "stringio"
require "tmpdir"
require "timeout"

RSpec.describe Kettle::Family::CommandRunner do
  # The mise exec prefix resolves through the family MiseAdapter; pin the
  # executable to bare "mise" so prefix-shape assertions stay literal.
  # Examples exercising passthrough swap in an unavailable adapter.
  before do
    Kettle::Family.mise_adapter = build_mise_adapter(executable: "mise")
  end

  around do |example|
    Dir.mktmpdir("kettle-family-runner-spec") do |dir|
      @tmpdir = dir
      example.run
    end
  end

  it "returns skipped dry-run results" do
    member = member_at("alpha")

    result = described_class.new.call(member: member, phase: "test", command: "echo alpha")

    expect(result).to be_ok
    expect(result.skipped).to be(true)
    expect(result.command).to eq(["sh", "-c", "echo alpha"])
    expect(result.reason).to include("--execute")
  end

  it "runs String commands in a non-login shell so the caller's PATH survives (issue #136)" do
    member = member_at("alpha")
    marker = File.join(@tmpdir, "first-path-entry")
    command = "printf %s \"${PATH%%:*}\" > #{Shellwords.escape(marker)}"

    result = described_class.new(execute: true).call(member: member, phase: "test", command: command, env: {"PATH" => "/kettle-family-first:#{ENV.fetch("PATH")}"})

    expect(File.read(marker)).to eq("/kettle-family-first")
    expect(result).to be_ok
    expect(result.command.first(2)).to eq(%w[sh -c])
  end

  it "writes command output to a transcript log when requested" do
    member = member_at("alpha")
    log_path = File.join(@tmpdir, "tmp", "kettle-family", "release", "alpha-release_publish.log")

    result = described_class.new(execute: true).call(
      member: member,
      phase: "release_publish",
      command: [RbConfig.ruby, "-e", "$stdout.puts 'stdout line'; $stderr.puts 'stderr line'"],
      log_path: log_path
    )

    expect(result).to be_ok
    expect(result.log_path).to eq(log_path)
    expect(File.read(log_path)).to include("stdout line")
    expect(File.read(log_path)).to include("stderr line")
  end

  it "wraps commands with mise when a member has mise.toml" do
    member = member_at("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\n")
    Kettle::Family.mise_adapter = build_mise_adapter(executable: "/fake/bin/mise")

    result = described_class.new.call(member: member, phase: "test", command: ["ruby", "-v"])

    # The resolved absolute path must spawn: the child's filtered PATH can
    # exclude the directory holding a bare "mise" (CI ENOENT regression).
    expect(result.command).to start_with("/fake/bin/mise", "exec", "-C", member.root, "--")
  end

  it "runs the command unwrapped when the mise executable cannot be resolved" do
    member = member_at("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\n")
    Kettle::Family.mise_adapter = build_mise_adapter(executable: nil)

    result = described_class.new.call(member: member, phase: "test", command: ["ruby", "-v"])

    # No mise means no member runtime to activate; wrapping would spawn an
    # unresolvable bare "mise" (ENOENT under the filtered child PATH).
    expect(result.command).to eq(["ruby", "-v"])
  end

  it "still injects env via env(1) when unwrapping an unresolvable mise" do
    member = member_at("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\n")
    Kettle::Family.mise_adapter = build_mise_adapter(executable: nil)

    result = described_class.new.call(
      member: member, phase: "test", command: ["ruby", "-v"],
      env: {"K_JEM_TEMPLATING" => "true", "STRUCTUREDMERGE_DEV" => nil}
    )

    if Gem.win_platform?
      expect(result.command.first(4)).to eq(["ruby", "--disable=rubyopt", "-e", described_class::WINDOWS_ENV_EXEC_SCRIPT])
      expect(result.command).to include("K_JEM_TEMPLATING=true", "STRUCTUREDMERGE_DEV")
    else
      expect(result.command).to eq(["env", "-u", "STRUCTUREDMERGE_DEV", "K_JEM_TEMPLATING=true", "ruby", "-v"])
    end
  end

  it "runs an explicit raw command without wrapping it in mise" do
    member = member_at("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\n")

    result = described_class.new.call(
      member: member,
      phase: "mise_trust",
      command: ["mise", "trust", "-C", member.root],
      raw: true
    )

    expect(result.command).to eq(["mise", "trust", "-C", member.root])
  end

  it "runs a non-mise member command without a mise wrapper" do
    member = member_at("alpha")

    result = described_class.new.call(member: member, phase: "test", command: ["ruby", "-v"])

    expect(result.command).to eq(["ruby", "-v"])
  end

  it "injects workflow env after mise so member config cannot override it" do
    member = member_at("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\nK_JEM_TEMPLATING = \"false\"\n")

    result = described_class.new.call(
      member: member,
      phase: "template",
      command: ["bundle", "exec", "kettle-jem", "install"],
      env: {"K_JEM_TEMPLATING" => "true"}
    )

    if Gem.win_platform?
      expect(result.command).to include(
        described_class::WINDOWS_ENV_EXEC_SCRIPT,
        "K_JEM_TEMPLATING=true",
        "--",
        "bundle",
        "exec",
        "kettle-jem",
        "install"
      )
    else
      expect(result.command).to eq(
      [
        "mise",
        "exec",
        "-C",
        member.root,
        "--",
        "env",
        "K_JEM_TEMPLATING=true",
        "bundle",
        "exec",
        "kettle-jem",
        "install"
      ]
    )
    end
  end

  it "builds a portable Windows environment wrapper after mise" do
    member = member_at("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\nK_JEM_TEMPLATING = \"false\"\n")
    allow(Gem).to receive(:win_platform?).and_return(true)

    result = described_class.new.call(
      member: member,
      phase: "template",
      command: ["bundle", "exec", "kettle-jem", "install"],
      env: {"K_JEM_TEMPLATING" => "true"}
    )

    expect(result.command.first(7)).to eq(["mise", "exec", "-C", member.root, "--", "ruby", "--disable=rubyopt"])
    expect(result.command).to include("K_JEM_TEMPLATING=true", "--", "bundle", "exec", "kettle-jem", "install")
    expect(result.command).not_to include("env")

    child_env = ENV.select do |key, _value|
      %w[HOME PATH TMP TMPDIR TEMP SYSTEMROOT WINDIR].include?(key.upcase)
    end
    child_env["K_JEM_TEMPLATING"] = "false"
    stdout, stderr, status = Open3.capture3(
      child_env,
      RbConfig.ruby,
      "--disable=rubyopt",
      "-e",
      described_class::WINDOWS_ENV_EXEC_SCRIPT,
      "--",
      "0",
      "1",
      "K_JEM_TEMPLATING=true",
      "--",
      RbConfig.ruby,
      "--disable=rubyopt",
      "-e",
      "print ENV.fetch('K_JEM_TEMPLATING')",
      unsetenv_others: true
    )
    expect(status).to be_success, stderr
    expect(stdout).to eq("true")
  end

  it "places env unset options before env assignments" do
    member = member_at("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\n")

    result = described_class.new.call(
      member: member,
      phase: "release_normalize_lockfiles",
      command: ["bundle", "update", "nomono"],
      env: {
        "KETTLE_JEM_QUIET" => "true",
        "DEBUG" => nil,
        "BUNDLE_QUIET" => "true",
        "DEBUG_RESOLVER" => nil
      }
    )

    if Gem.win_platform?
      expect(result.command).to include(
        "2",
        "DEBUG",
        "DEBUG_RESOLVER",
        "KETTLE_JEM_QUIET=true",
        "BUNDLE_QUIET=true",
        "--",
        "bundle",
        "update",
        "nomono"
      )
    else
      expect(result.command).to eq(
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
        "KETTLE_JEM_QUIET=true",
        "BUNDLE_QUIET=true",
        "bundle",
        "update",
        "nomono"
      ]
    )
    end
  end

  it "keeps sensitive env out of mise command argv while passing it to the child process" do
    member = member_at("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\n")
    runner = described_class.new
    env = {
      "KETTLE_RELEASE_SECRETS_PROVIDER" => "1password",
      "KETTLE_RELEASE_GEM_SIGNING_PASSPHRASE_SOURCE" => "cached",
      "KETTLE_RELEASE_GEM_SIGNING_PASSPHRASE" => "secret"
    }

    result = runner.call(
      member: member,
      phase: "release_publish",
      command: ["bundle", "exec", "kettle-release"],
      env: env
    )

    if Gem.win_platform?
      expect(result.command).to include(
        "KETTLE_RELEASE_SECRETS_PROVIDER=1password",
        "KETTLE_RELEASE_GEM_SIGNING_PASSPHRASE_SOURCE=cached",
        "--",
        "bundle",
        "exec",
        "kettle-release"
      )
    else
      expect(result.command).to eq(
      [
        "mise",
        "exec",
        "-C",
        member.root,
        "--",
        "env",
        "KETTLE_RELEASE_SECRETS_PROVIDER=1password",
        "KETTLE_RELEASE_GEM_SIGNING_PASSPHRASE_SOURCE=cached",
        "bundle",
        "exec",
        "kettle-release"
      ]
    )
    end
    expect(result.command.join(" ")).not_to include("secret")
    expect(runner.send(:process_env, member: member, env: env))
      .to include("KETTLE_RELEASE_GEM_SIGNING_PASSPHRASE" => "secret")
  end

  it "retains PATH for nested commands in mise-managed members" do
    member = member_at("alpha")
    File.write(File.join(member.root, ".tool-versions"), "ruby 4.0.5\n")
    runner = described_class.new

    allow(runner).to receive(:unbundled_process_env).and_return({})

    path = runner.send(:process_env, member: member, env: {}).fetch("PATH")

    expect(path).not_to include(Gem.bindir)
    expect(path).not_to include(File.dirname(RbConfig.ruby))
    expect(path).not_to be_empty
  end

  it "retains the caller Mise launcher while removing the outer runtime before a member command" do
    member = member_at("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\n")
    runner = described_class.new
    launcher_dir = File.join(@tmpdir, "mise-launcher")
    FileUtils.mkdir_p(launcher_dir)
    File.write(File.join(launcher_dir, "mise"), "#!/bin/sh\n")
    FileUtils.chmod("u+x", File.join(launcher_dir, "mise"))
    outer_paths = [Gem.bindir, File.realpath(File.dirname(RbConfig.ruby))]
    allow(runner).to receive(:unbundled_process_env).and_return(
      "PATH" => [outer_paths.first, "/opt/member-tools", outer_paths.last].join(File::PATH_SEPARATOR)
    )
    allow(ENV).to receive(:[]).with("PATH").and_return(launcher_dir)

    path = runner.send(:process_env, member: member, env: {}).fetch("PATH")

    expect(path.split(File::PATH_SEPARATOR)).to eq(["/opt/member-tools", launcher_dir])
  end

  it "clears the outer mise session before entering a member mise environment" do
    member = member_at("alpha")
    File.write(File.join(member.root, "mise.toml"), "[env]\n")
    runner = described_class.new
    allow(runner).to receive(:unbundled_process_env).and_return(
      "PATH" => "/opt/member-tools",
      "__MISE_DIFF" => "outer-config",
      "__MISE_SESSION" => "outer-session",
      "MISE_SHELL" => "bash"
    )

    env = runner.send(:process_env, member: member, env: {})

    expect(env).not_to include("__MISE_DIFF", "__MISE_SESSION")
    expect(env).to include("MISE_SHELL" => "bash")
  end

  it "wraps commands with mise when a member has .tool-versions" do
    member = member_at("alpha")
    File.write(File.join(member.root, ".tool-versions"), "ruby 4.0.5\n")

    result = described_class.new.call(
      member: member,
      phase: "template",
      command: ["kettle-jem", "install"],
      env: {"K_JEM_TEMPLATING" => "true"}
    )

    expected = [
      "mise",
      "exec",
      "-C",
      member.root,
      "--",
      "env",
      "K_JEM_TEMPLATING=true",
      "kettle-jem",
      "install"
    ]
    if Gem.win_platform?
      expect(result.command).to start_with("mise", "exec", "-C", member.root, "--", "ruby", "--disable=rubyopt", "-e")
      expect(result.command).to include("K_JEM_TEMPLATING=true", "--", "kettle-jem", "install")
    else
      expect(result.command).to eq(expected)
    end
  end

  it "executes commands when requested" do
    member = member_at("alpha")

    result = described_class.new(execute: true).call(
      member: member,
      phase: "test",
      command: [RbConfig.ruby, "-e", "puts 'ran'"]
    )

    expect(result).to be_ok
    expect(result.skipped).to be(false)
    expect(result.stdout).to eq("ran\n")
    expect(result.status).to eq(0)
  end

  it "executes child commands with the parent Bundler environment removed" do
    member = member_at("alpha")

    result = described_class.new(execute: true).call(
      member: member,
      phase: "test",
      command: [
        RbConfig.ruby,
        "-e",
        "puts [ENV['BUNDLE_GEMFILE'], ENV['RUBYOPT'].to_s.include?('bundler/setup')].inspect"
      ],
      env: {"BUNDLE_GEMFILE" => File.join(member.root, "Gemfile")}
    )

    expect(result).to be_ok
    expect(result.stdout).to eq("[\"#{File.join(member.root, "Gemfile")}\", false]\n")
  end

  it "uses an unbundled child env without mutating the parent Bundler env" do
    member = member_at("alpha")
    allow(Bundler).to receive(:with_unbundled_env).and_raise("global ENV mutation is unsafe")

    result = described_class.new(execute: true).call(
      member: member,
      phase: "test",
      command: [
        RbConfig.ruby,
        "-e",
        "puts ENV['RUBYOPT'].to_s.include?('bundler/setup')"
      ]
    )

    expect(result).to be_ok
    expect(result.stdout).to eq("false\n")
  end

  it "does not inherit an outer bundle activation from a nested command" do
    member = member_at("alpha")
    runner = described_class.new(execute: true)
    allow(Bundler).to receive_messages(
      original_env: {
        "BUNDLE_GEMFILE" => "/workspace/outer/Gemfile",
        "BUNDLE_LOCKFILE" => "/workspace/outer/Gemfile.lock"
      },
      unbundled_env: {"PATH" => ENV.fetch("PATH")}
    )

    result = runner.call(
      member: member,
      phase: "test",
      command: [
        RbConfig.ruby,
        "-e",
        "puts [ENV['BUNDLE_GEMFILE'], ENV['BUNDLE_LOCKFILE']].inspect"
      ]
    )

    expect(result).to be_ok
    expect(result.stdout).to eq("[nil, nil]\n")
  end

  it "captures failing commands" do
    member = member_at("alpha")

    result = described_class.new(execute: true).call(
      member: member,
      phase: "test",
      command: [RbConfig.ruby, "-e", "warn 'nope'; exit 7"]
    )

    expect(result).not_to be_ok
    expect(result.status).to eq(7)
    expect(result.stderr).to eq("nope\n")
    expect(result.reason).to eq("command failed")
  end

  it "falls back to Open3 for interactive commands when PTY is unavailable" do
    member = member_at("alpha")
    runner = described_class.new(execute: true, gem_signing_password: "secret")
    allow(runner).to receive(:pty_available?).and_return(false)
    allow($stdin).to receive(:tty?).and_return(false)

    result = runner.call(
      member: member,
      phase: "release_publish",
      command: [RbConfig.ruby, "-e", "warn 'interactive'; puts 'fallback'"]
    )

    expect(result).to be_ok
    expect(result.stdout).to eq("fallback\n")
    expect(result.stderr).to eq("interactive\n")
  end

  it "uses PTY for interactive commands when available" do
    member = member_at("alpha")
    runner = described_class.new(execute: true)
    skip "PTY is unavailable on this Ruby engine" unless runner.send(:pty_available?)

    result = runner.call(
      member: member,
      phase: "release_publish",
      command: [RbConfig.ruby, "-e", "puts 'pty'"],
      interactive: true
    )

    expect(result).to be_ok
    expect(result.stdout).to include("pty")
    expect(result.stderr).to eq("")
  end

  it "filters consumed stdout events from interactive terminal output" do
    member = member_at("alpha")
    runner = described_class.new(execute: true)
    allow(runner).to receive(:pty_available?).and_return(false)
    result = nil
    events = []

    expect do
      result = runner.call(
        member: member,
        phase: "release_publish",
        command: [
          RbConfig.ruby,
          "-rjson",
          "-e",
          "puts 'Release complete'; puts JSON.generate(event_version: 1, type: 'summary', status: 'ok'); puts 'Done'"
        ],
        interactive: true,
        stdout_line_handler: lambda do |line|
          payload = JSON.parse(line)
          events << payload
          payload["event_version"]
        rescue JSON::ParserError
          false
        end
      )
    end.to output(/\ARelease complete\r?\nDone\r?\n\z/).to_stdout

    expect(result).to be_ok
    expect(result.stdout).to include("\"event_version\":1")
    expect(events).to contain_exactly(include("type" => "summary", "status" => "ok"))
  end

  it "can keep unconsumed interactive output in the transcript without printing it" do
    member = member_at("alpha")
    log_path = File.join(@tmpdir, "tmp", "kettle-family", "release", "alpha-release_publish.log")
    runner = described_class.new(execute: true)
    allow(runner).to receive(:pty_available?).and_return(false)
    result = nil
    events = []

    expect do
      expect do
        result = runner.call(
          member: member,
          phase: "release_publish",
          command: [
            RbConfig.ruby,
            "-rjson",
            "-e",
            "puts 'raw stdout'; warn 'raw stderr'; puts JSON.generate(event_version: 1, type: 'summary', status: 'ok')"
          ],
          interactive: true,
          stdout_line_handler: lambda do |line|
            payload = JSON.parse(line)
            events << payload
            payload["event_version"]
          rescue JSON::ParserError
            false
          end,
          log_path: log_path,
          passthrough_output: false
        )
      end.not_to output.to_stdout
    end.not_to output.to_stderr

    expect(result).to be_ok
    expect(result.stdout).to include("raw stdout")
    expect(result.stderr).to include("raw stderr")
    expect(File.read(log_path)).to include("raw stdout")
    expect(File.read(log_path)).to include("raw stderr")
    expect(events).to contain_exactly(include("type" => "summary", "status" => "ok"))
  end

  it "reports PTY availability from the runtime" do
    runner = described_class.new

    expect(runner.send(:pty_available?)).to be(true).or be(false)
  end

  it "reports missing PTY support" do
    runner = described_class.new
    allow(runner).to receive(:require).with("pty").and_raise(LoadError)

    expect(runner.send(:pty_available?)).to be(false)
  end

  it "writes cached signing passwords when an interactive prompt is detected" do
    runner = described_class.new(gem_signing_password: "secret")
    input = StringIO.new

    runner.send(:write_signing_password, input, "Enter PEM pass phrase: ")

    expect(input.string).to eq("secret\n")
  end

  it "does not write cached signing passwords for informational PEM text" do
    runner = described_class.new(gem_signing_password: "secret")
    input = StringIO.new

    runner.send(:handle_interactive_prompt, input, "TIP: set SKIP_GEM_SIGNING=true to avoid PEM password prompts.\n")

    expect(input.string).to eq("")
  end

  it "does not write cached signing passwords for RubyGems MFA prompts" do
    runner = described_class.new(gem_signing_password: "secret")
    input = StringIO.new

    runner.send(:handle_interactive_prompt, input, "You have enabled multi-factor authentication. Please enter OTP code.\nCode: ")

    expect(input.string).to eq("")
  end

  it "writes shared OTP responses through the coordinator for MFA prompts" do
    otp_input = StringIO.new("123456\n")
    otp_output = StringIO.new
    coordinator = described_class::OtpCoordinator.new(input: otp_input, output: otp_output)
    runner = described_class.new(gem_signing_password: "secret", otp_coordinator: coordinator)
    child_input = StringIO.new

    runner.send(:handle_interactive_prompt, child_input, "You have enabled multi-factor authentication.\nCode: ", member_name: "alpha")

    expect(child_input.string).to eq("123456\n")
    expect(otp_output.string).to include("[alpha] RubyGems MFA requested.")
    expect(otp_output.string).to include("RubyGems MFA prompts queued: 1")
  end

  it "writes OTP responses from a configured secrets provider" do
    provider = instance_double(Kettle::Family::Secrets::Provider, rubygems_otp: "123456")
    otp_output = StringIO.new
    events = []
    coordinator = described_class::OtpCoordinator.new(
      input: StringIO.new,
      output: otp_output,
      secrets_provider: provider,
      event_handler: lambda { |member_name, event| events << [member_name, event] }
    )
    runner = described_class.new(otp_coordinator: coordinator)
    child_input = StringIO.new

    runner.send(:handle_interactive_prompt, child_input, "Code: ", member_name: "alpha")

    expect(child_input.string).to eq("123456\n")
    expect(otp_output.string).to eq("\a")
    expect(otp_output.string).not_to include("RubyGems MFA code loaded from configured secrets provider.")
    expect(events.map { |member_name, event| [member_name, event.fetch("action"), event.fetch("label")] }).to include(
      ["alpha", "mfa_requested", "RubyGems MFA"],
      ["alpha", "otp_queue", "RubyGems MFA prompts"],
      ["alpha", "prompt_request", "👀 🔒 watch for authorization prompt"],
      ["alpha", "prompt_response", "RubyGems MFA code"]
    )
  end

  it "matches MFA prompts split across PTY output chunks" do
    member = member_at("alpha")
    provider = instance_double(Kettle::Family::Secrets::Provider, rubygems_otp: "123456")
    events = []
    coordinator = described_class::OtpCoordinator.new(
      input: StringIO.new,
      output: StringIO.new,
      secrets_provider: provider,
      event_handler: lambda { |member_name, event| events << [member_name, event] }
    )
    runner = described_class.new(execute: true, otp_coordinator: coordinator)
    code = <<~RUBY
      STDOUT.write("You have enabled multi-factor authentication. Please enter a code.\\n")
      STDOUT.flush
      STDOUT.write("Co")
      STDOUT.flush
      sleep 0.05
      STDOUT.write("de:   ")
      STDOUT.flush
      exit(STDIN.gets.to_s.chomp == "123456" ? 0 : 1)
    RUBY

    result = Timeout.timeout(5) do
      runner.call(
        member: member,
        phase: "release_publish",
        command: [RbConfig.ruby, "-e", code],
        interactive: true
      )
    end

    expect(result).to be_ok
    expect(events.map { |member_name, event| [member_name, event.fetch("action")] }).to include(
      ["alpha", "prompt_request"],
      ["alpha", "prompt_response"]
    )
  end

  it "does not write an empty response when the OTP provider returns none" do
    provider = instance_double(Kettle::Family::Secrets::Provider, rubygems_otp: "")
    coordinator = described_class::OtpCoordinator.new(
      input: StringIO.new,
      output: StringIO.new,
      secrets_provider: provider
    )
    runner = described_class.new(otp_coordinator: coordinator)
    child_input = StringIO.new

    runner.send(:handle_interactive_prompt, child_input, "Code: ", member_name: "alpha")

    expect(child_input.string).to eq("")
  end

  it "falls back to manual OTP entry when an interactive secrets provider lookup fails" do
    provider = instance_double(Kettle::Family::Secrets::Provider)
    allow(provider).to receive(:rubygems_otp).and_raise(Kettle::Family::Error, "1Password RubyGems OTP lookup failed: dismissed")
    otp_input = StringIO.new("123456\n")
    allow(otp_input).to receive(:tty?).and_return(true)
    otp_output = StringIO.new
    coordinator = described_class::OtpCoordinator.new(input: otp_input, output: otp_output, secrets_provider: provider)
    runner = described_class.new(otp_coordinator: coordinator)
    child_input = StringIO.new

    runner.send(:handle_interactive_prompt, child_input, "Code: ", member_name: "alpha")

    expect(child_input.string).to eq("123456\n")
    expect(otp_output.string).to include("falling back to manual OTP entry.")
  end

  it "returns a failed interactive result when non-interactive OTP provider lookup fails" do
    member = member_at("alpha")
    provider = instance_double(Kettle::Family::Secrets::Provider)
    allow(provider).to receive(:rubygems_otp).and_raise(Kettle::Family::Error, "1Password RubyGems OTP lookup failed: dismissed")
    coordinator = described_class::OtpCoordinator.new(input: StringIO.new, output: StringIO.new, secrets_provider: provider)
    runner = described_class.new(execute: true, otp_coordinator: coordinator)
    allow(runner).to receive(:pty_available?).and_return(false)
    allow(Gem).to receive(:win_platform?).and_return(true)
    allow($stdin).to receive(:tty?).and_return(false)

    result = Timeout.timeout(5) do
      runner.call(
        member: member,
        phase: "release_publish",
        command: [RbConfig.ruby, "-e", "STDOUT.write 'Code: '; STDOUT.flush; sleep 10"],
        interactive: true
      )
    end

    expect(result).not_to be_ok
    expect(result.stderr).to include("1Password RubyGems OTP lookup failed: dismissed")
    expect(result.reason).to eq("command failed")
  end

  it "reuses one queued OTP response for concurrent requests" do
    otp_input, otp_writer = IO.pipe
    begin
      otp_output = StringIO.new
      coordinator = described_class::OtpCoordinator.new(input: otp_input, output: otp_output, queue_total: 2)
      responses = Queue.new

      first = Thread.new do # rubocop:disable ThreadSafety/NewThread -- this spec verifies concurrent OTP queueing.
        responses << coordinator.request(member_name: "alpha", chunk: "Code: ")
      end
      wait_until { otp_output.string.include?("RubyGems MFA prompts queued: 1 / 2") }

      second = Thread.new do # rubocop:disable ThreadSafety/NewThread -- this spec verifies concurrent OTP queueing.
        responses << coordinator.request(member_name: "beta", chunk: "Code: ")
      end
      wait_until { otp_output.string.include?("RubyGems MFA prompts queued: 2 / 2") }

      otp_writer.write("654321\n")
      threads = [first, second]
      threads.each(&:join)

      expect(2.times.map { responses.pop }).to eq(%w[654321 654321])
      expect(otp_output.string.scan("RubyGems MFA requested").size).to eq(1)
    ensure
      otp_writer&.close unless otp_writer&.closed?
      otp_input&.close unless otp_input&.closed?
    end
  end

  it "asks for a fresh OTP when a prompt arrives after the queued response was entered" do
    otp_input, otp_writer = IO.pipe
    begin
      otp_output = StringIO.new
      coordinator = described_class::OtpCoordinator.new(input: otp_input, output: otp_output)

      first = Thread.new do # rubocop:disable ThreadSafety/NewThread -- this spec verifies fresh OTP prompts across sequential threads.
        coordinator.request(member_name: "alpha", chunk: "Code: ")
      end
      wait_until { otp_output.string.include?("[alpha] RubyGems MFA requested.") }
      otp_writer.write("111111\n")
      first_response = first.value

      second = Thread.new do # rubocop:disable ThreadSafety/NewThread -- this spec verifies fresh OTP prompts across sequential threads.
        coordinator.request(member_name: "beta", chunk: "Code: ")
      end
      wait_until { otp_output.string.include?("[beta] RubyGems MFA requested.") }
      otp_writer.write("222222\n")

      expect(first_response).to eq("111111")
      expect(second.value).to eq("222222")
      expect(otp_output.string.scan("RubyGems MFA requested").size).to eq(2)
    ensure
      otp_writer&.close unless otp_writer&.closed?
      otp_input&.close unless otp_input&.closed?
    end
  end

  it "accepts confirmation prompts before signing password prompts" do
    runner = described_class.new(gem_signing_password: "secret")
    input = StringIO.new

    runner.send(:handle_interactive_prompt, input, "Proceed with signing enabled? This may hang waiting for a PEM password. [y/N]: ")

    expect(input.string).to eq("y\n")
  end

  it "waits for user input at confirmation prompts when accept is disabled" do
    runner = described_class.new(accept: false, gem_signing_password: "secret")
    input = StringIO.new

    runner.send(:handle_interactive_prompt, input, "Proceed with signing enabled? This may hang waiting for a PEM password. [y/N]: ")

    expect(input.string).to eq("")
  end

  it "normalizes binary command output to UTF-8" do
    runner = described_class.new
    binary = "ok \xFF".b

    normalized = runner.send(:normalize_output, binary)

    expect(normalized.encoding).to eq(Encoding::UTF_8)
    expect(normalized).to eq("ok ")
  end

  it "normalizes Windows process line endings" do
    runner = described_class.new

    expect(runner.send(:normalize_output, "first\r\nsecond\r\n")).to eq("first\nsecond\n")
  end

  it "writes OTP only once when RubyGems prints its MFA intro line and Code prompt in separate chunks" do
    provider = instance_double(Kettle::Family::Secrets::Provider, rubygems_otp: "123456")
    coordinator = described_class::OtpCoordinator.new(
      input: StringIO.new,
      output: StringIO.new,
      secrets_provider: provider
    )
    runner = described_class.new(otp_coordinator: coordinator)
    child_input = StringIO.new

    prompt_buffer = runner.send(
      :handle_interactive_prompt,
      child_input,
      "You have enabled multi-factor authentication. Please enter OTP code.\n",
      member_name: "alpha",
      prompt_buffer: +""
    )
    expect(child_input.string).to eq("")

    runner.send(
      :handle_interactive_prompt,
      child_input,
      "Code:   ",
      member_name: "alpha",
      prompt_buffer: prompt_buffer
    )
    runner.send(
      :handle_interactive_prompt,
      child_input,
      "Your OTP code is incorrect. Please check it and retry.\n",
      member_name: "alpha",
      prompt_buffer: +""
    )

    expect(child_input.string).to eq("123456\n")
    expect(provider).to have_received(:rubygems_otp).once
  end

  it "does not block interactive PTY completion when stdin forwarding is disabled for a brokered prompter" do
    member = member_at("alpha")
    runner_probe = described_class.new(execute: true)
    skip "PTY is unavailable on this Ruby engine" unless runner_probe.send(:pty_available?)

    PTY.open do |tty_master, tty_slave|
      provider = Class.new(Kettle::Family::Secrets::Provider) do
        def rubygems_otp
          raise Kettle::Family::Secrets::AuthorizationError, "timed out"
        end
      end.new
      prompter_output = StringIO.new
      prompter = Kettle::Family::Secrets::TerminalPrompter.new(input: tty_slave, output: prompter_output, remind_every: nil)
      broker = Kettle::Family::Secrets::Broker.new(provider: provider, root: @tmpdir, prompter: prompter).start
      runner = described_class.new(execute: true, forward_stdin: false, stdin_input: tty_slave)
      child_code = <<~RUBY
        require "socket"
        require "json"
        socket = UNIXSocket.new(ENV.fetch("BROKER_SOCK"))
        socket.puts(JSON.generate("operation" => "rubygems_otp"))
        response = JSON.parse(socket.gets)
        puts "PUBLISHED:" + response.fetch("value")
      RUBY
      writer = Thread.new do # rubocop:disable ThreadSafety/NewThread -- simulates the user pasting a single OTP code on the terminal.
        wait_until { prompter_output.string.include?("RubyGems MFA code:") }
        tty_master.write("123456\n")
        tty_master.flush
      end

      result = Timeout.timeout(5) do
        runner.call(
          member: member,
          phase: "release_publish",
          command: [RbConfig.ruby, "-e", child_code],
          env: {"BROKER_SOCK" => broker.path},
          interactive: true,
          passthrough_output: false
        )
      end

      expect(result).to be_ok
      expect(result.stdout).to include("PUBLISHED:123456")
    ensure
      writer&.kill
      writer&.join(1)
      broker&.close
    end
  end

  it "yields exclusive TTY stdin to the broker prompter when stdin forwarding is enabled" do
    member = member_at("alpha")
    runner_probe = described_class.new(execute: true)
    skip "PTY is unavailable on this Ruby engine" unless runner_probe.send(:pty_available?)

    PTY.open do |tty_master, tty_slave|
      provider = Class.new(Kettle::Family::Secrets::Provider) do
        def rubygems_otp
          raise Kettle::Family::Secrets::AuthorizationError, "timed out"
        end
      end.new
      prompter_output = StringIO.new
      prompter = Kettle::Family::Secrets::TerminalPrompter.new(input: tty_slave, output: prompter_output, remind_every: nil)
      broker = Kettle::Family::Secrets::Broker.new(provider: provider, root: @tmpdir, prompter: prompter).start
      runner = described_class.new(execute: true, accept: false, forward_stdin: true, stdin_input: tty_slave, stdin_gate: prompter)
      child_code = <<~RUBY
        require "socket"
        require "json"
        STDOUT.puts('{"prompt":"proceed"}')
        STDOUT.flush
        answer = STDIN.gets.to_s.chomp
        exit(2) unless answer == "yes"
        socket = UNIXSocket.new(ENV.fetch("BROKER_SOCK"))
        socket.puts(JSON.generate("operation" => "rubygems_otp"))
        response = JSON.parse(socket.gets)
        puts "PUBLISHED:" + response.fetch("value")
      RUBY
      prompt_seen = Queue.new
      writer = Thread.new do # rubocop:disable ThreadSafety/NewThread -- simulates answering a child prompt and then a broker OTP fallback prompt.
        prompt_seen.pop
        tty_master.write("yes\n")
        tty_master.flush
        wait_until { prompter_output.string.include?("RubyGems MFA code:") }
        tty_master.write("654321\n")
        tty_master.flush
      end

      result = Timeout.timeout(5) do
        runner.call(
          member: member,
          phase: "release_publish",
          command: [RbConfig.ruby, "-e", child_code],
          env: {"BROKER_SOCK" => broker.path},
          interactive: true,
          passthrough_output: false,
          stdout_line_handler: lambda do |line|
            prompt_seen << true if line.include?("proceed")
            false
          end
        )
      end

      expect(result).to be_ok
      expect(result.stdout).to include("PUBLISHED:654321")
    ensure
      writer&.kill
      writer&.join(1)
      broker&.close
    end
  end

  it "finishes interactive Open3 commands when child streams close on a TTY stdin" do
    member = member_at("alpha")
    runner_probe = described_class.new(execute: true)
    skip "PTY is unavailable on this Ruby engine" unless runner_probe.send(:pty_available?)

    PTY.open do |_tty_master, tty_slave|
      runner = described_class.new(execute: true, stdin_input: tty_slave)
      allow(runner).to receive(:pty_available?).and_return(false)

      result = Timeout.timeout(5) do
        runner.call(
          member: member,
          phase: "release_publish",
          command: [RbConfig.ruby, "-e", "puts 'done'"],
          interactive: true,
          passthrough_output: false
        )
      end

      expect(result).to be_ok
      expect(result.stdout).to eq("done\n")
    end
  end

  it "rejects unsupported command shapes" do
    member = member_at("alpha")

    expect { described_class.new.call(member: member, phase: "test", command: Object.new) }
      .to raise_error(Kettle::Family::Error, /command must be/)
  end

  def member_at(name)
    root = File.join(@tmpdir, name)
    FileUtils.mkdir_p(root)
    Kettle::Family::Member.new(name: name, root: root, gemspec_path: File.join(root, "#{name}.gemspec"), version: "1.0.0", dependencies: [])
  end

  def wait_until
    Timeout.timeout(2) do
      sleep 0.01 until yield
    end
  end
end
