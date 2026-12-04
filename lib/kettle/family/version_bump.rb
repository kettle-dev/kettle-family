# frozen_string_literal: true

require "kettle/dev"
require "ast/crispr/ruby/prism"

module Kettle
  module Family
    class VersionBump
      DEPENDENCY_METHODS = %i[add_dependency add_runtime_dependency add_development_dependency].freeze

      def initialize(members:, target_version:, from_version: nil, mode: :dry_run, phase: "bump-version", dependency_target_versions: nil, shared_target_version: nil, shared_member_names: nil)
        @members = members
        @target_version = target_version.to_s
        @explicit_target_version = validate_version(target_version) unless Kettle::Dev::VersionBump::BUMP_TYPES.include?(@target_version)
        @from_version = validate_version(from_version) if from_version
        @mode = mode
        @phase = phase
        @shared_target_version = shared_target_version && validate_version(shared_target_version)
        @shared_member_names = shared_member_names&.map(&:to_s)
        @member_names = members.map(&:name)
        @member_target_versions = members.each_with_object({}) do |member, memo|
          memo[member.name] = resolve_target_version(member)
        end
        @dependency_target_versions = dependency_target_versions || member_target_versions
        @dependency_member_names = @dependency_target_versions.keys
      end

      def results
        members.map { |member| result_for(member) }
      end

      def target_versions
        member_target_versions.dup
      end

      private

      attr_reader :members, :target_version, :explicit_target_version, :from_version, :mode, :phase, :member_target_versions, :dependency_target_versions, :dependency_member_names, :shared_target_version, :shared_member_names

      def validate_version(version)
        with_dev_errors { Kettle::Dev::VersionBump.validate_version(version) }
      end

      def result_for(member)
        raise Error, "#{member.name} is #{member.version}, not --from #{from_version}" if from_version && member.version != from_version

        member_target_version = target_version_for(member)
        edits = collect_edits(member, member_target_version)
        write_edits(edits) if mode == :execute
        CommandResult.new(
          member_name: member.name,
          phase: phase,
          command: ["internal", phase, member_target_version],
          workdir: member.root,
          status: check_failed?(edits) ? 1 : 0,
          success: !check_failed?(edits),
          stdout: edit_summary(member: member, target_version: member_target_version, edits: edits),
          stderr: "",
          elapsed_seconds: 0.0,
          skipped: mode == :dry_run,
          reason: result_reason(edits)
        )
      end

      def check_failed?(edits)
        mode == :check && edits.any?
      end

      def result_reason(edits)
        return nil if edits.empty?
        return "version changes required" if mode == :check
        return "dry-run; pass --execute to write" if mode == :dry_run

        nil
      end

      def collect_edits(member, member_target_version)
        begin
          version_edits = with_dev_errors do
            Kettle::Dev::VersionBump.new(
              root: member.root,
              current_version: member.version,
              target_version: member_target_version
            ).edits
          end
        rescue Error => error
          bump = Kettle::Dev::VersionBump.new(root: member.root, current_version: member.version, target_version: member_target_version)
          computed_version_edits = prism_computed_version_edits(member, member_target_version)
          raise error if computed_version_edits.empty?

          version_edits = computed_version_edits + bump.send(:gemspec_version_edits)
        end
        version_edits = version_edits.map do |edit|
          if same_file?(edit.fetch(:path), member.gemspec_path)
            edit.merge(path: member.gemspec_path)
          else
            edit
          end
        end
        version_edits + gemspec_dependency_edits(member)
      end

      def prism_computed_version_edits(member, target_version)
        version = Gem::Version.new(target_version)
        replacements = {major: version.segments[0] || 0, minor: version.segments[1] || 0, patch: version.segments[2] || 0}
        Kettle::Dev::Versioning.version_file_candidates(member.root).flat_map do |path|
          source = File.read(path)
          analysis = Ast::Crispr::Ruby::Prism.document_context(content: source, source_label: path).ast
          root = analysis.parse_result.value
          nodes = Kettle::Dev::VersionBump.each_node(root).to_a
          version_constant = nodes.find do |node|
            node.is_a?(Prism::ConstantWriteNode) && node.name == :VERSION && node.value.is_a?(Prism::CallNode) && node.value.name == :to_s
          end
          next [] unless version_constant

          replacements.filter_map do |method_name, replacement_value|
            method = nodes.find { |node| node.is_a?(Prism::DefNode) && node.name == method_name }
            literal = method&.body&.body&.last
            next unless literal.is_a?(Prism::IntegerNode) || literal.is_a?(Prism::StringNode)

            next if literal.is_a?(Prism::IntegerNode) && literal.value == replacement_value
            next if literal.is_a?(Prism::StringNode) && literal.unescaped == replacement_value.to_s

            replacement = literal.is_a?(Prism::StringNode) ? Kettle::Dev::VersionBump.quote_like(literal.location.slice, replacement_value.to_s) : replacement_value.to_s
            Kettle::Dev::VersionBump.file_edit(path, source, literal.location.start_offset, literal.location.end_offset, replacement)
          end
        end
      end

      def same_file?(left, right)
        right && File.identical?(left, right)
      rescue SystemCallError
        false
      end

      def gemspec_dependency_edits(member)
        source = File.read(member.gemspec_path)
        parse_result = with_dev_errors { Kettle::Dev::VersionBump.parse_source(source, member.gemspec_path) }

        Kettle::Dev::VersionBump.each_node(parse_result.value).filter_map do |node|
          dependency_edit_for(member, source, node)
        end
      end

      def dependency_edit_for(member, source, node)
        return unless node.is_a?(Prism::CallNode) && DEPENDENCY_METHODS.include?(node.name)

        args = node.arguments&.arguments || []
        name_node, requirement_node = args
        return unless name_node.is_a?(Prism::StringNode) && dependency_member_names.include?(name_node.unescaped)
        return unless requirement_node
        dependency_target_version = dependency_target_versions[name_node.unescaped]
        return unless dependency_target_version

        if same_version_dependency_requirement?(node, requirement_node)
          return if dependency_target_version == target_version_for(member)

          raise Error, "dynamic family dependency #{name_node.unescaped.inspect} in #{member.gemspec_path} uses #{call_receiver_name(node)}.version, but target version is #{dependency_target_version}"
        end
        raise Error, "unsupported dynamic family dependency #{name_node.unescaped.inspect} in #{member.gemspec_path}" unless requirement_node.is_a?(Prism::StringNode)

        current = requirement_node.unescaped
        exact_prefix = "= "
        if current.start_with?(exact_prefix)
          return if current == "#{exact_prefix}#{dependency_target_version}"

          replacement = Kettle::Dev::VersionBump.quote_like(requirement_node.location.slice, "#{exact_prefix}#{dependency_target_version}")
          return Kettle::Dev::VersionBump.file_edit(member.gemspec_path, source, requirement_node.location.start_offset, requirement_node.location.end_offset, replacement)
        end

        pessimistic_dependency_edit(member, source, args[1..], dependency_target_version)
      end

      def pessimistic_dependency_edit(member, source, requirement_nodes, dependency_target_version)
        return unless requirement_nodes.all?(Prism::StringNode)

        requirements = requirement_nodes.map(&:unescaped)
        return unless requirements.first.start_with?("~> ")

        target = Gem::Version.new(dependency_target_version)
        return if Gem::Requirement.new(requirements).satisfied_by?(target)

        major, minor = target.segments
        new_requirement = "~> #{major}.#{minor || 0}"
        replacement = Kettle::Dev::VersionBump.quote_like(requirement_nodes.first.location.slice, new_requirement)
        Kettle::Dev::VersionBump.file_edit(
          member.gemspec_path,
          source,
          requirement_nodes.first.location.start_offset,
          requirement_nodes.last.location.end_offset,
          replacement
        )
      end

      def same_version_dependency_requirement?(dependency_call_node, requirement_node)
        return false unless requirement_node.is_a?(Prism::InterpolatedStringNode)

        literal_prefix, embedded_version = requirement_node.parts
        return false unless literal_prefix.is_a?(Prism::StringNode) && literal_prefix.unescaped == "= "
        return false unless embedded_version.is_a?(Prism::EmbeddedStatementsNode)

        statements = embedded_version.statements&.body || []
        return false unless statements.length == 1

        version_call = statements.first
        version_call.is_a?(Prism::CallNode) &&
          version_call.name == :version &&
          call_receiver_name(version_call) == call_receiver_name(dependency_call_node)
      end

      def call_receiver_name(node)
        receiver = node.receiver
        return unless receiver
        return receiver.name.to_s if receiver.respond_to?(:name)

        receiver.location.slice
      end

      def target_version_for(member)
        member_target_versions.fetch(member.name)
      end

      def resolve_target_version(member)
        return explicit_target_version unless Kettle::Dev::VersionBump::BUMP_TYPES.include?(target_version)
        return shared_target_version if shared_target_version && shared_target_applies_to?(member)

        with_dev_errors { Kettle::Dev::VersionBump.resolve_target_version(target_version, member.version) }
      end

      def shared_target_applies_to?(member)
        shared_member_names.nil? || shared_member_names.include?(member.name)
      end

      def write_edits(edits)
        Kettle::Dev::VersionBump.write_edits(edits)
      end

      def edit_summary(member:, target_version:, edits:)
        lines = ["#{member.version} -> #{target_version}"]
        return [*lines, "no version changes needed"].join("\n") if edits.empty?

        verb = (mode == :execute) ? "updated" : "would update"
        lines.concat(edits.map { |edit| "#{verb} #{edit.fetch(:path)}" }.uniq)
        lines.join("\n")
      end

      def with_dev_errors
        yield
      rescue Kettle::Dev::Error => error
        raise Error, error.message
      end
    end
  end
end
