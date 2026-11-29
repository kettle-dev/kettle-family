# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Kettle::Family::GitRoots do
  around do |example|
    Dir.mktmpdir("kettle-family-git-roots") do |dir|
      @tmpdir = File.realpath(dir)
      example.run
    end
  end

  after { described_class.clear_cache! }

  def member(name)
    root = File.join(@tmpdir, name)
    FileUtils.mkdir_p(root)
    Kettle::Family::Member.new(name: File.basename(name), root: root)
  end

  it "groups members that share a git root and keeps separate repos apart" do
    system("git", "init", "-q", File.join(@tmpdir, "mono"), exception: true)
    system("git", "init", "-q", File.join(@tmpdir, "solo"), exception: true)
    members = [member("mono/a"), member("mono/b"), member("solo")]

    groups = described_class.group(members)

    expect(groups.values.map { |group| group.map(&:name) }).to eq([%w[a b], %w[solo]])
    expect(described_class.unique(members).map(&:name)).to eq(%w[a solo])
  end

  it "reports whether a path is inside a git work tree" do
    system("git", "init", "-q", File.join(@tmpdir, "repo"), exception: true)
    FileUtils.mkdir_p(File.join(@tmpdir, "plain"))

    expect(described_class.repository?(File.join(@tmpdir, "repo"))).to be(true)
    expect(described_class.repository?(File.join(@tmpdir, "plain"))).to be(false)
    expect(described_class.repository?(File.join(@tmpdir, "missing"))).to be(false)
  end

  it "falls back to the expanded path outside a git work tree" do
    expect(described_class.root_for(File.join(@tmpdir, "nowhere"))).to eq(File.join(@tmpdir, "nowhere"))
  end
end
