# frozen_string_literal: true

require "rbconfig"
require "json"

module Kettle
  module Family
    # Reconciles RubyGems publications with GitHub Release metadata without
    # creating tags or publishing gems. The child executable performs the
    # authoritative prerequisite checks before an optional GitHub API call.
    class ReleaseReconciler
      CHECK_PHASE = "reconcile_github_release_check"
      CREATE_PHASE = "reconcile_github_release"

      def initialize(config:, members:, execute: false, runner: nil, reporter: nil)
        @reporter = reporter
        @config = config
        @members = members
        @execute = execute
        @runner = runner || CommandRunner.new(execute: true)
      end

      def results
        release_states = release_states_by_member
        members.flat_map do |member|
          reporter&.start_member(member, steps: 1)
          reporter&.step_started(member, "reconcile-releases")
          states = release_states.fetch(member.name, [nil])
          member_results = states.flat_map { |release_state| reconcile_member(member: member, release_state: release_state) }
          ok = member_results.all?(&:ok?)
          reporter&.step_finished(member, "reconcile-releases", ok: ok, elapsed_seconds: member_results.sum { |result| result.elapsed_seconds.to_f })
          reporter&.finish_member(member, success: ok)
          member_results
        end
      ensure
        reporter&.finish
      end

      private

      attr_reader :config, :members, :execute, :runner, :reporter

      # A member with release target branches has one row per branch (e.g. the
      # current checkout plus a maintenance branch); every row is reconciled.
      def release_states_by_member
        ReleaseStateCheck.new(config: config, members: members).results.group_by(&:member_name)
      end

      def reconcile_member(member:, release_state:)
        return [state_failure(member: member, release_state: release_state)] unless release_state&.ok?

        state = release_state.state || {}
        version = published_version(state)
        return [informational_result(member: member, message: "RubyGems release version is unknown; no reconciliation attempted")] unless version
        return [informational_result(member: member, message: "GitHub release already matches v#{version}")] if github_release_matches?(state, version)

        target_args = target_branch_args(release_state)
        check = runner.call(member: member, phase: CHECK_PHASE, command: gh_release_command("--check", "--release-version", version, "--events"))
        return [check] unless check.ok?
        check = summarize_check(check: check, member: member, version: version)
        return [check] unless execute

        [
          check,
          runner.call(
            member: member,
            phase: CREATE_PHASE,
            command: gh_release_command("--release-version", version, "--events", *target_args, *artifact_asset_args(member: member, version: version))
          )
        ]
      end

      # Branch rows come from release target branches (maintenance lanes); the
      # release must record that branch rather than the repository default.
      def target_branch_args(release_state)
        branch = release_state.respond_to?(:branch) ? release_state.branch.to_s.strip : ""
        branch.empty? ? [] : ["--target", branch]
      end

      def artifact_asset_args(member:, version:)
        artifact_paths(member: member, version: version).flat_map { |path| ["--asset", path] }
      end

      def artifact_paths(member:, version:)
        return [] if member.root.to_s.empty?

        gem_paths = Paths.glob(member.root, "pkg", "*.gem").select { |path| File.basename(path).end_with?("-#{version}.gem") }
        checksum_paths = %w[sha256 sha512].map { |algorithm| File.join(member.root, "checksums", "#{member.name}-#{version}.gem.#{algorithm}") }
        (gem_paths + checksum_paths).select { |path| File.file?(path) }
      end

      def published_version(state)
        version = state.fetch("latest_released", nil).to_s.delete_prefix("v")
        return nil if version.empty? || version == "unknown"

        version
      end

      def github_release_matches?(state, version)
        state.fetch("github_latest_release", nil).to_s.delete_prefix("v") == version
      end

      def gh_release_command(*args)
        [RbConfig.ruby, kettle_gh_release_path, *args]
      end

      def kettle_gh_release_path
        local_path = local_kettle_dev_executable
        return local_path if local_path

        specification = Gem.loaded_specs["kettle-dev"] || Gem::Specification.find_by_name("kettle-dev")
        File.join(specification.full_gem_path, "exe", "kettle-gh-release")
      end

      def local_kettle_dev_executable
        root = ENV.fetch("KETTLE_DEV_DEV", "").strip
        return if root.empty? || %w[false 0 no off].include?(root.downcase)

        candidates = [
          File.join(root, "exe", "kettle-gh-release"),
          File.join(root, "kettle-dev", "exe", "kettle-gh-release")
        ]
        candidates.find { |path| File.file?(path) }
      end

      def informational_result(member:, message:)
        CommandResult.new(
          member_name: member.name,
          phase: CHECK_PHASE,
          command: ["internal", CHECK_PHASE],
          workdir: member.root,
          status: 0,
          success: true,
          stdout: message,
          stderr: "",
          elapsed_seconds: 0.0,
          skipped: false,
          reason: nil
        )
      end

      def summarize_check(check:, member:, version:)
        payload = check.stdout.to_s.each_line.filter_map do |line|
          candidate = JSON.parse(line)
          candidate if candidate["type"] == "github_release"
        rescue JSON::ParserError
          nil
        end.last
        message = payload&.fetch("message", nil) || "GitHub release v#{version} is eligible to be created"

        CommandResult.new(
          member_name: member.name,
          phase: check.phase,
          command: check.command,
          workdir: check.workdir,
          status: check.status,
          success: check.success,
          stdout: message,
          stderr: check.stderr,
          elapsed_seconds: check.elapsed_seconds,
          skipped: check.skipped,
          reason: check.reason,
          branch: check.branch,
          output_streamed: check.output_streamed,
          log_path: check.log_path
        )
      end

      def state_failure(member:, release_state:)
        CommandResult.new(
          member_name: member.name,
          phase: CHECK_PHASE,
          command: ["internal", CHECK_PHASE],
          workdir: member.root,
          status: release_state&.status || 1,
          success: false,
          stdout: "",
          stderr: release_state&.stderr.to_s,
          elapsed_seconds: 0.0,
          skipped: false,
          reason: "release state unavailable"
        )
      end
    end
  end
end
