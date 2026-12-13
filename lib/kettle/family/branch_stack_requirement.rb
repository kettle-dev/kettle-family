# frozen_string_literal: true

require "open3"

module Kettle
  module Family
    # Applies one per-member requirement (a config migration, or any other
    # template-enforced invariant) to every branch in a member's stack, so it
    # never lands on a single lane only (issue #157). For each branch: check
    # it out, apply, commit only the requirement's paths, then sync with the
    # upstream. The original branch is restored at the end, even on failure.
    #
    # The currently checked-out branch is processed first: requirements that
    # run implicitly on load (Config.load migrates legacy configs) may already
    # have dirtied it, and that dirt must be committed before any checkout.
    class BranchStackRequirement
      attr_reader :member, :branches, :runner, :phase, :message, :paths, :apply

      def self.call(**kwargs, &apply)
        new(**kwargs, apply: apply).results
      end

      # paths: member-root-relative paths the requirement may touch; only these
      # are staged and committed, so unrelated work is never swept in.
      def initialize(member:, branches:, runner:, phase:, message:, paths:, apply:, **_options)
        @member = member
        @branches = branches
        @runner = runner
        @phase = phase
        @message = message
        @paths = paths
        @apply = apply
      end

      def results
        original = current_branch
        return [failure("could not determine current branch")] unless original

        results = []
        begin
          ([original] + branches).uniq.each do |branch|
            branch_results = branch_results(branch, checkout: branch != current_branch)
            results.concat(branch_results)
            break unless branch_results.all?(&:ok?)
          end
        ensure
          results << tagged(git("#{phase}_restore", "checkout", original), original) if current_branch != original
        end
        results
      end

      private

      def branch_results(branch, checkout:)
        results = []
        if checkout
          results << tagged(git("#{phase}_checkout", "checkout", branch), branch)
          return results unless results.last.ok?
        end

        apply.call(member)
        changed = changed_paths
        unless changed.empty?
          results << tagged(git("#{phase}_stage", "add", "-A", "--", *changed, chdir: git_root), branch)
          return results unless results.last.ok?

          results << tagged(git("#{phase}_commit", "commit", "-m", message, "--", *changed, chdir: git_root), branch)
          return results unless results.last.ok?
        end
        if upstream?
          results << tagged(git("#{phase}_sync", "rebase", "@{upstream}"), branch)
        end
        results
      end

      # Repository-root-relative paths (git status reports them that way).
      def changed_paths
        stdout, _stderr, status = Open3.capture3("git", "status", "--porcelain", "--untracked-files=all", "--", *paths, chdir: member.root)
        return [] unless status.success?

        stdout.lines.flat_map do |line|
          entry = line.chomp
          next [] if entry.empty?

          path = entry[3..].to_s
          path.include?(" -> ") ? path.split(" -> ", 2) : [path]
        end.uniq
      end

      def git(phase_name, *args, chdir: member.root)
        runner.call(member: member, phase: phase_name, command: ["git", *args], chdir: chdir)
      end

      def tagged(result, branch)
        result.branch = branch
        result
      end

      def current_branch
        capture("branch", "--show-current")
      end

      def git_root
        @git_root ||= capture("rev-parse", "--show-toplevel") || member.root
      end

      def upstream?
        !capture("rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}").nil?
      end

      def capture(*args)
        stdout, _stderr, status = Open3.capture3("git", *args, chdir: member.root)
        value = stdout.strip
        (status.success? && !value.empty?) ? value : nil
      end

      def failure(reason)
        CommandResult.new(
          member_name: member.name,
          phase: phase,
          command: ["internal", phase],
          workdir: member.root,
          status: 1,
          success: false,
          stdout: "",
          stderr: "#{member.name}: #{reason}",
          elapsed_seconds: 0.0,
          skipped: false,
          reason: reason
        )
      end
    end
  end
end
