# frozen_string_literal: true

require "open3"

module Kettle
  module Family
    class Discovery
      # Dir.chdir changes process-global state. Legacy gemspecs require this
      # evaluation context, so serialize only that boundary; discovery callers
      # may still resolve separate members and worktrees concurrently.
      GEMSPEC_EVALUATION_MUTEX = Mutex.new

      def initialize(config:, release_dependency_member_names: nil)
        @config = config
        @release_dependency_member_names = release_dependency_member_names&.map(&:to_s)
        @warnings = []
      end

      attr_reader :warnings

      def members
        @members ||= build_members
      end

      private

      attr_reader :config, :release_dependency_member_names

      def build_members
        @warnings = []
        configured = configured_members
        discovered = config.discover_members? ? discover_members : []
        by_name = {}

        warn_unlisted_discovered_members(discovered, configured)

        (configured + discovered).each do |member|
          existing = by_name[member.name]
          if existing && !same_directory?(existing.root, member.root)
            raise duplicate_member_error(existing, member)
          end

          by_name[member.name] = member
        end

        by_name.values.sort_by(&:name)
      end

      # Directories that never contain publishable member gemspecs and often hold
      # thousands of scratch/fixture/vendored files.
      PRUNED_DISCOVERY_DIRS = Set.new(%w[
        .git
        benchmarks
        coverage
        node_modules
        pkg
        spec
        test
        tmp
        vendor
      ]).freeze

      def discover_members
        gemspecs = config.discover_member_roots.flat_map { |root| find_gemspecs(root) }.uniq.sort
        gemspecs.reject! { |path| excluded_by_pattern?(path) }
        ignored = git_ignored_paths(gemspecs)
        gemspecs.reject! { |path| ignored.include?(path) } unless ignored.empty?
        gemspecs.map { |path| member_from_gemspec(path) }
      end

      # Marks a kettle-fwd forwarding wrapper. kettle-fwd owns these gems, so
      # they are never family members.
      FWD_CONFIG = "/.kettle/fwd.yml"

      # Below the discovery root, a directory containing a gemspec is a member
      # root: discovery records it and does not descend further, so gems nested
      # inside a member (forwarding wrappers, examples, fixtures) never become
      # members themselves. Children are pushed while scanning and dropped
      # afterwards so the walk allocates no intermediate arrays.
      def find_gemspecs(root)
        return [] unless Dir.exist?(root)

        found = []
        discovery_root = File.expand_path(root)
        stack = [discovery_root]
        until stack.empty?
          dir = stack.pop
          entries = begin
            Dir.children(dir)
          rescue SystemCallError
            next
          end
          found_mark = found.size
          stack_mark = stack.size
          entries.each do |entry|
            path = File.join(dir, entry)
            if entry.end_with?(".gemspec") && File.file?(path)
              found << path
            elsif !entry.start_with?(".") && !PRUNED_DISCOVERY_DIRS.include?(entry) && File.directory?(path) && !File.symlink?(path)
              stack << path
            end
          end
          next if found.size == found_mark

          if entries.include?(".kettle") && File.file?(dir + FWD_CONFIG)
            found.pop while found.size > found_mark
          end
          next if dir == discovery_root

          stack.pop while stack.size > stack_mark
        end
        found.sort
      end

      def configured_members
        configured_root_members + explicit_members
      end

      def configured_root_members
        config.configured_member_roots
          .select { |root| selected_configured_root?(root) }
          .map { |root| member_from_gemspec(primary_gemspec(root)) }
      end

      def explicit_members
        config.explicit_members.filter_map do |entry|
          next unless selected_configured_root?(entry.fetch("root"))

          gemspec_path = if entry["gemspec"]
            File.expand_path(entry["gemspec"], entry.fetch("root"))
          else
            primary_gemspec(entry.fetch("root"))
          end
          member_from_gemspec(gemspec_path)
        end
      end

      def selected_configured_root?(root)
        return true if release_dependency_member_names.nil?

        release_dependency_member_names.include?(File.basename(File.expand_path(root)))
      end

      def duplicate_member_error(first, second)
        Error.new(<<~MESSAGE.strip)
          duplicate family member #{first.name.inspect} found in different directories:
            - #{first.root} (#{first.gemspec_path})
            - #{second.root} (#{second.gemspec_path})
          Each gem name must resolve to one family directory. If one is a scratch
          checkout or worktree, move it outside the discovery roots or exclude it
          with members.exclude. If members.roots lists the complete family, set
          members.discover: false.
        MESSAGE
      end

      def primary_gemspec(root)
        gemspecs = Paths.glob(root, "*.gemspec")
        raise Error, "no gemspec found in #{root}" if gemspecs.empty?
        return gemspecs.first if gemspecs.one?

        raise Error, "multiple gemspecs found in #{root}; configure the member gemspec explicitly"
      end

      def warn_unlisted_discovered_members(discovered, configured)
        return unless config.configured_member_roots? || config.explicit_members.any?

        # Selection limits evaluation, not membership in the configuration.
        roots = configured.map(&:root) + config.configured_member_roots + config.explicit_members.map { |entry| entry.fetch("root") }
        discovered.each do |member|
          next if roots.any? { |root| same_directory?(root, member.root) }

          warnings << {
            "kind" => "unlisted_discovered_member",
            "member" => member.name,
            "root" => member.root,
            "message" => "discovered family member #{member.name} is not listed in members.roots or members.explicit"
          }
        end
      end

      def normalized_path(path)
        Paths.canonical(path).tr("\\", "/")
      end

      def same_directory?(left, right)
        Paths.same?(left, right)
      end

      def member_from_gemspec(path)
        @members_by_gemspec ||= {}
        @members_by_gemspec[File.expand_path(path)] ||= build_member_from_gemspec(path)
      end

      def build_member_from_gemspec(path)
        spec = load_gemspec(path)
        root = File.dirname(path)
        dependencies = spec.runtime_dependencies.map(&:name).sort
        Member.new(
          name: spec.name,
          root: root,
          gemspec_path: path,
          version_file: version_file(root, spec.name),
          version: spec.version.to_s,
          dependencies: dependencies,
          release_dependencies: release_dependencies(
            root: root,
            spec: spec,
            dependencies: dependencies,
            include_gemfile_dependencies: release_dependency_member_names.nil? || release_dependency_member_names.include?(spec.name)
          ),
          required_ruby_version: required_ruby_version(spec),
          licenses: licenses(spec),
          authors: authors(spec)
        )
      end

      def release_dependencies(root:, spec:, dependencies:, include_gemfile_dependencies:)
        (
          dependencies +
          spec.development_dependencies.map(&:name) +
          (include_gemfile_dependencies ? gemfile_dependencies(root) : [])
        ).uniq.sort
      end

      def gemfile_dependencies(root)
        gemfile = File.join(root, "Gemfile")
        return [] unless File.file?(gemfile)

        gemfile_dependency_collector(root: root).dependencies_for(gemfile).sort
      end

      def gemfile_dependency_collector(root:)
        GemfileDependencyCollector.new(root: root)
      end

      def required_ruby_version(spec)
        value = spec.required_ruby_version&.to_s&.strip
        value.empty? ? nil : value
      end

      def licenses(spec)
        values = Array(spec.licenses).compact.map(&:to_s).map(&:strip).reject(&:empty?)
        values = [spec.license.to_s.strip] if values.empty? && spec.respond_to?(:license) && !spec.license.to_s.strip.empty?
        values
      end

      def authors(spec)
        Array(spec.authors).compact.map(&:to_s).map(&:strip).reject(&:empty?)
      end

      def version_file(root, gem_name)
        canonical = File.join(root, "lib", gem_name.tr("-", "_"), "version.rb")
        return canonical if File.file?(canonical)

        candidates = Paths.glob(root, "lib", "**", "version.rb")
        candidates.min
      end

      def load_gemspec(path)
        # Some legacy gemspecs use root-relative Kernel.load calls, and RubyGems
        # evaluates gemspecs relative to the current process directory.
        # Gem::Specification.load caches by path, which is wrong for branch-stack
        # workflows that checkout different contents at the same path.
        spec = GEMSPEC_EVALUATION_MUTEX.synchronize do
          # rubocop:disable ThreadSafety/DirChdir
          Dir.chdir(File.dirname(path)) { eval_gemspec(path) }
          # rubocop:enable ThreadSafety/DirChdir
        end
        raise Error, "could not load gemspec #{path}" unless spec

        spec
      rescue => error
        raise Error, "could not load gemspec #{path}: #{error.message}"
      end

      def eval_gemspec(path)
        return unless File.file?(path)

        code = Gem.open_file(path, "r:UTF-8:-", &:read)
        spec = eval(code, binding, path) # rubocop:disable Security/Eval -- Mirrors RubyGems gemspec loading without its path cache.
        return spec if spec.is_a?(Gem::Specification)

        raise Error, "#{path} is not a Gem::Specification"
      end

      def excluded_gemspec?(path)
        excluded_by_pattern?(path) || ignored_by_git?(path)
      end

      def git_ignored_paths(paths)
        return Set.new if paths.empty? || !Dir.exist?(config.root)

        stdout, _stderr, status = Open3.capture3(
          "git", "check-ignore", "--stdin", "-z",
          stdin_data: "#{paths.join("\0")}\0",
          chdir: config.root
        )
        return Set.new unless status.success?

        stdout.split("\0").to_set
      end

      def ignored_by_git?(path)
        git_ignored_paths([path]).include?(path)
      end

      def excluded_by_pattern?(path)
        config.member_exclude_patterns.any? do |pattern|
          path_matches_pattern?(path, pattern)
        end
      end

      def path_matches_pattern?(path, pattern)
        relative_candidates(path).any? do |relative|
          path_glob_match?(pattern, relative)
        end
      end

      def path_glob_match?(pattern, path)
        pattern_parts = pattern.tr("\\", "/").split("/")
        path_parts = path.tr("\\", "/").split("/")
        if Gem.win_platform?
          pattern_parts.map!(&:downcase)
          path_parts.map!(&:downcase)
        end

        path_glob_parts_match?(pattern_parts, path_parts, {})
      end

      def path_glob_parts_match?(pattern_parts, path_parts, memo)
        key = [pattern_parts.length, path_parts.length]
        return memo[key] if memo.key?(key)
        return memo[key] = path_parts.empty? if pattern_parts.empty?

        pattern_part = pattern_parts.first
        matched = if pattern_part == "**"
          path_glob_parts_match?(pattern_parts.drop(1), path_parts, memo) ||
            (!path_parts.empty? && path_glob_parts_match?(pattern_parts, path_parts.drop(1), memo))
        else
          !path_parts.empty? &&
            File.fnmatch?(pattern_part, path_parts.first, File::FNM_DOTMATCH | File::FNM_EXTGLOB) &&
            path_glob_parts_match?(pattern_parts.drop(1), path_parts.drop(1), memo)
        end
        memo[key] = matched
      end

      def relative_candidates(path)
        ([config.root] + config.member_roots + config.discover_member_roots).uniq.filter_map do |root|
          relative_path(path, root)
        end
      end

      def relative_path(path, root)
        Paths.relative(path, root)
      end

      class GemfileDependencyCollector
        GEM_METHODS = %i[gem].freeze
        EVAL_GEMFILE_METHODS = %i[eval_gemfile].freeze

        def initialize(root:)
          @root = root
          @dependencies = Set.new
          @visited = Set.new
        end

        def dependencies_for(path)
          collect(File.expand_path(path))
          dependencies.to_a
        end

        private

        attr_reader :root, :dependencies, :visited

        def collect(path)
          return unless File.file?(path)
          return if visited.include?(path)

          visited << path
          source = File.read(path)
          parse_result = parse_source(source, path)
          each_node(parse_result.value) do |node|
            collect_call(path, node) if node.is_a?(Prism::CallNode)
          end
        end

        def collect_call(path, node)
          args = node.arguments&.arguments || []
          first_arg = args.first
          dependencies << first_arg.unescaped if GEM_METHODS.include?(node.name) && first_arg.is_a?(Prism::StringNode)
          collect(eval_gemfile_path(path, first_arg)) if EVAL_GEMFILE_METHODS.include?(node.name) && first_arg.is_a?(Prism::StringNode)
        end

        def eval_gemfile_path(path, node)
          gemfile_path = node.unescaped
          return File.expand_path(gemfile_path, root) if gemfile_path.start_with?("/")

          File.expand_path(gemfile_path, File.dirname(path))
        end

        def parse_source(source, path)
          require_prism
          parse_result = Prism.parse(source)
          raise Error, "could not parse Gemfile dependency file #{path}" unless parse_result.success?

          parse_result
        end

        def require_prism
          return if defined?(Prism)

          require "prism"
        rescue LoadError => error
          raise Error, "Gemfile dependency discovery requires Prism; install the prism gem or run on Ruby 3.3+ (#{error.message})"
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
      end
    end
  end
end
