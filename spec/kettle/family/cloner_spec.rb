# frozen_string_literal: true

require "stringio"
require "tmpdir"
require "yaml"

RSpec.describe Kettle::Family::Cloner do
  let(:ok_status) { instance_double(Process::Status, success?: true) }
  let(:fail_status) { instance_double(Process::Status, success?: false) }

  def write_gemspec(dir, name, dep: nil)
    FileUtils.mkdir_p(dir)
    dep_line = dep ? "  spec.add_dependency #{dep.inspect}, \"~> 1.0\"\n" : ""
    File.write(File.join(dir, "#{name}.gemspec"), <<~RUBY)
      Gem::Specification.new do |spec|
        spec.name = #{name.inspect}
        spec.version = "1.0.0"
        spec.summary = #{name.inspect}
        spec.authors = ["Test"]
      #{dep_line}end
    RUBY
  end

  def make_non_git_git_stub
    lambda do |args, _chdir|
      if args == %w[rev-parse --is-inside-work-tree]
        ["false\n", "", fail_status]
      else
        ["", "", ok_status]
      end
    end
  end

  describe "#resolve_target_dir" do
    it "fails fast when cwd is inside a git repository" do
      Dir.mktmpdir("cloner-git") do |dir|
        git_stub = ->(args, _chdir) { (args == %w[rev-parse --is-inside-work-tree]) ? ["true\n", "", ok_status] : ["", "", ok_status] }
        cloner = described_class.new(cwd: dir, org: "demo", git: git_stub)

        expect { cloner.resolve_target_dir }.to raise_error(Kettle::Family::Error, /inside a git repository/)
      end
    end

    it "uses --dir directly and fails if --dir and --root disagree" do
      Dir.mktmpdir("cloner-dir") do |dir|
        target = File.join(dir, "custom-family")
        cloner = described_class.new(cwd: dir, dir: target, org: "demo", git: make_non_git_git_stub)
        expect(cloner.resolve_target_dir).to eq(target)

        conflict = described_class.new(cwd: dir, dir: target, root: File.join(dir, "other"), git: make_non_git_git_stub)
        expect { conflict.resolve_target_dir }.to raise_error(Kettle::Family::Error, /different paths/)
      end
    end

    it "uses cwd when --org matches the current directory name case-insensitively" do
      Dir.mktmpdir("cloner-match") do |base|
        org_dir = File.join(base, "Dynamoid")
        FileUtils.mkdir_p(org_dir)
        cloner = described_class.new(cwd: org_dir, org: "dynamoid", git: make_non_git_git_stub)

        expect(cloner.resolve_target_dir).to eq(org_dir)
      end
    end

    it "targets cwd/<org> when --org does not match cwd" do
      Dir.mktmpdir("cloner-sub") do |base|
        cloner = described_class.new(cwd: base, org: "kettle-dev", git: make_non_git_git_stub)

        expect(cloner.resolve_target_dir).to eq(File.join(base, "kettle-dev"))
      end
    end
  end

  describe "manifest mode" do
    it "plans missing manifest repos without mkdir_p on dry-run and clones them on --execute" do
      Dir.mktmpdir("cloner-manifest") do |dir|
        family_root = File.join(dir, "demo-org")
        FileUtils.mkdir_p(File.join(family_root, ".kettle"))
        FileUtils.mkdir_p(File.join(family_root, "alpha"))
        File.write(File.join(family_root, ".kettle", "family.yml"), <<~YAML)
          family:
            name: demo-org
            mode: sibling_repos
          members:
            roots:
              - alpha
              - beta
            exclude:
              - "skipped-gem/**"
        YAML

        cloned_calls = []
        git_stub = lambda do |args, _chdir|
          if args == %w[rev-parse --is-inside-work-tree]
            ["false\n", "", fail_status]
          elsif args.first == "clone"
            cloned_calls << args
            FileUtils.mkdir_p(args[2])
            ["", "", ok_status]
          else
            ["", "", fail_status]
          end
        end

        gh_stub = ->(*) { raise "GraphQL should not be called in manifest mode" }

        dry = described_class.new(cwd: family_root, org: "demo-org", execute: false, gh: gh_stub, git: git_stub).run
        expect(dry.mode).to eq("manifest")
        expect(dry.entries.map(&:name)).to eq(%w[.github beta])
        expect(dry.skipped.map(&:name)).to eq(%w[alpha])
        expect(cloned_calls).to be_empty

        exec_result = described_class.new(cwd: family_root, org: "demo-org", execute: true, jobs: 1, gh: gh_stub, git: git_stub).run
        expect(exec_result).to be_ok
        expect(exec_result.entries.map(&:status)).to eq(%i[cloned cloned])
        expect(cloned_calls.map { |args| args[1] }).to eq([
          "git@github.com:demo-org/.github.git",
          "git@github.com:demo-org/beta.git"
        ])
      end
    end

    it "is a no-op for monorepo families" do
      Dir.mktmpdir("cloner-mono") do |dir|
        FileUtils.mkdir_p(File.join(dir, ".kettle"))
        File.write(File.join(dir, ".kettle", "family.yml"), <<~YAML)
          family:
            name: mono
            mode: monorepo
        YAML

        result = described_class.new(cwd: dir, git: make_non_git_git_stub).run
        expect(result.mode).to eq("monorepo")
        expect(result.entries).to be_empty
        expect(result.skipped.first.reason).to include("monorepo")
      end
    end
  end

  describe "org discovery and --interactive mode" do
    let(:graphql_payload) do
      {
        "repositoryOwner" => {
          "repositories" => {
            "pageInfo" => {"hasNextPage" => false, "endCursor" => nil},
            "nodes" => [
              {
                "name" => ".github",
                "isFork" => false,
                "isArchived" => false,
                "isDisabled" => false,
                "pushedAt" => "2026-12-01T00:00:00Z",
                "url" => "https://github.com/demo-org/.github",
                "sshUrl" => "git@github.com:demo-org/.github.git",
                "primaryLanguage" => nil,
                "parent" => nil,
                "object" => {"entries" => [{"name" => "README.md"}]}
              },
              {
                "name" => "alpha",
                "isFork" => false,
                "isArchived" => false,
                "isDisabled" => false,
                "pushedAt" => "2026-12-01T00:00:00Z",
                "url" => "https://github.com/demo-org/alpha",
                "sshUrl" => "git@github.com:demo-org/alpha.git",
                "primaryLanguage" => {"name" => "Ruby"},
                "parent" => nil,
                "object" => {"entries" => [{"name" => "alpha.gemspec"}]}
              },
              {
                "name" => "beta",
                "isFork" => false,
                "isArchived" => false,
                "isDisabled" => false,
                "pushedAt" => "2026-12-10T00:00:00Z",
                "url" => "https://github.com/demo-org/beta",
                "sshUrl" => "git@github.com:demo-org/beta.git",
                "primaryLanguage" => {"name" => "Ruby"},
                "parent" => nil,
                "object" => {"entries" => [{"name" => "beta.gemspec"}]}
              },
              {
                "name" => "legit-fork",
                "isFork" => true,
                "isArchived" => false,
                "isDisabled" => false,
                "pushedAt" => "2026-12-15T00:00:00Z",
                "url" => "https://github.com/demo-org/legit-fork",
                "sshUrl" => "git@github.com:demo-org/legit-fork.git",
                "primaryLanguage" => {"name" => "Ruby"},
                "parent" => {"nameWithOwner" => "upstream/orig"},
                "object" => {"entries" => [{"name" => "legit-fork.gemspec"}]}
              },
              {
                "name" => "temp-fork",
                "isFork" => true,
                "isArchived" => false,
                "isDisabled" => false,
                "pushedAt" => "2024-01-01T00:00:00Z",
                "url" => "https://github.com/demo-org/temp-fork",
                "sshUrl" => "git@github.com:demo-org/temp-fork.git",
                "primaryLanguage" => {"name" => "Ruby"},
                "parent" => {"nameWithOwner" => "someone/pr-fork"},
                "object" => {"entries" => [{"name" => "temp-fork.gemspec"}]}
              },
              {
                "name" => "docs-site",
                "isFork" => false,
                "isArchived" => false,
                "isDisabled" => false,
                "pushedAt" => "2026-11-01T00:00:00Z",
                "url" => "https://github.com/demo-org/docs-site",
                "sshUrl" => "git@github.com:demo-org/docs-site.git",
                "primaryLanguage" => {"name" => "HTML"},
                "parent" => nil,
                "object" => {"entries" => [{"name" => "index.html"}]}
              },
              {
                "name" => "old-archived",
                "isFork" => false,
                "isArchived" => true,
                "isDisabled" => false,
                "pushedAt" => "2020-01-01T00:00:00Z",
                "url" => "https://github.com/demo-org/old-archived",
                "sshUrl" => "git@github.com:demo-org/old-archived.git",
                "primaryLanguage" => {"name" => "Ruby"},
                "parent" => nil,
                "object" => {"entries" => [{"name" => "old.gemspec"}]}
              }
            ]
          }
        }
      }
    end

    it "auto-clones gems, prompts on ambiguous forks/non-gems, updates family.yml only for gems, and excludes rejected repos" do
      Dir.mktmpdir("cloner-org") do |base|
        family_root = File.join(base, "demo-org")
        config_path = File.join(family_root, ".kettle", "family.yml")
        FileUtils.mkdir_p(File.dirname(config_path))
        write_gemspec(File.join(family_root, "alpha"), "alpha")
        FileUtils.mkdir_p(File.join(family_root, ".github"))
        File.write(config_path, <<~YAML)
          family:
            name: demo-org
            mode: sibling_repos
          members:
            roots:
              - alpha
          release:
            graph_contract: registry_only
            waves:
              - [alpha]
        YAML

        gh_stub = ->(_query, _vars) { [graphql_payload, []] }
        git_stub = lambda do |args, _chdir|
          if args == %w[rev-parse --is-inside-work-tree]
            ["false\n", "", fail_status]
          elsif args.first == "clone"
            dest = args[2]
            repo = File.basename(dest)
            case repo
            when "beta"
              write_gemspec(dest, "beta", dep: "alpha")
            when "legit-fork"
              write_gemspec(dest, "legit-fork")
            when "docs-site"
              FileUtils.mkdir_p(dest)
              File.write(File.join(dest, "index.html"), "<h1>Docs</h1>\n")
            end
            ["", "", ok_status]
          else
            ["", "", fail_status]
          end
        end

        # Ambiguous order: legit-fork (y), temp-fork (e -> exclude), docs-site (y -> non-gem, cloned but not a member)
        prompt_in = StringIO.new("y\ne\ny\n")
        prompt_out = StringIO.new

        result = described_class.new(
          cwd: family_root,
          org: "demo-org",
          from_org: true,
          interactive: true,
          execute: true,
          jobs: 1,
          input: prompt_in,
          output: prompt_out,
          gh: gh_stub,
          git: git_stub
        ).run

        expect(result).to be_ok
        expect(result.entries.map(&:name)).to eq(%w[beta legit-fork docs-site])
        expect(result.skipped.map(&:name)).to include(".github", "alpha", "old-archived")
        expect(prompt_out.string).to include("legit-fork (fork of upstream/orig")
        expect(prompt_out.string).to include("docs-site (no gemspec")

        parsed = YAML.safe_load_file(config_path)
        expect(parsed.dig("members", "roots")).to eq(%w[alpha beta legit-fork])
        expect(parsed.dig("members", "roots")).not_to include("docs-site")
        expect(parsed.dig("members", "exclude")).to eq(%w[temp-fork])
        expect(parsed.dig("release", "waves")).to eq([%w[alpha legit-fork], %w[beta]])
      end
    end
  end

  describe "CLI integration" do
    it "plans a manifest clone in --json mode via kettle-family clone" do
      Dir.mktmpdir("cloner-cli") do |dir|
        family_root = File.join(dir, "demo-org")
        FileUtils.mkdir_p(File.join(family_root, ".kettle"))
        File.write(File.join(family_root, ".kettle", "family.yml"), <<~YAML)
          family:
            name: demo-org
            mode: sibling_repos
          members:
            roots:
              - alpha
        YAML

        out = StringIO.new
        err = StringIO.new
        status = Kettle::Family::CLI.call(["clone", "--dir", family_root, "--org", "demo-org", "--json"], out: out, err: err)

        expect(status).to eq(0), "stderr: #{err.string}"
        report = JSON.parse(out.string)
        expect(report["command"]).to eq("clone")
        expect(report["mode"]).to eq("manifest")
        expect(report["entries"].map { |e| e["name"] }).to eq(%w[.github alpha])
      end
    end
  end
end
