# frozen_string_literal: true

require "json"
require "shellwords"

module Kettle
  module Family
    class Report
      MEMBER_RESULT_COMMANDS = %w[
        add-changelog
        bex
        bump
        bump-version
        bup
        bupb
        check
        clean-blockers
        clean-installed
        clean-unreleased
        docs
        fix-remotes
        gha-sha-pins
        install
        lint
        pull
        push
        reconcile-releases
        release
        release-state
        reset
        sync
        template
        test
        up
        update-bundler
      ].freeze

      GIT_STATE_SYMBOLS = {
        "clean" => "-",
        "staged" => "+",
        "untracked" => "?",
        "unstaged" => "*",
        "conflict" => "!"
      }.freeze

      ANSI_CODES = {
        reset: "\e[0m",
        dim: "\e[2m",
        red: "\e[31m",
        bold_red: "\e[1;31m",
        green: "\e[32m",
        yellow: "\e[33m",
        magenta: "\e[35m",
        cyan: "\e[36m"
      }.freeze

      CI_STATE_GLYPHS = {
        "P" => "✅",
        "R" => "⏳",
        "F" => "❌",
        "U" => "🔼",
        "?" => "❓",
        "-" => "-"
      }.freeze

      WIDE_GLYPHS = "🔴✅⏳❌🔼❓🔀🐛🔓💬🌊"
      ACTIVITY_COLUMNS = {prs: "🔀", issues: "🐛", sec: "🔓", rf: "💬"}.freeze
      COMPARED_BRANCH_ROW_COLUMNS = %i[br v_rb ch rel gh git wt state].freeze
      DEFAULT_BRANCH_NAMES = %w[main master].freeze
      SAME_AS_LEFT = "←"
      SHARED_COHORT_KEYS = %i[br ch gh git wt remote].freeze

      attr_reader :family_name, :family_mode, :order_mode, :members, :selected_members, :config_path, :command, :results, :branch_lanes, :release_target_branches, :member_release_target_branches, :release_mode, :release_resume_arguments, :warnings, :event_log_dirs

      def initialize(family_name:, order_mode:, members:, selected_members:, config_path:, family_mode: nil, branch_lanes: {}, release_target_branches: [], member_release_target_branches: {}, release_mode: nil, release_resume_arguments: [], command: nil, results: [], warnings: [], event_log_dirs: [], elapsed_seconds: nil, color: false, **options)
        @family_name = family_name
        @family_mode = family_mode
        @order_mode = order_mode
        @members = members
        @selected_members = selected_members
        @config_path = config_path
        @command = command
        @results = results
        @branch_lanes = branch_lanes
        @release_target_branches = release_target_branches
        @member_release_target_branches = member_release_target_branches
        @release_mode = release_mode
        @release_resume_arguments = release_resume_arguments.dup.freeze
        @warnings = warnings
        @event_log_dirs = event_log_dirs
        @elapsed_seconds = elapsed_seconds
        @color = !!color
      end

      def to_h
        {
          "family" => family_name,
          "family_mode" => family_mode,
          "config_path" => config_path,
          "order_mode" => order_mode,
          "members" => members.map(&:to_h),
          "selected_members" => selected_members.map(&:name),
          "branch_lanes" => branch_lanes,
          "release_target_branches" => release_target_branches,
          "member_release_target_branches" => member_release_target_branches,
          "release_mode" => release_mode,
          "warnings" => warnings,
          "event_log_dirs" => event_log_dirs,
          "command" => command,
          "results" => results.map(&:to_h),
          "summary" => summary,
          "resume_hint" => resume_hint,
          "resume_hints" => resume_hints
        }
      end

      def to_json(*args)
        JSON.pretty_generate(to_h, *args)
      end

      def to_text(color: @color, **options)
        @active_color = !!color
        lines = report_context_lines
        append_member_release_targets(lines)
        append_warnings(lines)
        lines << "members:"
        selected_names = selected_members.map(&:name)
        members.each do |member|
          marker = selected_names.include?(member.name) ? "*" : "-"
          lines << "  #{marker} #{member.name} #{member.version} #{member.root}"
        end
        append_release_waves(lines)
        append_results(lines)
        append_summary(lines)
        lines.join("\n")
      ensure
        @active_color = false
      end

      def success?
        results.all?(&:ok?) && summary_pending.empty?
      end

      private

      def append_warnings(lines)
        return if warnings.empty?

        lines << "warnings:"
        warnings.each do |warning|
          lines << "  #{warning.fetch("message")}"
        end
      end

      def append_results(lines)
        return append_metadata_results(lines) if command == "metadata"
        return if results.empty?
        return append_release_state_results(lines) if command == "release-state"
        return append_gha_pins_results(lines) if gha_pins_executed?

        visible_results = results.reject { |result| release_wave_result?(result) }
        return if visible_results.empty?

        lines << "results:"
        visible_results.each do |result|
          lines << "  #{result_state(result)} #{result_identity(result)} #{result.phase} #{result.reason || ""}".rstrip
          append_result_stdout(lines, result)
          append_indented_output(lines, result.stderr) if !result.ok? && !result.stderr.to_s.empty?
          resume_hint = resume_hint_for(result) unless command == "template"
          lines << "    resume: #{resume_hint}" if !result.ok? && resume_hint
        end
        append_template_summary(lines) if command == "template"
      end

      def gha_pins_executed?
        command == "gha-sha-pins" && results.any? { |result| result.phase == "gha_sha_pins_list" }
      end

      def append_gha_pins_results(lines)
        lines << "pins:"
        results.select { |result| result.phase == "gha-sha-pins" }.each do |result|
          changes = gha_pins_changes(result.stderr)
          if result.skipped
            lines << "  #{result_identity(result)}: #{result.reason || "skipped"}"
          elsif changes.empty? && result.ok?
            summary = template_events(result.stdout).reverse.find { |event| event["type"] == "gha_sha_pins_summary" }
            status = (summary && summary["updates"].to_i.zero?) ? "up to date" : "no update details available"
            lines << "  #{result_identity(result)}: #{status}"
          else
            changes.each { |change| lines << "  #{result_identity(result)}: #{change}" }
          end
        end
        results.reject(&:ok?).each do |result|
          lines << "  #{result_state(result)} #{result_identity(result)} #{result.phase} #{result.reason || ""}".rstrip
          append_result_stdout(lines, result)
          append_indented_output(lines, result.stderr) unless result.stderr.to_s.empty?
        end
      end

      # kettle-gha-pins emits progress as NDJSON; its current event schema does
      # not include changes, which are in the accompanying human report.
      def gha_pins_changes(output)
        rows = output.to_s.split("Outdated actions (", 2)[1]
        return [] unless rows

        rows.lines.drop(2).take_while { |line| !line.strip.empty? }.filter_map do |line|
          action, old_version, new_version, = line.split
          "#{action} #{old_version} -> #{new_version}" if new_version
        end.uniq
      end

      def append_summary(lines)
        if gha_pins_executed?
          lines << "summary: #{success? ? "success" : "failure"} (#{format_elapsed(elapsed_seconds)})"
          return
        end

        data = summary
        lines << "context:"
        report_context_lines.each { |line| lines << "  #{line}" }
        unless member_release_target_branches.empty?
          lines << "  member release targets:"
          member_release_target_branches.each do |member_name, branches|
            lines << "    #{member_name}: #{branches.join(", ")}"
          end
        end
        lines << "summary:"
        lines << "  outcome: #{data.fetch("outcome")}"
        lines << "  elapsed: #{format_elapsed(data.fetch("elapsed_seconds"))}"
        lines << "  events: #{event_log_dirs.join(", ")}" unless event_log_dirs.empty?
        lines << "  logs: #{data.fetch("release_log_dirs").join(", ")}" unless data.fetch("release_log_dirs").empty?
        lines << "  selected: #{data.fetch("selected_count")}"
        lines << "  results: #{data.fetch("result_count")}"
        lines << "  succeeded: #{summary_list(data.fetch("succeeded"))}"
        lines << "  skipped: #{summary_list(data.fetch("skipped"))}"
        lines << "  failed: #{summary_list(data.fetch("failed").map { |entry| summary_entry(entry) })}"
        lines << "  pending: #{summary_list(data.fetch("pending").map { |entry| summary_entry(entry) })}"
        data.fetch("sync_warnings").each { |warning| lines << "  warning: #{warning}" }
        hints = data.fetch("resume_hints")
        if hints.one?
          lines << "  resume: #{hints.first}"
        elsif hints.any?
          lines << "  resume:"
          hints.each { |hint| lines << "    #{hint}" }
        end
      end

      def report_context_lines
        lines = ["kettle-family: #{Kettle::Family::VERSION}", "family: #{family_name}"]
        lines << "mode: #{family_mode}" if family_mode
        lines << "config: #{config_path || "none"}"
        lines << "order: #{order_mode}"
        lines << "command: #{command}" if command
        lines << "release mode: #{release_mode}" if release_mode
        lines << "release targets: #{release_target_branches.join(", ")}" unless release_target_branches.empty?
        lines
      end

      def summary
        {
          "outcome" => success? ? "success" : "failure",
          "elapsed_seconds" => elapsed_seconds,
          "selected_count" => selected_members.length,
          "result_count" => visible_results.length,
          "succeeded" => summary_succeeded,
          "skipped" => summary_skipped,
          "failed" => summary_failed,
          "pending" => summary_pending,
          "sync_warnings" => results.select { |result| result.phase == "sync_stash_warning" }.map { |result| "#{result.member_name}: #{result.reason}; #{result.stdout}" },
          "release_log_dirs" => release_log_dirs,
          "resume_hint" => resume_hint,
          "resume_hints" => resume_hints
        }
      end

      def release_log_dirs
        return [] unless command == "release"

        visible_results.filter_map do |result|
          path = result.log_path.to_s if result.respond_to?(:log_path)
          File.dirname(path) unless path.to_s.empty?
        end.uniq
      end

      def append_release_waves(lines)
        wave_results = results.select { |result| release_wave_result?(result) }
        return if wave_results.empty?

        lines << "release waves:"
        wave_results.each do |result|
          lines << "  #{result.member_name}: #{result.stdout} (#{result.reason})"
        end
      end

      def release_wave_result?(result)
        result.phase == "release_wave"
      end

      def visible_results
        results.reject { |result| release_wave_result?(result) }
      end

      def elapsed_seconds
        (@elapsed_seconds || visible_results.sum { |result| result.elapsed_seconds.to_f }).round(3)
      end

      def format_elapsed(seconds)
        total = seconds.to_f.round
        hours = total / 3600
        minutes = (total % 3600) / 60
        remaining_seconds = total % 60
        return format("%d:%02d:%02d", hours, minutes, remaining_seconds) if hours.positive?

        format("%02d:%02d", minutes, remaining_seconds)
      end

      def append_indented_output(lines, output)
        output.to_s.each_line(chomp: true) { |line| lines << "    #{line}" }
      end

      def append_result_stdout(lines, result)
        if machine_readable_result?(result)
          append_result_log_path(lines, result) unless result.ok?
          return
        end

        if suppress_success_output?(result)
          append_result_log_path(lines, result) unless result.ok?
          return
        end

        if output_streamed?(result)
          append_streamed_output_summary(lines, result) unless result.ok?
        elsif template_event_stdout?(result)
          append_template_event_failure_summary(lines, result.stdout) unless result.ok?
        elsif release_event_stdout?(result)
          append_release_event_failure_summary(lines, result.stdout) unless result.ok?
        else
          append_indented_output(lines, Workflow.strip_test_progress_events(result.stdout))
        end
        append_result_log_path(lines, result) unless result.ok? || output_streamed?(result)
      end

      def append_result_log_path(lines, result)
        lines << "    log: #{result.log_path}" if result.respond_to?(:log_path) && !result.log_path.to_s.empty?
      end

      def suppress_success_output?(result)
        result.stdout.to_s.empty? || (%w[template bup bupb update-bundler].include?(command) && result.ok?)
      end

      def machine_readable_result?(result)
        %w[release gha-sha-pins].include?(command) && %w[gha_sha_pins_list gha_sha_pins_review].include?(result.phase.to_s)
      end

      def template_event_stdout?(result)
        command == "template" && template_events(result.stdout).any?
      end

      def release_event_stdout?(result)
        command == "release" && result.phase.to_s.start_with?("release_") && template_events(result.stdout).any?
      end

      def output_streamed?(result)
        result.respond_to?(:output_streamed?) && result.output_streamed?
      end

      def append_streamed_output_summary(lines, result)
        summary = streamed_output_summary(result)
        lines << "    summary: #{summary}" if summary
        recommended_fix = streamed_recommended_fix(result)
        lines << "    recommended fix: #{recommended_fix}" if recommended_fix
        append_result_log_path(lines, result)
        lines << "    output: omitted because it was already streamed"
      end

      # A Ruby backtrace frame ("path:12:in 'meth'" or "from path:12:in ..."). These
      # must never be chosen as a summary: a frame such as bundler/friendly_errors.rb
      # matches /error/ by file name alone and previously became the whole summary.
      BACKTRACE_FRAME = /\A(?:from\s+)?\S+:\d+:in\s+['`]/
      # The first line of a Ruby error report: "path:12:in 'meth': message (Class)".
      ERROR_HEADER = /:\d+:in\s+['`][^'`]*['`]:\s+(?<message>.+?)\s+\((?<klass>[A-Z][\w:]*)\)\z/

      # Known failure signatures with the command that fixes them. A tool's own
      # "Recommended fix:" line always wins over these.
      FAILURE_HINTS = [
        [
          /does not match the version of the specification installed for it|Bundler::CorruptBundlerInstallError/,
          "kettle-family update-bundler --execute (RubyGems/Bundler were upgraded but lockfiles still pin the old " \
            "BUNDLED WITH version, so Bundler re-execs into the old gem; reinstalling Ruby is not needed)"
        ],
        [
          /The gemspecs for path gems changed, but the lockfile can't be updated because\s*frozen mode is set/,
          "re-lock the named lockfile (bundle lock --update) and commit it; the path gem's version changed"
        ],
        [
          /You are not allowed to push this gem/,
          "register a trusted publisher for the gem on rubygems.org (or push the built gem once by hand), then re-run"
        ],
        [
          /1Password .*(?:authorization|desktop app|not signed in)/i,
          "unlock 1Password and approve the access prompt, then re-run the resume command"
        ]
      ].freeze

      def streamed_output_summary(result)
        lines = streamed_output_lines(result)
        root_cause_summary(lines) || last_failure_line(lines)
      end

      # The first error header in the output is the root cause; later ones are
      # wrappers re-raising it ("Failed to get coverage data: ...").
      def root_cause_summary(lines)
        lines.each do |line|
          match = ERROR_HEADER.match(line)
          next unless match

          return "#{match[:klass]}: #{match[:message]}"[0, 400]
        end
        nil
      end

      def last_failure_line(lines)
        candidates = lines.reject { |line| line.match?(BACKTRACE_FRAME) }
        candidates.reverse.find do |line|
          line.match?(/(?:failed|failure|error|exited|aborted)/i) && !line.match?(/\A(?:Files|CI|Actions)/)
        end || candidates.reverse.find { |line| !line.match?(/\A(?:Files|CI|Actions)/) }
      end

      def known_failure_hint(result)
        text = [result.stdout, result.stderr].join("\n")
        FAILURE_HINTS.each { |pattern, fix| return fix if text.match?(pattern) }
        nil
      end

      def streamed_recommended_fix(result)
        lines = streamed_output_lines(result)
        line = lines.reverse.find { |candidate| candidate.match?(/\ARecommended fix:\s+/) }
        return known_failure_hint(result) unless line

        # Some hints are incomplete without their follow-up step (e.g. the
        # kettle-gha-pins pin refresh must be committed + pushed BEFORE
        # re-running the release resume command). Pull the continuation line
        # immediately after the hint into the report so the operator sees the
        # full ordered fix, not just the first command.
        idx = lines.rindex(line)
        follow_up = idx && lines[idx + 1]
        if follow_up&.match?(/\A(?:Then|After|Next|Once)\b/)
          "#{line.sub(/\ARecommended fix:\s+/, "")}; #{follow_up.sub(/\A\w+ /, "")}"
        else
          line.sub(/\ARecommended fix:\s+/, "")
        end
      end

      def streamed_output_lines(result)
        [result.stdout, result.stderr].join("\n").lines.map(&:strip).reject(&:empty?)
      end

      def append_template_event_failure_summary(lines, output)
        diagnostics = template_events(output).filter_map do |event|
          next unless event["type"] == "diagnostic"

          event["message"].to_s.empty? ? event["kind"].to_s : event["message"].to_s
        end.uniq
        diagnostics.each { |message| lines << "    diagnostic: #{message}" unless message.empty? }
        lines << "    template event stream omitted from text report"
      end

      def append_release_event_failure_summary(lines, output)
        events = template_events(output)
        diagnostics = events.filter_map do |event|
          next unless event["type"] == "diagnostic"

          event["message"].to_s.empty? ? event["kind"].to_s : event["message"].to_s
        end.uniq
        summary = events.reverse.find { |event| event["type"] == "summary" }
        diagnostics.each { |message| lines << "    diagnostic: #{message}" unless message.empty? }
        if summary
          detail = [summary["status"], summary["error_message"]].map(&:to_s).reject(&:empty?).join(": ")
          lines << "    summary: #{detail}" unless detail.empty?
        end
        lines << "    release event stream omitted from text report"
      end

      def append_template_summary(lines)
        template_results = results.select { |result| result.phase == "template" }
        return if template_results.empty?

        successful_names = summary_succeeded
        template_results.select! do |result|
          !result.ok? || successful_names.include?(result.member_name)
        end

        changed_files = template_results.sum { |result| template_changed_file_count(result) }
        outcome_counts = template_results.map { |result| template_file_outcomes(result) }
        lines << "template summary:"
        lines << "  #{successful_names.length}/#{selected_members.length} members ok"
        if outcome_counts.any? && outcome_counts.all?
          lines << "  #{outcome_counts.sum { |outcomes| outcomes.fetch(:checksum_hits) }} checksum hits"
          protected = outcome_counts.sum { |outcomes| outcomes.fetch(:checksum_protected) }
          lines << "  #{protected} checksum-protected changes" if protected.positive?
          lines << "  #{outcome_counts.sum { |outcomes| outcomes.fetch(:unchanged) }} unchanged"
        end
        lines << "  #{changed_files} file#{"s" unless changed_files == 1} changed"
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
        summaries = template_events(output).select { |event| event["type"] == "summary" }
        return nil if summaries.empty?

        changed_files = summaries.flat_map { |event| Array(event["changed_files"] || event[:changed_files]) }
        changed_files = changed_files.map(&:to_s).reject(&:empty?).uniq
        return changed_files.length unless changed_files.empty?

        summary = summaries.reverse.find { |event| event.key?("changed_count") }
        summary&.fetch("changed_count")&.to_i
      end

      def template_file_outcomes(result)
        summary = template_events(result.stdout).reverse.find do |event|
          event["type"] == "summary" && event.key?("checksum_hit_count") &&
            event.key?("checksum_protected_count") && event.key?("unchanged_count")
        end
        return unless summary

        {
          checksum_hits: summary.fetch("checksum_hit_count").to_i,
          checksum_protected: summary.fetch("checksum_protected_count").to_i,
          unchanged: summary.fetch("unchanged_count").to_i
        }
      end

      def template_events(output)
        output.to_s.each_line.filter_map do |line|
          payload = JSON.parse(line)
          payload if payload.is_a?(Hash) && payload["event_version"]
        rescue JSON::ParserError
          nil
        end
      end

      def append_member_release_targets(lines)
        return if member_release_target_branches.empty?

        lines << "member release targets:"
        member_release_target_branches.each do |member_name, branches|
          lines << "  #{member_name}: #{branches.join(", ")}"
        end
      end

      def result_state(result)
        return "warning" if result.phase == "sync_stash_warning"
        return "skipped" if result.skipped
        return "ok" if result.success

        "failed"
      end

      def member_result_command?
        MEMBER_RESULT_COMMANDS.include?(command)
      end

      def selected_names
        return selected_members.map(&:name) unless branch_stack_template?

        selected_members.flat_map do |member|
          branches = member_release_target_branches[member.name]
          branches ? branches.map { |branch| "#{member.name}@#{branch}" } : [member.name]
        end
      end

      def selected_member_results
        return {} unless member_result_command?

        selected_identities = selected_names
        built = visible_results.each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |result, memo|
          identity = result_identity(result)
          next unless selected_identities.include?(identity)

          memo[identity] << result
        end
        built.sort.to_h
      end

      def result_identity(result)
        if branch_stack_template? && result.branch && member_release_target_branches.fetch(result.member_name, []).include?(result.branch)
          "#{result.member_name}@#{result.branch}"
        else
          result.member_name
        end
      end

      def branch_stack_template?
        command == "template" && !member_release_target_branches.empty?
      end

      def summary_succeeded
        succeeded = selected_member_results.filter_map do |member_name, member_results|
          next if member_results.empty?
          member_results = summary_terminal_member_results(member_results)
          next if member_results.empty?
          next if command == "template" && member_results.none? { |result| result.phase == "template" }
          next if command == "template" && member_results.any? { |result| result.phase == "template" && result.skipped }
          next if command == "bup" && member_results.none? { |result| result.phase == "bup" }
          next if member_results.any? { |result| !result.ok? }
          next if member_results.all?(&:skipped)

          member_name
        end
        git_sync_covered_member_names(succeeded)
      end

      def summary_skipped
        selected_member_results.filter_map do |member_name, member_results|
          next if member_results.empty?
          member_results = summary_terminal_member_results(member_results)
          next if member_results.empty?
          next unless member_results.all?(&:skipped)

          member_name
        end
      end

      def summary_failed
        # Alphabetical summary lists, regardless of parallel completion order.
        visible_results.reject(&:ok?).sort_by.with_index { |result, index| [result.member_name, index] }.map do |result|
          {
            "member" => result_identity(result),
            "phase" => result.phase,
            "reason" => result.reason || "command failed"
          }
        end
      end

      def summary_pending
        return [] unless member_result_command?
        return [] if visible_results.empty?

        ran = summary_ran_member_names
        reason = pending_reason
        (selected_names - ran).sort.map do |member_name|
          {
            "member" => member_name,
            "phase" => command,
            "reason" => reason
          }
        end
      end

      def pending_reason
        if visible_results.any? { |result| !result.ok? }
          "not run after earlier failure"
        else
          "no command result recorded"
        end
      end

      def summary_ran_member_names
        if command == "template"
          failed = visible_results.reject(&:ok?).map { |result| result_identity(result) }
          templated = selected_member_results.filter_map do |identity, member_results|
            identity if member_results.any? { |result| result.phase == "template" }
          end
          return (failed + templated).uniq
        end
        if command == "bup"
          failed = visible_results.reject(&:ok?).map { |result| result_identity(result) }
          updated = selected_member_results.filter_map do |identity, member_results|
            identity if member_results.any? { |result| result.phase == "bup" }
          end
          return (failed + updated).uniq
        end

        return git_sync_covered_member_names(selected_member_results.keys) unless command == "release"

        failed = visible_results.reject(&:ok?).map(&:member_name).uniq.sort
        terminal = selected_member_results.filter_map do |member_name, member_results|
          member_name if member_results.any? { |result| release_terminal_result?(result) }
        end
        (failed + terminal.sort).uniq
      end

      def git_sync_covered_member_names(member_names)
        return member_names unless Workflow::GIT_SYNC_COMMANDS.key?(command)

        covered = member_names.to_set
        GitRoots.group(selected_members).each_value do |group|
          covered.merge(group.map(&:name)) if covered.include?(group.first.name)
        end
        covered.to_a.sort
      end

      def summary_terminal_member_results(member_results)
        return member_results unless command == "release"

        member_results.select { |result| release_terminal_result?(result) }
      end

      def release_terminal_result?(result)
        result.phase == "release_skip" ||
          result.phase == "release_blocked" ||
          result.phase == "release_publish" ||
          result.phase == "release_build"
      end

      def summary_list(values)
        values.empty? ? "none" : values.join(", ")
      end

      def summary_entry(entry)
        reason = entry.fetch("reason")
        "#{entry.fetch("member")} #{entry.fetch("phase")} (#{reason})"
      end

      def append_metadata_results(lines)
        lines << "metadata:"
        rows = [["gem", "version", "ruby", "licenses", "authors"]]
        selected_members.each do |member|
          rows << [
            member.name.to_s,
            member.version.to_s,
            blank_as_none(member.required_ruby_version),
            blank_as_none(Array(member.licenses).join(", ")),
            blank_as_none(Array(member.authors).join(", "))
          ]
        end
        lines.concat(format_table(rows).map { |line| "  #{line}" })
      end

      def append_release_state_results(lines)
        uniform_branch = release_state_uniform_branch
        columns = release_state_columns(uniform_branch: uniform_branch)
        col_keys = columns.map(&:first)
        has_br = col_keys.include?(:br)
        has_transfer = col_keys.include?(:transfer)
        has_worktrees = col_keys.include?(:wt)
        has_remote_issues = col_keys.include?(:remote)
        has_ci = col_keys.include?(:ci)
        has_activity = ACTIVITY_COLUMNS.keys.any? { |kind| col_keys.include?(kind) }

        lines << "release state:"
        lines << "  br: #{uniform_branch}" if uniform_branch
        lines << "  legend:"
        lines << "    🌊 release wave (1-based, as selected by --only waveN); members in a wave release together after earlier waves" if col_keys.include?(:wave)
        lines << "    versions: V.rb, ch (changelog), rel (RubyGems), GH (GitHub); #{SAME_AS_LEFT} matches column to left"
        lines << "    state: bump (unrel at rel), unrel (unreleased entries), prep (ready to publish), prep+ (prep + unrel), - (clean)"
        lines << "    git: ^ahead vbehind the release tag, ignoring release-flow chore(checksums)/chore(release) commits (remote in parens if different), and dirty (+ staged, ? untracked, * unstaged, ! conflict); - clean"
        lines << "    br: checkout branch (- main)" if has_br
        lines << "    T(n): filter-aware kettle-jem transfer changelog lag (missing/applicable, xN excluded-present; - up to date)" if has_transfer
        lines << "    wt: linked git worktrees (- none, N count, @ inside linked worktree, @+N inside one with N others)" if has_worktrees
        lines << "    remote: git remote org mismatches (- ok, !<org> mismatched org)" if has_remote_issues
        lines << "    CI: GitHub Actions snapshot (✅ pass, ⏳ run, ❌ fail, 🔼 unpushed, ❓ error, - n/a)" if has_ci
        lines << "    🔀 open non-draft PRs, 🐛 open issues, 🔓 open Dependabot alerts per GitHub repository, 💬 open Ruby Users Forum topics per forum tag (? unavailable, - none); a repository or tag shared by several members is reported once, on its first member" if has_activity

        rows = [columns.map(&:last)]
        shared_rows = {}
        shared_deduped = false
        displayed, collapsed_branch_rows = release_state_displayed_results
        displayed.each do |result|
          row_hash = release_state_row_hash(result, collapse_main_branch: has_br && release_state_mixed_branches?)
          state = result.state || {}
          shared_root = state["shared_changelog_root"]
          if shared_root
            key = [shared_root, result.branch, state["latest_released"]]
            if shared_rows.key?(key)
              SHARED_COHORT_KEYS.each do |col_key|
                next unless row_hash.key?(col_key)

                value = row_hash[col_key]
                next if value == SAME_AS_LEFT || value == "-"
                next unless value == shared_rows[key][col_key]

                row_hash[col_key] = "-"
                shared_deduped = true
              end
            else
              shared_rows[key] = row_hash.dup
            end
          end
          rows << col_keys.map { |col_key| row_hash.fetch(col_key) }
        end
        lines << "    -: shared family value reported on the first matching cohort row" if shared_deduped
        lines << "    branch rows identical to their member's checked-out row are not repeated: #{collapsed_branch_rows.join(", ")}" unless collapsed_branch_rows.empty?
        lines.concat(format_release_state_table(rows, col_keys).map { |line| "  #{line}" })
        append_release_state_remote_warnings(lines) if has_remote_issues
        failures = results.reject(&:ok?)
        return if failures.empty?

        lines << "release state errors:"
        failures.each do |result|
          lines << "  failed #{result.member_name} #{result.reason || ""}".rstrip
          lines << "    #{result.stderr}" unless result.stderr.to_s.empty?
        end
      end

      def release_state_columns(uniform_branch: release_state_uniform_branch)
        columns = []
        columns << [:wave, "🌊"] if release_state_has_waves?
        columns << [:branch, "branch"] if release_state_has_branches?
        columns << [:gem, "gem"]
        columns << [:br, "br"] unless uniform_branch
        columns << [:v_rb, "V.rb"]
        columns << [:ch, "ch"]
        columns << [:rel, "rel"]
        columns << [:gh, "GH"]
        columns << [:transfer, release_state_transfer_changelog_header] if release_state_has_transfer_lag?
        columns << [:git, "git"]
        columns << [:wt, "wt"] if release_state_has_worktrees?
        columns << [:remote, "remote"] if release_state_has_remote_issues?
        columns << [:state, "state"]
        columns << [:ci, "CI"] if release_state_has_ci?
        ACTIVITY_COLUMNS.each { |kind, header| columns << [kind, header] if release_state_has_activity?(kind) }
        columns
      end

      def release_state_row_hash(result, collapse_main_branch: false)
        state = result.state || {}
        v_rb = state.fetch("version", "unknown").to_s
        v_ch = state.fetch("latest_changelog_version", nil).to_s
        v_ch = "none" if v_ch.empty?
        v_rel = state.fetch("latest_released", nil).to_s
        v_rel = "unknown" if v_rel.empty?
        v_gh_raw = release_state_github_release(state)

        ch_cell = (v_rb != "unknown" && v_ch == v_rb) ? SAME_AS_LEFT : v_ch
        rel_cell = (v_ch != "none" && v_ch != "unknown" && v_rel == v_ch) ? SAME_AS_LEFT : v_rel
        gh_cell = release_state_chained_github_release(v_rel, v_gh_raw)

        br_value = release_state_checkout(state)
        br_value = "-" if collapse_main_branch && br_value == "main"

        {
          wave: (state["wave"] || "-").to_s,
          branch: result.branch.to_s.empty? ? "current" : result.branch.to_s,
          gem: state.fetch("gem_name", result.member_name).to_s,
          br: br_value,
          v_rb: v_rb,
          ch: ch_cell,
          rel: rel_cell,
          gh: gh_cell,
          transfer: release_state_transfer_changelog_value(state),
          git: release_state_ahead_behind(state),
          wt: release_state_worktree(state),
          remote: release_state_remote(state),
          state: release_state_summary_state(state),
          ci: release_state_ci(state),
          prs: release_state_activity(state, "prs"),
          issues: release_state_activity(state, "issues"),
          sec: release_state_activity(state, "sec"),
          rf: release_state_activity(state, "rf")
        }
      end

      def release_state_chained_github_release(latest_released, github_release)
        return github_release if %w[missing error unknown].include?(github_release) || github_release.start_with?("🔴 ")
        return github_release if latest_released.empty? || latest_released == "unknown"

        release_state_release_versions_match?(latest_released, github_release) ? SAME_AS_LEFT : github_release
      end

      def release_state_summary_state(state)
        unrel = state["unreleased_entries"] == true
        prep = state["prepared_release_pending"] == true
        bump = state["bump_release_pending"] == true
        pend = state["pending_release"] == true

        return "prep+" if prep && unrel
        return "prep" if prep
        return "bump" if bump
        return "unrel" if unrel
        return "pend" if pend

        "-"
      end

      def release_state_uniform_branch
        return nil if results.empty?

        branches = results.map { |result| release_state_checkout(result.state || {}) }.uniq
        return nil unless branches.length == 1
        return nil unless DEFAULT_BRANCH_NAMES.include?(branches.first)

        branches.first
      end

      def release_state_mixed_branches?
        results.map { |result| release_state_checkout(result.state || {}) }.uniq.length > 1
      end

      def release_state_has_transfer_lag?
        results.any? { |result| (result.state || {}).fetch("transfer_changelog_lag", 0).to_i.positive? }
      end

      def release_state_has_ci?
        results.any? { |result| result.state.is_a?(Hash) && !result.state["ci_state"].to_s.empty? }
      end

      # A count column shows only when some repository has open items or an
      # unknown count; all-zero (and never-fetched) columns self-hide.
      def release_state_has_activity?(kind)
        results.any? do |result|
          counts = (result.state || {})["activity"]
          counts.is_a?(Hash) && counts.key?(kind.to_s) && (counts[kind.to_s].nil? || counts[kind.to_s].positive?)
        end
      end

      # 0 -> "-" like every other column; nil (could not be determined) -> "?",
      # never "-": a failed fetch must not look like a clean repository.
      def release_state_activity(state, kind)
        counts = state["activity"]
        return "-" unless counts.is_a?(Hash) && counts.key?(kind)

        value = counts[kind]
        return "?" if value.nil?

        value.zero? ? "-" : value.to_s
      end

      def release_state_ci(state)
        value = state.fetch("ci_state", nil).to_s
        return "-" if value.empty?

        CI_STATE_GLYPHS.fetch(value, value)
      end

      def release_state_transfer_changelog_header
        total = results.filter_map do |result|
          value = (result.state || {}).fetch("transfer_changelog_total", nil)
          value unless value.to_s.empty?
        end.first
        "T(#{total || "?"})"
      end

      def release_state_transfer_changelog_value(state)
        missing = state.fetch("transfer_changelog_lag", 0).to_i
        return "-" if missing.zero?

        applicable = state.fetch("transfer_changelog_applicable", nil)
        return missing.to_s if applicable.nil?

        excluded_present = state.fetch("transfer_changelog_excluded_present", 0).to_i
        value = "#{missing}/#{applicable.to_i}"
        excluded_present.positive? ? "#{value} x#{excluded_present}" : value
      end

      def release_state_github_release(state)
        lookup_status = state["github_release_status"]
        return lookup_status if %w[missing error].include?(lookup_status)

        github_release = state.fetch("github_latest_release", nil).to_s
        return "unknown" if github_release.empty?

        latest_released = state.fetch("latest_released", nil).to_s
        return github_release if latest_released.empty? || latest_released == "unknown"

        gem_name = state.fetch("gem_name", nil)
        release_state_release_versions_match?(latest_released, github_release, gem_name: gem_name) ? github_release : "🔴 #{github_release}"
      end

      # Release tags are "v<version>", or "<gem>-v<version>" for a member on an
      # independent version series (Config#release_tag_prefix_for).
      def release_state_release_versions_match?(latest_released, github_release, gem_name: nil)
        tag = github_release.to_s
        tag = tag.delete_prefix("#{gem_name}-") unless gem_name.to_s.empty?
        latest_released.to_s.delete_prefix("v") == tag.delete_prefix("v")
      end

      def release_state_checkout(state)
        branch = state.fetch("current_branch", nil).to_s
        branch.empty? ? "unknown" : branch[0, 10]
      end

      def release_state_ahead_behind(state)
        local_ahead = state.fetch("ahead", nil)
        local_behind = state.fetch("behind", nil)
        dirty = release_state_git_dirty_indicator(state)
        dirty_flag = (dirty && dirty != "-") ? dirty : nil
        if local_ahead.nil? && local_behind.nil?
          return dirty_flag ? "unknown #{dirty_flag}" : "unknown"
        end

        remote_ahead = state.fetch("remote_ahead", nil)
        remote_behind = state.fetch("remote_behind", nil)
        parts = []
        if local_ahead.to_i.positive? || (remote_ahead && remote_ahead != local_ahead)
          parts << "^#{release_state_count(local_ahead, remote_ahead)}"
        end
        if local_behind.to_i.positive? || (remote_behind && remote_behind != local_behind)
          parts << "v#{release_state_count(local_behind, remote_behind)}"
        end
        parts << dirty_flag if dirty_flag
        parts.empty? ? "-" : parts.join(" ")
      end

      def release_state_git_dirty_indicator(state)
        GIT_STATE_SYMBOLS[state.fetch("git_state", nil).to_s]
      end

      def release_state_has_worktrees?
        results.any? do |result|
          state = result.state || {}
          state["git_worktree"] == true || state["git_linked_worktrees"].to_i.positive?
        end
      end

      def release_state_worktree(state)
        linked = state["git_linked_worktrees"].to_i
        if state["git_worktree"] == true
          others = [linked - 1, 0].max
          others.positive? ? "@+#{others}" : "@"
        elsif linked.positive?
          linked.to_s
        else
          "-"
        end
      end

      def release_state_has_remote_issues?
        results.any? do |result|
          state = result.state || {}
          Array(state["git_remote_issues"]).any?
        end
      end

      def release_state_remote(state)
        issues = Array(state["git_remote_issues"])
        return "-" if issues.empty?

        owners = issues.map { |issue| issue["owner"].to_s }.reject(&:empty?).uniq
        owners.empty? ? "!" : "!#{owners.join(",")}"
      end

      def append_release_state_remote_warnings(lines)
        lines << "remote warnings:"
        seen = {}
        results.each do |result|
          issues = Array((result.state || {})["git_remote_issues"])
          issues.each do |issue|
            key = [result.member_name, issue["remote"], issue["url"]]
            next if seen[key]

            seen[key] = true
            lines << "  #{result.member_name} #{issue["remote"]}: #{issue["reason"]} (#{issue["url"]})"
            lines << "    fix: #{issue["recommended_command"]}" if issue["recommended_command"]
          end
        end
        lines << "  run `kettle-family fix-remotes --execute` to auto-fix permanently redirected GitHub remotes"
      end

      def release_state_count(local_value, remote_value)
        local_text = local_value.nil? ? "?" : local_value.to_s
        return local_text if remote_value.nil? || remote_value == local_value

        "#{local_text}(#{remote_value})"
      end

      # A member whose checkout sits on one of its release target branches gets
      # a "current" row and a branch row for that same branch, read from the
      # same working tree. When every displayed cell matches, the branch row only
      # repeats the current row, so it is not rendered (JSON and selection keep
      # both results). A branch row that differs, such as one read from a
      # worktree of a branch that is not checked out, always renders.
      # @return [Array(Array, Array<String>)] displayed results, collapsed "member@branch" labels
      def release_state_displayed_results
        current_rows = results.select { |result| result.branch.to_s.empty? }.to_h { |result| [result.member_name, result] }
        collapsed = []
        displayed = results.reject do |result|
          current = current_rows[result.member_name]
          next false if result.branch.to_s.empty? || current.nil?
          next false unless (current.state || {})["current_branch"].to_s == result.branch.to_s

          same = COMPARED_BRANCH_ROW_COLUMNS.all? do |column|
            release_state_row_hash(current)[column] == release_state_row_hash(result)[column]
          end
          collapsed << "#{result.member_name}@#{result.branch}" if same
          same
        end
        [displayed, collapsed]
      end

      def release_state_has_waves?
        results.any? { |result| (result.state || {})["wave"] }
      end

      def release_state_has_branches?
        results.any? { |result| !result.branch.to_s.empty? }
      end

      def display_width(text)
        str = text.to_s
        str.length + str.count(WIDE_GLYPHS)
      end

      def format_release_state_table(rows, col_keys)
        widths = rows.transpose.map { |column| column.map { |cell| display_width(cell) }.max }
        rows.flat_map.with_index do |row, index|
          if index.zero?
            header = row.each_with_index.map { |value, i| pad_cell(value, widths.fetch(i), style: :dim) }.join("  ").rstrip
            divider = widths.map { |width| colorize("-" * width, :dim) }.join("  ")
            [header, divider]
          else
            line = row.each_with_index.map do |value, i|
              pad_cell(value, widths.fetch(i), style: release_state_cell_style(col_keys.fetch(i), value))
            end.join("  ").rstrip
            [line]
          end
        end
      end

      def pad_cell(value, width, style: nil)
        text = value.to_s
        padding = " " * [width - display_width(text), 0].max
        "#{colorize(text, style)}#{padding}"
      end

      def colorize(text, style)
        return text unless @active_color && style

        code = ANSI_CODES[style]
        code ? "#{code}#{text}#{ANSI_CODES[:reset]}" : text
      end

      def release_state_cell_style(col_key, value)
        return :dim if value == SAME_AS_LEFT || value == "-"

        case col_key
        when :gh
          (:red if %w[missing error].include?(value) || value.start_with?("🔴 "))
        when :git
          if value.include?("!")
            :red
          elsif value.match?(/[+*?]|v\d/)
            :yellow
          end
        when :br, :wt
          :cyan
        when :transfer
          :yellow
        when :remote
          :red
        when :state
          case value
          when "prep", "prep+" then :green
          when "unrel" then :cyan
          when "bump", "pend" then :yellow
          end
        end
      end

      def format_table(rows)
        widths = rows.transpose.map { |column| column.map { |cell| display_width(cell) }.max }
        rows.flat_map.with_index do |row, index|
          line = row.each_with_index.map { |value, i| pad_cell(value, widths.fetch(i)) }.join("  ").rstrip
          index.zero? ? [line, widths.map { |width| "-" * width }.join("  ")] : [line]
        end
      end

      def blank_as_none(value)
        text = value.to_s.strip
        text.empty? ? "(none)" : text
      end

      def resume_hint
        resume_hints.first
      end

      def resume_hints
        return [] if success?
        return non_release_resume_hints unless command == "release"

        release_resume_hints
      end

      # Commands whose member dispatch is not positional are defined once, on
      # Selection, because that is also where --start-at is rejected for them.
      # Report needs the same classification to emit a set-based resume hint
      # instead of a positional one. See the documentation on
      # Selection::NON_POSITIONAL_DISPATCH_COMMANDS for the measured evidence.
      def non_positional_dispatch?
        Selection.non_positional_dispatch?(command)
      end

      def non_release_resume_hints
        return non_positional_resume_hints if non_positional_dispatch?

        failed = results.find { |result| !result.ok? }
        failed ? [resume_hint_for(failed)] : []
      end

      # Test gets one hint per failure plus a set-based hint for members that never
      # ran. --only selects by name rather than position, so it resumes exactly the
      # unfinished members regardless of how dispatch ordered them. Template uses
      # one combined hint because it is idempotent and family-lockstep.
      #
      # A family-root failure takes precedence and suppresses the set-based hint:
      # that phase aborts the entire run before member dispatch, so every member
      # needs the whole command re-run rather than a subset resumed by name.
      def non_positional_resume_hints
        root_failure = results.find { |result| !result.ok? && family_root_phase?(result.phase) }
        return [resume_hint_for(root_failure)] if root_failure
        return template_resume_hints if command == "template"

        failed_hints = visible_results.reject(&:ok?).filter_map { |result| resume_hint_for(result) }.uniq
        pending_names = summary_pending.map { |entry| entry.fetch("member") }
        return failed_hints if pending_names.empty?

        [*failed_hints, "kettle-family #{command} --only #{pending_names.join(",")}"]
      end

      def template_resume_hints
        member_names = visible_results.reject(&:ok?).map { |result| result_identity(result) }
        member_names.concat(summary_pending.map { |entry| entry.fetch("member") })
        member_names = member_names.compact.uniq.sort
        return ["kettle-family template"] if member_names.empty?

        ["kettle-family template --only #{member_names.join(",")}"]
      end

      def release_resume_hints
        pending_names = summary_pending.map { |entry| entry.fetch("member") }
        failures = visible_results.reject(&:ok?)
        # The family changelog runs before any member and is attributed to the
        # member that owns the shared version file, which is often an already
        # released member of an earlier wave. Resuming "--only <that member>"
        # would target a published gem; the resumed run redoes the changelog
        # itself, so the unfinished members are the whole resume set.
        failures = failures.reject { |result| result.phase == "family_changelog" } unless pending_names.empty?
        failed_hints = merged_release_failure_hints(failures)
        return failed_hints if pending_names.empty?

        [*failed_hints, release_resume_hint_for_pending(pending_names)]
      end

      # Members within a wave run in parallel, so failures that need the same
      # resume step share one command (--only a,b,c) instead of one line each.
      # Results carrying a bespoke resume_command are kept verbatim.
      def merged_release_failure_hints(failures)
        groups = {}
        order = []
        failures.each do |result|
          custom = result.respond_to?(:resume_command) && !result.resume_command.to_s.empty?
          if custom || result.member_name.nil? || result.phase == "aggregate_github_release"
            hint = release_resume_hint(result)
            order << [:raw, hint] if hint && !order.include?([:raw, hint])
            next
          end
          step = release_resume_step_for(result)
          key = [:group, step]
          order << key unless groups.key?(key)
          (groups[key] ||= []) << result.member_name
        end
        order.map do |kind, value|
          next value if kind == :raw

          hint = "#{release_resume_base} --only #{groups[[kind, value]].uniq.join(",")}"
          value ? "#{hint} --start-step #{value}" : hint
        end
      end

      def resume_hint_for(result)
        return release_resume_hint(result) if command == "release"
        return "kettle-family #{command}" if family_root_phase?(result.phase)
        # A positional --start-at would silently drop pending members that are
        # ordered ahead of this one, so wave-dispatched commands resume by name.
        return "kettle-family #{command} --only #{result_identity(result)}" if non_positional_dispatch?

        "kettle-family #{command} --start-at #{result.member_name}"
      end

      def family_root_phase?(phase)
        phase.to_s.start_with?("family_root_") || phase == "commit_family_root_bundle_update"
      end

      def release_resume_hint(result)
        return result.resume_command if result.respond_to?(:resume_command) && !result.resume_command.to_s.empty?
        return nil if result.phase == "aggregate_github_release"

        hint = release_resume_base
        hint = "#{hint} --only #{result.member_name}" if result.member_name
        step = release_resume_step_for(result)
        hint = "#{hint} --start-step #{step}" if step
        hint
      end

      def release_resume_step_for(result)
        step = result.respond_to?(:resume_step) ? result.resume_step : nil
        return step if step
        return nil unless result.phase.to_s.start_with?("release_")

        Workflow.extract_release_resume_step(result)
      end

      def release_resume_hint_for_pending(member_names)
        "#{release_resume_base} --only #{member_names.join(",")}"
      end

      def release_resume_base
        arguments = ["kettle-family", "release", "--execute"]
        arguments << "--publish" if release_mode == "publish"
        shell_join([*arguments, *release_resume_arguments])
      end

      def shell_join(arguments)
        arguments.map do |argument|
          value = argument.to_s
          value.match?(/\A[A-Za-z0-9_.,:=+\/-]+\z/) ? value : Shellwords.escape(value)
        end.join(" ")
      end
    end
  end
end
