# frozen_string_literal: true

require "fileutils"
require "rbconfig"

# Windows' system temp directory can be exposed through an 8.3 path alias.
# Canonicalize it so paths passed to Git Bash and child Git processes use the
# same spelling, while keeping fixtures outside the checkout's Git worktree.
if Gem.win_platform?
  require "tmpdir"
  windows_test_tmp = File.realpath(Dir.tmpdir)
  ENV["TMPDIR"] = windows_test_tmp
  ENV["TMP"] = windows_test_tmp
  ENV["TEMP"] = windows_test_tmp
end

# Config for development dependencies of this library
# i.e., not configured by this library
#
# SimpleCov & related config (must run BEFORE any other requires)
# NOTE: Gemfiles for non-coverage appraisals may not have kettle-soup-cover.
#       The rescue LoadError handles that scenario.
begin
  require "kettle-soup-cover"
  if Kettle::Soup::Cover::DO_COV
    # Requiring simplecov loads the project-local `.simplecov`.
    require "simplecov"
    require "kettle/soup/cover/config"
    SimpleCov.start
  end
rescue LoadError => error
  # check the error message and re-raise when unexpected
  raise error unless error.message.include?("kettle")
end

# External RSpec & related config
require "kettle/test/rspec"
# `kettle/test/rspec` installs harness helpers documented in spec/README.md.

# Guard: no real gem installs from specs (they race parallel workers).
require_relative "support/no_real_gem_installs"

# This library
require "kettle/family"

require_relative "support/shared_contexts/with_mocked_release_secrets"
require_relative "support/shared_contexts/with_stubbed_bundler_version_check"
require_relative "support/shared_contexts/with_stubbed_rebase_check"

module KettleFamilySpecSupport
  # A real MiseAdapter with executable resolution pinned, so command argv
  # shapes stay literal in assertions. `executable: nil` models mise-less
  # hosts (CI): trust phases skip and member commands pass through unwrapped.
  def build_mise_adapter(executable:)
    Kettle::Family::MiseAdapter.new.tap do |adapter|
      allow(adapter).to receive(:executable).and_return(executable)
    end
  end

  # A CommandRunner-shaped test double that records calls and returns ok
  # results without spawning anything — for specs asserting WHICH commands a
  # workflow issues (the runner boundary is where real spawns stop).
  def recording_template_runner
    Class.new do
      attr_reader :calls

      def initialize
        @calls = []
      end

      def call(**kwargs)
        @calls << kwargs
        member = kwargs[:member]
        Kettle::Family::CommandResult.new(
          member_name: member.name,
          phase: kwargs[:phase],
          command: kwargs[:command],
          workdir: member.root,
          status: nil,
          success: true,
          stdout: "",
          stderr: "",
          elapsed_seconds: 0.0,
          skipped: false,
          reason: nil
        )
      end
    end.new
  end

  def write_fake_ruby_executable(directory, name, source)
    name += ".cmd" if Gem.win_platform?
    command_path = File.join(directory, name)
    if Gem.win_platform?
      script_path = File.join(directory, "#{name}.rb")
      File.write(script_path, source)
      File.write(command_path, "@echo off\r\n\"#{RbConfig.ruby}\" --disable=rubyopt \"#{script_path}\" %*\r\n")
    else
      File.write(command_path, "#!/usr/bin/env ruby\n#{source}")
      FileUtils.chmod("+x", command_path)
    end
    command_path
  end

  def prepend_path(directory)
    [directory, ENV.fetch("PATH")].join(File::PATH_SEPARATOR)
  end

  def write_fake_ruby_launcher(directory, name)
    name += ".cmd" if Gem.win_platform?
    command_path = File.join(directory, name)
    if Gem.win_platform?
      File.write(command_path, "@echo off\r\n\"#{RbConfig.ruby}\" --disable=rubyopt %*\r\n")
    else
      File.write(command_path, "#!/usr/bin/env ruby\n")
      FileUtils.chmod("+x", command_path)
    end
    command_path
  end
end

SENSITIVE_ENV_KEYS = %w[
  BUNDLE_GITHUB__COM
  GEM_HOST_API_KEY
  GH_TOKEN
  GITHUB_API_TOKEN
  GITHUB_OAUTH_TOKEN
  GITHUB_TOKEN
  GITLAB_API_PRIVATE_TOKEN
  GITLAB_PRIVATE_TOKEN
  GITLAB_TOKEN
  K_CHANGELOG_GEM_NAME
  K_CHANGELOG_VERSION_FILE
  KETTLE_RELEASE_1PASSWORD_ACCOUNT
  KETTLE_RELEASE_1PASSWORD_CLI
  KETTLE_RELEASE_1PASSWORD_GEM_SIGNING_PASSPHRASE_FIELD
  KETTLE_RELEASE_1PASSWORD_GEM_SIGNING_PASSPHRASE_REFERENCE
  KETTLE_RELEASE_1PASSWORD_ITEM
  KETTLE_RELEASE_1PASSWORD_RUBYGEMS_OTP_FIELD
  KETTLE_RELEASE_1PASSWORD_RUBYGEMS_OTP_REFERENCE
  KETTLE_RELEASE_GEM_SIGNING_PASSPHRASE
  KETTLE_RELEASE_GEM_SIGNING_PASSPHRASE_SOURCE
  KETTLE_RELEASE_SECRETS_PROVIDER
  OP_CONNECT_TOKEN
  RUBYGEMS_API_KEY
  STRUCTUREDMERGE_DEV
  KETTLE_DEV_DEV
].freeze

# Specs push between throwaway repos in tmpdirs. Never let a developer's
# global git hooks (e.g. a signed-commits pre-push) run against them.
ENV["GIT_CONFIG_COUNT"] = "1"
ENV["GIT_CONFIG_KEY_0"] = "core.hooksPath"
ENV["GIT_CONFIG_VALUE_0"] = File::NULL

RSpec.configure do |config|
  # Most fixtures exercise phases unrelated to lockfile normalization; specs
  # that cover the production default opt back in explicitly.
  config.before { allow(Kettle::Family::Config).to receive(:normalize_lockfiles_by_default).and_return(false) }

  config.include KettleFamilySpecSupport
  config.include_context "with mocked release secrets"
  config.include_context "with stubbed bundler version check"
  config.include_context "with stubbed rebase check"
  config.before do
    hide_env(*SENSITIVE_ENV_KEYS)
    stub_env_hash_accessors
  end

  # The family stack spawns mise through Kettle::Family.mise_adapter. Specs
  # swap the adapter (build_mise_adapter) to control availability without the
  # real binary; this hook restores the default after every example.
  config.around do |example|
    previous_adapter = Kettle::Family.mise_adapter
    example.run
  ensure
    Kettle::Family.mise_adapter = previous_adapter
  end

  config.before(:each, :prism) do
    require "prism"
  rescue LoadError
    skip "Prism is unavailable on this Ruby engine"
  end

  # Enable flags like --only-failures and --next-failure
  config.example_status_persistence_file_path = ".rspec_status"

  # Disable RSpec exposing methods globally on `Module` and `main`
  config.disable_monkey_patching!

  config.expect_with :rspec do |c|
    c.syntax = :expect
  end
end
