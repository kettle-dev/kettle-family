# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require "kettle/family/version_bump"

RSpec.describe Kettle::Family::VersionBump, :prism do
  around do |example|
    Dir.mktmpdir("kettle-family-version-bump-spec") do |dir|
      @tmpdir = dir
      example.run
    end
  end

  it "reports required changes in check mode" do
    alpha = write_gem("alpha", version: "1.0.0")

    results = described_class.new(members: [alpha], target_version: "1.1.0", mode: :check).results

    expect(results.first).not_to be_ok
    expect(results.first.reason).to eq("version changes required")
    expect(results.first.stdout).to include("1.0.0 -> 1.1.0")
    expect(results.first.stdout).to include("would update")
  end

  it "plans required changes in dry-run mode without writing" do
    alpha = write_gem("alpha", version: "1.0.0")

    results = described_class.new(members: [alpha], target_version: "1.1.0").results

    expect(results.first).to be_ok
    expect(results.first.skipped).to be(true)
    expect(File.read(alpha.version_file)).to include('VERSION = "1.0.0"')
  end

  it "updates version constants and exact family dependency pins" do
    alpha = write_gem("alpha", version: "1.0.0")
    beta = write_gem("beta", version: "1.0.0", dependencies: {"alpha" => "= 1.0.0"})

    results = described_class.new(members: [alpha, beta], target_version: "1.1.0", mode: :execute).results

    expect(results).to all(be_ok)
    expect(results.first.stdout).to include("1.0.0 -> 1.1.0")
    expect(results.first.stdout).to include("updated")
    expect(results.first.stdout).not_to include("would update")
    expect(File.read(alpha.version_file)).to include('VERSION = "1.1.0"')
    expect(File.read(beta.version_file)).to include('VERSION = "1.1.0"')
    expect(File.read(alpha.gemspec_path)).to include('spec.version = "1.1.0"')
    expect(File.read(beta.gemspec_path)).to include('spec.version = "1.1.0"')
    expect(File.read(beta.gemspec_path)).to include('"alpha", "= 1.1.0"')
  end

  it "bumps computed string versions through Prism method literals" do
    alpha = write_gem("alpha", version: "1.2.3")
    File.write(alpha.version_file, <<~RUBY)
      module Alpha
        def self.major; 1; end
        def self.minor; 2; end
        def self.patch; 3; end
        def self.to_s; [major, minor, patch].join("."); end
        VERSION = to_s
      end
    RUBY

    results = described_class.new(members: [alpha], target_version: "1.3.0", mode: :execute).results

    expect(results).to all(be_ok)
    expect(File.read(alpha.version_file)).to include("def self.major; 1; end", "def self.minor; 3; end", "def self.patch; 0; end", "VERSION = to_s")
    expect(File.read(alpha.gemspec_path)).to include('spec.version = "1.3.0"')
  end

  it "combines gemspec edits when member and discovered paths use different spellings" do
    alpha = write_gem("alpha", version: "1.0.0")
    beta = write_gem("beta", version: "1.0.0", dependencies: {"alpha" => "= 1.0.0"})
    beta.gemspec_path = File.join(File.dirname(beta.gemspec_path), ".", File.basename(beta.gemspec_path))

    results = described_class.new(members: [alpha, beta], target_version: "1.1.0", mode: :execute).results

    expect(results).to all(be_ok)
    expect(File.read(beta.gemspec_path)).to include('spec.version = "1.1.0"', '"alpha", "= 1.1.0"')
  end

  it "updates exact family development dependency pins" do
    alpha = write_gem("alpha", version: "1.0.0")
    beta = write_gem("beta", version: "1.0.0", dependencies: {"alpha" => "= 1.0.0"}, dependency_method: "add_development_dependency")

    results = described_class.new(members: [alpha, beta], target_version: "1.1.0", mode: :execute).results

    expect(results).to all(be_ok)
    expect(File.read(beta.gemspec_path)).to include('add_development_dependency "alpha", "= 1.1.0"')
  end

  it "can restrict family dependency pin targets to already released members" do
    alpha = write_gem("alpha", version: "1.0.0")
    beta = write_gem("beta", version: "1.0.0", dependencies: {"alpha" => "= 1.0.0"})

    results = described_class.new(
      members: [beta],
      target_version: "patch",
      mode: :execute,
      dependency_target_versions: {"alpha" => "1.0.1"}
    ).results

    expect(results).to all(be_ok)
    expect(File.read(alpha.version_file)).to include('VERSION = "1.0.0"')
    expect(File.read(beta.version_file)).to include('VERSION = "1.0.1"')
    expect(File.read(beta.gemspec_path)).to include('"alpha", "= 1.0.1"')
  end

  it "patch-bumps each member from its own current version" do
    alpha = write_gem("alpha", version: "1.0.0")
    beta = write_gem("beta", version: "2.3.4", dependencies: {"alpha" => "= 1.0.0"})

    results = described_class.new(members: [alpha, beta], target_version: "patch", mode: :execute).results

    expect(results).to all(be_ok)
    expect(File.read(alpha.version_file)).to include('VERSION = "1.0.1"')
    expect(File.read(beta.version_file)).to include('VERSION = "2.3.5"')
    expect(File.read(beta.gemspec_path)).to include('"alpha", "= 1.0.1"')
  end

  it "aligns an incomplete shared-version bump without incrementing the member already at the target" do
    alpha = write_gem("alpha", version: "1.0.0")
    beta = write_gem("beta", version: "1.1.0")

    results = described_class.new(
      members: [alpha, beta],
      target_version: "patch",
      shared_target_version: "1.1.0",
      mode: :execute
    ).results

    expect(results).to all(be_ok)
    expect(File.read(alpha.version_file)).to include('VERSION = "1.1.0"')
    expect(File.read(beta.version_file)).to include('VERSION = "1.1.0"')
    expect(results.last.stdout).to include("1.1.0 -> 1.1.0")
    expect(results.last.stdout).to include("no version changes needed")
  end

  it "uses the already bumped version as the shared target for a divergent family" do
    alpha = write_gem("alpha", version: "1.0.0")
    beta = write_gem("beta", version: "1.1.0")

    results = described_class.new(
      members: [alpha, beta],
      target_version: "patch",
      shared_target_version: "1.1.0",
      mode: :check
    ).results

    expect(results.map(&:reason)).to eq(["version changes required", nil])
  end

  it "uses the shared target only for shared-root members" do
    alpha = write_gem("alpha", version: "1.0.0")
    beta = write_gem("beta", version: "1.1.0")

    results = described_class.new(
      members: [alpha, beta],
      target_version: "patch",
      shared_target_version: "1.1.0",
      shared_member_names: ["alpha"],
      mode: :execute
    ).results

    expect(results).to all(be_ok)
    expect(File.read(alpha.version_file)).to include('VERSION = "1.1.0"')
    expect(File.read(beta.version_file)).to include('VERSION = "1.1.1"')
  end

  it "supports minor, major, and prerelease bump targets" do
    minor = write_gem("minor", version: "1.2.3")
    major = write_gem("major", version: "1.2.3")
    prerelease = write_gem("prerelease", version: "1.2.3.rc1")

    described_class.new(members: [minor], target_version: "minor", mode: :execute).results
    described_class.new(members: [major], target_version: "major", mode: :execute).results
    described_class.new(members: [prerelease], target_version: "pre", mode: :execute).results

    expect(File.read(minor.version_file)).to include('VERSION = "1.3.0"')
    expect(File.read(major.version_file)).to include('VERSION = "2.0.0"')
    expect(File.read(prerelease.version_file)).to include('VERSION = "1.2.3.rc2"')
  end

  it "patch-bumps prerelease versions to their matching full release" do
    alpha = write_gem("alpha", version: "1.0.0.rc1")
    beta = write_gem("beta", version: "3.0.pre", dependencies: {"alpha" => "= 1.0.0.rc1"})

    results = described_class.new(members: [alpha, beta], target_version: "patch", mode: :execute).results

    expect(results).to all(be_ok)
    expect(File.read(alpha.version_file)).to include('VERSION = "1.0.0"')
    expect(File.read(beta.version_file)).to include('VERSION = "3.0.0"')
    expect(File.read(beta.gemspec_path)).to include('"alpha", "= 1.0.0"')
  end

  it "enforces --from versions" do
    alpha = write_gem("alpha", version: "1.0.0")

    expect { described_class.new(members: [alpha], target_version: "1.1.0", from_version: "0.9.0").results }
      .to raise_error(Kettle::Family::Error, /not --from/)
  end

  it "leaves non-exact family dependency requirements unchanged when still satisfied" do
    alpha = write_gem("alpha", version: "1.0.0")
    beta = write_gem("beta", version: "1.0.0", dependencies: {"alpha" => "~> 1.0"})

    results = described_class.new(members: [alpha, beta], target_version: "1.1.0", mode: :execute).results

    expect(results).to all(be_ok)
    expect(File.read(beta.version_file)).to include('VERSION = "1.1.0"')
    expect(File.read(beta.gemspec_path)).to include('"alpha", "~> 1.0"')
  end

  it "advances pessimistic family dependency requirements when a major bump invalidates them" do
    alpha = write_gem("alpha", version: "7.1.22")
    beta = write_gem("beta", version: "7.1.45")
    File.write(beta.gemspec_path, <<~RUBY)
      Gem::Specification.new do |spec|
        spec.name = "beta"
        spec.version = "7.1.45"
        spec.summary = "beta fixture"
        spec.authors = ["Kettle Family Spec"]
        spec.add_dependency("alpha", "~> 7.1", ">= 7.1.8")
      end
    RUBY

    results = described_class.new(members: [alpha, beta], target_version: "major", mode: :execute).results

    expect(results).to all(be_ok)
    expect(File.read(alpha.version_file)).to include('VERSION = "8.0.0"')
    expect(File.read(beta.version_file)).to include('VERSION = "8.0.0"')
    expect(File.read(beta.gemspec_path)).to include('spec.add_dependency("alpha", "~> 8.0")')
  end

  it "accepts same-version family dependencies that use spec.version interpolation" do
    alpha = write_gem("alpha", version: "1.0.0")
    beta = write_gem("beta", version: "1.0.0", dependencies: {"alpha" => :spec_version})

    results = described_class.new(members: [alpha, beta], target_version: "minor", mode: :execute).results

    expect(results).to all(be_ok)
    expect(File.read(alpha.version_file)).to include('VERSION = "1.1.0"')
    expect(File.read(beta.version_file)).to include('VERSION = "1.1.0"')
    expect(File.read(beta.gemspec_path)).to include("\"alpha\", \"= \#{spec.version}\"")
  end

  it "rejects spec.version family dependency interpolation when member targets differ" do
    alpha = write_gem("alpha", version: "1.0.0")
    beta = write_gem("beta", version: "2.0.0", dependencies: {"alpha" => :spec_version})

    expect { described_class.new(members: [alpha, beta], target_version: "patch", mode: :execute).results }
      .to raise_error(Kettle::Family::Error, /dynamic family dependency "alpha"/)
  end

  it "rejects invalid target versions" do
    alpha = write_gem("alpha", version: "1.0.0")

    expect { described_class.new(members: [alpha], target_version: "not a version").results }
      .to raise_error(Kettle::Family::Error, /invalid version/)
  end

  def write_gem(name, version:, dependencies: {}, dependency_method: "add_dependency")
    root = File.join(@tmpdir, name)
    FileUtils.mkdir_p(File.join(root, "lib", name.tr("-", "_")))
    version_file = File.join(root, "lib", name.tr("-", "_"), "version.rb")
    File.write(version_file, <<~RUBY)
      module #{camelize(name)}
        VERSION = "#{version}"
      end
    RUBY
    dependency_lines = dependencies.map do |dependency, requirement|
      if requirement == :spec_version
        %(  spec.#{dependency_method} "#{dependency}", "= \#{spec.version}")
      else
        %(  spec.#{dependency_method} "#{dependency}", "#{requirement}")
      end
    end
    gemspec_path = File.join(root, "#{name}.gemspec")
    File.write(gemspec_path, <<~RUBY)
      Gem::Specification.new do |spec|
        spec.name = "#{name}"
        spec.version = "#{version}"
        spec.summary = "#{name} fixture"
        spec.authors = ["Kettle Family Spec"]
      #{dependency_lines.join("\n")}
      end
    RUBY
    Kettle::Family::Member.new(
      name: name,
      root: root,
      gemspec_path: gemspec_path,
      version_file: version_file,
      version: version,
      dependencies: dependencies.keys
    )
  end

  def camelize(name)
    name.split("-").map(&:capitalize).join
  end
end
