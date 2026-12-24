# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "kettle/dev/ci_helpers"

module Kettle
  module Family
    # Clones missing repositories for a sibling-repo family.
    #
    # Two modes:
    # - Manifest mode (default): clones `.github` (if missing) and any uncloned
    #   entries listed in `members.roots` (honoring `members.exclude`), with no
    #   GitHub API calls.
    # - Org discovery mode (`--from-org`, or when `--org` is given with no
    #   `family.yml` yet): queries GitHub GraphQL (100 repos per page) for
    #   metadata + root `HEAD:` tree entries (`*.gemspec` / `Gemfile`), auto-
    #   clones unambiguous RubyGem repos + `.github`, skips archived/excluded
    #   repos, and prompts on ambiguous forks or non-gem repos when
    #   `--interactive` is set.
    #
    # Newly cloned RubyGem repos (those containing a `*.gemspec`) are evaluated
    # as family members and added to `family.yml` (roots, order hints, and
    # runtime-dependency waves) via `FamilyConfigUpdater` (`ast-crispr-yaml-psych`).
    # Non-gem repos are cloned on disk when selected but never added as members.
    class Cloner
      ORG_REPOS_QUERY = <<~GRAPHQL
        query($login: String!, $cursor: String) {
          repositoryOwner(login: $login) {
            repositories(first: 100, after: $cursor, orderBy: {field: NAME, direction: ASC}) {
              pageInfo { hasNextPage endCursor }
              nodes {
                name
                isFork
                isArchived
                isDisabled
                pushedAt
                url
                sshUrl
                primaryLanguage { name }
                parent { nameWithOwner }
                object(expression: "HEAD:") {
                  ... on Tree {
                    entries { name }
                  }
                }
              }
            }
          }
        }
      GRAPHQL

      MAX_PAGES = 20

      RepoInfo = Struct.new(
        :name, :url, :ssh_url, :https_url, :fork, :parent, :archived, :disabled,
        :pushed_at, :language, :has_gemspec, :has_gemfile, :bucket, :reason
      )

      CloneEntry = Struct.new(:name, :url, :destination, :status, :reason, :is_gem)

      Result = Struct.new(
        :target_dir, :target_exists, :org, :protocol, :mode,
        :entries, :skipped, :ambiguous, :config_update
      ) do
        def ok?
          entries.none? { |entry| entry.status == :failed }
        end
      end

      def initialize(
        cwd: Dir.pwd,
        dir: nil,
        root: nil,
        config_path: nil,
        org: nil,
        from_org: false,
        protocol: nil,
        include_forks: false,
        interactive: false,
        execute: false,
        only: nil,
        exclude: nil,
        jobs: nil,
        input: $stdin,
        output: $stdout,
        gh: nil,
        git: nil,
        **options
      )
        @cwd = File.expand_path(cwd)
        @dir = dir
        @root = root
        @config_path = config_path
        @org = org&.strip
        @org = nil if @org.nil? || @org.empty?
        @from_org = from_org
        @protocol = protocol&.downcase
        @include_forks = include_forks
        @interactive = interactive
        @execute = execute
        @only = parse_name_filter(only)
        @exclude = parse_name_filter(exclude)
        @jobs = jobs
        @input = input
        @output = output
        @gh = gh || method(:default_gh)
        @git = git || method(:default_git)
      end

      def run
        target_dir = resolve_target_dir
        target_exists = Dir.exist?(target_dir)
        config = load_config_if_present(target_dir)

        if config && config.family_mode == "monorepo"
          return Result.new(
            target_dir: target_dir,
            target_exists: target_exists,
            org: resolve_org(target_dir, config),
            protocol: resolve_protocol(target_dir),
            mode: "monorepo",
            entries: [],
            skipped: [CloneEntry.new(name: config.family_name, status: :skipped, reason: "monorepo family; members live in the same repository")],
            ambiguous: [],
            config_update: nil
          )
        end

        org = resolve_org(target_dir, config)
        protocol = resolve_protocol(target_dir)
        use_org_discovery = @from_org || config.nil? || config.member_roots.empty?
        raise Error, "clone requires --org ORG (or an existing family.yml / .github remote)" if org.nil? || org.empty?

        planned, skipped, ambiguous, excluded_by_user =
          if use_org_discovery
            plan_from_org(target_dir: target_dir, config: config, org: org, protocol: protocol)
          else
            plan_from_manifest(target_dir: target_dir, config: config, org: org, protocol: protocol)
          end

        unless @execute
          return Result.new(
            target_dir: target_dir,
            target_exists: target_exists,
            org: org,
            protocol: protocol,
            mode: use_org_discovery ? "org" : "manifest",
            entries: planned,
            skipped: skipped,
            ambiguous: ambiguous,
            config_update: nil
          )
        end

        FileUtils.mkdir_p(target_dir) unless Dir.exist?(target_dir)
        executed = execute_clones(planned)
        config_update = update_family_config(
          target_dir: target_dir,
          executed: executed,
          excluded_by_user: excluded_by_user
        )

        Result.new(
          target_dir: target_dir,
          target_exists: target_exists,
          org: org,
          protocol: protocol,
          mode: use_org_discovery ? "org" : "manifest",
          entries: executed,
          skipped: skipped,
          ambiguous: ambiguous,
          config_update: config_update
        )
      end

      # Resolves target family root directory according to explicit rules:
      # 1. --dir / --root explicit path (fail if both differ; fail if inside a git worktree)
      # 2. If cwd is inside a git worktree -> fail fast
      # 3. If --org is provided: match basename(cwd) case-insensitively -> cwd, else cwd/<org>
      # 4. Otherwise -> cwd
      def resolve_target_dir
        if @dir && @root
          expanded_dir = File.expand_path(@dir, @cwd)
          expanded_root = File.expand_path(@root, @cwd)
          if expanded_dir != expanded_root
            raise Error, "--dir (#{expanded_dir}) and --root (#{expanded_root}) point to different paths"
          end
        end

        explicit = @dir || @root
        if explicit
          target = File.expand_path(explicit, @cwd)
          raise Error, "target directory #{target} is inside a git repository; choose a non-git family root" if inside_git_worktree?(target)

          return target
        end

        if inside_git_worktree?(@cwd)
          raise Error, "current directory #{@cwd} is inside a git repository; cd to a family root or pass --dir PATH"
        end

        if @org
          return @cwd if File.basename(@cwd).casecmp?(@org)

          candidate = File.join(@cwd, @org)
          if Dir.exist?(candidate) && inside_git_worktree?(candidate)
            raise Error, "target directory #{candidate} is a git repository; pass --dir PATH to choose another root"
          end
          return candidate
        end

        @cwd
      end

      private

      def parse_name_filter(value)
        return [] if value.nil? || value.to_s.strip.empty?

        value.to_s.split(",").map(&:strip).reject(&:empty?)
      end

      def inside_git_worktree?(path)
        probe = existing_ancestor(path)
        return false unless probe

        stdout, _stderr, status = @git.call(["rev-parse", "--is-inside-work-tree"], probe)
        status.success? && stdout.strip == "true"
      end

      def existing_ancestor(path)
        current = File.expand_path(path)
        loop do
          return current if Dir.exist?(current)

          parent = File.dirname(current)
          return nil if parent == current

          current = parent
        end
      end

      def load_config_if_present(target_dir)
        return nil unless Dir.exist?(target_dir)

        path = @config_path || Config.existing_config_path_for(target_dir)
        return nil unless path && File.file?(path)

        Config.load(root: target_dir, path: path)
      end

      def resolve_org(target_dir, config)
        return @org if @org

        env_org = ENV["FORGE_ORG"].to_s.strip
        return env_org unless env_org.empty?

        remote_org = github_remote_owner(File.join(target_dir, ".github"))
        return remote_org if remote_org

        config&.family_name
      end

      def resolve_protocol(target_dir)
        if @protocol
          raise Error, "unsupported --protocol #{@protocol.inspect}; use ssh or https" unless %w[ssh https].include?(@protocol)

          return @protocol
        end

        url = github_remote_url(File.join(target_dir, ".github"))
        return "https" if url&.start_with?("https://", "http://")

        "ssh"
      end

      def github_remote_url(repo_dir)
        return nil unless Dir.exist?(File.join(repo_dir, ".git"))

        out, _err, status = @git.call(["remote", "get-url", "origin"], repo_dir)
        status.success? ? out.strip : nil
      end

      def github_remote_owner(repo_dir)
        url = github_remote_url(repo_dir)
        return nil unless url

        owner, _repo = Kettle::Dev::CIHelpers.parse_hosted_repo(url, "github.com")
        owner
      end

      def clone_url_for(org, repo_name, protocol, repo_info: nil)
        if repo_info
          return (protocol == "https") ? repo_info.https_url : repo_info.ssh_url
        end

        if protocol == "https"
          "https://github.com/#{org}/#{repo_name}.git"
        else
          "git@github.com:#{org}/#{repo_name}.git"
        end
      end

      def plan_from_manifest(target_dir:, config:, org:, protocol:)
        names = [".github"] + Array(config.member_roots).map { |root| File.basename(root.to_s) }
        names = names.uniq
        planned = []
        skipped = []

        names.each do |name|
          next unless selected_by_filters?(name)

          if excluded_by_config?(config, name)
            skipped << CloneEntry.new(name: name, status: :skipped, reason: "excluded by family.yml")
            next
          end

          dest = File.join(target_dir, name)
          if Dir.exist?(dest)
            skipped << CloneEntry.new(name: name, destination: dest, status: :exists, reason: "already cloned")
          else
            planned << CloneEntry.new(
              name: name,
              url: clone_url_for(org, name, protocol),
              destination: dest,
              status: :planned,
              reason: (name == ".github") ? "config project" : "family.yml member"
            )
          end
        end

        [planned, skipped, [], []]
      end

      def plan_from_org(target_dir:, config:, org:, protocol:)
        repos = fetch_org_repos(org)
        configured_roots = config ? Array(config.member_roots).map { |root| File.basename(root.to_s) } : []
        planned = []
        skipped = []
        ambiguous = []
        excluded_by_user = []

        repos.each do |repo|
          next unless selected_by_filters?(repo.name)

          dest = File.join(target_dir, repo.name)
          if Dir.exist?(dest)
            skipped << CloneEntry.new(name: repo.name, destination: dest, status: :exists, reason: "already cloned")
            next
          end

          if repo.archived || repo.disabled
            skipped << CloneEntry.new(name: repo.name, status: :skipped, reason: repo.archived ? "archived" : "disabled")
            next
          end

          if config && excluded_by_config?(config, repo.name)
            skipped << CloneEntry.new(name: repo.name, status: :skipped, reason: "excluded by family.yml")
            next
          end

          in_manifest = repo.name == ".github" || configured_roots.include?(repo.name)
          auto_gem = !repo.fork && repo.has_gemspec
          auto_fork = repo.fork && @include_forks && repo.has_gemspec

          if in_manifest || auto_gem || auto_fork
            reason = if repo.name == ".github"
              "config project"
            elsif in_manifest
              "family.yml member"
            elsif repo.fork
              "fork (--include-forks)"
            else
              "RubyGem repo"
            end
            planned << CloneEntry.new(
              name: repo.name,
              url: clone_url_for(org, repo.name, protocol, repo_info: repo),
              destination: dest,
              status: :planned,
              reason: reason,
              is_gem: repo.has_gemspec
            )
          else
            reason = ambiguity_reason(repo)
            ambiguous << CloneEntry.new(
              name: repo.name,
              url: clone_url_for(org, repo.name, protocol, repo_info: repo),
              destination: dest,
              status: :ambiguous,
              reason: reason,
              is_gem: repo.has_gemspec
            )
          end
        end

        if @interactive && !ambiguous.empty?
          accepted, remaining_ambiguous, excluded_by_user = prompt_ambiguous(ambiguous)
          planned.concat(accepted)
          ambiguous = remaining_ambiguous
        end

        [planned, skipped, ambiguous, excluded_by_user]
      end

      def ambiguity_reason(repo)
        parts = []
        if repo.fork
          parts << (repo.parent ? "fork of #{repo.parent}" : "fork")
        end
        parts << "no gemspec" unless repo.has_gemspec
        parts << "language: #{repo.language}" if repo.language && !repo.has_gemspec
        parts << "pushed #{repo.pushed_at[0, 10]}" if repo.pushed_at
        parts.join(", ")
      end

      def prompt_ambiguous(ambiguous)
        accepted = []
        remaining = []
        excluded = []
        accept_all = false

        ambiguous.each_with_index do |entry, idx|
          if accept_all
            accepted << CloneEntry.new(**entry.to_h, status: :planned)
            next
          end

          @output.print("Clone #{entry.name} (#{entry.reason})? [y]es / [n]o / [e]xclude / [a]ll / [q]uit: ")
          @output.flush if @output.respond_to?(:flush)
          answer = @input.gets&.strip&.downcase.to_s

          case answer
          when "y", "yes"
            accepted << CloneEntry.new(**entry.to_h, status: :planned)
          when "a", "all"
            accept_all = true
            accepted << CloneEntry.new(**entry.to_h, status: :planned)
          when "e", "exclude"
            excluded << entry.name
            remaining << CloneEntry.new(**entry.to_h, status: :skipped, reason: "excluded interactively")
          when "q", "quit"
            remaining.concat(ambiguous[idx..])
            break
          else
            remaining << CloneEntry.new(**entry.to_h, status: :skipped, reason: "skipped interactively")
          end
        end

        [accepted, remaining, excluded]
      end

      def fetch_org_repos(org)
        repos = []
        cursor = nil
        MAX_PAGES.times do
          data, errors = @gh.call(ORG_REPOS_QUERY, {"login" => org, "cursor" => cursor})
          unless data
            detail = Array(errors).join("; ")
            suffix = detail.empty? ? nil : ": #{detail}"
            raise Error, "could not list repositories for #{org} via gh api graphql#{suffix}"
          end

          connection = data.dig("repositoryOwner", "repositories")
          raise Error, "GitHub organization or user #{org.inspect} was not found" unless connection

          Array(connection["nodes"]).each do |node|
            entries = Array(node.dig("object", "entries")).map { |entry| entry["name"].to_s }
            repos << RepoInfo.new(
              name: node["name"].to_s,
              ssh_url: node["sshUrl"].to_s,
              https_url: "#{node["url"]}.git",
              fork: node["isFork"] == true,
              parent: node.dig("parent", "nameWithOwner"),
              archived: node["isArchived"] == true,
              disabled: node["isDisabled"] == true,
              pushed_at: node["pushedAt"],
              language: node.dig("primaryLanguage", "name"),
              has_gemspec: entries.any? { |name| name.end_with?(".gemspec") },
              has_gemfile: entries.include?("Gemfile")
            )
          end

          page_info = connection["pageInfo"] || {}
          break unless page_info["hasNextPage"]

          cursor = page_info["endCursor"]
          break if cursor.nil? || cursor.empty?
        end
        repos
      end

      def execute_clones(planned)
        return [] if planned.empty?

        worker_count = [@jobs || Concurrency.default_jobs, planned.length, 1].max
        worker_count = [worker_count, planned.length].min
        if worker_count <= 1
          return planned.map { |entry| clone_one(entry) }
        end

        queue = Queue.new
        planned.each_with_index { |entry, index| queue << [index, entry] }
        results = Array.new(planned.length)
        threads = Array.new(worker_count) do
          Thread.new do # rubocop:disable ThreadSafety/NewThread -- independent repo clones run concurrently within the jobs cap.
            loop do
              index, entry = begin
                queue.pop(true)
              rescue ThreadError
                break
              end
              results[index] = clone_one(entry)
            end
          end
        end
        threads.each(&:join)
        results
      end

      def clone_one(entry)
        stdout, stderr, status = @git.call(["clone", entry.url, entry.destination], File.dirname(entry.destination))
        if status.success?
          is_gem = gem_directory?(entry.destination)
          CloneEntry.new(**entry.to_h, status: :cloned, is_gem: is_gem)
        else
          detail = [stderr, stdout].map(&:to_s).map(&:strip).reject(&:empty?).first || "git clone failed"
          CloneEntry.new(**entry.to_h, status: :failed, reason: detail)
        end
      end

      def gem_directory?(dir)
        return false unless Dir.exist?(dir)
        return false if File.basename(dir) == ".github"

        Dir.children(dir).any? { |name| name.end_with?(".gemspec") }
      rescue SystemCallError
        false
      end

      def update_family_config(target_dir:, executed:, excluded_by_user:)
        config_path = @config_path || Config.existing_config_path_for(target_dir)
        return nil unless config_path && File.file?(config_path)

        cloned_gems = executed.select { |entry| entry.status == :cloned && entry.is_gem }.map(&:name)
        return nil if cloned_gems.empty? && excluded_by_user.empty?

        FamilyConfigUpdater.evaluate_and_update(
          config_path: config_path,
          family_root: target_dir,
          cloned_gem_names: cloned_gems,
          excluded_names: excluded_by_user
        )
      end

      def selected_by_filters?(name)
        return false if !@only.empty? && !@only.include?(name)
        return false if @exclude.include?(name)

        true
      end

      def excluded_by_config?(config, name)
        Array(config.member_exclude_patterns).any? do |pattern|
          File.fnmatch?(pattern.to_s, name, File::FNM_PATHNAME) ||
            File.fnmatch?(pattern.to_s, "#{name}/", File::FNM_PATHNAME) ||
            pattern.to_s.sub(%r{/\*\*\z}, "") == name
        end
      end

      def default_gh(query, variables)
        argv = ["gh", "api", "graphql", "-f", "query=#{query}"]
        variables.each do |key, value|
          next if value.nil?

          argv << "-f" << "#{key}=#{value}"
        end
        stdout, stderr, status = Open3.capture3(*argv)
        return [nil, [stderr.strip]] unless status.success?

        parsed = JSON.parse(stdout)
        errors = Array(parsed["errors"]).map { |err| err["message"].to_s }
        [parsed["data"], errors]
      rescue SystemCallError, JSON::ParserError => error
        [nil, [error.message]]
      end

      def default_git(args, chdir)
        Open3.capture3("git", *args, chdir: chdir)
      rescue SystemCallError => error
        ["", error.message, Struct.new(:success?).new(false)]
      end
    end
  end
end
