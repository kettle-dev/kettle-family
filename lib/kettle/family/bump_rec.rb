# frozen_string_literal: true

require "open3"
require "prism"
require "rubygems"
require "tmpdir"

module Kettle
  module Family
    # Recommends the version bump a member needs, from what changed since its
    # last release: its public API, its gemspec, and its changelog.
    #
    # The recommendation is a floor. Changed code can show that a release is
    # at least minor or at least major. It cannot show that a changed method
    # body is only a fix.
    class BumpRec
      LEVELS = %w[none patch minor major].freeze
      DEFAULT_STRATEGY = "semver"

      # Strict SemVer 2.0.0. A change that is not shown to be compatible is
      # major. Rows the specification is silent on (the gemspec ones) take
      # the reading that a consumer on the old floor is broken.
      SEMVER = {
        "removed" => "major",
        "visibility_restricted" => "major",
        "signature_narrowed" => "major",
        "signature_changed" => "major",
        "default_changed" => "major",
        "value_changed" => "major",
        "ancestor_removed" => "major",
        "file_removed" => "major",
        "ruby_floor_raised" => "major",
        "dependency_floor_raised" => "major",
        "changelog_removed" => "major",
        "added" => "minor",
        "visibility_loosened" => "minor",
        "signature_widened" => "minor",
        "deprecated" => "minor",
        "ancestor_added" => "minor",
        "file_added" => "minor",
        "ruby_floor_lowered" => "minor",
        "dependency_added" => "minor",
        "dependency_removed" => "minor",
        "changelog_added" => "minor",
        "changelog_changed" => "minor",
        "changelog_deprecated" => "minor",
        "body_changed" => "patch",
        "load_time_changed" => "patch",
        "dynamic_definition_changed" => "patch",
        "dependency_floor_lowered" => "patch",
        "changelog_fixed" => "patch",
        "changelog_security" => "patch"
      }.freeze

      # What each built-in strategy says. `levels` maps a fact kind to a
      # level; `initial` remaps levels while the version is below 1.0.0,
      # where SemVer sets no rules.
      STRATEGIES = {
        "semver" => {levels: SEMVER, initial: {"major" => "minor"}},
        "semver-pragmatic" => {
          levels: SEMVER.merge(
            "signature_changed" => "minor",
            "default_changed" => "minor",
            "value_changed" => "minor",
            "ruby_floor_raised" => "minor",
            "dependency_floor_raised" => "minor"
          ),
          initial: {"major" => "minor"}
        },
        "zerover" => {levels: SEMVER, initial: {"major" => "minor", "minor" => "patch"}}
      }.freeze

      CHANGELOG_SECTIONS = %w[added changed deprecated removed fixed security].freeze
      DEPENDENCY_METHODS = %i[add_dependency add_runtime_dependency].freeze
      # Facts listed under one level before the rest are counted.
      SHOWN = 8

      Fact = Struct.new(:kind, :subject, :where, :detail, :level) do
        def to_h
          {"kind" => kind, "subject" => subject, "where" => where, "detail" => detail, "level" => level}
        end
      end

      class << self
        # @param name [String, nil] a built-in strategy
        # @param overrides [Hash] fact kind => level, replacing single rows
        # @return [Hash] `:name`, `:levels` and `:initial`
        def strategy(name, overrides = {}, **_options)
          name = (name || DEFAULT_STRATEGY).to_s
          base = STRATEGIES.fetch(name) do
            raise Error, "unknown bump strategy #{name.inspect}; known: #{STRATEGIES.keys.join(", ")}"
          end
          levels = base.fetch(:levels).merge(overrides.to_h.transform_keys(&:to_s).transform_values(&:to_s))
          levels.each do |kind, level|
            raise Error, "bump strategy level for #{kind} must be one of: #{LEVELS.join(", ")}" unless LEVELS.include?(level)
          end
          {name: name, levels: levels, initial: base.fetch(:initial)}
        end

        # The highest level among the facts, each fact given its level.
        #
        # @return [Array(String, Array<Fact>)]
        def recommend(facts, strategy:, version:, **_options)
          initial = Gem::Version.new(version.to_s).segments.first.to_i.zero?
          leveled = facts.map do |fact|
            level = strategy.fetch(:levels).fetch(fact.kind, "patch")
            level = strategy.fetch(:initial).fetch(level, level) if initial
            fact.dup.tap { |copy| copy.level = level }
          end
          [leveled.map(&:level).max_by { |level| LEVELS.index(level) } || "none", leveled]
        end

        # The lowest version a requirement list admits, or nil.
        def floor(requirements, **_options)
          Gem::Requirement.new(*Array(requirements)).requirements.filter_map do |operator, version|
            version if %w[>= ~> = >].include?(operator)
          end.max
        rescue ArgumentError
          nil
        end

        # What a gemspec says about the Ruby floor and runtime dependencies.
        #
        # @return [Hash] `:ruby` (requirements) and `:dependencies` (name => requirements)
        def gemspec_requirements(source, **_options)
          found = {ruby: nil, dependencies: {}}
          queue = [Prism.parse(source.to_s).value]
          until queue.empty?
            node = queue.shift
            queue.concat(node.compact_child_nodes)
            next unless node.is_a?(Prism::CallNode)

            strings = (node.arguments&.arguments || []).flat_map do |argument|
              argument.is_a?(Prism::ArrayNode) ? argument.elements : [argument]
            end
            next unless strings.any? && strings.all?(Prism::StringNode)

            values = strings.map(&:unescaped)
            if node.name == :required_ruby_version=
              found[:ruby] = values
            elsif DEPENDENCY_METHODS.include?(node.name)
              found[:dependencies][values.first] = values.drop(1)
            end
          end
          found
        end

        # Facts from two versions of a gemspec.
        def gemspec_facts(before, after, **_options)
          was = gemspec_requirements(before)
          now = gemspec_requirements(after)
          facts = floor_facts("ruby", "Ruby", was[:ruby], now[:ruby])
          (was[:dependencies].keys | now[:dependencies].keys).sort.each do |name|
            if !now[:dependencies].key?(name)
              facts << Fact.new(kind: "dependency_removed", subject: name, where: "gemspec")
            elsif !was[:dependencies].key?(name)
              facts << Fact.new(kind: "dependency_added", subject: name, where: "gemspec", detail: now[:dependencies][name].join(", "))
            else
              facts.concat(floor_facts("dependency", name, was[:dependencies][name], now[:dependencies][name]))
            end
          end
          facts
        end

        def floor_facts(prefix, subject, was, now)
          before = floor(was)
          after = floor(now)
          return [] if before == after || after.nil?

          raised = before.nil? || after > before
          [Fact.new(
            kind: "#{prefix}_floor_#{raised ? "raised" : "lowered"}", subject: subject, where: "gemspec",
            detail: "#{before || "none"} -> #{after}"
          )]
        end

        # One fact for each section of `## [Unreleased]` that has an entry.
        def changelog_facts(source, **_options)
          section = nil
          inside = false
          found = []
          source.to_s.each_line do |line|
            if line.start_with?("## ")
              inside = line.match?(/\A## \[?Unreleased\]?/i)
              section = nil
            elsif inside && line.start_with?("### ")
              section = line.delete_prefix("### ").strip.downcase
            elsif inside && section && line.match?(/\A\s*[-*] \S/)
              found << section
            end
          end
          (found.uniq & CHANGELOG_SECTIONS).map do |name|
            Fact.new(kind: "changelog_#{name}", subject: "Unreleased", where: "CHANGELOG.md", detail: "#{found.count(name)} entr#{(found.count(name) == 1) ? "y" : "ies"}")
          end
        end
      end

      # @param member [Member]
      # @param config [Config]
      # @param strategy [String, nil] overrides the configured strategy
      # @param analyzer [#call, nil] given the released and the current `lib`
      #   and the internal namespaces, returns the public API changes; the
      #   impact analyzer of ast-merge when nil
      def initialize(member:, config:, strategy: nil, analyzer: nil, **_options)
        @member = member
        @config = config
        @analyzer = analyzer || method(:analyze_api)
        settings = config.bump_rec_settings(member)
        @strategy = self.class.strategy(strategy || settings["strategy"], settings["levels"] || {})
        @internal = Array(settings["internal"]).map(&:to_s)
      end

      # @return [CommandResult]
      def result
        tag = release_tag
        return outcome("no release tag found for #{member.name}; nothing to compare with", reason: "no release tag") unless tag

        facts = Dir.mktmpdir("kettle-family-bump-rec") do |dir|
          extract(tag, dir)
          api_facts(File.join(dir, "lib"), File.join(member.root, "lib")) +
            self.class.gemspec_facts(read(File.join(dir, File.basename(member.gemspec_path))), read(member.gemspec_path))
        end
        facts.concat(self.class.changelog_facts(read(config.changelog_full_path(member))))
        level, leveled = self.class.recommend(facts, strategy: strategy, version: member.version)
        outcome(text(tag, level, leveled, notes), diagnostics: data(tag, level, leveled, notes))
      rescue Error => error
        outcome("", status: 1, stderr: error.message, reason: "bump rec failed")
      end

      private

      attr_reader :member, :config, :strategy, :internal

      def outcome(stdout, status: 0, stderr: "", reason: nil, diagnostics: nil)
        CommandResult.new(
          member_name: member.name, phase: "bump-rec", command: ["internal", "bump-rec", strategy.fetch(:name)],
          workdir: member.root, status: status, success: status.zero?, stdout: stdout, stderr: stderr,
          elapsed_seconds: 0.0, skipped: false, reason: reason, diagnostics: diagnostics
        )
      end

      def read(path)
        File.file?(path.to_s) ? File.read(path) : ""
      end

      # The newest release tag at or below the member's version.
      def release_tag
        prefix = config.release_tag_prefix_for(member)
        stdout, stderr, status = Open3.capture3("git", "tag", "--list", "#{prefix}*", chdir: member.root)
        raise Error, "could not list release tags for #{member.name}: #{stderr}" unless status.success?

        ceiling = Gem::Version.new(member.version.to_s)
        stdout.lines.map(&:strip).filter_map do |tag|
          text = tag.delete_prefix(prefix)
          next unless Gem::Version.correct?(text)

          version = Gem::Version.new(text)
          [version, tag] if version <= ceiling && !version.prerelease?
        end.max&.last
      end

      # Put the released `lib` and gemspec under `dir`.
      def extract(tag, dir)
        paths = ["lib", File.basename(member.gemspec_path)]
        listed, = Open3.capture3("git", "ls-tree", "--name-only", tag, *paths, chdir: member.root)
        present = listed.lines.map(&:strip).reject(&:empty?)
        raise Error, "#{tag} of #{member.name} has no lib directory" unless present.include?("lib")

        archive, stderr, status = Open3.capture3("git", "archive", "--format=tar", tag, *present, chdir: member.root, binmode: true)
        raise Error, "could not read #{tag} of #{member.name}: #{stderr}" unless status.success?

        _out, stderr, status = Open3.capture3("tar", "-x", "-C", dir, stdin_data: archive, binmode: true)
        raise Error, "could not unpack #{tag} of #{member.name}: #{stderr}" unless status.success?
      end

      def analyze_api(before, after, namespaces)
        analyzer = impact_analyzer
        return [] unless analyzer

        report = analyzer.api(before: source_facts(before), after: source_facts(after), internal: namespaces)
        raise Error, "could not parse #{member.name}: #{report.parse_errors.first}" if report.parse_errors.any?

        report.facts
      end

      def api_facts(before, after)
        @analyzer.call(before, after, internal).filter_map do |fact|
          # The version constant changes with every release.
          next if fact.kind == "value_changed" && fact.symbol.end_with?("::VERSION")

          sides = [fact.before, fact.after].map { |side| side.to_s.empty? ? nil : side }
          moved = sides.any? ? sides.map { |side| side || "-" }.join(" -> ") : nil
          Fact.new(kind: fact.kind, subject: fact.symbol, where: [fact.file, fact.line].compact.join(":"), detail: moved || fact.detail)
        end
      end

      # The impact analyzer gates on the installed ast-merge: Impact.api
      # ships after 8.0.6. The gem's version query comes from version_gem
      # (the "ast-merge" entry extends its Version module with
      # VersionGem::Basic, so Ast::Merge::Version.to_s is the version).
      # Unavailable is not an error — bump rec then works from gemspec and
      # changelog facts alone, and says so in the result notes.
      def impact_analyzer
        require "ast-merge"
        require "prism/merge"
        return Ast::Merge::Impact if defined?(Ast::Merge::Impact) && Ast::Merge::Impact.respond_to?(:api)

        @api_unavailable = "public API analysis skipped: Ast::Merge::Impact.api is not available in ast-merge #{Ast::Merge::Version}; upgrade ast-merge for API facts"
        nil
      rescue LoadError => error
        @api_unavailable = "public API analysis skipped: ast-merge/prism-merge could not be loaded: #{error.message}"
        nil
      end

      def notes
        [@api_unavailable].compact
      end

      def source_facts(root)
        Dir.glob("**/*.rb", base: root).sort.map do |path|
          Prism::Merge::ImpactExtractor.extract(File.read(File.join(root, path)), file: File.join("lib", path))
        end
      end

      def next_version(level)
        return member.version.to_s if level == "none"

        Kettle::Dev::VersionBump.resolve_target_version(level, member.version)
      end

      def text(tag, level, facts, notes = [])
        lines = ["recommend: #{level} (#{member.version} -> #{next_version(level)}), strategy #{strategy.fetch(:name)}, since #{tag}"]
        LEVELS.reverse_each do |name|
          group = facts.select { |fact| fact.level == name }
          next if group.empty?

          lines << "  #{name}: #{group.size} fact(s)"
          group.first(SHOWN).each do |fact|
            lines << "    #{fact.kind} #{fact.subject}#{" (#{fact.where})" unless fact.where.to_s.empty?}#{"  #{fact.detail}" if fact.detail}"
          end
          lines << "    and #{group.size - SHOWN} more" if group.size > SHOWN
        end
        lines << "  nothing changed since #{tag}" if facts.empty?
        lines << "  this is a floor: changed code can call for more, a changed body may be a break" unless %w[none major].include?(level)
        notes.each { |note| lines << "  note: #{note}" }
        lines.join("\n")
      end

      def data(tag, level, facts, notes = [])
        target = next_version(level).to_s
        [{
          "type" => "bump_recommendation", "member" => member.name,
          "message" => "#{member.name}: #{level} (#{member.version} -> #{target})",
          "level" => level, "current_version" => member.version.to_s, "next_version" => target,
          "strategy" => strategy.fetch(:name), "since" => tag, "facts" => facts.map(&:to_h), "notes" => notes
        }]
      end
    end
  end
end
