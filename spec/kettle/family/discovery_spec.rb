# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Kettle::Family::Discovery do
  around do |example|
    Dir.mktmpdir("kettle-family-spec") do |dir|
      @tmpdir = dir
      example.run
    end
  end

  it "discovers gemspecs and orders family dependencies first" do
    write_gem("alpha")
    write_gem("beta", dependencies: ["alpha"])

    config = Kettle::Family::Config.load(root: @tmpdir)
    members = described_class.new(config: config).members
    ordered = Kettle::Family::Orderer.new(members: members).ordered

    expect(ordered.map(&:name)).to eq(%w[alpha beta])
  end

  it "normalizes Windows separators in filesystem glob patterns" do
    write_gem("alpha")
    windows_root = @tmpdir.tr("/", "\\")

    expect(Kettle::Family::Paths.glob(windows_root, "*", "*.gemspec").map { |path| File.basename(path) }).to eq(["alpha.gemspec"])
  end

  it "serializes legacy gemspec evaluation while concurrent discovery continues" do
    root = write_gem("alpha")
    gemspec = File.join(root, "alpha.gemspec")
    File.write(gemspec, "sleep 0.05\n#{File.read(gemspec)}")
    config = Kettle::Family::Config.load(root: @tmpdir)

    discoveries = 2.times.map { Thread.new { described_class.new(config: config).members.map(&:name) } } # rubocop:disable ThreadSafety/NewThread -- the spec exercises concurrent discovery

    expect(discoveries.map(&:value)).to eq([%w[alpha], %w[alpha]])
  end

  it "ignores development dependencies for family ordering" do
    write_gem("alpha")
    write_gem("beta", development_dependencies: ["alpha"])

    config = Kettle::Family::Config.load(root: @tmpdir)
    member = described_class.new(config: config).members.find { |candidate| candidate.name == "beta" }

    expect(member.dependencies).to be_empty
  end

  it "does not call configured but unselected roots unlisted members" do
    write_gem("alpha")
    write_gem("beta")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), {"members" => {"roots" => %w[alpha beta]}}.to_yaml)
    discovery = described_class.new(config: Kettle::Family::Config.load(root: @tmpdir), release_dependency_member_names: ["alpha"])

    discovery.members

    expect(discovery.warnings).to be_empty
  end

  it "evaluates a configured and discovered gemspec only once per inspection" do
    root = write_gem("alpha")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), {"members" => {"roots" => ["alpha"]}}.to_yaml)
    discovery = described_class.new(config: Kettle::Family::Config.load(root: @tmpdir))
    allow(discovery).to receive(:load_gemspec).and_call_original

    expect(discovery.members.map(&:name)).to eq(["alpha"])
    expect(discovery).to have_received(:load_gemspec).with(File.join(root, "alpha.gemspec")).once
  end

  it "includes development dependencies in release dependency metadata" do
    write_gem("alpha")
    write_gem("beta", development_dependencies: ["alpha"])

    config = Kettle::Family::Config.load(root: @tmpdir)
    member = described_class.new(config: config).members.find { |candidate| candidate.name == "beta" }

    expect(member.dependencies).to be_empty
    expect(member.release_dependencies).to eq(["alpha"])
  end

  it "includes Gemfile and evaluated modular Gemfile dependencies in release dependency metadata" do
    write_gem("alpha")
    beta = write_gem("beta")
    FileUtils.mkdir_p(File.join(beta, "gemfiles", "modular"))
    File.write(File.join(beta, "Gemfile"), <<~RUBY)
      source "https://gem.coop"
      gemspec
      eval_gemfile "gemfiles/modular/coverage.gemfile"
    RUBY
    File.write(File.join(beta, "gemfiles", "modular", "coverage.gemfile"), <<~RUBY)
      platform :mri do
        gem "alpha", "~> 1.0", ">= 1.0.0", require: false
      end
    RUBY

    config = Kettle::Family::Config.load(root: @tmpdir)
    member = described_class.new(config: config).members.find { |candidate| candidate.name == "beta" }

    expect(member.dependencies).to be_empty
    expect(member.release_dependencies).to eq(["alpha"])
  end

  it "does not parse unrelated Gemfiles for an explicit member-only selection" do
    write_gem("alpha")
    beta = write_gem("beta")
    File.write(File.join(beta, "Gemfile"), "gem \")\n")

    config = Kettle::Family::Config.load(root: @tmpdir)
    members = described_class.new(config: config, release_dependency_member_names: ["alpha"]).members

    expect(members.map(&:name)).to eq(%w[alpha beta])
    expect(members.find { |member| member.name == "beta" }.release_dependencies).to be_empty
  end

  it "does not evaluate unrelated configured gemspecs for an explicit member-only selection" do
    write_gem("alpha")
    beta = write_gem("beta")
    File.write(File.join(beta, "beta.gemspec"), "Gem::Specification.new do |spec|\n<<<<<<< broken\n")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      members:
        discover: false
        roots:
          - alpha
          - beta
    YAML

    config = Kettle::Family::Config.load(root: @tmpdir)
    members = described_class.new(config: config, release_dependency_member_names: ["alpha"]).members

    expect(members.map(&:name)).to eq(["alpha"])
  end

  it "applies selection after ordering" do
    write_gem("alpha")
    write_gem("beta", dependencies: ["alpha"])
    write_gem("gamma", dependencies: ["beta"])

    config = Kettle::Family::Config.load(root: @tmpdir)
    members = described_class.new(config: config).members
    ordered = Kettle::Family::Orderer.new(members: members).ordered
    selected = Kettle::Family::Selection.new(members: ordered).apply(start_at: "beta")

    expect(selected.map(&:name)).to eq(%w[beta gamma])
  end

  it "loads explicit members without discovery" do
    write_gem("alpha")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      members:
        discover: false
        explicit:
          - root: alpha
    YAML

    config = Kettle::Family::Config.load(root: @tmpdir)
    members = described_class.new(config: config).members

    expect(members.map(&:name)).to eq(["alpha"])
  end

  it "loads configured root members when discovery is disabled" do
    write_gem("alpha")
    write_gem("beta")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      members:
        discover: false
        roots:
          - alpha
    YAML

    config = Kettle::Family::Config.load(root: @tmpdir)
    discovery = described_class.new(config: config)

    expect(discovery.members.map(&:name)).to eq(["alpha"])
    expect(discovery.warnings).to be_empty
  end

  it "adds unlisted discovered members and records warnings when roots are configured" do
    write_gem("alpha")
    write_gem("beta")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      members:
        roots:
          - alpha
    YAML

    config = Kettle::Family::Config.load(root: @tmpdir)
    discovery = described_class.new(config: config)

    expect(discovery.members.map(&:name)).to eq(%w[alpha beta])
    expect(discovery.warnings).to contain_exactly(
      include(
        "kind" => "unlisted_discovered_member",
        "member" => "beta",
        "message" => "discovered family member beta is not listed in members.roots or members.explicit"
      )
    )
  end

  it "loads explicit member gemspec paths" do
    root = File.join(@tmpdir, "alpha")
    FileUtils.mkdir_p(root)
    write_gemspec(root, "custom")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      members:
        discover: false
        explicit:
          - root: alpha
            gemspec: custom.gemspec
    YAML

    config = Kettle::Family::Config.load(root: @tmpdir)
    members = described_class.new(config: config).members

    expect(members.map(&:name)).to eq(["custom"])
  end

  it "captures version, Ruby floor, license, and author metadata from gemspecs" do
    root = File.join(@tmpdir, "alpha")
    FileUtils.mkdir_p(root)
    File.write(File.join(root, "alpha.gemspec"), <<~RUBY)
      Gem::Specification.new do |spec|
        spec.name = "alpha"
        spec.version = "1.2.3"
        spec.required_ruby_version = ">= 3.2"
        spec.licenses = ["MIT"]
        spec.authors = ["Example Author"]
      end
    RUBY

    config = Kettle::Family::Config.load(root: @tmpdir)
    member = described_class.new(config: config).members.fetch(0)

    expect(member.version).to eq("1.2.3")
    expect(member.required_ruby_version).to eq(">= 3.2")
    expect(member.licenses).to eq(["MIT"])
    expect(member.authors).to eq(["Example Author"])
    expect(member.to_h).to include(
      "required_ruby_version" => ">= 3.2",
      "licenses" => ["MIT"],
      "authors" => ["Example Author"]
    )
  end

  it "rejects explicit members without gemspecs" do
    FileUtils.mkdir_p(File.join(@tmpdir, "empty"))
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      members:
        discover: false
        explicit:
          - root: empty
    YAML

    config = Kettle::Family::Config.load(root: @tmpdir)

    expect { described_class.new(config: config).members }
      .to raise_error(Kettle::Family::Error, /no gemspec found/)
  end

  it "rejects explicit members with ambiguous gemspecs" do
    root = File.join(@tmpdir, "ambiguous")
    FileUtils.mkdir_p(root)
    write_gemspec(root, "alpha")
    write_gemspec(root, "beta")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      members:
        discover: false
        explicit:
          - root: ambiguous
    YAML

    config = Kettle::Family::Config.load(root: @tmpdir)

    expect { described_class.new(config: config).members }
      .to raise_error(Kettle::Family::Error, /multiple gemspecs/)
  end

  it "rejects duplicate member names from different roots" do
    write_gem("alpha")
    other = File.join(@tmpdir, "other-alpha")
    FileUtils.mkdir_p(other)
    write_gemspec(other, "alpha")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      members:
        explicit:
          - root: other-alpha
    YAML

    config = Kettle::Family::Config.load(root: @tmpdir)

    expect { described_class.new(config: config).members }
      .to raise_error(Kettle::Family::Error) { |error|
        expect(error.message).to include('duplicate family member "alpha"')
        expect(error.message).to include(File.join(@tmpdir, "alpha", "alpha.gemspec"))
        expect(error.message).to include(File.join(other, "alpha.gemspec"))
        expect(error.message).to include("members.exclude")
        expect(error.message).to include("members.discover: false")
      }
  end

  it "excludes discovered gemspecs with configured glob patterns before loading members" do
    write_gem("alpha")
    write_gem("beta")
    write_gemspec(File.join(@tmpdir, "beta", "custom", "fixture"), "alpha")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      members:
        exclude:
          - "**/custom/**"
    YAML

    config = Kettle::Family::Config.load(root: @tmpdir)
    members = described_class.new(config: config).members

    expect(members.map(&:name)).to eq(%w[alpha beta])
  end

  it "excludes default test fixture gemspecs before loading members" do
    write_gem("alpha")
    write_gem("beta")
    write_gemspec(File.join(@tmpdir, "beta", "spec", "support", "fixtures"), "alpha")

    config = Kettle::Family::Config.load(root: @tmpdir)
    members = described_class.new(config: config).members

    expect(members.map(&:name)).to eq(%w[alpha beta])
  end

  it "excludes default benchmark fixture gemspecs before loading members" do
    write_gem("alpha")
    write_gem("beta")
    write_gemspec(File.join(@tmpdir, "beta", "benchmarks", "fixtures", "skeleton"), "skeleton")

    config = Kettle::Family::Config.load(root: @tmpdir)
    members = described_class.new(config: config).members

    expect(members.map(&:name)).to eq(%w[alpha beta])
  end

  it "excludes default top-level vendored gemspecs before loading members" do
    write_gem("alpha")
    write_gemspec(File.join(@tmpdir, "vendor", "fixture"), "vendored")

    config = Kettle::Family::Config.load(root: @tmpdir)
    members = described_class.new(config: config).members

    expect(members.map(&:name)).to eq(["alpha"])
  end

  it "does not discover gems nested inside a member root" do
    write_gem("alpha")
    write_gemspec(File.join(@tmpdir, "alpha", "fwd", "alpha2"), "alpha2")
    write_gemspec(File.join(@tmpdir, "alpha", "examples", "demo"), "demo")

    config = Kettle::Family::Config.load(root: @tmpdir)
    members = described_class.new(config: config).members

    expect(members.map(&:name)).to eq(["alpha"])
  end

  it "still discovers members below a discovery root that has its own gemspec" do
    write_gemspec(@tmpdir, "umbrella")
    write_gemspec(File.join(@tmpdir, "gems", "alpha"), "alpha")

    config = Kettle::Family::Config.load(root: @tmpdir)
    members = described_class.new(config: config).members

    expect(members.map(&:name)).to eq(%w[alpha umbrella])
  end

  it "never treats a kettle-fwd wrapper as a member" do
    write_gem("alpha")
    wrapper = File.join(@tmpdir, "alpha2")
    write_gemspec(wrapper, "alpha2")
    FileUtils.mkdir_p(File.join(wrapper, ".kettle"))
    File.write(File.join(wrapper, ".kettle", "fwd.yml"), "fwd_gem: alpha2\ncanonical_gem: alpha\n")

    config = Kettle::Family::Config.load(root: @tmpdir)
    members = described_class.new(config: config).members

    expect(members.map(&:name)).to eq(["alpha"])
  end

  it "prunes scratch directories and batches git check-ignore into one subprocess" do
    write_gem("alpha")
    write_gem("beta")
    write_gemspec(File.join(@tmpdir, "alpha", "tmp", "scratch"), "scratch")
    config = Kettle::Family::Config.load(root: @tmpdir)
    check_ignore_calls = 0
    allow(Open3).to receive(:capture3).and_wrap_original do |original, *args, **kwargs|
      check_ignore_calls += 1 if args[0] == "git" && args[1] == "check-ignore"
      original.call(*args, **kwargs)
    end

    members = described_class.new(config: config).members

    expect(members.map(&:name)).to eq(%w[alpha beta])
    expect(check_ignore_calls).to eq(1)
  end

  it "matches discovered paths case-insensitively and across slash styles on Windows" do
    discovery = described_class.new(config: Kettle::Family::Config.load(root: @tmpdir))
    allow(Gem).to receive(:win_platform?).and_return(true)
    allow(Kettle::Family::Paths).to receive(:canonical)
      .with("C:\\Workspace\\Family\\alpha\\alpha.gemspec")
      .and_return("C:/Workspace/Family/alpha/alpha.gemspec")
    allow(Kettle::Family::Paths).to receive(:canonical)
      .with("c:/workspace/family")
      .and_return("c:/workspace/family")
    allow(Kettle::Family::Paths).to receive(:within?).and_return(true)
    allow(Kettle::Family::Paths).to receive(:same?).and_call_original
    allow(Kettle::Family::Paths).to receive(:same?)
      .with("C:/Workspace/Family", "c:/workspace/family")
      .and_return(true)

    expect(discovery.send(:relative_path, "C:\\Workspace\\Family\\alpha\\alpha.gemspec", "c:/workspace/family"))
      .to eq("alpha/alpha.gemspec")
    expect(discovery.send(:same_directory?, "C:/Workspace/Family", "c:/workspace/family"))
      .to be(true)
  end

  it "computes relative paths by filesystem ancestry" do
    write_gem("alpha")
    discovery = described_class.new(config: Kettle::Family::Config.load(root: @tmpdir))
    gemspec = File.join(@tmpdir, "alpha", "alpha.gemspec")

    expect(discovery.send(:relative_path, gemspec, @tmpdir)).to eq("alpha/alpha.gemspec")
  end

  it "matches exclusion patterns case-insensitively on Windows" do
    write_gem("alpha")
    write_gemspec(File.join(@tmpdir, "Vendor", "Fixture"), "vendored")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      members:
        exclude:
          - "vendor/**"
    YAML
    allow(Gem).to receive(:win_platform?).and_return(true)

    config = Kettle::Family::Config.load(root: @tmpdir)
    members = described_class.new(config: config).members

    expect(members.map(&:name)).to eq(["alpha"])
  end

  it "matches recursive exclusion patterns across Windows separators" do
    discovery = described_class.new(config: Kettle::Family::Config.load(root: @tmpdir))
    allow(Gem).to receive(:win_platform?).and_return(true)

    expect(discovery.send(:path_glob_match?, "**/benchmarks/**", "beta\\benchmarks\\fixtures\\skeleton\\skeleton.gemspec"))
      .to be(true)
    expect(discovery.send(:path_glob_match?, "vendor/**", "Vendor\\fixture\\vendored.gemspec"))
      .to be(true)
  end

  it "loads discovered gemspecs from their own directory" do
    root = File.join(@tmpdir, "relative-load")
    FileUtils.mkdir_p(File.join(root, "lib", "relative"))
    File.write(File.join(root, "lib", "relative", "version.rb"), <<~RUBY)
      module Relative
        VERSION = "1.0.0"
      end
    RUBY
    File.write(File.join(root, "relative-load.gemspec"), <<~RUBY)
      Kernel.load "lib/relative/version.rb"
      Gem::Specification.new do |spec|
        spec.name = "relative-load"
        spec.version = Relative::VERSION
      end
    RUBY

    config = Kettle::Family::Config.load(root: @tmpdir)
    members = described_class.new(config: config).members

    expect(members.map(&:name)).to eq(["relative-load"])
  end

  it "prefers the canonical gem-name version file over compatibility namespace version files" do
    root = File.join(@tmpdir, "stone_checksums")
    FileUtils.mkdir_p(File.join(root, "lib", "gem_checksums"))
    FileUtils.mkdir_p(File.join(root, "lib", "stone_checksums"))
    canonical = File.join(root, "lib", "stone_checksums", "version.rb")
    File.write(canonical, <<~RUBY)
      module StoneChecksums
        module Version
          VERSION = "1.0.0"
        end
      end
    RUBY
    File.write(File.join(root, "lib", "gem_checksums", "version.rb"), <<~RUBY)
      require_relative "../stone_checksums/version"
      module GemChecksums
        module Version
          VERSION = StoneChecksums::Version::VERSION
        end
      end
    RUBY
    File.write(File.join(root, "stone_checksums.gemspec"), <<~RUBY)
      Gem::Specification.new do |spec|
        spec.name = "stone_checksums"
        spec.version = "1.0.0"
        spec.summary = "stone checksums fixture"
      end
    RUBY

    config = Kettle::Family::Config.load(root: @tmpdir)
    member = described_class.new(config: config).members.fetch(0)

    expect(Kettle::Family::Paths.same?(member.version_file, canonical)).to be(true)
  end

  it "excludes gemspecs ignored by git before loading members" do
    system("git", "init", "--quiet", chdir: @tmpdir)
    write_gem("alpha")
    write_gem("beta")
    write_gemspec(File.join(@tmpdir, "beta", "tmp", "fixture"), "alpha")
    File.write(File.join(@tmpdir, ".gitignore"), "tmp/\n")

    config = Kettle::Family::Config.load(root: @tmpdir)
    members = described_class.new(config: config).members

    expect(members.map(&:name)).to eq(%w[alpha beta])
  end

  it "wraps gemspec load failures" do
    root = File.join(@tmpdir, "broken")
    FileUtils.mkdir_p(root)
    File.write(File.join(root, "broken.gemspec"), "raise 'broken gemspec'\n")

    config = Kettle::Family::Config.load(root: @tmpdir)

    expect { described_class.new(config: config).members }
      .to raise_error(Kettle::Family::Error, /could not load gemspec/)
  end

  def write_gem(name, dependencies: [], development_dependencies: [])
    root = File.join(@tmpdir, name)
    FileUtils.mkdir_p(root)
    write_gemspec(root, name, dependencies: dependencies, development_dependencies: development_dependencies)
    root
  end

  def write_gemspec(root, name, dependencies: [], development_dependencies: [])
    FileUtils.mkdir_p(root)
    dependency_lines = dependencies.map do |dependency|
      %(  spec.add_dependency "#{dependency}", "= 1.0.0")
    end
    development_dependency_lines = development_dependencies.map do |dependency|
      %(  spec.add_development_dependency "#{dependency}", "= 1.0.0")
    end
    File.write(File.join(root, "#{name}.gemspec"), <<~RUBY)
      Gem::Specification.new do |spec|
        spec.name = "#{name}"
        spec.version = "1.0.0"
        spec.summary = "#{name} fixture"
        spec.authors = ["Kettle Family Spec"]
      #{dependency_lines.join("\n")}
      #{development_dependency_lines.join("\n")}
      end
    RUBY
  end
end
