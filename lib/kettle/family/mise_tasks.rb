# frozen_string_literal: true

require "ast/crispr"
require "ast/crispr/toml"
require "psych/merge"
require "pathname"
require "shellwords"

module Kettle
  module Family
    # Slice-1044 family mise tasks primitive: ensure a destination root
    # `mise.toml` references the kettle-family-managed TOML task file via
    # `[task_config] includes`, and report (never silently remove) task
    # redefinitions between the root file and the managed file. Removal is
    # the caller's explicit choice (`kettle-family mise-tasks --clean`): a
    # root redefinition shadows the managed definition under mise precedence
    # and may be a deliberate local override. Other tasks and settings remain
    # local.
    #
    # All edits go through ast-crispr Actors with the ast-crispr-toml adapter.
    module MiseTasks
      TomlSelectors = Ast::Crispr::Toml::Selectors

      # Managed task file name, relative to the family root (the directory
      # containing .kettle-family.yml and the root mise.toml that includes it).
      DEFAULT_TASK_FILE_NAME = "mise-family.tasks.toml"

      # changed:         the root content was modified
      # include_present: the include reference is (now) present and correct
      # content:         the resulting root mise.toml content
      # redefinitions:   task names defined in BOTH the root and the managed file
      Result = Struct.new(:changed, :include_present, :content, :redefinitions)

      # Task names declared in a mise.toml / TOML task file.
      #
      # The two shapes differ:
      # - a root `mise.toml` (`managed: false`, default) namespaces tasks
      #   under `[tasks]` / `[tasks.<name>]`;
      # - a TOML task file loaded through `[task_config].includes`
      #   (`managed: true`) uses the mise-task schema: each top-level table
      #   IS a task (bare name), e.g. `[family-canary]`.
      #
      # @param content [String] TOML source
      # @param managed [Boolean] parse as a managed TOML task file
      # @return [Array<String>]
      def self.task_names(content, managed: false)
        context = Ast::Crispr::Toml.document_context(content: content, source_label: "mise.toml")
        if managed
          tables = context.structural_owners(owner_scope: :tables)
          names = tables.reject { |table| table.name == "task_config" }.map(&:name)
          context.structural_owners(owner_scope: :root_pairs).each do |pair|
            names << pair.name.to_s unless pair.full_path == "includes" || pair.full_path.include?(".")
          end
          return names.compact.reject(&:empty?).uniq
        end

        names = []
        context.structural_owners(owner_scope: :tables).each do |table|
          next unless table.name == "tasks" || table.name.start_with?("tasks.")

          # `[tasks.<name>]` sub-tables ARE task definitions; their inner
          # pairs are task configuration, not task names. Only the bare
          # `[tasks]` table carries trivial task entries as pairs.
          if table.name == "tasks"
            table.wrapper.pairs.each { |pair| names << pair.key_name.to_s }
          else
            names << table.name.sub(/\Atasks\./, "")
          end
        end
        context.structural_owners(owner_scope: :root_pairs).each do |pair|
          names << pair.name.to_s if pair.full_path == "tasks"
        end
        names.compact.reject(&:empty?).uniq
      end

      # Register the managed task file as kettle-jem template-managed in the
      # destination's kettle-jem config. The registration is a template-side
      # fragment merged into the destination YAML with psych-merge:
      # destination entries always win, so an existing strategy choice is
      # never overridden — only a missing registration is added.
      #
      # Skips silently (changed: false) when the destination has no
      # kettle-jem config: a project that is not kettle-jem-templated has
      # nothing to register.
      #
      # @param config_content [String] destination kettle-jem config YAML
      # @param task_file_name [String] managed task file name
      # @return [Result]-shaped Struct (changed, include_present, content, redefinitions: [])
      def self.register_in_jem_config(config_content:, task_file_name:)
        fragment = <<~YAML
          files:
            #{task_file_name}:
              strategy: keep_destination
        YAML

        merge_result = Psych::Merge.merge_yaml(
          fragment,
          config_content,
          "yaml",
          add_template_only_nodes: true,
          preference: :destination
        )
        raise Error, Array(merge_result[:diagnostics]).map { |d| d[:message] || d["message"] }.join("; ") unless merge_result[:ok]

        updated = merge_result[:output]
        Result.new(changed: updated != config_content, include_present: true, content: updated, redefinitions: [])
      end

      # Ensure kettle-family is listed under `plugins:` in the destination's
      # kettle-jem config, so templating runs load it and materialize the
      # managed task suite. Appends to an existing `plugins:` list without
      # disturbing entries already there (sequence items present only in the
      # fragment are added; destination items always win); a no-op when the
      # plugin is already listed.
      #
      # @param config_content [String] destination kettle-jem config YAML
      # @return [Result]-shaped Struct (changed, include_present, content, redefinitions: [])
      def self.register_plugin_in_jem_config(config_content:)
        fragment = <<~YAML
          plugins:
            - kettle-family
        YAML

        merge_result = Psych::Merge.merge_yaml(
          fragment,
          config_content,
          "yaml",
          add_template_only_nodes: true,
          add_template_only_sequence_items: true,
          preference: :destination
        )
        raise Error, Array(merge_result[:diagnostics]).map { |d| d[:message] || d["message"] }.join("; ") unless merge_result[:ok]

        updated = merge_result[:output]
        Result.new(changed: updated != config_content, include_present: true, content: updated, redefinitions: [])
      end

      # Task names defined in BOTH the root mise.toml and the managed task file.
      #
      # @param root_content [String] destination mise.toml content
      # @param task_file_content [String, nil] managed task file content
      # @return [Array<String>] sorted redefined task names (empty when task_file_content is nil)
      def self.redefinitions(root_content:, task_file_content:)
        return [] if task_file_content.nil?

        (task_names(root_content) & task_names(task_file_content, managed: true)).sort
      end

      # Ensure the root mise.toml contains `[task_config] includes = ["<task_file_name>"]`.
      #
      # @param root_content [String] the destination's mise.toml content
      # @param task_file_name [String] managed task file name, relative to the config root
      # @param task_file_content [String, nil] managed task file content, for redefinition detection
      # @return [Result]
      def self.ensure_include(root_content:, task_file_name:, task_file_content: nil)
        redefs = redefinitions(root_content: root_content, task_file_content: task_file_content)
        context = Ast::Crispr::Toml.document_context(content: root_content, source_label: "mise.toml")

        if include_present?(context, task_file_name)
          return Result.new(changed: false, include_present: true, content: root_content, redefinitions: redefs)
        end

        updated = add_include(context, task_file_name)
        Result.new(
          changed: updated != root_content,
          include_present: true,
          content: updated,
          redefinitions: redefinitions(root_content: updated, task_file_content: task_file_content)
        )
      end

      # Remove duplicate task definitions from the root mise.toml.
      # Used by family refreshes and the explicit non-family `--clean` path.
      #
      # @param root_content [String] the destination's mise.toml content
      # @param task_file_content [String] managed task file content
      # @param task_file_name [String] managed task file name
      # @return [Result]
      def self.clean_redefinitions(root_content:, task_file_content:, task_file_name:)
        redefs = redefinitions(root_content: root_content, task_file_content: task_file_content)
        content = root_content
        redefs.each do |name|
          # A task can be defined as a `[tasks.<name>]` table block or as a
          # trivial `name = "…"` pair inside `[tasks]`; try both owners.
          tables = document_context(content).structural_owners(owner_scope: :tables)
          paths = tables.map(&:name).select { |path| path == "tasks.#{name}" || path.start_with?("tasks.#{name}.") }
          targets = paths.reverse.map { |path| TomlSelectors.table(path: path) }
          targets << TomlSelectors.pair(path: "tasks.#{name}")
          targets.each do |target|
            result = Ast::Crispr::Delete.result(
              content: content,
              target: target,
              source_label: "mise.toml"
            )
            content = result.updated_content if result.success? && result.changed
          end
        end

        context = Ast::Crispr::Toml.document_context(content: content, source_label: "mise.toml")
        Result.new(
          changed: content != root_content,
          include_present: include_present?(context, task_file_name),
          content: content,
          redefinitions: redefinitions(root_content: content, task_file_content: task_file_content)
        )
      end

      # Kinds to try when deleting a task definition: a `[tasks.<name>]`
      # table block or a `name = "…"` pair inside `[tasks]`.
      TASK_OWNER_KINDS = %i[table pair].freeze

      class << self
        # Build a successful Result. `include_present` is always true on an
        # ensure_include outcome: a no-op means the reference was already correct.
        def ok_result(content, redefs, changed: false)
          Result.new(changed: changed, include_present: true, content: content, redefinitions: redefs)
        end

        private

        def document_context(content)
          Ast::Crispr::Toml.document_context(content: content, source_label: "mise.toml")
        end

        def include_present?(context, task_file_name)
          includes_entries(context).any? { |entry| entry == task_file_name.to_s }
        end

        # String entries of `task_config.includes`; empty when the table or
        # the pair does not exist.
        def includes_entries(context)
          table = context.structural_owners(owner_scope: :tables).find { |owner| owner.name == "task_config" }
          return [] unless table

          pair = table.wrapper.pairs.find { |candidate| candidate.key_name.to_s.strip == "includes" }
          return [] unless pair

          value = pair.value_node
          if value&.array?
            value.elements.map { |element| unquote(element.text) }
          else
            [unquote(value&.text)]
          end.compact
        end

        def unquote(text)
          text.to_s.strip.gsub(/\A["']|["']\z/, "")
        end

        def add_include(context, task_file_name)
          content = context.content
          block = "[task_config]\nincludes = [\"#{task_file_name}\"]\n"

          table = context.structural_owners(owner_scope: :tables).find { |owner| owner.name == "task_config" }
          if table.nil?
            result = Ast::Crispr::Insert.result(
              content: content,
              text: block,
              destination: nil,
              if_missing: :append,
              source_label: "mise.toml"
            )
            return fail_or(result)
          end

          pairs = table.wrapper.pairs
          if pairs.any? { |pair| pair.key_name.to_s == "includes" }
            entries = includes_entries(context) + [task_file_name]
            result = Ast::Crispr::Replace.result(
              content: content,
              target: TomlSelectors.pair(path: "task_config.includes"),
              replacement: "includes = [#{entries.map(&:inspect).join(", ")}]\n",
              source_label: "mise.toml"
            )
            return fail_or(result)
          end
          result =
            if pairs.empty?
              Ast::Crispr::Replace.result(
                content: content,
                target: TomlSelectors.table(path: "task_config"),
                replacement: block.rstrip + "\n",
                source_label: "mise.toml"
              )
            else
              last = pairs.last
              Ast::Crispr::Replace.result(
                content: content,
                target: TomlSelectors.pair(path: "task_config.#{last.key_name}"),
                replacement: "#{last.text}\nincludes = [\"#{task_file_name}\"]\n",
                source_label: "mise.toml"
              )
            end
          fail_or(result)
        end

        def fail_or(result)
          raise Error, result.error.to_s unless result.success?

          result.updated_content
        end
      end

      # kettle-jem plugin hook (kettle-jem-appraisals pattern). During
      # templating of a family root, materialize the comprehensive managed
      # task suite from the family config facts and ensure the root mise.toml
      # includes it. Skips non-family roots (member dirs have no
      # .kettle-family.yml).
      #
      # @param context [Hash] kettle-jem plugin context (:project_root)
      def self.materialize_managed_suite(context:, task_file_name: DEFAULT_TASK_FILE_NAME, **options)
        root = context[:project_root].to_s
        return if root.empty?

        root = File.expand_path(root)
        Config.migrate!(root: root)
        return unless Config.existing_config_path_for(root)

        # A sibling-repo family keeps its root tooling in the tracked .github
        # checkout (ConfigProject); the root copies are RootSync output and
        # would be overwritten by the next pre-flight. Write the canonical
        # copies there, then sync them to the root.
        config_project = ConfigProject.present?(root)
        target = config_project ? ConfigProject.root(root) : root
        root_mise = File.join(target, "mise.toml")
        return unless File.file?(root_mise)

        config = Config.load(root: root)
        content = ManagedSuite.new(config).content
        content += "\n" unless content.end_with?("\n")

        task_file_path = File.join(target, task_file_name)
        original = File.read(root_mise)
        result = ensure_include(root_content: original, task_file_name: task_file_name, task_file_content: content)
        File.write(task_file_path, content) unless File.exist?(task_file_path) && File.read(task_file_path) == content
        File.write(root_mise, result.content) unless result.content == original
        RootSync.new(root: root).run if config_project
        result
      end

      # Warn about each redefinition to the given stream. Shared by the CLI
      # command, the template workflow, and the kettle-jem plugin so the
      # message and remediation hint stay identical everywhere.
      #
      # @param redefinitions [Array<String>]
      # @param task_file_name [String]
      # @param err [IO]
      def self.warn_redefinitions(redefinitions, task_file_name: DEFAULT_TASK_FILE_NAME, err: $stderr)
        Array(redefinitions).each do |name|
          err.puts("kettle-family: task #{name.inspect} is defined in both mise.toml and #{task_file_name}; root mise.toml wins (redefinition allowed; run `kettle-family mise-tasks --clean` to restore the managed definition)")
        end
      end

      # Comprehensive managed family mise task suite, generated from family
      # config facts. Tasks are thin delegations to kettle-family commands,
      # which resolve changelog targets, local-path env, and members_root
      # from the family config at run time. The bup/bupb env wiring is the
      # one piece of shape baked at generation time, derived from the same
      # config the workflow uses (family.local_path_env,
      # release.disable_local_path_env, family.mode, family.members_root).
      class ManagedSuite
        TASK_DESCRIPTIONS = {
          "test" => "Run each member gem suite with its own bundle",
          "lint" => "Run read-only lint checks across family members",
          "lint-fix" => "Run rubocop_gradual:autocorrect across family members without committing",
          "readiness" => "Run internal read-only readiness checks across family members",
          "state" => "Report release state for every family member",
          "release-state" => "Report changelog release state for every family member",
          "ci" => "Monitor GitHub Actions CI for the current branch across family members",
          "template" => "Apply kettle-jem templates across family members",
          "local-template" => "Apply templates using member-local Nomono and local workspace gems",
          "unreleased-template" => "Apply templates to stale members using the family-root bundle",
          "bump" => "Bump member gem versions",
          "changelog" => "Add a structured entry to the family changelog",
          "deps" => "Update dependencies across family members without committing lockfiles",
          "bup" => "Update dependencies and commit lockfiles; pass gems or options after --",
          "bupb" => "Install latest stable Bundler and update family lockfiles; pass options after --",
          "update-bundler" => "Install latest stable Bundler and update family lockfiles; pass options after --",
          "sync-root" => "Sync canonical family-root tooling from the org .github checkout; pass --check after -- to audit drift",
          "mise-tasks" => "Refresh this managed task file from the installed kettle-family (run after upgrades)",
          "clone" => "Clone missing family repositories; pass --from-org --interactive after -- for org discovery",
          "install" => "Build and install selected local family gems",
          "docs" => "Build documentation across family members",
          "clean" => "Uninstall locally installed family gem versions newer than the latest release",
          "pins" => "Pin and upgrade GitHub Actions workflow SHAs across family members",
          "bex" => "Run bundle exec COMMAND across family members; pass -- COMMAND after --",
          "branch-lanes" => "Audit configured branch lanes across family members",
          "discover" => "Discover family members and print selected execution order",
          "metadata" => "Print version, Ruby floor, license, and author metadata for family members",
          "report" => "Print family discovery and configuration report",
          "pull" => "Run git pull --rebase across family members",
          "push" => "Run git push across family members",
          "up" => "Run git pull --rebase then git push across family members",
          "sync" => "Fetch and rebase default and current branches across family members",
          "fix-remotes" => "Update git remote URLs for permanently redirected repositories",
          "reset" => "Reset a managed family artifact across family members",
          "mise-trust" => "Trust mise config at the family root and selected member roots",
          "reconcile-releases" => "Backfill missing GitHub Releases for published RubyGems releases"
        }.freeze

        attr_reader :config

        def initialize(config)
          @config = config
        end

        def content
          tasks = {
            "test" => "bundle exec kettle-family test --execute",
            "lint" => "bundle exec kettle-family lint --execute",
            "state" => "bundle exec kettle-family release-state",
            "release-state" => "bundle exec kettle-family release-state",
            "ci" => "bundle exec kettle-family ci",
            "template" => "bundle exec kettle-family template --execute",
            "bump" => "bundle exec kettle-family bump --execute",
            # Targeting is resolved by kettle-family from the family config:
            # shared-changelog families write the root changelog, member-local
            # families write each member's own.
            "changelog" => "bundle exec kettle-family add-changelog --execute",
            # No --execute: sync-root always writes; --check audits drift.
            "sync-root" => "bundle exec kettle-family sync-root",
            # No --execute: mise-tasks always writes. Keeping the refresh in
            # the suite makes it self-healing after kettle-family upgrades:
            # the staleness audit names the missing tasks, this task runs it.
            "mise-tasks" => "bundle exec kettle-family mise-tasks"
          }
          %w[clone install docs clean-unreleased gha-sha-pins bex branch-lanes discover metadata report pull push up sync fix-remotes reset mise-trust reconcile-releases].each do |command|
            name = {"clean-unreleased" => "clean", "gha-sha-pins" => "pins"}.fetch(command, command)
            flags = %w[branch-lanes discover metadata report mise-trust].include?(command) ? "" : " --execute"
            flags += " --upgrade major" if name == "pins"
            tasks[name] = "bundle exec kettle-family #{command}#{flags}"
            # Member pins runs execute with --offline (appended in execute
            # mode), which hard-fails on a cold cache entry for a newly
            # introduced action. The env switch opts into kettle-gha-pins'
            # live-fetch-on-miss fallback. It is an env var, not a CLI flag,
            # so members still resolving an older kettle-gha-pins ignore it
            # instead of dying on "invalid option".
            tasks[name] = "env KETTLE_GHA_PINS_OFFLINE_FALLBACK=true #{tasks[name]}" if name == "pins"
          end
          tasks["readiness"] = "bundle exec kettle-family check --execute"
          tasks["deps"] = "bundle exec kettle-family bup --execute --no-commit"
          tasks["lint-fix"] = "bundle exec kettle-family bex --execute --no-commit -- bin/rake rubocop_gradual:autocorrect"
          tasks["bup"] = "bundle exec kettle-family bup --execute --commit"
          tasks["bupb"] = "bundle exec kettle-family update-bundler --execute --commit"
          tasks["update-bundler"] = tasks["bupb"]
          tasks["local-template"] = local_template_command(member_bundle: "Gemfile")
          tasks["unreleased-template"] = local_template_command(member_bundle: "{{config_root}}/Gemfile")

          bup_flags = bup_env_flags
          %w[bup bupb].each do |name|
            tasks[name] = "#{tasks[name]}#{bup_flags}"
          end
          tasks["update-bundler"] = tasks["bupb"]

          render(tasks)
        end

        private

        def local_template_command(member_bundle:)
          local_env = config.template_local_env.dup
          if (family_env = config.family_local_path_env_name)
            relative_root = Pathname.new(config.family_local_path_root)
              .relative_path_from(Pathname.new(config.root)).to_s
            family_path = if relative_root == "."
              "{{config_root}}"
            else
              "{{config_root}}/#{relative_root}"
            end
            local_env[family_env] = family_path
          end
          local_env["K_JEM_TEMPLATING"] = "true"

          root_env = local_env.merge(
            "RUBYOPT" => "-rbundler/setup",
            "BUNDLE_GEMFILE" => "Gemfile"
          )
          child_env = local_env.merge(
            "RUBYOPT" => "-rbundler/setup",
            "BUNDLE_GEMFILE" => member_bundle
          )
          assignments = root_env.map { |key, value| "#{key}=#{escape_mise_value(value)}" }.join(" ")
          forwarded = child_env.map { |key, value| "--env #{escape_mise_value("#{key}=#{value}")}" }.join(" ")
          "#{assignments} bundle exec kettle-family template --execute #{forwarded}"
        end

        def escape_mise_value(value)
          token = "{{config_root}}"
          marker = "KETTLE_FAMILY_CONFIG_ROOT_TOKEN"
          Shellwords.escape(value.to_s.gsub(token, marker)).gsub(marker, token)
        end

        # Pass local-path neutralization and monorepo wiring as `--env` flags
        # to kettle-family rather than wrapping `bundle exec` with `env --`.
        # Wrapping `bundle exec` switches the launcher itself to the release
        # `Gemfile.lock` before kettle-family boots, which aborts with
        # Bundler::GemNotFound whenever `Gemfile.lock` is behind the local
        # lockfile (`Gemfile.local.lock`) that `bundle install` just satisfied.
        def bup_env_flags
          family_env = config.family_local_path_env_name
          pairs = ([family_env].compact + config.release_disable_local_path_env).to_h { |name| [name, "false"] }

          if config.family_mode == "monorepo" && (relative = members_root_relative)
            pairs[family_env] = "{{config_root}}/#{relative}" if family_env
            pairs["K_JEM_TEMPLATING"] = "true"
          end

          pairs.map { |name, value| " --env #{name}=#{value}" }.join
        end

        def members_root_relative
          require "pathname"
          Pathname.new(config.members_root.to_s)
            .relative_path_from(Pathname.new(config.root.to_s)).to_s
        rescue ArgumentError
          nil
        end

        def render(tasks)
          out = +<<~HEADER
            # kettle-family managed family mise tasks
            #
            # This file is owned by kettle-family and is overwritten on
            # template updates (and on kettle-jem templating runs for this
            # family). It uses the mise-task schema: each top-level table is a
            # task, addressable from the destination root mise.toml via
            # [task_config] includes.
            #
            # Family-specific tasks (for example a release task with the
            # family's publish flags and secrets provider) belong in the root
            # mise.toml. Standard task names are managed here and migrated out
            # of that file during refreshes.
          HEADER
          out << "\n[check]\ndescription = \"Run readiness, lint, and tests\"\ndepends = [\"readiness\", \"lint\", \"test\"]\nrun = \"true\"\n"
          tasks.each do |name, run|
            out << "\n[#{name}]\n"
            out << "description = #{TASK_DESCRIPTIONS.fetch(name).inspect}\n"
            out << "raw = true\n"
            out << "run = #{run.inspect}\n"
          end
          out
        end
      end
    end
  end
end
