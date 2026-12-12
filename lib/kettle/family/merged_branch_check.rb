# frozen_string_literal: true

require "json"
require "open3"

module Kettle
  module Family
    # Family-level preflight: return member checkouts parked on a feature
    # branch that has already been merged to their default branch.
    #
    # Why this gate exists: after a feature branch's PR merges (and GitHub
    # deletes the remote branch), the checkout stays on the feature branch.
    # The next `up` dies on `git pull` ("no such ref was fetched"), and
    # bundle/template commands stop at the branch gate. Nothing ever brought
    # the checkout home, so every fix needed a manual cleanup.
    #
    # Per git root (monorepo members share one), in execute mode:
    #   * on an expected branch (default, configured release/stack lane, or
    #     --branch override) or a detached HEAD: nothing to do (other gates
    #     own detached HEADs).
    #   * merged feature branch: switch to the default branch and delete the
    #     local feature branch. Uncommitted changes are carried across the
    #     switch the same way `up`/`pull` carry them across a pull
    #     (Workflow#git_sync_member_results): stash, switch, `git stash apply
    #     --index`, drop. If the apply fails, the stash is retained and named.
    #   * unmerged with a live upstream: left alone (work in progress).
    #   * unmerged with its upstream gone, or never pushed: never deleted;
    #     the member is blocked with a remedy.
    #
    # "Merged" means any of: HEAD is an ancestor of origin/<default> (merge
    # commit or fast-forward); every commit's patch is already upstream
    # (`git cherry`, rebase-merge); or a merged GitHub PR for the branch has a
    # head that contains HEAD (squash-merge; needs `gh`, fails closed).
    #
    # Blocked members are excluded from the command by the caller; the rest
    # continue. A blocked member's branch is never deleted.
    class MergedBranchCheck
      PHASE = "merged_branch_check"

      GATED_COMMANDS = %w[up pull push sync bump bup template gha-sha-pins].freeze

      def self.gated?(command)
        GATED_COMMANDS.include?(command.to_s)
      end

      def self.call(config:, members:, overrides: {}, **options)
        new(config: config, members: members, overrides: overrides, **options).call
      end

      def initialize(config:, members:, overrides: {}, **options)
        @config = config
        @members = members
        @overrides = overrides || {}
      end

      # One CommandResult per member, but only for members where something
      # happened (returned home) or something blocks them.
      def call
        GitRoots.group(members).values.flat_map do |group|
          outcome = check_root(group.first)
          next [] unless outcome

          group.map { |member| result(member, **outcome) }
        end
      end

      private

      attr_reader :config, :members, :overrides

      def branch_check
        @branch_check ||= BranchCheckoutCheck.new(config: config, members: members, overrides: overrides)
      end

      def check_root(member)
        root = member.root
        current = git(root, "branch", "--show-current")
        return nil if current.nil? || current.empty?

        expected = branch_check.expected_branches_for(member)
        return nil if expected.nil? || expected.include?(current)

        default = expected.first
        git(root, "fetch", "--quiet", "--prune", "origin")
        merged_by = merged_via(root, current, default)

        return return_home(root, current, default, merged_by) if merged_by

        upstream = configured_upstream(root, current)
        if upstream.nil?
          return blocked(current, "#{current} is not merged and was never pushed; push it with `git -C #{root} push -u origin #{current}` or switch to #{default}")
        end
        unless git(root, "rev-parse", "--verify", "--quiet", "refs/remotes/#{upstream}")
          return blocked(current, "#{current} is not merged and its upstream #{upstream} is gone (closed PR or deleted branch); inspect it, then `git -C #{root} switch #{default}` and `git -C #{root} branch -D #{current}` if it is no longer needed")
        end

        nil
      end

      def return_home(root, current, default, merged_by)
        stash = nil
        unless clean?(root)
          stash = stash_changes(root, current)
          return failed_home(current, "#{current} is merged (#{merged_by}) but its uncommitted changes could not be stashed; commit or stash them, then `git -C #{root} switch #{default}`") unless stash
        end

        switched = git(root, "switch", default) || git(root, "switch", "--track", "-c", default, "origin/#{default}")
        unless switched
          restored = stash.nil? || restore_stash(root, stash)
          retained = restored ? "" : "; your changes are in stash #{stash}"
          return failed_home(current, "#{current} is merged (#{merged_by}) but switching to #{default} failed; switch manually#{retained}")
        end

        deleted = git(root, "branch", "-D", current)
        message = "#{current} was merged (#{merged_by}); switched to #{default}"
        message += deleted ? " and deleted #{current}" : " (could not delete #{current})"
        if stash && !restore_stash(root, stash)
          return failed_home(default, "#{message}, but restoring uncommitted changes failed; they are kept in stash #{stash} (inspect with `git -C #{root} stash show -p #{stash}`, recover with `git -C #{root} stash apply --index #{stash}`)")
        end

        message += "; carried uncommitted changes" if stash
        {ok: true, branch: default, message: message, reason: nil}
      end

      def blocked(current, message)
        {ok: false, branch: current, message: message, reason: "member is on an unmerged feature branch"}
      end

      def failed_home(branch, message)
        {ok: false, branch: branch, message: message, reason: "could not return a merged feature branch to the default branch"}
      end

      # Mirrors Workflow#git_sync_member_results: the stash must be new, or
      # nothing was saved. Returns the stash oid, or nil.
      def stash_changes(root, current)
        previous = git(root, "rev-parse", "-q", "--verify", "refs/stash")
        return nil unless git(root, "stash", "push", "--include-untracked", "--message", "kettle-family-merged-branch-#{current}")

        oid = git(root, "rev-parse", "--verify", "refs/stash")
        (oid.nil? || oid == previous) ? nil : oid
      end

      # Mirrors Workflow#git_sync_restore_stash: apply by oid, then drop that
      # exact entry. A failed apply keeps the stash.
      def restore_stash(root, oid)
        return false unless git(root, "stash", "apply", "--index", oid)

        listing = git(root, "stash", "list", "--format=%gd:%H")
        entry = listing&.lines&.find { |line| line.strip.end_with?(":#{oid}") }
        return false unless entry

        !git(root, "stash", "drop", entry.split(":", 2).first).nil?
      end

      def merged_via(root, current, default)
        upstream_default = "origin/#{default}"
        return nil unless git(root, "rev-parse", "--verify", "--quiet", upstream_default)

        # A fresh local branch (never pushed) is trivially an ancestor of the
        # default branch; only a branch that was published can be "merged".
        if published?(root, current)
          return "merged into #{upstream_default}" if ancestor?(root, "HEAD", upstream_default)
          return "patches already in #{upstream_default}" if patches_upstream?(root, upstream_default)
        end

        squash_merged_pr(root, current)
      end

      def published?(root, current)
        !configured_upstream(root, current).nil?
      end

      # "origin/feat/x" from branch config, even when that remote branch has
      # since been deleted (`@{upstream}` stops resolving once it is pruned).
      def configured_upstream(root, current)
        remote = git(root, "config", "--get", "branch.#{current}.remote")
        merge = git(root, "config", "--get", "branch.#{current}.merge")
        return nil if remote.nil? || remote.empty? || merge.nil? || merge.empty?

        "#{remote}/#{merge.delete_prefix("refs/heads/")}"
      end

      def ancestor?(root, commit, ref)
        _out, _err, status = Open3.capture3("git", "merge-base", "--is-ancestor", commit, ref, chdir: root)
        status.success?
      rescue SystemCallError
        false
      end

      def patches_upstream?(root, upstream_default)
        out = git(root, "cherry", upstream_default, "HEAD")
        return false if out.nil? || out.empty?

        out.lines.all? { |line| line.start_with?("-") }
      end

      # A squash merge leaves no ancestry link, so ask GitHub: a merged PR from
      # this branch whose head contains the local HEAD means nothing local is
      # unmerged. Commits added locally after the merge fail this check.
      def squash_merged_pr(root, current)
        out, _err, status = Open3.capture3("gh", "pr", "list", "--head", current, "--state", "merged", "--json", "number,headRefOid", chdir: root)
        return nil unless status.success?

        head = git(root, "rev-parse", "HEAD")
        JSON.parse(out).each do |pr|
          pr_head = pr["headRefOid"].to_s
          next if pr_head.empty?

          git(root, "fetch", "--quiet", "origin", "pull/#{pr["number"]}/head") unless git(root, "cat-file", "-e", "#{pr_head}^{commit}")
          return "squash-merged in PR ##{pr["number"]}" if pr_head == head || ancestor?(root, head, pr_head)
        end
        nil
      rescue SystemCallError, JSON::ParserError
        nil
      end

      def clean?(root)
        git(root, "status", "--porcelain=v1", "--untracked-files=all") == ""
      end

      # Stripped stdout on success, nil on failure.
      def git(root, *args)
        out, _err, status = Open3.capture3("git", *args, chdir: root)
        status.success? ? out.strip : nil
      rescue SystemCallError
        nil
      end

      def result(member, ok:, branch:, message:, reason:)
        CommandResult.new(
          member_name: member.name,
          phase: PHASE,
          command: ["internal", PHASE],
          workdir: member.root,
          status: ok ? 0 : 1,
          success: ok,
          stdout: ok ? message : "",
          stderr: ok ? "" : message,
          elapsed_seconds: 0.0,
          skipped: false,
          reason: reason,
          branch: branch
        )
      end
    end
  end
end
