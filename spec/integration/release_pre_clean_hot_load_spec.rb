# frozen_string_literal: true

require "tmpdir"

# Guarded so appraisals that omit gem_mine skip these specs instead of erroring.
begin
  require "gem_mine"
rescue LoadError
  nil
end

# Hot-load coverage for ReleasePreClean (issues #137, #140).
#
# An unreleased gem the running process has activated must be hot-loaded
# (every library file required up front) before it is uninstalled, because
# its lazily loaded code is gone from disk afterwards. These specs install
# REAL multi-file gems into an isolated GEM_HOME with GemMine and activate
# them in this process, so `Gem.loaded_specs` and `full_require_paths` are the
# real RubyGems objects rather than doubles. Only the registry is stubbed.
RSpec.describe Kettle::Family::ReleasePreClean, "hot-loading running gems", :allow_real_gem_install do # installs into an isolated GEM_HOME
  before do
    skip "gem_mine is not available" unless defined?(GemMine::Scaffold)
  end

  around do |example|
    Dir.mktmpdir("kettle-family-gem-home-") do |gem_home|
      Dir.mktmpdir("kettle-family-gem-builds-") do |builds|
        @gem_home = gem_home
        @builds = builds
        @activated = []
        example.run
      ensure
        deactivate_fixtures
      end
    end
  end

  # A gem with lazily loaded library code, files hot-loading must skip
  # (tasks.rb and rakelib/ have side effects), and optionally a broken file.
  def install_running_fixture(name, version, broken: false)
    namespace = name.split("_").map(&:capitalize).join
    files = {
      "lib/#{name}.rb" => "module #{namespace}; end\n",
      "lib/#{name}/lazy.rb" => "module #{namespace}; LAZY = true; end\n",
      "lib/#{name}/tasks.rb" => "raise 'tasks.rb must not be hot-loaded'\n",
      "lib/#{name}/rakelib/x.rb" => "raise 'rakelib must not be hot-loaded'\n"
    }
    files["lib/#{name}/broken.rb"] = "raise 'broken'\n" if broken
    install_fixture(name, version, files: files)
  end

  def install_fixture(name, version, files: {})
    GemMine.scaffold(name, root: File.join(@builds, "#{name}-#{version}"), version: version, gem_home: @gem_home, files: files)
  end

  # Activates the installed fixture in this process, as a running tool would
  # be, without requiring any of its files.
  def activate_fixture(name, version)
    spec = Gem::Specification.load(File.join(@gem_home, "specifications", "#{name}-#{version}.gemspec"))
    Gem.loaded_specs[name] = spec
    $LOAD_PATH.unshift(*spec.full_require_paths)
    @activated << spec
    spec
  end

  def deactivate_fixtures
    @activated.each do |spec|
      Gem.loaded_specs.delete(spec.name)
      spec.full_require_paths.each { |path| $LOAD_PATH.delete(path) }
    end
  end

  def with_fixture_gem_home
    allow(Gem).to receive(:path).and_return([@gem_home])
    allow(Gem::Specification).to receive(:dirs).and_return([File.join(@gem_home, "specifications")])
    yield
  end

  def with_registry(published)
    allow(Kettle::Dev::RubyGemsVersions).to receive(:published_version_numbers) do |name, **|
      published[name]
    end
  end

  def member_for(name, version)
    Kettle::Family::Member.new(
      name: name,
      root: File.join(@builds, "#{name}-#{version}"),
      gemspec_path: nil,
      version_file: nil,
      version: version,
      dependencies: []
    )
  end

  def installed
    Dir.glob(File.join(@gem_home, "specifications", "*.gemspec")).map { |path| File.basename(path, ".gemspec") }.sort
  end

  # gem uninstall resolves its target from GEM_HOME/GEM_PATH, which
  # CommandRunner's unbundled environment drops; point it at the fixture home.
  def isolated_runner
    gem_home = @gem_home
    Class.new(Kettle::Family::CommandRunner) do
      define_method(:call) do |**kwargs|
        super(**kwargs.merge(env: (kwargs[:env] || {}).merge("GEM_HOME" => gem_home, "GEM_PATH" => gem_home)))
      end
    end.new(execute: true)
  end

  it "hot-loads a running unreleased gem, then uninstalls it" do
    install_running_fixture("hotmine_ok", "1.0.1")
    activate_fixture("hotmine_ok", "1.0.1")
    with_registry("hotmine_ok" => ["1.0.0"])

    results = with_fixture_gem_home do
      described_class.new(config: nil, members: [member_for("hotmine_ok", "1.0.1")], execute: true, runner: isolated_runner).results
    end

    expect(installed).to be_empty
    expect(defined?(HotmineOk::LAZY)).to eq("constant")
    expect(results.map(&:command)).to eq([%w[gem uninstall hotmine_ok:1.0.1 --executables]])
    expect(results).to all(be_ok)
  end

  it "keeps a running gem that cannot be hot-loaded and says how to remove it" do
    install_running_fixture("hotmine_broken", "1.0.1", broken: true)
    activate_fixture("hotmine_broken", "1.0.1")
    with_registry("hotmine_broken" => ["1.0.0"])

    results = nil
    expect {
      results = with_fixture_gem_home do
        described_class.new(config: nil, members: [member_for("hotmine_broken", "1.0.1")], execute: true, runner: isolated_runner).results
      end
    }.to output(/could not hot-load hotmine_broken/).to_stderr

    expect(installed).to eq(["hotmine_broken-1.0.1"])
    expect(results.length).to eq(1)
    expect(results.first).to be_ok
    expect(results.first.reason).to include("warning", "hotmine_broken 1.0.1")
    expect(results.first.stdout).to include("could not be hot-loaded", "gem uninstall hotmine_broken:1.0.1 --executables")
  end

  it "uninstalls a hot-loaded running gem in the same batch as the other candidates" do
    install_running_fixture("hotmine_batch", "1.0.1")
    install_fixture("hotmine_idle", "2.0.0")
    activate_fixture("hotmine_batch", "1.0.1")
    with_registry("hotmine_batch" => ["1.0.0"], "hotmine_idle" => ["1.0.0"])
    members = [member_for("hotmine_batch", "1.0.1"), member_for("hotmine_idle", "2.0.0")]

    results = with_fixture_gem_home do
      described_class.new(config: nil, members: members, execute: true, runner: isolated_runner).results
    end

    expect(installed).to be_empty
    expect(results.map(&:command)).to eq([%w[gem uninstall hotmine_idle:2.0.0 hotmine_batch:1.0.1 --executables]])
    expect(results).to all(be_ok)
  end
end
