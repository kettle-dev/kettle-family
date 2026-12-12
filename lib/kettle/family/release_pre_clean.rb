# frozen_string_literal: true

require "kettle/dev/ruby_gems_versions"

module Kettle
  module Family
    # Removes locally installed unreleased gems BEFORE a release-mode
    # dependency update re-resolves lockfiles, instead of merely detecting the
    # damage afterwards.
    #
    # This exists because bup's release-mode validation
    # (+PublishedVersionCheck+, via +validate_bundle_update_lockfile+) is
    # diagnostic only: it reports "release lockfile pins X, which is not
    # published (locally installed but unreleased; run a release-mode
    # dependency update to re-resolve)" — but that advice is circular. Bundler
    # resolves against the local gem dir and floor constraints are `>=`, so
    # with the unreleased version still installed every re-resolution pins it
    # again. Detection cannot fix resolution; the offenders have to be removed
    # first. Removing them up front turns an opaque post-update failure into a
    # resolved-before-it-mattered cleanup.
    #
    # Candidates are registry-driven, the complement of CleanInstalled's
    # source-driven selection: for every gem name this family can influence
    # (its members plus the GEM specs named in member lockfiles), any version
    # installed in a gem home that the registry does not publish is removed.
    # That catches both family members ahead of their release and transitive
    # siblings whose locally installed versions poison otherwise-clean
    # lockfiles. Published versions are never touched, so a member sitting at
    # its released version is left alone.
    #
    # Gem versions the running process has activated (Gem.loaded_specs) must
    # still be removed, or the update re-pins them (issue #140). But their
    # code loads lazily (autoload and in-method `require`), so deleting them
    # mid-run crashes with a LoadError (issue #137). They are hot-loaded
    # first: every library file is required up front, then the gem is
    # uninstalled with the rest. A gem that cannot be hot-loaded is kept and
    # reported, with the uninstall command to run afterwards.
    #
    # The removal is the shared GemUninstallSupport batch: one invocation, the
    # documented --ignore-dependencies retry, cache removal, and post-uninstall
    # re-enumeration proving the gems actually left the gem home.
    class ReleasePreClean
      PHASE = "release_pre_clean"

      include GemUninstallSupport

      def initialize(config:, members:, execute: false, runner: nil)
        @config = config
        @members = members
        @execute = execute
        @runner = runner || CommandRunner.new(execute: execute)
        # Layer 3 of the registry cache map (see Kettle::Dev::RubyGemsVersions):
        # a run-level memo whose nil value is this command's fail-open sentinel.
        @published = {}
      end

      # @return [Array<CommandResult>] empty when there is nothing to remove
      def results
        running, candidates = unreleased_installed_candidates.partition { |name, version| loaded_by_running_process?(name, version) }
        return [] if candidates.empty? && running.empty?

        hot_loaded, running = running.partition { |name, _version| hot_load(name) } if execute
        candidates += Array(hot_loaded)

        host = members.first || synthetic_host
        results = []
        results << verified_uninstall_outcome(candidates: candidates, host: host, command: batched_uninstall_command(candidates)) unless candidates.empty?
        results << retained_running_gems_result(running, host) unless running.empty?
        results
      end

      private

      attr_reader :config, :members, :execute, :runner

      # Gem names whose installed versions this run may police: family members,
      # plus every gem named in a member's lockfile GEM section. Cross-family
      # offenders ride along through the lockfile half; unrelated user gems
      # that no member locks stay untouched.
      def policed_gem_names
        (members.map(&:name) + members.flat_map { |member| lockfile_gem_names(member) }).uniq
      end

      def lockfile_gem_names(member)
        lockfile = File.join(member.root, "Gemfile.lock")
        return [] unless File.file?(lockfile)

        Kettle::Dev::LockfileReset.registry_gem_specs_from_source(File.read(lockfile)).filter_map do |spec|
          spec[:name].to_s
        end
      rescue => error
        warn("release_pre_clean: could not read #{lockfile}: #{error.message}")
        []
      end

      # Installed versions of policed gems that no registry publishes.
      # Registry answers are memoized per process — policed names overlap
      # heavily across members, and one command run should see one snapshot.
      def unreleased_installed_candidates
        policed_gem_names.flat_map do |name|
          installed_versions(name).filter_map do |version|
            published = published_versions(name)
            next nil if published.nil?
            next nil if published.include?(version.version)

            # The memoized answer can lag a fast publisher (sorbet-runtime
            # ships daily): a version missing from the cache is confirmed with
            # a hinted re-fetch before a destructive uninstall, never trusted
            # on the stale read alone.
            fresh = fresh_published_versions(name, version.version)
            next nil if fresh.nil? || fresh.include?(version.version)

            [name, version]
          end
        end
      end

      # nil (registry unreachable) counts as "everything is published": a
      # pre-clean that fails open never removes gems because of a network
      # blip. The post-update PublishedVersionCheck still reports anything
      # real that survives.
      def published_versions(name)
        @published[name] ||= fetch_published_set(name)
      end

      # A hinted re-fetch: the version hint busts the registry cache when the
      # cached answer predates the candidate, and a fresh answer replaces the
      # memo so later members see it too. When the installed kettle-dev offers
      # the confirm read, use it: the destructive uninstall then never rests
      # on a cached absence at all — the registry revalidates (cheaply, via
      # validators), and an unconfirmable answer fails open to "keep".
      def fresh_published_versions(name, version)
        set = fetch_published_set(name, version: version, confirm: confirm_reads_supported?)
        @published[name] = set if set
        set
      end

      def confirm_reads_supported?
        Kettle::Dev::RubyGemsVersions.method(:published_version_numbers).parameters.any? { |kind, name| kind == :key && name == :confirm }
      end

      def fetch_published_set(name, version: nil, confirm: false)
        if confirm
          Kettle::Dev::RubyGemsVersions.published_version_numbers(name, version: version, confirm: true)&.then { |versions| Set.new(versions) }
        else
          Kettle::Dev::RubyGemsVersions.published_version_numbers(name, version: version)&.then { |versions| Set.new(versions) }
        end
      end

      def loaded_by_running_process?(name, version)
        Gem.loaded_specs[name]&.version == version
      end

      # Files with load-time side effects (rake task definitions) are not
      # library code and are never loaded implicitly.
      HOT_LOAD_SKIP = %r{(?:\A|/)(?:rakelib/|tasks\z)}

      # Requires every library file of the running gem +name+ so nothing is
      # left to load lazily once it is uninstalled. Features are required by
      # their load-path-relative name, matching the gem's own lazy requires,
      # so nothing loads twice. Returns false when any file fails to load.
      def hot_load(name)
        spec = Gem.loaded_specs[name]
        return false unless spec

        spec.full_require_paths.each do |dir|
          Dir.glob(File.join(dir, "**", "*.rb")).sort.each do |path|
            feature = path.delete_prefix("#{dir}/").delete_suffix(".rb")
            next if feature.match?(HOT_LOAD_SKIP)

            require feature
          end
        end
        true
      rescue ScriptError, StandardError => error
        warn("release_pre_clean: could not hot-load #{name}: #{error.class}: #{error.message}")
        false
      end

      def retained_running_gems_result(running, host)
        retained = describe_gem_versions(running)
        CommandResult.new(
          member_name: nil,
          phase: PHASE,
          command: ["internal", PHASE],
          workdir: host.root,
          status: 0,
          success: true,
          stdout: "Kept #{retained}: this kettle-family process is running from it and it could not be hot-loaded. " \
            "Remove it after this run with `#{batched_uninstall_command(running).join(" ")}`.",
          stderr: "",
          elapsed_seconds: 0.0,
          skipped: false,
          reason: "warning: unreleased #{retained} kept because the running process loaded it"
        )
      end

      def synthetic_host
        FamilyRoot.member(config, members)
      end

      def uninstall_phase
        PHASE
      end
    end
  end
end
