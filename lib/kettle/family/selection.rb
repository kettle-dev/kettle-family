# frozen_string_literal: true

module Kettle
  module Family
    class Selection
      STATUS_TOKEN_KEYS = {
        "unreleased" => "unreleased_entries",
        "unrel" => "unreleased_entries",
        "prepared" => "prepared_release_pending",
        "prep" => "prepared_release_pending",
        "pending" => "pending_release",
        "pend" => "pending_release",
        "bump" => "bump_release_pending"
      }.freeze
      CI_TOKEN_CODES = {
        "ci:pass" => "P",
        "ci:passing" => "P",
        "ci:p" => "P",
        "ci:run" => "R",
        "ci:running" => "R",
        "ci:r" => "R",
        "ci:fail" => "F",
        "ci:failed" => "F",
        "ci:failing" => "F",
        "ci:f" => "F",
        "ci:unpushed" => "U",
        "ci:u" => "U",
        "ci:error" => "?",
        "ci:?" => "?",
        "ci:none" => "-",
        "ci:-" => "-"
      }.freeze
      CI_TOKEN_PREFIX = "ci:"
      WAVE_SELECTOR_RE = /\Awave(?:[-_])?(\d+)\z/i

      # Commands whose member dispatch is not positional, so `--start-at` cannot
      # express "the members that still need work" for them.
      #
      # template groups members into dependency waves derived from gemspec
      # dependencies and test uses a concurrent work queue. In both, a failure only
      # sets a stop flag that prevents threads from popping further work: members
      # already in flight finish while later waves never run. The pending set is
      # therefore interleaved through the configured order rather than being a
      # suffix of it, so no --start-at value selects exactly that set.
      #
      # Measured on the kettle-dev family: nomono failed in template wave 1 and
      # left kettle-dev, kettle-changelog, kettle-family and kettle-soup-cover
      # pending at ordered positions 6, 8, 9 and 11, while kettle-drift at 7 and
      # kettle-wash at 10 had already succeeded. The pending positions were
      # [5, 7, 8, 10] against a required suffix of [9, 10, 11, 12].
      #
      # These commands ignore the configured `release.waves`, which only feed
      # display_members_for and so only affect release ordering.
      NON_POSITIONAL_DISPATCH_COMMANDS = %w[template test].freeze

      def self.non_positional_dispatch?(command)
        NON_POSITIONAL_DISPATCH_COMMANDS.include?(command)
      end

      # Rejects `--start-at` for commands whose dispatch is not positional, rather
      # than letting it silently drop members. Mirrors the class-method validation
      # convention used by validate_release_state_only_filter! so callers in the CLI
      # do not have to know which commands are affected.
      def self.validate_positional_start_at!(command, start_at, branch: nil)
        return if start_at.nil? || start_at.to_s.empty?
        return unless non_positional_dispatch?(command)
        return if command == "template" && !branch.to_s.empty?

        detail = if command == "template"
          "Use --only #{start_at} (or the prior report's retry hint), or MEMBER@BRANCH for a branch-stack resume."
        else
          "Use --only #{start_at} (or the resume hint from the previous report) instead."
        end
        raise Error, "--start-at is not supported for #{command}: members are dispatched in dependency " \
                     "waves, so a positional resume would silently skip members that never ran. #{detail}"
      end

      def self.status_tokens
        STATUS_TOKEN_KEYS.keys
      end

      def self.status_token?(value)
        STATUS_TOKEN_KEYS.key?(value.to_s)
      end

      def self.status_selectors?(filter)
        split_tokens(filter).any? { |token| status_token?(token) }
      end

      def self.ci_tokens
        CI_TOKEN_CODES.keys
      end

      def self.ci_token?(value)
        CI_TOKEN_CODES.key?(value.to_s.downcase)
      end

      def self.ci_code(value)
        CI_TOKEN_CODES[value.to_s.downcase]
      end

      def self.ci_selectors?(filter)
        split_tokens(filter).any? { |token| ci_token?(token) }
      end

      def self.wave_selector?(value)
        WAVE_SELECTOR_RE.match?(value.to_s)
      end

      def self.wave_selectors?(only)
        split_tokens(only).any? { |token| wave_selector?(token) }
      end

      def self.wave_number(value)
        match = value.to_s.match(WAVE_SELECTOR_RE)
        return nil unless match

        number = match[1].to_i
        raise Error, "invalid wave selector #{value.inspect}; wave numbers start at 1 (for example wave1)" if number < 1

        number
      end

      def self.split_tokens(value)
        value.to_s.split(",").map(&:strip).reject(&:empty?)
      end

      # Defined as a singleton method above the `private` keyword: a `private`
      # instance modifier does not apply to `def self.` definitions.
      #
      # Branches of one member that currently satisfy +tokens+. Used to decide
      # per-branch bump work, so a bump never touches a branch that has nothing
      # to release.
      def self.branches_matching(release_state_results, member_name:, tokens:)
        keys = Array(tokens).map(&:to_s).filter_map { |token| STATUS_TOKEN_KEYS[token] }
        return [] if keys.empty?

        Array(release_state_results).select do |result|
          result.member_name == member_name && keys.all? { |key| result.state[key] == true }
        end.map(&:branch).compact.uniq
      end

      def self.member_names(only)
        split_tokens(only).map { |selector| selector.split("@", 2).first }
      end

      def self.explicit_member_names(only, known_names: nil)
        known = known_names ? Array(known_names).map(&:to_s) : nil
        split_tokens(only).filter_map do |token|
          next if status_token?(token) || ci_token?(token)
          next if wave_selector?(token) && !(known && known.include?(token))

          token.split("@", 2).first
        end
      end

      def self.branch_selectors(only)
        split_tokens(only).filter_map do |selector|
          member_name, branch = selector.split("@", 2)
          next unless branch
          raise Error, "invalid branch selector #{selector.inspect}; expected MEMBER@BRANCH" if member_name.empty? || branch.empty?

          [member_name, branch]
        end
      end

      # Kept as a no-op compatibility hook: status/CI tokens now compose with
      # explicit member names and wave selectors via intersection.
      def self.validate_release_state_only_filter!(_only)
        nil
      end

      # Computes a dependency-closed release selection when CI slicing excluded
      # one or more pending family members. Any selected member that depends
      # (directly or transitively) on an excluded pending member is deferred so
      # downstream gems never release ahead of a failed or still-running upstream
      # dependency.
      def self.defer_unsatisfied_dependencies(selected:, family_members:, excluded_pending_names:, ci_snapshots: {})
        excluded = Array(excluded_pending_names).map(&:to_s).uniq
        return {selected: selected, deferred: []} if excluded.empty? || selected.empty?

        family_name_set = family_members.map(&:name)
        blockers = excluded.each_with_object({}) do |name, memo|
          snapshot = ci_snapshots[name]
          code = snapshot.is_a?(Hash) ? (snapshot[:code] || CiMonitor.code_for(snapshot)) : snapshot.to_s
          memo[name] = {dependency: name, dependency_ci: code.empty? ? "excluded" : code}
        end

        remaining = selected.dup
        deferred = []
        loop do
          newly_deferred = []
          remaining.each do |member|
            deps = (Array(member.dependencies) + Array(member.release_dependencies)).map(&:to_s).uniq & family_name_set
            blocker_dep = deps.find { |dep| blockers.key?(dep) }
            next unless blocker_dep

            root_blocker = blockers.fetch(blocker_dep)
            entry = {
              member: member,
              dependency: blocker_dep,
              root_dependency: root_blocker[:dependency],
              dependency_ci: root_blocker[:dependency_ci]
            }
            newly_deferred << entry
            blockers[member.name] = root_blocker
          end
          break if newly_deferred.empty?

          deferred.concat(newly_deferred)
          deferred_names = newly_deferred.map { |entry| entry[:member].name }
          remaining.reject! { |member| deferred_names.include?(member.name) }
        end

        {selected: remaining, deferred: deferred}
      end

      def initialize(members:, release_state_results: nil, ci_snapshots: nil, waves: nil, **options)
        @members = members
        @release_state_results = release_state_results
        @ci_snapshots = ci_snapshots
        @waves = waves
      end

      # Applies all non-CI selection stages (explicit names, waves, release-state
      # status tokens, non-CI excludes, and --start-at) so callers can query CI
      # snapshots strictly for the pre-filtered candidate set.
      def apply_before_ci(only: nil, exclude: nil, start_at: nil, **options)
        selected = members
        selected = select_only(selected, only, include_ci: false) if only
        selected = select_exclude(selected, exclude, include_ci: false) if exclude
        selected = select_start_at(selected, start_at) if start_at
        selected
      end

      def apply(only: nil, exclude: nil, start_at: nil, **options)
        pre_ci = apply_before_ci(only: only, exclude: exclude, start_at: start_at)
        selected = apply_ci_filters(pre_ci, only: only, exclude: exclude)
        if selected.empty?
          if !pre_ci.empty? && ci_snapshots && (self.class.ci_selectors?(only) || self.class.ci_selectors?(exclude))
            summary = pre_ci.map { |member| "#{member.name} [#{ci_code_for(member)}]" }.join(", ")
            raise Error, "selection is empty (filtered by CI: #{summary})"
          end
          raise Error, "selection is empty"
        end

        selected
      end

      private

      attr_reader :members, :release_state_results, :ci_snapshots

      def apply_ci_filters(selected, only:, exclude:)
        filtered = selected
        if only
          only_ci = self.class.split_tokens(only).select { |token| self.class.ci_token?(token) }
          filtered = select_ci_status(filtered, only_ci) unless only_ci.empty?
        end
        if exclude
          exclude_ci = self.class.split_tokens(exclude).select { |token| self.class.ci_token?(token) }
          filtered = reject_ci_status(filtered, exclude_ci) unless exclude_ci.empty?
        end
        filtered
      end

      def select_only(selected, only, include_ci: true)
        tokens = self.class.split_tokens(only)
        raise Error, "--only requires at least one member" if tokens.empty?

        status_tokens, ci_tokens, wave_tokens, plain_tokens = partition_tokens(tokens)

        candidates = if plain_tokens.empty? && wave_tokens.empty?
          selected
        else
          target_names = plain_tokens.map { |selector| selector.split("@", 2).first } + wave_member_names(wave_tokens)
          selected.select { |candidate| target_names.include?(candidate.name) }
        end

        candidates = select_release_state_status(candidates, status_tokens) unless status_tokens.empty?
        candidates = select_ci_status(candidates, ci_tokens) if include_ci && !ci_tokens.empty?
        candidates
      end

      def select_exclude(selected, exclude, include_ci: true)
        tokens = self.class.split_tokens(exclude)
        raise Error, "--exclude requires at least one member" if tokens.empty?

        status_tokens, ci_tokens, wave_tokens, plain_tokens = partition_tokens(tokens)

        excluded_names = plain_tokens.map { |selector| selector.split("@", 2).first } + wave_member_names(wave_tokens)
        candidates = excluded_names.empty? ? selected : selected.reject { |candidate| excluded_names.include?(candidate.name) }
        candidates = reject_release_state_status(candidates, status_tokens) unless status_tokens.empty?
        candidates = reject_ci_status(candidates, ci_tokens) if include_ci && !ci_tokens.empty?
        candidates
      end

      def partition_tokens(tokens)
        member_name_set = members.map(&:name)
        status_tokens, remaining = tokens.partition { |token| self.class.status_token?(token) }
        ci_tokens, remaining = remaining.partition { |token| self.class.ci_token?(token) }

        unknown_ci = remaining.select { |token| token.downcase.start_with?(CI_TOKEN_PREFIX) }
        unless unknown_ci.empty?
          raise Error, "unknown CI selector(s): #{unknown_ci.join(", ")} (expected ci:pass/ci:p, ci:run/ci:r, ci:fail/ci:f, ci:unpushed/ci:u, ci:error/ci:?, ci:none/ci:-)"
        end

        wave_tokens, plain_tokens = remaining.partition do |token|
          self.class.wave_selector?(token) && !member_name_set.include?(token)
        end

        plain_member_names = plain_tokens.map { |selector| selector.split("@", 2).first }
        unknown = plain_member_names - member_name_set
        raise Error, "unknown member(s): #{unknown.join(", ")}" unless unknown.empty?

        [status_tokens, ci_tokens, wave_tokens, plain_tokens]
      end

      def select_waves(selected, wave_tokens)
        names = wave_member_names(wave_tokens)
        selected.select { |candidate| names.include?(candidate.name) }
      end

      def wave_member_names(wave_tokens)
        return [] if wave_tokens.empty?

        planned = resolved_waves
        unknown = []
        names = wave_tokens.flat_map do |token|
          number = self.class.wave_number(token)
          wave = planned[number - 1]
          if wave
            wave.map(&:name)
          else
            unknown << token
            []
          end
        end
        unless unknown.empty?
          availability = planned.empty? ? "no waves available" : "available: wave1..wave#{planned.length}"
          raise Error, "unknown wave selector(s): #{unknown.join(", ")} (#{availability})"
        end

        names.uniq
      end

      def resolved_waves
        return @waves unless @waves.nil?

        ReleaseWaves.new(members: members).waves
      end

      def select_start_at(selected, start_at)
        index = selected.index { |candidate| candidate.name == start_at }
        raise Error, "unknown member #{start_at.inspect}" unless index

        selected.drop(index)
      end

      # A branch-stack member yields one release-state result per branch, all
      # sharing a member_name. Collapsing them by member_name alone would let
      # whichever branch came last decide selection for every branch, so a
      # member qualifies when *any* of its branches matches the token.
      def select_release_state_status(selected, status_tokens)
        results_by_member = validated_release_state_results_by_member(selected)

        selected.select do |candidate|
          Array(results_by_member[candidate.name]).any? do |result|
            status_tokens.all? { |token| truthy_state?(result.state[STATUS_TOKEN_KEYS.fetch(token)]) }
          end
        end
      end

      def reject_release_state_status(selected, status_tokens)
        results_by_member = validated_release_state_results_by_member(selected)

        selected.reject do |candidate|
          Array(results_by_member[candidate.name]).any? do |result|
            status_tokens.any? { |token| truthy_state?(result.state[STATUS_TOKEN_KEYS.fetch(token)]) }
          end
        end
      end

      def select_ci_status(selected, ci_tokens)
        raise Error, "CI selection tokens require CI snapshot results" if ci_snapshots.nil?

        codes = ci_tokens.map { |token| self.class.ci_code(token) }.uniq
        selected.select { |candidate| codes.include?(ci_code_for(candidate)) }
      end

      def reject_ci_status(selected, ci_tokens)
        raise Error, "CI exclusion tokens require CI snapshot results" if ci_snapshots.nil?

        codes = ci_tokens.map { |token| self.class.ci_code(token) }.uniq
        selected.reject { |candidate| codes.include?(ci_code_for(candidate)) }
      end

      def ci_code_for(candidate)
        snapshot = ci_snapshots[candidate.name]
        return "?" if snapshot.nil?
        return snapshot[:code] || CiMonitor.code_for(snapshot) if snapshot.is_a?(Hash)

        snapshot.to_s
      end

      def validated_release_state_results_by_member(selected)
        results_by_member = release_state_results_by_member
        failed = selected.flat_map { |member| Array(results_by_member[member.name]) }.select { |result| !result.ok? }
        raise Error, "release-state check failed for: #{failed.map(&:member_name).uniq.join(", ")}" unless failed.empty?

        results_by_member
      end

      # Branch-stack members report one result per branch, all sharing a member
      # name, so results are grouped per member instead of collapsed to one.
      def release_state_results_by_member
        raise Error, "--only release-state tokens require release-state results" unless release_state_results

        release_state_results.each_with_object({}) do |result, memo|
          (memo[result.member_name] ||= []) << result
        end
      end

      def truthy_state?(value)
        value == true
      end
    end
  end
end
