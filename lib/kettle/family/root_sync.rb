# frozen_string_literal: true

require "fileutils"

module Kettle
  module Family
    # Syncs the canonical family-root tooling kept in the org `.github` repo
    # (checked out at <family-root>/.github) to the family root, for the tools
    # that can only read the family root (mise, bundler).
    #
    # The sync is strictly one-way (.github -> root). Files with native
    # nested-reference support — notably .kettle/sponsors.yml, read from the
    # .github checkout via ORG_SPONSORS_PATH and the family-wide fallback —
    # are intentionally NOT synced; a root copy of those can only drift.
    class RootSync
      # Files stored under the same relative path in the .github checkout and
      # at the family root. .kettle/family.yml is deliberately absent: the
      # .github copy is canonical and read natively (Config::GITHUB_CONFIG_PATH),
      # so a root copy can only drift.
      SYNC_FILES = [
        "mise.toml",
        "mise-family.tasks.toml",
        "Gemfile"
      ].freeze

      BIN_DIR = "bin"
      # The wrapper script living in the .github checkout delegates here; it is
      # never copied to the family root.
      WRAPPER_NAME = "sync-family-root"

      # Paths that must never be written at the family root, even when present
      # in the .github checkout, because kettle-family reads them from the
      # checkout natively.
      NEVER_SYNC = [Config::ORG_SPONSORS_PATH, Config::GITHUB_CONFIG_PATH].freeze

      attr_reader :root

      def initialize(root:, **options)
        @root = File.expand_path(root)
      end

      def github_dir
        File.join(root, ".github")
      end

      # The sync source must be the org `.github` repo checked out at
      # <root>/.github — i.e. its own git repository. A monorepo family root's
      # in-repo .github dir (workflows, part of the same repo, whose root
      # config is already committed) is NOT a sync source.
      def checkout?
        File.exist?(File.join(github_dir, ".git"))
      end

      # Relative paths present in the .github checkout, minus NEVER_SYNC and
      # the wrapper script.
      def entries
        return [] unless checkout?

        files = SYNC_FILES.dup
        bin_src = File.join(github_dir, BIN_DIR)
        if File.directory?(bin_src)
          Dir.children(bin_src).sort.each do |name|
            rel = File.join(BIN_DIR, name)
            next if name == WRAPPER_NAME || NEVER_SYNC.include?(rel)

            files << rel if File.file?(File.join(bin_src, name))
          end
        end
        files.reject { |rel| NEVER_SYNC.include?(rel) }
          .select { |rel| File.file?(File.join(github_dir, rel)) }
      end

      # Managed task names the installed kettle-family would generate into the
      # canonical .github task file but which the file does not yet declare —
      # i.e. the .github copy predates this kettle-family (e.g. it lacks the
      # `clone` task after an upgrade). Read-only: sync-root only REPORTS the
      # staleness; `kettle-family mise-tasks` is the refresh path, because
      # regeneration is version-sensitive (an older bundle must never rewrite
      # the canonical file) and commits to the shared org repo.
      #
      # @return [Array<String>] missing managed task names, sorted; empty when
      #   unknown or not applicable (no org checkout, no canonical task file,
      #   no family config)
      def stale_managed_tasks
        return [] unless checkout?

        task_file = File.join(github_dir, MiseTasks::DEFAULT_TASK_FILE_NAME)
        return [] unless File.file?(task_file)

        config_path = Config.existing_config_path_for(root)
        return [] unless config_path

        # Pass the discovered path explicitly: bare Config.load runs the
        # legacy-config migration, and this audit must never write.
        config = Config.load(root: root, path: config_path)
        generated = MiseTasks.task_names(MiseTasks::ManagedSuite.new(config).content, managed: true)
        declared = MiseTasks.task_names(File.read(task_file), managed: true)
        (generated - declared).sort
      rescue
        # Warn-only audit: a config or parse hiccup must never break the sync.
        []
      end

      # @param check [Boolean] when true, write nothing; report drift instead
      # @return [Array<Array(Symbol, String)>] [status, relpath] pairs where
      #   status is :synced, :ok, or :drift
      def run(check: false, **options)
        entries.map do |rel|
          src = File.join(github_dir, rel)
          dst = File.join(root, rel)
          if check
            (File.file?(dst) && FileUtils.compare_file(src, dst)) ? [:ok, rel] : [:drift, rel]
          else
            FileUtils.mkdir_p(File.dirname(dst))
            FileUtils.cp(src, dst, preserve: true)
            [:synced, rel]
          end
        end
      end
    end
  end
end
