# frozen_string_literal: true

module Kettle
  module Family
    class ReleaseWaves
      def initialize(members:, configured_waves: [], strict_cycles: false)
        @members = members
        @configured_waves = configured_waves
        @strict_cycles = strict_cycles
      end

      def waves
        configured = configured_waves_for_selected_members
        configured_names = configured.flatten.map(&:name)
        remaining_members = members.reject { |member| configured_names.include?(member.name) }
        planned = if configured.empty?
          inferred_waves(remaining_members)
        else
          slot_unconfigured_members(configured, remaining_members)
        end

        validate_configured_dependency_order!(planned) unless configured.empty?

        planned
      end

      private

      attr_reader :members, :configured_waves, :strict_cycles

      def configured_waves_for_selected_members
        duplicates = configured_waves.flatten.group_by(&:itself).select { |_name, names| names.length > 1 }.keys
        raise Error, "release waves contain duplicate member(s): #{duplicates.join(", ")}" unless duplicates.empty?

        selected_names = members.map(&:name)
        selected_members = members.to_h { |member| [member.name, member] }
        # Configured waves commonly name the complete family while --only selects
        # a subset. Ignore entries outside the current selection.
        return [] if configured_waves.empty?

        configured_waves.filter_map do |wave|
          names = wave & selected_names
          names.map { |name| selected_members.fetch(name) } unless names.empty?
        end
      end

      # Members missing from the configured waves join the EARLIEST existing
      # wave that follows all of their selected RUNTIME dependencies, so they
      # run alongside peers instead of as a wave of their own after everything
      # else. A new trailing wave is created only when no existing wave is
      # late enough.
      #
      # Release-only edges (for example a Gemfile templating dependency on a
      # late-wave member) do not push a member later: configured waves already
      # treat them as soft, which is how they break cycles. They only order a
      # member after another UNCONFIGURED member that this method has placed,
      # or after a configured member it is in a release-only cycle with (the
      # configured order is what breaks that cycle).
      def slot_unconfigured_members(configured, remaining_members)
        planned = configured.map(&:dup)
        wave_of = {}
        planned.each_with_index { |wave, index| wave.each { |member| wave_of[member.name] = index } }
        selected = members.to_h { |member| [member.name, member] }
        placed = []

        # Dependency order among the unconfigured members themselves.
        inferred_waves(remaining_members).flatten.each do |member|
          # Runtime AND gemspec dependencies are hard: dependency-floor and
          # lockfile refresh waits for every selected gemspec dependency to be
          # released, so a member must not run before any of them.
          hard = (Array(member.dependencies).map(&:to_s) + gemspec_dependency_names(member)).uniq.filter_map do |name|
            wave_of[name] if selected.key?(name)
          end
          peers = release_dependency_names(member).filter_map do |name|
            dependency = selected[name]
            next unless dependency && wave_of.key?(name)
            next unless placed.include?(name) || release_only_cycle?(member, dependency)

            wave_of[name]
          end
          target = ((hard + peers).max || -1) + 1
          planned << [] if target >= planned.length
          planned[target] << member
          wave_of[member.name] = target
          placed << member.name
        end
        planned
      end

      # +dependency+ also release-depends on +member+, and NOT through a runtime
      # edge (a reverse runtime edge makes +member+ come first, never after).
      def release_only_cycle?(member, dependency)
        release_dependency_names(dependency).include?(member.name) &&
          !Array(dependency.dependencies).map(&:to_s).include?(member.name)
      end

      def gemspec_dependency_names(member)
        require_relative "dependency_floor"

        DependencyFloor.gemspec_dependency_names(member)
      rescue Error
        []
      end

      def inferred_waves(candidate_members)
        return [] if candidate_members.empty?

        by_name = candidate_members.to_h { |member| [member.name, member] }
        pending = by_name.keys
        completed = []
        [].tap do |planned_waves|
          until pending.empty?
            hard_ready = pending.select do |name|
              selected_hard_dependencies_for(by_name.fetch(name), by_name).all? { |dependency| completed.include?(dependency) }
            end
            raise Error, "cyclic release dependency order: #{pending.join(", ")}" if hard_ready.empty?

            wave_names = hard_ready.select do |name|
              selected_dependencies_for(by_name.fetch(name), by_name).all? { |dependency| completed.include?(dependency) }
            end
            if wave_names.empty? && strict_cycles
              raise Error,
                "cyclic release dependency order: #{pending.join(", ")}; configure release.waves to break the cycle"
            end
            wave_names = [hard_ready.first] if wave_names.empty?

            planned_waves << wave_names.map { |name| by_name.fetch(name) }
            completed.concat(wave_names)
            pending -= wave_names
          end
        end
      end

      def selected_hard_dependencies_for(member, by_name)
        Array(member.dependencies).map(&:to_s).select { |dependency| by_name.key?(dependency) }
      end

      def selected_dependencies_for(member, by_name)
        release_dependency_names(member).select { |dependency| by_name.key?(dependency) }
      end

      def validate_configured_dependency_order!(planned_waves)
        wave_indexes = planned_waves.each_with_index.flat_map do |wave, index|
          wave.map { |member| [member.name, index] }
        end.to_h

        members.each do |member|
          member_wave = wave_indexes.fetch(member.name)
          Array(member.dependencies).map(&:to_s).filter_map do |dependency|
            dependency_wave = wave_indexes[dependency]
            next unless dependency_wave
            next if dependency_wave < member_wave

            [member.name, dependency, member_wave + 1, dependency_wave + 1]
          end.each do |dependent, dependency, dependent_wave, dependency_wave|
            raise Error,
              "configured release waves violate runtime dependency order: #{dependent} (wave #{dependent_wave}) " \
                "requires #{dependency} (wave #{dependency_wave}); move #{dependency} to an earlier wave"
          end
        end
      end

      def release_dependency_names(member)
        Array(member.release_dependencies || member.dependencies).map(&:to_s)
      end
    end
  end
end
