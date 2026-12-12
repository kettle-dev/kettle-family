# frozen_string_literal: true

require "json"
require "etc"
require "fileutils"
require "open3"
require "pathname"
require "rbconfig"
require "rubygems"
require "securerandom"
require "yaml"

module Kettle
  module Family
    class ReleaseStateCheck
      KETTLE_JEM_STATE_PATHS = [
        ".structuredmerge/kettle-jem.lock",
        ".kettle-jem.lock",
        ".structuredmerge/kettle-jem.yml",
        ".kettle-jem.yml"
      ].freeze
      TRANSFER_CHANGELOG_TOTAL_UNSET = Object.new.freeze
      CACHE_MISS = Object.new.freeze
      WORKTREE_ADMIN_MUTEX = Mutex.new
      UNMERGED_STATUS_CODES = %w[DD AU UD UA DU AA UU].freeze

      # +branches+ scopes the check to specific release target branches. A
      # branch-stack member produces one result per branch; a per-branch
      # decision (is this branch already published? does it need a bump?) must
      # never consult the whole stack, or every branch inherits the state of
      # the branch that happens to have unreleased entries.
      def initialize(members:, config: nil, jobs: nil, branches: nil)
        @members = members
        @config = config
        @jobs = jobs
        @branches = branches&.map(&:to_s)&.reject(&:empty?)
        @github_latest_release_by_repo = {}
        @transfer_changelog_status_by_root = {}
        @transfer_changelog_lag_by_key = {}
        @transfer_changelog_total_count = TRANSFER_CHANGELOG_TOTAL_UNSET
        @git_status_by_worktree = {}
        @git_worktrees_by_common_dir = {}
        @branch_worktree_snapshot = nil
        @cache_mutex = Mutex.new
        @transfer_changelog_total_mutex = Mutex.new
      end

      def results(event_handler: nil)
        computed = if checked_out_scoped_results?
          scoped_checkout_results(event_handler: event_handler)
        elsif !release_target_branches.empty?
          branch_results(event_handler: event_handler)
        elsif shared_changelog?
          raw = parallel_map(members) { |member| check_shared_changelog_member_or_local(member, event_handler: event_handler) }
          normalize_lockstep_version_bump(normalize_shared_version_bump(raw))
        else
          member_results = parallel_map(members) do |member|
            member_branch_results = member_local_branch_results(member, event_handler: event_handler)
            member_branch_results || check_member(member, event_handler: event_handler)
          end
          normalize_lockstep_version_bump(member_results.flat_map { |result| Array(result) })
        end
        enrich_remote_state!(computed)
      end

      private

      def enrich_remote_state!(computed_results)
        inspection = RemoteCheck.inspect_family(config: config, members: members)
        by_member = inspection.fetch(:members)
        computed_results.each do |result|
          next unless result.respond_to?(:state) && result.state.is_a?(Hash)

          info = by_member[result.member_name]
          next unless info

          result.state["git_remote_org"] = info[:origin_org] if info[:origin_org]
          result.state["git_remote_issues"] = info[:issues]
        end
        computed_results
      end

      attr_reader :members, :config, :jobs, :branches

      # A single-branch scope whose checkout already sits on that branch needs
      # no worktree: the primary checkout is the branch under test.
      def checked_out_scoped_results?
        return false unless branches&.one?

        members.any? && members.all? { |member| current_branch_for(member) == branches.first }
      end

      def scoped_checkout_results(event_handler: nil)
        branch = branches.first
        results = parallel_map(members) { |member| check_member(member, branch: branch, event_handler: event_handler) }
        results.flatten
      end

      def current_branch_for(member)
        git_output(member.root, "branch", "--show-current")
      end

      def branch_results(event_handler: nil)
        root = git_root
        selected_names = members.map(&:name)
        with_branch_worktrees(root: root, branches: release_target_branches) do |entries|
          parallel_map(entries) do |entry|
            if entry[:error]
              error_result(branch: entry[:branch], error: entry[:error])
            else
              branch_results_for_worktree(
                branch: entry[:branch],
                worktree_root: entry[:worktree_root],
                selected_names: selected_names,
                event_handler: event_handler
              )
            end
          end.flatten
        end
      end

      def branch_results_for_worktree(branch:, worktree_root:, selected_names:, event_handler:)
        branch_members = discover_branch_members(worktree_root: worktree_root, selected_names: selected_names)
        if shared_changelog?
          results = parallel_map(branch_members) { |member| check_shared_changelog_member_or_local(member, branch: branch, event_handler: event_handler) }
          return normalize_shared_version_bump(results)
        end

        parallel_map(branch_members) { |member| check_member(member, branch: branch, event_handler: event_handler) }
      rescue Error => error
        [error_result(branch: branch, error: error)]
      end

      def check_member(member, branch: nil, state_branch: branch, event_handler: nil)
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        command = release_state_command(member)
        emit_event(event_handler, member: member, branch: branch, action: "member_start", status: "running", command: command)
        emit_event(event_handler, member: member, branch: branch, action: "changelog_command", status: "running", command: command)
        stdout, stderr, status = capture_release_state(
          env: release_state_env(member),
          command: command,
          workdir: release_state_workdir(member)
        )
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
        success = status.success?
        emit_event(event_handler, member: member, branch: branch, action: "changelog_command", status: success ? "ok" : "failed", elapsed_seconds: elapsed, status_code: status.exitstatus)
        state = success ? JSON.parse(stdout) : {}
        emit_event(event_handler, member: member, branch: branch, action: "computed_booleans", status: "running") if success
        state = branch_filtered_state(member, state, state_branch) if success && state_branch
        state = state_with_computed_booleans(state) if success
        emit_event(event_handler, member: member, branch: branch, action: "computed_booleans", status: "ok") if success
        emit_event(event_handler, member: member, branch: branch, action: "git_state", status: "running") if success
        state = enrich_git_state(member.root, state, branch: state_branch, member: member) if success
        emit_event(event_handler, member: member, branch: branch, action: "git_state", status: "ok") if success
        emit_event(event_handler, member: member, branch: branch, action: "github_release", status: "running") if success
        state = enrich_github_release(member.root, state, branch: state_branch, member: member) if success
        emit_event(event_handler, member: member, branch: branch, action: "github_release", status: "ok") if success
        emit_event(event_handler, member: member, branch: branch, action: "transfer_changelog", status: "running") if success
        state = enrich_transfer_changelog_lag(member.root, state) if success
        emit_event(event_handler, member: member, branch: branch, action: "transfer_changelog", status: "ok") if success
        result = result(member: member, command: command, stdout: stdout, stderr: stderr, status: status.exitstatus, elapsed: elapsed, success: success, state: state, branch: branch)
        emit_event(event_handler, member: member, branch: branch, action: "member_complete", status: success ? "ok" : "failed", elapsed_seconds: elapsed, status_code: status.exitstatus)
        result
      rescue JSON::ParserError => error
        result = result(member: member, command: command || release_state_command(member), stdout: stdout, stderr: stderr, status: 1, elapsed: elapsed || 0.0, success: false, state: {}, reason: "invalid release-state JSON: #{error.message}", branch: branch)
        emit_event(event_handler, member: member, branch: branch, action: "member_complete", status: "failed", elapsed_seconds: elapsed || 0.0, status_code: 1, reason: result.reason)
        result
      end

      def release_state_command(member = nil)
        version_args = member&.version ? ["--version", member.version.to_s] : []
        [RbConfig.ruby, kettle_changelog_executable, *version_args, "--release-state", "--json"]
      rescue Gem::Exception
        [RbConfig.ruby, "-S", "kettle-changelog", *version_args, "--release-state", "--json"]
      end

      def kettle_changelog_executable
        # Resolve the active bundle's executable before unbundling the child
        # process; PATH lookup afterward can select an older global install.
        Gem.bin_path("kettle-changelog", "kettle-changelog")
      end

      def capture_release_state(env:, command:, workdir:)
        capture = -> { Open3.capture3(env, *command, chdir: workdir) }
        # kettle-family can run as a standalone executable, but an active
        # Bundler context must not leak into the standalone changelog probe.
        return capture.call unless defined?(::Bundler)

        ::Bundler.with_unbundled_env(&capture)
      end

      def check_shared_changelog_member_or_local(member, branch: nil, event_handler: nil)
        return check_member(member, branch: branch, event_handler: event_handler) if member_local_changelog?(member)

        check_shared_changelog_member(member, branch: branch, event_handler: event_handler)
      end

      def check_shared_changelog_member(member, branch: nil, event_handler: nil)
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        command = release_state_command(member)
        emit_event(event_handler, member: member, branch: branch, action: "member_start", status: "running", command: command)
        emit_event(event_handler, member: member, branch: branch, action: "changelog_command", status: "running", command: command)
        stdout, stderr, status = capture_release_state(
          env: shared_changelog_env(member),
          command: command,
          workdir: config.root
        )
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
        success = status.success?
        emit_event(event_handler, member: member, branch: branch, action: "changelog_command", status: success ? "ok" : "failed", elapsed_seconds: elapsed, status_code: status.exitstatus)
        state = success ? JSON.parse(stdout) : {}
        emit_event(event_handler, member: member, branch: branch, action: "computed_booleans", status: "running") if success
        state = state_with_computed_booleans(state) if success
        state["shared_changelog_root"] = File.expand_path(config.root) if success
        state = branch_filtered_state(member, state, branch) if success && branch
        emit_event(event_handler, member: member, branch: branch, action: "computed_booleans", status: "ok") if success
        emit_event(event_handler, member: member, branch: branch, action: "git_state", status: "running") if success
        state = enrich_git_state(member.root, state, branch: branch, member: member) if success
        emit_event(event_handler, member: member, branch: branch, action: "git_state", status: "ok") if success
        emit_event(event_handler, member: member, branch: branch, action: "github_release", status: "running") if success
        state = enrich_github_release(member.root, state, branch: branch, member: member) if success
        emit_event(event_handler, member: member, branch: branch, action: "github_release", status: "ok") if success
        emit_event(event_handler, member: member, branch: branch, action: "transfer_changelog", status: "running") if success
        state = enrich_transfer_changelog_lag(member.root, state) if success
        emit_event(event_handler, member: member, branch: branch, action: "transfer_changelog", status: "ok") if success
        result = result(
          member: member,
          command: command,
          stdout: stdout,
          stderr: stderr,
          status: status.exitstatus,
          elapsed: elapsed,
          success: success,
          state: state,
          branch: branch
        )
        emit_event(event_handler, member: member, branch: branch, action: "member_complete", status: success ? "ok" : "failed", elapsed_seconds: elapsed, status_code: status.exitstatus)
        result
      rescue JSON::ParserError => error
        result = result(member: member, command: command || release_state_command(member), stdout: stdout, stderr: stderr, status: 1, elapsed: elapsed || 0.0, success: false, state: {}, reason: "invalid release-state JSON: #{error.message}", branch: branch)
        emit_event(event_handler, member: member, branch: branch, action: "member_complete", status: "failed", elapsed_seconds: elapsed || 0.0, status_code: 1, reason: result.reason)
        result
      rescue Error => error
        result = result(
          member: member,
          command: command || release_state_command(member),
          stdout: "",
          stderr: error.message,
          status: 1,
          elapsed: 0.0,
          success: false,
          state: {},
          reason: "release state check failed",
          branch: branch
        )
        emit_event(event_handler, member: member, branch: branch, action: "member_complete", status: "failed", elapsed_seconds: elapsed || 0.0, status_code: 1, reason: result.reason)
        result
      end

      def release_state_workdir(member)
        return member.root unless config
        return config.root if config.shared_changelog? && !member_local_changelog?(member)

        config.changelog_workdir(member) || member.root
      end

      def release_state_env(member = nil)
        env = if member && member_local_changelog?(member)
          member_changelog_env(member)
        else
          config ? config.changelog_env : {}
        end
        return env unless member && independent_version_series_member?(member)

        env.merge("K_CHANGELOG_TAG_PREFIX" => tag_prefix_for(member))
      end

      def shared_changelog_env(member)
        env = release_state_env(member).merge("K_CHANGELOG_GEM_NAME" => member.name.to_s)
        env["K_CHANGELOG_VERSION_FILE"] = member.version_file.to_s if member.version_file
        env
      end

      def member_changelog_env(member)
        env = {
          "K_CHANGELOG_GEM_NAME" => member.name.to_s,
          "K_CHANGELOG_PATH" => File.join(member.root, "CHANGELOG.md")
        }
        env["K_CHANGELOG_VERSION_FILE"] = member.version_file.to_s if member.version_file
        env
      end

      def member_local_changelog?(member)
        File.file?(File.join(member.root, "CHANGELOG.md"))
      end

      def branch_filtered_state(member, state, _branch)
        latest_released = branch_latest_released(member, state["latest_changelog_version"])
        return state unless latest_released

        state.merge(
          "latest_released" => latest_released,
          "ahead" => commits_ahead_of_release(member.root, latest_released, member: member)
        )
      rescue ArgumentError
        state
      end

      def branch_latest_released(member, line_version)
        target_major = gem_version(line_version).segments.first
        versions = release_tag_versions(member.root, member: member).select do |version|
          version.segments.first == target_major
        end
        versions.max&.to_s
      end

      def release_tag_versions(root, member: nil)
        prefix = tag_prefix_for(member)
        tags = list_tags(root, "#{prefix}*").map { |tag| [tag, tag.delete_prefix(prefix)] }
        if prefix != "v"
          # Legacy member tags (v8.0.3) are history only where the member's
          # own version file agrees; otherwise they belong to the cohort.
          tags += list_tags(root, "v*").filter_map do |tag|
            [tag, tag.delete_prefix("v")] if legacy_member_tag?(root, tag, member)
          end
        end

        tags.each_with_object([]) do |(_tag, text), memo|
          memo << gem_version(text)
        rescue ArgumentError
          nil
        end
      end

      def list_tags(root, pattern)
        stdout, stderr, status = Open3.capture3("git", "tag", "--list", pattern, chdir: root)
        raise Error, "could not list release tags for #{root}: #{stderr}" unless status.success?

        stdout.lines.map(&:strip).reject(&:empty?)
      end

      # The tag namespace for a member ("v", or "<gem>-v" for an independent
      # series member).
      def tag_prefix_for(member)
        return "v" unless member && independent_version_series_member?(member)

        config.release_tag_prefix_for(member)
      end

      # A shared-namespace tag counts for an independent member only when the
      # member's version file at the tag's commit names that version, so a
      # cohort tag is never mistaken for the member's release.
      def legacy_member_tag?(root, tag, member)
        version_file = member&.version_file
        return false if version_file.to_s.empty?

        relative = Pathname.new(version_file).relative_path_from(Pathname.new(root)).to_s
        content = git_output(root, "show", "#{tag}:./#{relative}")
        !content.nil? && content.include?(tag.delete_prefix("v"))
      rescue ArgumentError
        false
      end

      def gem_version(value)
        raise ArgumentError, "missing version" if value.to_s.empty?

        Gem::Version.new(value)
      end

      def commits_ahead_of_release(root, version, member: nil)
        tag = release_tag_for_version(root, version, member: member)
        return nil unless tag && git_ref_exists?(root, "HEAD")

        stdout, _stderr, status = Open3.capture3("git", "rev-list", "--count", "#{tag}..HEAD", chdir: root)
        return nil unless status.success?

        [stdout.to_i - release_bookkeeping_commits(root, tag, "HEAD"), 0].max
      end

      # Commits the release flow itself makes after tagging: the tag points at
      # the "prepare release" commit, and the artifact checksums can only be
      # committed once the gem is built, so they always land after the tag.
      # Counting them would show every freshly released gem as ahead until its
      # next release.
      RELEASE_BOOKKEEPING_SUBJECT = /\Achore\((?:checksums|release)\)[:!]/

      def release_bookkeeping_commits(root, tag, ref)
        git_output(root, "log", "--format=%s", "#{tag}..#{ref}").to_s.lines.count { |line| line.match?(RELEASE_BOOKKEEPING_SUBJECT) }
      end

      def release_tag_for_version(root, version, member: nil)
        return nil if version.to_s.empty?

        prefix = tag_prefix_for(member)
        candidates = ["#{prefix}#{version}"]
        candidates.push("v#{version}") if prefix != "v"
        candidates << version.to_s if prefix == "v"
        candidates.find do |tag|
          git_ref_exists?(root, "refs/tags/#{tag}^{commit}") && (tag.start_with?(prefix) || legacy_member_tag?(root, tag, member))
        end
      end

      def git_ref_exists?(root, ref)
        _stdout, _stderr, status = Open3.capture3("git", "rev-parse", "--verify", "--quiet", ref, chdir: root)
        status.success?
      end

      def enrich_git_state(root, state, branch: nil, member: nil)
        return state unless git_work_tree?(root)

        enriched = state.dup
        current_branch = branch || git_output(root, "branch", "--show-current")
        enriched["current_branch"] = current_branch unless current_branch.to_s.empty?
        enrich_working_tree_state!(root, enriched, branch: branch)

        version = state["latest_released"].to_s.empty? ? state["latest_changelog_version"] : state["latest_released"]
        return enriched if version.to_s.empty?

        local_ref = branch || default_branch(root)
        if local_ref
          enriched["default_branch"] = local_ref
          if (counts = release_counts_for_ref(root, version, local_ref, member: member))
            enriched["behind"] = counts.fetch(:behind)
            enriched["ahead"] = counts.fetch(:ahead)
          end
        end

        remote_ref = branch ? "origin/#{branch}" : remote_default_branch(root, local_ref)
        if remote_ref && git_ref_exists?(root, "refs/remotes/#{remote_ref}")
          enriched["remote_default_branch"] = remote_ref
          if (counts = release_counts_for_ref(root, version, remote_ref, member: member))
            enriched["remote_behind"] = counts.fetch(:behind)
            enriched["remote_ahead"] = counts.fetch(:ahead)
          end
        end

        enriched
      end

      def enrich_working_tree_state!(root, enriched, branch: nil)
        if @branch_worktree_snapshot && branch
          snapshot = @branch_worktree_snapshot
          checked_out_path = snapshot[:by_branch][branch]
          enriched["git_worktree"] = !checked_out_path.nil? && checked_out_path != snapshot[:primary_path]
          enriched["git_linked_worktrees"] = snapshot[:linked_count]
          if checked_out_path && (status = git_status_summary(checked_out_path))
            enriched.merge!(status)
          end
          return
        end

        worktree_info = git_worktree_info(root)
        if worktree_info
          enriched["git_worktree"] = worktree_info[:linked]
          enriched["git_linked_worktrees"] = worktree_info[:linked_count]
        end
        if (status = git_status_summary(root))
          enriched.merge!(status)
        end
      end

      def git_worktree_info(root)
        git_dir, common_dir = git_dir_paths(root)
        return nil unless git_dir && common_dir

        snapshot = @cache_mutex.synchronize { @git_worktrees_by_common_dir[common_dir] }
        unless snapshot
          snapshot = snapshot_git_worktrees(root, common_dir: common_dir)
          @cache_mutex.synchronize { @git_worktrees_by_common_dir[common_dir] = snapshot } if snapshot
        end
        return nil unless snapshot

        {
          linked: git_dir != common_dir,
          linked_count: snapshot[:linked_count]
        }
      end

      def snapshot_git_worktrees(root, common_dir: nil)
        return nil unless git_work_tree?(root)

        common_dir ||= git_dir_paths(root).last
        stdout, _stderr, status = Open3.capture3("git", "worktree", "list", "--porcelain", chdir: root)
        return nil unless status.success?

        entries = parse_git_worktree_list(stdout)
        primary_path = entries.first&.fetch(:path)
        by_branch = {}
        entries.each do |entry|
          by_branch[entry[:branch]] = entry[:path] if entry[:branch]
        end
        {
          common_dir: common_dir,
          primary_path: primary_path,
          linked_count: [entries.length - 1, 0].max,
          by_branch: by_branch
        }
      end

      def parse_git_worktree_list(stdout)
        entries = []
        current = nil
        stdout.each_line do |raw_line|
          line = raw_line.strip
          if line.empty?
            entries << current if current && !current[:prunable]
            current = nil
          elsif line.start_with?("worktree ")
            current = {path: canonical_git_path(line.delete_prefix("worktree ")), branch: nil, prunable: false}
          elsif current && line.start_with?("branch ")
            ref = line.delete_prefix("branch ")
            current[:branch] = ref.delete_prefix("refs/heads/")
          elsif current && line.start_with?("prunable")
            current[:prunable] = true
          end
        end
        entries << current if current && !current[:prunable]
        entries
      end

      def git_dir_paths(root)
        stdout, _stderr, status = Open3.capture3("git", "rev-parse", "--git-dir", "--git-common-dir", chdir: root)
        return [nil, nil] unless status.success?

        lines = stdout.lines.map(&:strip).reject(&:empty?)
        return [nil, nil] unless lines.length == 2

        lines.map { |path| canonical_git_path(File.expand_path(path, root)) }
      end

      def git_status_summary(worktree_root)
        toplevel = git_output(worktree_root, "rev-parse", "--show-toplevel")
        return nil if toplevel.to_s.empty?

        cache_key = canonical_git_path(toplevel)
        cached = @cache_mutex.synchronize { @git_status_by_worktree.fetch(cache_key, CACHE_MISS) }
        return cached unless cached.equal?(CACHE_MISS)

        stdout, _stderr, status = Open3.capture3("git", "status", "--porcelain=v1", "-z", "--untracked-files=normal", chdir: toplevel)
        summary = status.success? ? parse_git_status_porcelain(stdout) : nil
        @cache_mutex.synchronize { @git_status_by_worktree[cache_key] = summary }
        summary
      end

      def parse_git_status_porcelain(stdout)
        entries = stdout.split("\0")
        staged = 0
        unstaged = 0
        untracked = 0
        conflict = 0
        index = 0
        while index < entries.length
          entry = entries[index]
          index += 1
          next if entry.empty?

          code = entry[0, 2]
          x = code[0]
          y = code[1]
          index += 1 if %w[R C].include?(x) || %w[R C].include?(y)

          if code == "??"
            untracked += 1
          elsif UNMERGED_STATUS_CODES.include?(code)
            conflict += 1
          else
            staged += 1 if x && x != " "
            unstaged += 1 if y && y != " "
          end
        end

        git_state = if conflict.positive?
          "conflict"
        elsif unstaged.positive?
          "unstaged"
        elsif untracked.positive?
          "untracked"
        elsif staged.positive?
          "staged"
        else
          "clean"
        end

        {
          "git_dirty" => git_state != "clean",
          "git_state" => git_state,
          "git_staged_count" => staged,
          "git_unstaged_count" => unstaged,
          "git_untracked_count" => untracked,
          "git_conflict_count" => conflict
        }
      end

      def canonical_git_path(path)
        File.realpath(path)
      rescue Errno::ENOENT, Errno::ENOTDIR
        File.expand_path(path)
      end

      def git_work_tree?(root)
        _stdout, _stderr, status = Open3.capture3("git", "rev-parse", "--is-inside-work-tree", chdir: root)
        status.success?
      end

      def default_branch(root)
        remote_default = remote_default_branch(root)
        branch = remote_default&.delete_prefix("origin/")
        return branch if branch && git_ref_exists?(root, "refs/heads/#{branch}")

        %w[main master].find { |name| git_ref_exists?(root, "refs/heads/#{name}") }
      end

      def remote_default_branch(root, local_default = nil)
        symbolic = git_output(root, "symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD")
        return symbolic if symbolic&.start_with?("origin/")

        "origin/#{local_default}" if local_default && git_ref_exists?(root, "refs/remotes/origin/#{local_default}")
      end

      def release_counts_for_ref(root, version, ref, member: nil)
        tag = release_tag_for_version(root, version, member: member)
        return nil unless tag && git_ref_exists?(root, ref)

        stdout = git_output(root, "rev-list", "--left-right", "--count", "#{tag}...#{ref}")
        parts = stdout.to_s.split
        return nil unless parts.length == 2 && parts.all? { |part| part.match?(/\A\d+\z/) }

        ahead = [parts.fetch(1).to_i - release_bookkeeping_commits(root, tag, ref), 0].max
        {behind: parts.fetch(0).to_i, ahead: ahead}
      end

      def git_output(root, *args)
        stdout, _stderr, status = Open3.capture3("git", *args, chdir: root)
        status.success? ? stdout.strip : nil
      end

      def family_changelog_state(root)
        changelog = File.expand_path(config.changelog_path, root)
        raise Error, "missing root changelog #{config.changelog_path}" unless File.file?(changelog)

        version = root_changelog_version(root)
        content = File.read(changelog)
        latest_changelog_version = latest_changelog_version(content)
        unreleased_entries = unreleased_entries?(content)
        prepared_release_pending = !version.to_s.empty? && latest_changelog_version == version
        ahead = commits_ahead_of_release(root, latest_changelog_version)
        state = enrich_github_release(root, state_with_computed_booleans(enrich_git_state(root, {
          "gem_name" => config.family_name,
          "version" => version,
          "latest_released" => nil,
          "latest_changelog_version" => latest_changelog_version,
          "ahead" => ahead,
          "unreleased_entries" => unreleased_entries,
          "prepared_release_pending" => prepared_release_pending,
          "pending_release" => unreleased_entries || prepared_release_pending
        })))
        enrich_transfer_changelog_lag(root, state)
      end

      def state_with_computed_booleans(state)
        enriched = state.dup
        enriched["bump_release_pending"] = bump_release_pending?(enriched)
        enriched
      end

      def bump_release_pending?(state)
        state["unreleased_entries"] == true && state["version"].to_s == state["latest_released"].to_s
      end

      def enrich_github_release(root, state, branch: nil, member: nil)
        # A shared repository can publish an independent member after (or
        # before) the cohort. Repository-wide "latest" cannot identify either.
        if branch || shared_changelog?
          return state.merge(github_release_for_version(root, state["latest_released"], member: member))
        end
        tag = github_latest_release(root)
        return state unless tag

        state.merge("github_latest_release" => tag)
      end

      def shared_root_member?(member)
        shared_changelog? && member && !member_local_changelog?(member)
      end

      def github_release_for_version(root, version, member: nil)
        return {} if version.to_s.empty?

        repo = github_repo_slug(root)
        return {} unless repo

        bare = version.to_s.delete_prefix("v")
        tag = "#{tag_prefix_for(member)}#{bare}"
        stdout, stderr, status = gh_release_view(tag, repo)
        return {"github_latest_release" => normalize_github_release_tag(stdout)} if status.success?

        # An independent member's pre-namespacing release lives at the shared
        # tag name, which only counts when that tag is verifiably the member's.
        legacy = "v#{bare}"
        if tag != legacy && stderr.strip == "release not found" && legacy_member_tag?(root, legacy, member)
          stdout, stderr, status = gh_release_view(legacy, repo)
          return {"github_latest_release" => normalize_github_release_tag(stdout)} if status.success?
        end

        # A missing exact release is not a failed lookup, nor permission to
        # substitute an independently versioned member's latest release.
        {
          "github_release_status" => (stderr.strip == "release not found") ? "missing" : "error",
          "github_expected_release" => tag,
          "github_release_error" => stderr.strip
        }
      rescue SystemCallError => error
        {"github_release_status" => "error", "github_release_error" => error.message}
      end

      def gh_release_view(tag, repo)
        Open3.capture3("gh", "release", "view", tag, "--repo", repo, "--json", "tagName", "--jq", ".tagName")
      end

      def enrich_transfer_changelog_lag(root, state)
        kettle_jem_state = kettle_jem_config_state(root)
        return state unless kettle_jem_state

        status = transfer_changelog_status(root)
        if status
          total = status.key?("total_count") ? status.fetch("total_count") : transfer_changelog_total_count
          return state.merge(
            "transfer_changelog_lag" => status.fetch("missing_count", 0).to_i,
            "transfer_changelog_applicable" => status.fetch("applicable_count", 0).to_i,
            "transfer_changelog_excluded_present" => status.fetch("excluded_present_count", 0).to_i,
            "transfer_changelog_total" => total.to_i
          )
        end

        # Compatibility with already released kettle-jem versions while a
        # workspace is upgraded. New versions use the context-aware status API.
        replay = kettle_jem_state["changelog_replay"]
        replay = replay.is_a?(Hash) ? replay : {}
        last_entry_key = replay["last_entry_key"] || replay[:last_entry_key]
        lag = transfer_changelog_lag(last_entry_key)
        return state unless lag

        state.merge(
          "transfer_changelog_lag" => lag.fetch("missing_count", 0).to_i,
          "transfer_changelog_total" => transfer_changelog_total_count
        )
      end

      def kettle_jem_config_state(root)
        path = KETTLE_JEM_STATE_PATHS.map { |relative| File.join(root.to_s, relative) }.find { |candidate| File.file?(candidate) }
        return nil unless path

        data = YAML.safe_load_file(path, permitted_classes: [], aliases: false)
        state = kettle_jem_state_from_yaml(data)
        state.is_a?(Hash) ? state : {}
      rescue Psych::Exception, SystemCallError
        nil
      end

      def kettle_jem_state_from_yaml(data)
        return nil unless data.is_a?(Hash)

        data["template_state"] || data["kettle-jem"]
      end

      def transfer_changelog_lag(last_entry_key)
        cache_key = last_entry_key.to_s
        cached_value(@transfer_changelog_lag_by_key, cache_key) do
          in_process_transfer_changelog_lag(last_entry_key) || external_transfer_changelog_lag(cache_key)
        end
      rescue
        nil
      end

      def transfer_changelog_status(root)
        cache_key = File.expand_path(root.to_s)
        cached_value(@transfer_changelog_status_by_root, cache_key) do
          in_process_transfer_changelog_status(cache_key) || external_transfer_changelog_status(cache_key)
        end
      rescue
        nil
      end

      def transfer_changelog_total_count
        @transfer_changelog_total_mutex.synchronize do
          return @transfer_changelog_total_count unless @transfer_changelog_total_count.equal?(TRANSFER_CHANGELOG_TOTAL_UNSET)

          total_lag = transfer_changelog_lag(nil)
          @transfer_changelog_total_count = total_lag ? total_lag.fetch("missing_count", 0).to_i : nil
        end
      end

      def in_process_transfer_changelog_lag(last_entry_key)
        return nil unless load_kettle_jem_transfer_api

        normalize_transfer_changelog_lag(::Kettle::Jem.transfer_changelog_lag(last_entry_key))
      rescue
        nil
      end

      def in_process_transfer_changelog_status(root)
        return nil unless load_kettle_jem_transfer_api
        return nil unless ::Kettle::Jem.respond_to?(:transfer_changelog_status)

        normalize_transfer_changelog_lag(::Kettle::Jem.transfer_changelog_status(root))
      rescue
        nil
      end

      def load_kettle_jem_transfer_api
        return true if defined?(::Kettle::Jem) && (::Kettle::Jem.respond_to?(:transfer_changelog_lag) || ::Kettle::Jem.respond_to?(:transfer_changelog_status))

        require "kettle/jem"
        defined?(::Kettle::Jem) && (::Kettle::Jem.respond_to?(:transfer_changelog_lag) || ::Kettle::Jem.respond_to?(:transfer_changelog_status))
      rescue LoadError
        false
      end

      def external_transfer_changelog_lag(cache_key)
        code = <<~RUBY
          last_entry_key = ARGV.fetch(0, "")
          last_entry_key = nil if last_entry_key.empty?
          puts JSON.generate(Kettle::Jem.transfer_changelog_lag(last_entry_key))
        RUBY
        command = [RbConfig.ruby, "-rjson", "-rkettle/jem", "-e", code, cache_key]
        stdout, _stderr, status = if defined?(::Bundler)
          ::Bundler.with_unbundled_env { Open3.capture3(*command) }
        else
          Open3.capture3(*command)
        end
        status.success? ? normalize_transfer_changelog_lag(JSON.parse(stdout)) : nil
      rescue JSON::ParserError, SystemCallError
        nil
      end

      def external_transfer_changelog_status(root)
        code = <<~RUBY
          puts JSON.generate(Kettle::Jem.transfer_changelog_status(ARGV.fetch(0)))
        RUBY
        command = [RbConfig.ruby, "-rjson", "-rkettle/jem", "-e", code, root]
        stdout, _stderr, status = if defined?(::Bundler)
          ::Bundler.with_unbundled_env { Open3.capture3(*command) }
        else
          Open3.capture3(*command)
        end
        status.success? ? normalize_transfer_changelog_lag(JSON.parse(stdout)) : nil
      rescue JSON::ParserError, SystemCallError
        nil
      end

      def normalize_transfer_changelog_lag(lag)
        return nil unless lag.is_a?(Hash)

        lag.each_with_object({}) { |(key, value), memo| memo[key.to_s] = value }
      end

      def github_latest_release(root)
        repo = github_repo_slug(root)
        return nil unless repo

        cached_value(@github_latest_release_by_repo, repo) do
          stdout, _stderr, status = Open3.capture3("gh", "release", "view", "--repo", repo, "--json", "tagName", "--jq", ".tagName")
          status.success? ? normalize_github_release_tag(stdout) : nil
        end
      rescue SystemCallError
        nil
      end

      def cached_value(cache, key)
        cached = @cache_mutex.synchronize { cache.fetch(key, CACHE_MISS) }
        return cached unless cached.equal?(CACHE_MISS)

        value = yield
        @cache_mutex.synchronize do
          cache[key] = value unless cache.key?(key)
          cache.fetch(key)
        end
      end

      def state_jobs(items)
        Concurrency.wave_jobs(requested: jobs, item_count: items.length)
      end

      def parallel_map(items, &block)
        return [] if items.empty?

        worker_count = state_jobs(items)
        return items.map { |item| block.call(item) } if worker_count == 1

        queue = Queue.new
        items.each_with_index { |item, index| queue << [index, item] }
        results = Array.new(items.length)
        errors = []
        errors_mutex = Mutex.new
        workers = Array.new(worker_count) do
          Thread.new do # rubocop:disable ThreadSafety/NewThread -- release-state checks intentionally run independently within the jobs limit.
            loop do
              index, item = queue.pop(true)
              results[index] = block.call(item)
            rescue ThreadError
              break
            rescue => error
              errors_mutex.synchronize { errors << error }
              break
            end
          end
        end
        workers.each(&:join)
        raise errors.first unless errors.empty?

        results
      end

      def normalize_github_release_tag(value)
        tag = value.to_s.strip
        return nil if tag.empty?

        tag.match?(/\A\d/) ? "v#{tag}" : tag
      end

      def github_repo_slug(root)
        stdout, _stderr, status = Open3.capture3("git", "remote", "-v", chdir: root)
        return nil unless status.success?

        stdout.each_line.filter_map do |line|
          remote_url = line.split.fetch(1, nil)
          github_slug_from_remote_url(remote_url)
        end.first
      end

      def github_slug_from_remote_url(remote_url)
        return nil unless remote_url&.include?("github.com")

        # Git remote URLs support scp-like SSH syntax as well as URI syntax, so
        # string slicing is more reliable than URI parsing for the full set.
        slug = if remote_url.start_with?("git@github.com:")
          remote_url.delete_prefix("git@github.com:")
        elsif remote_url.include?("github.com/")
          remote_url.split("github.com/", 2).last
        end
        return nil unless slug

        slug = slug.delete_suffix(".git").split(/[?#]/, 2).first.to_s
        parts = slug.split("/")
        return nil if parts.length < 2 || parts.fetch(0).empty? || parts.fetch(1).empty?

        "#{parts.fetch(0)}/#{parts.fetch(1)}"
      end

      def root_changelog_version(root)
        version_file = config.changelog_version_file
        return nil unless version_file

        path = File.expand_path(version_file, root)
        raise Error, "missing changelog version file #{version_file}" unless File.file?(path)

        version_string_node(File.read(path), path).unescaped
      end

      def version_string_node(source, path)
        require_prism
        parse_result = Prism.parse(source)
        raise Error, "could not parse #{path}" unless parse_result.success?

        constant = each_node(parse_result.value).find do |node|
          node.is_a?(Prism::ConstantWriteNode) && node.name == :VERSION && node.value.is_a?(Prism::StringNode)
        end
        raise Error, "could not find string VERSION constant in #{path}" unless constant

        constant.value
      end

      def latest_changelog_version(content)
        content.each_line.filter_map do |line|
          match = line.match(/\A## \[([^\]]+)\]/)
          next unless match

          version = match[1]
          next if version == "Unreleased"

          version
        end.first
      end

      def unreleased_entries?(content)
        lines = content.lines
        start = lines.index { |line| line.start_with?("## [Unreleased]") }
        return false unless start

        following = lines.drop(start + 1)
        block = following.take_while { |line| !line.start_with?("## [") }
        block.any? { |line| line.match?(/\S/) && !line.match?(/\A###? /) }
      end

      def require_prism
        return if defined?(Prism)

        require "prism"
      rescue LoadError => error
        raise Error, "root changelog release-state requires Prism; install the prism gem or run on a Ruby engine that provides it (#{error.message})"
      end

      def each_node(root)
        return enum_for(__method__, root) unless block_given?

        queue = [root]
        until queue.empty?
          node = queue.shift
          yield node
          queue.concat(node.child_nodes.compact) if node.respond_to?(:child_nodes)
        end
      end

      def result(member:, command:, stdout:, stderr:, status:, elapsed:, success:, state:, reason: nil, branch: nil)
        ReleaseStateResult.new(
          member_name: member.name,
          command: command,
          workdir: member.root,
          status: status,
          success: success,
          stdout: stdout,
          stderr: stderr,
          elapsed_seconds: elapsed,
          state: state,
          reason: reason || (success ? nil : "release state check failed"),
          branch: branch
        )
      end

      def error_result(branch:, error:)
        ReleaseStateResult.new(
          member_name: branch,
          command: ["internal", "release-state", branch],
          workdir: config.root,
          status: 1,
          success: false,
          stdout: "",
          stderr: error.message,
          elapsed_seconds: 0.0,
          state: {},
          reason: "branch release state failed",
          branch: branch
        )
      end

      def release_target_branches
        return [] unless config
        return @branches if @branches

        config.release_target_branches
      end

      def member_local_branch_results(member, event_handler: nil)
        member_config = member_local_release_config(member)
        return unless member_config

        checkout = current_branch_for(member)
        current_result = if member_config.release_target_branches.include?(checkout)
          check_member(member, state_branch: checkout, event_handler: event_handler)
        else
          check_member(member, event_handler: event_handler)
        end
        [current_result, *self.class.new(config: member_config, members: [member]).results(event_handler: event_handler)]
      end

      def emit_event(event_handler, member:, branch:, action:, status:, **details)
        return unless event_handler

        event_handler.call({
          "member" => member.name.to_s,
          "branch" => branch,
          "action" => action,
          "status" => status
        }.merge(details.each_with_object({}) { |(key, value), memo| memo[key.to_s] = value }))
      rescue
        nil
      end

      def member_local_release_config(member)
        BranchTargetConfig.member_release_config(member: member, config: config)
      end

      def shared_changelog?
        config&.shared_changelog?
      end

      # Version-locked siblings move in lockstep. Members not declared
      # independently releasable (release.aggregate_validation.exclude_members
      # or release.version_series.independent_members) share the family
      # version line, so:
      #   1. when any of them needs a version bump, all of them do — including
      #      members without unreleased changelog entries of their own and
      #      brand-new members that have never been released (empty
      #      latest_released);
      #   2. a member whose checkout version sits behind the cohort's version
      #      line (e.g. a cohort that already bumped while it stayed put) needs
      #      a catch-up bump on its own.
      # Independently versioned members keep per-member bump semantics: they
      # bump only when their own unreleased entries require it, and their
      # (possibly higher) own-series version never drags the cohort line.
      # Members whose checkout version already moved past their last release
      # are mid-prep and are never double-bumped.
      def normalize_lockstep_version_bump(results)
        excluded = independent_bump_member_names
        return results if excluded.empty?

        aggregate = results.select do |result|
          result.ok? && !excluded.include?(result.member_name.to_s)
        end
        return results if aggregate.empty?

        cohort_version = aggregate.filter_map { |result| lockstep_version(result.state["version"]) }.max
        pending_cohort = aggregate.any? { |result| result.state["bump_release_pending"] == true }
        return results if cohort_version.nil? && !pending_cohort

        results.map do |result|
          next result unless result.ok? && !excluded.include?(result.member_name.to_s)

          state = result.state
          next result if state["bump_release_pending"] == true

          version = lockstep_version(state["version"])
          latest_released = lockstep_version(state["latest_released"])
          catch_up = !cohort_version.nil? && !version.nil? && version < cohort_version
          mid_prep = !latest_released.nil? && !version.nil? && version > latest_released
          next result if mid_prep && !catch_up
          next result if !catch_up && !pending_cohort

          result.class.new(
            member_name: result.member_name,
            command: result.command,
            workdir: result.workdir,
            status: result.status,
            success: result.success,
            stdout: result.stdout,
            stderr: result.stderr,
            elapsed_seconds: result.elapsed_seconds,
            state: state.merge("bump_release_pending" => true),
            reason: result.reason,
            branch: result.branch
          )
        end
      end

      def lockstep_version(value)
        text = value.to_s
        return nil if text.empty?

        Gem::Version.new(text)
      rescue ArgumentError
        nil
      end

      # Members exempt from lockstep bump semantics: aggregate-validation
      # exclusions plus independently versioned members. Both keep per-member
      # bump behavior; neither may be force-marked pending by the cohort, and
      # an independent-series version never participates in the cohort line.
      def independent_bump_member_names
        Array(config&.release_aggregate_validation_excluded_members)
          .concat(Array(config&.release_version_series_independent_members))
          .map(&:to_s)
          .uniq
      end

      def normalize_shared_version_bump(results)
        shared_results = results.select { |result| result.ok? && shared_changelog_member_result?(result) }
        return results unless shared_results.any? { |result| result.state["bump_release_pending"] == true }

        results.map do |result|
          next result unless result.ok? && shared_changelog_member_result?(result)

          result.class.new(
            member_name: result.member_name,
            command: result.command,
            workdir: result.workdir,
            status: result.status,
            success: result.success,
            stdout: result.stdout,
            stderr: result.stderr,
            elapsed_seconds: result.elapsed_seconds,
            state: result.state.merge("bump_release_pending" => true),
            reason: result.reason,
            branch: result.branch
          )
        end
      end

      def shared_changelog_member_result?(result)
        member = members.find { |candidate| candidate.name == result.member_name }
        member && !member_local_changelog?(member) && !independent_version_series_member?(member)
      end

      def independent_version_series_member?(member)
        config&.independent_version_series_member?(member) || false
      end

      def git_root
        stdout, stderr, status = Open3.capture3("git", "rev-parse", "--show-toplevel", chdir: config.root)
        raise Error, "could not determine git root for #{config.root}: #{stderr}" unless status.success?

        File.realpath(stdout.strip)
      end

      def with_branch_worktrees(root:, branches:)
        with_worktree_registry_lock(root: root) do
          base = File.join(root, "tmp", "kettle-family-release-state")
          prune_stale_worktrees(root: root)
          # Snapshot worktrees and working-tree status before creating
          # tmp/kettle-family-release-state/ so repos without tmp/ in
          # .gitignore do not report our own inspection worktrees as dirty.
          @branch_worktree_snapshot = snapshot_git_worktrees(root)
          @branch_worktree_snapshot&.fetch(:by_branch)&.each_value { |path| git_status_summary(path) }
          FileUtils.mkdir_p(base)
          entries = branches.map do |branch|
            {branch: branch, worktree_root: File.join(base, "worktree-#{Process.pid}-#{SecureRandom.hex(8)}")}
          end
          entries.each do |entry|
            add_branch_worktree(root: root, branch: entry[:branch], worktree_root: entry[:worktree_root])
          rescue Error => error
            entry[:error] = error
          end
          yield entries
        ensure
          @branch_worktree_snapshot = nil
          entries&.reverse_each do |entry|
            remove_branch_worktree(root: root, worktree_root: entry[:worktree_root])
          end
        end
      end

      def with_worktree_registry_lock(root:)
        stdout, stderr, status = Open3.capture3("git", "rev-parse", "--git-common-dir", chdir: root)
        raise Error, "could not determine git common directory for #{root}: #{stderr}" unless status.success?

        lock_path = File.join(File.expand_path(stdout.strip, root), "kettle-family-worktree.lock")
        File.open(lock_path, File::RDWR | File::CREAT, 0o600) do |lock_file|
          lock_file.flock(File::LOCK_EX)
          yield
        ensure
          lock_file&.flock(File::LOCK_UN)
        end
      end

      # A killed run (SIGKILL, terminal close) skips the ensure-block cleanup and
      # leaves registered worktrees behind. Registered-but-ownerless worktrees
      # are pinned refs that accumulate forever, so reap them on the way in.
      def prune_stale_worktrees(root:)
        base = File.join(root, "tmp", "kettle-family-release-state")
        WORKTREE_ADMIN_MUTEX.synchronize do
          Open3.capture3("git", "worktree", "prune", chdir: root)
          orphaned_worktree_paths(base).each do |path|
            Open3.capture3("git", "worktree", "remove", "--force", path, chdir: root)
            FileUtils.rm_rf(path)
          end
        end
      end

      # Worktree directories are named worktree-PID-RANDOM. A PID that is no
      # longer running cannot still own a live worktree.
      def orphaned_worktree_paths(base)
        Dir[File.join(base, "worktree-*")].select do |path|
          pid = File.basename(path)[/worktree-(\d+)-/, 1]
          next false if pid.nil? || pid == Process.pid.to_s

          !process_alive?(pid)
        end
      end

      def process_alive?(pid)
        Process.kill(0, Integer(pid, 10))
        true
      rescue Errno::ESRCH
        false
      rescue Errno::EPERM
        true
      end

      def add_branch_worktree(root:, branch:, worktree_root:)
        WORKTREE_ADMIN_MUTEX.synchronize do
          ref = resolvable_branch_ref(root, branch)
          _stdout, stderr, status = Open3.capture3("git", "worktree", "add", "--detach", worktree_root, ref, chdir: root)
          raise Error, "could not add worktree for #{branch}: #{stderr.strip}; fetch the branch or create a local ref (git fetch origin #{branch})" unless status.success?
        end
      end

      def resolvable_branch_ref(root, branch)
        [branch, "refs/remotes/origin/#{branch}"].each do |ref|
          _stdout, _stderr, status = Open3.capture3("git", "rev-parse", "--verify", "#{ref}^{commit}", chdir: root)
          return ref if status.success?
        end
        branch
      end

      def remove_branch_worktree(root:, worktree_root:)
        return unless worktree_root && Dir.exist?(worktree_root)

        WORKTREE_ADMIN_MUTEX.synchronize do
          Open3.capture3("git", "worktree", "remove", "--force", worktree_root, chdir: root)
        end
      end

      def discover_branch_members(worktree_root:, selected_names:)
        branch_config = Config.load(root: branch_config_root(worktree_root))
        Discovery.new(config: branch_config).members
          .sort_by(&:name)
          .select { |member| selected_names.include?(member.name) }
      end

      def branch_config_root(worktree_root)
        File.join(worktree_root, relative_config_root)
      end

      def relative_config_root
        @relative_config_root ||= begin
          root = normalize_comparable_path(git_root)
          config_root = normalize_comparable_path(File.realpath(config.root))
          if config_root == root
            "."
          elsif config_root.start_with?("#{root}/")
            config_root.delete_prefix("#{root}/")
          else
            raise Error, "configured root #{config.root} is outside git root #{root}"
          end
        end
      end

      def normalize_comparable_path(path)
        expanded = File.expand_path(path)
        canonical = if Gem.win_platform? && File.exist?(expanded)
          Paths.canonical(expanded)
        else
          expanded
        end
        normalized = canonical.tr("\\", "/")
        if Gem.win_platform?
          normalized.downcase
        else
          normalized
        end
      end
    end
  end
end
