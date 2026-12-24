# frozen_string_literal: true

require "date"
require "fileutils"
require "psych"
require "yaml"
require "pathname"

module Kettle
  module Family
    class Config
      CANONICAL_PATH = ".kettle/family.yml"
      # Canonical home of the family config: the org `.github` repo checked out
      # at <family-root>/.github, where it is version controlled. A root
      # .kettle/family.yml is a legacy (or transitional synced) copy, read only
      # when the .github copy is absent. For monorepo family roots the in-repo
      # root config remains the only copy — their .github dir holds workflows,
      # not an org-profile checkout, and never gains a .kettle/family.yml.
      GITHUB_CONFIG_PATH = ".github/.kettle/family.yml"
      LEGACY_PATHS = [".kettle-family.yml", ".structuredmerge/kettle-family.yml"].freeze
      SPONSORS_PATH = ".kettle/sponsors.yml"
      ORG_SPONSORS_PATH = ".github/.kettle/sponsors.yml"
      # A member run declares the repository-root files it writes here (paths relative to the family root).
      MEMBER_ROOT_OUTPUTS_PATH = ".kettle/root_outputs.yml"
      DEFAULT_PATHS = [CANONICAL_PATH].freeze
      SPONSORS_HEADER = "# kettle-sponsors configuration. Managed independently of kettle-jem.\n"
      LEGACY_SPONSOR_README_KEYS = %w[corporate_sponsors sponsor_theme sponsor_server sponsor_badges].freeze
      LEGACY_SPONSOR_TOP_KEYS = %w[corporate_sponsors sponsor_theme sponsor_server badge_server sponsor_badges].freeze
      DEFAULT_MEMBER_EXCLUDES = [
        "vendor/**",
        "**/vendor/**",
        "benchmarks/**",
        "**/benchmarks/**",
        "tmp/**",
        "**/tmp/**",
        "spec/**",
        "**/spec/**",
        "test/**",
        "**/test/**"
      ].freeze

      attr_reader :data, :path, :root

      def self.config_path_for(root)
        File.join(File.expand_path(root), CANONICAL_PATH)
      end

      # The config path to READ: the canonical .github checkout copy when it
      # exists, else the root .kettle/family.yml (legacy or transitional synced
      # copy), else nil. Write and migration paths keep using config_path_for.
      def self.existing_config_path_for(root)
        expanded_root = File.expand_path(root)
        nested = File.join(expanded_root, GITHUB_CONFIG_PATH)
        return nested if File.file?(nested)

        canonical = config_path_for(expanded_root)
        File.file?(canonical) ? canonical : nil
      end

      def self.sponsors_path_for(root)
        File.join(File.expand_path(root), SPONSORS_PATH)
      end

      # One-time deterministic migration from legacy root/.structuredmerge family
      # config files to .kettle/family.yml, deleting legacy paths so stale configs
      # never linger, and extracting any legacy sponsor settings into
      # .kettle/sponsors.yml.
      def self.migrate!(root:, **_options)
        expanded_root = File.expand_path(root)
        github_config = File.join(expanded_root, GITHUB_CONFIG_PATH)
        # The .github checkout copy is canonical: do not migrate legacy root
        # files into a root path that would be shadowed by it.
        if File.file?(github_config)
          return {migrated: false, path: github_config, sponsors_path: sponsors_path_for(expanded_root)}
        end

        canonical = config_path_for(expanded_root)
        migrated_family = false

        LEGACY_PATHS.each do |rel|
          legacy = File.join(expanded_root, rel)
          next unless File.file?(legacy)

          if File.file?(canonical)
            File.delete(legacy)
          else
            FileUtils.mkdir_p(File.dirname(canonical))
            FileUtils.mv(legacy, canonical)
          end
          migrated_family = true
        end

        migrated_sponsors = migrate_legacy_sponsors!(expanded_root, canonical)
        {migrated: migrated_family || migrated_sponsors, path: canonical, sponsors_path: sponsors_path_for(expanded_root)}
      end

      def self.migrate_legacy_sponsors!(expanded_root, family_path)
        return false unless File.file?(family_path)

        data = YAML.safe_load_file(family_path, permitted_classes: [Date], aliases: true)
        return false unless data.is_a?(Hash) && !data.empty?

        extracted = extract_legacy_sponsors(data)
        return false if extracted.empty?

        target = sponsors_path_for(expanded_root)
        existing = File.file?(target) ? (YAML.safe_load_file(target, permitted_classes: [Date], aliases: true) || {}) : {}
        merged = merge_sponsors_config(existing, extracted)
        FileUtils.mkdir_p(File.dirname(target))
        File.write(target, SPONSORS_HEADER + merged.to_yaml.sub(/\A---\s*\n/, ""))

        pruned = remove_legacy_sponsor_keys(File.read(family_path))
        YAML.safe_load(pruned, permitted_classes: [Date], aliases: true)
        File.write(family_path, pruned)
        true
      end

      def self.extract_legacy_sponsors(data)
        result = {}
        raw_sponsors = data.dig("readme", "corporate_sponsors") ||
          data.dig("sponsorships", "corporate") ||
          data["corporate_sponsors"]
        unless raw_sponsors.nil?
          result["sponsors"] = Array(raw_sponsors).map { |entry| canonicalize_sponsor_entry(entry) }
        end

        raw_theme = data.dig("readme", "sponsor_theme") || data["sponsor_theme"]
        result["theme"] = raw_theme.dup if raw_theme.is_a?(Hash) && !raw_theme.empty?

        raw_server = data.dig("readme", "sponsor_server") || data["sponsor_server"] || data["badge_server"]
        result["server"] = raw_server.dup if raw_server.is_a?(Hash) && !raw_server.empty?

        raw_badges = data.dig("readme", "sponsor_badges") || data["sponsor_badges"]
        result["readme"] = raw_badges.dup if raw_badges.is_a?(Hash) && !raw_badges.empty?

        result
      end

      def self.canonicalize_sponsor_entry(entry)
        raise ArgumentError, "sponsor entries must be mappings with a name" unless entry.is_a?(Hash)

        h = entry.transform_keys(&:to_s)
        name = h["name"].to_s.strip
        raise ArgumentError, "sponsor entries require a name" if name.empty?

        target_href = (h["target_href"] || h["url"]).to_s.strip
        logo = (h["logo"] || h["image_src"] || h["img_src"]).to_s.strip
        since = h["since"]
        until_val = h["until"]

        {
          "name" => name,
          "target_href" => target_href.empty? ? nil : target_href,
          "logo" => logo.empty? ? nil : logo,
          "since" => normalize_sponsor_date_value(since),
          "until" => normalize_sponsor_date_value(until_val),
          "description" => normalize_optional_string(h["description"]),
          "badge" => normalize_optional_string(h["badge"]),
          "kind" => normalize_optional_string(h["kind"]),
          "label" => normalize_optional_string(h["label"]),
          "color" => normalize_optional_string(h["color"]),
          "logo_background" => normalize_optional_string(h["logo_background"])
        }.compact
      end

      def self.normalize_sponsor_date_value(value)
        return value.iso8601 if value.respond_to?(:iso8601)

        normalize_optional_string(value)
      end

      def self.normalize_optional_string(value)
        str = value.to_s.strip
        str.empty? ? nil : str
      end

      def self.sponsor_slug(entry)
        entry.fetch("name").to_s.downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-|-\z/, "")
      end

      def self.merge_sponsors_config(existing, incoming)
        merged = {}
        %w[server theme readme].each do |section|
          ex = existing[section].is_a?(Hash) ? existing[section] : {}
          inc = incoming[section].is_a?(Hash) ? incoming[section] : {}
          combined = inc.merge(ex)
          merged[section] = combined unless combined.empty?
        end

        ex_list = Array(existing["sponsors"]).map { |e| canonicalize_sponsor_entry(e) }
        inc_list = Array(incoming["sponsors"]).map { |e| canonicalize_sponsor_entry(e) }
        by_slug = {}
        inc_list.each { |e| by_slug[sponsor_slug(e)] = e }
        ex_list.each do |e|
          slug = sponsor_slug(e)
          by_slug[slug] = by_slug.key?(slug) ? by_slug[slug].merge(e) : e
        end
        merged["sponsors"] = by_slug.sort.map(&:last) if existing.key?("sponsors") || incoming.key?("sponsors")
        merged
      end

      def self.remove_legacy_sponsor_keys(content)
        doc = Psych.parse(content)
        root = doc&.root
        return content unless root.is_a?(Psych::Nodes::Mapping)

        ranges = []
        root.children.each_slice(2) do |k, v|
          next unless k.is_a?(Psych::Nodes::Scalar)

          case k.value
          when *LEGACY_SPONSOR_TOP_KEYS
            ranges << psych_node_line_range(k, v)
          when "readme"
            collect_nested_psych_ranges(k, v, LEGACY_SPONSOR_README_KEYS, ranges)
          when "sponsorships"
            collect_nested_psych_ranges(k, v, %w[corporate], ranges)
          end
        end
        return content if ranges.empty?

        delete_indices = {}
        ranges.each { |s, e| (s..e).each { |idx| delete_indices[idx] = true } }
        kept = content.lines.each_with_index.reject { |_, idx| delete_indices[idx] }.map(&:first).join
        kept = "#{kept}\n" if !kept.empty? && !kept.end_with?("\n")
        kept
      end

      def self.collect_nested_psych_ranges(parent_key, parent_val, target_keys, ranges)
        return unless parent_val.is_a?(Psych::Nodes::Mapping)

        pairs = parent_val.children.each_slice(2).to_a
        matched = pairs.select { |k, _| k.is_a?(Psych::Nodes::Scalar) && target_keys.include?(k.value) }
        return if matched.empty?

        if matched.size == pairs.size
          ranges << psych_node_line_range(parent_key, parent_val)
        else
          matched.each { |k, v| ranges << psych_node_line_range(k, v) }
        end
      end

      def self.psych_node_line_range(key_node, val_node)
        [key_node.start_line, [key_node.end_line, psych_last_content_line(val_node)].max]
      end

      def self.psych_last_content_line(node)
        if node.respond_to?(:children) && node.children && !node.children.empty?
          return psych_last_content_line(node.children.last)
        end
        return node.end_line - 1 if node.end_column.zero? && node.end_line > node.start_line

        node.end_line
      end

      def self.load(root:, path: nil)
        expanded_root = File.expand_path(root)
        if path
          config_path = File.expand_path(path, expanded_root)
        else
          migrate!(root: expanded_root)
          config_path = existing_config_path_for(expanded_root)
        end

        data = config_path ? YAML.safe_load_file(config_path, permitted_classes: [Date], aliases: true) : {}
        new(root: expanded_root, path: config_path, data: data || {})
      end

      def initialize(root:, path:, data:)
        @root = root
        @path = path
        @data = stringify_keys(data)
      end

      def family_name
        fetch_path("family", "name") || File.basename(root)
      end

      def family_local_path_env_name
        configured = fetch_path("family", "local_path_env")
        return nil if configured == false
        return configured.to_s unless configured.to_s.empty?

        "#{family_name.gsub(/[^A-Za-z0-9]+/, "_").upcase}_DEV"
      end

      def family_local_path_root
        configured = fetch_path("family", "local_path_root")
        configured ? expand_config_relative_path(configured) : members_root
      end

      def family_local_path_env
        name = family_local_path_env_name
        return {} unless name

        {name => family_local_path_root}
      end

      def family_mode
        fetch_path("family", "mode") || "monorepo"
      end

      def members_root
        configured = fetch_path("family", "members_root") || fetch_path("members", "root")
        configured ? File.expand_path(configured, root) : root
      end

      def member_roots
        return configured_member_roots if configured_member_roots?
        discover_member_roots
      end

      def configured_member_roots
        Array(fetch_path("members", "roots")).map { |path| File.expand_path(path, root) }
      end

      def configured_member_roots?
        !fetch_path("members", "roots").nil?
      end

      def discover_member_roots
        return sibling_member_roots if family_mode == "sibling_repos"

        [members_root]
      end

      def explicit_members
        members = data.fetch("members", {})
        explicit = members.fetch("explicit", [])
        explicit.map do |entry|
          entry = stringify_keys(entry)
          member_root = File.expand_path(entry.fetch("root"), root)
          entry.merge("root" => member_root)
        end
      end

      def discover_members?
        members = data.fetch("members", {})
        members.fetch("discover", true)
      end

      def member_exclude_patterns
        members = data.fetch("members", {})
        patterns = members.fetch("exclude", nil) || members.fetch("ignore", nil) || []
        DEFAULT_MEMBER_EXCLUDES + Array(patterns)
      end

      # How `bump rec` maps what changed to a bump level, for the family
      # and then for one member: `strategy`, `levels` (fact kind => level,
      # replacing single rows of the strategy) and `internal` (namespaces
      # that are not public API).
      #
      # @param member [Member, nil]
      # @return [Hash]
      def bump_rec_settings(member = nil, **_options)
        family = fetch_path("bump", "rec")
        family = {} unless family.is_a?(Hash)
        own = member && family.dig("members", member.name.to_s)
        own = {} unless own.is_a?(Hash)
        {
          "strategy" => own["strategy"] || family["strategy"],
          "levels" => (family["levels"].is_a?(Hash) ? family["levels"] : {}).merge(own["levels"].is_a?(Hash) ? own["levels"] : {}),
          "internal" => Array(family["internal"]) + Array(own["internal"])
        }
      end

      def order_mode
        fetch_path("members", "order", "mode") || "dependency"
      end

      def order_hints
        fetch_path("members", "order", "hints") || []
      end

      def command_for(name)
        fetch_path("commands", name)
      end

      def check_required_files
        fetch_path("check", "required_files") || ReadinessCheck::REQUIRED_FILES
      end

      def check_required_bins
        fetch_path("check", "required_bins") || ReadinessCheck::REQUIRED_BINS
      end

      def check_root_required_files
        fetch_path("check", "root_required_files") || []
      end

      def check_member_required_dirs
        fetch_path("check", "member_required_dirs") || []
      end

      def check_forbidden_tracked_member_dirs
        fetch_path("check", "forbidden_tracked_member_dirs") || []
      end

      def check_forbidden_tracked_member_dirs_except
        fetch_path("check", "forbidden_tracked_member_dirs_except") || []
      end

      def check_readme_links
        fetch_path("check", "readme_links") || {}
      end

      def changelog_mode
        fetch_path("changelog", "mode") || "member"
      end

      def shared_changelog?
        changelog_mode == "root"
      end

      def changelog_path
        fetch_path("changelog", "path") || "CHANGELOG.md"
      end

      def changelog_version_file
        fetch_path("changelog", "version_file")
      end

      def changelog_workdir(member = nil)
        return nil unless shared_changelog?
        return member.root if member_local_changelog?(member)

        root
      end

      def changelog_full_path(member)
        return File.join(member.root, "CHANGELOG.md") if member_local_changelog?(member)

        File.expand_path(changelog_path, shared_changelog? ? root : member.root)
      end

      def member_local_changelog?(member)
        shared_changelog? && member && File.file?(File.join(member.root, "CHANGELOG.md"))
      end

      def changelog_env
        env = {}
        env["K_CHANGELOG_VERSION_FILE"] = changelog_version_file.to_s if changelog_version_file
        env["K_CHANGELOG_GEM_NAME"] = family_name.to_s if shared_changelog?

        env
      end

      def template_command
        fetch_path("template", "command") || command_for("template")
      end

      def template_profile
        fetch_path("template", "profile")
      end

      def template_repository_topology
        fetch_path("template", "repository_topology")
      end

      def template_jobs
        fetch_path("template", "jobs")
      end

      # Root paths that a nested monorepo member's Kettle Jem run may update.
      # These are explicit repository-relative output paths, never globs.
      def template_root_outputs
        Array(fetch_path("template", "root_outputs")).map { |path| normalize_root_output(path, "template.root_outputs") }.uniq
      end

      # Validates one repository-relative root output path and returns it relative to the family root.
      def normalize_root_output(path, source)
        value = path.to_s
        expanded = File.expand_path(value, root)
        unless !value.empty? && !value.end_with?("/") && !Pathname.new(value).absolute? && Paths.within?(expanded, root) && expanded != root
          raise Error, "#{source} entries must be repository-relative paths below the family root: #{value.inspect}"
        end

        Pathname.new(expanded).relative_path_from(Pathname.new(root)).to_s
      end

      # Additional local dependency selectors used by the generated
      # `local-template` task. Values may use Mise's `{{config_root}}` token.
      def template_local_env
        configured = fetch_path("template", "local_env") || {}
        raise Error, "template.local_env must be a mapping of ENV names to values" unless configured.is_a?(Hash)

        configured.each_with_object({}) do |(name, value), env|
          key = name.to_s
          raise Error, "template.local_env cannot override #{key}" if %w[BUNDLE_GEMFILE RUBYOPT K_JEM_TEMPLATING].include?(key)

          env[key] = value.to_s
        end
      end

      # A monorepo commonly has one root suite that covers every subgem. The
      # configured owner is optional; an --only invocation never expands its
      # own selection solely to reach that owner.
      def test_aggregate_member
        fetch_path("test", "aggregate_member")
      end

      def test_monorepo_mode
        mode = (fetch_path("test", "monorepo_mode") || "aggregate").to_s
        return mode if %w[aggregate worktrees].include?(mode)

        raise Error, "test.monorepo_mode must be aggregate or worktrees"
      end

      def test_jobs
        fetch_path("test", "jobs")
      end

      def sponsors_config
        sponsors_config_for(nil)
      end

      def sponsors_config_for(member_name = nil)
        org_data = filter_sponsors_for_member(load_sponsors_yaml(org_sponsors_path), member_name)
        family_data = filter_sponsors_for_member(load_sponsors_yaml(self.class.sponsors_path_for(root)), member_name)
        return org_data if family_data.empty?
        return family_data if org_data.empty?

        self.class.merge_sponsors_config(family_data, org_data)
      end

      def filter_sponsors_for_member(data, member_name)
        return data if data.empty? || !data.key?("sponsors")

        filtered = Array(data["sponsors"]).select do |entry|
          next true if member_name.nil?
          next true unless entry.is_a?(Hash)

          scoped = Array(entry["only"]).map { |name| name.to_s.strip }.reject(&:empty?)
          scoped.empty? || scoped.include?(member_name.to_s)
        end
        data.merge("sponsors" => filtered)
      end

      def org_sponsors_path
        expanded = File.expand_path(root)
        direct = File.join(expanded, ORG_SPONSORS_PATH)
        return direct if File.file?(direct)
        return nil unless family_mode == "monorepo"

        parent = File.dirname(expanded)
        return nil if parent == expanded

        sibling = File.join(parent, ORG_SPONSORS_PATH)
        File.file?(sibling) ? sibling : nil
      end

      def load_sponsors_yaml(path)
        return {} unless path && File.file?(path)

        data = YAML.safe_load_file(path, permitted_classes: [Date], aliases: true)
        data.is_a?(Hash) ? stringify_keys(data) : {}
      end

      def readme_corporate_sponsors
        raw = sponsors_config["sponsors"]
        normalize_corporate_sponsors(raw)
      end

      # Lockfile normalization runs by default so every family commits
      # lockfiles in the same shape: refreshed nomono bootstrap, the standard
      # platform set, and checksums. Set template.normalize_lockfiles: false
      # to opt out, or template.normalize_lockfiles_command to override.
      DEFAULT_NORMALIZE_LOCKFILES_COMMAND = [
        "bundle update nomono",
        "if bundle platform | grep -Fqx '* aarch64-linux'; then bundle lock --remove-platform=aarch64-linux; fi",
        "if bundle platform | grep -Fqx '* x86_64-darwin'; then bundle lock --remove-platform=x86_64-darwin; fi",
        *%w[
          aarch64-linux-gnu aarch64-linux-musl arm-linux-gnu arm-linux-musl
          arm64-darwin x86_64-linux x86_64-linux-gnu x86_64-linux-musl
        ].map { |platform| "bundle lock --add-platform=#{platform}" },
        "bundle lock --add-checksums"
      ].join(" && ").freeze

      # Whether an unconfigured family normalizes lockfiles. The spec suite
      # stubs this off for fixtures that exercise unrelated phases.
      def self.normalize_lockfiles_by_default
        true
      end

      def normalize_lockfiles?
        configured = fetch_path("template", "normalize_lockfiles")
        return configured == true unless configured.nil?

        self.class.normalize_lockfiles_by_default
      end

      def normalize_lockfiles_command
        fetch_path("template", "normalize_lockfiles_command") || DEFAULT_NORMALIZE_LOCKFILES_COMMAND
      end

      def release_normalize_lockfiles?
        configured = fetch_path("release", "normalize_lockfiles")
        return configured unless configured.nil?

        normalize_lockfiles?
      end

      def release_normalize_lockfiles_command
        fetch_path("release", "normalize_lockfiles_command") || normalize_lockfiles_command
      end

      def release_disable_local_path_env
        Array(fetch_path("release", "disable_local_path_env"))
      end

      def install_local_dependencies
        paths = fetch_path("install", "local_dependencies") || fetch_path("local_dependencies") || []
        Array(paths).map do |entry|
          value = entry.is_a?(Hash) ? stringify_keys(entry).fetch("path") : entry
          expand_config_relative_path(value)
        end
      end

      def release_build_command
        fetch_path("release", "build_command") || command_for("release_build") || "bundle exec rake build"
      end

      def release_publish_command
        fetch_path("release", "publish_command") || command_for("release_publish") || "bundle exec kettle-release"
      end

      # Family-declared pre-release maintenance commands (e.g. template
      # dependency floors and workflow pins). Each entry is a map with `name`
      # (displayed in preflight output) and `command` (run at the family root,
      # raw — no mise exec wrapping). Commands run in declaration order before
      # every other release preflight phase, so maintenance that edits floors
      # or generated files lands before version/state validation. A failing
      # command blocks the release. Tools that write are expected to
      # self-commit; the hook does not commit on their behalf.
      def release_preflight_commands
        entries = fetch_path("release", "preflight_commands") || []
        Array(entries).map do |entry|
          map = entry.is_a?(Hash) ? stringify_keys(entry) : {}
          name = map["name"].to_s
          command = map["command"]
          command = command.map(&:to_s) if command.is_a?(Array)
          command = command.to_s unless command.is_a?(Array)
          next nil if name.empty? || command.empty?

          {"name" => name, "command" => command}
        end.compact
      end

      # Bootstrap-managed gems whose committed member locks must not lag the
      # newest published version satisfying the member's declared requirement
      # (release.drift_check.gems; default: nomono, the bootstrap gem whose
      # lock/registry drift killed the SM-ruby wave on 2026-10-30). An empty
      # list disables the drift preflight phase entirely.
      def release_drift_check_gems
        configured = fetch_path("release", "drift_check", "gems")
        gems = configured.nil? ? [NomonoBootstrap::GEM_NAME] : Array(configured)
        gems.map(&:to_s).map(&:strip).reject(&:empty?).uniq
      end

      def release_required_remotes
        fetch_path("release", "required_remotes")
      end

      def release_ci_time_limit
        fetch_path("release", "ci_time_limit")
      end

      def release_ci_required_workflows
        fetch_path("release", "ci_required_workflows")
      end

      def expected_org
        value = fetch_path("remotes", "expected_org") || fetch_path("family", "org")
        value = value.to_s.strip
        value.empty? ? nil : value
      end

      def allowed_remote_orgs
        Array(fetch_path("remotes", "allowed_orgs")).map { |org| org.to_s.strip }.reject(&:empty?)
      end

      def release_env
        stringify_env(fetch_path("release", "env") || {})
      end

      def release_local_path_strategy
        fetch_path("release", "local_path_strategy").to_s
      end

      def release_graph_contract
        configured = fetch_path("release", "graph_contract").to_s.strip
        return configured unless configured.empty?

        return "monorepo_ci_local" if ci_resident_local_release_graph?
        return "wave_transition" if release_local_path_strategy == "waves"

        "registry_only"
      end

      def release_branch_target_graph_contract
        configured = fetch_path("release", "branch_target_graph_contract").to_s.strip
        return configured unless configured.empty?

        "branch_terminal"
      end

      def release_allowed_local_path_roots
        inferred = ci_resident_monorepo_local_path_graph? ? [family_local_path_root] : []
        configured = Array(fetch_path("release", "allowed_local_path_roots"))
          .map { |path| expand_config_relative_path(path) }
        (inferred + configured).uniq
      end

      def release_allowed_local_path_env_names
        inferred = ci_resident_monorepo_local_path_graph? ? [family_local_path_env_name] : []
        configured = Array(fetch_path("release", "allowed_local_path_env"))
        (inferred + configured).compact.map(&:to_s).reject(&:empty?).uniq
      end

      # A monorepo may still use an environment switch to reach a separate
      # sibling checkout. Only a path contained by this repository can be
      # inferred as CI-resident and retained in release lockfiles.
      def ci_resident_monorepo_local_path_graph?
        return false unless fetch_path("family", "mode") == "monorepo"

        path_within_root?(family_local_path_root)
      end

      alias_method :ci_resident_local_release_graph?, :ci_resident_monorepo_local_path_graph?

      # This remains the repository-topology predicate used by release
      # scheduling. CI-safe local path inference is deliberately narrower.
      def configured_monorepo_release?
        fetch_path("family", "mode") == "monorepo"
      end

      def release_secrets
        stringify_keys(fetch_path("release", "secrets") || {})
      end

      def release_jobs
        fetch_path("release", "jobs")
      end

      # Update the advisory database once, serially, before a parallel wave.
      # Disabled with `release.advisory_db_update: false`.
      def release_advisory_db_update?
        fetch_path("release", "advisory_db_update") != false
      end

      # "waves" (default): hard barrier between waves. "dependency": waves
      # remain as structure/priority, but a member starts as soon as its
      # dependencies in earlier waves have been released.
      def release_scheduler
        fetch_path("release", "scheduler").to_s
      end

      def release_waves
        Array(fetch_path("release", "waves")).map do |wave|
          Array(wave).map(&:to_s).map(&:strip).reject(&:empty?)
        end.reject(&:empty?)
      end

      def release_auto_dependency_floors?
        fetch_path("release", "auto_dependency_floors") != false
      end

      def release_validate_ci_bundles?
        fetch_path("release", "validate_ci_bundles") == true
      end

      def release_family_changelog?
        fetch_path("release", "family_changelog", "enabled") == true
      end

      def release_family_changelog_command
        fetch_path("release", "family_changelog", "command") || "bundle exec kettle-changelog"
      end

      # An aggregate validation release runs the shared changelog/coverage
      # suite once locally, then validates that family state once in CI before
      # publishing the remaining members. Excluded members retain their normal
      # independent kettle-release test and CI lifecycle.
      def release_aggregate_validation?
        fetch_path("release", "aggregate_validation", "enabled") == true
      end

      # Members that keep their own monotonic version series even in a
      # shared-version family (release.version_series.independent_members;
      # default empty). An independent-series member is skipped by lockstep
      # shared-version raises — its bumps stay on its own series — and keeps
      # its own tracked GitHub Release at its own version tag rather than
      # attaching artifacts to the shared cohort's aggregate release.
      def release_version_series_independent_members
        Array(fetch_path("release", "version_series", "independent_members"))
          .map(&:to_s)
          .map(&:strip)
          .reject(&:empty?)
          .uniq
      end

      def independent_version_series_member?(member)
        release_version_series_independent_members.include?(member.name.to_s)
      end

      # Git tag prefix for a member's releases. The lockstep cohort owns the
      # shared "v" namespace (v8.0.3); independent-series members get their
      # own ("kettle-jem-v8.0.3"), so publishing one never consumes a tag a
      # future family release needs.
      def release_tag_prefix_for(member)
        return "v" unless member && independent_version_series_member?(member)

        "#{member.name}-v"
      end

      def release_aggregate_validation_excluded_members
        Array(fetch_path("release", "aggregate_validation", "exclude_members"))
          .map(&:to_s)
          .map(&:strip)
          .reject(&:empty?)
      end

      def release_tag_command
        fetch_path("release", "tag_command") || command_for("release_tag") || "git tag"
      end

      def release_push_command
        fetch_path("release", "push_command") || command_for("release_push") || "git push --follow-tags"
      end

      def release_target_branches
        fetch_path("release", "target_branches") || fetch_path("branches", "release_targets") || []
      end

      def member_release_target_branches
        targets = fetch_path("release", "member_target_branches") || {}
        targets.to_h do |member_name, branches|
          [member_name.to_s, Array(branches).map(&:to_s)]
        end
      end

      def branch_lanes
        fetch_path("branch_lanes") || fetch_path("branches", "lanes") || {}
      end

      # Returns a hash of dep_member_name -> { branch_name -> dependent_member_name }
      # Used to compute local_gem_exclusions during templating to avoid version-satisfiability cycles.
      def branch_dependencies
        fetch_path("branch_dependencies") || {}
      end

      private

      def path_within_root?(path)
        Paths.within?(path, root)
      end

      def expand_config_relative_path(value)
        text = value.to_s
        return text if text.start_with?("/")

        File.expand_path(text, config_dir)
      end

      def config_dir
        return root unless path

        dir = File.dirname(path)
        %w[.kettle .structuredmerge].include?(File.basename(dir)) ? File.dirname(dir) : dir
      end

      def sibling_member_roots
        Dir.children(root)
          .reject { |entry| entry.start_with?(".") }
          .map { |entry| File.join(root, entry) }
          .select { |path| File.directory?(path) }
      end

      def normalize_corporate_sponsors(raw)
        Array(raw).filter_map do |entry|
          self.class.canonicalize_sponsor_entry(entry)
        end
      end

      def fetch_path(*keys)
        keys.reduce(data) do |memo, key|
          break nil unless memo.is_a?(Hash)

          memo[key]
        end
      end

      def stringify_keys(value)
        case value
        when Hash
          value.to_h { |key, item| [key.to_s, stringify_keys(item)] }
        when Array
          value.map { |item| stringify_keys(item) }
        else
          value
        end
      end

      def stringify_env(value)
        stringify_keys(value).to_h { |key, item| [key.to_s, item.to_s] }
      end
    end
  end
end
