# frozen_string_literal: true

require "open3"
require "uri"
require "yaml"
require "kettle/dev/ci_helpers"

module Kettle
  module Family
    # Monitors GitHub Actions CI runs for the current branch and HEAD commit
    # across family repositories using Kettle::Dev::CIHelpers.
    #
    # Deduplicates repositories by canonical git root so monorepos poll GitHub
    # once per commit instead of once per member, and uses a single
    # `/actions/runs?head_sha=...` request per repo per poll tick to stay well
    # within GitHub API rate limits.
    class CiMonitor
      DEFAULT_INTERVAL = 10
      DEFAULT_TIMEOUT = 1800
      DEFAULT_JOBS_POLL_INTERVAL = 60.0
      PASS_CONCLUSIONS = %w[success skipped neutral].freeze
      STATE_CODES = {
        pass: "P",
        run: "R",
        fail: "F",
        unpushed: "U",
        error: "?",
        none: "-"
      }.freeze

      # Point-in-time single-character CI classification for `state` and `ci:*`
      # selection. Failure takes precedence over running whenever any expected
      # workflow has already failed, even while other workflows are still in flight.
      def self.code_for(snapshot)
        return "?" unless snapshot.is_a?(Hash)
        return "F" unless Array(snapshot[:failed]).empty?

        case snapshot[:state]
        when :ok then "P"
        when :pending then "R"
        when :failed, :timed_out then "F"
        when :unpushed then "U"
        when :skipped then "-"
        else "?"
        end
      end

      Target = Struct.new(
        :participant,
        :root,
        :owner,
        :repo,
        :branch,
        :head_sha,
        :workflows,
        :unpushed
      )

      def initialize(
        config:,
        members:,
        progress_io: nil,
        once: false,
        include_all: false,
        interval: DEFAULT_INTERVAL,
        timeout: DEFAULT_TIMEOUT,
        jobs: nil,
        jobs_poll_interval: nil,
        poll_jobs: true,
        token: nil,
        http_get: nil,
        jobs_get: nil,
        sleep_proc: nil,
        clock: nil,
        **options
      )
        @config = config
        @members = Array(members)
        @progress_io = progress_io
        @once = !!once
        @include_all = !!include_all
        @interval = interval.to_f
        @timeout = timeout.to_f
        @jobs = jobs
        @jobs_poll_interval = resolve_jobs_poll_interval(jobs_poll_interval)
        @poll_jobs = !!poll_jobs
        @token = token.nil? ? Kettle::Dev::CIHelpers.default_token : token
        @http_get = http_get || method(:default_http_get)
        @jobs_get = jobs_get || method(:default_jobs_get)
        @sleep_proc = sleep_proc || Kernel.method(:sleep)
        @clock = clock || -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
        @last_jobs_poll = {}
        @jobs_poll_mutex = Mutex.new
      end

      # Fetches one fast point-in-time CI snapshot per canonical git root and
      # fans the result out to every member sharing that root. Returns a Hash
      # keyed by member name.
      def snapshots
        target_pairs = build_target_pairs
        return {} if target_pairs.empty?

        targets = target_pairs.map(&:first)
        poll_jobs = Concurrency.network_jobs(requested: @jobs, item_count: targets.length)
        batch = poll_targets(targets, jobs: poll_jobs)

        target_pairs.each_with_object({}) do |(target, group_members), memo|
          raw = batch.fetch(target.participant.name)
          enriched = raw.merge(
            code: self.class.code_for(raw),
            branch: target.branch,
            head_sha: target.head_sha,
            owner: target.owner,
            repo: target.repo
          )
          group_members.each { |member| memo[member.name] = enriched }
        end
      end

      def run
        targets = build_targets
        return [] if targets.empty?

        poll_jobs = Concurrency.network_jobs(requested: @jobs, item_count: targets.length)
        progress = start_progress(targets, jobs: poll_jobs)
        started_at = @clock.call
        snapshots = {}
        pending = targets.dup

        loop do
          batch = poll_targets(pending, jobs: poll_jobs)
          next_pending = []
          rate_limit_wait = nil

          pending.each do |target|
            snapshot = batch.fetch(target.participant.name)
            snapshots[target.participant.name] = snapshot

            if settled?(snapshot) || @once || timed_out?(started_at)
              final_snapshot = finalize_snapshot(snapshot, timed_out: !settled?(snapshot) && !@once && timed_out?(started_at))
              snapshots[target.participant.name] = final_snapshot
              finish_target_progress(progress, target, final_snapshot)
            else
              update_target_progress(progress, target, snapshot)
              next_pending << target
              if snapshot[:state] == :rate_limited && snapshot[:wait_seconds]
                rate_limit_wait = [rate_limit_wait || 0, snapshot[:wait_seconds]].max
              end
            end
          end

          pending = next_pending
          break if pending.empty?

          sleep_for = rate_limit_wait ? [rate_limit_wait, remaining_timeout(started_at)].min : @interval
          @sleep_proc.call(sleep_for) if sleep_for.positive?
        end

        emit_summary(progress, targets, snapshots)
        targets.map { |target| build_result(target, snapshots.fetch(target.participant.name)) }
      ensure
        progress&.finish
      end

      private

      def resolve_jobs_poll_interval(explicit)
        return explicit.to_f unless explicit.nil?

        env_val = ENV["K_RELEASE_CI_JOBS_POLL_INTERVAL"]
        parsed = begin
          Float(env_val) if env_val && !env_val.empty?
        rescue ArgumentError, TypeError
          nil
        end
        (parsed && parsed >= 0) ? parsed : DEFAULT_JOBS_POLL_INTERVAL
      end

      def build_targets
        build_target_pairs.map(&:first)
      end

      def build_target_pairs
        grouped = GitRoots.group(@members)
        grouped.map do |git_root, group_members|
          participant = (group_members.length == 1) ? group_members.first : FamilyRoot.member(@config, @members)
          owner, repo = github_owner_repo(git_root)
          branch = git_capture(git_root, "rev-parse", "--abbrev-ref", "HEAD")
          target = Target.new(
            participant: participant,
            root: git_root,
            owner: owner,
            repo: repo,
            branch: branch,
            head_sha: git_capture(git_root, "rev-parse", "HEAD"),
            workflows: expected_workflows(git_root, branch: branch),
            unpushed: head_unpushed?(git_root)
          )
          [target, group_members]
        end
      end

      def expected_workflows(root, branch: nil)
        candidates = if @include_all
          workflows_dir = File.join(root, ".github", "workflows")
          return [] unless Dir.exist?(workflows_dir)

          files = Dir[File.join(workflows_dir, "*.yml")] + Dir[File.join(workflows_dir, "*.yaml")]
          (files.map { |path| File.basename(path) }.uniq - Kettle::Dev::CIHelpers.exclusions).sort
        else
          Kettle::Dev::CIHelpers.workflows_list(root)
        end

        return candidates if branch.to_s.empty? || branch == "HEAD"

        candidates.select { |wf| workflow_triggers_for_branch?(root, wf, branch) }
      end

      def workflow_triggers_for_branch?(root, wf, branch)
        path = File.join(root, ".github", "workflows", wf)
        return true unless File.file?(path)

        doc = YAML.safe_load_file(path, aliases: true)
        return true unless doc.is_a?(Hash)

        Kettle::Dev::CIHelpers.workflow_can_trigger_for_branch?(doc, branch: branch)
      rescue Psych::SyntaxError, SystemCallError
        true
      end

      def github_owner_repo(root)
        remotes = git_remotes_with_urls(root)
        gh_remotes = remotes.select { |_name, url| url.include?("github.com") }
        return [nil, nil] if gh_remotes.empty?

        preferred_name = if gh_remotes.key?("github")
          "github"
        elsif gh_remotes.key?("gh")
          "gh"
        elsif gh_remotes.key?("origin")
          "origin"
        else
          gh_remotes.keys.first
        end

        Kettle::Dev::CIHelpers.parse_hosted_repo(gh_remotes[preferred_name], "github.com") || [nil, nil]
      end

      def git_remotes_with_urls(root)
        out = git_capture(root, "remote", "-v")
        return {} if out.to_s.empty?

        remotes = {}
        out.each_line do |line|
          name, url = line.strip.split(/\s+/, 3)
          next if name.to_s.empty? || url.to_s.empty?

          remotes[name] ||= url
        end
        remotes
      end

      def head_unpushed?(root)
        out = git_capture(root, "rev-list", "--count", "@{u}..HEAD")
        out.to_i.positive?
      end

      def git_capture(root, *args)
        out, _err, status = Open3.capture3("git", "-C", root.to_s, *args)
        status.success? ? out.strip : nil
      rescue Errno::ENOENT
        nil
      end

      def start_progress(targets, jobs:)
        return unless @progress_io

        progress = WorkflowProgress.new(
          io: @progress_io,
          label: "ci",
          total: targets.length,
          jobs: jobs,
          members: targets.map(&:participant)
        )
        progress.start
        targets.each do |target|
          progress.start_member(target.participant, total: target.workflows.length, status: "checking")
        end
        progress
      end

      def poll_targets(targets, jobs:)
        if jobs <= 1 || targets.length <= 1
          return targets.each_with_object({}) { |target, memo| memo[target.participant.name] = fetch_snapshot(target) }
        end

        queue = Queue.new
        targets.each { |target| queue << target }
        results = {}
        mutex = Mutex.new

        Array.new([jobs, targets.length].min) do
          Thread.new do # rubocop:disable ThreadSafety/NewThread -- bounded network poll pool for independent GitHub API queries.
            loop do
              target = queue.pop(true)
              snapshot = fetch_snapshot(target)
              mutex.synchronize { results[target.participant.name] = snapshot }
            rescue ThreadError
              break
            end
          end
        end.each(&:join)

        results
      end

      def fetch_snapshot(target)
        return skip_snapshot(target, reason: "no GitHub remote") unless target.owner && target.repo
        return skip_snapshot(target, reason: "no HEAD commit") if target.head_sha.to_s.empty?
        return skip_snapshot(target, reason: "no workflows") if target.workflows.empty?

        url = "https://api.github.com/repos/#{target.owner}/#{target.repo}/actions/runs?head_sha=#{URI.encode_www_form_component(target.head_sha)}&per_page=100"
        data = @http_get.call(url, token: @token)
        return error_snapshot(target, reason: "GitHub API unavailable") unless data.is_a?(Hash)

        runs = Array(data["workflow_runs"])
        return unpushed_snapshot(target) if runs.empty? && target.unpushed

        classify_runs(target, runs)
      rescue Kettle::Dev::CIAuthError => error
        error_snapshot(target, reason: error.message)
      rescue Kettle::Dev::CIRateLimitError => error
        rate_limited_snapshot(target, error)
      end

      def classify_runs(target, runs)
        grouped = Hash.new { |h, k| h[k] = [] }
        runs.each do |run|
          wf = File.basename(run["path"].to_s)
          next unless target.workflows.include?(wf)

          grouped[wf] << run
        end

        by_workflow = grouped.transform_values { |wf_runs| Kettle::Dev::CIHelpers.preferred_head_run(wf_runs) }
        check_jobs = should_poll_jobs?(target.participant.name, by_workflow.values)

        passed = []
        failed = []
        running = []
        missing = []
        marks = []

        target.workflows.each do |wf|
          run = by_workflow[wf]
          if run.nil?
            missing << wf
            marks << "-"
          elsif run["status"] != "completed"
            verdict, verdict_job = check_jobs ? job_verdict_for(target, run) : [nil, nil]
            if verdict == :failed
              label = verdict_job ? "#{wf} (#{verdict_job["name"]})" : wf
              job_url = (verdict_job && !verdict_job["html_url"].to_s.empty?) ? verdict_job["html_url"].to_s : run["html_url"].to_s
              conclusion = (verdict_job && !verdict_job["conclusion"].to_s.empty?) ? verdict_job["conclusion"].to_s : "failure"
              failed << [label, conclusion, job_url]
              marks << ((conclusion == "cancelled") ? "!" : "F")
            elsif verdict == :passed
              passed << wf
              marks << "."
            else
              running << wf
              marks << ((run["status"] == "in_progress") ? ">" : "-")
            end
          elsif PASS_CONCLUSIONS.include?(run["conclusion"].to_s)
            passed << wf
            marks << "."
          else
            failed << [wf, run["conclusion"].to_s, run["html_url"].to_s]
            marks << ((run["conclusion"] == "cancelled") ? "!" : "F")
          end
        end

        done = passed.length + failed.length
        total = target.workflows.length
        settled = (done == total)

        state = if !settled
          :pending
        elsif failed.empty?
          :ok
        else
          :failed
        end

        {
          state: state,
          settled: settled,
          passed: passed,
          failed: failed,
          running: running,
          missing: missing,
          done: done,
          total: total,
          secondary: "✓#{passed.length} ✗#{failed.length}",
          events: marks.join,
          status: status_label(failed: failed, running: running, missing: missing, settled: settled)
        }
      end

      def should_poll_jobs?(target_name, runs)
        return false unless @poll_jobs
        return false unless runs.any? { |run| run && run["status"] == "in_progress" && run["id"] }

        now = @clock.call
        @jobs_poll_mutex.synchronize do
          last = @last_jobs_poll[target_name]
          if last.nil? || (now - last) >= @jobs_poll_interval
            @last_jobs_poll[target_name] = now
            true
          else
            false
          end
        end
      end

      def job_verdict_for(target, run)
        return [nil, nil] unless run["status"] == "in_progress" && run["id"]

        jobs = @jobs_get.call(owner: target.owner, repo: target.repo, run_id: run["id"], token: @token)
        return [nil, nil] if Array(jobs).empty?

        if @include_all
          bad = Array(jobs).find do |job|
            job["status"] == "completed" && job["conclusion"] && !PASS_CONCLUSIONS.include?(job["conclusion"].to_s)
          end
          bad ? [:failed, bad] : [nil, nil]
        else
          Kettle::Dev::CIHelpers.release_jobs_verdict(jobs, run_completed: false)
        end
      end

      def status_label(failed:, running:, missing:, settled:)
        return "FAIL: #{failed.map(&:first).join(", ")}" unless failed.empty?
        return "running: #{running.join(", ")}" unless running.empty?
        return "waiting: #{missing.join(", ")}" unless missing.empty?

        settled ? "all green" : "pending"
      end

      def skip_snapshot(target, reason:)
        {
          state: :skipped,
          settled: true,
          passed: [],
          failed: [],
          running: [],
          missing: [],
          done: 0,
          total: target.workflows.length,
          secondary: "",
          events: "-",
          status: reason
        }
      end

      def unpushed_snapshot(target)
        {
          state: :unpushed,
          settled: true,
          passed: [],
          failed: [],
          running: [],
          missing: target.workflows,
          done: 0,
          total: target.workflows.length,
          secondary: "unpushed",
          events: "!",
          status: "HEAD not pushed (#{target.branch})"
        }
      end

      def rate_limited_snapshot(target, error)
        reset_at = (error.respond_to?(:reset_at) && error.reset_at) ? error.reset_at : (Time.now.utc + 60)
        wait = [(reset_at - Time.now.utc).ceil, 1].max
        {
          state: :rate_limited,
          settled: @once,
          passed: [],
          failed: [],
          running: [],
          missing: target.workflows,
          done: 0,
          total: target.workflows.length,
          secondary: "rate-lim",
          events: "!",
          wait_seconds: wait,
          status: @once ? error.message : "rate limited (waiting #{wait}s)"
        }
      end

      def error_snapshot(target, reason:)
        {
          state: :error,
          settled: true,
          passed: [],
          failed: [],
          running: [],
          missing: target.workflows,
          done: 0,
          total: target.workflows.length,
          secondary: "error",
          events: "!",
          status: reason
        }
      end

      def settled?(snapshot)
        !!snapshot[:settled]
      end

      def timed_out?(started_at)
        (@clock.call - started_at) >= @timeout
      end

      def remaining_timeout(started_at)
        [@timeout - (@clock.call - started_at), 0.0].max
      end

      def finalize_snapshot(snapshot, timed_out:)
        return snapshot unless timed_out

        snapshot.merge(
          state: :timed_out,
          settled: true,
          status: "timed out (#{snapshot[:status]})"
        )
      end

      def update_target_progress(progress, target, snapshot)
        return unless progress

        progress.set_progress(
          target.participant,
          count: snapshot[:done],
          total: snapshot[:total],
          secondary: snapshot[:secondary],
          events: snapshot[:events],
          status: snapshot[:status]
        )
      end

      def finish_target_progress(progress, target, snapshot)
        return unless progress

        ok = %i[ok skipped].include?(snapshot[:state])
        progress.finish_member(
          target.participant,
          success: ok,
          status: snapshot[:status],
          count: snapshot[:done],
          secondary: snapshot[:secondary],
          events: snapshot[:events]
        )
      end

      def emit_summary(progress, targets, snapshots)
        return unless progress

        ok_count = targets.count { |t| %i[ok skipped].include?(snapshots.fetch(t.participant.name)[:state]) }
        total_passed = snapshots.values.sum { |s| s[:passed].length }
        total_failed = snapshots.values.sum { |s| s[:failed].length }
        progress.stop
        progress.summary("ci summary: #{ok_count}/#{targets.length} repos green (✓#{total_passed} ✗#{total_failed})")
      end

      def build_result(target, snapshot)
        ok = %i[ok skipped].include?(snapshot[:state])
        skipped = snapshot[:state] == :skipped
        lines = [
          "#{target.owner}/#{target.repo}@#{target.branch} (#{target.head_sha.to_s[0, 10]}): #{snapshot[:status]} (#{snapshot[:done]}/#{snapshot[:total]}, #{snapshot[:secondary]})"
        ]
        snapshot[:failed].each do |wf, conclusion, url|
          url_part = url.empty? ? nil : " #{url}"
          lines << "  FAIL #{wf} (#{conclusion})#{url_part}"
        end
        CommandResult.new(
          member_name: target.participant.name,
          phase: "ci",
          command: ["internal", "ci"],
          workdir: target.root,
          status: ok ? 0 : 1,
          success: ok,
          stdout: lines.join("\n"),
          stderr: "",
          elapsed_seconds: 0.0,
          skipped: skipped,
          reason: ok ? nil : snapshot[:status]
        )
      end

      def default_http_get(url, token:)
        Kettle::Dev::CIHelpers.github_get_json(url, token: token)
      end

      def default_jobs_get(owner:, repo:, run_id:, token:)
        Kettle::Dev::CIHelpers.run_jobs(owner: owner, repo: repo, run_id: run_id, token: token)
      end
    end
  end
end
