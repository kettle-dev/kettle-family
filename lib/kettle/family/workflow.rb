# frozen_string_literal: true

require "monitor"
require "io/console"
require "fileutils"
require "digest"
require "json"
require "etc"
require "open3"
require "tmpdir"
require "pathname" # rubocop:disable Lint/RedundantRequireStatement -- Workflow uses Pathname directly and must load it when required standalone.
require "rbconfig"
require "shellwords"
require "bundler"
require "yaml"
require "date"
require "psych/merge"
require "kettle/dev"

module Kettle
  module Family
    class Workflow
      PreflightProgressMember = Struct.new(:name)

      DEFAULT_COMMANDS = {
        # Standalone Kettle Jem bootstraps members before its local runtime
        # graph is in the member bundle; prepared local graphs use bundle exec.
        "template" => "kettle-jem install",
        "test" => "bundle exec kettle-test",
        "lint" => "bundle exec rake rubocop_gradual",
        "docs" => "bundle exec rake yard",
        "gha-sha-pins" => "bundle exec kettle-gha-pins",
        "sync" => [
          "sh",
          "-c",
          <<~SH
            set -e
            current_branch=$(git branch --show-current)
            if [ -z "$current_branch" ]; then
              echo "kettle-family sync requires a named branch checkout" >&2
              exit 1
            fi
            default_ref=$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null || true)
            default_branch=${default_ref#origin/}
            if [ -z "$default_branch" ] || [ "$default_branch" = "$default_ref" ]; then
              default_branch=$(git remote show origin | awk '/HEAD branch:/ { print $NF; exit }')
            fi
            if [ -z "$default_branch" ]; then
              echo "could not determine origin default branch" >&2
              exit 1
            fi
            git fetch origin "$default_branch"
            if [ "$current_branch" != "$default_branch" ]; then
              git switch "$default_branch"
            fi
            git rebase "origin/$default_branch"
            if [ "$current_branch" != "$default_branch" ]; then
              git switch "$current_branch"
              git rebase "$default_branch"
            fi
          SH
        ]
      }.freeze
      TEMPLATE_AUTOSTASH_ALLOWED_DIRECTORIES = %w[lib spec test].freeze
      TEMPLATE_MANAGED_DIRTY_PATH_PATTERN = %r{(?:\A|/)(?:Gemfile\.lock|Appraisal\.root\.gemfile\.lock|\.structuredmerge/kettle-jem\.lock|gemfiles/modular/[^/]+_local\.gemfile)\z}
      PRE_TEMPLATE_BOOTSTRAP_GEMS = %w[nomono kettle-dev].freeze
      REPORTED_MEMBER_COMMANDS = %w[sync lint docs bex].freeze
      # These already render their own progress pane; only the NDJSON events are added.
      GEM_SIGNING_KEY_FILE = "gem-private_key.pem"
      EVENT_ONLY_MEMBER_COMMANDS = %w[bup bupb update-bundler gha-sha-pins].freeze

      FAMILY_ROOT_LOCAL_LOCKFILE = "Gemfile.local.lock"
      GIT_SYNC_COMMANDS = {
        "push" => [["push", %w[git push]]],
        "pull" => [["pull", %w[git pull --rebase]]],
        "up" => [["pull", %w[git pull --rebase]], ["push", %w[git push]]]
      }.freeze
      TEMPLATE_QUIET_ENV = {
        "KETTLE_JEM_QUIET" => "true",
        "KETTLE_JEM_DEBUG" => "false",
        "KETTLE_DEV_DEBUG" => "false",
        "STRUCTUREDMERGE_DEBUG" => "false",
        "DEBUG" => nil,
        "BUNDLE_QUIET" => "true",
        "BUNDLE_DEBUG" => "false",
        "BUNDLER_DEBUG" => "false",
        "BUNDLE_VERBOSE" => "false",
        "DEBUG_RESOLVER" => nil,
        "DEBUG_RESOLVER_TREE" => nil,
        "BUNDLER_DEBUG_RESOLVER" => nil,
        "BUNDLER_DEBUG_RESOLVER_TREE" => nil,
        "DEBUG_COMPACT_INDEX" => nil,
        "MOLINILLO_DEBUG" => nil,
        "BUNDLE_SILENCE_DEPRECATIONS" => "true",
        "BUNDLE_SILENCE_ROOT_WARNING" => "true",
        "BUNDLE_SUPPRESS_INSTALL_USING_MESSAGES" => "true"
      }.freeze
      RESET_LOCKFILE_HELPER = <<~RUBY
        require "bundler/inline"

        source_url = ENV.fetch("KETTLE_FAMILY_RESET_GEM_SOURCE", "https://gem.coop")
        kettle_dev_version = ENV["KETTLE_FAMILY_RESET_KETTLE_DEV_VERSION"].to_s

        gemfile(true) do
          source source_url
          if kettle_dev_version.empty?
            gem "kettle-dev"
          else
            gem "kettle-dev", kettle_dev_version
          end
        end

        load Gem.bin_path("kettle-dev", "kettle-reset")
      RUBY
      REGISTRY_WAIT_ATTEMPTS = 15
      REGISTRY_WAIT_INTERVAL_SECONDS = 15
      # Bundler's `bundle exec` boot re-resolves a stale lockfile against
      # installed gems only (zero network fetches), so a dependency published
      # after the bundle's last install makes the local solve universe
      # self-contradictory and the release child dies with Bundler's raw
      # solver failure before the release tool runs (kettle-dev/kettle-dev#93).
      RELEASE_SOLVE_FAILURE_PATTERN = /version solving has failed|Could not find compatible versions/
      RELEASE_SOLVE_FETCH_PATTERN = /^\s*Fetching /
      RELEASE_SOLVE_REMEDIATION_PHASE = "release_solve_remediate"
      RELEASE_SOLVE_REMEDIATION_MUTEX = Mutex.new
      TEMPLATE_GEMSPEC_RETRY_DELAY_SECONDS = 0.25
      # Placeholder substituted for secret-valued env keys in generated resume
      # commands (see aggregate_github_release_resume_command).
      RESUME_COMMAND_REDACTED_VALUE = "<redacted-reauthorize>"
      # Env key names whose values must never appear in printed commands.
      # Matches by name shape, not a fixed list, so future secrets plumbing
      # (new passphrase/OTP/token transports) is scrubbed by default. The
      # excluded suffixes are routing metadata an operator needs to
      # re-authorize (source/provider/broker/field NAME), never a secret.
      RESUME_COMMAND_SECRET_ENV_KEY_RE = /PASSPHRASE|PASSWORD|SECRET|TOKEN|OTP|CREDENTIAL/i
      RESUME_COMMAND_SECRET_ENV_KEY_EXCLUDE_RE = /(?:_SOURCE|_PROVIDER|_BROKER|_FIELD)\z/i
      RELEASE_START_STEP_PATTERN = /\bkettle-release\b[^\n]*?(?:--start-step(?:=|\s+)|\bstart_step=)(\d+)\b/
      README_KLOC_BADGE_PATTERN = /(\[🧮kloc-img\]:\s*https?:\/\/img\.shields\.io\/badge\/KLOC-)(\d+(?:\.\d+)?)(-[^\s]*)/

      class << self
        def release_event_resume_step(event)
          return nil unless event.is_a?(Hash)
          return parse_release_start_step(event["message"]) if event["type"] == "diagnostic" && event["blocking"] == true
          return nil unless event["status"] == "failed"
          return nil unless event["phase"] == "release" || event["type"] == "summary"
          return event["resume_step"].to_i if event["resume_step"].to_s.match?(/\A\d+\z/)

          parse_release_start_step(event["restart_hint"]) ||
            parse_release_start_step(event["error_message"]) ||
            parse_release_start_step(event["reason"])
        end

        def parse_release_start_step(text)
          match = RELEASE_START_STEP_PATTERN.match(text.to_s)
          match ? match[1].to_i : nil
        end

        def extract_release_resume_step(result)
          detected = nil
          [result.stdout, result.stderr].each do |stream|
            stream.to_s.split(/\r\n|\n|\r/).each do |line|
              event = parse_ndjson_event(line)
              step = event ? release_event_resume_step(event) : parse_release_start_step(line)
              detected = step if step
            end
          end
          detected
        end

        def parse_ndjson_event(line)
          payload = JSON.parse(line.to_s)
          (payload.is_a?(Hash) && payload["event_version"]) ? payload : nil
        rescue JSON::ParserError
          nil
        end

        def test_progress_event(line)
          return nil unless line.to_s.lstrip.start_with?("{")

          event = parse_ndjson_event(line)
          (event && event["type"] == "test_progress") ? event : nil
        end

        def strip_test_progress_events(output)
          return output if output.nil? || !output.include?('"test_progress"')

          output.each_line.reject { |line| test_progress_event(line) }.join
        end
      end

      def initialize(command:, config:, members:, family_members: nil, execute: false, accept: true, commit: true, allow_dirty: false, autostash: true, template_cleanup: true, publish: false, push: false, tag: false, start_step: nil, skip_steps: nil, fast_recovery: nil, fast_recovery_members: nil, skip_ci: false, skip_changelog: false, skip_appraisals: false, local_ci: false, continue_ci_failures: false, ci_workflows: nil, ci_time_limit: nil, ci_required_workflows: nil, skip_bundle_audit: false, skip_remotes: nil, required_remotes: nil, auto_dependency_floors: nil, validate_ci_bundles: nil, gha_sha_pins_upgrade: "patch", gha_sha_pins_check: false, gha_sha_pins_ttl_days: nil, env_overrides: {}, debug: false, verbose: false, gem_signing_password: nil, secrets_provider: nil, jobs: nil, progress_io: nil, reset_target: nil, bup_args: [], bex_args: [], start_member: nil, start_branch: nil, template_branch_selection: {}, release_state_results: nil, event_tape: nil, mise_adapter: nil, branch_overrides: {}, **options)
        @command = command
        @config = config
        @members = members
        @family_members = family_members || members
        @execute = execute
        @accept = accept
        @commit = commit
        @allow_dirty = allow_dirty
        @autostash = autostash
        @template_cleanup = template_cleanup
        @publish = publish
        @push = push
        @tag = tag
        @start_step = start_step
        @skip_steps = skip_steps
        @fast_recovery = normalize_fast_recovery(fast_recovery, publish: publish)
        if (@fast_recovery || skip_ci) && !kettle_release_command?(raw_release_command)
          raise Error, "named CI recovery requires a kettle-release publish command"
        end
        raise Error, "--skip-ci requires --publish" if skip_ci && !publish
        if @fast_recovery && (start_step || (skip_steps && !skip_steps.to_s.empty?) || skip_ci)
          raise Error, "--fast-recovery cannot be combined with --start-step, --skip-steps, or --skip-ci"
        end
        if fast_recovery_members_given?(fast_recovery_members) && !@fast_recovery
          raise Error, "--fast-recovery-members requires --fast-recovery"
        end
        @fast_recovery_members = normalize_fast_recovery_members(fast_recovery_members)
        @skip_ci = !!skip_ci
        @skip_changelog = !!skip_changelog
        @skip_appraisals = !!skip_appraisals
        @local_ci = local_ci
        @continue_ci_failures = continue_ci_failures
        @ci_workflows = validate_ci_workflows(ci_workflows)
        @ci_time_limit = validate_ci_time_limit(ci_time_limit.nil? ? config.release_ci_time_limit : ci_time_limit)
        @ci_required_workflows = validate_ci_workflows(ci_required_workflows.nil? ? config.release_ci_required_workflows : ci_required_workflows)
        @skip_bundle_audit = skip_bundle_audit
        @skip_remotes = validate_remote_list(skip_remotes, "--skip-remotes")
        @required_remotes = validate_remote_list(required_remotes.nil? ? config.release_required_remotes : required_remotes, "--required-remotes")
        @auto_dependency_floors = auto_dependency_floors.nil? ? config.release_auto_dependency_floors? : auto_dependency_floors
        @validate_ci_bundles = validate_ci_bundles.nil? ? config.release_validate_ci_bundles? : validate_ci_bundles
        @gha_sha_pins_upgrade = gha_sha_pins_upgrade
        @gha_sha_pins_check = gha_sha_pins_check
        @gha_sha_pins_ttl_days = gha_sha_pins_ttl_days.nil? ? 1.0 : gha_sha_pins_ttl_days.to_f
        @env_overrides = env_overrides
        @debug = debug
        @verbose = verbose
        @gem_signing_password = gem_signing_password
        @secrets_provider = secrets_provider || Secrets::Provider.new
        @mise_adapter = mise_adapter || Kettle::Family.mise_adapter
        @jobs = jobs
        @main_checkout_lock = Monitor.new
        @progress_io = progress_io
        @reset_target = reset_target
        @bup_args = bup_args
        @bex_args = bex_args
        @start_member = start_member
        @start_branch = start_branch
        @template_branch_selection = template_branch_selection
        @branch_overrides = branch_overrides || {}
        @release_state_results = Array(release_state_results)
        @event_tape = event_tape
        @template_commit_mutex = Mutex.new
        @template_progress_mutex = Mutex.new
      end

      def results
        if command == "release" && execute
          return with_release_secrets_broker { release_results }
        end

        # Runs first so merged feature branches are back on their default
        # branch before the branch gate and sync commands look at them.
        merged_branch_preflight = merged_branch_preflight_results
        return merged_branch_preflight if merged_branch_preflight.any? && members.empty?

        merged_branch_preflight + preflighted_results
      end

      def preflighted_results
        bundler_preflight = bundler_version_preflight_results
        return bundler_preflight unless bundler_preflight.empty?

        branch_preflight = branch_checkout_preflight_results
        return branch_preflight unless branch_preflight.empty?

        remote_preflight = remote_preflight_results
        return remote_preflight if remote_preflight.any? { |result| !result.ok? }

        # Per-member rebase preflight: members whose checkout could not be
        # synced are excluded from the command; the rest continue. All
        # failed → stop with just the rebase results.
        rebase_preflight = rebase_preflight_results
        return remote_preflight + rebase_preflight if rebase_preflight.any? && members.empty?

        remote_preflight + rebase_preflight + gated_command_results
      end

      # The command body after the family-level preflights: template's
      # worktree sync flow, the dirty-worktree gate, then the branch-target
      # or current-branch dispatch.
      def gated_command_results
        return template_with_worktree_sync_results if command == "template" && execute

        preflight = branch_checkout_dirty_preflight_results
        return preflight if preflight.any? { |result| !result.ok? }

        prompt_for_gem_signing_password if command == "release" && execute && release_signing_prompt_required?
        return preflight + branch_target_results unless config.release_target_branches.empty?
        return preflight + member_local_branch_target_results if member_local_branch_targets?

        preflight + current_branch_results(members)
      end

      private

      def release_results
        release_preflight = release_preflight_results
        return release_preflight unless release_preflight.empty?

        return branch_target_results unless config.release_target_branches.empty?
        return member_local_branch_target_results if member_local_branch_targets?

        current_branch_results(members)
      end

      def with_release_secrets_broker
        return yield unless release_secrets_broker_required?

        @release_secrets_prompter = Secrets::TerminalPrompter.for_terminal
        @release_secrets_broker = Secrets::Broker.new(provider: @secrets_provider, root: config.root, prompter: @release_secrets_prompter).start
        yield
      ensure
        @release_secrets_broker&.close
        @release_secrets_broker = nil
        @release_secrets_prompter = nil
      end

      def release_secrets_broker_required?
        execute && release_command_delegates_secrets_to_kettle_release?
      end

      attr_reader :command, :config, :members, :family_members, :execute, :accept, :commit, :allow_dirty, :autostash, :template_cleanup, :publish, :push, :tag, :start_step, :skip_steps, :fast_recovery, :fast_recovery_members, :skip_ci, :skip_changelog, :skip_appraisals, :local_ci, :continue_ci_failures, :ci_workflows, :ci_time_limit, :ci_required_workflows, :skip_bundle_audit, :skip_remotes, :required_remotes, :auto_dependency_floors, :validate_ci_bundles, :gha_sha_pins_upgrade, :gha_sha_pins_check, :gha_sha_pins_ttl_days, :env_overrides, :debug, :verbose, :jobs, :progress_io, :reset_target, :bup_args, :bex_args, :start_member, :start_branch, :release_state_results, :branch_overrides

      def template_with_worktree_sync_results
        runner = command_runner
        checkout_preflight = branch_checkout_dirty_preflight_results
        if checkout_preflight.any? { |result| !result.ok? } && !autostash
          return checkout_preflight
        end
        checkout_preflight = [] unless checkout_preflight.all?(&:ok?)

        dirty_preflight = template_dirty_worktree_preflight_results
        return checkout_preflight + dirty_preflight unless dirty_preflight.all?(&:ok?)

        sync_results, stashes = template_worktree_sync_results(runner: runner)
        unless sync_results.all?(&:ok?)
          return checkout_preflight + sync_results + restore_template_autostashes(
            stashes,
            runner: runner,
            preserve_members: template_cleanup ? [] : failed_template_members(sync_results)
          )
        end

        refreshed_members = rediscovered_selected_members(members.map(&:name))
        refreshed_members = members if refreshed_members.empty?
        workflow_results = branch_checkout_preflight_results(checked_members: refreshed_members)
        workflow_results += branch_checkout_dirty_preflight_results if workflow_results.all?(&:ok?)
        if workflow_results.all?(&:ok?)
          workflow_results += if !config.release_target_branches.empty?
            branch_target_results
          elsif member_local_branch_targets?
            member_local_branch_target_results
          else
            current_branch_results(members)
          end
        end

        failed_members = failed_template_members(workflow_results)
        rollback_results = if template_cleanup
          rollback_failed_template_worktrees(stashes, workflow_results, runner: runner)
        else
          []
        end
        restore_results = restore_template_autostashes(
          stashes,
          runner: runner,
          preserve_members: template_cleanup ? [] : failed_members
        )
        results = checkout_preflight + sync_results + workflow_results + rollback_results + restore_results
        if results.all?(&:ok?)
          suite_result = MiseTasks.materialize_managed_suite(context: {project_root: config.root})
          MiseTasks.warn_redefinitions(suite_result&.redefinitions)
          # `mise trust` requires the mise executable; spec environments and
          # minimal CI images may not have it installed. Trust is only an
          # enabler for subsequent nested mise runs, so skip when absent.
          trust_argv = @mise_adapter.trust_argv(config.root)
          if trust_argv && File.file?(File.join(config.root, "mise.toml"))
            results << runner.call(
              member: family_member, phase: "family_mise_trust",
              command: trust_argv, raw: true
            )
          end
          tooling_owner = if config_project?
            ConfigProject.member(config) if commit
          elsif family_root_bundle_commit? && File.file?(File.join(config.root, "mise.toml"))
            family_member
          end
          if results.all?(&:ok?) && tooling_owner
            results << runner.call(
              member: tooling_owner,
              phase: "commit_family_mise_tasks",
              command: ConfigProject.commit_argv(paths: ConfigProject::TOOLING_PATHS, message: "🔧 Refresh managed family mise tasks")
            )
          end
        end
        results
      end

      def template_worktree_sync_results(runner:)
        stashes = []
        results = []
        template_sync_members.each do |member|
          dirty_paths = GitStatus.dirty_paths(member.root)
          if dirty_paths.any?
            blocked_paths = template_blocking_dirty_paths(dirty_paths)
            if blocked_paths.any?
              results << template_dirty_worktree_result(member, blocked_paths)
              break
            end

            stashable_paths = template_autostashable_dirty_paths(dirty_paths)
            if stashable_paths.any?
              stash_result = runner.call(
                member: member,
                phase: "template_autostash",
                command: ["sh", "-c", template_autostash_command(member, stashable_paths)]
              )
              results << stash_result
              break unless stash_result.ok?

              stash_ref = stash_result.stdout.to_s.lines.last.to_s.strip
              if stash_ref.empty?
                results << template_sync_failure_result(member, "could not determine the temporary template autostash reference")
                break
              end
              stashes << {member: member, ref: stash_ref}
            end
          end

          upstream = git_upstream_for(member)
          next unless upstream

          results << runner.call(member: member, phase: "template_sync", command: ["git", "pull", "--rebase", "--autostash"])
          break unless results.last.ok?
        end
        [results, stashes]
      end

      def template_dirty_worktree_preflight_results
        template_sync_members.filter_map do |member|
          dirty_paths = GitStatus.dirty_paths(member.root)
          blocked_paths = template_blocking_dirty_paths(dirty_paths)
          next if blocked_paths.empty?

          template_dirty_worktree_result(member, blocked_paths)
        end
      end

      def template_blocking_dirty_paths(dirty_paths)
        return dirty_paths unless autostash

        dirty_paths.reject { |path| template_autostash_allowed_path?(path) || template_managed_dirty_path?(path) }
      end

      def template_autostashable_dirty_paths(dirty_paths)
        dirty_paths.select { |path| template_autostash_allowed_path?(path) }
      end

      def template_autostash_allowed_path?(status_line)
        path = GitStatus.path_from_status_line(status_line)
        TEMPLATE_AUTOSTASH_ALLOWED_DIRECTORIES.include?(path.split("/", 2).first)
      end

      def template_managed_dirty_path?(status_line)
        GitStatus.path_from_status_line(status_line).match?(TEMPLATE_MANAGED_DIRTY_PATH_PATTERN)
      end

      def restore_template_autostashes(stashes, runner:, preserve_members: [])
        preserve_members = Array(preserve_members).map(&:to_s)
        stashes.reverse_each.map do |stash|
          member = stash.fetch(:member)
          if preserve_members.include?(member.name.to_s)
            next template_autostash_preserved_result(member: member, ref: stash.fetch(:ref))
          end

          restore = runner.call(
            member: member,
            phase: "template_autostash_restore",
            command: ["git", "stash", "pop", stash.fetch(:ref)]
          )
          next restore if restore.ok?

          if template_generated_lockfile_restore_refusal?(member, restore)
            next runner.call(
              member: member,
              phase: "template_autostash_generated_lockfile_recovery",
              command: template_generated_lockfile_restore_command(stash)
            )
          end

          next restore if !template_generated_lockfile_only_conflict?(member)

          runner.call(
            member: member,
            phase: "template_autostash_generated_lockfile_recovery",
            command: [
              "sh", "-c",
              "set -eu; cd \"$(git rev-parse --show-toplevel)\"; " \
                "paths=$(git diff --name-only --diff-filter=U); " \
                "for path in $paths; do " \
                "case \"$path\" in " \
                "Gemfile.lock|*/Gemfile.lock|Appraisal.root.gemfile.lock|*/Appraisal.root.gemfile.lock|.structuredmerge/kettle-jem.lock|*/.structuredmerge/kettle-jem.lock) " \
                "git restore --ours -- \"$path\"; git add -- \"$path\" ;; " \
                "*) printf 'unresolved non-generated conflict: %s\\n' \"$path\" >&2; exit 1 ;; " \
                "esac; " \
                "done; " \
                "test -z \"$(git diff --name-only --diff-filter=U)\"; " \
                "git stash drop #{Shellwords.escape(stash.fetch(:ref))}"
            ]
          )
        end
      end

      def failed_template_members(results)
        results.reject(&:ok?).filter_map(&:member_name).uniq
      end

      def template_autostash_preserved_result(member:, ref:)
        CommandResult.new(
          member.name,
          "template_autostash_preserved",
          ["internal", "template-autostash-preserved"],
          member.root,
          0,
          true,
          "preserved failed template output and autostash #{ref} for debugging",
          "",
          0.0,
          true,
          "template cleanup disabled"
        )
      end

      def template_generated_lockfile_restore_refusal?(member, restore)
        output = [restore.stdout, restore.stderr].compact.join("\n")
        return false unless output.include?("would be overwritten by merge")

        dirty_paths = GitStatus.dirty_paths(member.root)
        dirty_paths.any? && dirty_paths.all? { |path| template_generated_lockfile_path?(path) }
      end

      def template_generated_lockfile_restore_command(stash)
        member = stash.fetch(:member)
        generated_paths = GitStatus.dirty_paths(member.root).filter_map do |status_line|
          path = status_line.to_s.sub(/\A.../, "").strip
          path if template_generated_lockfile_path?(status_line)
        end.uniq
        reset_commands = generated_paths.map do |path|
          escaped_path = Shellwords.escape(path)
          "if git ls-files --error-unmatch #{escaped_path} >/dev/null 2>&1; then " \
            "git restore --source=HEAD --staged --worktree -- #{escaped_path}; " \
            "else rm -f -- #{escaped_path}; fi"
        end

        [
          "sh",
          "-c",
          "set -eu; cd \"$(git rev-parse --show-toplevel)\"; " \
            "#{reset_commands.join("; ")}; git stash pop #{Shellwords.escape(stash.fetch(:ref))}"
        ]
      end

      def template_generated_lockfile_path?(status_line)
        path = GitStatus.path_from_status_line(status_line)
        [
          "Gemfile.lock",
          "Appraisal.root.gemfile.lock",
          ".structuredmerge/kettle-jem.lock"
        ].include?(path) ||
          path.end_with?("/Gemfile.lock", "/Appraisal.root.gemfile.lock", "/.structuredmerge/kettle-jem.lock")
      end

      def rollback_failed_template_worktrees(stashes, workflow_results, runner:)
        failed_members = workflow_results.reject(&:ok?).map(&:member_name).compact.uniq
        stashes.filter_map do |stash|
          member = stash.fetch(:member)
          next unless failed_members.include?(member.name)

          runner.call(
            member: member,
            phase: "template_autostash_rollback",
            command: [
              "sh", "-c",
              "paths=$(git diff --name-only; git diff --cached --name-only); " \
                "paths=$(printf '%s\\n' \"$paths\" | sed '/^\\.structuredmerge\\/kettle-jem\\.yml$/d; /^\\.kettle-jem\\.yml$/d' | sort -u); " \
                "if [ -n \"$paths\" ]; then git restore --source=HEAD --staged --worktree -- $paths; fi; " \
                "git clean -fd -e .structuredmerge/kettle-jem.yml -e .kettle-jem.yml"
            ]
          )
        end
      end

      def template_generated_lockfile_only_conflict?(member)
        stdout, _stderr, status = Open3.capture3("git", "diff", "--name-only", "--diff-filter=U", chdir: member.root)
        conflicts = stdout.lines.map(&:strip).reject(&:empty?).sort
        status.success? && !conflicts.empty? && conflicts.all? { |path| template_generated_lockfile_path?(" M #{path}") }
      end

      def template_branch_sync_results(branch_members, runner:)
        template_sync_members_for(branch_members).each_with_object([]) do |member, memo|
          next unless git_upstream_for(member)

          memo << runner.call(member: member, phase: "template_sync", command: ["git", "pull", "--rebase"])
          break memo unless memo.last.ok?
        end
      end

      def template_sync_members
        template_sync_members_for(members)
      end

      def template_sync_members_for(candidates)
        candidates.reject { |member| template_worktree_only_member?(member) }.each_with_object([]) do |member, unique_members|
          unique_members << member unless unique_members.any? { |candidate| git_root_for(candidate) == git_root_for(member) }
        end
      end

      def git_upstream_for(member)
        stdout, _stderr, status = Open3.capture3("git", "rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}", chdir: member.root)
        status.success? ? stdout.strip : nil
      end

      def template_autostash_command(member, paths)
        label = "kettle-family-template-#{member.name}-#{Process.pid}-#{Time.now.to_i}"
        pathspecs = paths.map { |path| Shellwords.escape(GitStatus.path_from_status_line(path)) }.join(" ")
        "git stash push --include-untracked --message #{Shellwords.escape(label)} -- #{pathspecs} && " \
          "ref=$(git stash list -1 --format=%gd) && " \
          "git checkout \"$ref\" -- .tool-versions 2>/dev/null || true; " \
          "for path in mise.toml .mise.toml; do " \
          "if git cat-file -e \"$ref^3:$path\" 2>/dev/null; then git show \"$ref^3:$path\" > \"$path\"; fi; " \
          "done; printf '%s\\n' \"$ref\""
      end

      def template_dirty_worktree_result(member, dirty_paths)
        stash_guidance = if autostash
          "automatic template autostash is limited to lib/, spec/, and test/ files; generated lockfiles and modular *_local.gemfile files are left in place"
        else
          "automatic template autostash is disabled"
        end
        template_sync_failure_result(
          member,
          [
            "dirty worktree blocks template sync; clean these files before retrying:",
            *dirty_paths.map { |path| "  #{GitStatus.path_from_status_line(path)}" },
            stash_guidance
          ].join("\n"),
          reason: "dirty worktree blocks template sync"
        )
      end

      def template_sync_failure_result(member, message, reason: "template sync failed")
        CommandResult.new(
          member_name: member.name,
          phase: "template_sync_preflight",
          command: ["internal", "template-sync"],
          workdir: member.root,
          status: 1,
          success: false,
          stdout: "",
          stderr: message,
          elapsed_seconds: 0.0,
          skipped: false,
          reason: reason
        )
      end

      def current_branch_results(workflow_members)
        return check_results(workflow_members) if command == "check"
        return reset_member_results(workflow_members) if command == "reset"
        return fix_remotes_results(workflow_members) if command == "fix-remotes"
        if command == "release"
          results = release_dependency_floor_reconciliation_results(workflow_members)
          return results unless results.all?(&:ok?)

          results.concat(release_member_results(workflow_members, include_family_changelog: !skip_changelog))
          return results unless explicit_monorepo_mode? && results.all?(&:ok?)

          # Per-member appends during finalization only cover members published
          # in THIS run. A resumed wave selects only the unpublished remainder,
          # so the closing aggregate must always span the full shared-version
          # cohort to contribute artifacts published by earlier interrupted
          # waves. Existing assets are skipped by kettle-gh-release, so the
          # full-cohort pass is cheap on a complete wave.
          selected_aggregate_members = aggregate_release_members(workflow_members)
          if selected_aggregate_members.any? && (!execute || publish)
            results << aggregate_monorepo_github_release(aggregate_github_release_members)
          end
          return results
        end
        return git_sync_results(workflow_members) if GIT_SYNC_COMMANDS.key?(command)
        return config_project_sync_results(workflow_members) if command == "sync"

        member_workflow_results(workflow_members)
      end

      # `sync` rebases each checkout onto its default branch; the .github
      # config project is one of those checkouts, and the root copies follow it.
      def config_project_sync_results(workflow_members)
        results = member_workflow_results(with_config_project(workflow_members))
        return results unless execute && config_project? && whole_family_selection? && results.all?(&:ok?)

        results << sync_root_result
      end

      def reset_member_results(workflow_members)
        target = normalized_reset_target
        runner = CommandRunner.new(execute: execute, accept: accept, mise_adapter: @mise_adapter)
        reporter = member_reporter(workflow_members)
        reset_members = []
        results = []
        workflow_members.each_with_object(results) do |member, memo|
          reporter&.start_member(member, steps: 1)
          reporter&.step_started(member, "reset")
          case target
          when "Gemfile.lock"
            reset_gemfile_lock(member: member, runner: runner, memo: memo)
          else
            raise Error, "reset target #{target.inspect} is not supported"
          end
          ok = memo.last&.ok? || false
          reset_members << member if ok
          reporter&.step_finished(member, "reset", ok: ok)
          reporter&.finish_member(member, success: ok)
          break memo unless ok
        end
      ensure
        commit_reset_lockfiles(reset_members, runner: runner, memo: results) if reset_members&.any?
        reporter&.finish
      end

      # Members of a monorepo share one git repository, so the reset lockfiles
      # of every successfully reset member are committed together: one commit
      # per git root rather than one per member.
      def commit_reset_lockfiles(reset_members, runner:, memo:)
        GitRoots.group(reset_members).each do |git_root, group|
          root_member = group.first.dup.tap { |member| member.root = git_root }
          paths = group.flat_map { |member| reset_lockfile_pathspecs(member, git_root) }
          commit_normalized_lockfiles(branch_members: [root_member], runner: runner, memo: memo, reason: "reset", force: true, paths: paths)
          break unless memo.last.ok?
        end
      end

      def reset_lockfile_pathspecs(member, git_root)
        relative = Pathname.new(File.realpath(member.root)).relative_path_from(Pathname.new(git_root)).to_s
        prefix = (relative == ".") ? "" : "#{relative}/"
        ["#{prefix}Gemfile.lock", "#{prefix}*.lock", "#{prefix}**/*.lock"]
      end

      def normalized_reset_target
        target = reset_target.to_s.strip
        raise Error, "reset requires TARGET" if target.empty?
        return "Gemfile.lock" if target.casecmp("Gemfile.lock").zero?

        raise Error, "reset target #{target.inspect} is not supported; supported targets: Gemfile.lock"
      end

      def member_workflow_results(workflow_members)
        return template_member_workflow_results(workflow_members) if command == "template" && execute
        return test_member_workflow_results(workflow_members) if command == "test" && execute
        return parallel_simple_member_workflow_results(workflow_members) if parallel_simple_member_command?(workflow_members)

        runner = CommandRunner.new(execute: execute, accept: accept, mise_adapter: @mise_adapter)
        bup_jobs = parallel_bup_jobs(workflow_members)
        bup_progress = start_bup_progress(workflow_members, jobs: bup_jobs)
        results = []
        completed = []
        started_members = []
        failed = nil
        runner = BupProgressRunner.new(runner, bup_progress, started_members) if bup_progress
        if %w[bup bupb update-bundler].include?(command) && release_mode_bundle_update?
          results.concat(release_pre_clean_results(runner: runner))
          return results unless results.last.nil? || results.last.ok?
        end

        update_family_root_bundle(runner: runner, memo: results) if %w[bup bupb update-bundler].include?(command)
        return results unless results.all?(&:ok?)

        results.concat(bup_bootstrap_dependency_results(workflow_members, runner: runner, memo: results, progress: bup_progress)) if %w[bup bupb update-bundler].include?(command)
        return results unless results.all?(&:ok?)

        if bup_jobs > 1
          return run_parallel_bup_members(
            workflow_members,
            bup_jobs: bup_jobs,
            bup_progress: bup_progress,
            started_members: started_members,
            completed: completed,
            results: results
          )
        end

        if command == "gha-sha-pins" && execute
          return results unless review_gha_sha_pins(workflow_members, runner: runner, memo: results)
        end
        gha_progress = (command == "gha-sha-pins") ? start_gha_sha_pins_progress(workflow_members) : nil
        sync_reporter = if REPORTED_MEMBER_COMMANDS.include?(command)
          member_reporter(workflow_members)
        elsif EVENT_ONLY_MEMBER_COMMANDS.include?(command)
          MemberReporter.build(command: command, members: workflow_members, io: nil, tape: @event_tape, execute: execute)
        end
        defer_finish = bex_commit_step? || EVENT_ONLY_MEMBER_COMMANDS.include?(command)
        workflow_members.each_with_object(results) do |member, memo|
          bup_progress&.start_member(member, total: 1, status: "starting")
          started_members << member.name unless started_members.include?(member.name)
          if command == "template" && config.normalize_lockfiles?
            normalize_lockfiles(member: member, runner: runner, memo: memo, phase: "prepare_lockfiles")
            break memo unless memo.last.ok?
          end

          if command == "template"
            prepared = prepare_template_dependencies(member: member, runner: runner, memo: memo)
            break memo if prepared == false
          end

          if %w[bupb update-bundler].include?(command) && !bupb_main_lock_bootstrap(member: member, runner: runner, memo: memo)
            failed = member.name
            bup_progress&.finish_member(member, success: false, status: "failed")
            break memo
          end

          command_text = workflow_command(member)
          gha_progress&.start_member(member, total: 1, status: "starting")
          result = reported_member_call(
            sync_reporter, runner, member,
            finish: !defer_finish,
            steps: bex_commit_step? ? 2 : 1,
            command: command_text,
            env: template_command_env,
            stdout_line_handler: (command == "gha-sha-pins") ? gha_sha_pins_event_line_handler(member) : nil
          )
          memo << result
          gha_progress&.finish_member(member, success: result.ok?, status: result.ok? ? "complete" : "failed")
          unless result.ok?
            sync_reporter&.finish_member(member, success: false) if defer_finish
            failed = member.name
            bup_progress&.finish_member(member, success: false, status: "failed")
            break memo
          end

          normalize_lockfiles(member: member, runner: runner, memo: memo, phase: "normalize_lockfiles") if command == "template"
          commit_gha_sha_pins(member: member, runner: runner, memo: memo) if command == "gha-sha-pins"
          bup_appraisal_results(member: member, runner: runner, memo: memo) if command == "bup"
          if %w[bupb update-bundler].include?(command)
            bupb_appraisal_results(member: member, runner: runner, memo: memo)
          end
          if %w[bup bupb update-bundler].include?(command) && memo.last&.ok? && validate_bundle_update_lockfile(member: member, memo: memo)
            commit_bundle_update(member: member, runner: runner, memo: memo)
          end
          commit_bex_changes(member: member, runner: runner, memo: memo, reporter: sync_reporter) if command == "bex"
          sync_reporter&.finish_member(member, success: memo.last&.ok? != false) if EVENT_ONLY_MEMBER_COMMANDS.include?(command)
          if bup_progress
            failed = member.name unless memo.last&.ok?
            bup_progress.finish_member(member, success: failed.nil?, status: failed ? "failed" : "complete")
            completed << member.name unless failed
            break memo if failed
          end
        end
        gha_progress&.finish
        results
      ensure
        sync_reporter&.finish
        if bup_progress
          failed ||= results.find { |result| !result.ok? }&.member_name
          bup_progress.finish
          remaining = workflow_members.map(&:name) - completed - Array(failed)
          unfinished = remaining & started_members
          unstarted = remaining - started_members
          bup_progress.summary("#{command} summary: completed: #{completed.join(", ")}; failed: #{failed || "-"}; unfinished: #{unfinished.join(", ")}; unstarted: #{unstarted.join(", ")}")
        end
      end

      class BupProgressRunner
        def initialize(runner, progress, started_members, mutex: Mutex.new)
          @runner = runner
          @progress = progress
          @started_members = started_members
          @mutex = mutex
        end

        def call(member:, phase:, **options)
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          @mutex.synchronize do
            @started_members << member.name unless @started_members.include?(member.name)
          end
          @progress.update(member, status: "#{phase} started")
          result = @runner.call(member: member, phase: phase, **options)
          @progress.update(member, status: "#{phase} #{result.ok? ? "ok" : "failed"} (#{format("%.1f", Process.clock_gettime(Process::CLOCK_MONOTONIC) - started)}s)")
          result
        rescue Interrupt
          @progress.update(member, status: "#{phase} interrupted (#{format("%.1f", Process.clock_gettime(Process::CLOCK_MONOTONIC) - started)}s)")
          raise
        end
      end

      def start_bup_progress(workflow_members, jobs: 1)
        return unless execute && progress_io && %w[bup bupb update-bundler].include?(command)

        WorkflowProgress.new(io: progress_io, label: command, total: workflow_members.size, jobs: jobs, members: workflow_members).tap(&:start)
      end

      def parallel_simple_member_command?(workflow_members)
        return false unless execute && workflow_members.length > 1
        return true if command == "lint"
        return distinct_git_roots?(workflow_members) if command == "docs"

        false
      end

      def parallel_simple_member_workflow_results(workflow_members)
        wave_jobs = Concurrency.wave_jobs(requested: jobs, item_count: workflow_members.length)
        return member_workflow_results_sequential_simple(workflow_members) if wave_jobs <= 1

        reporter = if REPORTED_MEMBER_COMMANDS.include?(command)
          member_reporter(workflow_members, jobs: wave_jobs)
        elsif EVENT_ONLY_MEMBER_COMMANDS.include?(command)
          MemberReporter.build(command: command, members: workflow_members, io: nil, tape: @event_tape, execute: execute)
        end
        defer_finish = EVENT_ONLY_MEMBER_COMMANDS.include?(command)
        queue = Queue.new
        workflow_members.each_with_index { |member, index| queue << [index, member] }
        ordered_results = Array.new(workflow_members.length)
        mutex = Mutex.new
        stop = false

        Array.new(wave_jobs) do
          Thread.new do # rubocop:disable ThreadSafety/NewThread -- independent lint/docs members run concurrently within the jobs cap.
            runner = CommandRunner.new(execute: execute, accept: accept, mise_adapter: @mise_adapter)
            loop do
              break if mutex.synchronize { stop }

              index, member = queue.pop(true)
              result = reported_member_call(
                reporter, runner, member,
                finish: !defer_finish,
                steps: 1,
                command: workflow_command(member),
                env: template_command_env
              )
              reporter&.finish_member(member, success: result.ok?) if defer_finish
              mutex.synchronize do
                ordered_results[index] = result
                stop = true unless result.ok?
              end
            rescue ThreadError
              break
            rescue => error
              mutex.synchronize do
                ordered_results[index] = test_worker_error_result(member, error)
                stop = true
              end
              break
            end
          end
        end.each(&:join)

        ordered_results.compact
      ensure
        reporter&.finish
      end

      def member_workflow_results_sequential_simple(workflow_members)
        runner = CommandRunner.new(execute: execute, accept: accept, mise_adapter: @mise_adapter)
        reporter = if REPORTED_MEMBER_COMMANDS.include?(command)
          member_reporter(workflow_members)
        elsif EVENT_ONLY_MEMBER_COMMANDS.include?(command)
          MemberReporter.build(command: command, members: workflow_members, io: nil, tape: @event_tape, execute: execute)
        end
        defer_finish = EVENT_ONLY_MEMBER_COMMANDS.include?(command)
        workflow_members.each_with_object([]) do |member, memo|
          result = reported_member_call(
            reporter, runner, member,
            finish: !defer_finish,
            steps: 1,
            command: workflow_command(member),
            env: template_command_env
          )
          memo << result
          reporter&.finish_member(member, success: result.ok?) if defer_finish
          break memo unless result.ok?
        end
      ensure
        reporter&.finish
      end

      def parallel_bup_jobs(workflow_members)
        return 1 unless execute && %w[bup bupb update-bundler].include?(command)
        return 1 unless distinct_git_roots?(workflow_members)

        Concurrency.network_jobs(requested: jobs, item_count: workflow_members.length)
      end

      def run_parallel_bup_members(workflow_members, bup_jobs:, bup_progress:, started_members:, completed:, results:)
        queue = Queue.new
        workflow_members.each_with_index { |member, index| queue << [index, member] }
        ordered_results = Array.new(workflow_members.length)
        mutex = Mutex.new
        stop = false

        Array.new(bup_jobs) do
          Thread.new do # rubocop:disable ThreadSafety/NewThread -- sibling-repo bundle updates run concurrently within the network-throttled jobs cap.
            base_runner = BundlerRetry::Runner.new(CommandRunner.new(execute: execute, accept: accept, mise_adapter: @mise_adapter))
            member_runner = bup_progress ? BupProgressRunner.new(base_runner, bup_progress, started_members, mutex: mutex) : base_runner
            loop do
              break if mutex.synchronize { stop }

              index, member = queue.pop(true)
              bup_progress&.start_member(member, total: 1, status: "starting")
              mutex.synchronize { started_members << member.name unless started_members.include?(member.name) }
              memo = []
              if %w[bupb update-bundler].include?(command) && !bupb_main_lock_bootstrap(member: member, runner: member_runner, memo: memo)
                bup_progress&.finish_member(member, success: false, status: "failed")
                mutex.synchronize do
                  ordered_results[index] = memo
                  stop = true
                end
                next
              end
              result = reported_member_call(
                nil, member_runner, member,
                finish: true,
                steps: 1,
                command: workflow_command(member),
                env: template_command_env
              )
              memo << result
              if result.ok?
                bup_appraisal_results(member: member, runner: member_runner, memo: memo) if command == "bup"
                bupb_appraisal_results(member: member, runner: member_runner, memo: memo) if %w[bupb update-bundler].include?(command)
                if memo.last&.ok? && validate_bundle_update_lockfile(member: member, memo: memo)
                  commit_bundle_update(member: member, runner: member_runner, memo: memo)
                end
              end
              ok = memo.all?(&:ok?)
              bup_progress&.finish_member(member, success: ok, status: ok ? "complete" : "failed")
              mutex.synchronize do
                ordered_results[index] = memo
                if ok
                  completed << member.name
                else
                  stop = true
                end
              end
            rescue ThreadError
              break
            rescue => error
              bup_progress&.finish_member(member, success: false, status: "failed")
              mutex.synchronize do
                ordered_results[index] = [test_worker_error_result(member, error)]
                stop = true
              end
              break
            end
          end
        end.each(&:join)

        results.concat(ordered_results.compact.flatten)
        results
      end

      def update_family_root_bundle(runner:, memo:)
        return unless family_root_bundle_update_required?

        root_member = family_member
        memo << runner.call(
          member: root_member,
          phase: "family_root_#{command}",
          command: family_root_workflow_command,
          env: command_env
        )
        return unless memo.last.ok?

        if family_root_bundle_commit?
          return unless validate_bundle_update_lockfile(
            member: root_member,
            memo: memo,
            phase: "family_root_bundle_update_readiness"
          )

          commit_family_root_bundle_update(member: root_member, runner: runner, memo: memo)
          return unless memo.last.ok?
        end

        update_family_root_local_bundle(runner: runner, memo: memo)
      end

      # A family root Gemfile can keep local-path resolution in its own
      # lockfile (kettle-family#145: `lockfile "Gemfile.local.lock"` when a
      # local-path switch is on). bup neutralizes those switches, so the step
      # above only refreshes the release Gemfile.lock, while everyday root
      # tasks (`mise run state`, ...) run under the root's mise env, resolve
      # local mode, and keep loading the stale local lockfile. Re-run the
      # update without the neutralizing overrides: `mise exec` applies the
      # root's own env, so it resolves exactly what those tasks resolve. The
      # local lockfile is untracked, so nothing is committed.
      def update_family_root_local_bundle(runner:, memo:)
        return unless File.file?(File.join(config.root, FAMILY_ROOT_LOCAL_LOCKFILE))
        # Without mise the root env cannot be reproduced; the run would just
        # repeat the release-mode update.
        return unless @mise_adapter&.trust_argv(config.root)

        memo << runner.call(
          member: family_member,
          phase: "family_root_#{command}_local",
          command: workflow_command,
          env: {}
        )
      end

      # A pinned `bundle update --bundler=X` is conservative: it cannot move a
      # family gem the root lockfile pins to a version release_pre_clean just
      # uninstalled (unpublished), so release-mode bupb also unlocks the
      # family gems the root locks. Same extra_gems shape as nomono bootstrap.
      def family_root_workflow_command
        return workflow_command unless %w[bupb update-bundler].include?(command)
        return workflow_command unless release_mode_bundle_update? && !config.command_for("bupb")

        pinned_bundler_update_command(extra_gems: family_gems_locked_in(config.root))
      end

      def family_gems_locked_in(root)
        lockfile = File.join(root, "Gemfile.lock")
        return [] unless File.file?(lockfile)

        locked = Kettle::Dev::LockfileReset.registry_gem_specs_from_source(File.read(lockfile)).map { |spec| spec[:name].to_s }
        family_members.map(&:name) & locked
      end

      def family_root_bundle_update_required?
        return false unless File.file?(File.join(config.root, "Gemfile"))

        family_members.none? do |member|
          Paths.same?(member.root, config.root)
        end
      end

      def family_root_bundle_commit?
        commit && config.family_mode == "monorepo"
      end

      # Sibling repositories have isolated working trees and can run their
      # tests concurrently. A monorepo's default kettle-test command normally
      # executes the shared root suite, so it is represented by one selected
      # owner instead of repeating that suite per subgem.
      def test_member_workflow_results(workflow_members)
        test_members, skipped_members = test_members_for(workflow_members)
        return [] if test_members.empty?

        return monorepo_test_worktree_results(test_members) if monorepo_test_worktrees?(test_members)

        wave_jobs = test_jobs(test_members)
        reporter = member_reporter(test_members, jobs: wave_jobs)
        queue = Queue.new
        test_members.each_with_index { |member, index| queue << [index, member] }
        ordered_results = Array.new(test_members.length)
        mutex = Mutex.new
        stop = false

        Array.new(wave_jobs) do
          Thread.new do # rubocop:disable ThreadSafety/NewThread -- sibling test suites run in isolated project roots.
            runner = CommandRunner.new(execute: execute, accept: accept, mise_adapter: @mise_adapter)
            loop do
              break if mutex.synchronize { stop }

              index, member = queue.pop(true)
              result = reported_member_call(
                reporter, runner, member,
                command: workflow_command(member),
                env: test_command_env(wave_jobs: wave_jobs)
              )
              mutex.synchronize do
                ordered_results[index] = result
                stop = true unless result.ok?
              end
            rescue ThreadError
              break
            rescue => error
              mutex.synchronize do
                ordered_results[index] = test_worker_error_result(member, error)
                stop = true
              end
              break
            end
          end
        end.each(&:join)

        results = ordered_results.compact
        return results unless results.all?(&:ok?)

        results + skipped_members.map { |member| aggregate_test_skip_result(member, owner: test_members.first) }
      ensure
        reporter&.finish
      end

      def test_members_for(workflow_members)
        return [workflow_members, []] unless aggregate_monorepo_test?(workflow_members)

        owner_name = config.test_aggregate_member.to_s.strip
        owner = workflow_members.find { |member| member.name == owner_name } || workflow_members.first
        [[owner], workflow_members - [owner]]
      end

      def aggregate_monorepo_test?(workflow_members)
        config.family_mode == "monorepo" &&
          config.test_monorepo_mode == "aggregate" &&
          workflow_members.length > 1
      end

      def monorepo_test_worktrees?(test_members)
        config.family_mode == "monorepo" &&
          config.test_monorepo_mode == "worktrees" &&
          test_members.length > 1 &&
          test_jobs(test_members) > 1
      end

      # Member-scoped monorepo suites cannot share the primary checkout: test
      # coverage, temporary files, and Bundler state are all mutable. Unlike
      # template worktrees, test worktrees intentionally discard every change.
      def monorepo_test_worktree_results(test_members)
        entries, setup_results = monorepo_test_worktree_entries(test_members)
        return setup_results unless setup_results.all?(&:ok?)

        run_monorepo_test_worktree_entries(entries).flatten
      ensure
        cleanup_monorepo_test_worktrees(entries || [])
      end

      def monorepo_test_worktree_entries(test_members)
        runner = command_runner
        control_member = monorepo_template_control_member
        entries = []
        results = []
        test_members.each do |member|
          worktree_root = monorepo_test_worktree_path(member)
          result = runner.call(
            member: control_member,
            phase: "test_member_worktree_add",
            command: ["git", "worktree", "add", "--detach", worktree_root, "HEAD"]
          )
          result.member_name = member.name
          results << result
          break unless result.ok?

          entry = {
            member: relocate_member_to_worktree(member, worktree_root, source_root: config.root),
            original_member: member,
            worktree_root: worktree_root
          }
          entries << entry
          results.concat(worktree_mise_trust_results(entry, runner: runner, phase: "test_member_worktree_mise_trust"))
          break unless results.last.ok?
        end
        [entries, results]
      end

      def monorepo_test_worktree_path(member)
        safe_member = member.name.to_s.gsub(/[^A-Za-z0-9_.-]+/, "_")
        File.join(config.root, "tmp", "kettle-family", "test-member-worktrees", safe_member, "#{Process.pid}-#{Time.now.to_i}")
      end

      def run_monorepo_test_worktree_entries(entries)
        wave_jobs = test_jobs(entries)
        reporter = member_reporter(entries.map { |entry| entry.fetch(:original_member) }, jobs: wave_jobs)
        queue = Queue.new
        entries.each_with_index { |entry, index| queue << [index, entry] }
        ordered_results = Array.new(entries.length)
        mutex = Mutex.new
        stop = false

        Array.new(wave_jobs) do
          Thread.new do # rubocop:disable ThreadSafety/NewThread -- detached worktrees isolate concurrent monorepo test suites.
            loop do
              break if mutex.synchronize { stop }

              index, entry = queue.pop(true)
              member = entry.fetch(:member)
              result = reported_member_call(
                reporter, CommandRunner.new(execute: execute, accept: accept, mise_adapter: @mise_adapter), member,
                report_as: entry.fetch(:original_member),
                command: workflow_command(member),
                env: test_command_env(wave_jobs: wave_jobs)
              )
              result.member_name = entry.fetch(:original_member).name
              mutex.synchronize do
                ordered_results[index] = [result]
                stop = true unless result.ok?
              end
            rescue ThreadError
              break
            rescue => error
              mutex.synchronize do
                ordered_results[index] = [test_worker_error_result(entry.fetch(:original_member), error)]
                stop = true
              end
              break
            end
          end
        end.each(&:join)
        ordered_results.compact
      ensure
        reporter&.finish
      end

      def cleanup_monorepo_test_worktrees(entries)
        runner = command_runner
        control_member = monorepo_template_control_member
        entries.each do |entry|
          root = entry.fetch(:worktree_root)
          next unless Dir.exist?(root)

          runner.call(member: control_member, phase: "test_member_worktree_remove", command: ["git", "worktree", "remove", "--force", root])
        end
      end

      def aggregate_test_skip_result(member, owner:)
        CommandResult.new(
          member_name: member.name,
          phase: command,
          command: workflow_command(member),
          workdir: member.root,
          status: 0,
          success: true,
          stdout: "",
          stderr: "",
          elapsed_seconds: 0.0,
          skipped: true,
          reason: "shared monorepo suite owned by #{owner.name}"
        )
      end

      def test_worker_error_result(member, error)
        CommandResult.new(
          member_name: member.name,
          phase: command,
          command: ["internal", "test-worker"],
          workdir: member.root,
          status: 1,
          success: false,
          stdout: "",
          stderr: "#{error.class}: #{error.message}\n",
          elapsed_seconds: 0.0,
          skipped: false,
          reason: error.message
        )
      end

      def test_jobs(workflow_members)
        requested = jobs || config.test_jobs
        Concurrency.wave_jobs(requested: requested, item_count: workflow_members.length)
      end

      def test_command_env(wave_jobs:)
        env = command_env
        env["TURBO_TESTS2_MAX_PROCESSES"] ||= Concurrency.test_process_ceiling(wave_jobs: wave_jobs).to_s
        env
      end

      def review_gha_sha_pins(workflow_members, runner:, memo:, env: command_env)
        return true if workflow_members.empty?

        command_text = standalone_gha_sha_pins_command(command_for("gha-sha-pins"))
        repositories = list_gha_sha_pins_members(
          workflow_members,
          runner: runner,
          memo: memo,
          env: env,
          command_text: command_text
        )
        return false unless repositories

        review_dir = File.join(config.root, "tmp", "kettle-family")
        FileUtils.mkdir_p(review_dir)
        review_path = File.join(
          review_dir,
          "gha-sha-pins-review-#{Process.pid}-#{object_id}.json"
        )
        File.write(review_path, JSON.pretty_generate("schema_version" => 1, "repositories" => repositories.uniq.sort))
        review_result = runner.call(
          member: workflow_members.first,
          phase: "gha_sha_pins_review",
          command: gha_sha_pins_command(mode: :review, input: review_path, command_text: command_text),
          env: env,
          log_path: gha_sha_pins_log_path(workflow_members.first, phase: "review")
        )
        memo << review_result
        review_result.ok?
      ensure
        File.delete(review_path) if review_path && File.file?(review_path)
      end

      def list_gha_sha_pins_members(workflow_members, runner:, memo:, env:, command_text:)
        repositories = []
        workflow_members.each do |member|
          result = runner.call(
            member: member,
            phase: "gha_sha_pins_list",
            command: gha_sha_pins_command(mode: :list, command_text: command_text),
            env: env,
            log_path: gha_sha_pins_log_path(member, phase: "list")
          )
          memo << result
          return nil unless result.ok?

          payload = JSON.parse(result.stdout.to_s)
          repositories.concat(Array(payload["repositories"]))
        rescue JSON::ParserError => error
          memo << CommandResult.new(
            member_name: member.name,
            phase: "gha_sha_pins_list",
            command: gha_sha_pins_command(mode: :list, command_text: command_text),
            workdir: member.root,
            status: 1,
            success: false,
            stdout: result&.stdout.to_s,
            stderr: "invalid kettle-gha-pins list JSON: #{error.message}",
            elapsed_seconds: 0.0,
            skipped: false,
            reason: "invalid list output",
            log_path: result&.log_path
          )
          return nil
        end
        repositories
      end

      def gha_sha_pins_log_path(member, phase:)
        safe_name = member.name.to_s.gsub(/[^A-Za-z0-9_.-]+/, "_")
        File.join(
          config.root,
          "tmp",
          "kettle-family",
          "gha-sha-pins-#{Process.pid}-#{object_id}-#{safe_name}-#{phase}.log"
        )
      end

      def template_member_workflow_results(workflow_members)
        bootstrap_results = template_member_bootstrap_results(workflow_members)
        return bootstrap_results unless bootstrap_results.all?(&:ok?)

        template_waves = template_dependency_waves(workflow_members)
        template_progress = start_template_progress(
          template_waves.flatten,
          extra_members: family_root_template? ? [FamilyRoot.member(config, family_members)] : []
        )
        results = template_waves.each_with_object([]) do |wave, memo|
          wave_results = template_results_for_wave(wave, progress: template_progress)
          memo.concat(wave_results)
          break memo unless wave_results.all?(&:ok?)
        end
        results.concat(template_family_root_results(progress: template_progress)) if results.all?(&:ok?)
        emit_template_progress_summary(results, progress: template_progress)
        bootstrap_results + results
      end

      MONOREPO_ROOT_TEMPLATE_PROFILE = "monorepo-root"
      # Members inherit the family mise env, which selects the member profile
      # and topology. mise applies that env inside `mise exec`, after anything
      # the runner passes, so the root pass clears it in-process and lets the
      # root's own kettle-jem config choose.
      FAMILY_ROOT_TEMPLATE_COMMAND = [
        "env", "-u", "KETTLE_JEM_TEMPLATE_PROFILE", "-u", "KJ_REPOSITORY_TOPOLOGY",
        "bundle", "exec", "kettle-jem", "apply", "."
      ].freeze

      # A monorepo root with its own `profile: monorepo-root` kettle-jem config
      # is templated like a member: after every member wave succeeds, on a run
      # that covers the whole family (a `--only` run leaves the root alone).
      def template_family_root_results(progress: nil)
        return [] unless family_root_template?

        root = FamilyRoot.member(config, family_members)
        total_steps = @commit ? 2 : 1
        progress&.start_member(root, total: total_steps, status: "template_root")
        command = kettle_jem_template_command?(FAMILY_ROOT_TEMPLATE_COMMAND) ? append_template_family_args(FAMILY_ROOT_TEMPLATE_COMMAND) : FAMILY_ROOT_TEMPLATE_COMMAND
        runner = BundlerRetry::Runner.new(CommandRunner.new(execute: execute, accept: accept, mise_adapter: @mise_adapter))
        memo = [
          runner.call(
            member: root,
            phase: "template_root",
            command: command,
            env: template_command_env,
            chdir: config.root,
            stdout_line_handler: template_event_line_handler(root, progress: progress)
          )
        ]
        unless memo.last.ok?
          progress&.finish_member(root, success: false, status: "failed")
          return memo
        end

        progress&.advance(root, status: @commit ? "commit_template_root" : "complete", success: true)
        commit_family_root_template_changes(root: root, runner: runner, memo: memo) if @commit
        progress&.finish_member(root, success: memo.all?(&:ok?), status: memo.all?(&:ok?) ? "complete" : "failed")
        memo
      end

      def family_root_template?
        return false unless monorepo_template? && execute
        return false unless kettle_jem_template_command?(config.template_command || DEFAULT_COMMANDS.fetch("template"))
        return false unless members.map(&:name).sort == family_members.map(&:name).sort

        family_root_kettle_jem_profile == MONOREPO_ROOT_TEMPLATE_PROFILE
      end

      def family_root_kettle_jem_profile
        path = File.join(config.root, ".structuredmerge", "kettle-jem.yml")
        return unless File.file?(path)

        data = YAML.safe_load_file(path, aliases: true)
        data.is_a?(Hash) ? data.dig("templates", "profile").to_s : nil
      rescue Psych::Exception
        nil
      end

      # Root files only: members commit their own trees, and the root
      # Gemfile.lock picks up local PATH remotes under local templating, so it
      # is left to the lockfile normalization flow.
      def family_root_template_pathspecs
        excludes = [":(exclude)Gemfile.lock"]
        members_root = Pathname.new(config.members_root).relative_path_from(Pathname.new(config.root)).to_s
        excludes << ":(exclude)#{members_root}" unless members_root == "."
        ["."] + excludes
      end

      def commit_family_root_template_changes(root:, runner:, memo:)
        pathspec = family_root_template_pathspecs.map { |path| Shellwords.escape(path) }.join(" ")
        synchronize_template_commit do
          memo << runner.call(
            member: root,
            phase: "commit_template_root",
            chdir: config.root,
            command: [
              "sh",
              "-c",
              "if [ -n \"$(git status --porcelain -- #{pathspec})\" ]; then " \
                "git add -A -- #{pathspec} && git commit -m #{Shellwords.escape(template_commit_message(root))} -- #{pathspec}; " \
                "fi"
            ],
            env: workflow_env
          )
        end
      end

      # This is the common preparation boundary for every template member,
      # regardless of whether it runs in its primary checkout, a monorepo
      # worktree, or a release-target branch worktree. Keep branch mechanics
      # outside this method so they cannot silently omit a bootstrap phase.
      def template_member_bootstrap_results(workflow_members)
        debugger_results = template_debugger_bootstrap_results(workflow_members)
        return debugger_results unless debugger_results.all?(&:ok?)

        appraisal_results = template_appraisal_bootstrap_results(workflow_members)
        return debugger_results + appraisal_results unless appraisal_results.all?(&:ok?)

        bootstrap_results = template_bootstrap_dependency_results(workflow_members)
        debugger_results + appraisal_results + bootstrap_results
      end

      def template_debugger_bootstrap_results(workflow_members)
        bootstrap = DebuggerBootstrap.new(mode: :execute)
        workflow_members.filter_map do |member|
          bootstrap.bootstrap_member(member) if bootstrap.member_needs_bootstrap?(member)
        end
      rescue => error
        [template_bootstrap_failure_result(workflow_members.first, error.message)]
      end

      def template_appraisal_bootstrap_results(workflow_members)
        bootstrap = AppraisalBootstrap.new(mode: :execute)
        workflow_members.filter_map do |member|
          bootstrap.bootstrap_member(member) if bootstrap.member_needs_bootstrap?(member)
        end
      rescue => error
        [template_bootstrap_failure_result(workflow_members.first, error.message)]
      end

      def template_results_for_wave(wave, progress:)
        return monorepo_template_worktree_wave_results(wave, progress: progress) if monorepo_template_worktrees?(wave)

        wave_jobs = template_jobs(wave)
        queue = Queue.new
        wave.each_with_index { |member, index| queue << [index, member] }
        ordered_results = Array.new(wave.length)
        mutex = Mutex.new
        stop = false
        Array.new(wave_jobs) do
          Thread.new do # rubocop:disable ThreadSafety/NewThread -- family templating intentionally runs independent members concurrently.
            loop do
              assignment = mutex.synchronize do
                next if stop

                begin
                  index, member = queue.pop(true)
                  start_template_member_progress(progress, member)
                  [index, member]
                rescue ThreadError
                  nil
                end
              end
              break unless assignment

              index, member = assignment
              member_results = template_results_for_member(member, progress: progress, progress_started: true, wave_jobs: wave_jobs)
              mutex.synchronize do
                ordered_results[index] = member_results
                stop = true unless member_results.all?(&:ok?)
              end
            rescue ThreadError
              break
            end
          end
        end.each(&:join)
        ordered_results.compact.flatten
      end

      # Templating does not publish gems or mutate sibling runtime APIs, so it
      # never needs to gate on gemspec dependency waves (unlike release). Keep
      # all independent checkouts — and all worktree-isolated monorepo members —
      # in one flat worker queue so each completed member immediately opens a
      # slot for the next. Only members sharing a mutable git checkout without
      # worktrees are serialized into separate waves.
      def template_dependency_waves(workflow_members)
        return [] if workflow_members.empty?
        return [workflow_members.dup] if monorepo_template_worktrees_enabled?

        remaining = workflow_members.dup
        [].tap do |waves|
          until remaining.empty?
            wave = remaining.group_by { |member| git_root_for(member) }.values.map(&:first)
            waves << wave
            remaining -= wave
          end
        end
      end

      # A monorepo has one mutable primary checkout, but its ready sibling
      # gems can template independently.  Run them in detached worktrees and
      # materialize only changes beneath each member root before the existing
      # serialized commit step runs in the primary checkout.
      def monorepo_template_worktree_wave_results(wave, progress:)
        entries, setup_results = monorepo_template_worktree_entries(wave)
        return setup_results unless setup_results.all?(&:ok?)

        worker_results = run_monorepo_template_worktree_entries(entries, progress: progress)
        results = []
        worker_results.each_with_index do |member_results, index|
          next unless member_results

          results.concat(member_results)
          next unless member_results.all?(&:ok?)

          entry = entries.fetch(index)
          materialized = materialize_monorepo_template_changes(entry)
          results << materialized
          next unless materialized.ok?

          commit_results = []
          commit_template_changes(member: entry.fetch(:original_member), runner: command_runner, memo: commit_results)
          results.concat(commit_results)
        end
        results
      ensure
        cleanup_monorepo_template_worktrees(entries || [])
      end

      def monorepo_template_worktrees?(wave)
        (monorepo_template_worktrees_enabled? && wave.length > 1) || monorepo_nested_template_worktree?(wave)
      end

      def monorepo_nested_template_worktree?(wave)
        return false unless execute && monorepo_template? && wave.length == 1

        member = wave.first
        nested = Paths.within?(member.root, config.root) && !Paths.same?(member.root, config.root)
        nested && !config.template_root_outputs.empty? && kettle_jem_template_command?(config.template_command || DEFAULT_COMMANDS.fetch("template"))
      end

      def monorepo_template_worktrees_enabled?
        command_text = config.template_command || DEFAULT_COMMANDS.fetch("template")
        execute && monorepo_template? && kettle_jem_template_command?(command_text) && members.length > 1 && template_jobs(members) > 1
      end

      def monorepo_template_worktree_entries(wave)
        runner = command_runner
        control_member = monorepo_template_control_member
        entries = []
        results = []
        wave.each do |member|
          worktree_root = monorepo_template_worktree_path(member)
          result = runner.call(
            member: control_member,
            phase: "template_member_worktree_add",
            command: ["git", "worktree", "add", "--detach", worktree_root, "HEAD"]
          )
          result.member_name = member.name
          results << result
          break unless result.ok?

          entry = {
            member: relocate_member_to_worktree(member, worktree_root, source_root: config.root),
            original_member: member,
            worktree_root: worktree_root
          }
          entries << entry
          prepare_monorepo_template_worktree(entry)
          results.concat(worktree_mise_trust_results(entry, runner: runner, phase: "template_member_worktree_mise_trust"))
          break unless results.last.ok?
        rescue => error
          results << template_worktree_failure_result(member, error, phase: "template_member_worktree_seed")
          break
        end
        [entries, results]
      end

      def monorepo_template_worktree_path(member)
        safe_member = member.name.to_s.gsub(/[^A-Za-z0-9_.-]+/, "_")
        File.join(config.root, "tmp", "kettle-family", "template-member-worktrees", safe_member, "#{Process.pid}-#{Time.now.to_i}")
      end

      def monorepo_template_control_member
        family_member.dup.tap { |member| member.root = config.root }
      end

      def run_monorepo_template_worktree_entries(entries, progress:)
        wave_jobs = template_jobs(entries)
        queue = Queue.new
        entries.each_with_index { |entry, index| queue << [index, entry] }
        ordered_results = Array.new(entries.length)
        mutex = Mutex.new
        stop = false
        Array.new(wave_jobs) do
          Thread.new do # rubocop:disable ThreadSafety/NewThread -- detached worktrees isolate concurrent monorepo template members.
            loop do
              assignment = mutex.synchronize do
                next if stop

                begin
                  index, entry = queue.pop(true)
                  start_template_member_progress(progress, entry.fetch(:member))
                  [index, entry]
                rescue ThreadError
                  nil
                end
              end
              break unless assignment

              index, entry = assignment
              member_results = template_results_for_member(
                entry.fetch(:member),
                progress: progress,
                progress_started: true,
                commit_changes: false,
                # Re-lock in the worker so members re-lock concurrently; the
                # serialized materialize/commit loop only commits.
                relock_lockfile: true,
                wave_jobs: wave_jobs,
                template_worktree_root: monorepo_template_allowed_paths(entry.fetch(:original_member)).empty? ? nil : entry.fetch(:worktree_root)
              )
              mutex.synchronize do
                ordered_results[index] = member_results
                stop = true unless member_results.all?(&:ok?)
              end
            rescue ThreadError
              break
            rescue => error
              mutex.synchronize do
                ordered_results[index] = [template_worktree_failure_result(entry.fetch(:original_member), error)]
                stop = true
              end
              break
            end
          end
        end.each(&:join)
        ordered_results
      end

      def materialize_monorepo_template_changes(entry)
        original_member = entry.fetch(:original_member)
        worktree_root = entry.fetch(:worktree_root)
        relative_root = monorepo_template_relative_root(original_member)
        paths = monorepo_template_worktree_changed_paths(worktree_root)
        return template_worktree_failure_result(original_member, paths, phase: "template_worktree_materialize") if paths.is_a?(String)

        allowed_paths = monorepo_template_allowed_paths(original_member, base_root: worktree_root)
        invalid_paths = paths.reject { |path| monorepo_template_path_allowed?(path, relative_root, allowed_paths) }
        unless invalid_paths.empty?
          return template_worktree_failure_result(
            original_member,
            "isolated template worker modified shared path(s): #{invalid_paths.sort.join(", ")}; only #{([relative_root] + allowed_paths).join(", ")} may be materialized",
            phase: "template_worktree_materialize"
          )
        end

        initial_state = entry[:primary_allowed_state] || entry.fetch(:primary_member_state)
        current_state = monorepo_template_allowed_state(config.root, relative_root, allowed_paths)
        changed_primary_paths = changed_monorepo_template_state_paths(initial_state, current_state)
        unless changed_primary_paths.empty?
          return template_worktree_failure_result(
            original_member,
            "primary member changed while isolated template worker ran: #{changed_primary_paths.join(", ")}",
            phase: "template_worktree_materialize"
          )
        end

        materialized_paths = (entry.fetch(:primary_changed_paths) + paths).uniq.sort
        sync_monorepo_template_paths(worktree_root, config.root, materialized_paths)
        template_worktree_success_result(
          original_member,
          phase: "template_worktree_materialize",
          stdout: "#{materialized_paths.length} path(s) materialized from isolated worktree"
        )
      rescue => error
        template_worktree_failure_result(original_member, error, phase: "template_worktree_materialize")
      end

      def prepare_monorepo_template_worktree(entry)
        original_member = entry.fetch(:original_member)
        relative_root = monorepo_template_relative_root(original_member)
        changed_paths = monorepo_template_worktree_changed_paths(config.root)
        raise Error, changed_paths if changed_paths.is_a?(String)

        allowed_paths = monorepo_template_allowed_paths(original_member)
        member_changed_paths = changed_paths.select { |path| monorepo_template_path_allowed?(path, relative_root, allowed_paths) }
        sync_monorepo_template_paths(config.root, entry.fetch(:worktree_root), member_changed_paths, rebase_lockfiles: false)
        primary_state = monorepo_template_allowed_state(config.root, relative_root, allowed_paths)
        worktree_state = monorepo_template_allowed_state(entry.fetch(:worktree_root), relative_root, allowed_paths)
        unless primary_state == worktree_state
          changed = changed_monorepo_template_state_paths(primary_state, worktree_state)
          raise Error, "isolated template worker seed differs from primary allowed paths: #{changed.join(", ")}"
        end

        entry[:primary_changed_paths] = member_changed_paths
        entry[:primary_allowed_state] = primary_state
        entry[:primary_member_state] = primary_state if allowed_paths.empty?
      end

      # `base_root` is the checkout the member ran in (an isolated worktree), defaulting to the family root.
      def monorepo_template_allowed_paths(member, base_root: nil)
        return [] unless Paths.within?(member.root, config.root) && !Paths.same?(member.root, config.root)

        outputs = (config.template_root_outputs + member_declared_root_outputs(member, base_root || config.root)).uniq
        if !outputs.empty? && !config.readme_corporate_sponsors.empty?
          outputs = (outputs + [Config::SPONSORS_PATH]).uniq
        end
        outputs
      end

      # A member's Kettle Jem run lists the repository-root files it generates in
      # `<member>/.kettle/root_outputs.yml` (`paths:` written, `removed:` deleted), so root outputs derived from
      # the member's own workflows need no hand-kept `template.root_outputs` list. Paths that neither exist nor
      # are tracked are dropped, because `git add` rejects unmatched pathspecs.
      def member_declared_root_outputs(member, base_root)
        manifest = File.join(base_root, monorepo_template_relative_root(member), Config::MEMBER_ROOT_OUTPUTS_PATH)
        return [] unless File.file?(manifest)

        data = YAML.safe_load_file(manifest, aliases: false)
        return [] unless data.is_a?(Hash)

        declared = (Array(data["paths"]) + Array(data["removed"])).map do |path|
          config.normalize_root_output(path, Config::MEMBER_ROOT_OUTPUTS_PATH)
        end.uniq
        declared.select { |path| File.exist?(File.join(base_root, path)) || root_output_tracked?(base_root, path) }
      rescue Psych::SyntaxError, Psych::DisallowedClass => error
        raise Error, "#{manifest}: #{error.message}"
      end

      def root_output_tracked?(base_root, path)
        paths = git_worktree_paths(base_root, ["ls-files", "-z", "--", path])
        paths.is_a?(Array) && !paths.empty?
      end

      def monorepo_template_path_allowed?(path, relative_root, allowed_paths)
        path == relative_root || path.start_with?("#{relative_root}/") || allowed_paths.include?(path)
      end

      def monorepo_template_allowed_state(root, relative_root, allowed_paths)
        member_state = monorepo_template_member_state(root, relative_root)
        shared_state = allowed_paths.each_with_object({}) do |allowed, state|
          paths = git_worktree_paths(root, ["ls-files", "--cached", "--others", "--exclude-standard", "-z", "--", allowed])
          raise Error, paths if paths.is_a?(String)

          paths.each { |path| state[path] = monorepo_template_path_signature(root, path) }
        end
        member_state.merge(shared_state)
      end

      def monorepo_template_relative_root(member)
        Pathname.new(member.root).relative_path_from(Pathname.new(config.root)).to_s
      end

      def monorepo_template_worktree_changed_paths(worktree_root)
        tracked_paths = monorepo_template_worktree_tracked_paths(worktree_root)
        return tracked_paths if tracked_paths.is_a?(String)

        untracked_paths = monorepo_template_worktree_untracked_paths(worktree_root)
        return untracked_paths if untracked_paths.is_a?(String)

        (tracked_paths + untracked_paths).uniq
      end

      def monorepo_template_worktree_tracked_paths(worktree_root)
        git_worktree_paths(worktree_root, %w[diff --name-only -z HEAD])
      end

      def monorepo_template_worktree_untracked_paths(worktree_root)
        git_worktree_paths(worktree_root, %w[ls-files --others --exclude-standard -z])
      end

      def monorepo_template_member_state(root, relative_root)
        paths = git_worktree_paths(root, ["ls-files", "--cached", "--others", "--exclude-standard", "-z", "--", relative_root])
        raise Error, paths if paths.is_a?(String)

        paths.to_h { |path| [path, monorepo_template_path_signature(root, path)] }
      end

      def monorepo_template_path_signature(root, path)
        full_path = File.join(root, path)
        stat = File.lstat(full_path)
        return ["symlink", File.readlink(full_path)] if stat.symlink?
        return ["file", stat.mode & 0o777, Digest::SHA256.file(full_path).hexdigest] if stat.file?

        [stat.ftype, stat.mode & 0o777]
      rescue Errno::ENOENT
        ["missing"]
      end

      def changed_monorepo_template_state_paths(before, after)
        (before.keys | after.keys).select { |path| before[path] != after[path] }.sort
      end

      def git_worktree_paths(worktree_root, arguments)
        stdout, stderr, status = Open3.capture3("git", *arguments, chdir: worktree_root)
        return stdout.split("\0").reject(&:empty?) if status.success?

        "git #{arguments.join(" ")} failed in #{worktree_root}: #{stderr.strip}"
      end

      def sync_monorepo_template_paths(source_root, destination_root, paths, rebase_lockfiles: true)
        paths.each do |path|
          source = File.join(source_root, path)
          destination = File.join(destination_root, path)
          FileUtils.rm_rf(destination)
          next unless File.exist?(source) || File.symlink?(source)

          FileUtils.mkdir_p(File.dirname(destination))
          if File.symlink?(source)
            File.symlink(File.readlink(source), destination)
          else
            FileUtils.cp_r(source, destination, preserve: true)
            rebase_lockfile_path_remotes(destination, source_dir: File.dirname(source), source_root: source_root, destination_root: destination_root) if rebase_lockfiles
          end
        end
      end

      LOCKFILE_BASENAME = /\A(?:Gemfile\.lock|gems\.locked|.+\.gemfile\.lock)\z/

      # A worker locks its bundle from inside the disposable worktree, so a
      # relative PATH remote (nomono relative_paths) is relative to the
      # worktree member, and a remote into the worktree names the worktree.
      # Re-express both from the primary checkout, so the materialized
      # lockfile equals what the same lock would write there. Absolute remotes
      # outside the worktree are left in the form Bundler wrote. Lockfiles have
      # no AST; Bundler::LockfileParser reads but cannot rewrite, and `remote:`
      # lines at two-space indent are the only source-path records, so a line
      # rewrite cannot touch anything else.
      def rebase_lockfile_path_remotes(lockfile, source_dir:, source_root:, destination_root:)
        return unless File.file?(lockfile) && File.basename(lockfile).match?(LOCKFILE_BASENAME)

        destination_dir = File.dirname(lockfile)
        source = File.read(lockfile)
        rebased = source.gsub(/^(  remote: )(.+)$/) do
          prefix = Regexp.last_match(1)
          remote = Regexp.last_match(2).strip
          next "#{prefix}#{remote}" unless Paths.local_path_remote?(remote) || remote == "."

          relative = !Pathname.new(remote).absolute?
          target = File.expand_path(remote, source_dir)
          mapped = Paths.within?(target, source_root) ? File.join(destination_root, Paths.relative(target, source_root)) : target
          next "#{prefix}#{remote}" if !relative && mapped == target

          canonical_mapped = Paths.canonical(mapped)
          "#{prefix}#{relative ? Pathname.new(canonical_mapped).relative_path_from(Pathname.new(Paths.canonical(destination_dir))) : canonical_mapped}"
        end
        File.write(lockfile, rebased) unless rebased == source
      end

      def cleanup_monorepo_template_worktrees(entries)
        runner = command_runner
        control_member = monorepo_template_control_member
        entries.each do |entry|
          root = entry.fetch(:worktree_root)
          next unless Dir.exist?(root)

          runner.call(member: control_member, phase: "template_member_worktree_remove", command: ["git", "worktree", "remove", "--force", root])
        end
      end

      def template_worktree_success_result(member, phase:, stdout:)
        CommandResult.new(
          member_name: member.name,
          phase: phase,
          command: ["internal", phase.tr("_", "-")],
          workdir: member.root,
          status: 0,
          success: true,
          stdout: stdout,
          stderr: "",
          elapsed_seconds: 0.0,
          skipped: false,
          reason: nil
        )
      end

      def template_worktree_failure_result(member, error, phase: "template_member_worktree")
        message = error.is_a?(Exception) ? "#{error.class}: #{error.message}" : error.to_s
        CommandResult.new(
          member_name: member.name,
          phase: phase,
          command: ["internal", phase.tr("_", "-")],
          workdir: member.root,
          status: 1,
          success: false,
          stdout: "",
          stderr: message,
          elapsed_seconds: 0.0,
          skipped: false,
          reason: "template member worktree failed"
        )
      end

      # Before a bundle update resolves the dependency graph, the member's
      # bootstrap must declare and lock the newest Nomono floor, otherwise the
      # generated bootstrap activates an older installed release and Bundler
      # rejects the duplicate requirement raised by the family-root floor bump.
      # This is the bup analogue of template_bootstrap_dependency_results.
      def bup_bootstrap_dependency_results(workflow_members, runner:, memo:, progress: nil)
        return [] if workflow_members.empty?

        progress&.notification("checking bootstrap dependencies")
        candidate_members = workflow_members.select { |member| nomono_bootstrap_candidate?(member) }
        return [] if candidate_members.empty?

        progress&.notification("checking latest nomono release for #{candidate_members.size} members")
        latest_nomono_version = latest_released_nomono_version
        bootstrap = NomonoBootstrap.new(
          latest_version: latest_nomono_version,
          mode: execute ? :execute : :dry_run,
          phase: "bup_bootstrap_dependencies"
        )
        candidate_members.each_with_object([]) do |member, results|
          progress&.notification("#{member.name}: checking bootstrap")
          next unless bootstrap.member_needs_bootstrap?(member)

          floor_paths = bootstrap.paths_to_update(member)
          floor_result = bootstrap.bootstrap_member(member)
          results << floor_result
          break results unless results.last.ok?

          results << runner.call(
            member: member,
            phase: "bup_bootstrap_dependencies",
            command: bootstrap_lockfile_update_command(member),
            env: bup_bootstrap_dependency_env(member)
          )
          break results unless results.last.ok?

          results << commit_bup_bootstrap(member: member, paths: floor_paths, runner: runner) if commit
          break results unless results.last.ok? || !commit
        end
      rescue => error
        [template_bootstrap_failure_result(workflow_members.first, error.message)]
      end

      def commit_bup_bootstrap(member:, paths:, runner:)
        paths = (Array(paths) + ["Gemfile.lock"]).uniq
        pathspecs = paths.map { |path| Shellwords.escape(path) }.join(" ")
        runner.call(
          member: member,
          phase: "commit_bup_bootstrap",
          command: [
            "sh",
            "-c",
            "git add -- #{pathspecs} && " \
              "if git diff --cached --quiet -- #{pathspecs}; then exit 0; fi; " \
              "git commit --only -m '🔒️ Update nomono bootstrap' -- #{pathspecs}"
          ]
        )
      end

      def bup_bootstrap_dependency_env(member)
        bundle_update_env.merge(
          # A standalone update re-resolves against the member's own bundle. The
          # member Gemfile bootstrap floor has already been bumped; here we only
          # reconcile the member lockfile for that gem, so the subsequent member
          # Gemfile.lock is not stale and the new floor resolves from the family
          # root local path instead of activating an older installed release.
          "BUNDLE_GEMFILE" => "#{member.root}/Gemfile"
        )
      end

      def template_bootstrap_dependency_results(workflow_members)
        return [] if workflow_members.empty?

        candidate_members = workflow_members.select { |member| nomono_bootstrap_candidate?(member) }
        return [] if candidate_members.empty?

        latest_nomono_version = latest_released_nomono_version
        active_nomono_version = Gem.loaded_specs["nomono"]&.version
        if active_nomono_version && active_nomono_version < latest_nomono_version
          return [template_bootstrap_failure_result(
            candidate_members.first,
            "activated nomono #{active_nomono_version} is older than latest released #{latest_nomono_version}"
          )]
        end

        bootstrap = NomonoBootstrap.new(latest_version: latest_nomono_version, mode: :execute)
        runner = CommandRunner.new(execute: execute, accept: accept, mise_adapter: @mise_adapter)
        candidate_members.each_with_object([]) do |member, memo|
          next unless bootstrap.member_needs_bootstrap?(member)

          memo << bootstrap.bootstrap_member(member)
          break memo unless memo.last.ok?

          memo << runner.call(
            member: member,
            phase: "template_bootstrap_dependencies",
            command: bootstrap_lockfile_update_command(member),
            env: template_bootstrap_dependency_env(member)
          )
          break memo unless memo.last.ok?
        end
      rescue => error
        [template_bootstrap_failure_result(workflow_members.first, error.message)]
      end

      def bootstrap_lockfile_update_command(member)
        return pinned_bundler_update_command(extra_gems: %w[nomono]) if File.file?(File.join(member.root, "Gemfile.lock"))

        %w[bundle install]
      end

      def nomono_bootstrap_candidate?(member)
        %w[Gemfile Gemfile.lock].any? do |basename|
          path = File.join(member.root, basename)
          File.file?(path) && File.read(path).include?(NomonoBootstrap::GEM_NAME)
        end
      end

      def template_bootstrap_failure_result(member, message)
        CommandResult.new(
          member.name,
          "template_bootstrap_dependencies",
          ["internal", "nomono-bootstrap"],
          member.root,
          1,
          false,
          "",
          message,
          0.0,
          false,
          "command failed"
        )
      end

      def latest_released_nomono_version
        versions = Kettle::Dev::RubyGemsVersions.fetch(NomonoBootstrap::GEM_NAME).filter_map do |entry|
          number = entry["number"] || entry[:number]
          next if number.to_s.empty?

          version = Gem::Version.new(number)
          version unless version.prerelease?
        end
        raise Error, "could not determine latest released nomono version" if versions.empty?

        versions.max
      end

      def template_bootstrap_dependency_env(member)
        env = template_bundler_update_env(template_prepare_env, member)
        # Bootstrap must evaluate the same development graph as template
        # preparation. In particular, K_JEM_TEMPLATING activates the generated
        # local sibling closure; without it, stale generated Gemfiles can make
        # Bundler look for an unreleased family gem in a registry.
        #
        # kettle-changelog is part of that normal graph. Its opt-out remains
        # available only for an explicit, known optional-dependency constraint
        # conflict; it is not a general solution for local-path resolution.
        env["KETTLE_DEV_SKIP_CHANGELOG_DEPENDENCY"] = template_bootstrap_changelog_dependency_setting
        env
      end

      def template_bootstrap_changelog_dependency_setting
        env_overrides.fetch(
          "KETTLE_DEV_SKIP_CHANGELOG_DEPENDENCY",
          ENV.fetch("KETTLE_DEV_SKIP_CHANGELOG_DEPENDENCY", "false")
        )
      end

      def template_results_for_member(member, progress: nil, progress_key: nil, progress_label: nil, progress_started: false, commit_changes: true, wave_jobs: 1, template_worktree_root: nil, relock_lockfile: commit_changes)
        progress_key ||= member.name
        progress_label ||= member.name
        start_template_member_progress(progress, member, progress_key: progress_key, progress_label: progress_label) unless progress_started
        runner = BundlerRetry::Runner.new(CommandRunner.new(execute: execute, accept: accept, mise_adapter: @mise_adapter))
        event_reporter = MemberReporter.build(command: command, members: [member], io: nil, tape: @event_tape, execute: execute)
        event_reporter&.start_member(member, steps: 1)
        [].tap do |memo|
          if config.normalize_lockfiles?
            normalize_lockfiles(member: member, runner: runner, memo: memo, phase: "prepare_lockfiles", commit_changes: commit_changes)
            emit_member_result_progress(member, memo.last, progress: progress, progress_key: progress_key, progress_label: progress_label)
            return memo unless memo.last.ok?
          end

          prepared = prepare_template_dependencies(
            member: member,
            runner: runner,
            memo: memo,
            commit_changes: commit_changes,
            wave_jobs: wave_jobs
          )
          emit_member_result_progress(member, memo.last, progress: progress, progress_key: progress_key, progress_label: progress_label) if memo.last&.phase == "prepare_template_dependencies"
          return memo if prepared == false

          if kettle_jem_template_command?(config.template_command || default_template_command(member))
            sync_member_corporate_sponsors(member)
            sync_corporate_sponsors_at(template_worktree_root, member_name: member.name) if template_worktree_root
          end

          event_reporter&.step_started(member, command)
          memo << runner.call(
            member: member,
            phase: command,
            command: workflow_command(member),
            env: template_command_env(wave_jobs: wave_jobs, member: member),
            chdir: template_worktree_root || member.root,
            stdout_line_handler: template_event_line_handler(member, progress: progress, progress_key: progress_key, progress_label: progress_label)
          )
          event_reporter&.step_finished(member, command, ok: memo.last.ok?, elapsed_seconds: memo.last.elapsed_seconds)
          emit_member_result_progress(member, memo.last, progress: progress, progress_key: progress_key, progress_label: progress_label)
          return memo unless memo.last.ok?

          normalize_lockfiles(member: member, runner: runner, memo: memo, phase: "normalize_lockfiles", commit_changes: commit_changes)
          emit_member_result_progress(member, memo.last, progress: progress, progress_key: progress_key, progress_label: progress_label)
          if relock_lockfile
            relock_template_external_path_lockfile(member: member, runner: runner, memo: memo)
            emit_member_result_progress(member, memo.last, progress: progress, progress_key: progress_key, progress_label: progress_label) if memo.last&.phase == "relock_template_lockfile"
          end
          commit_template_changes(member: member, runner: runner, memo: memo) if commit_changes
          commit_template_normalized_gemfile_lock(member: member, runner: runner, memo: memo, commit_changes: commit_changes)
          emit_member_result_progress(member, memo.last, progress: progress, progress_key: progress_key, progress_label: progress_label) if memo.last&.phase == "commit_template"
        ensure
          event_reporter&.finish_member(member, success: memo.all?(&:ok?))
          template_result = memo.find { |result| result.phase == "template" } || memo.last
          if template_result
            progress&.finish_member(
              member,
              success: memo.all?(&:ok?),
              status: template_member_finish_status(template_result),
              **template_progress_identity_options(member, progress_key, progress_label)
            )
          end
        end
      end

      def template_jobs(workflow_members)
        requested = jobs || config.template_jobs
        Concurrency.wave_jobs(requested: requested, item_count: workflow_members.length)
      end

      # Family-level Bundler gate for commands that rewrite bundles and
      # lockfiles (see BundlerVersionCheck::GATED_COMMANDS): the family runs
      # on the latest stable Bundler, or the run stops before any member is
      # touched. Plan (non-execute) runs are exempt — they mutate nothing —
      # and so are bupb / update-bundler, which are the remedy the failure
      # points at. Empty when current, and fail-open when the registry
      # cannot be consulted.
      def bundler_version_preflight_results
        return [] unless execute && BundlerVersionCheck.gated?(command)

        result = BundlerVersionCheck.call(config: config, members: members)
        result.ok? ? [] : [result]
      end

      # Returns members parked on already-merged feature branches to their
      # default branch (see MergedBranchCheck). Members blocked on an unmerged
      # or dirty feature branch are excluded; the rest continue. Plan
      # (non-execute) runs are exempt.
      def merged_branch_preflight_results
        return [] unless execute && MergedBranchCheck.gated?(command)

        results = MergedBranchCheck.call(config: config, members: members, overrides: branch_overrides)
        blocked = results.reject(&:ok?).map(&:member_name)
        @members = members.reject { |member| blocked.include?(member.name) } if blocked.any?
        results
      end

      # Family-level branch gate for commands that mutate member bundles or
      # history (see BranchCheckoutCheck::GATED_COMMANDS): every member runs
      # from a branch the family expects — its default branch, a configured
      # release/stack lane, or a --branch override — or the run stops before
      # any member is touched. Plan (non-execute) runs are exempt.
      def branch_checkout_preflight_results(checked_members: members)
        return [] unless execute && BranchCheckoutCheck.gated?(command)

        effective_env = ENV.to_h.merge(workflow_env)
        effective_env = execution_profile(template_execution_profile, effective_env) if command == "template"
        member_envs = if command == "template"
          checked_members.to_h do |member|
            [member.name, Bundler.unbundled_env.merge(template_bundler_update_env(template_prepare_env, member))]
          end
        end
        result = BranchCheckoutCheck.call(config: config, members: checked_members, overrides: branch_overrides, env: effective_env, member_envs: member_envs, mise_adapter: @mise_adapter)
        result.ok? ? [] : [result]
      end

      def remote_preflight_results
        return [] unless execute && RemoteCheck.gated?(command) && command != "release"
        return [] unless RemoteCheck.has_hosted_remotes?(members: members, config: config)

        remote_members = (GIT_SYNC_COMMANDS.key?(command) || command == "sync") ? with_config_project(members) : members
        result = RemoteCheck.call(config: config, members: remote_members, execute: true)
        (result.ok? && result.skipped) ? [] : [result]
      end

      def fix_remotes_results(workflow_members)
        RemoteCheck.fix(config: config, members: with_config_project(workflow_members), execute: execute)
      end

      # Family-level rebase gate for commands that rewrite member bundles,
      # lockfiles, or history (see RebaseCheck::GATED_COMMANDS): every member
      # checkout is synced to its upstream with git pull --rebase --autostash
      # before the command touches it. Per-member results: members whose
      # checkout could not be synced are excluded from the command here (the
      # rest continue), so one member's rebase conflict never blocks the
      # fleet. Plan (non-execute) runs are exempt. Skipped when nested inside
      # an outer kettle command that already synced (KETTLE_REBASE_NESTED).
      # Fails open for unreachable upstreams.
      def rebase_preflight_results
        return [] unless execute && RebaseCheck.gated?(command)

        # The .github config project holds the family config and root tooling
        # these commands read: sync it with the members, then refresh the
        # root copies from it.
        results = RebaseCheck.call(config: config, members: with_config_project(members), event_tape: @event_tape)
        failed = results.reject(&:ok?).map(&:member_name)
        @members = members.reject { |member| failed.include?(member.name) } if failed.any?
        results << sync_root_result if config_project? && whole_family_selection? && !failed.include?(ConfigProject.member(config).name)
        results
      end

      def check_results(workflow_members)
        results = []
        results.concat(BranchLaneAudit.new(config: config, members: workflow_members).results) unless config.branch_lanes.empty?
        branch_result = BranchCheckoutCheck.call(config: config, members: workflow_members, overrides: branch_overrides, env: ENV.to_h.merge(workflow_env))
        results << branch_result unless branch_result.ok?
        config_project_result = config_project_check_result
        results << config_project_result if config_project_result
        bundler_result = BundlerVersionCheck.call(config: config, members: workflow_members)
        results << bundler_result unless bundler_result.ok?
        remote_result = RemoteCheck.call(config: config, members: workflow_members, execute: false)
        results << remote_result unless remote_result.ok?
        reporter = member_reporter(workflow_members)
        results.concat(workflow_members.map do |member|
          reporter&.start_member(member, steps: 1)
          reporter&.step_started(member, "check")
          result = ReadinessCheck.call(member: member, config: config)
          reporter&.step_finished(member, "check", ok: result.ok?, elapsed_seconds: result.elapsed_seconds)
          reporter&.finish_member(member, success: result.ok?)
          result
        end)
        results
      ensure
        reporter&.finish
      end

      # The .github config project must be committed and in step with its
      # upstream (as of the last fetch): unpushed or uncommitted root tooling
      # and family config only exist on this machine.
      def config_project_check_result
        return unless config_project?

        project = ConfigProject.member(config)
        dirty = GitStatus.dirty_paths(project.root)
        stdout, _stderr, status = Open3.capture3("git", "rev-list", "--left-right", "--count", "@{upstream}...HEAD", chdir: project.root)
        behind, ahead = status.success? ? stdout.split.map(&:to_i) : [0, 0]
        problems = []
        problems << "uncommitted changes:\n#{dirty.join("\n")}" unless dirty.empty?
        problems << "#{ahead} unpushed commit#{"s" unless ahead == 1}" if ahead.positive?
        problems << "#{behind} commit#{"s" unless behind == 1} behind upstream" if behind.positive?
        problems << "no upstream branch" unless status.success?
        CommandResult.new(
          member_name: project.name,
          phase: "config_project_check",
          command: ["internal", "config-project-check"],
          workdir: project.root,
          status: problems.empty? ? 0 : 1,
          success: problems.empty?,
          stdout: "",
          stderr: problems.map { |problem| "#{project.name}: #{problem}" }.join("\n"),
          elapsed_seconds: 0.0,
          skipped: false,
          reason: problems.empty? ? nil : "family .github config project is not in sync"
        )
      end

      def branch_target_results
        runner = command_runner
        return branch_target_loop_results(runner) unless execute && BranchTargetConfig::BRANCH_STACK_COMMANDS.include?(command)

        original = template_current_branch(family_member)
        original = nil if original.is_a?(CommandResult)
        results = []
        begin
          results = branch_target_loop_results(runner)
        ensure
          results.concat(branch_stack_restore_results(original, runner: runner))
        end
        results
      end

      # A branch-stack command leaves the checkout on the default branch (or
      # where it started), so a later command never inherits a target lane.
      def branch_stack_restore_results(original, runner:)
        home = BranchTargetConfig.default_branch(config.root) || original
        return [] if home.nil? || template_current_branch(family_member) == home

        result = runner.call(member: family_member, phase: "branch_stack_restore", command: ["git", "checkout", home])
        result.branch = home
        [result]
      end

      def branch_target_loop_results(runner)
        selected_names = members.map(&:name)
        branch_targets.each_with_object([]) do |branch, memo|
          memo << checkout_branch_result(branch: branch, runner: runner)
          break memo unless memo.last.ok?

          branch_members = rediscovered_selected_members(selected_names)
          branch_members = members if branch_members.empty?
          dirty_paths_before = branch_generated_lockfile_dirt(branch_members)
          if command == "template" && execute
            memo.concat(template_branch_sync_results(branch_members, runner: runner))
            break memo unless memo.last&.ok?
          end
          branch_results = with_release_branch_resume_scope { current_branch_results(branch_members) }
          tag_branch_results(branch_results, branch)
          memo.concat(branch_results)

          if branch_generated_lockfile_cleanup_required?
            cleanup_branch_generated_lockfiles(
              branch_members: branch_members,
              dirty_paths_before: dirty_paths_before,
              runner: runner,
              memo: memo,
              branch: branch
            )
          end
          break memo unless memo.last&.ok?

          commit_normalized_lockfiles(branch_members: branch_members, runner: runner, memo: memo)
          tag_branch_results(memo.last(1), branch)
          break memo unless memo.last&.ok?
        end
      end

      def member_local_branch_target_results
        return release_member_local_branch_target_results if command == "release"

        target_members, current_branch_members = members.partition do |member|
          member_local_release_config(member)
        end
        results = []
        results = current_branch_results(current_branch_members) unless current_branch_members.empty?
        return results unless results.all?(&:ok?)

        target_members.each do |member|
          member_config = member_local_release_config(member)
          if template_branch_worktrees?(member_config)
            results.concat(template_config_migration_results(member: member, member_config: member_config))
            break unless results.last.nil? || results.last.ok?

            results.concat(template_branch_worktree_results(member: member, member_config: member_config))
          else
            results.concat(member_local_workflow(member: member, member_config: member_config).results)
          end
          break unless results.last&.ok?
        end
        results
      end

      # Release target branches are independent checkouts. Templating them in
      # linked worktrees avoids repeatedly switching the primary checkout and
      # allows the branch stack to use the requested template worker budget.
      def template_branch_worktree_results(member:, member_config:)
        branches = template_member_branches(member, member_config)
        return [] if branches.empty?

        entries = []
        outcomes = []
        runner = command_runner
        fetch = runner.call(member: member, phase: "template_branch_fetch", command: %w[git fetch --all --prune])
        outcomes << fetch
        if fetch.ok?
          current_branch = template_current_branch(member)
          if current_branch.is_a?(CommandResult)
            outcomes << current_branch
          else
            branches.each do |branch|
              if branch == current_branch
                entries << {branch: branch, member: member, worktree_root: nil}
                next
              end

              worktree_root = template_branch_worktree_path(member, branch)
              add = runner.call(
                member: member,
                phase: "template_worktree_add",
                command: ["git", "worktree", "add", worktree_root, branch]
              )
              add.branch = branch
              outcomes << add
              break unless add.ok?

              entry = {branch: branch, member: relocate_member_to_worktree(member, worktree_root), worktree_root: worktree_root}
              entries << entry
              trust_results = worktree_mise_trust_results(entry.merge(original_member: member), runner: runner, phase: "template_worktree_mise_trust")
              outcomes.concat(trust_results)
              break unless trust_results.all?(&:ok?)
            end

            if outcomes.all?(&:ok?)
              emit_template_event_line(member, ">", "branch worktrees #{entries.length} branches, #{template_jobs(entries)} jobs")
              progress = start_template_progress(
                entries.map { |entry| template_branch_progress_member(entry) },
                heading: "templating #{entries.length} branch worktree#{"s" unless entries.length == 1} with #{template_jobs(entries)} job#{"s" unless template_jobs(entries) == 1}:"
              )
              branch_results = template_branch_worktree_entries_results(entries, progress: progress)
              emit_template_progress_summary(branch_results, progress: progress)
              outcomes.concat(branch_results)
            end
          end
        end
        outcomes
      ensure
        outcomes&.concat(template_branch_worktree_cleanup_results(entries, runner: runner, control_member: member))
      end

      def template_member_branches(member, member_config)
        branches = @template_branch_selection.fetch(member.name) do
          BranchTargetConfig.branch_stack_for(command, member_config.release_target_branches, root: member.root)
        end
        branches = slice_branch_targets(branches, start_branch) if start_member == member.name && start_branch
        branches
      end

      # Loading a member config migrates legacy config files in place, on
      # whichever branch is checked out. Apply (and commit) that migration on
      # every branch in the stack before branch worktrees start, so no lane is
      # left dirty or out of step (issue #157).
      def template_config_migration_results(member:, member_config:)
        branches = template_member_branches(member, member_config)
        return [] if branches.empty?

        BranchStackRequirement.call(
          member: member,
          branches: branches,
          runner: command_runner,
          phase: "template_config_migration",
          message: "🔧 Migrate kettle-family config to #{Config::CANONICAL_PATH}",
          paths: Config::LEGACY_PATHS + [Config::CANONICAL_PATH, Config::SPONSORS_PATH]
        ) { |branch_member| Config.migrate!(root: branch_member.root) }
      end

      def template_branch_worktrees?(member_config)
        command == "template" && execute && !member_config&.release_target_branches.to_a.empty?
      end

      def template_worktree_only_member?(member)
        member_config = member_local_release_config(member)
        return false unless template_branch_worktrees?(member_config)

        current_branch = template_current_branch(member)
        return false if current_branch.is_a?(CommandResult)

        !template_member_branches(member, member_config).include?(current_branch)
      end

      def template_current_branch(member)
        stdout, stderr, status = Open3.capture3("git", "branch", "--show-current", chdir: member.root)
        branch = stdout.strip
        return branch if status.success? && !branch.empty?

        template_branch_failure_result(member, "could not determine current branch: #{stderr}")
      end

      def template_branch_worktree_path(member, branch)
        safe_member = member.name.to_s.gsub(/[^A-Za-z0-9_.-]+/, "_")
        safe_branch = branch.to_s.gsub(/[^A-Za-z0-9_.-]+/, "_")
        File.join(config.root, "tmp", "kettle-family", "template-worktrees", safe_member, "#{Process.pid}-#{safe_branch}")
      end

      def relocate_member_to_worktree(member, worktree_root, source_root: member.root)
        relocate = lambda do |path|
          next unless path

          relative = Pathname.new(path).relative_path_from(Pathname.new(source_root))
          File.join(worktree_root, relative)
        end
        member.dup.tap do |worktree_member|
          worktree_member.root = relocate.call(member.root)
          worktree_member.gemspec_path = relocate.call(member.gemspec_path)
          worktree_member.version_file = relocate.call(member.version_file)
          pins = worktree_mise_env_pins(source_root, worktree_root, member.root)
          worktree_member.env_pins = (member.env_pins || {}).merge(pins) unless pins.empty?
        end
      end

      MISE_ENV_ASSIGNMENT = /\A\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)\z/
      MISE_ENV_CONFIG_ROOT_VALUE = /\A"([^"]*\{\{\s*config_root\s*\}\}[^"]*)"\s*(?:#.*)?\z/

      # Mise renders `{{config_root}}` from the directory of the config file.
      # In a linked worktree that directory moves, so an `[env]` value such as
      # `{{config_root}}/../structuredmerge` would point at a path relative to
      # the worktree that does not exist. Values that stay inside the checkout
      # (e.g. `{{config_root}}/gems`) follow the worktree; values that escape
      # it are pinned to what the source checkout resolves them to.
      def worktree_mise_env_pins(source_root, worktree_root, member_root)
        source = Pathname.new(File.expand_path(source_root))
        worktree = File.expand_path(worktree_root)
        member = Pathname.new(File.expand_path(member_root))
        return {} unless member.to_s == source.to_s || member.to_s.start_with?("#{source}#{File::SEPARATOR}")

        dirs = member.ascend.take_while { |dir| dir.to_s.start_with?(source.to_s) }.reverse
        dirs.each_with_object({}) do |dir, pins|
          worktree_dir = File.join(worktree, dir.relative_path_from(source).to_s)
          %w[mise.toml .mise.toml].each do |name|
            mise_env_config_root_assignments(dir.join(name)).each do |key, template|
              # A deeper plain assignment overrides (and un-pins) the key.
              next pins.delete(key) unless template

              worktree_value = File.expand_path(template.gsub(/\{\{\s*config_root\s*\}\}/, worktree_dir))
              if worktree_value == worktree || worktree_value.start_with?("#{worktree}#{File::SEPARATOR}")
                pins.delete(key)
              else
                pins[key] = File.expand_path(template.gsub(/\{\{\s*config_root\s*\}\}/, dir.to_s))
              end
            end
          end
        end
      end

      def mise_env_config_root_assignments(path)
        return {} unless File.file?(path)

        section = nil
        File.foreach(path).each_with_object({}) do |line, assignments|
          if (header = line[/\A\s*\[([^\]]+)\]/, 1])
            section = header.strip
          elsif section == "env" && (match = MISE_ENV_ASSIGNMENT.match(line.chomp))
            assignments[match[1]] = match[2][MISE_ENV_CONFIG_ROOT_VALUE, 1]
          end
        end
      end

      # A git worktree has a distinct absolute path, and Mise deliberately
      # tracks trust by config path. Trust every active config between the
      # worktree root and the member command directory before invoking a
      # command there. This bootstrap must run raw: wrapping it in `mise exec`
      # would require the trust it is establishing. Roots are skipped when the
      # mise executable is unavailable (mise is operational glue, absent in CI).
      def worktree_mise_trust_results(entry, runner:, phase:)
        member = entry.fetch(:member)
        original_member = entry.fetch(:original_member, member)
        worktree_root = entry.fetch(:worktree_root)
        mise_config_roots_in_worktree(worktree_root, member.root).filter_map do |root|
          trust_argv = @mise_adapter.trust_argv(root)
          next unless trust_argv

          result = runner.call(
            member: member,
            phase: phase,
            command: trust_argv,
            raw: true
          )
          result.member_name = original_member.name
          result
        end
      end

      def mise_config_roots_in_worktree(worktree_root, member_root)
        root_path = Pathname.new(worktree_root).realpath
        member_path = Pathname.new(member_root).realpath
        return [] unless member_path.to_s.start_with?("#{root_path}#{File::SEPARATOR}") || member_path == root_path

        current = member_path
        roots = []
        loop do
          roots << current.to_s if %w[mise.toml .mise.toml].any? { |name| File.file?(current.join(name)) }
          break if current == root_path

          current = current.parent
        end
        roots.reverse
      rescue Errno::ENOENT
        []
      end

      def template_branch_worktree_entries_results(entries, progress: nil)
        results = template_branch_worktree_sync_results(entries)
        return results unless results.all?(&:ok?)

        # A branch worktree is a different checkout, not a different template
        # profile. Run the exact same member bootstrap boundary used by normal
        # members before any branch begins its member template body.
        bootstrap_results = template_member_bootstrap_results(entries.map { |entry| entry.fetch(:member) })
        tag_template_worktree_results(bootstrap_results, entries)
        results.concat(bootstrap_results)
        return results unless bootstrap_results.all?(&:ok?)

        wave_jobs = template_jobs(entries)
        queue = Queue.new
        entries.each_with_index { |entry, index| queue << [index, entry] }
        ordered_results = Array.new(entries.length)
        mutex = Mutex.new
        stop = false
        Array.new(wave_jobs) do
          Thread.new do # rubocop:disable ThreadSafety/NewThread -- independent branch worktrees are safe to template concurrently.
            loop do
              assignment = mutex.synchronize do
                next if stop

                begin
                  index, entry = queue.pop(true)
                  start_template_member_progress(
                    progress,
                    entry.fetch(:member),
                    progress_key: template_branch_progress_key(entry),
                    progress_label: template_branch_progress_label(entry)
                  )
                  [index, entry]
                rescue ThreadError
                  nil
                end
              end
              break unless assignment

              index, entry = assignment
              branch_results = template_branch_worktree_entry_results(entry, progress: progress, progress_started: true, wave_jobs: wave_jobs)
              mutex.synchronize do
                ordered_results[index] = branch_results
                stop = true unless branch_results.all?(&:ok?)
              end
            rescue ThreadError
              break
            end
          end
        end.each(&:join)
        results + ordered_results.compact.flatten
      end

      def template_branch_worktree_entry_results(entry, progress: nil, progress_started: false, wave_jobs: 1)
        member = entry.fetch(:member)
        branch = entry.fetch(:branch)
        # Bootstrap and upstream synchronization are deliberately performed
        # for the complete branch set before workers start. The member body is
        # the same method normal template waves invoke.
        results = template_results_for_member(
          member,
          progress: progress,
          progress_key: template_branch_progress_key(entry),
          progress_label: template_branch_progress_label(entry),
          progress_started: progress_started,
          wave_jobs: wave_jobs
        )
        tag_branch_results(results, branch)
        emit_template_event_line(member, results.all?(&:ok?) ? "." : "F", "branch #{branch}")
        results
      end

      def template_branch_progress_member(entry)
        entry.fetch(:member).dup.tap { |member| member.name = template_branch_progress_label(entry) }
      end

      def template_branch_progress_key(entry)
        template_branch_progress_label(entry)
      end

      def template_branch_progress_label(entry)
        "#{entry.fetch(:member).name}@#{entry.fetch(:branch)}"
      end

      def template_branch_worktree_sync_results(entries)
        runner = command_runner
        entries.filter_map do |entry|
          member = entry.fetch(:member)
          upstream = git_upstream_for(member)
          next unless upstream

          result = runner.call(member: member, phase: "template_branch_sync", command: ["git", "rebase", "@{upstream}"])
          result.branch = entry.fetch(:branch)
          result
        end
      end

      def tag_template_worktree_results(results, entries)
        results.each do |result|
          next unless result.workdir

          entry = entries.find { |candidate| Paths.same?(candidate.fetch(:member).root, result.workdir) }
          result.branch = entry.fetch(:branch) if entry
        end
      end

      def template_branch_worktree_cleanup_results(entries, runner:, control_member:)
        entries.filter_map do |entry|
          worktree_root = entry[:worktree_root]
          next unless worktree_root && Dir.exist?(worktree_root)

          result = runner.call(
            member: control_member,
            phase: "template_worktree_remove",
            command: ["git", "worktree", "remove", "--force", worktree_root]
          )
          result.branch = entry.fetch(:branch)
          result
        end
      end

      def template_branch_failure_result(member, message)
        CommandResult.new(
          member_name: member.name,
          phase: "template_worktree",
          command: ["internal", "template-worktree"],
          workdir: member.root,
          status: 1,
          success: false,
          stdout: "",
          stderr: message,
          elapsed_seconds: 0.0,
          skipped: false,
          reason: "template branch worktree failed"
        )
      end

      def branch_generated_lockfile_cleanup_required?
        execute && %w[test lint].include?(command)
      end

      def branch_generated_lockfile_dirt(branch_members)
        branch_members.each_with_object({}) do |member, memo|
          root = git_root_for(member)
          memo[root] ||= GitStatus.dirty_paths(root)
        end
      end

      def cleanup_branch_generated_lockfiles(branch_members:, dirty_paths_before:, runner:, memo:, branch:)
        processed_roots = []
        branch_members.each do |member|
          root = git_root_for(member)
          next if processed_roots.include?(root)

          processed_roots << root
          before = dirty_paths_before.fetch(root, []).map { |path| normalized_dirty_path(path) }
          generated_paths = GitStatus.dirty_paths(root).filter_map do |status_line|
            path = normalized_dirty_path(status_line)
            path unless before.include?(path) || !template_generated_lockfile_path?(status_line)
          end.uniq
          next if generated_paths.empty?

          result = runner.call(
            member: member,
            phase: "branch_generated_lockfile_recovery",
            command: branch_generated_lockfile_restore_command(generated_paths)
          )
          result.branch = branch if result.respond_to?(:branch=)
          memo << result
          break unless result.ok?
        end
      end

      def normalized_dirty_path(status_line)
        status_line.to_s.sub(/\A.../, "").strip
      end

      def branch_generated_lockfile_restore_command(paths)
        reset_commands = paths.map do |path|
          escaped_path = Shellwords.escape(path)
          "if git ls-files --error-unmatch #{escaped_path} >/dev/null 2>&1; then " \
            "git restore --source=HEAD --staged --worktree -- #{escaped_path}; " \
            "else rm -f -- #{escaped_path}; fi"
        end

        ["sh", "-c", "set -eu; #{reset_commands.join("; ")}"]
      end

      def release_preflight_results
        phases = release_preflight_phases
        progress = start_release_preflight_progress(phases)
        progress&.start
        preflight_member = release_preflight_progress_member
        progress&.start_member(preflight_member, total: phases.length, status: phases.first.fetch(:label))
        phases.each_with_index do |phase, index|
          label = phase.fetch(:label)
          progress&.update(preflight_member, status: label, mark: ">")
          result = send(phase.fetch(:method))
          failed = result.any? { |entry| !entry.ok? }
          progress&.advance(preflight_member, status: label, success: !failed, mark: failed ? "F" : ".")
          if failed
            progress&.finish_member(preflight_member, success: false, status: label)
            progress&.stop
            return result
          end
        end
        progress&.finish_member(preflight_member, success: true, status: "ok")
        progress&.stop
        []
      end

      def release_preflight_phases
        rebase_phase = release_rebase_required? ? {label: "upstream sync", method: :release_preflight_rebase_results} : nil
        maintenance_phase = {label: "pre-release maintenance", method: :release_preflight_maintenance_results} unless config.release_preflight_commands.empty?
        bump_phase = {label: "release version bump", method: :release_preflight_version_bump_results} unless release_state_results.empty?
        drift_phase = {label: "bootstrap dependency drift", method: :release_preflight_bootstrap_drift_results} unless config.release_drift_check_gems.empty?
        dirty_phase = {label: "branch checkout readiness", method: :release_preflight_branch_checkout_dirty_results}
        signing_phase = {label: "gem signing password", method: :release_preflight_signing_password_results}
        signing_key_phase = release_signing_key_check_required? ? {label: "gem signing key", method: :release_preflight_signing_key_results} : nil
        secrets_phase = release_secrets_authorization_required? ? {label: "secrets provider authorization", method: :release_preflight_secrets_authorization_results} : nil
        remote_phase = release_remote_check_required? ? {label: "git remote hygiene", method: :release_preflight_remote_results} : nil
        gha_sha_pins_phase = release_gha_sha_pins_preflight_required? ? {label: "GitHub Actions SHA pins", method: :release_preflight_gha_sha_pins_results} : nil

        [rebase_phase, signing_key_phase, maintenance_phase, bump_phase, drift_phase, secrets_phase, remote_phase, gha_sha_pins_phase, dirty_phase, signing_phase].compact
      end

      # Release prep rewrites CHANGELOG.md, README, docs and lockfiles, so each
      # member checkout must be at the tip of its upstream BEFORE the prep commit
      # is made; otherwise kettle-release's late trunk sync rebases that commit
      # onto new upstream changes and conflicts. Branch-stack releases (family
      # or per-member target branches) sync their own lanes and are excluded.
      def release_rebase_required?
        !release_rebase_members.empty? && config.release_target_branches.empty?
      end

      def release_rebase_members
        targets = config.member_release_target_branches
        members.select { |member| Array(targets[member.name]).empty? && GitRoots.repository?(member.root) }
      end

      def release_preflight_rebase_results
        RebaseCheck.call(config: config, members: release_rebase_members, event_tape: @event_tape).reject(&:ok?)
      end

      def release_remote_check_required?
        RemoteCheck.has_hosted_remotes?(members: members, config: config)
      end

      def release_preflight_remote_results
        result = RemoteCheck.call(config: config, members: members, execute: execute)
        result.ok? ? [] : [result]
      end

      # Family-declared pre-release maintenance hooks (release.preflight_commands
      # in the family config): run at the family root in declaration order,
      # before any other preflight phase, so maintenance that edits floors or
      # generated files lands before version/state validation. kettle-family
      # ships only the mechanism — each family declares its own commands.
      def release_preflight_maintenance_results
        config.release_preflight_commands.map do |entry|
          command_runner.call(
            member: family_member,
            phase: "release_preflight_command",
            command: entry.fetch("command"),
            env: command_env,
            raw: true
          )
        end
      end

      def release_preflight_version_bump_results
        failed_members = release_state_results.reject(&:ok?).map(&:member_name).compact.uniq
        unless failed_members.empty?
          return [release_preflight_error_result(
            "release_state",
            "Release blocked because release state could not be determined for: #{failed_members.join(", ")}. Run kettle-family state and resolve the failed probes before retrying."
          )]
        end

        bump_members = release_state_results.select do |result|
          members.any? { |member| member.name == result.member_name } && result.state["bump_release_pending"] == true
        end.map(&:member_name)
        return [] if bump_members.empty?

        [release_preflight_error_result(
          "release_version_bump",
          "Release blocked: selected member(s) require a version bump: #{bump_members.join(", ")}. Run kettle-family bump --execute patch, then rerun the release."
        )]
      end

      def release_preflight_gha_sha_pins_results
        results = []
        command_text = standalone_gha_sha_pins_command(command_for("gha-sha-pins"))
        reviewed = if release_gha_sha_pins_review_required?
          review_gha_sha_pins(members, runner: command_runner, memo: results, env: command_env)
        else
          !list_gha_sha_pins_members(
            members,
            runner: command_runner,
            memo: results,
            env: command_env,
            command_text: command_text
          ).nil?
        end
        return results unless reviewed

        members_with_gha_sha_pins(results).each do |member|
          results << command_runner.call(
            member: member,
            phase: "gha_sha_pins_check",
            command: gha_sha_pins_command(mode: :check, command_text: command_text),
            env: command_env,
            log_path: gha_sha_pins_log_path(member, phase: "check")
          )
        end
        results
      end

      def members_with_gha_sha_pins(results)
        member_names = results.each_with_object([]) do |result, names|
          next unless result.phase == "gha_sha_pins_list" && result.ok?

          payload = JSON.parse(result.stdout.to_s)
          next if Array(payload["repositories"]).empty? && Array(payload["pins"]).empty?

          names << result.member_name
        rescue JSON::ParserError
          next
        end
        members.select { |member| member_names.include?(member.name) }
      end

      # Bootstrap-managed gems (config release.drift_check.gems, default:
      # nomono) are activated by a member's own Gemfile bootstrap, while CI
      # resolves fresh bundles from the registry. When a newer published
      # version satisfies the member's declared floor but the committed lock
      # pins an older one, CI activates the newer version while the member
      # bootstrap activates the locked older one, and the wave dies mid-job
      # with a Gem::LoadError deep in a cold-start (observed 2026-10-30:
      # nomono locked 1.1.16 vs published 1.1.17 satisfying a ">= 1.1.16"
      # floor, run 40998206316). Nothing compared locked vs
      # published-satisfying versions pre-release, so this phase blocks early
      # with the remediation instead of letting CI discover the drift.
      def release_preflight_bootstrap_drift_results
        config.release_drift_check_gems.flat_map do |gem|
          members.filter_map { |member| bootstrap_dependency_drift_result(member, gem) }
        end
      end

      def bootstrap_dependency_drift_result(member, gem)
        locked = locked_bootstrap_gem_version(member, gem)
        return nil if locked.nil?

        requirement = declared_bootstrap_gem_requirement(member, gem)
        newest = newest_published_satisfying_version(gem, requirement)
        if newest.nil?
          # A registry outage must never become a false release block: treat
          # "could not consult the registry" as a skip with a diagnostic.
          warn "[kettle-family] bootstrap dependency drift check skipped for #{gem}: registry could not be consulted"
          return nil
        end
        return nil if locked >= newest

        release_preflight_error_result(
          "bootstrap_dependency_drift",
          "Release blocked: bootstrap dependency drift: #{member.name} locks #{gem} #{locked} but #{newest} satisfies its floor; " \
          "run the family template sweep or `bundle update #{gem}` in the member before releasing.",
          member: member
        )
      end

      # The version a member's committed lock pins for the gem, from the
      # registry-sourced GEM section only: a PATH or GIT pin is local-only
      # state that has no published counterpart to drift against.
      def locked_bootstrap_gem_version(member, gem)
        lockfile_path = File.join(member.root, "Gemfile.lock")
        return nil unless File.file?(lockfile_path)

        section = nil
        File.foreach(lockfile_path) do |line|
          section = line.strip unless line.match?(/\A\s/)
          next unless section == "GEM"

          match = line.match(/\A {4}#{Regexp.escape(gem)} \(([^)]+)\)\s*\z/)
          next unless match

          begin
            return Gem::Version.new(match[1])
          rescue ArgumentError
            return nil
          end
        end
        nil
      end

      # The requirement the member's Gemfile declared for the gem, read from
      # the lock's DEPENDENCIES section (Bundler records the DSL requirement
      # there verbatim). A bare declaration means "any version".
      def declared_bootstrap_gem_requirement(member, gem)
        lockfile_path = File.join(member.root, "Gemfile.lock")
        return Gem::Requirement.default unless File.file?(lockfile_path)

        section = nil
        File.foreach(lockfile_path) do |line|
          section = line.strip unless line.match?(/\A\s/)
          next unless section == "DEPENDENCIES"

          match = line.match(/\A {2}#{Regexp.escape(gem)}(?: \((.+)\))?\s*\z/)
          next unless match

          constraints = (match[1] || "").split(",").map(&:strip).reject(&:empty?)
          return Gem::Requirement.new(constraints) unless constraints.empty?

          return Gem::Requirement.default
        end
        Gem::Requirement.default
      end

      # Newest published (non-prerelease) version satisfying the requirement,
      # via the ETag-cached registry lookup shared with the rest of the
      # toolchain; nil when the registry could not be consulted.
      def newest_published_satisfying_version(gem, requirement)
        numbers = Kettle::Dev::RubyGemsVersions.published_version_numbers(gem)
        return nil if numbers.nil?

        numbers.filter_map do |number|
          Gem::Version.new(number)
        rescue ArgumentError
          nil
        end.select do |version|
          !version.prerelease? && requirement.satisfied_by?(version)
        end.max
      end

      def release_gha_sha_pins_preflight_required?
        execute && kettle_release_command?(raw_release_command)
      end

      def release_gha_sha_pins_review_required?
        release_gha_sha_pins_preflight_required? && !release_gha_sha_pins_offline_requested?
      end

      def release_gha_sha_pins_offline_requested?
        value = env_overrides.fetch(
          "KETTLE_PRE_RELEASE_GHA_SHA_PINS_OFFLINE",
          ENV.fetch("KETTLE_PRE_RELEASE_GHA_SHA_PINS_OFFLINE", "")
        )
        %w[true yes 1 on enabled].include?(value.to_s.strip.downcase)
      end

      def release_preflight_branch_checkout_dirty_results
        branch_checkout_dirty_preflight_results
      end

      def release_preflight_secrets_authorization_results
        authorize_release_secrets
        []
      rescue Error => error
        [release_preflight_error_result("secrets_provider_authorization", error.message)]
      end

      # kettle-jem gemspecs sign with ~/.ssh/gem-private_key.pem. Without it
      # `gem build` fails only after release prep (changelog, appraisals, docs,
      # lockfiles) has run and been committed, so check before any of that.
      def release_preflight_signing_key_results
        return [] if File.file?(gem_signing_key_path)

        [release_preflight_error_result(
          "gem_signing_key",
          "gem signing key not found at #{gem_signing_key_path}; restore it, or set SKIP_GEM_SIGNING=true to build unsigned"
        )]
      end

      def release_signing_key_check_required?
        execute && gem_signing_required? && members.any? { |member| default_signing_key_gemspec?(member) }
      end

      def default_signing_key_gemspec?(member)
        signed_gemspec?(member) && File.read(member.gemspec_path).include?(GEM_SIGNING_KEY_FILE)
      end

      def gem_signing_key_path
        File.join(Gem.user_home, ".ssh", GEM_SIGNING_KEY_FILE)
      end

      def release_preflight_signing_password_results
        prompt_for_gem_signing_password if release_signing_prompt_required?
        []
      rescue Error => error
        [release_preflight_error_result("gem_signing_password", error.message)]
      end

      def authorize_release_secrets
        secret = if @secrets_provider.respond_to?(:authorize!)
          @secrets_provider.authorize!
        else
          @secrets_provider.gem_signing_passphrase
        end
        @gem_signing_password = secret.to_s unless secret.to_s.empty?
        @gem_signing_password
      end

      def release_secrets_authorization_required?
        !Secrets.interactive?(@secrets_provider)
      end

      def release_preflight_error_result(phase, message, member: nil)
        # A preflight failure blocks the selected release invocation. Attribute
        # it to that invocation's first member so generated resume commands do
        # not target the synthetic family name or an unselected sibling. Phases
        # that identify a specific offending member (e.g. bootstrap dependency
        # drift) override that attribution so the resume hint targets the
        # member that needs the fix.
        member ||= members.first || family_member
        CommandResult.new(
          member_name: member.name,
          phase: phase,
          command: ["internal", phase],
          workdir: member.root,
          status: 1,
          success: false,
          stdout: "",
          stderr: message,
          elapsed_seconds: 0.0,
          skipped: false,
          reason: "release preflight failed"
        )
      end

      def branch_checkout_dirty_preflight_results
        return [] unless execute
        return [] if allow_dirty
        return [] unless branch_checkout_preflight_required?

        branch_checkout_preflight_members.each_with_object([]) do |member, results|
          dirty_paths = GitStatus.dirty_paths(member.root)
          next if dirty_paths.empty?

          if recoverable_template_lockfile_dirt?(dirty_paths)
            recover_dirty_template_lockfile_before_branch_checkout(member: member, runner: command_runner, memo: results)
            next if results.last&.ok? && GitStatus.dirty_paths(member.root).empty?
          end

          results << branch_checkout_dirty_result(member, GitStatus.dirty_paths(member.root))
        end
      end

      def recoverable_template_lockfile_dirt?(dirty_paths)
        return false unless command == "template" && config.normalize_lockfiles?
        return false unless dirty_paths.length == 1 && dirty_paths.first.end_with?(" Gemfile.lock")

        true
      end

      def recover_dirty_template_lockfile_before_branch_checkout(member:, runner:, memo:)
        if release_lockfile_has_local_path_remote?(member)
          recover_template_lockfiles(member: member, runner: runner, memo: memo, phase: "template_lockfile_recovery")
        else
          commit_normalized_lockfiles(
            branch_members: [member],
            runner: runner,
            memo: memo,
            reason: "template",
            force: true
          )
        end
      end

      def branch_checkout_preflight_required?
        !config.release_target_branches.empty? || member_local_branch_targets?
      end

      def branch_checkout_preflight_members
        members_with_targets = members.select do |member|
          member_local_release_config(member) && !template_worktree_only_member?(member)
        end
        members_with_targets = [family_member] if !config.release_target_branches.empty?
        members_with_targets
      end

      def branch_checkout_dirty_result(member, dirty_paths)
        CommandResult.new(
          member_name: member.name,
          phase: "release_checkout_preflight",
          command: ["git", "status", "--short"],
          workdir: member.root,
          status: 1,
          success: false,
          stdout: "",
          stderr: branch_checkout_dirty_message(dirty_paths),
          elapsed_seconds: 0.0,
          skipped: false,
          reason: "dirty worktree blocks release target branch checkout"
        )
      end

      def branch_checkout_dirty_message(dirty_paths)
        [
          "local changes would block release target branch checkout; commit or stash them before running kettle-family",
          *dirty_paths
        ].join("\n")
      end

      def release_member_local_branch_target_results
        target_members, current_branch_members = members.partition do |member|
          member_local_release_config(member)
        end
        results = []

        # A member with release targets must not force unrelated sibling
        # repositories through one-at-a-time release workflows. Run those
        # members through the normal release scheduler first so configured
        # waves and their worker budget remain effective.
        current_members = start_branch ? current_branch_members : members
        results.concat(current_branch_results(current_members)) unless current_members.empty?
        return results unless results.all?(&:ok?)

        target_members.each_with_object(results) do |member, memo|
          member_config = member_local_release_config(member)
          next if start_branch.nil? && BranchTargetConfig.branch_targets_for(command, member_config.release_target_branches).empty?

          memo.concat(member_local_workflow(member: member, member_config: member_config).results)
          break memo unless memo.last&.ok?
        end
      end

      def member_local_workflow(member:, member_config:)
        self.class.new(
          command: command,
          config: member_config,
          members: [member],
          family_members: family_members,
          execute: execute,
          accept: accept,
          commit: commit,
          allow_dirty: allow_dirty,
          publish: publish,
          push: push,
          tag: tag,
          start_step: start_step,
          skip_steps: skip_steps,
          fast_recovery: fast_recovery,
          fast_recovery_members: fast_recovery_members,
          skip_ci: skip_ci,
          skip_changelog: skip_changelog,
          local_ci: local_ci,
          continue_ci_failures: continue_ci_failures,
          ci_workflows: ci_workflows,
          ci_time_limit: ci_time_limit,
          ci_required_workflows: ci_required_workflows,
          skip_bundle_audit: skip_bundle_audit,
          auto_dependency_floors: auto_dependency_floors,
          gha_sha_pins_upgrade: gha_sha_pins_upgrade,
          gha_sha_pins_check: gha_sha_pins_check,
          env_overrides: env_overrides,
          gem_signing_password: @gem_signing_password,
          secrets_provider: @secrets_provider,
          jobs: jobs,
          progress_io: progress_io,
          bup_args: bup_args,
          bex_args: bex_args,
          start_member: start_member,
          start_branch: start_branch_for_member(member)
        )
      end

      def start_branch_for_member(member)
        return unless member.name == start_member

        start_branch
      end

      def release_member_results(release_members, include_family_changelog: false)
        with_probe_dispatcher do
          release_member_results_without_dispatcher(release_members, include_family_changelog: include_family_changelog)
        end
      end

      # One central poll dispatcher per release run. Every member's kettle-release
      # child asks it "is <gem> <version> visible on the mirror yet" through a
      # directory of small files, instead of each child running its own polling
      # loop. Registry traffic then comes from one schedule, and the children
      # only sleep. Children fall back to local polling when it is absent.
      def with_probe_dispatcher
        return yield unless probe_dispatcher_enabled?

        @probe_dispatch_dir = File.join(config.root, "tmp", "kettle-family", "probe-dispatch-#{Process.pid}")
        poller = Kettle::Dev::RegistryAvailability::Poller.new(
          source: Kettle::Dev::ReleaseCLI::RELEASE_VALIDATION_SOURCE,
          upstream: Kettle::Dev::ReleaseCLI::RELEASE_UPSTREAM_SOURCE,
          timeout: Integer(ENV.fetch("KETTLE_DEV_RELEASE_PROBE_TIMEOUT", "").to_s, exception: false)&.then { |value| value.positive? ? value : nil } ||
            Kettle::Dev::RegistryAvailability::Poller::DEFAULT_TIMEOUT_SECONDS
        )
        @probe_dispatcher = Kettle::Dev::ProbeDispatch::Server.new(dir: @probe_dispatch_dir, poller: poller).start
        yield
      ensure
        @probe_dispatcher&.stop
        @probe_dispatcher = nil
        FileUtils.rm_rf(@probe_dispatch_dir) if @probe_dispatch_dir
        @probe_dispatch_dir = nil
      end

      def probe_dispatcher_enabled?
        execute && publish &&
          ENV.fetch("KETTLE_DEV_RELEASE_PROBE_MODE", "index").to_s.strip.downcase != "install" &&
          release_jobs(members) > 1 &&
          probe_dispatch_available?
      end

      # A released kettle-dev that predates the dispatcher simply keeps
      # polling inside each child.
      def probe_dispatch_available?
        [Kettle::Dev::ProbeDispatch, Kettle::Dev::RegistryAvailability, Kettle::Dev::ReleaseCLI::RELEASE_VALIDATION_SOURCE].all?
      rescue NameError, LoadError
        false
      end

      def release_member_results_without_dispatcher(release_members, include_family_changelog: false)
        runner = release_command_runner
        results = []
        @release_completed_member_names = []
        @aggregate_validation_member_name = aggregate_validation_members(release_members).first&.name
        append_family_changelog_result(runner: runner, memo: results) if include_family_changelog
        return results unless results.all?(&:ok?)
        return parallel_release_member_results(release_members, results) if parallel_release_members?(release_members)

        sequential_release_member_results(release_members, results, runner: runner)
      end

      def sequential_release_member_results(release_members, initial_results, runner:)
        results = initial_results
        waves = release_waves(release_members)
        ordered_members = waves.flatten
        show_wave_markers = config.release_waves.any? && waves.length > 1
        release_progress = start_release_progress(release_members)
        @release_progress = release_progress
        begin
          waves.each_with_index do |wave, index|
            results << release_wave_result(wave, index: index, total: waves.length, jobs: 1) if show_wave_markers
            wave.each do |member|
              results.concat(release_results_for_member(member, runner: runner, wave_jobs: 1))
              break unless results.last.ok?

              append_member_github_release(member, results)
              break unless results.last.ok?

              remaining_members = ordered_members.drop(ordered_members.index(member) + 1)
              @release_completed_member_names << member.name
              append_dependency_floor_results(released_members: [member], dependent_members: remaining_members, runner: runner, memo: results)
              break unless results.last&.ok?
            end
            break unless results.last&.ok?
          end
        ensure
          emit_release_progress_summary(results, progress: release_progress)
          @release_progress = nil
        end
        results
      end

      def parallel_release_member_results(release_members, initial_results)
        return parallel_monorepo_release_member_results(release_members, initial_results) if monorepo_release_workers?

        results = initial_results.dup
        waves = release_waves(release_members)
        completed_members = []
        @release_completed_member_names = []
        release_progress = start_release_progress(release_members)
        @release_progress = release_progress
        begin
          waves.each_with_index do |wave, index|
            results << release_wave_result(wave, index: index, total: waves.length)
            wave_results = run_release_wave(wave, wave_jobs: release_jobs(wave))
            results.concat(wave_results.flatten)
            break unless wave_results.all? { |member_results| member_results.all?(&:ok?) }

            completed_members.concat(wave)
            @release_completed_member_names.concat(wave.map(&:name))
            remaining_members = release_members - completed_members
            append_dependency_floor_results(released_members: wave, dependent_members: remaining_members, runner: release_command_runner, memo: results)
            break unless results.last&.ok?
          end
        ensure
          emit_release_progress_summary(results, progress: release_progress)
          @release_progress = nil
        end
        results
      end

      ADVISORY_DB_UPDATE_COMMAND = %w[bundle audit update].freeze

      # Parallel members race to install Bundler into the shared gem dir: each
      # `bundle lock/update` auto-installs the version in its lockfile's
      # BUNDLED WITH, and `update --bundler=X` installs the newest stable.
      # Concurrent installs leave half-written gems (LoadError on
      # bundler/definition, rubygems_ext, ...). Install every needed version
      # once, serially, before the fan-out.
      def prewarm_bundlers_once(wave, wave_jobs)
        return if wave_jobs <= 1

        versions = wave.flat_map { |member| bundled_with_versions(member) }
        versions << stable_bundler_version&.to_s
        # kettle-release installs the registry's newest stable Bundler when it
        # is newer than the running one; install it here, once, instead of
        # having a member do it mid-wave.
        versions << published_bundler_version&.to_s
        versions = versions.compact.uniq - (@prewarmed_bundlers ||= [])
        versions.each { |version| ensure_bundler_installed!(version) }
        @prewarmed_bundlers.concat(versions)
      end

      # Only a missing Bundler is written into the shared gem dir (an installed
      # one is read-only for `bundle exec`/`update --bundler=X`; see #38), so
      # the wave is safe once every version is installed AND complete. Fail
      # before fan-out rather than let members race a half-installed Bundler.
      # Registry-latest stable Bundler; nil (skip) when the registry cannot be
      # consulted, matching kettle-dev's fail-open behavior.
      def published_bundler_version
        Kettle::Dev::BundlerPinning.published_stable
      rescue
        nil
      end

      def ensure_bundler_installed!(version)
        unless bundler_install_complete?(version)
          _out, err, _status = Open3.capture3("gem", "install", "bundler", "-v", version, "--no-document")
          unless bundler_install_complete?(version)
            raise Error, "Bundler #{version} is not completely installed before the parallel wave: #{err.to_s.strip}"
          end
        end
      end

      # Read gem dirs directly: under `bundle exec` (how the family itself
      # runs) `gem list`/Specification lookups are scoped to the lockfile and
      # report other Bundler versions as missing.
      def bundler_install_complete?(version)
        Array(Gem.path).any? do |base|
          File.file?(File.join(base, "specifications", "bundler-#{version}.gemspec")) &&
            %w[exe/bundle lib/bundler.rb lib/bundler/setup.rb].all? { |f| File.file?(File.join(base, "gems", "bundler-#{version}", f)) }
        end
      end

      def bundled_with_versions(member)
        Dir.glob(File.join(member.root, "**/*.lock"), File::FNM_DOTMATCH).reject { |lock| lock.match?(%r{/(vendor|node_modules|\.git)/}) }.filter_map do |lock|
          File.read(lock)[/^BUNDLED WITH\n\s+(\d[\w.]*)\s*$/, 1]
        end.uniq
      rescue SystemCallError
        []
      end

      # Concurrent `bundle audit update` runs `git pull` in the shared
      # ~/.local/share/ruby-advisory-db and fails with "cannot lock ref".
      # Update it once, serially, here; members are told to skip their own
      # (KETTLE_DEV_SKIP_AUDIT_UPDATE, ignored by kettle-dev versions that
      # predate it). Failure is only a warning.
      def update_advisory_db_once(wave, wave_jobs)
        return unless advisory_db_update_enabled?(wave_jobs)
        return if @advisory_db_updated

        @advisory_db_updated = true
        member = wave.first
        return unless member

        _out, err, status = Open3.capture3(*ADVISORY_DB_UPDATE_COMMAND, chdir: member.root)
        warn "[kettle-family] advisory database update failed (continuing): #{err.to_s.strip}" unless status.success?
      rescue SystemCallError => e
        warn "[kettle-family] advisory database update failed (continuing): #{e.message}"
      end

      def advisory_db_update_enabled?(wave_jobs)
        wave_jobs > 1 &&
          config.release_advisory_db_update? &&
          !skip_bundle_audit &&
          !%w[1 true yes].include?(ENV.fetch("KETTLE_FAMILY_SKIP_AUDIT_UPDATE", "").to_s.downcase)
      end

      def run_release_wave(wave, wave_jobs: release_jobs(wave))
        prewarm_bundlers_once(wave, wave_jobs)
        update_advisory_db_once(wave, wave_jobs)
        queue = Queue.new
        wave.each_with_index { |member, index| queue << [index, member] }
        ordered_results = Array.new(wave.length)
        mutex = Mutex.new
        stop = false
        Array.new(wave_jobs) do
          Thread.new do # rubocop:disable ThreadSafety/NewThread -- family release intentionally runs independent members concurrently.
            runner = release_command_runner
            loop do
              break if mutex.synchronize { stop }

              index, member = queue.pop(true)
              member_results = release_results_for_member(member, runner: runner, wave_jobs: wave_jobs)
              mutex.synchronize do
                ordered_results[index] = member_results
                stop = true unless member_results.all?(&:ok?)
              end
            rescue ThreadError
              break
            rescue => error
              mutex.synchronize do
                ordered_results[index] = [release_worker_error_result(member, error)]
                stop = true
              end
              break
            end
          end
        end.each(&:join)
        ordered_results.compact
      end

      def parallel_monorepo_release_member_results(release_members, initial_results)
        return dependency_monorepo_release_member_results(release_members, initial_results) if release_scheduler == "dependency"

        results = initial_results.dup
        completed_members = []
        @release_completed_member_names = []
        release_progress = start_release_progress(release_members)
        @release_progress = release_progress
        begin
          release_waves(release_members).each_with_index do |wave, index|
            results << release_wave_result(wave, index: index, total: release_waves(release_members).length)
            aggregate_members, independent_members = wave.partition { |member| aggregate_release_member?(member) }

            unless aggregate_members.empty?
              worker_results = run_monorepo_release_wave(aggregate_members, wave_jobs: release_jobs(aggregate_members))
              results.concat(worker_results.flatten)
              # Finalize published successes even when another worker failed.
              # Otherwise interruption strands registry gems without GH assets.
              successful_members = aggregate_members.select do |member|
                member_results = worker_results.flatten.select { |result| result.member_name == member.name }
                member_results.any? { |result| result.phase == "release_publish" && result.ok? } && member_results.all?(&:ok?)
              end
              finalization_results = finalize_monorepo_release_wave(successful_members)
              results.concat(finalization_results)
              break unless worker_results.all? { |member_results| member_results.all?(&:ok?) }
              break unless finalization_results.all?(&:ok?)
            end

            independent_members.each do |member|
              results.concat(release_results_for_member(member, runner: release_command_runner, wave_jobs: 1))
              break unless results.last.ok?
            end
            break unless results.last&.ok?

            completed_members.concat(wave)
            @release_completed_member_names.concat(wave.map(&:name))
            remaining_members = release_members - completed_members
            append_dependency_floor_results(released_members: wave, dependent_members: remaining_members, runner: release_command_runner, memo: results)
            break unless results.last&.ok?
          end
        ensure
          emit_release_progress_summary(results, progress: release_progress)
          @release_progress = nil
        end
        results
      end

      # "waves" (default) keeps a hard barrier between waves. "dependency"
      # keeps the same waves as structure and priority, but lets a member
      # start as soon as every selected dependency in an EARLIER wave has been
      # released, instead of waiting for the rest of its predecessors' waves.
      # Dependencies in the same or a later wave are ignored on purpose: that
      # is how configured waves break dependency cycles.
      def release_scheduler
        value = ENV.fetch("KETTLE_FAMILY_RELEASE_SCHEDULER", "").to_s.strip.downcase
        value = config.release_scheduler if value.empty?
        (value == "dependency") ? "dependency" : "waves"
      end

      # Git operations on the shared primary checkout (worktree add/remove,
      # dependency-floor commits, tag, finalize, shared push) are serialized
      # on this lock. Publishing from isolated worktrees, which is where the
      # time goes, is not.
      attr_reader :main_checkout_lock

      def dependency_gates(waves)
        wave_index = {}
        waves.each_with_index { |wave, index| wave.each { |member| wave_index[member.name] = index } }
        waves.flatten.to_h do |member|
          gates = release_dependency_names(member).select do |dependency|
            wave_index.key?(dependency) && wave_index.fetch(dependency) < wave_index.fetch(member.name)
          end
          [member.name, gates.uniq]
        end
      end

      def dependency_monorepo_release_member_results(release_members, initial_results)
        results = initial_results.dup
        waves = release_waves(release_members)
        waves.each_with_index { |wave, index| results << release_wave_result(wave, index: index, total: waves.length) }
        ordered = waves.flatten
        gates = dependency_gates(waves)
        pending = ordered.dup
        running = 0
        stopped = false
        @release_completed_member_names = []
        completed_members = []
        mutex = Mutex.new
        wakeup = ConditionVariable.new
        release_progress = start_release_progress(release_members)
        @release_progress = release_progress
        begin
          Array.new(release_jobs(release_members)) do
            Thread.new do # rubocop:disable ThreadSafety/NewThread -- members whose dependencies are released publish concurrently.
              loop do
                member = mutex.synchronize do
                  found = nil
                  until found
                    break if stopped || pending.empty?

                    found = pending.find { |candidate| gates.fetch(candidate.name).all? { |name| @release_completed_member_names.include?(name) } }
                    if found
                      pending.delete(found)
                      running += 1
                    elsif running.zero?
                      stopped = true # nothing runnable and nothing in flight: unsatisfiable gates
                    else
                      wakeup.wait(mutex)
                    end
                  end
                  found
                end
                break unless member

                member_results = begin
                  release_member_when_ready(member, completed_members: mutex.synchronize { completed_members.dup }, gates: gates)
                rescue => error
                  [release_worker_error_result(member, error)]
                end
                mutex.synchronize do
                  results.concat(member_results.flatten)
                  if member_results.flatten.all?(&:ok?)
                    @release_completed_member_names << member.name
                    completed_members << member
                  else
                    stopped = true
                  end
                  running -= 1
                  wakeup.broadcast
                end
              end
              mutex.synchronize { wakeup.broadcast }
            end
          end.each(&:join)
          unless pending.empty? || results.any? { |result| !result.ok? }
            results << release_worker_error_result(
              pending.first,
              Error.new("release dependency scheduling stalled; unreleased: #{pending.map(&:name).join(", ")}")
            )
          end
        ensure
          emit_release_progress_summary(results, progress: release_progress)
          @release_progress = nil
        end
        results
      end

      # One member's whole lifecycle once its gates are open: reconcile its
      # dependency floors (primary checkout), publish from an isolated
      # worktree, then finalize (primary checkout) so a published gem is never
      # left without its tag and GitHub assets even if a sibling fails.
      def release_member_when_ready(member, completed_members:, gates:)
        released_dependencies = completed_members.select { |done| gates.fetch(member.name).include?(done.name) }
        floor_results = []
        main_checkout_lock.synchronize do
          append_dependency_floor_results(released_members: released_dependencies, dependent_members: [member], runner: release_command_runner, memo: floor_results)
        end
        return floor_results unless floor_results.all?(&:ok?)

        unless aggregate_release_member?(member)
          return floor_results + main_checkout_lock.synchronize { release_results_for_member(member, runner: release_command_runner, wave_jobs: 1) }
        end

        worker_results = run_monorepo_release_wave([member], wave_jobs: 1).flatten
        published = worker_results.any? { |result| result.phase == "release_publish" && result.ok? } && worker_results.all?(&:ok?)
        finalization = published ? main_checkout_lock.synchronize { finalize_monorepo_release_wave([member]) } : []
        floor_results + worker_results + finalization
      end

      def run_monorepo_release_wave(members, wave_jobs: release_jobs(members))
        entries, setup_results = monorepo_release_worktree_entries(members)
        unless setup_results.all?(&:ok?)
          return setup_results.zip
        end

        worker_results = run_monorepo_release_worktree_entries(entries, wave_jobs: wave_jobs)
        materialization_results = materialize_monorepo_release_artifacts(entries, worker_results)
        worker_results.each_with_index.map do |member_results, index|
          artifact_result = materialization_results[index]
          artifact_result ? [*member_results, artifact_result] : member_results
        end
      ensure
        cleanup_monorepo_release_worktrees(entries || [])
      end

      def monorepo_release_worktree_entries(members)
        main_checkout_lock.synchronize { monorepo_release_worktree_entries_locked(members) }
      end

      def monorepo_release_worktree_entries_locked(members)
        runner = command_runner
        control_member = monorepo_release_control_member
        entries = []
        results = []
        members.each do |member|
          root = monorepo_release_worktree_path(member)
          result = runner.call(
            member: control_member,
            phase: "release_worktree_add",
            command: ["git", "worktree", "add", "--detach", root, "HEAD"]
          )
          results << result
          break unless result.ok?

          entry = {member: relocate_member_to_worktree(member, root, source_root: config.root), original_member: member, worktree_root: root}
          entries << entry
          results.concat(worktree_mise_trust_results(entry, runner: runner, phase: "release_worktree_mise_trust"))
          break unless results.last.ok?
        end
        [entries, results]
      end

      def monorepo_release_worktree_path(member)
        safe_member = member.name.to_s.gsub(/[^A-Za-z0-9_.-]+/, "_")
        File.join(config.root, "tmp", "kettle-family", "release-worktrees", safe_member, "#{Process.pid}-#{Time.now.to_i}")
      end

      def monorepo_release_control_member
        family_member.dup.tap { |member| member.root = config.root }
      end

      def run_monorepo_release_worktree_entries(entries, wave_jobs: release_jobs(entries))
        queue = Queue.new
        entries.each_with_index { |entry, index| queue << [index, entry] }
        ordered_results = Array.new(entries.length)
        mutex = Mutex.new
        stop = false
        Array.new(wave_jobs) do
          Thread.new do # rubocop:disable ThreadSafety/NewThread -- each member has an isolated detached monorepo worktree.
            loop do
              break if mutex.synchronize { stop }

              index, entry = queue.pop(true)
              member_results = release_results_for_monorepo_worktree(entry, wave_jobs: wave_jobs)
              mutex.synchronize do
                ordered_results[index] = member_results
                stop = true unless member_results.all?(&:ok?)
              end
            rescue ThreadError
              break
            rescue => error
              mutex.synchronize do
                ordered_results[index] = [release_worker_error_result(entry.fetch(:original_member), error)]
                stop = true
              end
              break
            end
          end
        end.each(&:join)
        ordered_results.compact
      end

      def release_results_for_monorepo_worktree(entry, wave_jobs: 1)
        member = entry.fetch(:member)
        original_member = entry.fetch(:original_member)
        progress = @release_progress
        progress&.start_member(original_member, total: release_phase_total(original_member), status: "check")
        [].tap do |memo|
          if skip_already_released?(original_member)
            memo << already_released_result(original_member)
            emit_member_result_progress(original_member, memo.last, progress: progress)
            return memo
          end

          internal_check_results = append_release_internal_checks(member: member, memo: memo)
          internal_check_results.each { |result| emit_member_result_progress(original_member, result, progress: progress) }
          return memo unless internal_check_results.all?(&:ok?)

          release_results = release_command_results_with_remediation(
            member: member,
            runner: release_command_runner,
            env: release_env_for_member(member, family_root: entry.fetch(:worktree_root), wave_jobs: wave_jobs).merge("KETTLE_RELEASE_FAMILY_MEMBER_PUBLISH" => "true"),
            progress: progress,
            progress_member: original_member
          )
          memo.concat(release_results)
          release_results.each { |result| emit_member_result_progress(original_member, result, progress: progress) }
        ensure
          finished_result = memo.find { |result| result.phase == release_phase } || memo.last
          progress&.finish_member(original_member, success: memo.all?(&:ok?), status: release_member_finish_status(finished_result)) if finished_result
        end
      end

      def materialize_monorepo_release_artifacts(entries, worker_results)
        entries.each_with_index.map do |entry, index|
          next unless worker_results[index]&.all?(&:ok?)

          copy_monorepo_release_artifact(entry)
        end
      end

      def copy_monorepo_release_artifact(entry)
        member = entry.fetch(:member)
        original_member = entry.fetch(:original_member)
        version = original_member.version.to_s
        source = Dir[File.join(member.root, "pkg", "#{original_member.name}-#{version}.gem")].first
        destination = File.join(original_member.root, "pkg", "#{original_member.name}-#{version}.gem")
        unless source && File.file?(source)
          return release_worker_error_result(original_member, Error.new("worker did not produce #{File.basename(destination)}"))
        end

        FileUtils.mkdir_p(File.dirname(destination))
        FileUtils.cp(source, destination)
        CommandResult.new(
          member_name: original_member.name,
          phase: "release_artifact_materialize",
          command: ["internal", "copy-release-artifact"],
          workdir: original_member.root,
          status: 0,
          success: true,
          stdout: File.basename(destination),
          stderr: "",
          elapsed_seconds: 0.0,
          skipped: false,
          reason: "copied from isolated release worktree"
        )
      rescue => error
        release_worker_error_result(original_member, error)
      end

      def cleanup_monorepo_release_worktrees(entries)
        main_checkout_lock.synchronize { cleanup_monorepo_release_worktrees_locked(entries) }
      end

      def cleanup_monorepo_release_worktrees_locked(entries)
        runner = command_runner
        control_member = monorepo_release_control_member
        entries.each do |entry|
          root = entry.fetch(:worktree_root)
          next unless Dir.exist?(root)

          runner.call(member: control_member, phase: "release_worktree_remove", command: ["git", "worktree", "remove", "--force", root])
        end
      end

      def finalize_monorepo_release_wave(members)
        runner = release_command_runner
        results = []
        members.each do |member|
          results << ensure_monorepo_release_tag(member, runner: runner)
          break unless results.last.ok?

          finalize_event_state = {}
          finalize_result = runner.call(
            member: member,
            phase: "release_finalize",
            command: release_command_for(member),
            env: release_env_for_member(member).merge("KETTLE_RELEASE_FAMILY_MEMBER_FINALIZE" => "true"),
            interactive: release_command_interactive?,
            stdout_line_handler: release_event_line_handler(member, progress: @release_progress, state: finalize_event_state),
            log_path: release_command_log_path(member, "release_finalize"),
            passthrough_output: release_command_passthrough_output?
          )
          finalize_result.resume_step = finalize_event_state[:failed_step] || self.class.extract_release_resume_step(finalize_result) unless finalize_result.ok?
          results << finalize_result
          break unless results.last.ok?

          results << runner.call(
            member: monorepo_release_control_member,
            phase: "release_shared_push",
            command: config.release_push_command
          )
          break unless results.last.ok?

          append_member_github_release(member, results)
          break unless results.last.ok?
        end
        results
      end

      def append_member_github_release(member, results)
        return unless execute && publish && aggregate_monorepo_github_release? && aggregate_release_member?(member)

        # Existing assets are retained by kettle-gh-release. Only contribute
        # this successfully published member, never a merely built future gem.
        results << aggregate_monorepo_github_release([member])
      end

      def ensure_monorepo_release_tag(member, runner:)
        version = member.version.to_s
        tag = release_tag_name(version)
        escaped_tag = Shellwords.escape(tag)
        runner.call(
          member: monorepo_release_control_member,
          phase: "release_shared_tag",
          command: ["sh", "-c", "git rev-parse -q --verify refs/tags/#{escaped_tag} >/dev/null || git tag -a #{escaped_tag} -m #{escaped_tag}"],
          env: release_env
        )
      end

      def release_wave_result(wave, index:, total:, jobs: nil)
        CommandResult.new(
          member_name: "wave #{index + 1}",
          phase: "release_wave",
          command: ["internal", "release-wave"],
          workdir: config.root,
          status: 0,
          success: true,
          stdout: wave.map(&:name).join(", "),
          stderr: "",
          elapsed_seconds: 0.0,
          skipped: false,
          reason: "jobs=#{jobs || release_jobs(wave)} total=#{total}"
        )
      end

      def release_worker_error_result(member, error)
        CommandResult.new(
          member_name: member.name,
          phase: release_phase,
          command: ["internal", "release-worker"],
          workdir: member.root,
          status: 1,
          success: false,
          stdout: "",
          stderr: "#{error.class}: #{error.message}\n",
          elapsed_seconds: 0.0,
          skipped: false,
          reason: error.message
        )
      end

      def release_results_for_member(member, runner:, wave_jobs: 1)
        progress = @release_progress
        progress&.start_member(member, total: release_phase_total(member), status: "check")
        checkout_branch_stack_for_member(member, runner)
        [].tap do |memo|
          if skip_already_released?(member)
            memo << already_released_result(member)
            emit_member_result_progress(member, memo.last, progress: progress)
            return memo
          end

          if normalize_release_lockfiles?(member)
            normalize_release_lockfiles(member: member, runner: runner, memo: memo)
            emit_member_result_progress(member, memo.last, progress: progress)
            return memo unless memo.last&.ok?

            commit_normalized_lockfiles(branch_members: [member], runner: runner, memo: memo, reason: "release", force: true)
            emit_member_result_progress(member, memo.last, progress: progress)
            return memo unless memo.last&.ok?

            if !execute && release_lockfile_readiness_would_fail?(member)
              memo << release_skipped_after_lockfile_normalization_result(member)
              emit_member_result_progress(member, memo.last, progress: progress)
              return memo
            end
          end

          internal_check_results = append_release_internal_checks(member: member, memo: memo)
          internal_check_results.each { |result| emit_member_result_progress(member, result, progress: progress) }
          return memo unless internal_check_results.all?(&:ok?)

          release_results = release_command_results_with_remediation(
            member: member,
            runner: runner,
            env: release_env_for_member(member, wave_jobs: wave_jobs),
            progress: progress,
            progress_member: member
          )
          memo.concat(release_results)
          release_results.each { |result| emit_member_result_progress(member, result, progress: progress) }
          return memo unless memo.last.ok?

          before_git_phase_count = memo.length
          append_release_git_phases(member: member, runner: runner, memo: memo)
          memo.drop(before_git_phase_count).each { |result| emit_member_result_progress(member, result, progress: progress) }
        ensure
          finished_result = memo.find { |result| result.phase == release_phase } || memo.last
          if finished_result
            progress&.finish_member(
              member,
              success: memo.all?(&:ok?),
              status: release_member_finish_status(finished_result)
            )
          end
        end
      end

      # Runs once per distinct git root: members of a monorepo share one
      # repository, so repeating push/pull for each would be redundant. The
      # progress row is labelled with the number of members the repo covers.
      def git_sync_results(sync_members)
        results = git_sync_group_results(with_config_project(sync_members))
        return results unless execute && command != "push" && config_project? && results.all?(&:ok?)

        # A pull may have moved the .github checkout: refresh the root copies
        # now rather than leaving them stale until the next pre-flight.
        results << sync_root_result
      end

      # The .github config project joins a whole-family git sync (an explicit
      # member selection stays limited to the selected members).
      def with_config_project(sync_members)
        return sync_members unless config_project? && whole_family_selection?

        [ConfigProject.member(config)] + sync_members
      end

      def whole_family_selection?
        family_members.empty? || members.map(&:name).sort == family_members.map(&:name).sort
      end

      def config_project?
        ConfigProject.present?(config.root)
      end

      def sync_root_result
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        synced = RootSync.new(root: config.root).run.map(&:last)
        CommandResult.new(
          member_name: ConfigProject.member(config).name,
          phase: "sync_root",
          command: ["internal", "sync-root"],
          workdir: config.root,
          status: 0,
          success: true,
          stdout: synced.join("\n"),
          stderr: "",
          elapsed_seconds: Process.clock_gettime(Process::CLOCK_MONOTONIC) - started,
          skipped: false,
          reason: nil
        )
      end

      def git_sync_group_results(sync_members)
        steps = GIT_SYNC_COMMANDS.fetch(command)
        groups = GitRoots.group(sync_members).values
        labelled = groups.to_h { |group| [group.first.name, git_sync_report_member(group)] }
        sync_jobs = execute ? Concurrency.network_jobs(requested: jobs, item_count: groups.length) : 1
        reporter = member_reporter(groups.map { |group| labelled.fetch(group.first.name) }, jobs: sync_jobs)
        if sync_jobs <= 1
          runner = command_runner
          return groups.map(&:first).each_with_object([]) do |member, memo|
            member_results = git_sync_member_results(member, shown: labelled.fetch(member.name), steps: steps, runner: runner, reporter: reporter)
            memo.concat(member_results)
            break memo unless member_results.all?(&:ok?)
          end
        end

        queue = Queue.new
        groups.map(&:first).each_with_index { |member, index| queue << [index, member] }
        ordered_results = Array.new(groups.length)
        mutex = Mutex.new
        stop = false

        Array.new(sync_jobs) do
          Thread.new do # rubocop:disable ThreadSafety/NewThread -- distinct git checkouts sync concurrently within the network-throttled jobs cap.
            runner = command_runner
            loop do
              break if mutex.synchronize { stop }

              index, member = queue.pop(true)
              member_results = git_sync_member_results(member, shown: labelled.fetch(member.name), steps: steps, runner: runner, reporter: reporter)
              mutex.synchronize do
                ordered_results[index] = member_results
                stop = true unless member_results.all?(&:ok?)
              end
            rescue ThreadError
              break
            rescue => error
              mutex.synchronize do
                ordered_results[index] = [test_worker_error_result(member, error)]
                stop = true
              end
              break
            end
          end
        end.each(&:join)

        ordered_results.compact.flatten
      ensure
        reporter&.finish
      end

      def git_sync_member_results(member, shown:, steps:, runner:, reporter:)
        memo = []
        reporter&.start_member(shown, steps: steps.length)
        stash = nil
        if execute && command != "push"
          status = runner.call(member: member, phase: "sync_worktree_check", command: %w[git status --porcelain=v1 -z --untracked-files=all])
          unless status.ok?
            reporter&.step_started(shown, "pull")
            status.phase = "pull"
            memo << status
            reporter&.step_finished(shown, "pull", ok: false, elapsed_seconds: status.elapsed_seconds)
            reporter&.finish_member(shown, success: false)
            return memo
          end
          unless status.stdout.empty?
            lockfile_only = status.stdout.match?(/\A[ MADRCU]{2} Gemfile\.lock\x00\z/)
            previous = runner.call(member: member, phase: "sync_previous_stash", command: %w[git rev-parse -q --verify refs/stash])
            save = runner.call(member: member, phase: "sync_stash", command: ["git", "stash", "push", "--include-untracked", "--message", "kettle-family-#{command}-#{member.name}"])
            memo << save unless save.ok?
            if save.ok?
              ref = runner.call(member: member, phase: "sync_stash_ref", command: %w[git rev-parse --verify refs/stash])
              memo << ref unless ref.ok?
              stash = {oid: ref.stdout.strip, lockfile_only: lockfile_only} if ref.ok? && (!previous.ok? || previous.stdout.strip != ref.stdout.strip)
              if ref.ok? && !stash
                ref.success = false
                ref.reason = "no new stash was created; worktree changes were not saved"
                memo << ref
              end
            end
            unless stash
              reporter&.finish_member(shown, success: false)
              return memo
            end
          end
        end
        member_ok = true
        steps.each do |phase, git_command|
          reporter&.step_started(shown, phase)
          memo << runner.call(member: member, phase: phase, command: git_command)
          reporter&.step_finished(shown, phase, ok: memo.last.ok?, elapsed_seconds: memo.last.elapsed_seconds)
          unless memo.last.ok?
            member_ok = false
            break
          end
        end
        if stash
          restore = git_sync_restore_stash(member: member, stash: stash, runner: runner, allow_lockfile_warning: member_ok)
          memo << restore
          member_ok &&= restore.ok?
        end
        reporter&.finish_member(shown, success: member_ok)
        memo
      end

      def git_sync_report_member(group)
        return group.first if group.length == 1

        group.first.dup.tap { |shown| shown.name = "#{group.first.name} (+#{group.length - 1} more in same repo)" }
      end

      def git_sync_restore_stash(member:, stash:, runner:, allow_lockfile_warning:)
        oid = stash.fetch(:oid)
        restore = runner.call(member: member, phase: "sync_stash_restore", command: ["git", "stash", "apply", "--index", oid])
        if !restore.ok? && allow_lockfile_warning && stash.fetch(:lockfile_only)
          # This stash contained only the root lockfile, so resetting that path
          # cannot discard any unrelated work. Keep the stash for inspection.
          cleanup = runner.call(member: member, phase: "sync_stash_cleanup", command: %w[git restore --source=HEAD --staged --worktree -- Gemfile.lock])
          return cleanup unless cleanup.ok?

          status = runner.call(member: member, phase: "sync_stash_cleanup_check", command: %w[git status --porcelain=v1 -z --untracked-files=all])
          return status unless status.ok?
          unless status.stdout.empty?
            status.success = false
            status.reason = "stash restore left a dirty worktree; stash #{oid} was retained"
            return status
          end

          cleanup.phase = "sync_stash_warning"
          cleanup.reason = "warning: lockfile changes remain in stash #{oid}"
          cleanup.stdout = "Could not restore Gemfile.lock; the pulled lockfile was kept clean. Inspect with git stash show -p #{oid}; recover with git stash apply --index #{oid}."
          return cleanup
        end
        return restore unless restore.ok?

        listing = runner.call(member: member, phase: "sync_stash_list", command: %w[git stash list --format=%gd:%H])
        return listing unless listing.ok?

        entry = listing.stdout.lines.find { |line| line.strip.end_with?(":#{oid}") }
        unless entry
          restore.success = false
          restore.reason = "restored stash could not be located for removal (#{oid})"
          return restore
        end
        drop = runner.call(member: member, phase: "sync_stash_drop", command: ["git", "stash", "drop", entry.split(":", 2).first])
        drop.ok? ? restore : drop
      end

      def test_progress_line_handler(reporter, member)
        lambda do |line|
          event = self.class.test_progress_event(line)
          next false unless event

          reporter.test_progress(member, event)
          true
        end
      end

      def member_reporter(report_members, jobs: 1)
        MemberReporter.build(command: command, members: report_members, io: progress_io, tape: @event_tape, execute: execute, jobs: jobs)
      end

      # Run one workflow command for a member, reporting it as a single step.
      # `report_as` names the member shown in progress/events when the command
      # runs against a relocated (worktree) copy.
      def reported_member_call(reporter, runner, member, report_as: member, finish: true, steps: 1, **call_options)
        reporter&.start_member(report_as, steps: steps)
        reporter&.step_started(report_as, command)
        relay_tests = command == "test" && reporter
        if relay_tests
          # Ask the child suite for live test_progress events (kettle-test /
          # turbo_tests2, opt-in) and relay them into the pane and event tape.
          call_options[:env] = {"KETTLE_TEST_EVENTS" => "1"}.merge(call_options[:env] || {})
          call_options[:stdout_line_handler] = test_progress_line_handler(reporter, report_as)
        end
        result = runner.call(member: member, phase: command, **call_options)
        # The handler only consumes event lines; the rspec output still needs to
        # reach the report, so do not mark it as already streamed. Strip the
        # relayed test_progress NDJSON lines so they are not interleaved into
        # the final report output.
        if relay_tests
          result.output_streamed = false
          result.stdout = self.class.strip_test_progress_events(result.stdout)
        end
        reporter&.step_finished(report_as, command, ok: result.ok?, elapsed_seconds: result.elapsed_seconds)
        reporter&.finish_member(report_as, success: result.ok?) if finish
        result
      end

      def bex_commit_step?
        command == "bex" && commit
      end

      def command_runner
        CommandRunner.new(execute: execute, accept: accept, gem_signing_password: @gem_signing_password, mise_adapter: @mise_adapter)
      end

      def release_command_runner
        CommandRunner.new(
          execute: execute,
          accept: release_command_uses_kettle_release_yes? ? false : accept,
          gem_signing_password: release_command_delegates_secrets_to_kettle_release? ? nil : @gem_signing_password,
          # RubyGems MFA belongs to the child release command. Keeping an OTP
          # coordinator here can make a family-level gem retry look successful
          # while skipping the child's checksums and GitHub release steps.
          otp_coordinator: nil,
          forward_stdin: release_command_forward_stdin?,
          stdin_gate: @release_secrets_prompter,
          mise_adapter: @mise_adapter
        )
      end

      def release_command_forward_stdin?
        return false if @release_secrets_broker && release_command_uses_kettle_release_yes?

        true
      end

      def parallel_release_members?(release_members)
        execute &&
          release_jobs(release_members) > 1 &&
          release_members.length > 1 &&
          (distinct_git_roots?(release_members) || monorepo_release_workers?)
      end

      # Aggregate monorepo members share one Git checkout, so their complete
      # kettle-release workflows cannot safely run concurrently. They are
      # instead published from disposable worktrees using the explicit
      # member-only contract, then finalized serially in the primary checkout.
      def monorepo_release_workers?
        execute &&
          publish &&
          config.configured_monorepo_release? &&
          aggregate_monorepo_github_release? &&
          kettle_release_command?(raw_release_command)
      end

      def release_jobs(release_members)
        # TruffleRuby issue: https://github.com/truffleruby/truffleruby/issues/4352
        return 1 if truffleruby?

        requested = jobs || config.release_jobs
        Concurrency.wave_jobs(requested: requested, item_count: release_members.length)
      end

      def truffleruby?
        RUBY_ENGINE == "truffleruby"
      end

      def release_waves(release_members)
        ReleaseWaves.new(members: release_members, configured_waves: config.release_waves, strict_cycles: true).waves
      end

      def release_dependency_floor_reconciliation_results(release_members)
        # A step resume must continue the already-prepared release commit.
        # Reconciliation can rewrite lockfiles and create a new commit, which
        # invalidates the CI SHA selected by the caller's --start-step.
        return [] if release_step_resume?
        return [] unless execute && auto_dependency_floors
        # Monorepo members intentionally keep their family dependencies as
        # paths in the canonical development lockfile. Registry reconciliation
        # is for sibling repositories resuming after an earlier wave published.
        return [] if config.configured_monorepo_release?

        published_members = published_family_dependencies_for(release_members)
        return [] if published_members.empty?

        with_dependency_floor_progress(release_members) do
          results = []
          append_dependency_floor_results(
            released_members: published_members,
            dependent_members: release_members,
            runner: release_command_runner,
            memo: results
          )
          results
        end
      end

      # Startup reconciliation happens before release waves initialize their
      # progress renderer. Give its retrying Bundler work a dedicated renderer
      # so registry propagation is visible instead of appearing hung.
      def with_dependency_floor_progress(release_members)
        return yield if @release_progress

        progress = start_dependency_floor_progress(release_members)
        @release_progress = progress
        yield
      ensure
        progress&.finish
        @release_progress = nil if progress
      end

      def start_dependency_floor_progress(release_members)
        progress = WorkflowProgress.new(
          io: progress_io,
          label: "reconciling dependency floors for",
          total: release_members.length,
          jobs: 1,
          members: release_members
        )
        progress.start
        release_members.each { |member| progress.start_member(member, total: 0, status: "dependency floors") }
        progress
      end

      # A resumed --only pend release no longer includes members that finished
      # in an earlier invocation. Reconcile against the registry before the
      # next release wave so those already-published versions still update
      # sibling floors and lockfiles.
      def published_family_dependencies_for(release_members)
        dependency_names = release_members.flat_map do |member|
          publish ? active_release_dependency_names(member) : release_dependency_names(member)
        end.uniq
        family_members_by_name = family_members.to_h { |member| [member.name, member] }
        dependency_names.filter_map do |dependency_name|
          member = family_members_by_name[dependency_name]
          next unless member
          next unless released_version?(member.name, member.version)

          member
        end
      end

      def append_dependency_floor_results(released_members:, dependent_members:, runner:, memo:)
        return if release_step_resume?
        return unless auto_dependency_floors
        return if dependent_members.empty?

        affected_dependent_members = dependent_members_depending_on(released_members: released_members, dependent_members: dependent_members)
        lockfile_ready_dependent_members = affected_dependent_members.select do |member|
          dependency_floor_refresh_ready?(member, released_members: released_members)
        end
        completed_names = Array(@release_completed_member_names) + released_members.map(&:name)
        completed_released_members = members.select { |member| completed_names.include?(member.name) }
        completed_released_members |= released_members
        lockfile_refresh_members = if execute && publish
          lockfile_ready_dependent_members.filter_map do |member|
            gemspec_dependencies = DependencyFloor.gemspec_dependency_names(member)
            runtime_released_members = completed_released_members.select do |released_member|
              gemspec_dependencies.include?(released_member.name)
            end
            active_names = active_release_dependency_names(member)
            active_released_members = completed_released_members.select do |released_member|
              active_names.include?(released_member.name)
            end
            active_released_members |= runtime_released_members
            [member, active_released_members] unless active_released_members.empty?
          end
        else
          []
        end
        floor_results = DependencyFloor.new(
          released_members: completed_released_members,
          dependent_members: lockfile_ready_dependent_members,
          mode: execute ? :execute : :dry_run
        ).results
        memo.concat(floor_results)
        return if floor_results.any? && !floor_results.all?(&:ok?)

        append_dependency_floor_lockfile_results(dependent_members: lockfile_refresh_members, runner: runner, memo: memo)
        return if memo.any? && !memo.last.ok?

        append_dependency_floor_bundle_install_results(dependent_members: lockfile_refresh_members.map(&:first), runner: runner, memo: memo)
        return if memo.any? && !memo.last.ok?

        if validate_ci_bundles
          append_dependency_floor_ci_bundle_results(dependent_members: lockfile_refresh_members, runner: runner, memo: memo)
          return if memo.any? && !memo.last.ok?
        end

        reconciled_members = (floor_results.map(&:member_name) + lockfile_refresh_members.map { |member, _released_members| member.name }).uniq
        return unless reconciled_members.any? && execute && commit

        return unless validate_dependency_floor_published_versions(member_names: reconciled_members, memo: memo)

        commit_dependency_floor_changes(dependent_members: reconciled_members, runner: runner, memo: memo)
      end

      # Gates the "Reconcile family dependencies" commit on the lockfile it is
      # about to record.
      #
      # The preceding bundle install resolves against the local gem dir, so it
      # happily pins a locally built and installed version. Committing that
      # produces a lockfile no isolated environment can resolve, and the failure
      # surfaces much later as an opaque bundler error during release lockfile
      # reset ("locked to kettle-jem (7.1.29) ... can no longer be found")
      # rather than at the moment the bad pin was introduced. Observed live: a
      # release run's own reconcile commit flipped kettle-jem 7.1.28 -> 7.1.29
      # in the tracked Gemfile.lock and then aborted at step 0.
      #
      # Gems published during this very run are not a false positive, because
      # PublishedVersionCheck consults kettle-release's on-disk release marker
      # ahead of its process memo, and that marker is written only after the gem
      # is confirmed available on the registry.
      def validate_dependency_floor_published_versions(member_names:, memo:)
        by_name = members.to_h { |member| [member.name, member] }
        results = member_names.filter_map do |member_name|
          member = by_name[member_name]
          next unless member

          PublishedVersionCheck.call(member: member).tap { |result| memo << result }
        end
        results.all?(&:ok?)
      end

      def dependent_members_depending_on(released_members:, dependent_members:)
        released_names = released_members.map(&:name)
        dependent_members.select do |member|
          release_dependency_names(member).any? { |dependency| released_names.include?(dependency) }
        end
      end

      # A release-valid lockfile must resolve every selected sibling whose
      # gemspec floor can be rewritten by DependencyFloor. Release ordering
      # deliberately also includes Gemfile-only tooling dependencies, but
      # those do not have a floor to reconcile and must not delay a runtime
      # dependency's lockfile refresh until a later wave.
      def dependency_floor_refresh_ready?(member, released_members:)
        selected_names = members.map(&:name)
        selected_dependencies = DependencyFloor.gemspec_dependency_names(member).select do |dependency|
          selected_names.include?(dependency)
        end
        completed_names = Array(@release_completed_member_names) + released_members.map(&:name)
        selected_dependencies.all? { |dependency| completed_names.include?(dependency) }
      end

      def release_dependency_names(member)
        Array(member.release_dependencies || member.dependencies).map(&:to_s)
      end

      # Prism-based discovery intentionally includes every literal Gemfile
      # declaration so release ordering is conservative. Lockfile refreshes
      # must instead use the Gemfile as evaluated in the release environment:
      # optional local/template declarations are not valid --update targets.
      def active_release_dependencies_for(member, released_members)
        runtime_names = Array(member.dependencies).map(&:to_s)
        gemfile_candidates = released_members.reject { |released_member| runtime_names.include?(released_member.name) }
        return released_members if gemfile_candidates.empty?

        active_names = active_release_dependency_names(member)
        released_members.select { |released_member| active_names.include?(released_member.name) }
      end

      def active_release_dependency_names(member)
        active_release_dependency_names_for_gemfile(member, File.join(member.root, "Gemfile"))
      end

      def active_release_dependency_names_for_gemfile(member, gemfile)
        (Array(member.dependencies).map(&:to_s) + active_release_gemfile_dependency_names(member, gemfile)).reject do |name|
          name == member.name
        end
      end

      def active_release_gemfile_dependency_names(member, gemfile = File.join(member.root, "Gemfile"))
        return [] unless File.file?(gemfile)

        script = <<~RUBY
          require "bundler"
          dsl = Bundler::Dsl.evaluate(ARGV.fetch(0), nil, {})
          puts dsl.dependencies.map(&:name)
        RUBY
        stdout, stderr, status = Open3.capture3(
          release_lockfile_env(member).compact,
          RbConfig.ruby,
          "-e",
          script,
          gemfile,
          chdir: member.root
        )
        unless status.success?
          raise Error, "could not evaluate release Gemfile for #{member.name}: #{stderr.strip}"
        end

        stdout.lines.map(&:strip).reject(&:empty?).uniq
      end

      # Boots the release tooling bundle the member children will use, when
      # local kettle-dev tooling is in play, so a pre-clean removal that
      # stranded it is repaired (bundle install restores the lockfile's pins)
      # before the first child dies at boot. Returns the results to append:
      # empty when no tooling gemfile is configured, otherwise the passing
      # check or the repair attempt.
      def release_tool_bundle_probe(runner:, member:)
        gemfile = release_tool_gemfile_path(ENV.fetch("KETTLE_DEV_DEV", "").to_s.strip)
        return [] unless gemfile && member

        env = {"BUNDLE_GEMFILE" => gemfile}
        check = runner.call(member: member, phase: "release_tool_bundle_check", command: ["bundle", "check"], env: env)
        return [check] if check.ok?

        repair = runner.call(member: member, phase: "release_tool_bundle_repair", command: ["bundle", "install"], env: env)
        # A failed probe is diagnostic, not an unresolved release failure if
        # installing the missing gems succeeds.
        repair.ok? ? [repair] : [check, repair]
      end

      # True when a release command failed on Bundler's offline boot-time
      # re-resolve: the solver ran against installed gems only (no Fetching
      # lines) and gave up. A solve that already fetched from the registry and
      # still failed is a genuine conflict; there is no local install gap to
      # remediate.
      def release_offline_solve_failure?(result)
        return false if result.ok?

        output = "#{result.stdout}\n#{result.stderr}"
        return false unless output.match?(RELEASE_SOLVE_FAILURE_PATTERN)

        !output.match?(RELEASE_SOLVE_FETCH_PATTERN)
      end

      # Runs the release command, and when its Bundler boot dies on an offline
      # re-resolve (a dependency shipped after the bundle's last install, so
      # the locally installed versions cannot satisfy the graph), remediates
      # with one online `bundle install` of the same bundle and retries once.
      # Returns the results to append: the final release result last, preceded
      # by the remediation result. When remediation itself fails, the failed
      # first release attempt is kept ahead of it so the report retains the
      # original solver output.
      def release_command_results_with_remediation(member:, runner:, env:, progress:, progress_member:)
        command = release_command_for(member)
        result = execute_release_command(member: member, runner: runner, command: command, env: env, progress: progress, progress_member: progress_member)
        return [result] unless release_offline_solve_failure?(result)

        remediation = release_solve_remediation_result(member: member, runner: runner, env: env, progress_member: progress_member)
        return [result, remediation] unless remediation.ok?

        retry_result = execute_release_command(member: member, runner: runner, command: command, env: env, progress: progress, progress_member: progress_member)
        retry_result.attempts = 2 if retry_result.respond_to?(:attempts=)
        [remediation, retry_result]
      end

      def execute_release_command(member:, runner:, command:, env:, progress:, progress_member:)
        release_event_state = {}
        result = runner.call(
          member: member,
          phase: release_phase,
          command: command,
          env: env,
          interactive: release_command_interactive?,
          stdout_line_handler: release_event_line_handler(progress_member, progress: progress, state: release_event_state),
          log_path: release_command_log_path(progress_member, release_phase),
          passthrough_output: release_command_passthrough_output?
        )
        result.member_name = progress_member.name
        result.resume_step = release_event_state[:failed_step] || self.class.extract_release_resume_step(result) unless result.ok?
        result
      end

      # `bundle install` re-resolves online and installs the missing candidates
      # into the shared gem home, so the retried boot-time re-resolve finds
      # them locally. The lockfile is redirected to a disposable copy seeded
      # from the current one: the tooling checkout's tracked lockfile must
      # stay untouched (a rewritten lockfile would dirty the release checkout
      # mid-run), while the seeded pins keep the re-resolve minimal.
      # Serialized across parallel wave workers remediating the same bundle.
      def release_solve_remediation_result(member:, runner:, env:, progress_member:)
        gemfile = env["BUNDLE_GEMFILE"].to_s
        gemfile = File.join(member.root, "Gemfile") if gemfile.empty?
        gemfile = File.expand_path(gemfile, member.root)
        base = File.join(config.root, "tmp", "kettle-family")
        FileUtils.mkdir_p(base)
        Dir.mktmpdir("solve-remediate-", base) do |tmp|
          lockfile = File.join(tmp, "Gemfile.lock")
          FileUtils.cp("#{gemfile}.lock", lockfile) if File.file?("#{gemfile}.lock")
          remediation_env = env.merge("BUNDLE_GEMFILE" => gemfile, "BUNDLE_LOCKFILE" => lockfile)
          RELEASE_SOLVE_REMEDIATION_MUTEX.synchronize do
            runner.call(
              member: member,
              phase: RELEASE_SOLVE_REMEDIATION_PHASE,
              command: ["bundle", "install"],
              env: remediation_env,
              log_path: release_command_log_path(progress_member, RELEASE_SOLVE_REMEDIATION_PHASE)
            )
          end
        end
      end

      def append_dependency_floor_lockfile_results(dependent_members:, runner:, memo:)
        return unless execute && publish
        return if dependent_members.empty?

        # Bundler resolves from installed specs first, so an unreleased gem in
        # the gem home silently wins resolution even under release env: an
        # installed kettle-jem 7.1.29 pins ast-merge = 7.1.10 exactly, the
        # registry only has 7.1.9, and the lock ends up checksumming the local
        # build. Removing unpublished installs first makes the same `bundle
        # lock` resolve against the registry (verified live: uninstalling
        # kettle-jem 7.1.29 dropped the lock to 7.1.28 + ast-merge 7.1.9).
        pre_clean = ReleasePreClean.new(
          config: config,
          members: dependent_members.map(&:first),
          execute: execute,
          runner: runner
        ).results
        memo.concat(pre_clean)
        return if pre_clean.any? && !pre_clean.all?(&:ok?)

        # The pre-clean uninstalls gems it judges unpublished, and a wrong or
        # stale registry answer can strand the tooling bundle the member
        # children boot from (BUNDLE_GEMFILE=<kettle-dev checkout>/Gemfile in
        # local tooling mode). That bundle's committed lockfile — not the
        # registry cache — is the authority on what it needs, so probe it
        # after the destructive step and reinstall missing pins rather than
        # letting the first release child discover the breakage at boot.
        probe = release_tool_bundle_probe(runner: runner, member: dependent_members.map(&:first).first)
        memo.concat(probe)
        return if probe.any? && !probe.last.ok?

        dependent_members.each do |member, released_members|
          memo << wait_for_dependency_floor_lockfiles_result(member: member, released_members: released_members, runner: runner)
          break unless memo.last.ok?
        end
      end

      def append_dependency_floor_ci_bundle_results(dependent_members:, runner:, memo:)
        return unless execute && publish
        return if dependent_members.empty?

        dependent_members.each do |member, released_members|
          dependency_floor_ci_bundle_gemfiles(member).each do |gemfile|
            gemfile_released_members = active_release_dependencies_for_gemfile(member, gemfile, released_members)
            next if gemfile_released_members.empty?

            memo << wait_for_dependency_floor_ci_bundle_result(member: member, gemfile: gemfile, released_members: gemfile_released_members, runner: runner)
            break unless memo.last.ok?
          end
          break if memo.any? && !memo.last.ok?
        end
      end

      # `bundle lock` deliberately updates only resolution metadata. Install the
      # resulting locked bundle before invoking the dependent's `bundle exec
      # kettle-release`, otherwise a just-published family gem can be absent
      # from the local RubyGems installation.
      def append_dependency_floor_bundle_install_results(dependent_members:, runner:, memo:)
        return unless execute && publish
        return if dependent_members.empty?

        dependent_members.each do |member|
          memo << runner.call(
            member: member,
            phase: "dependency_floor_bundle_install",
            command: ["bundle", "install"],
            env: release_lockfile_env(member)
          )
          break unless memo.last.ok?
        end
      end

      def wait_for_dependency_floor_lockfiles_result(member:, released_members:, runner:)
        result = nil
        REGISTRY_WAIT_ATTEMPTS.times do |index|
          attempts = index + 1
          emit_dependency_floor_lockfile_progress(member: member, attempt: index + 1)
          result = runner.call(
            member: member,
            phase: "dependency_floor_lockfiles",
            command: dependency_floor_lockfile_command(released_members),
            env: release_lockfile_env(member)
          )
          if repair_checksum_mismatches(member, result)
            attempts += 1
            result = runner.call(
              member: member,
              phase: "dependency_floor_lockfiles",
              command: dependency_floor_lockfile_command(released_members),
              env: release_lockfile_env(member)
            )
          end
          validate_dependency_floor_lockfile_result(result: result, member: member, released_members: released_members) if result.ok?
          annotate_dependency_floor_lockfile_result(result, attempts)
          break if result.ok?
          break unless dependency_floor_registry_retryable?(result: result, released_members: released_members)

          sleep(REGISTRY_WAIT_INTERVAL_SECONDS) if index + 1 < REGISTRY_WAIT_ATTEMPTS
        end
        result
      end

      def wait_for_dependency_floor_ci_bundle_result(member:, gemfile:, released_members:, runner:)
        result = nil
        REGISTRY_WAIT_ATTEMPTS.times do |index|
          emit_dependency_floor_ci_bundle_progress(member: member, gemfile: gemfile, attempt: index + 1)
          FileUtils.mkdir_p(File.dirname(dependency_floor_ci_bundle_lockfile_path(member: member, gemfile: gemfile)))
          result = runner.call(
            member: member,
            phase: "dependency_floor_ci_bundle",
            command: dependency_floor_ci_bundle_command(released_members),
            env: dependency_floor_ci_bundle_env(member: member, gemfile: gemfile)
          )
          annotate_dependency_floor_ci_bundle_result(result, index + 1, gemfile: gemfile)
          break if result.ok?

          sleep(REGISTRY_WAIT_INTERVAL_SECONDS) if index + 1 < REGISTRY_WAIT_ATTEMPTS
        end
        result
      end

      def validate_dependency_floor_lockfile_result(result:, member:, released_members:)
        diagnostics = dependency_floor_lockfile_diagnostics(member: member, released_members: released_members)
        return if diagnostics.empty?

        result.status = 1
        result.success = false
        result.stderr = [result.stderr, *diagnostics].reject(&:empty?).join("\n")
      end

      def dependency_floor_lockfile_diagnostics(member:, released_members:)
        lockfile = File.join(member.root, "Gemfile.lock")
        return ["Gemfile.lock was not created by dependency floor lockfile refresh"] unless File.file?(lockfile)

        lockfile_source = File.read(lockfile)
        allowed_path_gems = dependency_floor_allowed_path_gems(member: member, lockfile_source: lockfile_source)
        diagnostics = Kettle::Dev::LockfileReset.local_path_remote_lines_from_source(lockfile_source).reject do |line_number|
          dependency_floor_allowed_path_remote?(member: member, lockfile_source: lockfile_source, line_number: line_number)
        end.map do |line_number|
          "Gemfile.lock has local path remote at line #{line_number}"
        end
        checksum_entries = Kettle::Dev::LockfileReset.checksum_entries_from_source(lockfile_source) || {}
        diagnostics.concat(released_members.filter_map do |released_member|
          next if allowed_path_gems.include?(released_member.name)

          checksum = checksum_entries[[released_member.name, released_member.version]]
          if checksum.nil?
            "Gemfile.lock CHECKSUMS is missing #{released_member.name} #{released_member.version}"
          elsif !checksum.include?("sha256=")
            "Gemfile.lock CHECKSUMS has no sha256 for #{released_member.name} #{released_member.version}"
          end
        end)
        diagnostics
      end

      def dependency_floor_allowed_path_remote?(member:, lockfile_source:, line_number:)
        remote = lockfile_source.each_line.with_index(1).find { |_line, index| index == line_number }.first
          .to_s.split("remote:", 2).last.to_s.strip
        remote_path = Paths.canonical(remote, base: member.root)
        release_allowed_local_path_roots.any? { |root| Paths.within?(remote_path, root) }
      end

      def dependency_floor_allowed_path_gems(member:, lockfile_source:)
        in_path = false
        in_specs = false
        allowed_remote = false
        lockfile_source.each_line.each_with_object(Set.new) do |line, gems|
          stripped = line.strip
          if stripped.match?(/\A[A-Z][A-Z ]*\z/)
            in_path = stripped == "PATH"
            in_specs = false
            allowed_remote = false
            next
          end
          next unless in_path

          if stripped.start_with?("remote:")
            remote = stripped.split("remote:", 2).last.to_s.strip
            remote_path = Paths.canonical(remote, base: member.root)
            allowed_remote = release_allowed_local_path_roots.any? { |root| Paths.within?(remote_path, root) }
            next
          end
          if stripped == "specs:"
            in_specs = true
            next
          end
          next unless allowed_remote && in_specs && line.start_with?("    ") && !line.start_with?("      ")

          name = stripped.split(" (", 2).first
          gems << name unless name.empty?
        end
      end

      def dependency_floor_lockfile_command(released_members)
        ["bundle", "lock", "--update", *released_members.map(&:name), "--add-checksums"]
      end

      def dependency_floor_ci_bundle_command(released_members)
        ["bundle", "lock", "--update", *released_members.map(&:name), "--add-checksums"]
      end

      def dependency_floor_ci_bundle_env(member:, gemfile:)
        release_lockfile_env(member).merge(
          "BUNDLE_GEMFILE" => gemfile,
          "BUNDLE_LOCKFILE" => dependency_floor_ci_bundle_lockfile_path(member: member, gemfile: gemfile)
        )
      end

      def dependency_floor_ci_bundle_lockfile_path(member:, gemfile:)
        relative = relative_path_from_member_root(member: member, path: gemfile)
        safe_name = relative.gsub(%r{[^A-Za-z0-9_.-]+}, "_")
        File.join(member.root, "tmp", "kettle-family", "dependency-floor-ci-bundles", "#{safe_name}.lock")
      end

      def dependency_floor_ci_bundle_gemfiles(member)
        workflow_bundle_gemfiles(member).select do |gemfile|
          File.file?(gemfile)
        end.uniq.sort
      end

      def active_release_dependencies_for_gemfile(member, gemfile, released_members)
        active_names = active_release_dependency_names_for_gemfile(member, gemfile)
        released_members.select { |released_member| active_names.include?(released_member.name) }
      end

      def workflow_bundle_gemfiles(member)
        Paths.glob(member.root, ".github", "workflows", "*.{yml,yaml}").flat_map do |path|
          workflow_bundle_gemfile_entries(path).map do |entry|
            File.expand_path(normalize_workflow_workspace_path(entry), member.root)
          end
        end
      end

      def workflow_bundle_gemfile_entries(path)
        data = YAML.safe_load_file(path, permitted_classes: [], permitted_symbols: [], aliases: true) || {}
        [
          *recursive_values_for_key(data, "bundle_gemfile"),
          *recursive_env_values_for_key(data, "BUNDLE_GEMFILE")
        ].map(&:to_s).reject(&:empty?)
      rescue Psych::Exception
        []
      end

      def recursive_values_for_key(value, key)
        case value
        when Hash
          value.flat_map do |entry_key, entry_value|
            matches = (entry_key.to_s == key) ? [entry_value] : []
            matches.concat(recursive_values_for_key(entry_value, key))
          end
        when Array
          value.flat_map { |entry| recursive_values_for_key(entry, key) }
        else
          []
        end
      end

      def recursive_env_values_for_key(value, key)
        case value
        when Hash
          matches = value.fetch("env", nil).is_a?(Hash) ? [value["env"][key]] : []
          matches.concat(value.flat_map { |_entry_key, entry_value| recursive_env_values_for_key(entry_value, key) })
        when Array
          value.flat_map { |entry| recursive_env_values_for_key(entry, key) }
        else
          []
        end
      end

      def normalize_workflow_workspace_path(path)
        path.to_s.sub(%r{\A\$\{\{\s*github\.workspace\s*\}\}/?}, "").sub(%r{\A\$GITHUB_WORKSPACE/?}, "")
      end

      def relative_path_from_member_root(member:, path:)
        Pathname.new(path).relative_path_from(Pathname.new(member.root)).to_s
      rescue ArgumentError
        path.to_s
      end

      def reset_gemfile_lock(member:, runner:, memo:, phase: "reset_gemfile_lock", env: release_lockfile_env(member), allowed_local_path_roots: [])
        result = runner.call(
          member: member,
          phase: phase,
          command: reset_gemfile_lock_command(member),
          env: env.merge(reset_gemfile_lock_env_resets)
        )
        memo << result
        return unless result.ok? && execute

        validate_reset_gemfile_lock(member: member, memo: memo, phase: phase, allowed_local_path_roots: allowed_local_path_roots)
      end

      # local-template wires sibling families (e.g. kettle-dev) into member
      # bundles by PATH so templating exercises their unreleased code. Those
      # remotes only exist on this machine, so they must never be committed.
      # Floors are untouched by local-template; only lockfile pins differ, so a
      # re-lock against released sources is always satisfiable. Re-lock through
      # the reset path before the template commit, keeping the family's own
      # in-repo PATH remotes (monorepo isolation) and dropping external ones.
      def relock_template_external_path_lockfile(member:, runner:, memo:)
        return unless execute && memo.all?(&:ok?)
        return if template_external_path_remotes(member).empty?

        reset_gemfile_lock(
          member: member,
          runner: runner,
          memo: memo,
          phase: "relock_template_lockfile",
          allowed_local_path_roots: release_allowed_local_path_roots(member)
        )
      end

      def template_external_path_remotes(member)
        lockfile = File.join(member.root, "Gemfile.lock")
        return [] unless File.file?(lockfile)

        allowed_roots = release_allowed_local_path_roots(member)
        File.readlines(lockfile).filter_map do |line|
          next unless line.start_with?("  remote:")

          remote = line.split("remote:", 2).last.to_s.strip
          next if remote == "."
          next unless Paths.local_path_remote?(remote)

          remote_path = Paths.canonical(remote, base: member.root)
          remote_path unless allowed_roots.any? { |root| Paths.within?(remote_path, root) }
        end.uniq
      end

      def reset_gemfile_lock_command(member)
        command = [
          reset_helper_ruby,
          "-e",
          RESET_LOCKFILE_HELPER,
          "release-lockfiles"
        ]
        command.insert(-1, "--skip-changelog-dependency") if reset_skips_member_changelog_dependency?(member)
        command
      end

      def reset_gemfile_lock_env_resets
        %w[BUNDLE_BIN_PATH BUNDLE_FROZEN BUNDLE_GEMFILE BUNDLER_VERSION RUBYOPT].to_h do |key|
          [key, nil]
        end
      end

      # Root-changelog families already prepare the changelog in a dedicated
      # root bundle. Keeping the optional member Gemfile dependency while a
      # coordinated monorepo release is only partly published can force
      # Bundler to select the prior registry dependency graph instead.
      def reset_skips_member_changelog_dependency?(member)
        config.shared_changelog? && !config.member_local_changelog?(member) && !independent_version_series_member?(member)
      end

      def reset_helper_ruby
        env_overrides["KETTLE_FAMILY_RESET_RUBY"].to_s.empty? ? RbConfig.ruby : env_overrides["KETTLE_FAMILY_RESET_RUBY"].to_s
      end

      def validate_reset_gemfile_lock(member:, memo:, phase: "reset_gemfile_lock", allowed_local_path_roots: [])
        diagnostics = reset_gemfile_lock_diagnostics(member, allowed_local_path_roots: allowed_local_path_roots)
        return if diagnostics.empty?

        memo << CommandResult.new(
          member.name,
          "#{phase}_readiness",
          ["internal", "validate", "Gemfile.lock"],
          member.root,
          1,
          false,
          "",
          diagnostics.join("\n"),
          0.0,
          false,
          "Gemfile.lock reset validation failed"
        )
      end

      def reset_gemfile_lock_diagnostics(member, allowed_local_path_roots: [])
        lockfiles = [
          File.join(member.root, "Gemfile.lock"),
          File.join(member.root, "Appraisal.root.gemfile.lock")
        ].select { |lockfile| File.file?(lockfile) }
        return ["Gemfile.lock was not created by reset"] if lockfiles.empty?

        lockfiles.flat_map do |lockfile|
          reset_lockfile_diagnostics(lockfile, allowed_local_path_roots: allowed_local_path_roots, base: member.root)
        end
      end

      def reset_lockfile_diagnostics(lockfile, allowed_local_path_roots: [], base: File.dirname(lockfile))
        lockfile_name = File.basename(lockfile)
        lockfile_source = File.read(lockfile)
        source_lines = lockfile_source.lines
        diagnostics = Kettle::Dev::LockfileReset.local_path_remote_lines_from_source(lockfile_source).filter_map do |line_number|
          remote = source_lines[line_number - 1].to_s.split("remote:", 2).last.to_s.strip
          remote_path = Paths.canonical(remote, base: base)
          next if allowed_local_path_roots.any? { |root| Paths.within?(remote_path, root) }

          "#{lockfile_name} has local path remote at line #{line_number}"
        end
        checksum_entries = Kettle::Dev::LockfileReset.checksum_entries_from_source(lockfile_source)
        if checksum_entries.nil?
          diagnostics << "#{lockfile_name} CHECKSUMS section is missing"
          return diagnostics
        end

        Kettle::Dev::LockfileReset.gem_specs_from_source(lockfile_source).each do |name, version|
          checksum = checksum_entries[[name, version]]
          if checksum.nil?
            diagnostics << "#{lockfile_name} CHECKSUMS is missing #{name} #{version}"
          elsif !checksum.include?("sha256=")
            diagnostics << "#{lockfile_name} CHECKSUMS has no sha256 for #{name} #{version}"
          end
        end
        diagnostics
      end

      def annotate_dependency_floor_lockfile_result(result, attempts)
        return unless result

        if result.ok?
          message = "refreshed dependency floor lockfiles after #{attempts} attempt(s)"
          result.stdout = [result.stdout, message].reject(&:empty?).join("\n")
        else
          result.reason = "dependency floor lockfile refresh failed after #{attempts} attempt(s)"
        end
      end

      def annotate_dependency_floor_ci_bundle_result(result, attempts, gemfile:)
        return unless result

        relative = File.basename(gemfile)
        if result.ok?
          message = "validated CI bundle #{relative} after #{attempts} attempt(s)"
          result.stdout = [result.stdout, message].reject(&:empty?).join("\n")
        else
          result.reason = "dependency floor CI bundle validation failed for #{relative} after #{attempts} attempt(s)"
        end
      end

      # Registry propagation is the only condition that merits waiting here.
      # Solver conflicts and missing local paths are deterministic until the
      # project configuration changes, so retrying them only hides the error.
      def dependency_floor_registry_retryable?(result:, released_members:)
        return false if released_members.empty?

        output = [result.stdout, result.stderr].compact.join("\n")
        normalized = output.gsub(/\s+/, " ")
        released_members.any? do |member|
          name = Regexp.escape(member.name)
          output.match?(/Could not find gem ["']#{name}(?:[ "']|$)/) ||
            normalized.match?(/(?:^|\s)#{name}(?:\s+(?:[><=~!]+\s*[\dA-Za-z._-]+(?:,\s*)?)+)?\s+could not be found in\s+(?:rubygems repository|source)\b/i) ||
            output.match?(/CHECKSUMS .*#{name}/)
        end
      end

      def commit_dependency_floor_changes(dependent_members:, runner:, memo:)
        by_name = members.to_h { |member| [member.name, member] }
        dependent_members.each do |member_name|
          member = by_name.fetch(member_name)
          memo << runner.call(
            member: member,
            phase: "commit_dependency_floor",
            command: [
              "sh",
              "-c",
              "files=$(git ls-files --modified --others --exclude-standard -- '*.gemspec' Gemfile.lock); " \
                "if [ -n \"$files\" ]; then git add -- $files && git commit -m '⬆️ Reconcile family dependencies'; fi"
            ]
          )
          break unless memo.last.ok?
        end
      end

      def distinct_git_roots?(release_members)
        roots = release_members.map { |member| git_root_for(member) }
        roots.uniq.length == roots.length
      end

      def git_root_for(member)
        GitRoots.root_for(member.root)
      end

      def rediscovered_selected_members(selected_names)
        discovered = Discovery.new(config: config).members
        ordered = Orderer.new(members: discovered, mode: config.order_mode, hints: config.order_hints).ordered
        ordered.select { |member| selected_names.include?(member.name) }
      rescue Error
        []
      end

      def member_local_branch_targets?
        members.any? { |member| member_local_release_config(member) }
      end

      def branch_targets
        targets = BranchTargetConfig.branch_stack_for(command, config.release_target_branches, root: config.root)
        slice_branch_targets(targets, start_branch)
      end

      def slice_branch_targets(targets, branch)
        return targets unless branch

        index = targets.index(branch)
        raise Error, "unknown branch target #{branch.inspect}" unless index

        targets.drop(index)
      end

      def member_local_release_config(member)
        BranchTargetConfig.member_release_config(member: member, config: config)
      end

      def checkout_branch_result(branch:, runner:)
        result = runner.call(
          member: family_member,
          phase: "release_checkout",
          command: ["git", "checkout", branch]
        )
        result.branch = branch
        result
      end

      # Check out the correct branch of a dependency when running with a _DEV
      # env engaged (branch stack support). For example, when running `bup` on
      # `rubocop-ruby1_8` with `RUBOCOP_LTS_DEV` set, checkout the
      # corresponding `r1_8-even-v0` branch of `rubocop-lts`.
      def checkout_branch_stack_for_member(member, runner)
        dev_env_name = config.family_local_path_env_name
        return unless dev_env_name

        # Check if the _DEV env is engaged (either from env_overrides or ENV)
        dev_value = env_overrides.fetch(dev_env_name, ENV.fetch(dev_env_name, ""))
        return unless local_path_env_value?(dev_value)

        # Get the dependency member that owns the _DEV path
        dep_member = family_members.find { |m| m.root == File.expand_path(dev_value) }
        return unless dep_member

        # Find the branch stack mapping for this member
        branch = branch_stack_branch_for(member, dep_member)
        return unless branch

        # Checkout the branch in the dependency's repo
        runner.call(
          member: dep_member,
          phase: "branch_stack_checkout",
          command: ["git", "checkout", branch],
          log_path: nil
        )
      rescue => e
        warn "Warning: branch stack checkout failed for #{member.name} -> #{dep_member.name}@#{branch}: #{e.message}"
      end

      # Determine the branch stack branch for a member's dependency.
      # The branch stack facts live in config (branch_dependencies mapping
      # dep_member -> branch -> dependent_member); this tool never infers
      # family shape from member names.
      def branch_stack_branch_for(member, dep_member)
        target_branches = config.member_release_target_branches[dep_member.name]
        return unless target_branches

        branch_deps = config.branch_dependencies
        dep_member_branches = branch_deps[dep_member.name] || {}
        explicit_branch = dep_member_branches.find { |_branch, dep| dep.to_s == member.name }
        explicit_branch&.first
      end

      def tag_branch_results(results, branch)
        results.each { |result| result.branch = branch if result.respond_to?(:branch=) }
      end

      # Runs the internal pre-release checks for one member, appending each
      # result to +memo+. Returns the results appended by this call so callers
      # can inspect exactly them instead of relying on a positional
      # `memo.last(N)` window.
      #
      # Short-circuits on the first failure: a member with a broken lockfile
      # should not spend a release on its changelog, and the returned array
      # then holds only the failing result.
      def append_release_internal_checks(member:, memo:)
        appended = []
        readiness = ReadinessCheck.call(
          member: member,
          config: config,
          allowed_local_path_roots: release_readiness_allowed_local_path_roots(member)
        )
        memo << readiness
        appended << readiness
        return appended unless readiness.ok?

        published_versions = PublishedVersionCheck.call(member: member)
        memo << published_versions
        appended << published_versions
        return appended unless published_versions.ok?

        changelog = ChangelogCheck.call(member: member, config: config)
        memo << changelog
        appended << changelog
        appended
      end

      def release_readiness_allowed_local_path_roots(member)
        roots = release_allowed_local_path_roots
        return roots unless kettle_release_command?(raw_release_command)

        # kettle-release resets local path remotes before running its own
        # readiness checks. Let the child own that transition rather than
        # rejecting the lockfile one step before it can normalize it.
        (roots + release_lockfile_local_path_remotes(member)).uniq
      end

      def release_skipped_after_lockfile_normalization_result(member)
        CommandResult.new(
          member_name: member.name,
          phase: release_phase,
          command: release_command_for(member),
          workdir: member.root,
          status: nil,
          success: true,
          stdout: "",
          stderr: "",
          elapsed_seconds: 0.0,
          skipped: true,
          reason: "dry-run; release readiness requires lockfile normalization"
        )
      end

      def append_family_changelog_result(runner:, memo:)
        return unless config.release_family_changelog?
        return unless family_changelog_applies_to_selected_members?

        member = family_changelog_member
        before_dirty = (execute && commit) ? family_root_dirty_paths : []
        result = runner.call(
          member: member,
          phase: "family_changelog",
          command: family_changelog_command,
          env: family_changelog_env
        )
        memo << result
        return unless execute && result.ok?

        update_shared_changelog_member_kloc_badges
        commit_family_changelog(member: member, runner: runner, memo: memo, before_dirty: before_dirty) if commit
      end

      def update_shared_changelog_member_kloc_badges
        return unless config.shared_changelog?

        coverage_path = File.join(File.expand_path(config.root), "coverage", "coverage.json")
        return unless File.file?(coverage_path)

        member_roots = shared_changelog_members_for_kloc.map(&:root)
        return if member_roots.empty?

        if defined?(Kettle::Dev::KlocBadge)
          Kettle::Dev::KlocBadge.update_members_from_coverage_json(
            member_roots: member_roots,
            coverage_path: coverage_path
          )
          return
        end

        update_member_kloc_badges_fallback(member_roots: member_roots, coverage_path: coverage_path)
      end

      def shared_changelog_members_for_kloc
        members.reject { |member| config.member_local_changelog?(member) || independent_version_series_member?(member) }
      end

      def update_member_kloc_badges_fallback(member_roots:, coverage_path:)
        data = JSON.parse(File.read(coverage_path))
        files = data.is_a?(Hash) ? data["coverage"] : nil
        return unless files.is_a?(Hash)

        coverage_root = File.dirname(File.expand_path(coverage_path), 2)
        member_roots.each do |member_root|
          scoped_root = Paths.canonical(member_root)
          total_lines = 0
          files.each do |file_path, entry|
            next unless entry.is_a?(Hash) && Paths.within?(file_path.to_s, scoped_root, base: coverage_root)
            next unless entry["lines"].is_a?(Array)

            total_lines += entry["lines"].count { |value| value.is_a?(Integer) }
          end
          next unless total_lines.positive?

          kloc_str = format("%.3f", total_lines.to_f / 1000.0)
          [File.join(member_root, "README.md"), File.join(member_root, "README.md.example")].each do |path|
            next unless File.file?(path)

            content = File.read(path)
            updated = content.gsub(README_KLOC_BADGE_PATTERN, "\\1#{kloc_str}\\3")
            File.write(path, updated) if updated != content
          end
        end
      rescue JSON::ParserError, SystemCallError
        nil
      end

      def commit_family_changelog(member:, runner:, memo:, before_dirty: [])
        changelog_rel = config.changelog_path.to_s
        changelog_rel = "CHANGELOG.md" if changelog_rel.empty?
        after_dirty = family_root_dirty_paths
        paths = (after_dirty - before_dirty)
        paths << changelog_rel if after_dirty.include?(changelog_rel)
        paths = paths.uniq.sort
        return if paths.empty?

        version = member&.version.to_s
        message = version.empty? ? "docs(changelog): 📝 update #{changelog_rel}" : "docs(changelog): 📝 update #{changelog_rel} for v#{version}"
        quoted_paths = paths.map { |path| Shellwords.escape(path) }.join(" ")
        quoted_message = Shellwords.escape(message)

        memo << runner.call(
          member: family_member,
          phase: "commit_family_changelog",
          command: [
            "sh",
            "-c",
            "git add -- #{quoted_paths} && git commit --only -m #{quoted_message} -- #{quoted_paths}"
          ]
        )
      end

      def family_root_dirty_paths
        out, status = Open3.capture2e("git", "-C", config.root.to_s, "ls-files", "--modified", "--others", "--exclude-standard")
        return [] unless status.success?

        out.lines.map(&:strip).reject(&:empty?)
      end

      def family_changelog_applies_to_selected_members?
        return true unless config.shared_changelog?

        # A member-local changelog or independent version series is an
        # independent release lane. Do not prepare the shared root changelog
        # when only independent lanes are selected.
        members.any? { |member| !config.member_local_changelog?(member) && !independent_version_series_member?(member) }
      end

      # simplecov:disable
      # This adapter selects a version file across repository boundaries. Its
      # filesystem/layout behavior is covered by release integration tests;
      # the sibling-repository unit suite cannot execute a monorepo release.
      def family_changelog_member
        return family_member unless config.shared_changelog?

        version_file = family_changelog_version_file
        if version_file.empty?
          return members.first if members.first&.version_file

          raise Error, "shared root changelog release requires changelog.version_file"
        end

        version_path = File.expand_path(version_file, config.root)
        # The root anchor may belong to an earlier wave, so partial releases
        # must not fall back to a selected member's independent version.
        known_members = family_members.empty? ? members : family_members
        member = known_members.find { |candidate| path_inside?(version_path, candidate.root) }
        return member if member

        fallback = members.first
        return fallback if fallback&.version_file

        raise Error, "shared root changelog version file #{version_file} is not inside any family member"
      end

      def family_changelog_env
        env = release_env.merge(config.changelog_env)
        # A shared monorepo changelog runs the aggregate suite before each
        # member release. Keep that suite on the family-local dependency graph;
        # the member release's lockfile reset still disables local paths before
        # building and publishing each gem.
        family_env_name = config.family_local_path_env_name
        if config.family_mode == "monorepo" && family_env_name
          env[family_env_name] = family_changelog_family_path(family_env_name)
        end
        family_changelog_tooling_env.each { |name, value| env[name] = value }
        return env unless config.shared_changelog?

        env.merge(
          "K_CHANGELOG_GEM_NAME" => config.family_name.to_s,
          "K_CHANGELOG_COVERAGE_ROOT" => File.expand_path(config.root),
          "K_CHANGELOG_PATH" => File.expand_path(config.changelog_path, config.root),
          "K_CHANGELOG_VERSION_FILE" => File.expand_path(family_changelog_version_file, config.root)
        )
      end

      def family_changelog_family_path(name)
        configured = config.changelog_env.fetch(name, nil)
        return configured if local_path_env_value?(configured)

        override = env_overrides.fetch(name, nil)
        return override if local_path_env_value?(override)

        ambient = ENV.fetch(name, nil)
        return ambient if local_path_env_value?(ambient)

        config.family_local_path_root
      end

      def family_changelog_tooling_env
        %w[KETTLE_DEV_DEV].each_with_object({}) do |name, env|
          value = env_overrides.fetch(name, ENV[name])
          env[name] = value if value && local_path_env_value?(value)
        end
      end

      def family_changelog_version_file
        configured = config.changelog_version_file.to_s
        known_members = family_members.empty? ? members : family_members
        return configured if !configured.empty? && known_members.any? { |member| path_inside?(File.expand_path(configured, config.root), member.root) }

        members.first&.version_file.to_s
      end
      # simplecov:enable

      def path_inside?(path, root)
        Paths.within?(path, root)
      end

      def release_phase
        publish ? "release_publish" : "release_build"
      end

      def release_command
        release_command_for(nil)
      end

      def release_command_for(member)
        command = raw_release_command
        kettle_release_command?(command) ? append_kettle_release_args(command, member: member) : command
      end

      def family_changelog_command
        command = config.release_family_changelog_command
        return command unless kettle_changelog_command?(command)

        append_kettle_changelog_args(standalone_kettle_changelog_command(command))
      end

      def raw_release_command
        publish ? config.release_publish_command : config.release_build_command
      end

      def release_command_interactive?
        publish || !!@gem_signing_password
      end

      def release_command_passthrough_output?
        verbose || debug
      end

      def kettle_release_command?(command)
        case command
        when Array
          command.any? { |part| part.to_s.include?("kettle-release") }
        when String
          command.include?("kettle-release")
        else
          false
        end
      end

      def kettle_changelog_command?(command)
        case command
        when Array
          command.any? { |part| part.to_s.include?("kettle-changelog") }
        when String
          command.include?("kettle-changelog")
        else
          false
        end
      end

      def append_kettle_release_args(command, member: nil)
        command = replace_kettle_release_provider(command) if @release_secrets_broker
        args = []
        args << "--version=#{member.version}" if member&.version && !command_includes_arg?(command, "--version")
        effective_start_step = release_start_step_for(member)
        command, configured_skip_steps = extract_kettle_release_skip_steps(command)
        effective_skip_steps = (configured_skip_steps + release_skip_steps_for(member).split(",")).uniq.join(",")
        args << "start_step=#{effective_start_step}" if effective_start_step
        args << "skip_steps=#{effective_skip_steps}" unless effective_skip_steps.empty?
        # The family changelog covers the shared-version cohort only. An
        # independently versioned member keeps its own CHANGELOG and series, so
        # its own release must still cut its changelog section.
        args << "--skip-changelog" if skip_changelog || (aggregate_validation_member?(member) && !independent_version_series_member?(member))
        args << "--skip-appraisals" if skip_appraisals
        args << "--ci-workflows=#{ci_workflows}" if ci_workflows && !ci_workflows.to_s.empty?
        args << "--ci-time-limit=#{ci_time_limit}" if ci_time_limit
        args << "--ci-required-workflows=#{ci_required_workflows}" if ci_required_workflows && !ci_required_workflows.to_s.empty?
        args << "--local-ci" if local_ci
        args << "--skip-bundle-audit" if skip_bundle_audit
        args << "--skip-remotes=#{skip_remotes}" if skip_remotes && !skip_remotes.to_s.empty?
        args << "--required-remotes=#{required_remotes}" if required_remotes && !required_remotes.to_s.empty?
        if release_command_delegates_secrets_to_kettle_release? && !command_includes_arg?(command, "--secrets-provider")
          args << "--secrets-provider=family" if @release_secrets_broker
          args << "--secrets-provider=1password" unless @release_secrets_broker
        end
        args << "--yes" if release_command_uses_kettle_release_yes? && !command_includes_arg?(command, "--yes")
        args << "--events" unless command_includes_arg?(command, "--events")
        return command if args.empty?

        command.is_a?(Array) ? [*command, *args] : "#{command} #{args.join(" ")}"
      end

      def extract_kettle_release_skip_steps(command)
        configured_steps = []
        case command
        when Array
          filtered_command = command.reject do |argument|
            match = argument.to_s.match(/\A(?:skip_steps|--skip-steps)=(.+)\z/)
            configured_steps.concat(match[1].split(",")) if match
            match
          end
          [filtered_command, configured_steps.map(&:strip).reject(&:empty?)]
        when String
          filtered_command = command.gsub(/(?:\A|\s)(?:skip_steps|--skip-steps)=([^\s]+)/) do
            configured_steps.concat(Regexp.last_match(1).split(","))
            ""
          end
          [filtered_command.strip, configured_steps.map(&:strip).reject(&:empty?)]
        else
          [command, configured_steps]
        end
      end

      def release_start_step_for(member)
        return nil if release_branch_resume_scoped? && !@release_branch_resume_active
        return start_step unless fast_recovery_for?(member)

        (fast_recovery == "retry-ci") ? 10 : 11
      end

      # A release resume identifies one already-prepared branch commit. Later
      # branches in the same stack still need their complete lifecycle: build,
      # commit, push, and only then CI monitoring. Do not carry start_step (or
      # named CI recovery) beyond that first branch.
      def with_release_branch_resume_scope
        return yield unless release_branch_resume_scoped?

        previous = @release_branch_resume_active
        @release_branch_resume_active = !@release_branch_resume_consumed
        yield
      ensure
        @release_branch_resume_consumed = true if @release_branch_resume_active
        @release_branch_resume_active = previous
      end

      def release_branch_resume_scoped?
        command == "release" &&
          !config.release_target_branches.empty? &&
          (!start_step.nil? || !fast_recovery.nil?)
      end

      def release_skip_steps_for(member)
        steps = Array(skip_steps).flat_map { |entry| entry.to_s.split(",") }.map(&:strip).reject(&:empty?)
        steps << "10" if skip_ci
        if aggregate_validation_member?(member)
          # The shared family changelog already ran the full local suite. The
          # validation member waits for the one aggregate CI run; all later
          # aggregate members publish without duplicate test/monitor phases.
          steps << "4"
          steps << "10" unless aggregate_validation_member_name?(member)
        end
        steps.uniq.join(",")
      end

      def aggregate_validation_members(release_members = members)
        return [] unless config.release_aggregate_validation?
        return [] unless config.shared_changelog?

        excluded = config.release_aggregate_validation_excluded_members
        Array(release_members).reject { |member| excluded.include?(member.name) }
      end

      def aggregate_validation_member?(member)
        return false unless member

        aggregate_validation_members.include?(member)
      end

      # An independently versioned member (release.version_series.
      # independent_members) keeps its own monotonic series: it is exempt
      # from lockstep raises and from the shared-version aggregate GitHub
      # Release, keeping its own tracked GitHub Release at its own version tag.
      def independent_version_series_member?(member)
        return false unless member

        config.independent_version_series_member?(member)
      end

      def aggregate_validation_member_name?(member)
        member && member.name == (@aggregate_validation_member_name || aggregate_validation_members.first&.name)
      end

      # The aggregate GitHub Release represents the shared-version cohort.
      # Aggregate-validation exclusions and independently versioned members
      # (release.version_series.independent_members) each keep their own
      # tracked GitHub Release at their own version tag rather than attaching
      # to the shared cohort's release.
      def aggregate_release_members(release_members = members)
        cohort = if config.release_aggregate_validation? && config.shared_changelog?
          aggregate_validation_members(release_members)
        else
          Array(release_members)
        end
        cohort.reject { |member| independent_version_series_member?(member) }
      end

      def aggregate_release_member?(member)
        member && aggregate_release_members.include?(member)
      end

      # A resumed release may select only the members that remain unpublished.
      # The repository-level release still needs every shared-version artifact,
      # including members published by an earlier interrupted wave.
      def aggregate_github_release_members
        aggregate_release_members(family_members)
      end

      def fast_recovery_for?(member)
        return false unless fast_recovery
        return false unless member

        fast_recovery_members.include?(member.name)
      end

      def replace_kettle_release_provider(command)
        case command
        when Array
          command.map { |part| part.to_s.gsub(/--secrets-provider(?:=|\s+)\S+/, "--secrets-provider=family") }
        else
          command.to_s.gsub(/--secrets-provider(?:=|\s+)\S+/, "--secrets-provider=family")
        end
      end

      def release_command_uses_kettle_release_yes?
        accept && kettle_release_command?(raw_release_command)
      end

      def append_kettle_changelog_args(command)
        return command unless accept
        return command if command_includes_arg?(command, "--yes")

        command.is_a?(Array) ? [*command, "--yes"] : "#{command} --yes"
      end

      def validate_ci_time_limit(value)
        return nil if value.nil? || value.to_s.strip.empty?

        seconds = Integer(value)
        raise Error, "--ci-time-limit must be a positive integer number of seconds" unless seconds.positive?

        seconds
      rescue ArgumentError, TypeError
        raise Error, "--ci-time-limit must be a positive integer number of seconds"
      end

      def validate_ci_workflows(value)
        return nil if value.nil? || value.to_s.empty?

        workflows = value.to_s.split(",").map(&:strip)
        invalid = workflows.find { |workflow| workflow.empty? || !workflow.match?(/\A[A-Za-z0-9_.\/-]+\z/) }
        raise Error, "invalid --ci-workflows value #{value.inspect}" if invalid

        workflows.join(",")
      end

      def normalize_fast_recovery(value, publish:)
        return nil if value.nil? || value.to_s.strip.empty?
        raise Error, "--fast-recovery requires --publish" unless publish

        mode = value.to_s.strip.downcase.tr("_", "-")
        return mode if %w[retry-ci skip-ci].include?(mode)

        raise Error, "invalid --fast-recovery value #{value.inspect}; use retry-ci or skip-ci"
      end

      def normalize_fast_recovery_members(value)
        return [] unless fast_recovery

        names = if value.nil? || value.to_s.strip.empty?
          members.map(&:name)
        else
          value.to_s.split(",").map(&:strip).reject(&:empty?).uniq
        end
        raise Error, "--fast-recovery-members requires at least one member" if names.empty?

        known = family_members.map(&:name)
        unknown = names - known
        raise Error, "unknown fast recovery member(s): #{unknown.join(", ")}" unless unknown.empty?

        selected = members.map(&:name)
        unselected = names - selected
        unless unselected.empty?
          raise Error, "fast recovery member(s) must be selected: #{unselected.join(", ")}"
        end

        names
      end

      def fast_recovery_members_given?(value)
        Array(value).flat_map { |entry| entry.to_s.split(",") }.map(&:strip).reject(&:empty?).any?
      end

      def validate_remote_list(value, option_name)
        return nil if value.nil?

        remotes = Array(value).flat_map { |entry| entry.to_s.split(",") }.map(&:strip)
        return nil if remotes.all?(&:empty?)

        invalid = remotes.find { |remote| remote.empty? || !remote.match?(/\A[A-Za-z0-9_.-]+\z/) }
        raise Error, "invalid #{option_name} value #{value.inspect}" if invalid

        remotes.join(",")
      end

      def release_env
        env = base_release_env
        env.merge!(env_overrides)
        env
      end

      # A monorepo member runs kettle-release from its own checkout, while its
      # changelog may live at the family root. Pass the shared paths to the
      # member release phase as well as to the separate family phase.
      def release_env_for_member(member, family_root: config.root, wave_jobs: 1)
        graph = release_graph_for(member, family_root: family_root)
        env = execution_profile(release_bootstrap_execution_profile, release_env)
        env["KETTLE_RELEASE_PROBE_DISPATCH_DIR"] = @probe_dispatch_dir if @probe_dispatch_dir
        env.merge!(release_lockfile_local_path_env_overrides(member, graph: graph))
        env.merge!(graph.environment)
        env["KETTLE_DEV_SKIP_AUDIT_UPDATE"] ||= "true" if advisory_db_update_enabled?(wave_jobs)
        # A resumed child kettle-release starts in the member's mise
        # environment after the release candidate was already prepared.
        # Disable sibling paths so mise cannot reactivate them before the
        # resumed release validates that immutable lockfile. A new release
        # retains the staged local-graph policy until kettle-release reaches
        # its own release-lockfile boundary.
        # Family release validates GitHub Actions SHA pins once in preflight
        # before Wave 1 publishes. Child kettle-release must not re-check pins
        # mid-train (even if a new action version releases while the train is
        # running). Keep KETTLE_PRE_RELEASE_GHA_SHA_PINS_OFFLINE=true alongside
        # the skip switch for backward compatibility with older kettle-dev.
        if release_gha_sha_pins_preflight_required? || release_gha_sha_pins_offline_requested?
          env["KETTLE_PRE_RELEASE_SKIP_GHA_SHA_PINS"] = "true"
          env["KETTLE_PRE_RELEASE_GHA_SHA_PINS_OFFLINE"] = "true"
        end
        # Run the member's kettle-release from the local kettle-dev checkout
        # when the family workflow itself is using local release tooling. The
        # child release commands disable local dependency paths explicitly;
        # hiding kettle-dev here would execute an older released tool instead.
        local_kettle_dev = ENV.fetch("KETTLE_DEV_DEV", "").to_s.strip
        env["KETTLE_DEV_DEV"] = local_kettle_dev if kettle_release_command?(raw_release_command) && local_path_env_value?(local_kettle_dev)
        if kettle_release_command?(raw_release_command)
          release_tool_gemfile = release_tool_gemfile_path(local_kettle_dev)
          env["BUNDLE_GEMFILE"] = release_tool_gemfile if release_tool_gemfile
        end
        if config.family_mode == "monorepo"
          # Monorepo members release from subdirectories, while CI workflows
          # live at the shared repository root.
          env["K_RELEASE_CI_ROOT"] = family_root
          env["K_RELEASE_CI_WORKFLOWS"] ||= "current.yml"
          # Explicit multi-gem monorepos publish one aggregate GitHub Release
          # after their member gems. A standalone gem uses the default
          # monorepo mode too, but must let kettle-release create its own
          # GitHub Release.
          env["KETTLE_RELEASE_SKIP_GITHUB_RELEASE"] = "true" if aggregate_monorepo_github_release? && aggregate_release_member?(member)
        end
        # Members that own their own GitHub Release (sibling repos, standalone
        # gems, aggregate-excluded and independent-series monorepo members)
        # must fail step 18 loudly instead of warning and exiting 0 when
        # GitHub Release creation fails.
        env["KETTLE_RELEASE_REQUIRE_GITHUB_RELEASE"] ||= "true" if publish && !env.key?("KETTLE_RELEASE_SKIP_GITHUB_RELEASE")
        if aggregate_validation_member?(member)
          env["KETTLE_RELEASE_FAMILY_CI_MODE"] = aggregate_validation_member_name?(member) ? "validation" : "member"
        end
        # kettle-release invokes kettle-test as part of its member lifecycle.
        # Preserve an operator-supplied ceiling, otherwise budget the complete
        # TurboTests2 process pool for this active Family wave.
        env["TURBO_TESTS2_MAX_PROCESSES"] ||= Concurrency.test_process_ceiling(wave_jobs: wave_jobs).to_s
        # Independent-series members tag in their own namespace so they never
        # consume a tag (v8.0.3) a lockstep cohort release needs.
        if independent_version_series_member?(member)
          prefix = config.release_tag_prefix_for(member)
          env["KETTLE_RELEASE_TAG_PREFIX"] = prefix
          env["K_CHANGELOG_TAG_PREFIX"] = prefix
        end
        return env unless config.shared_changelog?
        if config.member_local_changelog?(member) || independent_version_series_member?(member)
          return env.merge(
            "K_CHANGELOG_GEM_NAME" => member.name.to_s,
            "K_CHANGELOG_PATH" => File.join(member.root, "CHANGELOG.md"),
            "K_CHANGELOG_VERSION_FILE" => member.version_file.to_s
          )
        end

        env.merge(
          "K_CHANGELOG_GEM_NAME" => member.name.to_s,
          "K_CHANGELOG_PATH" => File.expand_path(config.changelog_path, config.root),
          "K_CHANGELOG_VERSION_FILE" => File.expand_path(config.changelog_version_file, config.root),
          # Each subgem runs a narrow suite; the aggregate root release owns
          # the family-wide coverage threshold.
          "K_CHANGELOG_COVERAGE_HARD" => "false"
        )
      end

      def local_kettle_dev_gemfile_path(local_kettle_dev)
        return nil unless local_path_env_value?(local_kettle_dev)

        candidates = [
          File.join(local_kettle_dev, "kettle-dev", "Gemfile"),
          File.join(local_kettle_dev, "Gemfile")
        ]
        candidates.find { |path| File.file?(path) }
      end

      # A member's development Gemfile can contain a deliberately local family
      # graph that is not independently bootable after an earlier release wave
      # changes a sibling's dependency floor. Launch kettle-release from the
      # family tool bundle instead. The release tool still runs project commands
      # from the member checkout, where it first normalizes canonical lockfiles
      # with local paths disabled.
      def release_tool_gemfile_path(local_kettle_dev)
        local_kettle_dev_gemfile = local_kettle_dev_gemfile_path(local_kettle_dev)
        return local_kettle_dev_gemfile if local_kettle_dev_gemfile

        # Execute the release tool from the family root bundle. Each family
        # has a Gemfile and must be allowed to version-manage its release
        # tooling there. The member child worktree lockfile is NOT
        # authoritative for the release tool itself: a stale member lock
        # resolves an ancient kettle-release whose fixes can never load
        # (observed: a member lock pinning kettle-dev 3.1.16 and
        # kettle-family 1.3.11 meant 3.1.17's task-lockfile materialization
        # never ran, and the build then died with "Could not find
        # kettle-family-1.3.13 in locally installed gems"). The child env
        # disables the family's local-path toggles, so the family root
        # Gemfile resolves its registry declarations — released gems only.
        family_gemfile = File.join(config.root, "Gemfile")
        family_gemfile if File.file?(family_gemfile)
      end

      # simplecov:disable Covered by monorepo release integration, not sibling-repository suite.
      def aggregate_monorepo_github_release(members)
        # The aggregate GitHub Release represents the shared-version cohort
        # only. Independently versioned members (release.version_series.
        # independent_members) keep their own tracked GitHub Release at their
        # own version tag and must never attach artifacts to the shared
        # cohort's release.
        shared_members = members.reject { |member| independent_version_series_member?(member) }
        return aggregate_release_result("no shared-version members selected for aggregate GitHub release") if shared_members.empty?

        version = shared_members.map { |member| member.version.to_s }.uniq
        return aggregate_release_result("all selected members must have the same version") unless version.length == 1

        assets = shared_members.flat_map do |member|
          gem_path = Paths.glob(member.root, "pkg", "*.gem").select { |path| File.basename(path).end_with?("-#{version.first}.gem") }
          checksum_paths = %w[sha256 sha512].map { |algorithm| File.join(member.root, "checksums", "#{member.name}-#{version.first}.gem.#{algorithm}") }
          gem_path + checksum_paths.select { |path| File.file?(path) }
        end
        command = ["bundle", "exec", "kettle-gh-release", "--allow-unpublished", "--events", "--release-version", version.first]
        assets.each { |asset| command.concat(["--asset", asset]) }
        return aggregate_release_dry_run_result(command) unless execute

        env = release_env.merge(
          "K_CHANGELOG_GEM_NAME" => config.family_name.to_s,
          "K_CHANGELOG_PATH" => File.expand_path(config.changelog_path, config.root),
          "K_CHANGELOG_VERSION_FILE" => File.expand_path(config.changelog_version_file, config.root)
        )
        # Keep aggregate release tooling on the same local kettle-dev checkout
        # when the family release itself is running in local development mode.
        # The release config disables sibling paths for member dependency
        # resolution, but that must not hide the unreleased kettle-gh-release
        # implementation needed by this aggregate step.
        local_kettle_dev = ENV.fetch("KETTLE_DEV_DEV", "").to_s.strip
        env["KETTLE_DEV_DEV"] = local_kettle_dev if local_path_env_value?(local_kettle_dev)
        aggregate_member = family_member
        result = command_runner.call(
          member: aggregate_member,
          phase: "aggregate_github_release",
          command: command,
          env: env,
          stdout_line_handler: aggregate_github_release_event_line_handler(aggregate_member),
          log_path: release_command_log_path(aggregate_member, "aggregate_github_release"),
          passthrough_output: release_command_passthrough_output?
        )
        result.resume_command = aggregate_github_release_resume_command(env, command) unless result.ok?
        result
      rescue => error
        aggregate_release_result("#{error.class}: #{error.message}")
      end

      def explicit_monorepo_mode?
        config.data.dig("family", "mode").to_s == "monorepo"
      end

      def aggregate_monorepo_github_release?
        explicit_monorepo_mode? && family_members.length > 1
      end

      def aggregate_github_release_resume_command(env, command)
        assignments = env.sort_by { |key, _value| key }.filter_map do |key, value|
          next if value.nil?

          # Resume commands land in terminal output, run summaries, and
          # transcripts. Env built from the broker-cached secrets used to
          # embed KETTLE_RELEASE_GEM_SIGNING_PASSPHRASE in plaintext here
          # (2026-10-30 incident). Redact secret-valued keys instead: the
          # printed command keeps its shape, and the operator re-authorizes
          # the secret through the release secrets provider (1Password, or
          # the KETTLE_RELEASE_SECRETS_BROKER cache) — or pastes the real
          # passphrase in place of the placeholder — before resuming.
          rendered_value = resume_command_secret_env_key?(key) ? Shellwords.escape(RESUME_COMMAND_REDACTED_VALUE) : Shellwords.escape(value.to_s)
          "#{key}=#{rendered_value}"
        end
        (["env", *assignments].join(" ") + " " + Shellwords.join(command)).strip
      end

      def resume_command_secret_env_key?(key)
        key.match?(RESUME_COMMAND_SECRET_ENV_KEY_RE) && !key.match?(RESUME_COMMAND_SECRET_ENV_KEY_EXCLUDE_RE)
      end

      def aggregate_github_release_event_line_handler(member)
        lambda do |line|
          event = parse_template_event(line)
          next false unless event && event["type"] == "github_release"

          @event_tape&.call(event.merge("member" => member.name))
          next true unless progress_io

          if verbose || debug
            emit_template_event_line(member, github_release_event_mark(event), github_release_event_label(event))
          elsif @release_progress&.tty?
            # Route into the redraw-block member row instead of spraying raw
            # lines between pane redraws — same policy as the per-member
            # release event handler.
            @release_progress.update(
              member,
              status: github_release_event_label(event, include_count: false),
              mark: github_release_event_mark(event),
              secondary: release_event_secondary_progress(event),
              key: member.name,
              label: member.name
            )
          else
            emit_template_event_line(member, github_release_event_mark(event), github_release_event_label(event))
          end
          true
        end
      end
      # simplecov:enable

      def aggregate_release_result(reason)
        CommandResult.new(
          member_name: FamilyRoot.name(config, family_members),
          phase: "aggregate_github_release",
          command: ["bundle", "exec", "kettle-gh-release"],
          workdir: config.root,
          status: 1,
          success: false,
          stdout: "",
          stderr: reason,
          elapsed_seconds: 0.0,
          skipped: false,
          reason: reason
        )
      end

      def aggregate_release_dry_run_result(command)
        CommandResult.new(
          member_name: FamilyRoot.name(config, family_members),
          phase: "aggregate_github_release",
          command: command,
          workdir: config.root,
          status: 0,
          success: true,
          stdout: "aggregate GitHub release dry-run; pass --execute to run\n",
          stderr: "",
          elapsed_seconds: 0.0,
          skipped: true,
          reason: "dry-run; pass --execute to run"
        )
      end

      def base_release_env
        env = config.release_env
        # kettle-family transports family policy to the standalone kettle-dev
        # release command. It does not interpret pre-release URL patterns;
        # kettle-pre-release owns validation for both release entry points.
        env["KETTLE_FAMILY_CONFIG"] = config.path if config.path
        env.merge!(TEMPLATE_QUIET_ENV) unless debug
        env["K_RELEASE_CI_CONTINUE"] = "true" if continue_ci_failures
        env["K_RELEASE_CI_WORKFLOWS"] = ci_workflows if ci_workflows && !ci_workflows.to_s.empty?
        env["K_RELEASE_CI_TIME_LIMIT"] = ci_time_limit.to_s if ci_time_limit
        env["K_RELEASE_CI_REQUIRED_WORKFLOWS"] = ci_required_workflows if ci_required_workflows && !ci_required_workflows.to_s.empty?
        env["KETTLE_DEV_SKIP_BUNDLE_AUDIT"] = "true" if skip_bundle_audit
        env["K_RELEASE_SKIP_REMOTES"] = skip_remotes if skip_remotes && !skip_remotes.to_s.empty?
        env["K_RELEASE_REQUIRED_REMOTES"] = required_remotes if required_remotes && !required_remotes.to_s.empty?
        env.merge!(kettle_release_secrets_env)
        env
      end

      def kettle_release_secrets_env
        return {} unless release_command_delegates_secrets_to_kettle_release?

        secrets_config = config.release_secrets
        env = {
          "KETTLE_RELEASE_SECRETS_PROVIDER" => @release_secrets_broker ? "family" : "1password",
          "KETTLE_RELEASE_GEM_SIGNING_PASSPHRASE_SOURCE" => "cached",
          "KETTLE_RELEASE_GEM_SIGNING_PASSPHRASE" => @gem_signing_password.to_s
        }
        env["KETTLE_RELEASE_SECRETS_BROKER"] = @release_secrets_broker.path if @release_secrets_broker
        {
          "account" => "KETTLE_RELEASE_1PASSWORD_ACCOUNT",
          "cli" => "KETTLE_RELEASE_1PASSWORD_CLI",
          "item" => "KETTLE_RELEASE_1PASSWORD_ITEM",
          "gem_signing_passphrase_field" => "KETTLE_RELEASE_1PASSWORD_GEM_SIGNING_PASSPHRASE_FIELD",
          "rubygems_otp_field" => "KETTLE_RELEASE_1PASSWORD_RUBYGEMS_OTP_FIELD",
          "gem_signing_passphrase_reference" => "KETTLE_RELEASE_1PASSWORD_GEM_SIGNING_PASSPHRASE_REFERENCE",
          "rubygems_otp_reference" => "KETTLE_RELEASE_1PASSWORD_RUBYGEMS_OTP_REFERENCE"
        }.each do |key, env_key|
          value = secrets_config.fetch(key, "").to_s
          env[env_key] = value unless value.empty?
        end
        env
      end

      def release_command_delegates_secrets_to_kettle_release?
        kettle_release_supports_direct_secrets? &&
          kettle_release_command?(raw_release_command) &&
          release_secrets_provider_one_password?
      end

      def release_secrets_provider_one_password?
        if defined?(Kettle::Dev::ReleaseSecrets::OnePassword) && @secrets_provider.is_a?(Kettle::Dev::ReleaseSecrets::OnePassword)
          return true
        end

        defined?(Kettle::Family::Secrets::OnePassword) &&
          @secrets_provider.is_a?(Kettle::Family::Secrets::OnePassword)
      end

      def kettle_release_supports_direct_secrets?
        defined?(Kettle::Dev::ReleaseSecrets)
      end

      def append_release_git_phases(member:, runner:, memo:)
        append_pre_push_lockfile_normalization(member: member, runner: runner, memo: memo) if tag || push
        return if memo.any? && !memo.last.ok?

        memo << runner.call(member: member, phase: "release_tag", command: config.release_tag_command) if tag
        return if memo.any? && !memo.last.ok?

        memo << runner.call(member: member, phase: "release_push", command: config.release_push_command) if push
      end

      def append_pre_push_lockfile_normalization(member:, runner:, memo:)
        return unless normalize_release_lockfiles?(member)

        normalize_release_lockfiles(member: member, runner: runner, memo: memo)
        return unless memo.last&.ok?

        commit_normalized_lockfiles(branch_members: [member], runner: runner, memo: memo, reason: "release", force: true)
      end

      def skip_already_released?(member)
        publish && execute && released_version?(member.name, member.version)
      end

      def released_version?(gem_name, version)
        data = Kettle::Dev::RubyGemsVersions.fetch(gem_name, version_hint: version)
        raise Error, "could not check published versions for #{gem_name}" unless data.is_a?(Array)

        data.any? { |entry| entry["number"].to_s == version.to_s }
      rescue JSON::ParserError => error
        raise Error, "could not parse published versions for #{gem_name}: #{error.message}"
      rescue => error
        raise Error, "could not check published versions for #{gem_name}: #{error.message}"
      end

      def emit_dependency_floor_lockfile_progress(member:, attempt:)
        @release_progress&.update(member, status: "lockfiles", mark: ">", secondary: "(#{attempt}/#{REGISTRY_WAIT_ATTEMPTS})")
      end

      def emit_dependency_floor_ci_bundle_progress(member:, gemfile:, attempt:)
        relative = relative_path_from_member_root(member: member, path: gemfile)
        @release_progress&.update(member, status: "ci bundle #{relative}", mark: ">", secondary: "(#{attempt}/#{REGISTRY_WAIT_ATTEMPTS})")
      end

      # A published version only means "already released" when nothing
      # releasable landed after its tag. kettle-release commits checksums
      # (and the family commits dependency-floor lockfiles) *after* tagging,
      # so comparing HEAD to the tag directly never matches; compare the
      # release-relevant paths instead.
      def already_released_result(member)
        tag = release_tag_name(member.version)
        branch = current_member_branch(member)
        scope = branch ? "#{member.name}@#{branch}" : member.name
        if no_releasable_changes_since_tag?(member, tag)
          stdout = "#{scope} #{member.version} is already published#{branch_suffix(branch)} and nothing releasable " \
            "landed after #{tag}; skipping release"
          reason = "already released"
          skipped = true
        elsif unreleased_changes_pending?(member, branch: branch)
          stdout = "#{scope} #{member.version} is already published#{branch_suffix(branch)}, but release-state reports " \
            "unreleased changes on this branch. Bump only this branch with " \
            "`kettle-family bump patch --execute --only #{member.name}` before releasing."
          reason = "published version has unreleased changes"
          skipped = false
        else
          stdout = "#{scope} #{member.version} is already published#{branch_suffix(branch)}, and release-state reports " \
            "no unreleased changes on this branch; skipping release"
          reason = "already released; no unreleased changes"
          skipped = true
        end

        CommandResult.new(
          member_name: member.name,
          # A blocked release is a distinct terminal phase from a skip: it is a
          # hard failure and must never be reported as "skipped".
          phase: skipped ? "release_skip" : "release_blocked",
          command: ["internal", "released-version-check", member.version],
          workdir: member.root,
          status: skipped ? 0 : 1,
          success: skipped,
          stdout: stdout,
          stderr: "",
          elapsed_seconds: 0.0,
          skipped: skipped,
          reason: reason,
          branch: branch
        )
      end

      def branch_suffix(branch)
        branch ? " on #{branch}" : ""
      end

      def current_member_branch(member)
        return unless git_work_tree?(member.root)

        stdout, _stderr, status = Open3.capture3("git", "branch", "--show-current", chdir: member.root)
        return unless status.success?

        branch = stdout.strip
        branch.empty? ? nil : branch
      end

      # Scope the check to the branch being released. Consulting the whole
      # branch stack here would report every already-published branch as
      # having unreleased changes whenever any other branch in the stack does.
      def unreleased_changes_pending?(member, branch: nil)
        results = ReleaseStateCheck.new(
          members: [member],
          config: config,
          branches: branch ? [branch] : nil
        ).results
        return true unless results.all?(&:ok?)

        results.any? { |result| result.state.fetch("unreleased_entries", true) }
      end

      def release_tag_name(version)
        "v#{version}"
      end

      # Post-release maintenance commits (checksums, lockfile reconciliation,
      # docs) land after the tag by design, so "HEAD != tag" cannot mean
      # "needs a release". Only a change to the gemspec, version file, or
      # changelog between the tag and HEAD makes the published version stale.
      def no_releasable_changes_since_tag?(member, tag)
        return false unless git_work_tree?(member.root)

        tag_sha = git_rev_parse(member.root, "refs/tags/#{tag}^{}")
        return false if tag_sha.to_s.empty?
        return true if tag_sha == git_rev_parse(member.root, "HEAD")

        releasable_changes_since_tag(member, tag).empty?
      end

      def releasable_changes_since_tag(member, tag)
        paths = releasable_paths(member)
        return [] if paths.empty?

        stdout, _stderr, status = Open3.capture3(
          "git", "diff", "--name-only", "#{tag}^{}", "HEAD", "--", *paths, chdir: member.root
        )
        # An unreadable diff is not evidence of "nothing to release".
        return [tag] unless status.success?

        stdout.lines.map(&:strip).reject(&:empty?)
      end

      def releasable_paths(member)
        paths = [member.gemspec_path, member.version_file, config.changelog_full_path(member)]
        paths.compact.filter_map do |path|
          next unless File.file?(path)

          Pathname.new(path).relative_path_from(Pathname.new(member.root)).to_s
        rescue ArgumentError
          path.to_s
        end.uniq
      end

      def git_work_tree?(root)
        _stdout, _stderr, status = Open3.capture3("git", "rev-parse", "--is-inside-work-tree", chdir: root)
        status.success?
      end

      def git_rev_parse(root, ref)
        stdout, _stderr, status = Open3.capture3("git", "rev-parse", "--verify", ref, chdir: root)
        status.success? ? stdout.strip : nil
      end

      def gem_signing_required?
        !ENV.fetch("SKIP_GEM_SIGNING", "").casecmp("true").zero?
      end

      def release_signing_prompt_required?
        return false unless gem_signing_required?
        return false if @gem_signing_password && !@gem_signing_password.to_s.empty?
        return true if publish

        members.any? { |member| signed_gemspec?(member) }
      end

      def signed_gemspec?(member)
        return false unless member.gemspec_path && File.file?(member.gemspec_path)

        content = File.read(member.gemspec_path)
        content.include?("signing_key") || content.include?("cert_chain")
      end

      def prompt_for_gem_signing_password
        return if @gem_signing_password

        @gem_signing_password = @secrets_provider.gem_signing_passphrase.to_s
        return unless @gem_signing_password.empty?

        print("Gem signing key password (cached for this family release; MFA prompts still remain interactive): ")
        @gem_signing_password = if $stdin.respond_to?(:noecho) && $stdin.tty?
          $stdin.noecho(&:gets)&.chomp
        else
          $stdin.gets&.chomp
        end
        puts
        raise Error, "gem signing password is required" if @gem_signing_password.to_s.empty?
      end

      def workflow_command(member = nil)
        return template_command(member) if command == "template"
        if command == "gha-sha-pins"
          command_text = standalone_gha_sha_pins_command(command_for("gha-sha-pins"))
          return gha_sha_pins_command(command_text: command_text)
        end
        return bup_command if command == "bup"
        return bupb_command if %w[bupb update-bundler].include?(command)
        return bex_command if command == "bex"

        command_for(command)
      end

      def bup_command
        args = Array(bup_args).map(&:to_s).reject(&:empty?)
        return ["bundle", "update", "--all"] if args.empty?

        ["bundle", "update", *args]
      end

      def bupb_command
        configured = config.command_for("bupb")
        return configured if configured

        version = stable_bundler_version
        raise Error, "bupb requires an installed stable Bundler version" unless version

        Kettle::Dev::BundlerPinning.update_argv(version)
      end

      def stable_bundler_version
        Kettle::Dev::BundlerPinning.installed_stable
      end

      # A bare `--bundler` lets RubyGems resolve the NEWEST bundler including
      # prereleases — the recurring 4.1.0.betaN infection vector. Always pin
      # the update to the newest installed stable bundler.
      def pinned_bundler_update_command(extra_gems: [])
        version = stable_bundler_version
        raise Error, "bundler update requires an installed stable Bundler version" unless version

        Kettle::Dev::BundlerPinning.update_argv(version, extra_gems: extra_gems)
      end

      # bupb updates the appraisal root bundle, so bup must leave it
      # installed: its Appraisal.root.gemfile.lock is untracked, so a fresh
      # checkout has none and bupb fails with "This Bundle hasn't been
      # installed yet". Same check-then-repair shape as
      # release_tool_bundle_probe: the passing check, or the repair. The
      # repair is `bundle update`, not `bundle install`: a stale lockfile can
      # pin a gem release_pre_clean just uninstalled (unpublished), which
      # install cannot resolve. The lockfile is untracked, so re-resolving is safe.
      def bup_appraisal_results(member:, runner:, memo:)
        return unless memo.last&.ok?
        return unless File.file?(File.join(member.root, "Appraisal.root.gemfile"))

        env = bundle_update_env.merge(
          "BUNDLE_GEMFILE" => "Appraisal.root.gemfile",
          "BUNDLE_LOCKFILE" => "Appraisal.root.gemfile.lock"
        )
        check = runner.call(member: member, phase: "bup_appraisal_bundle_check", command: ["bundle", "check"], env: env)
        if check.ok?
          memo << check
          return
        end

        repair = runner.call(member: member, phase: "bup_appraisal_bundle_repair", command: ["bundle", "update"], env: env)
        # A failed check is diagnostic, not a failure, if the repair succeeds.
        memo.concat(repair.ok? ? [repair] : [check, repair])
      end

      def bupb_appraisal_results(member:, runner:, memo:)
        return unless File.file?(File.join(member.root, "Appraisal.root.gemfile"))

        env = bundle_update_env.merge(
          "BUNDLE_GEMFILE" => "Appraisal.root.gemfile",
          "BUNDLE_LOCKFILE" => "Appraisal.root.gemfile.lock"
        )
        return unless bupb_lock_bootstrap(
          member: member, runner: runner, memo: memo, phase: "bupb_appraisal_lock",
          lockfile: "Appraisal.root.gemfile.lock", env: env
        )

        memo << runner.call(
          member: member,
          phase: "bupb_appraisal_root",
          command: bupb_command,
          env: env
        )
        return unless memo.last.ok?

        memo << runner.call(
          member: member,
          phase: "bupb_appraisal_reset",
          command: %w[bundle exec rake appraisal:reset],
          env: bundle_update_env
        )
      end

      # `bundle update --bundler` needs an existing lockfile ("This Bundle
      # hasn't been installed yet"). Gitignored locks (Appraisal.root.gemfile.lock)
      # and untracked member locks are absent on fresh checkouts, so create
      # them with `bundle lock` first. Returns false when the lock step failed.
      def bupb_main_lock_bootstrap(member:, runner:, memo:)
        return true unless File.file?(File.join(member.root, "Gemfile"))

        bupb_lock_bootstrap(
          member: member, runner: runner, memo: memo, phase: "bupb_lock",
          lockfile: "Gemfile.lock", env: template_command_env
        )
      end

      def bupb_lock_bootstrap(member:, runner:, memo:, phase:, lockfile:, env:)
        return true if File.file?(File.join(member.root, lockfile))

        result = runner.call(member: member, phase: phase, command: %w[bundle lock], env: env)
        memo << result
        result.ok?
      end

      def bex_command
        ["bundle", "exec", *Array(bex_args).map(&:to_s)]
      end

      def gha_sha_pins_command(mode: nil, input: nil, command_text: nil)
        command_text ||= command_for(command)
        args = []
        if mode == :list
          return append_command_args(command_text, ["--list", "--json"])
        end
        if mode == :review
          return append_command_args(command_text, ["--review", "--input", input.to_s, "--ttl", gha_sha_pins_ttl_days.to_s, "--json"])
        end
        if mode == :check
          return append_command_args(command_text, ["--check", "--upgrade", "major", "--offline"])
        end
        args << (gha_sha_pins_check ? "--check" : "--write") unless command_includes_any?(command_text, %w[--check --write])
        args.concat(["--upgrade", gha_sha_pins_upgrade]) unless command_includes_arg?(command_text, "--upgrade")
        args << "--offline" if execute && !command_includes_arg?(command_text, "--offline")
        args << "--events" unless command_includes_arg?(command_text, "--events")
        append_command_args(command_text, args)
      end

      def append_command_args(command_text, args)
        return command_text if args.empty?
        return [*command_text, *args] if command_text.is_a?(Array)

        "#{command_text} #{args.join(" ")}"
      end

      def command_includes_any?(command_text, args)
        args.any? { |arg| command_includes_arg?(command_text, arg) }
      end

      def command_includes_arg?(command_text, arg)
        command_text.is_a?(Array) ? command_text.map(&:to_s).include?(arg) : command_text.to_s.include?(arg)
      end

      def command_for(name)
        configured = config.command_for(name)
        configured || DEFAULT_COMMANDS.fetch(name)
      end

      # GHA pin inventory is a workspace-level release preflight, not a member
      # bundle operation. The installed RubyGems wrapper calls Gem.use_gemdeps,
      # which can load the member's Gemfile and make an otherwise independent
      # pin scan fail on unpublished sibling gems. Run the gem's actual
      # executable so this phase uses the shared installed tool and cache.
      def standalone_gha_sha_pins_command(command_text)
        argv = command_text.is_a?(Array) ? command_text.map(&:to_s) : Shellwords.split(command_text.to_s)
        executable_index = argv.index { |token| File.basename(token) == "kettle-gha-pins" }
        return command_text unless executable_index

        executable = installed_gem_executable("kettle-gha-pins", "kettle-gha-pins")
        return command_text unless executable

        [RbConfig.ruby, executable, *argv[(executable_index + 1)..]]
      rescue Gem::LoadError
        command_text
      end

      # The family changelog phase must run the standalone published tool. A
      # member's generated bin/kettle-changelog wrapper belongs to kettle-dev
      # and can no longer resolve the executable after kettle-changelog moved
      # into its own gem. Calling the gem's executable directly also avoids
      # Gem.use_gemdeps loading an unrelated member Gemfile.
      def standalone_kettle_changelog_command(command_text)
        argv = command_text.is_a?(Array) ? command_text.map(&:to_s) : Shellwords.split(command_text.to_s)
        executable_index = argv.index { |token| File.basename(token) == "kettle-changelog" }
        return command_text unless executable_index

        executable = installed_gem_executable("kettle-changelog", "kettle-changelog")
        return command_text unless executable

        [RbConfig.ruby, executable, *argv[(executable_index + 1)..]]
      rescue Gem::LoadError
        command_text
      end

      def installed_gem_executable(gem_name, executable_name)
        spec_executable = begin
          spec = Gem::Specification.find_by_name(gem_name)
          File.join(spec.full_gem_path, "exe", executable_name)
        rescue Gem::LoadError
          nil
        end
        return spec_executable if spec_executable && File.file?(spec_executable)

        candidates = Gem.path.flat_map do |gem_path|
          Paths.glob(gem_path, "gems", "#{gem_name}-*", "exe", executable_name)
        end
        candidates.max_by do |candidate|
          directory = File.basename(File.dirname(candidate, 2))
          version = directory.delete_prefix("#{gem_name}-")
          Gem::Version.new(version)
        rescue ArgumentError
          Gem::Version.new("0")
        end
      end

      def template_command(member)
        command_text = config.template_command || default_template_command(member)
        command_text = localize_kettle_jem_template_command(command_text, member: member)
        command_text = append_template_family_args(command_text) if kettle_jem_template_command?(command_text)
        append_template_skip_commit(command_text)
      end

      def template_prepare_command(member)
        command_text = template_prepare_command_from(config.template_command || default_template_command(member))
        command_text = standalone_kettle_jem_prepare_command(command_text, member: member)
        command_text = append_template_family_args(command_text)
        append_template_skip_commit(command_text)
      end

      # Use standalone Kettle Jem until the member lockfile proves its local
      # runtime graph is prepared. A source checkout alone does not activate
      # its sibling dependencies; plain Ruby could load older released gems.
      def standalone_kettle_jem_prepare_command(command_text, member:)
        local_executable = local_kettle_jem_executable
        executable = local_executable || installed_gem_executable("kettle-jem", "kettle-jem")
        return command_text unless executable

        array_command = command_text.is_a?(Array)
        argv = array_command ? command_text.map(&:to_s) : Shellwords.split(command_text.to_s)
        executable_index = argv.index { |token| File.basename(token) == "kettle-jem" }
        return command_text unless executable_index
        return command_text if !array_command && argv.any? { |token| %w[&& || ; |].include?(token) }

        return bundle_kettle_jem_command(argv, executable_index) if local_executable && local_kettle_jem_locked_for_member?(member)

        prefix = argv[0...executable_index]
        bundle_exec = prefix.last(2) == %w[bundle exec]
        return command_text unless local_executable || bundle_exec

        prefix = prefix[0...-2] if bundle_exec
        prefix + [RbConfig.ruby, executable] + argv[(executable_index + 1)..]
      rescue ArgumentError
        command_text
      end

      def template_prepare_command_from(command_text)
        if command_text.is_a?(Array)
          argv = command_text.map(&:to_s)
          index = argv.index("install")
          return argv unless index

          argv[index] = "prepare"
          argv
        else
          command_text.to_s.sub(/\bkettle-jem\s+install\b/, "kettle-jem prepare")
        end
      end

      def append_template_skip_commit(command_text)
        return command_text unless template_skip_commit?(command_text)
        return command_text if command_text.is_a?(Array) && command_text.include?("--skip-commit")
        return [*command_text, "--skip-commit"] if command_text.is_a?(Array)
        return command_text if command_text.include?("--skip-commit")

        "#{command_text} --skip-commit"
      end

      def template_skip_commit?(command_text)
        !commit || deferred_monorepo_template_commit?(command_text: command_text)
      end

      def deferred_monorepo_template_commit?(member = nil, command_text: nil)
        command_text ||= config.template_command || (member ? default_template_command(member) : DEFAULT_COMMANDS.fetch("template"))
        execute && commit && monorepo_template? && kettle_jem_template_command?(command_text)
      end

      def default_template_command(_member)
        DEFAULT_COMMANDS.fetch("template")
      end

      # Sync family sponsors (and shared server/theme/readme defaults) into the
      # member's canonical .kettle/sponsors.yml without overriding member-owned fields.
      def sync_member_corporate_sponsors(member)
        sync_corporate_sponsors_at(member.root, member_name: member.name)
      end

      def sync_corporate_sponsors_at(root_path, member_name: nil)
        family_sponsors_data = config.sponsors_config_for(member_name)
        return if family_sponsors_data.empty?

        path = Config.sponsors_path_for(root_path)
        existing = File.file?(path) ? (YAML.safe_load_file(path, permitted_classes: [Date], aliases: true) || {}) : {}
        merged = Config.merge_sponsors_config(existing, family_sponsors_data)
        updated = Config::SPONSORS_HEADER + merged.to_yaml.sub(/\A---\s*\n/, "")
        return if File.file?(path) && File.read(path) == updated

        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, updated)
      end

      def workflow_env
        {}.tap do |env|
          env.merge!(workflow_family_local_path_env)
          # Member commands are spawned after this workflow's own rebase
          # preflight (or an outer kettle command's): nested kettle tools
          # must not re-sync checkouts mid-run.
          if (execute && RebaseCheck.gated?(command)) || RebaseCheck.nested?
            env[RebaseCheck::NESTED_ENV] = "true"
          end
          if command == "template"
            env["BUNDLE_DISABLE_CHECKSUM_VALIDATION"] = "true"
            env["KETTLE_JEM_TEMPLATE_PROFILE"] = config.template_profile if config.template_profile
            env["KJ_REPOSITORY_TOPOLOGY"] = config.template_repository_topology if config.template_repository_topology
            if monorepo_template?
              template_git_lock_path = template_git_commit_lock_path
              env["KETTLE_JEM_GIT_LOCK"] = template_git_lock_path
              env["KETTLE_JEM_GIT_COMMIT_LOCK"] = template_git_lock_path
            end
          end
          env.merge!(env_overrides)
          if command == "template" && verbose
            env["KETTLE_JEM_VERBOSE"] = "true"
          elsif command == "template" && !debug
            env.merge!(TEMPLATE_QUIET_ENV)
          end
        end
      end

      def workflow_family_local_path_env
        return {} if implicit_single_member_template_root?

        config.family_local_path_env.each_with_object({}) do |(name, default), env|
          env[name] = ENV.key?(name) ? ENV.fetch(name) : default
        end
      end

      def implicit_single_member_template_root?
        return false unless command == "template"
        return false if config.path
        return false unless config.family_mode == "monorepo"
        return false unless members.one?
        return false unless Paths.same?(config.members_root, config.root)
        return false unless Paths.same?(members.first.root, config.root)

        family_env_name = config.family_local_path_env_name
        family_env_name && !env_overrides.key?(family_env_name)
      end

      def command_env
        return bundle_update_env if %w[bup bupb update-bundler].include?(command)

        workflow_env
      end

      def bundle_update_env
        env = workflow_env.merge(release_lockfile_local_path_env_overrides)
        explicit_local_path_env_overrides.each { |key, value| env[key] = value }
        env
      end

      # A bundle update that will re-resolve against registries only (release
      # mode): the family's own local-path switch resolves to disabled, so the
      # update is expected to produce a publishable lockfile. Local-mode
      # updates (deps-local, bup with the switch enabled) intentionally keep
      # local pins and must not trigger the pre-clean.
      def release_mode_bundle_update?
        name = config.family_local_path_env_name
        return false unless name

        value = bundle_update_env.fetch(name, "")
        !local_path_env_value?(value)
      end

      # Removes unreleased installed gems before a release-mode re-resolution
      # pins them again. No-ops when everything installed is published; see
      # ReleasePreClean for why this must run before, not after, the update.
      def release_pre_clean_results(runner:)
        ReleasePreClean.new(
          config: config,
          members: family_root_bundle_update_required? ? members + [family_member] : members,
          execute: execute,
          runner: runner
        ).results
      end

      def explicit_local_path_env_overrides
        ENV.to_h.merge(env_overrides).each_with_object({}) do |(key, value), overrides|
          next unless key.end_with?("_DEV", "_LOCAL") || config.release_disable_local_path_env.include?(key)
          next unless local_path_env_requested?(key)

          overrides[key] = value
        end
      end

      def monorepo_template?
        command == "template" && config.family_mode == "monorepo"
      end

      def template_git_commit_lock_path
        File.join(git_common_dir(config.root), "kettle-family-template-commit.lock")
      end

      def git_common_dir(root)
        stdout, _stderr, status = Open3.capture3("git", "rev-parse", "--git-common-dir", chdir: root)
        return File.expand_path(stdout.strip, root) if status.success? && !stdout.strip.empty?

        File.join(root, ".git")
      end

      def kettle_jem_template_command?(command_text)
        if command_text.is_a?(Array)
          command_text.map(&:to_s).any? { |token| token == "kettle-jem" || File.basename(token) == "kettle-jem" }
        else
          command_text.to_s.include?("kettle-jem")
        end
      end

      def localize_kettle_jem_template_command(command_text, member:)
        executable = local_kettle_jem_executable
        return command_text unless executable

        array_command = command_text.is_a?(Array)
        argv = array_command ? command_text.map(&:to_s) : Shellwords.split(command_text.to_s)
        index = argv.index("kettle-jem")
        return command_text unless index
        return command_text if !array_command && argv.any? { |token| %w[&& || ; |].include?(token) }

        return bundle_kettle_jem_command(argv, index) if local_kettle_jem_locked_for_member?(member)

        prefix = argv[0...index]
        prefix = prefix[0...-2] if prefix.last(2) == %w[bundle exec]
        prefix + [RbConfig.ruby, executable] + argv[(index + 1)..]
      rescue ArgumentError
        command_text
      end

      def local_kettle_jem_executable
        root = template_local_kettle_jem_root
        return nil unless root

        candidate = File.join(root, "kettle-jem", "exe", "kettle-jem")
        File.file?(candidate) ? candidate : nil
      end

      def template_local_kettle_jem_root
        values = [
          env_overrides["STRUCTUREDMERGE_DEV"],
          workflow_family_local_path_env["STRUCTUREDMERGE_DEV"],
          ENV["STRUCTUREDMERGE_DEV"]
        ].compact.map(&:to_s).map(&:strip)
        values.find do |value|
          !value.empty? &&
            !%w[false 0 no off].include?(value.downcase) &&
            File.directory?(File.join(value, "kettle-jem"))
        end
      end

      def append_template_family_args(command_text)
        args = []
        if verbose
          args << "--verbose" unless command_includes_arg?(command_text, "--verbose")
        else
          args << "--quiet" unless command_includes_arg?(command_text, "--quiet")
        end
        args << "--events" unless command_includes_arg?(command_text, "--events")
        append_command_args(command_text, args)
      end

      def start_template_progress(workflow_members, heading: nil, extra_members: [])
        progress = WorkflowProgress.new(
          io: progress_io,
          label: "templating",
          total: workflow_members.length,
          jobs: template_jobs(workflow_members),
          members: workflow_members + Array(extra_members),
          heading: heading
        )
        progress.start
        progress
      end

      def start_template_member_progress(progress, member, progress_key: member.name, progress_label: member.name)
        progress&.start_member(
          member,
          total: template_phase_total(member),
          status: template_initial_status(member),
          **template_progress_identity_options(member, progress_key, progress_label)
        )
      end

      def start_release_progress(release_members)
        waves = release_waves(release_members)
        wave_numbers = waves.each_with_index.flat_map do |wave, index|
          wave.map { |member| [member.name, index + 1] }
        end.to_h
        # The pane is a schedule view: list members in execution order (wave
        # plan order, queueing order within each wave), not raw member order.
        progress = WorkflowProgress.new(
          io: progress_io,
          label: release_progress_label,
          total: release_members.length,
          jobs: release_jobs(release_members),
          members: waves.flatten,
          waves: wave_numbers
        )
        progress.start
        progress
      end

      def start_gha_sha_pins_progress(workflow_members)
        @gha_sha_pins_progress = WorkflowProgress.new(
          io: progress_io,
          label: "pinning GitHub Actions",
          total: workflow_members.length,
          jobs: jobs || 1,
          members: workflow_members
        )
        @gha_sha_pins_progress.start
        @gha_sha_pins_progress
      end

      def start_release_preflight_progress(phases)
        return nil unless progress_io

        phase_label = (phases.length == 1) ? "phase" : "phases"
        WorkflowProgress.new(
          io: progress_io,
          label: "release preflight",
          total: phases.length,
          jobs: 1,
          members: [release_preflight_progress_member],
          heading: "release preflight #{phases.length} #{phase_label}:"
        )
      end

      def release_preflight_progress_member
        @release_preflight_progress_member ||= PreflightProgressMember.new("preflight")
      end

      def template_phase_total(member = nil)
        total = 1
        total += 2 if config.normalize_lockfiles?
        total += 1 if member.nil? || template_prepares_dependencies?(member)
        total += 1 if deferred_monorepo_template_commit?(member)
        total
      end

      # Progress denominator for one member's release. The base four are
      # check, published_version_check, release_changelog and release_build.
      #
      # This must stay in step with what append_release_internal_checks emits:
      # Progress#increment_member_count clamps the count to the total, so a
      # total that is too low silently saturates the progress display instead
      # of failing. Adding a release-internal phase without raising this base
      # would leave every member showing its final count early.
      def release_phase_total(member = nil)
        total = 4
        if member
          normalize = normalize_release_lockfiles?(member)
          total += 2 if normalize
          total += 1 if execute && normalize
        elsif config.release_normalize_lockfiles?
          total += 2
        end
        total += 1 if tag
        total += 1 if push
        total
      end

      def release_progress_label
        if release_phase == "release_publish"
          "publishing"
        else
          "releasing"
        end
      end

      def release_command_log_path(member, phase)
        return nil unless execute

        File.join(release_log_dir, "#{safe_log_name(member.name)}-#{safe_log_name(phase)}.log")
      end

      def release_log_dir
        @release_log_dir ||= File.join(config.root, "tmp", "kettle-family", "release-#{Time.now.strftime("%Y%m%d-%H%M%S")}-#{$$}")
      end

      def safe_log_name(value)
        value.to_s.gsub(/[^A-Za-z0-9_.-]+/, "_")
      end

      def template_initial_status(member = nil)
        return "prepare_lockfiles" if config.normalize_lockfiles?
        return "prepare_template_dependencies" if member.nil? || template_prepares_dependencies?(member)

        "template"
      end

      def template_prepares_dependencies?(member)
        command_text = config.template_command || default_template_command(member)
        kettle_jem_template_command?(command_text)
      end

      def emit_member_result_progress(member, result, progress:, progress_key: member.name, progress_label: member.name)
        return unless result

        progress&.advance(
          member,
          status: result.phase,
          success: result.ok?,
          mark: command_result_progress_mark(result),
          **template_progress_identity_options(member, progress_key, progress_label)
        )
      end

      def command_result_progress_mark(result)
        return "S" if result.skipped

        result.ok? ? "." : "F"
      end

      def template_member_finish_status(result)
        template_summary_label(template_changed_file_count(result), template_file_outcomes(result))
      end

      def release_member_finish_status(result)
        result.skipped ? "skipped #{result.phase}" : result.phase
      end

      def emit_template_progress_summary(results, progress:)
        return unless progress

        successful_names = successful_template_member_names(results)
        template_results = results.select do |result|
          result.phase == "template" && (!result.ok? || successful_names.include?(result.member_name))
        end
        changed_files = template_results.sum { |result| template_changed_file_count(result) }
        outcome_counts = template_results.map { |result| template_file_outcomes(result) }
        progress.stop
        progress.summary(template_progress_summary_label(template_results, changed_files, outcome_counts))
      end

      def successful_template_member_names(results)
        results.group_by(&:member_name).filter_map do |member_name, member_results|
          next unless member_results.any? { |result| result.phase == "template" }
          next unless member_results.all?(&:ok?)

          member_name
        end
      end

      def emit_release_progress_summary(results, progress:)
        return unless progress

        release_results = results.select do |result|
          result.phase == release_phase || result.phase == "release_skip" || result.phase == "release_blocked"
        end
        progress.stop
        progress.summary("release summary: #{release_results.count(&:ok?)}/#{release_results.length} members ok")
      end

      def template_event_line_handler(member, progress: nil, progress_key: member.name, progress_label: member.name)
        lambda do |line|
          event = parse_template_event(line)
          next false unless event

          if progress_io
            if verbose || debug
              emit_template_event_progress(member, event)
            elsif progress&.tty?
              emit_template_event_status(member, event, progress: progress, progress_key: progress_key, progress_label: progress_label)
            end
          end
          true
        end
      end

      def release_event_line_handler(member, progress: nil, state: nil)
        lambda do |line|
          event = parse_template_event(line)
          next false unless event

          step = self.class.release_event_resume_step(event)
          state[:failed_step] = step if state && step

          @event_tape&.call(event.merge("member" => member.name))

          if progress_io
            if suppress_release_secret_provider_event?(event, progress: progress)
              next true
            elsif verbose || debug
              emit_release_event_progress(member, event)
            elsif progress&.tty?
              emit_release_event_status(member, event, progress: progress)
            end
          end
          true
        end
      end

      def gha_sha_pins_event_line_handler(member)
        return nil unless progress_io || @event_tape

        lambda do |line|
          event = parse_template_event(line)
          next false unless event && event["type"].to_s.start_with?("gha_sha_pins")

          @event_tape&.call(event.merge("member" => member.name))
          if progress_io && (verbose || debug)
            emit_gha_sha_pins_event_progress(member, event)
          elsif progress_io && @gha_sha_pins_progress
            emit_gha_sha_pins_event_status(member, event, progress: @gha_sha_pins_progress)
          end
          true
        end
      end

      def emit_gha_sha_pins_event_progress(member, event)
        action = event["action"].to_s
        mark = (event["status"].to_s == "failed") ? "F" : "."
        label = [action, event["path"], event["action_ref"]].map(&:to_s).reject(&:empty?).join(":")
        emit_template_event_line(member, mark, label)
      end

      def emit_gha_sha_pins_event_status(member, event, progress:)
        action = event["action"].to_s
        status = case event["type"].to_s
        when "gha_sha_pins_start"
          "discovering workflows"
        when "gha_sha_pins_action"
          "actions: #{(event["cache"] == "hit") ? "cached" : "live"}"
        when "gha_sha_pins_summary"
          "#{event["changed_files"].to_i} files, #{event["updates"].to_i} updates"
        else
          action.empty? ? "processing" : action
        end
        mark = (event["status"].to_s == "failed") ? "F" : nil
        progress.update(member, status: status, mark: mark, secondary: release_event_secondary_progress(event))
      end

      def suppress_release_secret_provider_event?(event, progress:)
        return false unless event["type"] == "secret_provider"
        return false unless progress

        case event["action"].to_s
        when "prompt_request", "manual_prompt"
          progress.notification(secret_provider_notification_label(event))
        when "prompt_response"
          progress.notification("")
        end

        # Prompt and provider status are transient operator notifications, not
        # tape events. Keeping them out of the member row prevents external
        # prompt output from competing with the fixed-width event tape.
        # A TTY always has a dedicated notification line. Prompt/provider
        # events must never fall through to the member-row event tape, even
        # when verbose or debug output is enabled.
        progress.tty?
      end

      def parse_template_event(line)
        self.class.parse_ndjson_event(line)
      end

      def emit_template_event_progress(member, event)
        case event["type"]
        when "phase_start"
          emit_template_event_line(member, ">", event["phase"].to_s)
        when "phase_finish"
          emit_template_event_line(member, phase_finish_event_mark(event), event["phase"].to_s)
        when "recipe"
          path = event["path"].to_s
          emit_template_event_line(member, template_event_mark(event, changed_mark: "*"), path)
        when "post_apply_step", "command_step"
          label = [event["phase"], event["name"]].map(&:to_s).reject(&:empty?).join(":")
          emit_template_event_line(member, template_event_mark(event), label)
        when "diagnostic"
          emit_template_event_line(member, "!", diagnostic_event_label(event))
        when "summary"
          emit_template_event_line(member, "done", template_event_summary_label(event))
        end
      end

      def emit_template_event_status(member, event, progress:, progress_key: member.name, progress_label: member.name)
        status = case event["type"]
        when "phase_start", "phase_finish"
          event["phase"].to_s
        when "recipe"
          event["path"].to_s
        when "post_apply_step", "command_step"
          [event["phase"], event["name"]].map(&:to_s).reject(&:empty?).join(":")
        when "diagnostic"
          diagnostic_event_label(event)
        when "summary"
          template_event_summary_label(event)
        end
        mark = template_event_status_mark(event)
        if status && !status.empty?
          progress&.update(
            member,
            status: status,
            mark: mark,
            **template_progress_identity_options(member, progress_key, progress_label)
          )
        end
      end

      def template_progress_identity_options(member, progress_key, progress_label)
        return {} if progress_key == member.name && progress_label == member.name

        {key: progress_key, label: progress_label}
      end

      def emit_release_event_progress(member, event)
        case event["type"]
        when "run_start"
          emit_template_event_line(member, ">", "release")
        when "command_step"
          emit_template_event_line(member, template_event_mark(event), command_step_event_label(event))
        when "secret_provider"
          emit_template_event_line(member, release_event_status_mark(event), secret_provider_event_label(event))
        when "remote_parity"
          emit_template_event_line(member, release_event_status_mark(event), remote_parity_event_label(event))
        when "ci_monitor"
          emit_template_event_line(member, release_event_status_mark(event), ci_monitor_event_label(event))
        when "pre_release"
          emit_template_event_line(member, release_event_status_mark(event), pre_release_event_label(event))
        when "changelog"
          emit_template_event_line(member, release_event_status_mark(event), changelog_event_label(event))
        when "release_lockfile"
          emit_template_event_line(member, release_event_status_mark(event), release_lockfile_event_label(event))
        when "release_probe"
          emit_template_event_line(member, release_event_status_mark(event), release_probe_event_label(event))
        when "diagnostic"
          emit_template_event_line(member, "!", diagnostic_event_label(event))
        when "summary"
          emit_template_event_line(member, phase_finish_event_mark(event), event["status"].to_s)
        end
      end

      def emit_release_event_status(member, event, progress:)
        status = case event["type"]
        when "run_start"
          "release"
        when "command_step"
          command_step_event_label(event)
        when "secret_provider"
          secret_provider_event_label(event, include_count: false)
        when "remote_parity"
          remote_parity_event_label(event)
        when "ci_monitor"
          ci_monitor_event_label(event, include_count: false)
        when "pre_release"
          pre_release_event_label(event)
        when "changelog"
          changelog_event_label(event)
        when "release_lockfile"
          release_lockfile_event_label(event, include_count: false)
        when "release_probe"
          release_probe_event_label(event, include_count: false)
        when "diagnostic"
          diagnostic_event_label(event)
        when "summary"
          event["status"].to_s
        end
        mark = release_event_status_mark(event)
        progress&.update(member, status: status, mark: mark, secondary: release_event_secondary_progress(event)) if status && !status.empty?
      end

      def release_event_secondary_progress(event)
        [
          [event["completed"], event["total"]],
          [event["attempt"], event["attempts"]],
          [event["queued"], event["total"]]
        ].each do |current, total|
          next unless current.is_a?(Integer) && total.is_a?(Integer)
          next if current.negative? || total <= 0

          return "(#{current}/#{total})"
        end
        nil
      end

      def release_event_status_mark(event)
        case event["type"]
        when "run_start"
          ">"
        when "command_step"
          template_event_mark(event)
        when "secret_provider"
          template_event_mark(event)
        when "remote_parity"
          template_event_mark(event)
        when "ci_monitor"
          template_event_mark(event)
        when "pre_release"
          template_event_mark(event)
        when "changelog"
          template_event_mark(event)
        when "release_lockfile"
          template_event_mark(event)
        when "release_probe"
          template_event_mark(event)
        when "diagnostic"
          "!"
        when "summary"
          phase_finish_event_mark(event)
        end
      end

      def template_event_status_mark(event)
        case event["type"]
        when "phase_start"
          ">"
        when "phase_finish"
          phase_finish_event_mark(event)
        when "recipe"
          template_event_mark(event, changed_mark: "*")
        when "post_apply_step", "command_step"
          template_event_mark(event)
        when "diagnostic"
          "!"
        end
      end

      def secret_provider_event_label(event, include_count: true)
        action = event["action"].to_s
        purpose = event["purpose"].to_s
        label = event["label"].to_s
        source = event["source"].to_s
        parts = ["secret"]
        parts << action unless action.empty?
        parts << purpose unless purpose.empty?
        parts << label unless label.empty?
        parts << source if purpose.empty? && label.empty? && !source.empty?
        parts << "#{event["queued"]}/#{event["total"]}" if include_count && event["queued"] && event["total"]
        parts.join(":")
      end

      def secret_provider_notification_label(event)
        action = event["action"].to_s
        return "👀 🔒 watch for authorization prompt" if action == "prompt_request"

        event["label"].to_s
      end

      def command_step_event_label(event)
        parts = [event["phase"], event["name"]].map(&:to_s).reject(&:empty?)
        summary = event["summary"].to_s
        parts << summary unless summary.empty?
        parts.join(":")
      end

      def remote_parity_event_label(event)
        action = event["action"].to_s
        remote = event["remote"].to_s
        trunk = event["trunk"].to_s
        parts = ["remote"]
        parts << action unless action.empty?
        parts << remote unless remote.empty?
        parts << trunk if remote.empty? && !trunk.empty?
        parts.join(":")
      end

      def ci_monitor_event_label(event, include_count: true)
        action = event["action"].to_s
        provider = event["provider"].to_s
        remaining = Array(event["remaining"]).map(&:to_s).reject(&:empty?)
        if action == "github_tick" && !remaining.empty?
          wait_label = (remaining.length == 1) ? remaining.first : "#{remaining.first} (+#{remaining.length - 1})"
          parts = ["ci", "wait", wait_label]
          parts << "#{event["completed"]}/#{event["total"]}" if include_count && event["completed"] && event["total"]
          return parts.join(":")
        end

        target = event["workflow"].to_s
        target = "pipeline" if target.empty? && provider == "gitlab"
        parts = ["ci"]
        parts << action unless action.empty?
        parts << provider unless provider.empty?
        parts << target unless target.empty?
        if include_count && event["completed"] && event["total"]
          parts << "#{event["completed"]}/#{event["total"]}"
        end
        completed_workflow = event["completed_workflow"].to_s
        parts << completed_workflow unless completed_workflow.empty? || completed_workflow == target
        parts.join(":")
      end

      def pre_release_event_label(event)
        action = event["action"].to_s
        check = event["check"].to_s
        parts = ["pre"]
        parts << action unless action.empty?
        parts << check unless check.empty?
        parts.join(":")
      end

      def changelog_event_label(event)
        action = event["action"].to_s
        plan = event["plan"].to_s
        parts = ["changelog"]
        parts << action unless action.empty?
        parts << plan unless plan.empty? || action == "coverage"
        parts.join(":")
      end

      def release_lockfile_event_label(event, include_count: true)
        action = event["action"].to_s
        stage = event["stage"].to_s
        stage = stage.tr(" ", "_")
        parts = ["lockfile"]
        parts << action unless action.empty?
        parts << stage unless stage.empty?
        parts << "#{event["attempt"]}/#{event["attempts"]}" if include_count && event["attempt"] && event["attempts"]
        parts.join(":")
      end

      def release_probe_event_label(event, include_count: true)
        action = event["action"].to_s
        gem_name = event["gem"].to_s
        version = event["version"].to_s
        parts = ["probe"]
        parts << action unless action.empty?
        parts << [gem_name, version].reject(&:empty?).join("-")
        parts << "#{event["attempt"]}/#{event["attempts"]}" if include_count && event["attempt"] && event["attempts"]
        parts.reject(&:empty?).join(":")
      end

      def github_release_event_label(event, include_count: true)
        parts = ["github_release", event["action"].to_s]
        asset = event["asset"].to_s
        parts << asset unless asset.empty?
        parts << "#{event["attempt"]}/#{event["attempts"]}" if include_count && event["attempt"] && event["attempts"]
        parts.reject(&:empty?).join(":")
      end

      def github_release_event_mark(event)
        return "F" if event["status"].to_s == "failed"
        return "." if event["status"].to_s == "ok"

        ">"
      end

      def diagnostic_event_label(event)
        message = event["message"]
        return message.to_s unless message.to_s.empty? || message.is_a?(Hash)

        kind = event["kind"].to_s
        return kind unless kind.empty?
        return "diagnostic" unless message.is_a?(Hash)

        nested_kind = message["kind"].to_s
        nested_kind.empty? ? "diagnostic" : nested_kind
      end

      def emit_template_event_line(member, mark, label)
        return if label.to_s.empty? || !progress_io

        synchronize_template_progress do
          progress_io.puts("[#{member.name}] #{mark} #{label}")
          progress_io.flush if progress_io.respond_to?(:flush)
        end
      end

      def template_event_mark(event, changed_mark: ".")
        mark = event["mark"].to_s
        return mark unless mark.empty?

        event["changed"] ? changed_mark : "."
      end

      def phase_finish_event_mark(event)
        return "F" if event["status"].to_s == "failed"

        "."
      end

      def synchronize_template_progress(&block)
        @template_progress_mutex.synchronize(&block)
      end

      def template_changed_file_count(result)
        event_count = template_changed_file_count_from_events(result.stdout)
        return event_count if event_count

        payload = JSON.parse(result.stdout.to_s)
        Array(payload["changed_files"] || payload[:changed_files]).length if payload.is_a?(Hash)
      rescue JSON::ParserError
        match = result.stdout.to_s.match(/(?:install|apply|prepare|template):\s+(\d+)\s+changed file/)
        return match[1].to_i if match

        0
      end

      def template_changed_file_count_from_events(output)
        summaries = output.to_s.lines.filter_map do |line|
          event = parse_template_event(line)
          event if event && event["type"] == "summary"
        end
        return nil if summaries.empty?

        changed_files = summaries.flat_map { |event| Array(event["changed_files"] || event[:changed_files]) }
        changed_files = changed_files.map(&:to_s).reject(&:empty?).uniq
        return changed_files.length unless changed_files.empty?

        summary = summaries.reverse.find { |event| event.key?("changed_count") }
        summary&.fetch("changed_count")&.to_i
      end

      def template_file_outcomes(result)
        summaries = result.stdout.to_s.lines.filter_map do |line|
          event = parse_template_event(line)
          event if event && event["type"] == "summary"
        end
        summary = summaries.reverse.find { |event| template_file_outcome_event?(event) }
        return unless summary

        {
          checksum_hits: summary.fetch("checksum_hit_count").to_i,
          checksum_protected: summary.fetch("checksum_protected_count").to_i,
          unchanged: summary.fetch("unchanged_count").to_i
        }
      end

      def template_file_outcome_event?(event)
        event.key?("checksum_hit_count") && event.key?("checksum_protected_count") && event.key?("unchanged_count")
      end

      def template_event_summary_label(event)
        template_summary_label(
          event["changed_count"].to_i,
          template_file_outcome_event?(event) ? {
            checksum_hits: event.fetch("checksum_hit_count").to_i,
            checksum_protected: event.fetch("checksum_protected_count").to_i,
            unchanged: event.fetch("unchanged_count").to_i
          } : nil
        )
      end

      def template_progress_summary_label(template_results, changed_files, outcome_counts)
        label = "template summary: #{template_results.count(&:ok?)}/#{members.length} members ok"
        return "#{label}, #{template_summary_label(changed_files)}" if outcome_counts.empty? || !outcome_counts.all?

        totals = outcome_counts.each_with_object({checksum_hits: 0, checksum_protected: 0, unchanged: 0}) do |outcomes, memo|
          memo[:checksum_hits] += outcomes.fetch(:checksum_hits)
          memo[:checksum_protected] += outcomes.fetch(:checksum_protected)
          memo[:unchanged] += outcomes.fetch(:unchanged)
          memo
        end
        "#{label}, #{template_summary_label(changed_files, totals)}"
      end

      def template_summary_label(changed_files, outcomes = nil)
        changed_label = "#{changed_files} file#{"s" unless changed_files == 1} changed"
        return changed_label unless outcomes

        protected_label = if outcomes.fetch(:checksum_protected).positive?
          ", #{outcomes.fetch(:checksum_protected)} checksum-protected changes"
        else
          ""
        end
        "#{outcomes.fetch(:checksum_hits)} checksum hits#{protected_label}, #{outcomes.fetch(:unchanged)} unchanged, #{changed_label}"
      end

      def normalize_lockfiles(member:, runner:, memo:, phase:, commit_changes: true)
        return unless config.normalize_lockfiles?

        env = if template_lockfile_phase?(phase)
          template_bundler_update_env(template_prepare_env, member)
        else
          workflow_env
        end
        result = runner.call(
          member: member,
          phase: phase,
          command: normalize_lockfiles_command(member: member, phase: phase),
          env: env
        )
        if template_prepare_lockfiles_phase?(phase) && repair_checksum_mismatches(member, result)
          result = runner.call(
            member: member,
            phase: phase,
            command: normalize_lockfiles_command(member: member, phase: phase),
            env: env
          )
        end
        if checksum_option_unsupported?(result)
          recovery = runner.call(
            member: member,
            phase: "#{phase}_bundler_recovery",
            command: pinned_bundler_update_command,
            env: env
          )
          memo << recovery
          return unless recovery.ok?

          result = runner.call(
            member: member,
            phase: phase,
            command: normalize_lockfiles_command(member: member, phase: phase, skip_checksum_option: true),
            env: env
          )
        end
        if template_lockfile_phase?(phase) && recoverable_bundle_failure?(result)
          recover_template_lockfiles(member: member, runner: runner, memo: memo, phase: "#{phase}_recovery", commit_changes: commit_changes)
          return unless memo.last&.ok?

          result = runner.call(
            member: member,
            phase: phase,
            command: normalize_lockfiles_command(member: member, phase: phase),
            env: env
          )
        end
        memo << result
      end

      def recover_template_lockfiles(member:, runner:, memo:, phase:, commit_changes: true)
        result = runner.call(
          member: member,
          phase: phase,
          command: normalize_lockfiles_command(member: member, phase: "prepare_lockfiles"),
          env: template_lockfile_recovery_env(member)
        )
        memo << result
        return unless memo.last&.ok?

        return unless commit_changes

        commit_normalized_lockfiles(branch_members: [member], runner: runner, memo: memo, reason: "reset", force: true)
      end

      def transient_cached_gemspec_failure?(result)
        return false unless execute && result && !result.ok?

        BundlerRetry.transient?(result)
      end

      def recoverable_bundle_failure?(result)
        return false unless execute && !result.ok?

        output = [result.stdout, result.stderr].join("\n")
        output.match?(/Bundler::(?:GemNotFound|VersionConflict)|Could not (?:find|resolve) |already activated .* but your Gemfile requires/)
      end

      # `kettle-jem prepare` boots with RUBYOPT=-rbundler/setup, so ruby
      # materializes the member's current lockfile before any kettle-jem code
      # (including prepare's own RUBYOPT-stripped repair `bundle install`) can
      # run. When the lockfile pins gems absent from the runner's gemset, the
      # boot dies with Bundler's materialize message; the lockfile recovery
      # phase only re-locks and never installs gems, so the retry crashes
      # identically. The repair is a RUBYOPT-stripped `bundle install` against
      # the member bundle. Resolution-time failures ("Could not find gem 'x'
      # in source at ...") name a different message and stay on the lockfile
      # recovery path.
      def boot_materialize_gem_not_found?(result)
        return false unless execute && !result.ok?

        [result.stdout, result.stderr].join("\n").match?(/Could not find .+ in locally installed gems \(Bundler::GemNotFound\)/)
      end

      def checksum_option_unsupported?(result)
        return false unless execute && !result.ok?

        [result.stdout, result.stderr].join("\n").match?(/Unknown switches? .*--add-checksums/)
      end

      def template_lockfile_recovery_env(member = nil)
        # A failed template preparation can be caused by an unreleased sibling
        # version. Recover in the template graph, not the release graph, so
        # Bundler uses the configured monorepo paths.
        template_bundler_update_env(execution_profile(template_execution_profile, workflow_env), member)
      end

      def normalize_lockfiles_command(member:, phase:, skip_checksum_option: false)
        configured = config.normalize_lockfiles_command
        return configured unless template_prepare_lockfiles_phase?(phase)
        return %w[bundle install] if bundle_update_command?(configured) && !File.file?(File.join(member.root, "Gemfile.lock"))

        lock_targets = PRE_TEMPLATE_BOOTSTRAP_GEMS.select { |gem_name| member_declares_or_locks_gem?(member, gem_name) }
        command = if bundle_lock_command?(configured)
          append_bundle_lock_update_targets(configured, lock_targets)
        else
          lock_targets.reduce(configured) do |command_text, gem_name|
            append_command_arg(command_text, gem_name)
          end
        end
        command = remove_command_arg(command, "nomono") unless member_declares_or_locks_gem?(member, "nomono")
        skip_checksum_option ? remove_command_arg(command, "--add-checksums") : command
      end

      def bundle_update_command?(command_text)
        argv = command_text.is_a?(Array) ? command_text.map(&:to_s) : Shellwords.split(command_text.to_s)
        bundle_index = argv.index("bundle")
        bundle_index && argv[bundle_index + 1] == "update"
      rescue ArgumentError
        false
      end

      def bundle_lock_command?(command_text)
        argv = leading_command_argv(command_text)
        bundle_index = argv.index("bundle")
        bundle_index && argv[bundle_index + 1] == "lock"
      end

      def append_bundle_lock_update_targets(command_text, targets)
        return command_text if targets.empty?

        if command_text.is_a?(Array)
          argv = command_text.map(&:to_s)
          return append_bundle_lock_update_targets_to_argv(argv, targets)
        end

        command, separator, remainder = command_text.to_s.partition(/\s(?:&&|\|\||;)\s/)
        argv = append_bundle_lock_update_targets_to_argv(Shellwords.split(command), targets)
        [Shellwords.join(argv), separator, remainder].join
      rescue ArgumentError
        command_text
      end

      def append_bundle_lock_update_targets_to_argv(argv, targets)
        bundle_index = argv.index("bundle")
        return argv unless bundle_index && argv[bundle_index + 1] == "lock"

        update_index = argv.each_index.find do |index|
          index >= bundle_index + 2 && argv[index] == "--update"
        end
        unless update_index
          argv.insert(bundle_index + 2, "--update")
          update_index = bundle_index + 2
        end
        additions = targets.reject { |target| argv.include?(target) }
        argv.insert(update_index + 1, *additions)
        argv
      end

      def leading_command_argv(command_text)
        return command_text.map(&:to_s) if command_text.is_a?(Array)

        command_text.to_s.partition(/\s(?:&&|\|\||;)\s/).first.then { |command| Shellwords.split(command) }
      rescue ArgumentError
        []
      end

      def append_command_arg(command_text, arg)
        return command_text if normalize_command_includes_arg?(command_text, arg)

        return append_command_arg_to_argv(command_text.map(&:to_s), arg) if command_text.is_a?(Array)

        # CommandRunner executes String commands through `sh -c`. Ruby has no
        # shell AST, so only parse the leading command segment and retain a
        # configured compound-command operator and its remaining segments.
        command, separator, remainder = command_text.to_s.partition(/\s(?:&&|\|\||;)\s/)
        argv = append_command_arg_to_argv(Shellwords.split(command), arg)
        [argv.shelljoin, separator, remainder].join
      rescue ArgumentError
        "#{command_text} #{Shellwords.escape(arg)}"
      end

      def append_command_arg_to_argv(argv, arg)
        update_index = argv.index("update")
        if update_index
          option_index = argv[(update_index + 1)..]&.index { |token| token.start_with?("-") }
          insert_index = option_index ? update_index + 1 + option_index : argv.length
          argv.insert(insert_index, arg)
        else
          argv << arg
        end
        argv
      end

      def remove_command_arg(command_text, arg)
        return command_text.map(&:to_s).reject { |token| token == arg } if command_text.is_a?(Array)

        # CommandRunner executes String commands through `sh -c`; Shellwords
        # cannot round-trip shell operators such as `&&` without turning them
        # into literal arguments. Remove this known standalone option in place.
        command_text.to_s.gsub(/(?<!\S)#{Regexp.escape(arg)}(?=\s|\z)/, "").gsub(/[ \t]{2,}/, " ").strip
      end

      def normalize_command_includes_arg?(command_text, arg)
        argv = if command_text.is_a?(Array)
          command_text.map(&:to_s)
        else
          Shellwords.split(command_text.to_s)
        end
        argv.include?(arg)
      rescue ArgumentError
        false
      end

      def member_lockfile_contains_gem?(member, gem_name)
        lockfile = File.join(member.root, "Gemfile.lock")
        return false unless File.file?(lockfile)

        File.readlines(lockfile).any? { |line| line.match?(/\A    #{Regexp.escape(gem_name)} \(/) }
      end

      def member_declares_or_locks_gem?(member, gem_name)
        return true if member_lockfile_contains_gem?(member, gem_name)

        gemfile = File.join(member.root, "Gemfile")
        return false unless File.file?(gemfile)

        parsed = Kettle::Dev::VersionBump.parse_source(File.read(gemfile), gemfile)
        Kettle::Dev::VersionBump.each_node(parsed.value).any? do |node|
          node.is_a?(Prism::CallNode) && node.name == :gem &&
            node.arguments&.arguments&.first.is_a?(Prism::StringNode) &&
            node.arguments.arguments.first.unescaped == gem_name
        end
      end

      def template_prepare_lockfiles_phase?(phase)
        command == "template" && phase == "prepare_lockfiles"
      end

      def template_lockfile_phase?(phase)
        command == "template" && %w[prepare_lockfiles normalize_lockfiles].include?(phase)
      end

      def repair_checksum_mismatches(member, result)
        return false unless execute
        return false if result.ok?

        line_numbers = checksum_mismatch_lockfile_lines([result.stdout, result.stderr].join("\n"))
        return false if line_numbers.empty?

        lockfile = File.join(member.root, "Gemfile.lock")
        return false unless File.file?(lockfile)

        lines = File.readlines(lockfile)
        line_numbers.sort.reverse_each do |line_number|
          index = line_number - 1
          lines.delete_at(index) if index >= 0 && index < lines.length
        end
        File.write(lockfile, lines.join)
        true
      end

      def checksum_mismatch_lockfile_lines(output)
        output.to_s.scan(/from the lockfile CHECKSUMS at Gemfile\.lock:(\d+):\d+/).flatten.map(&:to_i).uniq
      end

      def prepare_template_dependencies(member:, runner:, memo:, commit_changes: true, wave_jobs: 1)
        command_text = config.template_command || default_template_command(member)
        return true unless kettle_jem_template_command?(command_text)

        result = runner.call(
          member: member,
          phase: "prepare_template_dependencies",
          command: template_prepare_command(member),
          env: template_prepare_env(wave_jobs: wave_jobs, member: member)
        )
        if transient_cached_gemspec_failure?(result)
          sleep(TEMPLATE_GEMSPEC_RETRY_DELAY_SECONDS)
          retry_result = runner.call(
            member: member,
            phase: "prepare_template_dependencies_retry",
            command: template_prepare_command(member),
            env: template_prepare_env(wave_jobs: wave_jobs, member: member)
          )
          unless retry_result.ok?
            retry_result.stderr = [result.stderr, "Initial attempt failed with a transient cached-gemspec error.", retry_result.stderr].compact.reject(&:empty?).join("\n")
          end
          result = retry_result
        end
        if boot_materialize_gem_not_found?(result)
          install_env = template_bundler_update_env(template_prepare_env(wave_jobs: wave_jobs, member: member), member)
          install_result = with_bundle_install_lock(install_env) do
            runner.call(
              member: member,
              phase: "prepare_template_dependencies_install",
              command: %w[bundle install],
              env: install_env
            )
          end
          unless install_result.ok?
            install_result.stderr = [
              result.stderr,
              "Self-healing bundle install could not repair the boot-time Bundler::GemNotFound.",
              install_result.stderr
            ].compact.reject(&:empty?).join("\n")
            memo << install_result
            return false
          end
          memo << install_result
          retry_result = runner.call(
            member: member,
            phase: "prepare_template_dependencies",
            command: template_prepare_command(member),
            env: template_prepare_env(wave_jobs: wave_jobs, member: member)
          )
          unless retry_result.ok?
            retry_result.stderr = [
              "Self-healing bundle install succeeded, but template preparation still fails.",
              retry_result.stderr
            ].compact.reject(&:empty?).join("\n")
          end
          result = retry_result
        end
        if recoverable_bundle_failure?(result)
          recover_template_lockfiles(
            member: member,
            runner: runner,
            memo: memo,
            phase: "prepare_template_dependencies_recovery",
            commit_changes: commit_changes
          )
          if no_release_lockfiles_failure?(memo.last)
            memo.pop
            memo << result
            return false
          end
          return false unless memo.last&.ok?

          result = runner.call(
            member: member,
            phase: "prepare_template_dependencies",
            command: template_prepare_command(member),
            env: template_prepare_env(wave_jobs: wave_jobs, member: member)
          )
        end
        memo << result
        result.ok?
      end

      def no_release_lockfiles_failure?(result)
        result && !result.ok? && [result.stdout, result.stderr].join("\n").include?("kettle-reset: no release lockfiles found")
      end

      def commit_template_changes(member:, runner:, memo:)
        return unless deferred_monorepo_template_commit?(member)
        return unless memo.all?(&:ok?)

        synchronize_template_commit do
          allowed_paths = monorepo_template_allowed_paths(member)
          paths = allowed_paths.empty? ? ["."] : [monorepo_template_relative_root(member)] + allowed_paths
          pathspec = paths.map { |path| Shellwords.escape(path) }.join(" ")
          # With root outputs the pathspecs are family-root relative, so the script changes into the family root itself.
          # A `chdir:` is not enough: the runner wraps member commands in `mise exec -C <member root>`, which wins, and
          # the root-relative pathspecs then match nothing, so the step reports success without committing.
          enter_root = allowed_paths.empty? ? "" : "cd #{Shellwords.escape(config.root)} && "
          memo << runner.call(
            member: member,
            phase: "commit_template",
            chdir: allowed_paths.empty? ? member.root : config.root,
            command: [
              "sh",
              "-c",
              "#{enter_root}if [ -n \"$(git status --porcelain -- #{pathspec})\" ]; then " \
                "git add -A -- #{pathspec} && git commit -m #{Shellwords.escape(template_commit_message(member))} -- #{pathspec}; " \
                "fi"
            ],
            env: workflow_env
          )
        end
      end

      # Kettle Jem commits its own changes for sibling repositories. The final
      # lockfile normalization therefore happens after that commit and needs a
      # separate, deliberately narrow cleanup commit. Monorepos defer the
      # template commit, which already includes the normalized lockfile.
      def commit_template_normalized_gemfile_lock(member:, runner:, memo:, commit_changes:)
        return unless execute && commit_changes && memo.all?
        return if deferred_monorepo_template_commit?(member)

        commit_normalized_lockfiles(
          branch_members: [member],
          runner: runner,
          memo: memo,
          reason: "template",
          paths: ["Gemfile.lock"]
        )
      end

      def template_commit_message(member)
        "🎨 Template #{member.name} by kettle-family"
      end

      def bundle_install_lock_path(env = ENV)
        env_hash = env || {}
        override = (env_hash["KETTLE_DEV_BUNDLE_INSTALL_LOCK"] || ENV["KETTLE_DEV_BUNDLE_INSTALL_LOCK"]).to_s.strip
        return override unless override.empty?

        xdg_state = (env_hash["XDG_STATE_HOME"] || ENV["XDG_STATE_HOME"]).to_s.strip
        base = xdg_state.empty? ? File.join(Dir.home, ".local", "state") : xdg_state
        ruby_abi = "#{RUBY_ENGINE}-#{RbConfig::CONFIG["ruby_version"]}-#{RUBY_PLATFORM}"
        File.join(base, "kettle-dev", "bundle-install-#{ruby_abi}.lock")
      end

      def with_bundle_install_lock(env = ENV)
        lock_path = bundle_install_lock_path(env)
        FileUtils.mkdir_p(File.dirname(lock_path))
        File.open(lock_path, File::RDWR | File::CREAT, 0o600) do |lock|
          lock.flock(File::LOCK_EX)
          yield
        ensure
          lock&.flock(File::LOCK_UN)
        end
      end

      def synchronize_template_commit(&block)
        @template_commit_mutex.synchronize do
          lock_path = monorepo_template? ? template_git_commit_lock_path : nil
          if lock_path
            FileUtils.mkdir_p(File.dirname(lock_path))
            File.open(lock_path, File::RDWR | File::CREAT, 0o644) do |lock|
              lock.flock(File::LOCK_EX)
              block.call
            ensure
              lock&.flock(File::LOCK_UN)
            end
          else
            block.call
          end
        end
      end

      # Cold start: a freshly scaffolded member's own Gemfile does not yet
      # carry the templating gems, and standalone Kettle Jem (plain Ruby, no
      # `bundle exec`) runs before it can. A relative BUNDLE_GEMFILE plus
      # `-rbundler/setup` would pin that bare member bundle and hide Kettle
      # Jem's own runtime (e.g. parslet). Use the family-root bundle instead,
      # exactly as unreleased-template does. An explicit non-member
      # BUNDLE_GEMFILE is intentional and is left alone.
      def use_family_bundle_for_unprepared_member(env, member)
        return if Array(template_prepare_command(member)).first.to_s == "bundle"

        gemfile = env["BUNDLE_GEMFILE"]
        return unless gemfile && File.expand_path(gemfile, member.root) == File.join(File.expand_path(member.root), "Gemfile")

        family_gemfile = File.join(config.root, "Gemfile")
        env["BUNDLE_GEMFILE"] = family_gemfile if File.file?(family_gemfile)
      end

      def template_prepare_env(wave_jobs: 1, member: nil)
        # Templating is development work.  It must resolve the configured
        # family graph exactly as template application does; release-only
        # lockfile cleanup owns disabling local path sources.
        env = execution_profile(template_execution_profile, workflow_env).merge(
          "KETTLE_FAMILY_WAVE_JOBS" => wave_jobs.to_s
        )
        if member
          exclusions = compute_local_gem_exclusions(member)
          env["KETTLE_JEM_LOCAL_GEM_EXCLUSIONS"] = exclusions.join(",") unless exclusions.empty?
        end
        use_family_bundle_for_unprepared_member(env, member) if member
        # Template dependency preparation records what it changed as changelog
        # entries. Changelogs go where the family config says they go — the
        # family root changelog for shared-changelog families, each member's
        # own otherwise — exactly like add-changelog. Without this, prepare
        # writes transferred entries into a member-local CHANGELOG.md even
        # when the family shares one, splitting a lock-step member into its
        # own release lane.
        if kettle_jem_template_command?(config.template_command || default_template_command(member))
          if member && (independent_version_series_member?(member) || config.release_aggregate_validation_excluded_members.include?(member.name.to_s))
            env["K_CHANGELOG_PATH"] = File.join(member.root, "CHANGELOG.md")
          elsif config&.shared_changelog?
            env["K_CHANGELOG_PATH"] = File.expand_path(config.changelog_path, config.root)
          elsif member
            env["K_CHANGELOG_PATH"] = File.join(member.root, "CHANGELOG.md")
          end
        end
        # Preserve the task-selected bundle exactly. Modern members use their
        # own Gemfile with local Nomono wiring; stale-member recovery selects
        # the family-root Gemfile. In both cases kettle-jem must not switch to
        # its own Gemfile during preflight.
        env
      end

      def template_command_env(wave_jobs: 1, member: nil)
        (command == "template") ? template_prepare_env(wave_jobs: wave_jobs, member: member) : command_env
      end

      def template_bundler_update_env(env, member)
        return env unless member

        # Bundler update/normalize/recovery commands operate on the MEMBER's
        # own bundle (its nomono floor and lockfile), so they must target the
        # member Gemfile — not the bundle the template task selected to launch
        # kettle-family. Under unreleased-template that launcher bundle is the
        # family-root Gemfile, which does not declare nomono, so
        # `bundle update nomono` fails with "Could not find gem 'nomono'".
        env["BUNDLE_GEMFILE"] = File.join(member.root, "Gemfile")
        # Eager RUBYOPT setup would activate the member's possibly-stale
        # lockfile before Bundler can reconcile it (and, while nomono itself is
        # being version-bumped, its Gemfile/gemspec can require the new version
        # while Gemfile.lock still records the old self-version). Bundler
        # update/lock/install commands initialize their own bundle, so drop
        # only this token and preserve all other options.
        options = Shellwords.split(env.fetch("RUBYOPT", ""))
        options.reject! { |option| option == "-rbundler/setup" }
        if options.empty?
          env.delete("RUBYOPT")
        else
          env["RUBYOPT"] = options.shelljoin
        end
        env
      rescue ArgumentError
        env
      end

      # Compute local gem exclusions for a member to avoid version-satisfiability cycles.
      # When a dep_member (e.g., rubocop-lts) is checked out on a branch that has a
      # runtime dependency on the current member (e.g., rubocop-ruby1_8), and the
      # dep_member's version on that branch doesn't satisfy the member's declared
      # requirement, wiring it locally creates an unresolvable cycle.
      # Returns an array of gem names to exclude from local_gems in _local.gemfile.
      def compute_local_gem_exclusions(member)
        exclusions = []

        # Find the dep_member that owns the family _DEV path
        dev_env_name = config.family_local_path_env_name
        return exclusions unless dev_env_name

        dev_value = env_overrides.fetch(dev_env_name, ENV.fetch(dev_env_name, ""))
        return exclusions unless local_path_env_value?(dev_value)

        dep_member = family_members.find { |m| m.root == File.expand_path(dev_value) }
        return exclusions unless dep_member

        # Get the branch that will be checked out for this member
        branch = branch_stack_branch_for(member, dep_member)
        return exclusions unless branch

        # Get branch_dependencies from config (dep_member -> branch -> dependent_member)
        branch_deps = config.branch_dependencies
        dep_member_branches = branch_deps[dep_member.name] || {}

        # Check if this branch maps to this member (explicit config)
        mapped_member = dep_member_branches[branch]
        if mapped_member
          # Config explicitly says this branch of dep_member depends on mapped_member
          if mapped_member.to_s == member.name
            exclusions << dep_member.name
            return exclusions
          end
        else
          # Fallback: infer from dep_member's gemspec on that branch
          # Read the gemspec from the branch to check runtime dependencies
          runtime_deps = dep_member_runtime_dependencies_on_branch(dep_member, branch)
          if runtime_deps.include?(member.name)
            exclusions << dep_member.name
          end
        end

        exclusions
      end

      # Read runtime dependencies from dep_member's gemspec on a specific branch
      def dep_member_runtime_dependencies_on_branch(dep_member, branch)
        # Use git show to read the gemspec from the branch
        gemspec_path = find_gemspec(dep_member.root)
        return [] unless gemspec_path

        gemspec_content = `git -C #{Shellwords.escape(dep_member.root)} show #{Shellwords.escape(branch)}:#{Shellwords.escape(gemspec_path)} 2>/dev/null`
        return [] unless $?.success? && !gemspec_content.empty?

        # Parse runtime dependencies from gemspec content
        # Look for spec.add_dependency or spec.add_runtime_dependency
        deps = []
        gemspec_content.scan(/spec\.add_(?:runtime_)?dependency\s*\(\s*["']([^"']+)["']/) do |match|
          deps << match[0]
        end
        deps
      rescue
        []
      end

      def find_gemspec(root)
        Dir.glob(File.join(root, "*.gemspec")).first
      end

      def local_kettle_jem_locked_for_member?(member)
        lockfile = File.join(member.root, "Gemfile.lock")
        return false unless File.file?(lockfile)

        require "bundler"
        spec = Bundler::LockfileParser.new(Bundler.read_file(lockfile)).specs.find do |locked_spec|
          locked_spec.name == "kettle-jem"
        end
        return false unless spec&.source.is_a?(Bundler::Source::Path)

        # The lockfile records the source path as the member Gemfile saw it —
        # often relative ("." for a gemspec-declared self), so expand it
        # against the member root before comparing with the local checkout.
        locked_path = File.expand_path(spec.source.path.to_s, member.root)
        Paths.same?(locked_path, File.join(template_local_kettle_jem_root, "kettle-jem"))
      rescue Bundler::LockfileError, Errno::ENOENT
        false
      end

      def bundle_kettle_jem_command(argv, executable_index)
        ["bundle", "exec", "kettle-jem", *argv[(executable_index + 1)..]]
      end

      def template_execution_profile
        ExecutionProfile.fetch(:template_local)
      end

      def release_bootstrap_execution_profile
        ExecutionProfile.fetch(:release_bootstrap)
      end

      def release_lockfile_execution_profile
        release_graph_execution_profile(release_graph_for(family_member))
      end

      def release_graph_execution_profile(graph)
        case graph.name
        when "monorepo_ci_local"
          ExecutionProfile.fetch(:release_monorepo)
        when "wave_transition"
          ExecutionProfile.fetch(:release_wave_transition)
        when "branch_terminal", "registry_only"
          ExecutionProfile.fetch(:release_registry)
        else
          raise Error, "unknown release graph contract #{graph.name.inspect}"
        end
      end

      def release_graph_for(member, family_root: config.root)
        name = if config.release_target_branches.any?
          config.release_branch_target_graph_contract
        else
          config.release_graph_contract
        end

        case name
        when "registry_only", "branch_terminal"
          ReleaseGraph.new(name: name, ci_root: family_root)
        when "monorepo_ci_local"
          unless config.ci_resident_local_release_graph?
            raise Error, "monorepo_ci_local requires family.local_path_root to be contained by the family repository"
          end

          env_name = config.family_local_path_env_name
          raise Error, "monorepo_ci_local requires family.local_path_env" if env_name.to_s.empty?

          root = family_local_path_root_for(family_root)
          ReleaseGraph.new(name: name, ci_root: family_root, local_path_roots: [root], selector_env: {env_name => root})
        when "wave_transition"
          env_name = config.family_local_path_env_name
          raise Error, "wave_transition requires family.local_path_env" if env_name.to_s.empty?

          local_value = release_local_path_env_sources[env_name]
          return ReleaseGraph.new(name: "registry_only", ci_root: family_root) unless local_path_env_value?(local_value)

          selected_names = members.map(&:name)
          completed_names = Array(@release_completed_member_names)
          unresolved_selected_dependency = release_dependency_names(member).any? do |dependency|
            selected_names.include?(dependency) && !completed_names.include?(dependency)
          end
          return ReleaseGraph.new(name: "registry_only", ci_root: family_root) unless unresolved_selected_dependency

          root = File.expand_path(local_value)
          ReleaseGraph.new(name: name, ci_root: family_root, local_path_roots: [root], selector_env: {env_name => root})
        else
          raise Error, "unknown release graph contract #{name.inspect}"
        end
      end

      def release_step_resume?
        !start_step.nil? || !skip_steps.to_s.empty?
      end

      def execution_profile(profile, env)
        profile = ExecutionProfile.fetch(profile) unless profile.is_a?(ExecutionProfile::Definition)
        env = env.dup
        case profile.name
        when :template_local
          env["K_JEM_TEMPLATING"] = "true"
          env["BUNDLE_DISABLE_CHECKSUM_VALIDATION"] = "true"
        when :release_bootstrap, :release_registry, :release_monorepo, :release_wave_transition
          # Release profiles deliberately leave Bundler mutation decisions to
          # kettle-dev. The profile selection controls which local-path
          # overrides this workflow contributes below.
        end
        env
      end

      def local_path_env_requested?(name)
        env_overrides.key?(name) || ENV.key?(name)
      end

      def normalize_release_lockfiles(member:, runner:, memo:)
        result = runner.call(
          member: member,
          phase: "release_normalize_lockfiles",
          command: config.release_normalize_lockfiles_command,
          env: release_lockfile_env(member)
        )
        memo << result
        return unless execute && result.ok?

        memo << runner.call(
          member: member,
          phase: "release_bundle_install",
          command: %w[bundle install],
          env: release_lockfile_env(member)
        )
      end

      def normalize_release_lockfiles?(member)
        # kettle-release owns its release lockfile reset and runs it before
        # setup, checks, and publishing. Running the family-level reset too
        # makes two Bundler processes rewrite the same platform set.
        return false if kettle_release_command?(raw_release_command)

        config.release_normalize_lockfiles? || release_lockfile_has_local_path_remote?(member)
      end

      def release_lockfile_readiness_would_fail?(member)
        readiness = ReadinessCheck.call(
          member: member,
          config: config,
          allowed_local_path_roots: release_allowed_local_path_roots
        )
        return true if readiness.stdout.lines.any? { |line| line.start_with?("release lockfile has local path remote at ") }

        !PublishedVersionCheck.call(member: member).ok?
      end

      def release_lockfile_has_local_path_remote?(member)
        lockfile = File.join(member.root, "Gemfile.lock")
        return false unless File.file?(lockfile)

        File.readlines(lockfile).any? do |line|
          next false unless line.start_with?("  remote: ")

          Paths.local_path_remote?(line.delete_prefix("  remote: ").strip)
        end
      end

      def release_lockfile_env(member = nil)
        graph = release_graph_for(member || family_member)
        execution_profile(
          release_graph_execution_profile(graph),
          base_release_env
          .merge(release_lockfile_bundler_env_resets)
          .merge(env_overrides)
          .merge(release_lockfile_local_path_env_overrides(member, graph: graph))
          .merge(graph.environment)
        )
      end

      def release_lockfile_bundler_env_resets
        {
          "BUNDLE_GEMFILE" => nil,
          "BUNDLE_LOCKFILE" => nil
        }
      end

      def release_allowed_local_path_roots(member = family_member)
        release_graph_for(member).local_path_roots
      end

      def family_local_path_root_for(family_root)
        return config.family_local_path_root if Paths.same?(family_root, config.root)

        relative = Pathname.new(config.family_local_path_root).relative_path_from(Pathname.new(config.root))
        File.expand_path(relative, family_root)
      end

      def release_lockfile_local_path_env_overrides(member = nil, graph: release_graph_for(member || family_member))
        explicit = config.release_disable_local_path_env.to_h { |key| [key.to_s, "false"] }
        derived = release_local_path_env_detection_sources.each_with_object({}) do |(key, value), memo|
          key = key.to_s
          next unless key.end_with?("_LOCAL", "_DEV")
          next unless local_path_env_value?(value)
          next if graph.selector_env.key?(key)

          memo[key] = "false"
        end
        inferred = member ? release_lockfile_inferred_local_path_env(member).to_h { |key| [key, "false"] } : {}
        explicit
          .merge(derived)
          .merge(inferred)
          .merge(graph.selector_env)
      end

      def release_lockfile_inferred_local_path_env(member)
        release_lockfile_local_path_remotes(member).filter_map do |path|
          root = nearest_kettle_family_root(path)
          next unless root

          inferred_family_local_path_env_name(root)
        end.uniq
      end

      def release_lockfile_local_path_remotes(member)
        lockfile = File.join(member.root, "Gemfile.lock")
        return [] unless File.file?(lockfile)

        File.readlines(lockfile).filter_map do |line|
          next unless line.start_with?("  remote:")

          remote = line.split("remote:", 2).last.to_s.strip
          next unless Paths.local_path_remote?(remote)
          expanded = File.expand_path(remote, member.root)
          File.realpath(expanded)
        rescue Errno::ENOENT
          expanded
        end
      end

      def nearest_kettle_family_root(path)
        current = File.directory?(path) ? path : File.dirname(path)
        loop do
          Config.migrate!(root: current)
          return current if Config.existing_config_path_for(current)

          parent = File.dirname(current)
          return nil if parent == current

          current = parent
        end
      end

      def inferred_family_local_path_env_name(root)
        Config.migrate!(root: root)
        resolved = Config.existing_config_path_for(root)
        data = resolved ? (YAML.safe_load_file(resolved, permitted_classes: [Date], aliases: true) || {}) : {}
        family = data.fetch("family", {}) || {}
        configured = family["local_path_env"]
        return nil if configured == false
        return configured.to_s unless configured.to_s.empty?

        name = family["name"].to_s
        return nil if name.empty?

        "#{name.gsub(/[^A-Za-z0-9]+/, "_").upcase}_DEV"
      rescue Psych::SyntaxError, Errno::ENOENT
        nil
      end

      def release_local_path_env_sources
        ENV.to_h
          .merge(config.family_local_path_env)
          .merge(config.release_env)
          .merge(env_overrides)
      end

      def release_local_path_env_detection_sources
        ENV.to_h
          .merge(config.family_local_path_env)
          .merge(env_overrides)
      end

      def local_path_env_value?(value)
        text = value.to_s.strip
        return false if text.empty? || text.casecmp("false").zero?
        return true if %w[true yes 1 on enabled].include?(text.downcase)
        return true if text.start_with?("/", "./", "../", "~")

        text.include?(File::SEPARATOR)
      end

      def commit_normalized_lockfiles(branch_members:, runner:, memo:, reason: command, force: false, paths: nil)
        return unless commit
        return unless force || commit_normalized_lockfiles?(reason)

        pathspecs = Array(paths).map { |path| Shellwords.escape(path) }
        pathspecs = ["Gemfile.lock", "'*.lock'", "'**/*.lock'"] if pathspecs.empty?
        pathspec = pathspecs.join(" ")

        branch_members.each do |member|
          result = runner.call(
            member: member,
            phase: "commit_normalized_lockfiles",
            command: [
              "sh",
              "-c",
              "files=$(git ls-files --modified --others --exclude-standard -- #{pathspec}); " \
                "if [ -n \"$files\" ]; then printf '%s\\n' \"$files\" | xargs git add -- && git commit -m " \
                "#{Shellwords.escape(normalized_lockfiles_commit_message(reason))}; fi"
            ]
          )
          memo << result
          break unless result.ok?
        end
      end

      def commit_normalized_lockfiles?(reason)
        case reason
        when "template"
          config.normalize_lockfiles?
        when "release"
          config.release_normalize_lockfiles?
        else
          false
        end
      end

      def normalized_lockfiles_commit_message(reason)
        case reason
        when "release"
          "🔒️ Normalize lockfiles before release"
        when "reset"
          "🔒️ Reset lockfiles"
        else
          "🔒️ Normalize lockfiles after templating"
        end
      end

      def commit_gha_sha_pins(member:, runner:, memo:)
        return if gha_sha_pins_check || !commit

        result = runner.call(
          member: member,
          phase: "commit_gha_sha_pins",
          command: [
            "sh",
            "-c",
            "if ! git diff --quiet -- .github/workflows; then git add -- .github/workflows && git commit -m '🔒️ Pin GitHub Actions SHAs'; fi"
          ]
        )
        memo << result
      end

      def commit_bundle_update(member:, runner:, memo:)
        return unless commit

        result = runner.call(
          member: member,
          phase: "commit_bundle_update",
          command: [
            "sh",
            "-c",
            "files=$(git ls-files --modified --others --exclude-standard -- Gemfile.lock '*.lock' '**/*.lock'); " \
              "if [ -n \"$files\" ]; then printf '%s\\n' \"$files\" | xargs git add -- && git commit -m '🔒️ Update bundle'; fi"
          ]
        )
        memo << result
      end

      def validate_bundle_update_lockfile(member:, memo:, phase: "bundle_update_readiness")
        return true unless execute && commit

        if lockfile_unchanged_in_git?(member)
          memo << CommandResult.new(
            member.name,
            phase,
            ["internal", "bundle-update-readiness"],
            member.root,
            0,
            true,
            "",
            "",
            0.0,
            true,
            "Gemfile.lock unchanged"
          )
          return true
        end

        diagnostics = bundle_update_lockfile_diagnostics(member)
        result = CommandResult.new(
          member.name,
          phase,
          ["internal", "bundle-update-readiness"],
          member.root,
          diagnostics.empty? ? 0 : 1,
          diagnostics.empty?,
          diagnostics.join("\n"),
          "",
          0.0,
          false,
          diagnostics.empty? ? nil : "bundle update produced an unexpected local-path lockfile"
        )
        memo << result
        result.ok?
      end

      def commit_family_root_bundle_update(member:, runner:, memo:)
        return unless family_root_bundle_commit?

        result = runner.call(
          member: member,
          phase: "commit_family_root_bundle_update",
          command: [
            "sh",
            "-c",
            "files=$(git ls-files --modified --others --exclude-standard -- Gemfile.lock); " \
              "if [ -n \"$files\" ]; then git add -- Gemfile.lock && git commit --only -m '🔒️ Update family root bundle' -- Gemfile.lock; fi"
          ]
        )
        memo << result
      end

      def lockfile_unchanged_in_git?(member)
        return false unless Dir.exist?(member.root)

        stdout, _stderr, status = Open3.capture3("git", "-C", member.root, "status", "--porcelain", "--", "Gemfile.lock")
        status.success? && stdout.strip.empty?
      rescue Errno::ENOENT
        false
      end

      def bundle_update_lockfile_diagnostics(member)
        readiness = ReadinessCheck.call(
          member: member,
          config: config,
          allowed_local_path_roots: bundle_update_allowed_local_path_roots
        ).stdout.lines.grep(/^release lockfile has local path remote at /)
        unpublished = PublishedVersionCheck.call(member: member).stdout.lines

        (readiness + unpublished).map do |line|
          line.sub("release lockfile", "bundle update lockfile").chomp
        end
      end

      # Bundle updates record the graph intentionally selected by the caller.
      # Release validation remains stricter: it accepts only CI-resident paths.
      def bundle_update_allowed_local_path_roots
        explicit = explicit_local_path_env_overrides
        roots = release_allowed_local_path_roots.dup
        family_env_name = config.family_local_path_env_name

        explicit.each do |name, value|
          next unless local_path_env_value?(value)

          if name == family_env_name
            roots << config.family_local_path_root
          elsif explicit_local_path_root?(value)
            roots << File.expand_path(value, config.root)
          end
        end

        roots.uniq
      end

      def explicit_local_path_root?(value)
        text = value.to_s.strip
        !%w[true yes 1 on enabled].include?(text.downcase)
      end

      def commit_bex_changes(member:, runner:, memo:, reporter: nil)
        return unless commit

        reporter&.step_started(member, "commit_bex")
        result = runner.call(
          member: member,
          phase: "commit_bex",
          command: [
            "sh",
            "-c",
            "files=$(git ls-files --modified --others --exclude-standard); " \
              "if [ -n \"$files\" ]; then printf '%s\\n' \"$files\" | xargs git add -- && git commit -m '🔧 Run bundle exec command'; fi"
          ]
        )
        memo << result
        reporter&.step_finished(member, "commit_bex", ok: result.ok?, elapsed_seconds: result.elapsed_seconds)
        reporter&.finish_member(member, success: result.ok?)
      end

      def family_member
        FamilyRoot.member(config, family_members)
      end
    end
  end
end
