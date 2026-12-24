# frozen_string_literal: true

require "command_kit"
require "command_kit/commands"
require "fileutils"
require "open3"
require "kettle/ndjson"
require "optparse"

module Kettle
  module Family
    class CLI < CommandKit::Command
      include CommandKit::Commands

      # The bump target that asks for a recommendation instead of a bump.
      BUMP_REC = "rec"
      COMMANDS = %w[version mise-trust mise-tasks sync-root clone discover plan report metadata check clean-blockers clean-installed clean-unreleased reconcile-releases reset test lint docs template gha-sha-pins bup bupb update-bundler bex install bump bump-version add-changelog release push pull sync up fix-remotes branch-lanes release-state state ci prs iss sec rf].freeze
      EVENT_COMMANDS = %w[bup bupb update-bundler up push pull sync fix-remotes test install lint docs bex check reset clean-unreleased clean-blockers clean-installed bump bump-version add-changelog mise-trust reconcile-releases].freeze
      PROGRESS_COMMANDS = (%w[release template gha-sha-pins ci] + EVENT_COMMANDS).freeze
      WORKFLOW_COMMANDS = %w[check reset test lint docs template gha-sha-pins bup bupb update-bundler bex release push pull sync up fix-remotes].freeze

      command_name "kettle-family"
      usage "[options] COMMAND [ARGS...]"
      description "Coordinate related Ruby gems as one family."

      option :root, value: {type: String, usage: "PATH"}, desc: "Workspace or family root"
      option :config, value: {type: String, usage: "PATH"}, desc: "Family config path"
      option :json, desc: "Print JSON report to stdout"
      option :report, value: {type: String, usage: "PATH"}, desc: "Write JSON report to PATH"
      option :events, desc: "Stream release-state analysis as NDJSON"

      def self.call(argv, out: $stdout, err: $stderr)
        main(argv, stdout: out, stderr: err)
      end

      # Defined as a singleton method above the `private` keyword: a `private`
      # instance modifier does not apply to `def self.` definitions.
      def self.default_only_filter(command:, only:)
        return only unless only.to_s.empty?
        return "bump" if %w[bump bump-version].include?(command)
        return "pending" if command == "release"

        only
      end

      module SharedOptions
        def self.included(base)
          base.option :root, value: {type: String, usage: "PATH"}, desc: "Workspace or family root"
          base.option :config, value: {type: String, usage: "PATH"}, desc: "Family config path"
          base.option :json, desc: "Print JSON report to stdout"
          base.option :report, value: {type: String, usage: "PATH"}, desc: "Write JSON report to PATH"
          base.option :events, desc: "Stream release-state analysis as NDJSON"
        end
      end

      module SelectionOptions
        def self.included(base)
          base.option :only, value: {type: String, usage: "MEMBERS"}, desc: "Select comma-separated members, branch targets (MEMBER@BRANCH), wave slices (wave1, wave2, ...), release-state tokens (unreleased/unrel, prepared/prep, pending/pend, bump), or CI snapshot tokens (ci:pass/ci:p, ci:run/ci:r, ci:fail/ci:f, ci:unpushed/ci:u, ci:error/ci:?, ci:none/ci:-)"
          base.option :exclude, value: {type: String, usage: "MEMBERS"}, desc: "Exclude comma-separated members, wave slices, release-state tokens, or CI snapshot tokens"
          base.option :start_at, long: "--start-at", value: {type: String, usage: "MEMBER[@BRANCH]"}, desc: "Select from member through the end of order"
          base.option :branch, value: {type: String, usage: "MEMBER:BRANCH"}, desc: "Allow MEMBER to run from BRANCH instead of an expected branch (repeatable)" do |value|
            parse_branch_override(value)
          end
        end
      end

      module ExecutionOptions
        def self.included(base)
          base.option :execute, desc: "Execute external workflow commands"
          base.option :dry_run, long: "--dry-run", desc: "Plan external workflow commands without running them" do
            options[:execute] = false
          end
        end
      end

      module CommitOptions
        def self.included(base)
          base.option :commit, desc: "Allow workflow commands that change files to commit"
          base.option :no_commit, long: "--no-commit", desc: "Skip automatic commits after mutating workflow commands" do
            options[:commit] = false
          end
          base.option :allow_dirty, long: "--allow-dirty", desc: "Reserved for compatibility; member repos manage their own commit safety"
          base.option :autostash, long: "--autostash", desc: "Allow automatic stashing of eligible lib/, spec/, and test/ changes"
          base.option :no_autostash, long: "--no-autostash", desc: "Disable automatic stashing and fail when a member worktree is dirty" do
            options[:autostash] = false
          end
        end
      end

      module ParallelOptions
        def self.included(base)
          base.option :jobs, value: {type: Integer, usage: "N"}, desc: "Parallel jobs for supported workflows"
        end
      end

      module WorkflowOptions
        def self.included(base)
          base.option :debug, desc: "Preserve debug environment for workflow commands"
          base.option :verbose, desc: "Pass verbose mode through to supported workflow commands"
          ParallelOptions.included(base)
          base.option :env, value: {type: String, usage: "KEY=VALUE"}, desc: "Override an environment variable for each member workflow command" do |value|
            parse_env_override(value, workflow_env)
          end
        end
      end

      module ReturningMain
        def main(argv = [])
          args = parse_options(argv)
          return 1 unless valid_argument_count?(args)

          run(*args)
        rescue SystemExit => error
          error.status
        rescue Error, OptionParser::ParseError => error
          stderr.puts("kettle-family: #{error.message}")
          1
        end

        private

        def valid_argument_count?(args)
          required_args = self.class.arguments.each_value.count(&:required?)
          optional_args = self.class.arguments.each_value.count(&:optional?)
          has_repeats_arg = self.class.arguments.each_value.any?(&:repeats?)
          return true if args.length >= required_args && (has_repeats_arg || args.length <= (required_args + optional_args))

          message = if args.length < required_args
            "insufficient number of arguments"
          else
            "unexpected argument(s): #{args[(required_args + optional_args)..].join(" ")}"
          end
          stderr.puts("kettle-family: #{message}")
          help_usage
          false
        end

        def on_parse_error(error)
          raise error
        end
      end

      class BaseCommand < CommandKit::Command
        prepend ReturningMain

        include SharedOptions
        include SelectionOptions

        def initialize(**kwargs)
          super
          @workflow_env = {}
          @branch_overrides = {}
        end

        private

        attr_reader :workflow_env, :branch_overrides

        def family_options(overrides = {})
          {
            root: options[:root] || Dir.pwd,
            config: options[:config],
            only: options[:only],
            exclude: options[:exclude],
            start_at: options[:start_at],
            json: truthy_option?(:json),
            events: truthy_option?(:events),
            report: options[:report],
            execute: truthy_option?(:execute),
            debug: truthy_option?(:debug),
            verbose: truthy_option?(:verbose),
            jobs: options[:jobs],
            workflow_env: workflow_env,
            changelog_section: nil,
            changelog_entry: nil,
            check: truthy_option?(:check),
            from_version: nil,
            gha_sha_pins_upgrade: "patch",
            gha_sha_pins_ttl_days: options[:ttl],
            publish: false,
            release_start_step: nil,
            release_skip_steps: nil,
            release_fast_recovery: nil,
            release_fast_recovery_members: nil,
            release_skip_ci: false,
            release_skip_changelog: false,
            release_skip_appraisals: false,
            release_local_ci: false,
            release_continue_ci_failures: false,
            release_ci_workflows: nil,
            release_ci_time_limit: nil,
            release_ci_required_workflows: nil,
            release_skip_bundle_audit: false,
            release_skip_remotes: nil,
            release_required_remotes: nil,
            release_secrets_provider: nil,
            accept: true,
            tag: false,
            push: false,
            commit: !options.key?(:commit) || options[:commit],
            allow_dirty: truthy_option?(:allow_dirty),
            autostash: !options.key?(:autostash) || options[:autostash],
            template_cleanup: true,
            target_version: nil,
            reset_target: nil,
            bup_args: [],
            bex_args: [],
            branch_overrides: branch_overrides
          }.merge(overrides)
        end

        def run_family(command, overrides = {})
          effective = family_options(overrides)
          # Thread the *effective* --only (including the command's default
          # release-state token) downstream so per-branch logic sees the same
          # selection the member selector used, while keeping raw_only so
          # default-exclusion checks know whether the user passed --only.
          effective[:raw_only] = effective[:only]
          effective[:only] = Kettle::Family::CLI.default_only_filter(command: command, only: effective[:only])
          Kettle::Family::CLI.new(stdout: stdout, stderr: stderr).run_command(command, effective)
        end

        def truthy_option?(name)
          options.key?(name) && !!options[name]
        end

        def parse_branch_override(value)
          member, branch = value.split(":", 2)
          raise OptionParser::InvalidArgument, "--branch requires MEMBER:BRANCH" if member.to_s.empty? || branch.to_s.empty?

          branch_overrides[member] = branch
        end

        def parse_env_override(value, env)
          key, env_value = value.split("=", 2)
          raise OptionParser::InvalidArgument, "--env requires KEY=VALUE" if key.to_s.empty? || env_value.nil?
          raise OptionParser::InvalidArgument, "invalid environment variable name #{key.inspect}" unless key.match?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)

          env[key] = env_value
        end

        def parse_gha_sha_pins_upgrade(value)
          normalized = value.to_s.downcase
          return normalized if %w[major minor patch].include?(normalized)

          raise OptionParser::InvalidArgument, "--upgrade must be one of: major, minor, patch"
        end

        def unexpected_arguments!(args)
          raise OptionParser::InvalidArgument, "unexpected argument(s): #{args.join(" ")}" unless args.empty?
        end
      end

      class Discover < BaseCommand
        command_name "discover"
        usage "[options]"
        description "Discover family members and print selected order."

        def run(*args)
          unexpected_arguments!(args)
          run_family("discover")
        end
      end

      class Version < CommandKit::Command
        command_name "version"
        usage ""
        description "Print the kettle-family version."

        def run(*args)
          raise OptionParser::InvalidArgument, "unexpected argument(s): #{args.join(" ")}" unless args.empty?

          stdout.puts(Kettle::Family::Version::VERSION)
          0
        end
      end

      class MiseTrust < BaseCommand
        command_name "mise-trust"
        usage "[options]"
        description "Trust mise config at the family root and selected member roots."

        def run(*args)
          unexpected_arguments!(args)
          run_family("mise-trust", execute: true)
        end
      end

      class SyncRoot < BaseCommand
        command_name "sync-root"
        usage "[options]"
        description "Sync canonical family-root tooling from the org GitHub config repo to the family root."

        option :check, long: "--check", desc: "Report drift without writing; exit 1 on drift"

        def run(*args)
          unexpected_arguments!(args)
          root = File.expand_path(options[:root] || Dir.pwd)
          sync = Kettle::Family::RootSync.new(root: root)
          results = sync.run(check: truthy_option?(:check))
          drift = 0
          results.each do |status, rel|
            case status
            when :ok then stdout.puts("ok:    #{rel}")
            when :synced then stdout.puts("synced: #{rel}")
            when :drift
              drift += 1
              stdout.puts("DRIFT: #{rel}")
            end
          end
          # Staleness is generation-level drift: the canonical task file
          # predates this kettle-family. sync-root only reports it — the
          # refresh is `mise-tasks`, which regenerates from the current gem
          # and commits the .github copy.
          stale = sync.stale_managed_tasks
          unless stale.empty?
            stdout.puts("STALE: #{Kettle::Family::MiseTasks::DEFAULT_TASK_FILE_NAME} " \
              "is missing managed tasks (#{stale.join(", ")}); " \
              "run `kettle-family mise-tasks` to refresh the .github copy")
          end
          return 1 if drift.positive?
          return 1 if truthy_option?(:check) && !stale.empty?

          0
        end
      end

      class MiseTasks < BaseCommand
        command_name "mise-tasks"
        usage "[options]"
        description "Refresh managed family tasks and migrate standard root definitions; ensure the task-file include."

        option :task_file, long: "--task-file", value: {type: String, usage: "PATH"},
          desc: "Managed TOML task file name, relative to the root (default: mise-family.tasks.toml)"
        option :clean, long: "--clean", desc: "Remove task definitions from the root mise.toml that duplicate the managed file (opt-in; default warns only)"

        DEFAULT_TASK_FILE = "mise-family.tasks.toml"

        private def commit_config_project_tooling(root, task_file_name)
          Kettle::Family::RootSync.new(root: root).run
          config_root = Kettle::Family::ConfigProject.root(root)
          before_head = git_head_sha(config_root)
          argv = Kettle::Family::ConfigProject.commit_argv(
            paths: ["mise.toml", task_file_name].uniq,
            message: "🔧 Refresh managed family mise tasks"
          )
          output, status = Open3.capture2e(*argv, chdir: config_root)
          if status.success?
            if git_head_sha(config_root) == before_head
              stdout.puts("root tooling in .github already up to date")
            else
              stdout.puts("committed root tooling in .github")
            end
          else
            stderr.puts("kettle-family: could not commit root tooling in .github: #{output.strip}")
          end
        end

        private def git_head_sha(dir)
          sha, status = Open3.capture2("git", "rev-parse", "--verify", "HEAD", chdir: dir, err: File::NULL)
          status.success? ? sha.strip : nil
        end

        def run(*args)
          unexpected_arguments!(args)
          require "fileutils"
          root = File.expand_path(options[:root] || Dir.pwd)
          task_file_name = options[:task_file] || DEFAULT_TASK_FILE
          # Sibling-repo families track root tooling in the .github config
          # project; the root copies are RootSync output, so edit the tracked
          # copies and sync (and commit) them afterwards.
          config_project = Kettle::Family::ConfigProject.present?(root)
          tooling_root = config_project ? Kettle::Family::ConfigProject.root(root) : root
          root_mise = File.join(tooling_root, "mise.toml")
          task_file_path = File.join(tooling_root, task_file_name)

          unless File.file?(root_mise)
            stderr.puts("kettle-family: no mise.toml at #{root_mise}")
            return 1
          end

          Kettle::Family::Config.migrate!(root: root)
          if Kettle::Family::Config.existing_config_path_for(root)
            Kettle::Family::MiseTasks.materialize_managed_suite(
              context: {project_root: root}, task_file_name: task_file_name
            )
            stdout.puts("refreshed managed family tasks and migrated standard root definitions")
          end

          unless File.file?(task_file_path)
            baseline = File.join(__dir__, "templates", "mise-family.tasks.toml")
            FileUtils.cp(baseline, task_file_path)
            stdout.puts("created #{task_file_name} from the kettle-family baseline")
          end

          root_content = File.read(root_mise)
          task_file_content = File.file?(task_file_path) ? File.read(task_file_path) : nil

          result = if options[:clean]
            Kettle::Family::MiseTasks.clean_redefinitions(
              root_content: root_content,
              task_file_content: task_file_content,
              task_file_name: task_file_name
            )
          else
            Kettle::Family::MiseTasks.ensure_include(
              root_content: root_content,
              task_file_name: task_file_name,
              task_file_content: task_file_content
            )
          end

          if result.changed
            File.write(root_mise, result.content)
            stdout.puts("updated mise.toml")
          else
            stdout.puts("mise.toml already up to date")
          end
          commit_config_project_tooling(root, task_file_name) if config_project

          if result.redefinitions.empty?
            stdout.puts("no task redefinitions")
          else
            result.redefinitions.each do |name|
              winner = options[:clean] ? "managed task file" : "root mise.toml (redefinition allowed; use --clean to restore the managed definition)"
              stderr.puts("kettle-family: task #{name.inspect} is defined in both mise.toml and #{task_file_name}; #{winner} wins")
            end
            return 1 if options[:clean] && !result.redefinitions.empty?
          end

          # Register the managed file in the destination's kettle-jem config
          # when the project is kettle-jem-templated, and ensure kettle-family
          # itself is listed under `plugins:` so templating runs load it and
          # materialize the managed task suite automatically.
          %w[.structuredmerge/kettle-jem.yml .kettle-jem.yml].each do |config_relative|
            config_path = File.join(root, config_relative)
            next unless File.file?(config_path)

            registration = Kettle::Family::MiseTasks.register_in_jem_config(
              config_content: File.read(config_path),
              task_file_name: task_file_name
            )
            if registration.changed
              File.write(config_path, registration.content)
              stdout.puts("registered #{task_file_name} in #{config_relative}")
            else
              stdout.puts("#{task_file_name} already registered in #{config_relative}")
            end

            plugin_registration = Kettle::Family::MiseTasks.register_plugin_in_jem_config(
              config_content: File.read(config_path)
            )
            if plugin_registration.changed
              File.write(config_path, plugin_registration.content)
              stdout.puts("registered kettle-family plugin in #{config_relative}")
            else
              stdout.puts("kettle-family plugin already registered in #{config_relative}")
            end
            break
          end

          0
        end
      end

      class Plan < Discover
        command_name "plan"
        description "Alias for discover while execution workflows are built."

        def run(*args)
          unexpected_arguments!(args)
          run_family("plan")
        end
      end

      class ReportCommand < Discover
        command_name "report"
        description "Print family discovery and configuration report."

        def run(*args)
          unexpected_arguments!(args)
          run_family("report")
        end
      end

      class Metadata < BaseCommand
        command_name "metadata"
        usage "[options]"
        description "Print version, Ruby floor, license, and author metadata."

        def run(*args)
          unexpected_arguments!(args)
          run_family("metadata")
        end
      end

      class BranchLanes < BaseCommand
        command_name "branch-lanes"
        usage "[options]"
        description "Audit configured branch lanes."

        def run(*args)
          unexpected_arguments!(args)
          run_family("branch-lanes")
        end
      end

      class ReleaseState < BaseCommand
        include ParallelOptions

        command_name "release-state"
        usage "[options]"
        description "Report changelog release state for family members."

        option :no_ci, long: "--no-ci", desc: "Skip GitHub Actions CI status snapshot" do
          options[:no_ci] = true
        end
        option :no_prs, long: "--no-prs", desc: "Skip the open pull request count column" do
          options[:no_prs] = true
        end
        option :no_iss, long: "--no-iss", desc: "Skip the open issue count column" do
          options[:no_iss] = true
        end
        option :no_sec, long: "--no-sec", desc: "Skip the open Dependabot alert count column" do
          options[:no_sec] = true
        end
        option :no_rf, long: "--no-rf", desc: "Skip the open Ruby Users Forum topic count column" do
          options[:no_rf] = true
        end

        def run(*args)
          unexpected_arguments!(args)
          run_family(
            "release-state",
            no_ci: truthy_option?(:no_ci),
            no_prs: truthy_option?(:no_prs),
            no_iss: truthy_option?(:no_iss),
            no_sec: truthy_option?(:no_sec),
            no_rf: truthy_option?(:no_rf)
          )
        end
      end

      class State < ReleaseState
        command_name "state"
        description "Alias for release-state."
      end

      class Ci < BaseCommand
        include ParallelOptions

        command_name "ci"
        usage "[options]"
        description "Monitor GitHub Actions CI for the current branch across family members."

        option :once, desc: "Print a single CI snapshot without waiting for in-progress runs"
        option :all, desc: "Include slow and non-Linux platform workflows"
        option :interval, value: {type: Float, usage: "SECONDS"}, desc: "Polling interval in seconds (default: #{CiMonitor::DEFAULT_INTERVAL})" do |value|
          raise OptionParser::InvalidArgument, "--interval must be non-negative" if value.negative?

          options[:ci_interval] = value
        end
        option :timeout, value: {type: Float, usage: "SECONDS"}, desc: "Maximum wait time in seconds (default: #{CiMonitor::DEFAULT_TIMEOUT})" do |value|
          raise OptionParser::InvalidArgument, "--timeout must be non-negative" if value.negative?

          options[:ci_timeout] = value
        end

        def run(*args)
          unexpected_arguments!(args)
          run_family(
            "ci",
            ci_once: truthy_option?(:once),
            ci_all: truthy_option?(:all),
            ci_interval: options[:ci_interval] || CiMonitor::DEFAULT_INTERVAL,
            ci_timeout: options[:ci_timeout] || CiMonitor::DEFAULT_TIMEOUT
          )
        end
      end

      # Lists open GitHub activity (pull requests, issues, Dependabot alerts) for
      # the family's repositories. Subclasses name the kind.
      class RepoActivityCommand < BaseCommand
        include ParallelOptions

        option :drafts, desc: "Include draft pull requests"
        option :bots, desc: "Include items authored by bots (Dependabot, Renovate, ...); hidden by default"

        def run(*args)
          unexpected_arguments!(args)
          run_family(self.class.command_name, activity_drafts: truthy_option?(:drafts), activity_bots: truthy_option?(:bots))
        end
      end

      class Prs < RepoActivityCommand
        command_name "prs"
        usage "[options]"
        description "List open pull requests (drafts excluded unless --drafts) for each family repository."
      end

      class Issues < RepoActivityCommand
        command_name "iss"
        usage "[options]"
        description "List open issues for each family repository."
      end

      class Sec < RepoActivityCommand
        command_name "sec"
        usage "[options]"
        description "List open Dependabot security alerts for each family repository."
      end

      # Lists open Ruby Users Forum topics for the tags the family's projects
      # link to (project tag, else family tag).
      class Rf < BaseCommand
        command_name "rf"
        usage "[options]"
        description "List open Ruby Users Forum topics for each project's forum tag."

        def run(*args)
          unexpected_arguments!(args)
          run_family("rf")
        end
      end

      class WorkflowCommand < BaseCommand
        include ExecutionOptions
        include WorkflowOptions
        include CommitOptions

        def run(*args)
          unexpected_arguments!(args)
          run_family(self.class.command_name)
        end
      end

      class Check < WorkflowCommand
        command_name "check"
        usage "[options]"
        description "Run internal read-only readiness checks."
      end

      class CleanUnreleased < WorkflowCommand
        command_name "clean-unreleased"
        usage "[options]"
        description "Uninstall locally installed family gem versions newer than the latest released version."
      end

      class CleanBlockers < WorkflowCommand
        command_name "clean-blockers"
        usage "[options]"
        description "Uninstall locally installed gems, from any family, whose unreleased versions are pinned by members' lockfiles."
      end

      class CleanInstalled < WorkflowCommand
        command_name "clean-installed"
        usage "[options]"
        description "Uninstall the exact gem versions install installs: each member's current source version, when unreleased, including cached .gem files."
      end

      class ReconcileReleases < BaseCommand
        include ExecutionOptions

        command_name "reconcile-releases"
        usage "[options]"
        description "Check RubyGems releases for missing GitHub Releases; --execute creates only verified backfills."

        def run(*args)
          unexpected_arguments!(args)
          run_family("reconcile-releases")
        end
      end

      class Reset < WorkflowCommand
        command_name "reset"
        usage "[options] TARGET"
        description "Reset a managed family artifact. Initially supports Gemfile.lock."
        argument :target, required: true, usage: "TARGET", desc: "Artifact to reset"

        def run(target = nil)
          raise Error, "reset requires TARGET" if target.to_s.empty?

          run_family("reset", reset_target: target)
        end
      end

      class Test < WorkflowCommand
        command_name "test"
        usage "[options]"
        description "Plan or execute configured test command per member."
      end

      class Lint < WorkflowCommand
        command_name "lint"
        usage "[options]"
        description "Plan or execute configured lint command per member."
      end

      class Docs < WorkflowCommand
        command_name "docs"
        usage "[options]"
        description "Plan or execute configured docs command per member."
      end

      class Template < WorkflowCommand
        command_name "template"
        usage "[options]"
        description "Plan or execute kettle-jem templating per member."

        option :no_cleanup, long: "--no-cleanup", desc: "Preserve failed template output and autostashes for debugging" do
          options[:template_cleanup] = false
        end

        def run(*args)
          unexpected_arguments!(args)
          run_family("template", template_cleanup: options.fetch(:template_cleanup, true))
        end
      end

      class GhaShaPins < WorkflowCommand
        command_name "gha-sha-pins"
        usage "[options]"
        description "Plan or execute kettle-gha-pins per member."

        option :check, desc: "Check whether SHA pins would need edits"
        option :upgrade, value: {type: String, usage: "LEVEL"}, desc: "SHA pin upgrade strategy: major, minor, patch" do |value|
          options[:upgrade] = parse_gha_sha_pins_upgrade(value)
        end
        option :ttl, value: {type: Float, usage: "DAYS"}, desc: "Cache TTL for action metadata review (default: 1 day)" do |value|
          raise OptionParser::InvalidArgument, "--ttl must be non-negative" if value.negative?

          options[:ttl] = value
        end

        def run(*args)
          unexpected_arguments!(args)
          run_family("gha-sha-pins", gha_sha_pins_upgrade: options[:upgrade] || "patch", gha_sha_pins_ttl_days: options[:ttl])
        end
      end

      class Bup < WorkflowCommand
        command_name "bup"
        usage "[options] [GEM]"
        description "Plan or execute bundle update --all, or bundle update GEM."
        argument :gems, required: false, repeats: true, usage: "GEM", desc: "Gem name(s) to update"

        def run(*bup_args)
          run_family("bup", bup_args: bup_args)
        end
      end

      class Bupb < WorkflowCommand
        command_name "bupb"
        usage "[options]"
        description "Plan or execute bundle update --bundler."
      end

      class UpdateBundler < WorkflowCommand
        command_name "update-bundler"
        usage "[options]"
        description "Install the latest stable Bundler, then update family lockfiles."

        def run(*args)
          unexpected_arguments!(args)
          install_latest_stable_bundler if truthy_option?(:execute)
          run_family("update-bundler")
        end

        private

        def install_latest_stable_bundler
          # Lazy: BundlerVersionCheck owns the eager-load policy for
          # kettle/dev/bundler_pinning and is autoloaded, so this code path
          # must not assume the constant is already defined (#125).
          require "kettle/dev/bundler_pinning"
          Kettle::Dev::BundlerPinning.install_stable
        rescue => error
          raise Error, "could not install latest stable Bundler from RubyGems: #{error.message}"
        end
      end

      class Bex < WorkflowCommand
        command_name "bex"
        usage "[options] -- COMMAND [ARGS...]"
        description "Plan or execute bundle exec COMMAND per member."
        argument :command, required: false, repeats: true, usage: "COMMAND [ARGS...]", desc: "Command and arguments to run through bundle exec"

        def run(*bex_args)
          raise Error, "bex requires COMMAND [ARGS]" if bex_args.empty?

          run_family("bex", bex_args: bex_args)
        end
      end

      class Install < BaseCommand
        include ExecutionOptions

        command_name "install"
        usage "[options]"
        description "Build and install selected local family gems."

        option :jobs, value: {type: Integer, usage: "N"}, desc: "Parallel jobs for executed installs"

        def run(*args)
          unexpected_arguments!(args)
          run_family("install")
        end
      end

      class Bump < BaseCommand
        include ExecutionOptions
        include CommitOptions

        command_name "bump"
        usage "[options] VERSION|major|minor|patch|pre|rec"
        description "Check, plan, or execute family version alignment. `rec` recommends the level from what changed since the last release."
        argument :target_version, required: false, usage: "VERSION|major|minor|patch|pre|rec", desc: "Version or bump target, or rec to recommend one"

        option :check, desc: "Check whether version bumps would need edits"
        option :from, value: {type: String, usage: "VERSION"}, desc: "Require selected members to currently match VERSION"
        option :force, desc: "Allow bumping a mid-prep member whose version already leads its latest release"
        option :strategy, value: {type: String, usage: "NAME"}, desc: "With rec: how changes map to a level (#{BumpRec::STRATEGIES.keys.join(", ")}); overrides bump.rec.strategy in the family config"

        def run(target_version = nil)
          raise Error, "#{workflow_command_name} requires VERSION, major, minor, patch, pre, or rec" unless target_version
          raise Error, "--strategy goes with rec" if options[:strategy] && target_version != BUMP_REC

          run_family(workflow_command_name, target_version: target_version, from_version: options[:from], force: options[:force], bump_strategy: options[:strategy])
        end

        private

        def workflow_command_name
          "bump"
        end
      end

      class BumpVersion < Bump
        command_name "bump-version"
        description "Deprecated alias for bump."

        def run(target_version = nil)
          stderr.puts("kettle-family: bump-version is deprecated; use bump instead.")
          super
        end

        private

        def workflow_command_name
          "bump-version"
        end
      end

      class AddChangelog < BaseCommand
        include ExecutionOptions

        command_name "add-changelog"
        usage "[options]"
        description "Add an entry to an existing Unreleased changelog section."

        option :section, value: {type: String, usage: "NAME"}, desc: "Changelog section"
        option :entry, value: {type: String, usage: "TEXT"}, desc: "Changelog entry"

        def run(*args)
          unexpected_arguments!(args)
          run_family("add-changelog", changelog_section: options[:section], changelog_entry: options[:entry])
        end
      end

      class Release < BaseCommand
        include ExecutionOptions
        include WorkflowOptions
        include CommitOptions

        command_name "release"
        usage "[options]"
        description "Plan or execute release build/publish phases."

        option :publish, desc: "Use publish release command instead of build command"
        option :build_only, long: "--build-only", desc: "Use build release command" do
          options[:publish] = false
        end
        option :start_step, long: "--start-step", value: {type: Integer, usage: "N"}, desc: "Resume the same release commit at kettle-release step N; use only after that step's prerequisites passed"
        option :skip_steps, long: "--skip-steps", value: {type: String, usage: "LIST"}, desc: "Skip comma-separated kettle-release steps for the same release commit"
        option :fast_recovery, long: "--fast-recovery", value: {type: String, usage: "MODE"}, desc: "Recover selected same-commit CI failures with retry-ci or skip-ci"
        option :fast_recovery_members, long: "--fast-recovery-members", value: {type: String, usage: "MEMBERS"}, desc: "Limit fast recovery to selected comma-separated members; defaults to all selected members"
        option :skip_ci, long: "--skip-ci", desc: "Run every selected member from step 0 while skipping only remote CI monitoring; requires --publish"
        option :skip_changelog, long: "--skip-changelog", desc: "Run release checks and child releases while skipping kettle-changelog"
        option :skip_appraisals, long: "--skip-appraisals", desc: "Skip appraisal generation while retaining documentation generation"
        option :local_ci, long: "--local-ci", desc: "Pass --local-ci through to kettle-release commands"
        option :continue_ci_failures, long: "--continue-ci-failures", desc: "Set K_RELEASE_CI_CONTINUE=true for release commands"
        option :ci_workflows, long: "--ci-workflows", value: {type: String, usage: "LIST"}, desc: "Pass a comma-separated CI workflow monitor subset through to kettle-release commands"
        option :ci_time_limit, long: "--ci-time-limit", value: {type: Integer, usage: "SECONDS"}, desc: "Soft CI wait limit (seconds) for CI-gated releases; proceeds if required tests passed and nothing failed"
        option :ci_required_workflows, long: "--ci-required-workflows", value: {type: String, usage: "LIST"}, desc: "Comma-separated test workflows required to pass before --ci-time-limit can bypass remaining workflows"
        option :skip_bundle_audit, long: "--skip-bundle-audit", desc: "Skip bundle:audit/update during release rake checks"
        option :skip_remotes, long: "--skip-remotes", value: {type: String, usage: "LIST"}, desc: "Pass a comma-separated git remote skip list through to kettle-release commands"
        option :required_remotes, long: "--required-remotes", value: {type: String, usage: "LIST"}, desc: "Pass a comma-separated required git remote list through to kettle-release commands"
        option :secrets_provider, long: "--secrets-provider", value: {type: String, usage: "NAME"}, desc: "Release secrets provider: interactive, 1password, bitwarden (bw, vaultwarden), rbw, command"
        option :no_auto_floors, long: "--no-auto-floors", desc: "Do not raise family dependency floors between member releases" do
          options[:no_auto_floors] = true
        end
        option :validate_ci_bundles, long: "--validate-ci-bundles", desc: "Validate temporary CI/Appraisal bundle locks after dependency-floor refreshes"
        option :accept, desc: "Answer yes to confirmation prompts in interactive commands"
        option :no_accept, long: "--no-accept", desc: "Wait for user input at confirmation prompts" do
          options[:accept] = false
        end
        option :tag, desc: "Add release tag phase"
        option :push, desc: "Add release push phase"

        def run(*args)
          unexpected_arguments!(args)
          run_family(
            "release",
            publish: truthy_option?(:publish),
            release_start_step: options[:start_step],
            release_skip_steps: options[:skip_steps],
            release_fast_recovery: options[:fast_recovery],
            release_fast_recovery_members: options[:fast_recovery_members],
            release_skip_ci: truthy_option?(:skip_ci),
            release_skip_changelog: truthy_option?(:skip_changelog),
            release_skip_appraisals: truthy_option?(:skip_appraisals),
            release_local_ci: truthy_option?(:local_ci),
            release_continue_ci_failures: truthy_option?(:continue_ci_failures),
            release_ci_workflows: options[:ci_workflows],
            release_ci_time_limit: options[:ci_time_limit],
            release_ci_required_workflows: options[:ci_required_workflows],
            release_skip_bundle_audit: truthy_option?(:skip_bundle_audit),
            release_skip_remotes: options[:skip_remotes],
            release_required_remotes: options[:required_remotes],
            release_secrets_provider: options[:secrets_provider],
            release_auto_dependency_floors: !truthy_option?(:no_auto_floors),
            release_validate_ci_bundles: truthy_option?(:validate_ci_bundles),
            accept: !options.key?(:accept) || options[:accept],
            tag: truthy_option?(:tag),
            push: truthy_option?(:push)
          )
        end
      end

      class Push < WorkflowCommand
        command_name "push"
        usage "[options]"
        description "Plan or execute git push per member."
      end

      class Pull < WorkflowCommand
        command_name "pull"
        usage "[options]"
        description "Plan or execute git pull --rebase per member."
      end

      class Sync < WorkflowCommand
        command_name "sync"
        usage "[options]"
        description "Plan or execute default-branch fetch/rebase and branch rebase per member."
      end

      class Up < WorkflowCommand
        command_name "up"
        usage "[options]"
        description "Plan or execute git pull --rebase then git push per member."
      end

      class FixRemotes < WorkflowCommand
        command_name "fix-remotes"
        usage "[options]"
        description "Plan or execute git remote URL updates for permanently redirected repositories."
      end

      class Clone < BaseCommand
        include ExecutionOptions
        include ParallelOptions

        command_name "clone"
        usage "[options]"
        description "Clone missing repositories for a family and register new RubyGem members."

        option :dir, value: {type: String, usage: "PATH"}, desc: "Target family root directory (created on --execute)"
        option :org, value: {type: String, usage: "ORG"}, desc: "GitHub organization or owner to clone from"
        option :from_org, long: "--from-org", desc: "Discover repositories from the GitHub org instead of family.yml"
        option :protocol, value: {type: String, usage: "ssh|https"}, desc: "Clone URL protocol (default: matches .github remote or ssh)"
        option :include_forks, long: "--include-forks", desc: "Auto-include forked RubyGem repositories during org discovery"
        option :interactive, desc: "Prompt on ambiguous forks and non-gem repositories"
        option :only, value: {type: String, usage: "REPOS"}, desc: "Comma-separated repository names to include"
        option :exclude, value: {type: String, usage: "REPOS"}, desc: "Comma-separated repository names to exclude"

        def run(*args)
          unexpected_arguments!(args)
          result = Cloner.new(
            cwd: Dir.pwd,
            dir: options[:dir],
            root: options[:root],
            config_path: options[:config],
            org: options[:org],
            from_org: truthy_option?(:from_org),
            protocol: options[:protocol],
            include_forks: truthy_option?(:include_forks),
            interactive: truthy_option?(:interactive),
            execute: truthy_option?(:execute),
            only: options[:only],
            exclude: options[:exclude],
            jobs: options[:jobs],
            input: stdin,
            output: stdout
          ).run

          if truthy_option?(:json)
            stdout.puts(JSON.pretty_generate(clone_report_hash(result)))
          else
            render_clone_result(result)
          end
          result.ok? ? 0 : 1
        end

        private

        def clone_report_hash(result)
          {
            "command" => "clone",
            "mode" => result.mode,
            "target_dir" => result.target_dir,
            "target_exists" => result.target_exists,
            "org" => result.org,
            "protocol" => result.protocol,
            "entries" => result.entries.map { |entry| entry.to_h.transform_keys(&:to_s) },
            "skipped" => result.skipped.map { |entry| entry.to_h.transform_keys(&:to_s) },
            "ambiguous" => result.ambiguous.map { |entry| entry.to_h.transform_keys(&:to_s) },
            "config_update" => result.config_update&.to_h&.slice(:changed, :added_roots, :added_excludes)&.transform_keys(&:to_s)
          }
        end

        def render_clone_result(result)
          dir_note = if result.target_exists
            "exists"
          elsif truthy_option?(:execute)
            "created"
          else
            "will create"
          end
          stdout.puts("target: #{result.target_dir} (#{dir_note})")
          stdout.puts("org: #{result.org} (mode: #{result.mode}, protocol: #{result.protocol})") if result.org

          result.entries.each do |entry|
            detail = entry.reason ? " (#{entry.reason})" : ""
            stdout.puts("  #{entry.status} #{entry.name}#{detail}")
          end

          result.skipped.each do |entry|
            stdout.puts("  #{entry.status} #{entry.name} (#{entry.reason})")
          end

          unless result.ambiguous.empty?
            stdout.puts("ambiguous (pass --interactive to choose):")
            result.ambiguous.each do |entry|
              stdout.puts("  ? #{entry.name} (#{entry.reason})")
            end
          end

          update = result.config_update
          if update&.changed
            stdout.puts("updated family.yml: added roots=#{update.added_roots.join(", ")}") unless update.added_roots.empty?
            stdout.puts("updated family.yml: added excludes=#{update.added_excludes.join(", ")}") unless update.added_excludes.empty?
          end
        end
      end

      command Discover
      command Version
      command MiseTrust
      command MiseTasks
      command Clone
      command Plan
      command "report", ReportCommand
      command Metadata
      command Check
      command CleanBlockers
      command CleanInstalled
      command CleanUnreleased
      command ReconcileReleases
      command Reset
      command Test
      command Lint
      command Docs
      command Template
      command GhaShaPins
      command Bup
      command Bupb
      command UpdateBundler
      command Bex
      command Install
      command Bump
      command BumpVersion
      command AddChangelog
      command Release
      command Push
      command Pull
      command Sync
      command "sync-root", SyncRoot
      command Up
      command FixRemotes
      command BranchLanes
      command ReleaseState
      command State
      command Ci
      command Prs
      command Issues
      command Sec
      command Rf

      prepend ReturningMain

      # Commands that manage the root tooling sync itself, or need no family
      # root at all, skip the pre-flight.
      SYNC_PREFLIGHT_EXEMPT_COMMANDS = %w[sync-root version help].freeze

      def run(command = nil, *argv)
        preflight_root_sync(command, argv) if command
        return invoke(command, *argv) if command

        help
        0
      end

      def on_unknown_command(name, _argv = [])
        stderr.puts("kettle-family: unknown command #{name.inspect}")
        1
      end

      def run_command(command, options)
        report = build_report(command, options)
        write_report(report, options)
        if options[:events]
          Kettle::Ndjson.emit_summary_event(
            Kettle::Ndjson.event_stream(stdout, types: "summary"),
            report: report.to_h
          )
        else
          stdout.puts(options[:json] ? report.to_json : report.to_text(color: color_output?))
        end
        report.success? ? 0 : 1
      rescue Error, OptionParser::ParseError => error
        stderr.puts("kettle-family: #{error.message}")
        1
      end

      private

      # Pre-flight: the org .github checkout at <root>/.github is the canonical
      # home of family root tooling. Heal any drifted root copies before the
      # command runs so drift never accumulates. RootSync no-ops unless
      # <root>/.github is an actual org checkout, so member dirs, monorepo
      # roots, and external users are untouched.
      def preflight_root_sync(command, argv)
        return if SYNC_PREFLIGHT_EXEMPT_COMMANDS.include?(command.to_s)

        root = File.expand_path(preflight_root(argv))
        sync = Kettle::Family::RootSync.new(root: root)
        drifted = sync.run(check: true).select { |result| result.first == :drift }.map(&:last)
        unless drifted.empty?
          sync.run
          stderr.puts("kettle-family: sync-root pre-flight healed drifted root tooling: #{drifted.join(", ")}")
          trust_healed_mise(root) if drifted.include?("mise.toml")
        end

        # Generation-level drift (canonical task file predates this gem) is
        # not healable here — regeneration is version-sensitive and commits
        # to the org repo — so surface it and point at the refresh path.
        stale = sync.stale_managed_tasks
        return if stale.empty?

        stderr.puts("kettle-family: .github/#{Kettle::Family::MiseTasks::DEFAULT_TASK_FILE_NAME} " \
          "is stale (missing managed tasks: #{stale.join(", ")}); " \
          "run `kettle-family mise-tasks` to refresh")
      end

      def preflight_root(argv)
        if (idx = argv.index("--root")) && argv[idx + 1]
          argv[idx + 1]
        elsif (inline = argv.find { |arg| arg.to_s.start_with?("--root=") })
          inline.split("=", 2).last
        else
          options[:root] || Dir.pwd
        end
      end

      def trust_healed_mise(root)
        trust_argv = Kettle::Family.mise_adapter.trust_argv(root)
        system(*trust_argv, out: File::NULL, err: File::NULL) if trust_argv
      end

      def color_output?
        return false if ENV.key?("NO_COLOR") && !ENV["NO_COLOR"].to_s.empty?
        return true if ENV["CLICOLOR_FORCE"] == "1"

        stdout.respond_to?(:tty?) && stdout.tty?
      end

      def emit_command_result_events(event_tape, command, results)
        return unless event_tape

        results.each do |result|
          event_tape.call(
            "type" => "command_step",
            "command" => command,
            "name" => result.phase,
            "member" => result.member_name,
            "branch" => result.branch,
            "phase" => result.phase,
            "status" => command_result_event_status(result),
            "status_code" => result.status,
            "elapsed_seconds" => result.elapsed_seconds,
            "reason" => result.reason,
            "result" => result.to_h
          )
        end
      end

      def command_result_event_status(result)
        return "skipped" if result.skipped
        return "ok" if result.ok?

        "failed"
      end

      def build_report(command, options)
        planning_started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        planning_progress(command, options, "planning started")
        config = Config.load(root: options[:root], path: options[:config])
        start_at = parse_start_at(options[:start_at])
        Selection.validate_positional_start_at!(command, start_at.member, branch: start_at.branch)
        raw_only = options.key?(:raw_only) ? options[:raw_only] : options[:only]
        effective_only = default_only_filter(command: command, only: options[:only])
        effective_exclude, implicit_ci_exclude = default_exclude_filter(
          command: command,
          only: raw_only,
          exclude: options[:exclude],
          options: options
        )
        if options[:no_ci] && (Selection.ci_selectors?(effective_only) || Selection.ci_selectors?(effective_exclude))
          raise Error, "--no-ci cannot be combined with ci:* selection tokens"
        end
        discovery = Discovery.new(
          config: config,
          # Release reconciliation needs the complete family graph: a
          # dependency that published in an earlier invocation is not part of
          # a subsequent --only pend selection.
          release_dependency_member_names: (command == "release") ? nil : direct_member_only_names(effective_only)
        )
        members = discovery.members
        planning_progress(command, options, "discovered #{members.size} members in #{format("%.1f", Process.clock_gettime(Process::CLOCK_MONOTONIC) - planning_started)}s; ordering")
        ordered = if command == "install"
          install_order(members, config)
        elsif command == "metadata"
          members.sort_by(&:name)
        else
          Orderer.new(members: members, mode: config.order_mode, hints: config.order_hints).ordered(allow_cycles: command == "release-state")
        end
        state_event_tape = release_state_event_tape(command: command, config: config, options: options)
        branch_selection = template_branch_selection(command: command, config: config, members: ordered, only: effective_only)
        Selection.validate_release_state_only_filter!(effective_only)
        waves = selection_waves(members: ordered, config: config, only: effective_only, exclude: effective_exclude)
        release_state_results = release_state_results_for_selection(
          command: command,
          config: config,
          members: ordered,
          only: effective_only,
          exclude: effective_exclude,
          execute: options[:execute],
          publish: options[:publish],
          jobs: options[:jobs]
        )
        pre_ci_selection = Selection.new(
          members: ordered,
          release_state_results: release_state_results,
          waves: waves
        )
        pre_ci_members = pre_ci_selection.apply_before_ci(only: effective_only, exclude: effective_exclude, start_at: start_at.member)
        ci_filter_active = Selection.ci_selectors?(effective_only) || Selection.ci_selectors?(effective_exclude)
        ci_snapshots = ci_snapshots_for_selection(
          command: command,
          config: config,
          members: pre_ci_members,
          ci_filter_active: ci_filter_active,
          no_ci: options[:no_ci],
          jobs: options[:jobs]
        )
        selected = Selection.new(
          members: ordered,
          release_state_results: release_state_results,
          ci_snapshots: ci_snapshots,
          waves: waves
        ).apply(only: effective_only, exclude: effective_exclude, start_at: start_at.member)
        selected, selection_warnings = apply_release_ci_deferral(
          command: command,
          selected: selected,
          pre_ci_members: pre_ci_members,
          family_members: ordered,
          only: raw_only,
          ci_filter_active: ci_filter_active,
          implicit_ci_exclude: implicit_ci_exclude,
          ci_snapshots: ci_snapshots
        )
        planning_progress(command, options, "planning complete in #{format("%.1f", Process.clock_gettime(Process::CLOCK_MONOTONIC) - planning_started)}s; #{selected.size} selected")
        repo_activity = repo_activity_counts_for_state(command: command, config: config, members: pre_ci_members, options: options, event_tape: state_event_tape)
        # --only MEMBER narrows discovery to those members, so their wave would be
        # planned over a partial graph; plan the family unfiltered instead.
        discovery_filtered = command != "release" && !direct_member_only_names(effective_only).nil?
        wave_numbers = release_state_wave_numbers(command: command, config: config, members: ordered, waves: waves, filtered: discovery_filtered)
        options = options.merge(template_branch_selection: branch_selection, ci_snapshots: ci_snapshots, repo_activity: repo_activity, wave_numbers: wave_numbers)
        result_members = selected
        display_members = display_members_for(command: command, config: config, members: ordered, selected_members: selected)
        display_selected_members = display_members_for(command: command, config: config, members: selected, selected_members: selected)
        print_execution_intent(command: command, config: config, members: display_selected_members, options: options, start_at: start_at)
        started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        state_progress = release_state_progress(command: command, config: config, members: result_members, options: options)
        state_progress&.start
        state_event_handler = release_state_event_handler(
          event_tape: state_event_tape,
          progress: state_progress,
          members: result_members
        )
        results = command_results(
          command: command,
          config: config,
          members: result_members,
          family_members: ordered,
          options: options,
          start_at: start_at,
          state_event_handler: state_event_handler,
          state_event_tape: state_event_tape,
          release_state_results: release_state_results
        )
        state_progress&.finish
        emit_command_result_events(state_event_tape, command, results)
        elapsed_seconds = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at
        Report.new(
          family_name: config.family_name,
          family_mode: config.family_mode,
          order_mode: config.order_mode,
          members: display_members,
          selected_members: selected,
          config_path: config.path,
          branch_lanes: config.branch_lanes,
          release_target_branches: release_target_branches(command: command, config: config, start_at: start_at),
          member_release_target_branches: member_release_target_branches(command: command, members: selected, config: config, start_at: start_at, branch_selection: branch_selection),
          release_mode: release_mode(command: command, options: options),
          release_resume_arguments: release_resume_arguments(command: command, options: options),
          command: command,
          results: results,
          warnings: discovery.warnings + selection_warnings,
          event_log_dirs: state_event_tape ? [state_event_tape.directory] : [],
          elapsed_seconds: elapsed_seconds
        )
      end

      StartAt = Struct.new(:member, :branch)

      def command_results(command:, config:, members:, family_members:, options:, start_at:, state_event_handler: nil, state_event_tape: nil, release_state_results: nil)
        if branch_target_command?(command, config)
          return branch_target_command_results(
            command: command,
            config: config,
            members: members,
            family_members: family_members,
            options: options,
            start_at: start_at,
            release_state_results: release_state_results
          )
        end
        if member_local_branch_target_command?(command, config, members)
          return member_local_branch_target_command_results(
            command: command,
            config: config,
            members: members,
            family_members: family_members,
            options: options,
            start_at: start_at,
            release_state_results: release_state_results
          )
        end

        command_results_for_current_branch(
          command: command,
          config: config,
          members: members,
          family_members: family_members,
          options: options,
          start_at: start_at,
          state_event_handler: state_event_handler,
          state_event_tape: state_event_tape,
          release_state_results: release_state_results
        )
      end

      def release_state_results_for_selection(command:, config:, members:, only:, exclude: nil, execute: false, publish: false, jobs: nil)
        status_filter = Selection.status_selectors?(only) || Selection.status_selectors?(exclude)
        should_check = status_filter || (command == "release" && execute && publish)
        return nil unless should_check

        ReleaseStateCheck.new(config: config, members: members, jobs: jobs).results
      end

      def default_only_filter(command:, only:)
        self.class.default_only_filter(command: command, only: only)
      end

      def default_exclude_filter(command:, only:, exclude:, options:)
        return [exclude, false] unless command == "release"
        return [exclude, false] unless only.to_s.empty?
        return [exclude, false] if options[:release_skip_ci] || options[:release_local_ci]

        merged = exclude.to_s.strip.empty? ? "ci:fail" : "#{exclude},ci:fail"
        [merged, true]
      end

      def ci_snapshots_for_selection(command:, config:, members:, ci_filter_active:, no_ci: false, jobs: nil)
        should_fetch = ci_filter_active || (command == "release-state" && !no_ci)
        return nil unless should_fetch
        return {} if members.empty?

        CiMonitor.new(
          config: config,
          members: members,
          once: true,
          poll_jobs: false,
          jobs: jobs
        ).snapshots
      end

      def apply_release_ci_deferral(command:, selected:, pre_ci_members:, family_members:, only:, ci_filter_active:, implicit_ci_exclude:, ci_snapshots:)
        return [selected, []] unless command == "release" && ci_filter_active

        warnings = []
        selected_names = selected.map(&:name)
        excluded_pending = pre_ci_members.reject { |member| selected_names.include?(member.name) }
        if implicit_ci_exclude
          excluded_pending.each do |member|
            code = ci_snapshot_code(ci_snapshots, member.name)
            warnings << {"message" => "skipped #{member.name} (ci: #{code})"}
          end
        end

        explicit_names = Selection.explicit_member_names(only, known_names: family_members.map(&:name))
        return [selected, warnings] unless explicit_names.empty?

        deferral = Selection.defer_unsatisfied_dependencies(
          selected: selected,
          family_members: family_members,
          excluded_pending_names: excluded_pending.map(&:name),
          ci_snapshots: ci_snapshots || {}
        )
        deferral[:deferred].each do |entry|
          reason = if entry[:dependency] == entry[:root_dependency]
            "waiting on pending dependency #{entry[:dependency]} (ci: #{entry[:dependency_ci]})"
          else
            "waiting on pending dependency #{entry[:dependency]} (blocked by #{entry[:root_dependency]}, ci: #{entry[:dependency_ci]})"
          end
          warnings << {"message" => "deferred #{entry[:member].name}: #{reason}"}
        end

        if deferral[:selected].empty?
          details = warnings.map { |warning| warning.fetch("message") }.join("; ")
          raise Error, details.empty? ? "selection is empty" : "selection is empty (#{details})"
        end

        [deferral[:selected], warnings]
      end

      def ci_snapshot_code(ci_snapshots, member_name)
        snapshot = ci_snapshots && ci_snapshots[member_name]
        return "?" unless snapshot
        return snapshot[:code] || CiMonitor.code_for(snapshot) if snapshot.is_a?(Hash)

        snapshot.to_s
      end

      def direct_member_only_names(only)
        names = Selection.split_tokens(only)
        return nil if names.empty? || names.any? { |name| Selection.status_token?(name) || Selection.ci_token?(name) || Selection.wave_selector?(name) }

        Selection.member_names(only)
      end

      def selection_waves(members:, config:, only:, exclude: nil)
        return nil unless Selection.wave_selectors?(only) || Selection.wave_selectors?(exclude)

        ReleaseWaves.new(
          members: members,
          configured_waves: config.release_waves,
          strict_cycles: false
        ).waves
      end

      def template_branch_selection(command:, config:, members:, only:)
        selectors = Selection.branch_selectors(only)
        unless command == "template"
          raise Error, "MEMBER@BRANCH selectors are only supported for template" unless selectors.empty?

          return {}
        end
        return {} if selectors.empty?

        by_name = members.to_h { |member| [member.name, member] }
        selectors.group_by(&:first).transform_values do |member_selectors|
          member_name = member_selectors.first.first
          member = by_name[member_name]
          member_config = member && member_release_config(member: member, config: config)
          branches = member_config && BranchTargetConfig.branch_targets_for(command, member_config.release_target_branches)
          raise Error, "member #{member_name.inspect} has no template branch targets" unless branches

          selected_branches = member_selectors.map(&:last).uniq
          unknown = selected_branches - branches
          raise Error, "unknown branch target(s) for #{member_name}: #{unknown.join(", ")}" unless unknown.empty?

          selected_branches
        end
      end

      def display_members_for(command:, config:, members:, selected_members:)
        return members unless command == "release"

        planned = ReleaseWaves.new(
          members: selected_members,
          configured_waves: config.release_waves,
          strict_cycles: true
        ).waves.flatten
        planned_names = planned.map(&:name)
        planned + members.reject { |member| planned_names.include?(member.name) }
      rescue Error
        # Let the workflow report invalid cycles or wave configuration. The
        # display should not prevent that diagnostic from being produced.
        members
      end

      def command_results_for_current_branch(command:, config:, members:, options:, family_members: members, start_at: StartAt.new(nil, nil), state_event_handler: nil, state_event_tape: nil, release_state_results: nil)
        return mise_trust_results(config: config, members: members, options: options, event_tape: state_event_tape) if command == "mise-trust"
        return bump_rec_results(config: config, members: members, options: options) if %w[bump bump-version].include?(command) && options[:target_version] == BUMP_REC
        return bump_version_results(config: config, members: members, options: options, phase: command, release_state_results: release_state_results, event_tape: state_event_tape) if %w[bump bump-version].include?(command)
        return add_changelog_results(config: config, members: members, options: options, event_tape: state_event_tape) if command == "add-changelog"
        return clean_unreleased_results(config: config, members: members, options: options, event_tape: state_event_tape) if command == "clean-unreleased"
        return clean_blockers_results(members: members, options: options, event_tape: state_event_tape) if command == "clean-blockers"
        return clean_installed_results(config: config, members: members, options: options, event_tape: state_event_tape) if command == "clean-installed"
        return reconcile_release_results(config: config, members: members, options: options, event_tape: state_event_tape) if command == "reconcile-releases"
        return branch_lane_results(config: config, members: members) if command == "branch-lanes"
        return release_state_results(config: config, members: members, jobs: options[:jobs], event_handler: state_event_handler, precomputed: release_state_results, ci_snapshots: options[:ci_snapshots], no_ci: options[:no_ci], repo_activity: options[:repo_activity], wave_numbers: options[:wave_numbers]) if command == "release-state"
        return repo_activity_results(command: command, config: config, members: members, options: options, event_tape: state_event_tape) if REPO_ACTIVITY_COMMANDS.key?(command)
        return forum_activity_results(config: config, members: members, options: options, event_tape: state_event_tape) if command == "rf"
        return ci_results(config: config, members: members, options: options) if command == "ci"
        return install_results(config: config, members: members, options: options, event_tape: state_event_tape) if command == "install"
        return [] unless WORKFLOW_COMMANDS.include?(command)

        Workflow.new(
          command: command,
          config: config,
          members: members,
          family_members: family_members,
          execute: options[:execute],
          accept: options[:accept],
          commit: options[:commit],
          allow_dirty: options[:allow_dirty],
          autostash: options[:autostash],
          template_cleanup: options[:template_cleanup],
          publish: options[:publish],
          push: options[:push],
          tag: options[:tag],
          start_step: options[:release_start_step],
          skip_steps: options[:release_skip_steps],
          fast_recovery: options[:release_fast_recovery],
          fast_recovery_members: options[:release_fast_recovery_members],
          skip_ci: options[:release_skip_ci],
          skip_changelog: options[:release_skip_changelog],
          skip_appraisals: options[:release_skip_appraisals],
          local_ci: options[:release_local_ci],
          continue_ci_failures: options[:release_continue_ci_failures],
          ci_workflows: options[:release_ci_workflows],
          ci_time_limit: options[:release_ci_time_limit],
          ci_required_workflows: options[:release_ci_required_workflows],
          skip_bundle_audit: options[:release_skip_bundle_audit],
          skip_remotes: options[:release_skip_remotes],
          required_remotes: options[:release_required_remotes],
          secrets_provider: release_secrets_provider(command: command, config: config, options: options),
          auto_dependency_floors: options[:release_auto_dependency_floors],
          validate_ci_bundles: options[:release_validate_ci_bundles],
          gha_sha_pins_upgrade: options[:gha_sha_pins_upgrade],
          gha_sha_pins_check: options[:check],
          gha_sha_pins_ttl_days: options[:gha_sha_pins_ttl_days],
          env_overrides: options[:workflow_env],
          debug: options[:debug],
          verbose: options[:verbose],
          jobs: options[:jobs],
          progress_io: progress_io(command, options),
          reset_target: options[:reset_target],
          bup_args: options[:bup_args],
          bex_args: options[:bex_args],
          start_member: start_at.member,
          start_branch: start_at.branch,
          template_branch_selection: options[:template_branch_selection],
          event_tape: state_event_tape,
          release_state_results: release_state_results
        ).results
      end

      def mise_trust_results(config:, members:, options: {}, event_tape: nil)
        adapter = Kettle::Family.mise_adapter
        project_root = ConfigProject.root(config.root) if ConfigProject.present?(config.root)
        roots = [config.root, project_root, *members.map(&:root)].compact.uniq
        runner = CommandRunner.new(execute: true, accept: true)
        trust_members = roots.map do |root|
          members.find { |candidate| candidate.root == root } ||
            ((root == project_root) ? ConfigProject.member(config) : Member.new("family", root, nil, nil, nil, [], [], nil, [], []))
        end
        reporter = MemberReporter.build(command: "mise-trust", members: trust_members, io: progress_io("mise-trust", options), tape: event_tape, execute: options[:execute])
        trust_members.map do |member|
          root = member.root
          reporter&.start_member(member, steps: 1)
          reporter&.step_started(member, "mise_trust")
          trust_argv = adapter.trust_argv(root)
          result = if trust_argv
            runner.call(member: member, phase: "mise_trust", command: trust_argv, env: {}, raw: true)
          else
            CommandResult.new(
              member_name: member.name,
              phase: "mise_trust",
              command: [],
              workdir: root,
              status: nil,
              success: true,
              stdout: "",
              stderr: "",
              elapsed_seconds: 0.0,
              skipped: true,
              reason: "mise executable not available"
            )
          end
          reporter&.step_finished(member, "mise_trust", ok: result.ok?, elapsed_seconds: result.elapsed_seconds)
          reporter&.finish_member(member, success: result.ok?)
          result
        end
      ensure
        reporter&.finish
      end

      def progress_io(command, options)
        return nil unless PROGRESS_COMMANDS.include?(command)
        return nil unless options[:execute] || command == "ci"
        return nil if options[:json] || (options[:events] && EVENT_COMMANDS.include?(command))

        stdout
      end

      def planning_progress(command, options, message)
        return unless %w[bup bupb update-bundler].include?(command) && progress_io(command, options)

        stdout.puts("#{command}: #{message}")
        stdout.flush if stdout.respond_to?(:flush)
      end

      def release_state_progress(command:, config:, members:, options:)
        return nil unless command == "release-state"
        return nil if options[:events] || options[:json]
        return nil unless stdout.respond_to?(:tty?) && stdout.tty?

        targets = release_state_progress_targets(config: config, members: members)

        WorkflowProgress.new(
          io: stdout,
          label: "release state",
          total: targets.length,
          jobs: Concurrency.wave_jobs(requested: options[:jobs], item_count: targets.length),
          members: targets.map { |target| target.fetch(:progress_member) },
          heading: "release state #{targets.length} target#{"s" unless targets.length == 1}:"
        )
      end

      def release_state_progress_targets(config:, members:)
        members.flat_map do |member|
          member_config = member_release_config(member: member, config: config)
          branches = member_config&.release_target_branches.to_a
          next [{member: member, key: member.name, label: member.name, progress_member: member}] if branches.empty?

          branches.map do |branch|
            label = "#{member.name}@#{branch}"
            {member: member, key: label, label: label, progress_member: member.dup.tap { |copy| copy.name = label }}
          end
        end
      end

      def release_state_event_handler(event_tape:, progress:, members:)
        return nil unless event_tape || progress

        members_by_name = members.to_h { |member| [member.name, member] }
        lambda do |event|
          event_tape&.call(event)
          next unless progress

          member = members_by_name[event["member"]]
          next unless member

          branch = event["branch"].to_s
          progress_key = branch.empty? ? member.name : "#{member.name}@#{branch}"

          action = event["action"].to_s
          status = event["status"].to_s
          case action
          when "member_start"
            progress.start_member(member, total: 5, status: "release_state", key: progress_key, label: progress_key)
          when "member_complete"
            progress.finish_member(member, success: status == "ok", status: status, key: progress_key, label: progress_key)
          when "changelog_command", "computed_booleans", "git_state", "github_release", "transfer_changelog"
            if status == "running"
              progress.update(member, status: action, key: progress_key, label: progress_key)
            elsif status == "ok" || status == "failed"
              progress.advance(member, status: action, success: status == "ok", key: progress_key, label: progress_key)
            end
          end
        end
      end

      def print_execution_intent(command:, config:, members:, options:, start_at:)
        return unless command == "release"
        return unless options[:execute]
        return if options[:json]

        stdout.puts("release intent:")
        stdout.puts("  family: #{config.family_name}")
        stdout.puts("  mode: #{options[:publish] ? "publish" : "build-only"}")
        selected_label = (members.length == 1) ? "1 member" : "#{members.length} members"
        stdout.puts("  selected: #{selected_label}")
        start_label = start_at.branch ? "#{start_at.member}@#{start_at.branch}" : start_at.member
        stdout.puts("  start: #{start_label}") if start_at.member
        stdout.puts("  members: #{members.map(&:name).join(", ")}")
        if options[:release_fast_recovery]
          fast_members = options[:release_fast_recovery_members] || "selected members"
          stdout.puts("  fast recovery: #{options[:release_fast_recovery]} (#{fast_members})")
          recovery_warning = if options[:release_fast_recovery].to_s.tr("_", "-") == "retry-ci"
            "fast recovery resumes the named members at CI monitoring; use only for the same release commit"
          else
            "fast recovery bypasses CI monitoring for the named members; use only for the same release commit"
          end
          stdout.puts("  warning: #{recovery_warning}")
        elsif options[:release_skip_ci]
          stdout.puts("  warning: remote CI monitoring is skipped for every selected member")
        end
        stdout.flush
        countdown_before_execution
      end

      def countdown_before_execution
        seconds = release_countdown_seconds
        return if seconds <= 0
        return unless stdout.respond_to?(:tty?) && stdout.tty?

        stdout.print("Continuing in #{seconds}...")
        stdout.flush
        seconds.downto(1) do |remaining|
          sleep 1
          next if remaining == 1

          stdout.print(" #{remaining - 1}...")
          stdout.flush
        end
        stdout.puts(" running...")
        stdout.flush
      end

      def release_countdown_seconds
        value = ENV.fetch("KETTLE_FAMILY_RELEASE_COUNTDOWN", "3")
        Integer(value, 10)
      rescue ArgumentError
        3
      end

      def release_secrets_provider(command:, config:, options:)
        return nil unless command == "release"

        Secrets::Factory.build(config: config, override_provider: options[:release_secrets_provider])
      end

      def branch_target_command?(command, config)
        return false if config.release_target_branches.empty?
        return false if command == "release-state"
        return false if command == "branch-lanes"
        return false unless WORKFLOW_COMMANDS.include?(command) || %w[bump bump-version install add-changelog].include?(command)

        !WORKFLOW_COMMANDS.include?(command)
      end

      def member_local_branch_target_command?(command, config, members)
        return false if !config.release_target_branches.empty?
        return false unless %w[bump bump-version install add-changelog].include?(command)

        members.any? { |member| member_release_config(member: member, config: config) }
      end

      def branch_target_command_results(command:, config:, members:, family_members:, options:, start_at:, release_state_results: nil)
        runner = CommandRunner.new(execute: options[:execute])
        selected_names = members.map(&:name)
        release_target_branches(command: command, config: config, start_at: start_at).each_with_object([]) do |branch, memo|
          memo << runner.call(
            member: family_member(config, family_members),
            phase: "release_checkout",
            command: ["git", "checkout", branch]
          )
          memo.last.branch = branch
          break memo unless memo.last.ok?

          branch_members = rediscovered_selected_members(config: config, selected_names: selected_names, command: command)
          branch_members = members if branch_members.empty?
          branch_results = command_results_for_current_branch(
            command: command,
            config: config,
            members: branch_members,
            family_members: family_members,
            options: options,
            release_state_results: release_state_results
          )
          branch_results.each { |result| result.branch = branch if result.respond_to?(:branch=) }
          memo.concat(branch_results)
          break memo unless memo.last&.ok?

          commit_changelog_entries(branch_members: branch_members, runner: runner, memo: memo) if command == "add-changelog"
          break memo unless memo.last&.ok?
        end
      end

      def member_local_branch_target_command_results(command:, config:, members:, family_members:, options:, start_at:, release_state_results: nil)
        runner = CommandRunner.new(execute: options[:execute])
        members.each_with_object([]) do |member, memo|
          member_config = member_release_config(member: member, config: config)
          unless member_config
            memo.concat(command_results_for_current_branch(
              command: command,
              config: config,
              members: [member],
              family_members: family_members,
              options: options,
              release_state_results: release_state_results
            ))
            break memo unless memo.last&.ok?
            next
          end

          member_branch_targets(command: command, member: member, member_config: member_config, start_at: start_at).each do |branch|
            memo << runner.call(
              member: member,
              phase: "release_checkout",
              command: ["git", "checkout", branch]
            )
            memo.last.branch = branch
            break unless memo.last.ok?

            if (skipped = branch_bump_skip_result(
              member: member,
              branch: branch,
              command: command,
              options: options,
              release_state_results: release_state_results
            ))
              memo << skipped
              next
            end

            branch_members = rediscovered_selected_members(config: member_config, selected_names: [member.name], command: command)
            branch_members = [member] if branch_members.empty?
            branch_results = command_results_for_current_branch(
              command: command,
              config: member_config,
              members: branch_members,
              family_members: family_members,
              options: options,
              release_state_results: release_state_results
            )
            branch_results.each { |result| result.branch = branch if result.respond_to?(:branch=) }
            memo.concat(branch_results)
            break unless memo.last&.ok?
          end
          break memo unless memo.last&.ok?
        end
      end

      BUMP_COMMANDS = %w[bump bump-version].freeze

      # Bumping a whole branch stack must be per-branch: a branch already
      # released with nothing pending has nothing to bump. `--only bump` is a
      # status-driven selection, so it is filtered by each branch's own
      # release-state. An explicit `--only MEMBER` is a direct request and is
      # honored as given.
      def branch_bump_skip_result(member:, branch:, command:, options:, release_state_results:)
        return unless BUMP_COMMANDS.include?(command)
        return unless status_token_only?(options[:only])

        matching = Selection.branches_matching(release_state_results, member_name: member.name, tokens: %w[bump])
        return if matching.empty? || matching.include?(branch)

        CommandResult.new(
          member_name: member.name,
          phase: command,
          command: ["internal", "branch-bump-skip", branch],
          workdir: member.root,
          status: 0,
          success: true,
          stdout: "#{member.name}@#{branch} has no unreleased entries at its released version; skipping bump on this branch",
          stderr: "",
          elapsed_seconds: 0.0,
          skipped: true,
          reason: "no version bump pending on #{branch}",
          branch: branch
        )
      end

      def status_token_only?(only)
        names = only.to_s.split(",").map(&:strip).reject(&:empty?)
        !names.empty? &&
          names.any? { |name| Selection.status_token?(name) } &&
          names.all? { |name| Selection.status_token?(name) || Selection.wave_selector?(name) || Selection.ci_token?(name) }
      end

      def rediscovered_selected_members(config:, selected_names:, command:)
        discovered = Discovery.new(config: config).members
        ordered = (command == "install") ? install_order(discovered, config) : Orderer.new(members: discovered, mode: config.order_mode, hints: config.order_hints).ordered
        ordered.select { |member| selected_names.include?(member.name) }
      rescue Error
        []
      end

      def family_member(config, members = [])
        FamilyRoot.member(config, members)
      end

      def parse_start_at(value)
        return StartAt.new(nil, nil) unless value

        member, branch = value.split("@", 2)
        raise Error, "--start-at requires MEMBER before @BRANCH" if member.to_s.empty?
        raise Error, "--start-at requires BRANCH after MEMBER@" if value.include?("@") && branch.to_s.empty?

        StartAt.new(member, branch)
      end

      # Read-only: what bump each member needs, and why.
      def bump_rec_results(config:, members:, options:)
        members.map { |member| BumpRec.new(member: member, config: config, strategy: options[:bump_strategy]).result }
      end

      def bump_version_results(config:, members:, options:, phase:, release_state_results: nil, event_tape: nil)
        reporter = MemberReporter.build(command: phase, members: members, io: progress_io(phase, options), tape: event_tape, execute: options[:execute])
        return guarded_bump_version_results(config: config, members: members, options: options, phase: phase, release_state_results: release_state_results) unless reporter

        reporter.around_batch(phase) do
          guarded_bump_version_results(config: config, members: members, options: options, phase: phase, release_state_results: release_state_results)
        end
      end

      def guarded_bump_version_results(config:, members:, options:, phase:, release_state_results:)
        guard_results = mid_prep_bump_guard_results(
          config: config,
          members: members,
          options: options,
          phase: phase,
          release_state_results: release_state_results
        )
        return guard_results unless guard_results.empty?

        run = -> { bump_version_write_results(config: config, members: members, options: options, phase: phase, release_state_results: release_state_results) }
        return run.call unless options[:execute]

        with_bump_lock(config: config, &run)
      end

      # Serialize concurrent family bumps with an flock held for the whole
      # write-and-commit section. The kernel releases an flock on process
      # death, so there is no stale lockfile to clear by hand; the file's
      # contents name the holder for the fail-closed message. Scope is the
      # family root, not the member: lockstep cohort bumps span members, and
      # multi-lock acquisition invites deadlock.
      def with_bump_lock(config:)
        lock_path = File.join(config.root, "tmp", "kettle-family", "bump.lock")
        FileUtils.mkdir_p(File.dirname(lock_path))
        File.open(lock_path, File::RDWR | File::CREAT, 0o644) do |lock_file|
          unless lock_file.flock(File::LOCK_EX | File::LOCK_NB)
            holder = File.read(lock_path).strip
            detail = holder.empty? ? "holder unknown" : "held by #{holder}"
            raise Error, "bump refused: another family bump is in progress (#{detail}; lock #{lock_path})"
          end
          lock_file.rewind
          lock_file.write("pid #{Process.pid}, started #{Time.now.utc.strftime("%Y-%m-%dT%H:%M:%SZ")}")
          lock_file.flush
          lock_file.truncate(lock_file.tell)
          yield
        end
      end

      def bump_version_write_results(config:, members:, options:, phase:, release_state_results: nil)
        results = []
        completed_target_versions = {}
        shared_member_names = shared_bump_member_names(config: config, members: members)
        shared_target_version = shared_bump_target_version(
          config: config,
          members: members,
          options: options,
          release_state_results: release_state_results
        )
        ReleaseWaves.new(members: members).waves.each do |wave|
          bump = VersionBump.new(
            members: wave,
            target_version: options[:target_version],
            from_version: options[:from_version],
            mode: bump_version_mode(options),
            phase: phase,
            shared_target_version: shared_target_version,
            shared_member_names: shared_member_names,
            dependency_target_versions: completed_target_versions
          )
          wave_results = bump.results
          results.concat(wave_results)
          break unless wave_results.all?(&:ok?)

          completed_target_versions.merge!(bump.target_versions)
        end
        return results if options[:check] || !options[:commit]
        return results unless results.all?(&:ok?)

        runner = CommandRunner.new(execute: options[:execute])
        members.each_with_object(results) do |member, memo|
          memo << runner.call(
            member: member,
            phase: "commit_version_bump",
            command: [
              "sh",
              "-c",
              "if ! git diff --quiet -- '*.gemspec' 'lib/**/version.rb'; then git add -- '*.gemspec' 'lib/**/version.rb' && git commit -m '🔖 Bump gem version'; fi"
            ]
          )
          break memo unless memo.last.ok?
        end
      end

      # Fail closed on a double bump: a member whose checkout version already
      # sits ahead of its latest released version is mid-prep, and bumping it
      # again steals a version number from the in-flight release. The explicit
      # "--only <member> patch" path carries no release-state results
      # (release_state_results_for_selection skips the check without a status
      # token), so fall back to the member changelog's latest released section
      # — a purely local read that covers exactly that path. Shared-changelog
      # families are exempt: shared_bump_target_version already aligns mid-prep
      # cohort laggards without incrementing.
      def mid_prep_bump_guard_results(config:, members:, options:, phase:, release_state_results:)
        return [] unless options[:execute]
        return [] if options[:force]
        return [] if config.shared_changelog?

        states_by_name = Array(release_state_results).each_with_object({}) do |result, memo|
          memo[result.member_name] = result.state
        end
        members.filter_map do |member|
          latest = mid_prep_latest_released(member: member, state: states_by_name[member.name])
          next if latest.nil?

          current = Gem::Version.new(member.version.to_s)
          next unless current > latest

          CommandResult.new(
            member_name: member.name,
            phase: phase,
            command: ["internal", phase, "mid-prep-guard"],
            workdir: member.root,
            status: 1,
            success: false,
            stdout: "",
            stderr: "bump refused: #{member.name} is #{current}, already ahead of latest released #{latest}; release it first, or pass --force to bump a mid-prep member",
            elapsed_seconds: 0.0,
            skipped: false,
            reason: "mid-prep double-bump guard"
          )
        end
      end

      def mid_prep_latest_released(member:, state:)
        if state.respond_to?(:[])
          latest = state["latest_released"].to_s
          unless latest.empty?
            parsed = mid_prep_guard_version(latest)
            return parsed if parsed
          end
        end
        changelog = File.join(member.root, "CHANGELOG.md")
        return nil unless File.file?(changelog)

        File.foreach(changelog) do |line|
          match = line.match(/\A## \[([^\]]+)\]/)
          next unless match
          next if match[1] == "Unreleased"

          return mid_prep_guard_version(match[1])
        end
        nil
      end

      def mid_prep_guard_version(value)
        Gem::Version.new(value.to_s)
      rescue ArgumentError
        nil
      end

      def shared_bump_member_names(config:, members:)
        return [] unless config.shared_changelog?

        members
          .reject { |member| config.member_local_changelog?(member) }
          .reject { |member| config.independent_version_series_member?(member) }
          .map(&:name)
      end

      def shared_bump_target_version(config:, members:, options:, release_state_results: nil)
        return unless config.shared_changelog?
        return unless Kettle::Dev::VersionBump::BUMP_TYPES.include?(options[:target_version].to_s)

        # The lockstep raise cohort excludes members carrying their own
        # changelog AND independently versioned members: an independent
        # series must never be captured by (or drag) the shared version
        # line, in either direction.
        shared_members = members.reject { |member| config.member_local_changelog?(member) }
          .reject { |member| config.independent_version_series_member?(member) }
        return if shared_members.empty?

        versions = shared_members.map { |member| Gem::Version.new(member.version.to_s) }.uniq
        current = versions.max
        # Without release-state results (explicit member selection) a
        # misaligned cohort still aligns to its maximum, as before.
        return current.to_s if versions.length > 1 && release_state_results.nil?

        released_versions = Array(release_state_results).filter_map do |result|
          next unless shared_members.any? { |member| member.name == result.member_name }

          state = result.state
          next unless state.respond_to?(:[])

          value = state["latest_released"]
          next if value.to_s.empty?

          Gem::Version.new(value.to_s)
        rescue ArgumentError
          nil
        end
        # Mid-prep (the cohort line already moved past the last release):
        # laggards align up to the in-flight version and nothing increments.
        return current.to_s if released_versions.any? && current > released_versions.max

        # Otherwise the cohort owes a release: every shared member is raised
        # to the family's NEXT shared version — including a misaligned
        # cohort, which previously aligned to the current maximum and then
        # reported ok, leaving the unreleased-entries bump gate uncleared
        # with no documented command able to clear it (#17).
        Kettle::Dev::VersionBump.resolve_target_version(options[:target_version].to_s, current.to_s)
      end

      def add_changelog_results(config:, members:, options:, event_tape: nil)
        section = options[:changelog_section].to_s
        entry = options[:changelog_entry].to_s
        raise Error, "add-changelog requires --section" if section.empty?
        raise Error, "add-changelog requires --entry" if entry.empty?

        runner = CommandRunner.new(execute: options[:execute])
        reporter = MemberReporter.build(command: "add-changelog", members: members, io: progress_io("add-changelog", options), tape: event_tape, execute: options[:execute])
        members.each_with_object([]) do |member, memo|
          reporter&.start_member(member, steps: 1)
          reporter&.step_started(member, "add-changelog")
          memo << runner.call(
            member: member,
            phase: "add-changelog",
            command: [installed_executable("kettle-changelog"), "--add-unreleased-entry", "--section", section, "--entry", entry],
            env: changelog_target_env(config: config, member: member)
          )
          reporter&.step_finished(member, "add-changelog", ok: memo.last.ok?, elapsed_seconds: memo.last.elapsed_seconds)
          reporter&.finish_member(member, success: memo.last.ok?)
          break memo unless memo.last.ok?
        end
      ensure
        reporter&.finish
      end

      # Changelogs go where the family config says they go: a shared-changelog
      # family writes its family root changelog, a member-local family writes
      # each member's own. The env is explicit because kettle-changelog falls
      # back to the invoking directory's CHANGELOG.md when K_CHANGELOG_PATH is
      # unset, which is only correct for member-local families by accident.
      def changelog_target_env(config:, member:)
        path = if config&.shared_changelog? && !config.member_local_changelog?(member) && !config.independent_version_series_member?(member)
          File.expand_path(config.changelog_path, config.root)
        else
          File.join(member.root, "CHANGELOG.md")
        end
        {"K_CHANGELOG_PATH" => path}
      end

      def installed_executable(name)
        File.join(Gem.bindir, name)
      end

      def commit_changelog_entries(branch_members:, runner:, memo:)
        branch_members.each do |member|
          memo << runner.call(
            member: member,
            phase: "commit_changelog",
            command: [
              "sh",
              "-c",
              "if ! git diff --quiet -- CHANGELOG.md; then git add CHANGELOG.md && git commit -m '📝 Add runtime compatibility changelog entry'; fi"
            ]
          )
          break unless memo.last.ok?
        end
      end

      def bump_version_mode(options)
        return :check if options[:check]
        return :execute if options[:execute]

        :dry_run
      end

      def branch_lane_results(config:, members:)
        BranchLaneAudit.new(config: config, members: members).results
      end

      def clean_unreleased_results(config:, members:, options:, event_tape: nil)
        batched_member_results("clean-unreleased", members, options, event_tape) do
          UnreleasedGemCleanup.new(config: config, members: members, execute: options[:execute]).results
        end
      end

      def clean_blockers_results(members:, options:, event_tape: nil)
        batched_member_results("clean-blockers", members, options, event_tape) do
          BlockerCleanup.new(members: members, execute: options[:execute]).results
        end
      end

      def clean_installed_results(config:, members:, options:, event_tape: nil)
        batched_member_results("clean-installed", members, options, event_tape) do
          Kettle::Family::CleanInstalled.new(config: config, members: members, execute: options[:execute]).results
        end
      end

      def batched_member_results(command, members, options, event_tape, &block)
        reporter = MemberReporter.build(command: command, members: members, io: progress_io(command, options), tape: event_tape, execute: options[:execute])
        reporter ? reporter.around_batch(command, &block) : block.call
      end

      def reconcile_release_results(config:, members:, options:, event_tape: nil)
        reporter = MemberReporter.build(command: "reconcile-releases", members: members, io: progress_io("reconcile-releases", options), tape: event_tape, execute: options[:execute])
        ReleaseReconciler.new(config: config, members: members, execute: options[:execute], reporter: reporter).results
      end

      def install_results(config:, members:, options:, event_tape: nil)
        LocalInstall.new(config: config, members: members, execute: options[:execute], jobs: options[:jobs], progress_io: progress_io("install", options), event_tape: event_tape).results
      end

      def release_state_results(config:, members:, jobs: nil, event_handler: nil, precomputed: nil, ci_snapshots: nil, no_ci: false, repo_activity: nil, wave_numbers: nil)
        member_names = members.map(&:name)
        results = if precomputed
          precomputed.select { |result| member_names.include?(result.member_name) }
        else
          ReleaseStateCheck.new(config: config, members: members, jobs: jobs).results(event_handler: event_handler)
        end
        results = enrich_release_state_results_with_ci(results, ci_snapshots) unless no_ci || ci_snapshots.nil?
        results = results.map { |result| (wave = wave_numbers[result.member_name]) ? rebuild_release_state_result(result, {"wave" => wave}) : result } if wave_numbers
        return results if repo_activity.nil? || repo_activity.empty?

        # A member can emit several results (one per release target branch). The
        # counts belong to the repository, so only the first result carries them.
        reported = {}
        results.map do |result|
          counts = repo_activity[result.member_name]
          next result unless counts && !reported[result.member_name]

          reported[result.member_name] = true
          rebuild_release_state_result(result, {"activity" => counts})
        end
      end

      # Member name => 1-based release wave, the same numbering `--only waveN`
      # selects. The whole family is planned (not just the selection) so a
      # selected subset keeps its real wave numbers (see +filtered+). nil when
      # waves cannot be planned; the column then does not render.
      def release_state_wave_numbers(command:, config:, members:, waves: nil, filtered: false)
        return nil unless command == "release-state"

        planned = waves || ReleaseWaves.new(members: filtered ? full_family_for_waves(config) : members, configured_waves: config.release_waves, strict_cycles: false).waves
        planned.each_with_index.each_with_object({}) do |(wave, index), memo|
          wave.each { |member| memo[member.name] = index + 1 }
        end
      rescue Error
        nil
      end

      # The unfiltered family graph, for wave numbering when the selection
      # narrowed discovery. Any failure to load it omits the wave column rather
      # than numbering a member against a partial graph.
      def full_family_for_waves(config)
        discovered = Discovery.new(config: config).members
        Orderer.new(members: discovered, mode: config.order_mode, hints: config.order_hints).ordered(allow_cycles: true)
      end

      def rebuild_release_state_result(result, extra_state)
        ReleaseStateResult.new(
          member_name: result.member_name,
          command: result.command,
          workdir: result.workdir,
          status: result.status,
          success: result.success,
          stdout: result.stdout,
          stderr: result.stderr,
          elapsed_seconds: result.elapsed_seconds,
          state: (result.state || {}).merge(extra_state),
          reason: result.reason,
          branch: result.branch
        )
      end

      REPO_ACTIVITY_SKIP_OPTIONS = {prs: :no_prs, issues: :no_iss, sec: :no_sec}.freeze
      REPO_ACTIVITY_COMMANDS = {"prs" => :prs, "iss" => :issues, "sec" => :sec}.freeze

      # Open PR / issue / Dependabot-alert counts for the `state` columns, keyed
      # by the first member of each repository. nil when nothing was asked for
      # or there is nothing to ask about. Feedback and event taping ride on the
      # same handler so a slow GitHub round trip is never silent.
      def repo_activity_counts_for_state(command:, config:, members:, options:, event_tape: nil)
        return nil unless command == "release-state"
        return nil if members.empty?

        handler = repo_activity_event_handler(event_tape: event_tape, options: options)
        merged = {}
        kinds = RepoActivity::KINDS.reject { |kind| options[REPO_ACTIVITY_SKIP_OPTIONS.fetch(kind)] }
        RepoActivity.new(config: config, members: members, kinds: kinds, event_handler: handler).counts.each { |name, counts| merged[name] = counts } unless kinds.empty?
        unless options[:no_rf]
          ForumActivity.new(config: config, members: members, event_handler: handler).counts.each { |name, counts| (merged[name] ||= {}).merge!(counts) }
        end
        merged.empty? ? nil : merged
      end

      # `rf`: one result per forum tag, complete topics in diagnostics.
      def forum_activity_results(config:, members:, options:, event_tape: nil)
        activity = ForumActivity.new(config: config, members: members, verify_tags: true, event_handler: repo_activity_event_handler(event_tape: event_tape, options: options))
        activity.listings.map do |listing|
          target = listing.fetch("target")
          count = listing["count"]
          lines = listing["items"].map { |item| "  ##{item["id"]} #{item["title"]} (#{item["posts_count"]} posts) #{item["url"]}" }
          lines << "  ... at least #{count} open (page limit reached)" if listing["truncated"]
          CommandResult.new(
            target.members.first.name, "rf", ["internal", "rf"], "https://www.rubyforum.org/tag/#{target.tag}",
            count.nil? ? 1 : 0, !count.nil?, lines.join("\n"), "", 0.0, false,
            if count.nil?
              "unavailable (network or rate limit)"
            elsif listing["tag_exists"] == false
              "0 open (tag #{target.tag.inspect} does not exist on the forum; check rubyforum.project_tag/family_tag)"
            else
              "#{count} open on tag #{target.tag}"
            end,
            nil, nil, nil, nil, nil, listing["items"]
          )
        end
      end

      def repo_activity_event_handler(event_tape:, options:)
        quiet = options[:json] || options[:events]
        lambda do |event|
          event_tape&.call(event)
          next if quiet

          forum = event["type"] == "forum_activity"
          case event["action"]
          when "fetch_start"
            if forum
              tags = Array(event["tags"])
              stderr.puts("forum activity: querying #{tags.length} tag#{"s" unless tags.length == 1} (#{tags.join(", ")}) ...")
            else
              repos = event["repos"].to_i
              stderr.puts("repo activity: querying #{repos} repositor#{(repos == 1) ? "y" : "ies"} (#{Array(event["kinds"]).join(", ")}) ...")
            end
          when "fetch_complete"
            hint = forum ? "check network access to www.rubyforum.org" : "check gh auth and token scopes"
            note = event["unknown"].to_i.positive? ? "; #{event["unknown"]} count(s) unavailable (shown as ?; #{hint})" : ""
            stderr.puts("#{forum ? "forum" : "repo"} activity: done in #{format("%.1f", event["elapsed_seconds"].to_f)}s#{note}")
          end
          stderr.flush if stderr.respond_to?(:flush)
        end
      end

      # `prs`, `iss`, `sec`: one result per repository, complete items in
      # diagnostics (stdout is the human listing).
      def repo_activity_results(command:, config:, members:, options:, event_tape: nil)
        kind = REPO_ACTIVITY_COMMANDS.fetch(command)
        activity = RepoActivity.new(
          config: config,
          members: members,
          kinds: [kind],
          detail: true,
          include_drafts: options[:activity_drafts],
          no_bots: !options[:activity_bots],
          event_handler: repo_activity_event_handler(event_tape: event_tape, options: options)
        )
        activity.listings.map do |listing|
          target = listing.fetch("target")
          data = listing.fetch(kind.to_s)
          # The first member, matching the `state` counts and the events: a
          # real member, so resume hints and --start-at stay valid.
          participant = target.members.first
          CommandResult.new(
            participant.name, command, ["internal", command], target.root,
            data["count"].nil? ? 1 : 0, !data["count"].nil?,
            repo_activity_listing(kind, data, "#{target.owner}/#{target.repo}"), "", 0.0, false,
            data["count"].nil? ? "unavailable (check gh auth and token scopes)" : "#{data["count"]} open#{", #{data["bots_hidden"]} by bots hidden (use --bots)" if data["bots_hidden"].to_i.positive?}",
            nil, nil, nil, nil, nil, data["items"]
          )
        end
      end

      def repo_activity_listing(kind, data, slug)
        items = data["items"]
        lines = items.map do |item|
          case kind
          when :sec
            "  ##{item["number"]} #{item["severity"].to_s.downcase} #{item["package"]}: #{item["summary"]}"
          else
            flags = item["isDraft"] ? " [draft]" : ""
            by = item["author"] ? " (#{item["author"]})" : ""
            "  ##{item["number"]} #{item["title"]}#{flags}#{by} #{item["url"]}"
          end
        end
        hidden = data["count"].to_i - items.length - data["bots_hidden"].to_i
        lines << "  ... #{hidden} more not shown (#{slug})" if hidden.positive?
        lines.join("\n")
      end

      def enrich_release_state_results_with_ci(results, ci_snapshots)
        results.map do |result|
          snapshot = ci_snapshots[result.member_name]
          next result unless snapshot

          code = if result.branch && snapshot[:branch] && result.branch != snapshot[:branch]
            "-"
          else
            snapshot[:code] || CiMonitor.code_for(snapshot)
          end
          extra = {"ci_state" => code}
          extra["ci_status"] = snapshot[:status] if code != "-" && !snapshot[:status].to_s.empty?
          ReleaseStateResult.new(
            member_name: result.member_name,
            command: result.command,
            workdir: result.workdir,
            status: result.status,
            success: result.success,
            stdout: result.stdout,
            stderr: result.stderr,
            elapsed_seconds: result.elapsed_seconds,
            state: (result.state || {}).merge(extra),
            reason: result.reason,
            branch: result.branch
          )
        end
      end

      def ci_results(config:, members:, options:)
        CiMonitor.new(
          config: config,
          members: members,
          progress_io: progress_io("ci", options),
          once: options[:ci_once],
          include_all: options[:ci_all],
          interval: options[:ci_interval] || CiMonitor::DEFAULT_INTERVAL,
          timeout: options[:ci_timeout] || CiMonitor::DEFAULT_TIMEOUT,
          jobs: options[:jobs]
        ).run
      end

      def release_state_event_tape(command:, config:, options:)
        return unless %w[release release-state prs iss sec rf].include?(command) || options[:events]
        # Release event taping requires execute mode: dry-run release has no
        # child event streams to tape.
        return if command == "release" && !options[:execute]

        tape = ReleaseStateEventTape.new(root: config.root, stream: options[:events] ? stdout : nil)
        stderr.puts("family event tapes: #{tape.directory}") unless options[:events]
        tape
      end

      def release_mode(command:, options:)
        return unless command == "release"

        options[:publish] ? "publish" : "build-only"
      end

      def release_resume_arguments(command:, options:)
        return [] unless command == "release"

        arguments = []
        arguments.concat(["--secrets-provider", options[:release_secrets_provider]]) if options[:release_secrets_provider]
        arguments.concat(["--skip-steps", options[:release_skip_steps]]) if options[:release_skip_steps]
        arguments << "--skip-ci" if options[:release_skip_ci]
        arguments << "--skip-changelog" if options[:release_skip_changelog]
        arguments << "--skip-appraisals" if options[:release_skip_appraisals]
        arguments << "--local-ci" if options[:release_local_ci]
        arguments << "--continue-ci-failures" if options[:release_continue_ci_failures]
        arguments.concat(["--ci-workflows", options[:release_ci_workflows]]) if options[:release_ci_workflows]
        arguments.concat(["--ci-time-limit", options[:release_ci_time_limit].to_s]) if options[:release_ci_time_limit]
        arguments.concat(["--ci-required-workflows", options[:release_ci_required_workflows]]) if options[:release_ci_required_workflows]
        arguments << "--skip-bundle-audit" if options[:release_skip_bundle_audit]
        arguments.concat(["--skip-remotes", options[:release_skip_remotes]]) if options[:release_skip_remotes]
        arguments.concat(["--required-remotes", options[:release_required_remotes]]) if options[:release_required_remotes]
        arguments << "--no-auto-floors" unless options[:release_auto_dependency_floors]
        arguments << "--validate-ci-bundles" if options[:release_validate_ci_bundles]
        arguments << "--no-accept" unless options[:accept]
        arguments << "--no-commit" unless options[:commit]
        arguments << "--no-autostash" unless options[:autostash]
        arguments << "--tag" if options[:tag]
        arguments << "--push" if options[:push]
        arguments.concat(["--jobs", options[:jobs].to_s]) if options[:jobs]
        options[:workflow_env].each { |key, value| arguments.concat(["--env", "#{key}=#{value}"]) }
        arguments
      end

      def release_target_branches(command:, config:, start_at:)
        branch_targets = BranchTargetConfig.branch_targets_for(command, config.release_target_branches)
        return branch_targets if branch_targets.empty?

        slice_branch_targets(branch_targets, start_at.branch)
      end

      def member_release_target_branches(command:, members:, config:, start_at:, branch_selection: {})
        members.each_with_object({}) do |member, memo|
          member_config = member_release_config(member: member, config: config)
          next unless member_config

          branches = if command == "template" && branch_selection.key?(member.name)
            branch_selection.fetch(member.name)
          else
            member_branch_targets(command: command, member: member, member_config: member_config, start_at: start_at)
          end
          branches = slice_branch_targets(branches, start_at.branch) if command == "template" && start_at.branch && start_at.member == member.name
          memo[member.name] = branches
        end
      end

      def member_branch_targets(command:, member:, member_config:, start_at:)
        branch_targets = BranchTargetConfig.branch_targets_for(command, member_config.release_target_branches)
        return branch_targets unless start_at.branch && start_at.member == member.name

        slice_branch_targets(branch_targets, start_at.branch)
      end

      def slice_branch_targets(branch_targets, start_branch)
        return branch_targets unless start_branch

        index = branch_targets.index(start_branch)
        raise Error, "unknown branch target #{start_branch.inspect}" unless index

        branch_targets.drop(index)
      end

      def member_release_config(member:, config:)
        BranchTargetConfig.member_release_config(member: member, config: config)
      end

      def install_order(members, config)
        by_name = members.to_h { |member| [member.name, member] }
        hinted = config.order_hints.filter_map { |name| by_name[name] }
        hinted_names = hinted.map(&:name)
        hinted + members.reject { |member| hinted_names.include?(member.name) }.sort_by(&:name)
      end

      def write_report(report, options)
        return unless options[:report]

        path = File.expand_path(options[:report], options[:root])
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, report.to_json)
      end
    end
  end
end
