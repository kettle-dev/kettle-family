# frozen_string_literal: true

require "fileutils"
require "open3"
require "tmpdir"

RSpec.describe Kettle::Family::BumpRec do
  around do |example|
    Dir.mktmpdir("kettle-family-bump-rec-spec") do |dir|
      @tmpdir = dir
      example.run
    end
  end

  let(:api_fact) { Struct.new(:kind, :symbol, :file, :line, :before, :after, :detail) }

  def fact(kind, subject = "Demo#size")
    described_class::Fact.new(kind: kind, subject: subject, where: "lib/demo.rb:2")
  end

  def git(*args)
    # A developer's own configuration may sign commits and tags.
    quiet = %w[-c commit.gpgsign=false -c tag.gpgsign=false -c user.name=spec -c user.email=spec@example.com]
    _out, err, status = Open3.capture3("git", *quiet, *args, chdir: @tmpdir)
    raise "git #{args.join(" ")}: #{err}" unless status.success?
  end

  def gemspec(ruby: ">= 3.2", dependencies: {})
    lines = dependencies.map { |name, requirements| "  spec.add_dependency(#{[name, *requirements].map(&:inspect).join(", ")})" }
    "Gem::Specification.new do |spec|\n  spec.name = \"demo\"\n  spec.required_ruby_version = #{ruby.inspect}\n#{lines.join("\n")}\nend\n"
  end

  def write(path, content)
    full = File.join(@tmpdir, path)
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, content)
  end

  # A released demo gem at `version`, tagged, with later edits in the working tree.
  def released_member(version: "1.2.3", config: "")
    write(".kettle/family.yml", config) unless config.empty?
    write("demo.gemspec", gemspec)
    write("lib/demo.rb", "class Demo\n  def size\n    1\n  end\nend\n")
    write("CHANGELOG.md", "# Changelog\n\n## [Unreleased]\n\n### Added\n\n### Fixed\n\n## [#{version}]\n\n### Added\n\n- First release\n")
    git("init", "-q")
    git("add", ".")
    git("commit", "-q", "-m", "release")
    git("tag", "v#{version}")
    Kettle::Family::Member.new(
      name: "demo", root: @tmpdir, gemspec_path: File.join(@tmpdir, "demo.gemspec"),
      version_file: File.join(@tmpdir, "lib/demo/version.rb"), version: version, dependencies: []
    )
  end

  def family_config
    Kettle::Family::Config.load(root: @tmpdir)
  end

  describe ".strategy" do
    it "defaults to strict SemVer" do
      strategy = described_class.strategy(nil)
      expect(strategy.fetch(:name)).to eq("semver")
      expect(strategy.fetch(:levels).values_at("removed", "added", "deprecated", "body_changed", "default_changed", "ruby_floor_raised"))
        .to eq(%w[major minor minor patch major major])
    end

    it "replaces single rows" do
      strategy = described_class.strategy("semver", {"value_changed" => "minor", :body_changed => :none})
      expect(strategy.fetch(:levels).values_at("value_changed", "body_changed", "removed")).to eq(%w[minor none major])
    end

    it "rejects a strategy or a level it does not know" do
      expect { described_class.strategy("calver") }.to raise_error(Kettle::Family::Error, /unknown bump strategy "calver"; known: semver, semver-pragmatic, zerover/)
      expect { described_class.strategy("semver", {"removed" => "huge"}) }.to raise_error(Kettle::Family::Error, /level for removed must be one of/)
    end
  end

  describe ".recommend" do
    it "takes the highest level among the facts" do
      level, facts = described_class.recommend([fact("body_changed"), fact("added"), fact("removed")], strategy: described_class.strategy("semver"), version: "1.2.3")
      expect(level).to eq("major")
      expect(facts.map(&:level)).to eq(%w[patch minor major])
    end

    it "recommends nothing when nothing changed" do
      expect(described_class.recommend([], strategy: described_class.strategy("semver"), version: "1.2.3").first).to eq("none")
    end

    it "treats a kind the strategy does not name as a patch" do
      expect(described_class.recommend([fact("something_new")], strategy: described_class.strategy("semver"), version: "1.2.3").first).to eq("patch")
    end

    it "does not recommend a major below 1.0.0" do
      facts = [fact("removed"), fact("added")]
      expect(described_class.recommend(facts, strategy: described_class.strategy("semver"), version: "0.4.1").last.map(&:level)).to eq(%w[minor minor])
      expect(described_class.recommend(facts, strategy: described_class.strategy("zerover"), version: "0.4.1").last.map(&:level)).to eq(%w[minor patch])
      expect(described_class.recommend(facts, strategy: described_class.strategy("zerover"), version: "1.4.1").last.map(&:level)).to eq(%w[major minor])
    end

    it "reads a raised Ruby floor and a changed default as minor when pragmatic" do
      facts = [fact("ruby_floor_raised"), fact("default_changed"), fact("signature_changed")]
      expect(described_class.recommend(facts, strategy: described_class.strategy("semver-pragmatic"), version: "1.0.0").first).to eq("minor")
      expect(described_class.recommend(facts, strategy: described_class.strategy("semver"), version: "1.0.0").first).to eq("major")
    end
  end

  describe ".gemspec_facts", :prism do
    it "reports the Ruby floor and the runtime dependencies that moved" do
      before = gemspec(ruby: ">= 3.1", dependencies: {"kept" => ["~> 1.0", ">= 1.0.2"], "raised" => ["~> 1.0"], "lowered" => [">= 2.0"], "gone" => [">= 1"]})
      after = gemspec(ruby: ">= 3.2", dependencies: {"kept" => ["~> 1.0", ">= 1.0.2"], "raised" => ["~> 1.0", ">= 1.4"], "lowered" => [">= 1.5"], "fresh" => ["~> 2.1"]})
      facts = described_class.gemspec_facts(before, after).map { |found| [found.kind, found.subject, found.detail] }
      expect(facts).to eq([
        ["ruby_floor_raised", "Ruby", "3.1 -> 3.2"],
        ["dependency_added", "fresh", "~> 2.1"],
        ["dependency_removed", "gone", nil],
        ["dependency_floor_lowered", "lowered", "2.0 -> 1.5"],
        ["dependency_floor_raised", "raised", "1.0 -> 1.4"]
      ])
    end

    it "reports nothing for the same gemspec, and ignores development dependencies" do
      before = gemspec + "Gem::Specification.new { |spec| spec.add_development_dependency(\"rake\", \"~> 13.0\") }\n"
      expect(described_class.gemspec_facts(before, gemspec)).to be_empty
    end
  end

  describe ".changelog_facts" do
    it "reports the sections of Unreleased that have an entry" do
      changelog = "# Changelog\n\n## [Unreleased]\n\n### Added\n\n- One\n- Two\n\n### Changed\n\n### Removed\n\n- Gone\n\n## [1.0.0]\n\n### Fixed\n\n- Old\n"
      expect(described_class.changelog_facts(changelog).map { |found| [found.kind, found.detail] })
        .to eq([["changelog_added", "2 entries"], ["changelog_removed", "1 entry"]])
    end

    it "reports nothing without an Unreleased section" do
      expect(described_class.changelog_facts("# Changelog\n\n## [1.0.0]\n\n### Fixed\n\n- Old\n")).to be_empty
      expect(described_class.changelog_facts(nil)).to be_empty
    end
  end

  describe "#result", :prism do
    it "compares the working tree with the last release tag" do
      member = released_member
      write("lib/demo.rb", "class Demo\n  def size(deep = false)\n    deep\n  end\nend\n")
      write("demo.gemspec", gemspec(ruby: ">= 3.3"))
      seen = nil
      analyzer = lambda do |before, after, internal|
        seen = [File.read(File.join(before, "demo.rb")), File.read(File.join(after, "demo.rb")), internal]
        [
          api_fact.new(kind: "signature_widened", symbol: "Demo#size", file: "lib/demo.rb", line: 2, before: "()", after: "(_=?)"),
          api_fact.new(kind: "value_changed", symbol: "Demo::VERSION", file: "lib/demo/version.rb", line: 3)
        ]
      end

      result = described_class.new(member: member, config: family_config, analyzer: analyzer).result

      expect(seen).to eq(["class Demo\n  def size\n    1\n  end\nend\n", "class Demo\n  def size(deep = false)\n    deep\n  end\nend\n", []])
      expect(result).to be_ok
      expect(result.phase).to eq("bump-rec")
      expect(result.stdout).to eq(<<~TEXT.chomp)
        recommend: major (1.2.3 -> 2.0.0), strategy semver, since v1.2.3
          major: 1 fact(s)
            ruby_floor_raised Ruby (gemspec)  3.2 -> 3.3
          minor: 1 fact(s)
            signature_widened Demo#size (lib/demo.rb:2)  () -> (_=?)
      TEXT
      expect(result.diagnostics).to match([hash_including(
        "type" => "bump_recommendation", "member" => "demo", "message" => "demo: major (1.2.3 -> 2.0.0)",
        "level" => "major", "next_version" => "2.0.0", "strategy" => "semver", "since" => "v1.2.3"
      )])
      expect(result.diagnostics.first.fetch("facts").map { |found| found.values_at("kind", "level") })
        .to eq([%w[signature_widened minor], %w[ruby_floor_raised major]])
    end

    it "takes the strategy, single rows and internal namespaces from the family config" do
      config = "bump:\n  rec:\n    strategy: semver-pragmatic\n    internal:\n      - Demo::Guts\n    levels:\n      signature_widened: patch\n    members:\n      demo:\n        internal:\n          - Demo::More\n"
      member = released_member(config: config)
      write("demo.gemspec", gemspec(ruby: ">= 3.3"))
      internal = nil
      analyzer = lambda do |_before, _after, names|
        internal = names
        [api_fact.new(kind: "signature_widened", symbol: "Demo#size", file: "lib/demo.rb", line: 2)]
      end

      result = described_class.new(member: member, config: family_config, analyzer: analyzer).result

      expect(internal).to eq(%w[Demo::Guts Demo::More])
      expect(result.stdout.lines.first).to eq("recommend: minor (1.2.3 -> 1.3.0), strategy semver-pragmatic, since v1.2.3\n")
      expect(result.stdout).to include("  patch: 1 fact(s)\n    signature_widened Demo#size (lib/demo.rb:2)\n")
      expect(result.stdout).to end_with("  this is a floor: changed code can call for more, a changed body may be a break")
    end

    it "lets the command line choose the strategy" do
      member = released_member(version: "0.3.0", config: "bump:\n  rec:\n    strategy: semver\n")
      analyzer = ->(*) { [api_fact.new(kind: "added", symbol: "Demo#more", file: "lib/demo.rb", line: 5)] }

      result = described_class.new(member: member, config: family_config, strategy: "zerover", analyzer: analyzer).result

      expect(result.stdout.lines.first).to eq("recommend: patch (0.3.0 -> 0.3.1), strategy zerover, since v0.3.0\n")
    end

    it "reads the Unreleased changelog entries" do
      member = released_member
      write("CHANGELOG.md", "# Changelog\n\n## [Unreleased]\n\n### Removed\n\n- The old way\n\n## [1.2.3]\n")

      result = described_class.new(member: member, config: family_config, analyzer: ->(*) { [] }).result

      expect(result.stdout).to eq("recommend: major (1.2.3 -> 2.0.0), strategy semver, since v1.2.3\n  major: 1 fact(s)\n    changelog_removed Unreleased (CHANGELOG.md)  1 entry")
    end

    it "recommends nothing when nothing changed" do
      result = described_class.new(member: released_member, config: family_config, analyzer: ->(*) { [] }).result

      expect(result.stdout).to eq("recommend: none (1.2.3 -> 1.2.3), strategy semver, since v1.2.3\n  nothing changed since v1.2.3")
    end

    it "says so when the member was never released" do
      member = released_member
      git("tag", "-d", "v1.2.3")

      result = described_class.new(member: member, config: family_config, analyzer: ->(*) { raise "not reached" }).result

      expect(result).to be_ok
      expect(result.reason).to eq("no release tag")
      expect(result.stdout).to eq("no release tag found for demo; nothing to compare with")
    end

    it "fails the member when the analyzer cannot read it" do
      analyzer = ->(*) { raise Kettle::Family::Error, "could not parse demo: before/lib/demo.rb: unexpected end" }

      result = described_class.new(member: released_member, config: family_config, analyzer: analyzer).result

      expect(result).not_to be_ok
      expect(result.stderr).to eq("could not parse demo: before/lib/demo.rb: unexpected end")
    end

    it "degrades to gemspec and changelog facts when the impact analyzer is unavailable" do
      # Holds on both sides of the ast-merge release that ships Impact.api:
      # hide_const is a no-op when the constant does not exist yet.
      hide_const("Ast::Merge::Impact")
      member = released_member
      write("demo.gemspec", gemspec(ruby: ">= 3.3"))

      result = described_class.new(member: member, config: family_config).result

      expect(result).to be_ok
      expect(result.stdout).to include("recommend: major (1.2.3 -> 2.0.0), strategy semver, since v1.2.3")
      expect(result.stdout).to include("ruby_floor_raised Ruby (gemspec)  3.2 -> 3.3")
      expect(result.stdout).to match(/note: public API analysis skipped: Ast::Merge::Impact\.api is not available in ast-merge \d/)
      expect(result.diagnostics.first.fetch("facts").map { |found| found.fetch("kind") }).to eq(["ruby_floor_raised"])
      expect(result.diagnostics.first.fetch("notes").first).to include("Impact.api is not available")
    end

    it "degrades when ast-merge cannot be loaded at all" do
      rec = described_class.new(member: released_member, config: family_config)
      allow(rec).to receive(:require).and_raise(LoadError, "cannot load such file -- ast/merge")

      result = rec.result

      expect(result).to be_ok
      expect(result.stdout).to include("note: public API analysis skipped: ast-merge/prism-merge could not be loaded")
    end

    it "uses the real impact analyzer when the installed ast-merge provides it",
      if: begin
        require "ast/merge"
        defined?(Ast::Merge::Impact) && Ast::Merge::Impact.respond_to?(:api)
      rescue LoadError
        false
      end do
      member = released_member
      write("lib/demo.rb", "class Demo\n  def size(deep = false)\n    deep\n  end\nend\n")

      result = described_class.new(member: member, config: family_config).result

      expect(result).to be_ok
      expect(result.stdout).not_to include("note: public API analysis skipped")
      expect(result.diagnostics.first.fetch("facts").map { |found| found.fetch("kind") }).to include("signature_widened")
    end
  end
end
