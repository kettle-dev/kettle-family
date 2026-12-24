# frozen_string_literal: true

require "ast/crispr"
require "ast/crispr/yaml/psych"
require "yaml"

module Kettle
  module Family
    # Surgically updates a family's YAML config (`family.yml`) using
    # `ast-crispr-yaml-psych` so comments, ordering, and unrelated sections are
    # preserved.
    #
    # Used by `kettle-family clone` after newly cloned RubyGem repositories land
    # on disk: new gem members are added to `members.roots`, `members.order.hints`
    # (when present), and `release.waves` (when present, slotted by runtime
    # dependency order via `ReleaseWaves`). Excluded repos chosen in
    # `--interactive` mode are appended to `members.exclude`.
    class FamilyConfigUpdater
      YamlSelectors = Ast::Crispr::Yaml::Psych::Selectors

      Result = Struct.new(:changed, :content, :added_roots, :added_excludes)

      def initialize(content:, source_label: "family.yml", **options)
        @content = content.to_s
        @source_label = source_label
      end

      # @param add_roots [Array<String>] newly discovered RubyGem member dir/names
      # @param add_excludes [Array<String>] repo names/patterns to add to members.exclude
      # @param waves [Array<Array<String>>, nil] updated release waves (only written if release.waves already exists)
      # @param order_hints [Array<String>, nil] updated order hints (only written if members.order.hints already exists)
      # @return [Result]
      def update(add_roots: [], add_excludes: [], waves: nil, order_hints: nil, **options)
        updated = @content.dup
        data = YAML.safe_load(updated, aliases: true) || {}
        added_roots = []
        added_excludes = []

        roots_to_add = normalize_list(add_roots) - normalize_list(data.dig("members", "roots"))
        unless roots_to_add.empty?
          merged_roots = normalize_list(data.dig("members", "roots")) + roots_to_add
          updated = upsert_sequence(updated, section: "members", key: "roots", items: merged_roots)
          added_roots = roots_to_add
        end

        excludes_to_add = normalize_list(add_excludes) - normalize_list(data.dig("members", "exclude"))
        unless excludes_to_add.empty?
          merged_excludes = normalize_list(data.dig("members", "exclude")) + excludes_to_add
          updated = upsert_sequence(updated, section: "members", key: "exclude", items: merged_excludes)
          added_excludes = excludes_to_add
        end

        if order_hints && !normalize_list(data.dig("members", "order", "hints")).empty?
          merged_hints = normalize_list(order_hints)
          if merged_hints != normalize_list(data.dig("members", "order", "hints"))
            updated = replace_mapping_entry(
              updated,
              path: %w[members order hints],
              replacement: format_sequence("hints", merged_hints, indent: 4)
            )
          end
        end

        if waves && !Array(data.dig("release", "waves")).empty?
          formatted_waves = waves.map { |wave| Array(wave).map(&:to_s) }.reject(&:empty?)
          existing_waves = Array(data.dig("release", "waves")).map { |wave| Array(wave).map(&:to_s) }
          if formatted_waves != existing_waves
            updated = replace_mapping_entry(
              updated,
              path: %w[release waves],
              replacement: format_waves(formatted_waves, indent: 2)
            )
          end
        end

        Result.new(
          changed: updated != @content,
          content: updated,
          added_roots: added_roots,
          added_excludes: added_excludes
        )
      end

      # Evaluates newly cloned RubyGem repos against the family's dependency
      # graph and updates `config_path` in place using `ast-crispr-yaml-psych`.
      #
      # @param config_path [String] path to `.github/.kettle/family.yml` or `.kettle/family.yml`
      # @param family_root [String] path to the family root directory
      # @param cloned_gem_names [Array<String>] repo directory names containing a `*.gemspec`
      # @param excluded_names [Array<String>] repo names to add to `members.exclude`
      # @return [Result]
      def self.evaluate_and_update(config_path:, family_root:, cloned_gem_names: [], excluded_names: [], **options)
        original = File.read(config_path)
        data = YAML.safe_load(original, aliases: true) || {}
        existing_roots = Array(data.dig("members", "roots")).map(&:to_s)
        new_roots = Array(cloned_gem_names).map(&:to_s).uniq - existing_roots

        waves = nil
        order_hints = nil

        unless new_roots.empty?
          # First pass: compute updated roots in memory so Discovery loads the
          # newly cloned gemspecs and ReleaseWaves / Orderer can place them.
          staged = new(content: original, source_label: config_path).update(add_roots: new_roots)
          File.write(config_path, staged.content)
          begin
            config = Config.load(root: family_root, path: config_path)
            members = Discovery.new(config: config).members
            ordered = Orderer.new(members: members, mode: config.order_mode, hints: config.order_hints).ordered
            order_hints = ordered.map(&:name)
            unless config.release_waves.empty?
              planned_waves = ReleaseWaves.new(
                members: ordered,
                configured_waves: config.release_waves,
                strict_cycles: false
              ).waves
              waves = planned_waves.map { |wave| wave.map(&:name) }
            end
          ensure
            File.write(config_path, original)
          end
        end

        result = new(content: original, source_label: config_path).update(
          add_roots: new_roots,
          add_excludes: excluded_names,
          waves: waves,
          order_hints: order_hints
        )
        File.write(config_path, result.content) if result.changed
        result
      end

      private

      def normalize_list(values)
        Array(values).map(&:to_s).reject(&:empty?).uniq
      end

      def upsert_sequence(content, section:, key:, items:)
        context = Ast::Crispr::Yaml::Psych.document_context(content: content, source_label: @source_label)
        owners = context.structural_owners(owner_scope: :mapping_entries)

        if owners.any? { |owner| owner.path == [section, key] }
          return replace_mapping_entry(
            content,
            path: [section, key],
            replacement: format_sequence(key, items, indent: 2)
          )
        end

        section_owner = owners.find { |owner| owner.path == [section] }
        if section_owner
          children = owners.select { |owner| owner.path.length == 2 && owner.path.first == section }
          if children.empty?
            return replace_mapping_entry(
              content,
              path: [section],
              replacement: "#{section}:\n#{format_sequence(key, items, indent: 2)}"
            )
          end

          last_child = children.last
          result = Ast::Crispr::Insert.result(
            content: content,
            text: format_sequence(key, items, indent: 2),
            destination: YamlSelectors.mapping_entry(path: last_child.path),
            source_label: @source_label
          )
          return fail_or(result)
        end

        block = "\n#{section}:\n#{format_sequence(key, items, indent: 2)}"
        result = Ast::Crispr::Insert.result(
          content: content,
          text: block,
          destination: nil,
          if_missing: :append,
          source_label: @source_label
        )
        fail_or(result)
      end

      def replace_mapping_entry(content, path:, replacement:)
        result = Ast::Crispr::Replace.result(
          content: content,
          target: YamlSelectors.mapping_entry(path: path),
          replacement: replacement,
          source_label: @source_label
        )
        fail_or(result)
      end

      def format_sequence(key, items, indent:)
        pad = " " * indent
        item_pad = " " * (indent + 2)
        lines = ["#{pad}#{key}:"]
        items.each { |item| lines << "#{item_pad}- #{format_scalar(item)}" }
        "#{lines.join("\n")}\n"
      end

      def format_waves(waves, indent:)
        pad = " " * indent
        item_pad = " " * (indent + 2)
        lines = ["#{pad}waves:"]
        waves.each do |wave|
          lines << "#{item_pad}- [#{wave.map { |name| format_scalar(name) }.join(", ")}]"
        end
        "#{lines.join("\n")}\n"
      end

      def format_scalar(value)
        str = value.to_s
        return str.inspect if str.match?(/[*?\[\]{},#&!|>'":%@`]|^\s|\s$/)

        str
      end

      def fail_or(result)
        raise Error, result.error.to_s unless result.success?

        result.updated_content
      end
    end
  end
end
