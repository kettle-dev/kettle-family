# frozen_string_literal: true

require "fileutils"
require "tmpdir"

# Independent-series members tag as "<gem>-v<version>" so they never consume
# a tag (v8.0.3) a lockstep cohort release needs (#152).
RSpec.describe Kettle::Family::ReleaseStateCheck, "#release_tag_for_version" do
  around do |example|
    Dir.mktmpdir("kettle-family-tag-namespace-spec") do |dir|
      @root = dir
      example.run
    end
  end

  let(:version_file) { File.join(@root, "lib", "jem", "version.rb") }
  let(:member) { instance_double(Kettle::Family::Member, name: "jem", root: @root, version_file: version_file) }
  let(:config) do
    instance_double(Kettle::Family::Config, independent_version_series_member?: true, release_tag_prefix_for: "jem-v")
  end
  let(:cohort_config) { instance_double(Kettle::Family::Config, independent_version_series_member?: false) }

  def git(*args)
    system("git", "-C", @root, "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false", "-c", "user.name=t", "-c", "user.email=t@example.com", *args, out: File::NULL, err: File::NULL) || raise("git #{args.join(" ")} failed")
  end

  def release(version, tag)
    FileUtils.mkdir_p(File.dirname(version_file))
    File.write(version_file, "VERSION = \"#{version}\"\n")
    git("add", "-A")
    git("commit", "-q", "-m", "release #{version}")
    git("tag", tag)
  end

  before do
    git("init", "-q", "--initial-branch=main")
  end

  def checker(cfg)
    described_class.new(members: [member], config: cfg)
  end

  it "finds the member's namespaced tag" do
    release("8.0.3", "jem-v8.0.3")

    expect(checker(config).send(:release_tag_for_version, @root, "8.0.3", member: member)).to eq("jem-v8.0.3")
  end

  it "recognizes a legacy member tag whose version file agrees" do
    release("8.0.2", "v8.0.2")

    expect(checker(config).send(:release_tag_for_version, @root, "8.0.2", member: member)).to eq("v8.0.2")
    expect(checker(config).send(:release_tag_versions, @root, member: member)).to eq([Gem::Version.new("8.0.2")])
  end

  it "does not mistake a shared cohort tag for the member's release" do
    release("8.0.1", "v8.0.1")
    FileUtils.touch(File.join(@root, "other.txt"))
    git("add", "-A")
    git("commit", "-q", "-m", "cohort")
    git("tag", "v8.0.3")

    checker = checker(config)
    expect(checker.send(:release_tag_for_version, @root, "8.0.3", member: member)).to be_nil
    expect(checker.send(:release_tag_versions, @root, member: member)).to eq([Gem::Version.new("8.0.1")])
  end

  it "prefers the namespaced tag over a colliding shared tag" do
    release("8.0.3", "v8.0.3")
    git("tag", "jem-v8.0.3")

    expect(checker(config).send(:release_tag_for_version, @root, "8.0.3", member: member)).to eq("jem-v8.0.3")
  end

  it "keeps the shared namespace for cohort members" do
    release("8.0.3", "v8.0.3")

    expect(checker(cohort_config).send(:release_tag_for_version, @root, "8.0.3", member: member)).to eq("v8.0.3")
  end

  it "keeps namespaced GitHub release tags intact" do
    expect(checker(config).send(:normalize_github_release_tag, "jem-v8.0.3\n")).to eq("jem-v8.0.3")
    expect(checker(config).send(:normalize_github_release_tag, "8.0.3")).to eq("v8.0.3")
  end
end
