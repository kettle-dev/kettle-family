# frozen_string_literal: true

RSpec.describe Kettle::Family::RootSync do
  around do |example|
    Dir.mktmpdir("kettle-family-root-sync") do |dir|
      @root = dir
      # Default: .github is the org repo checkout (its own git repository).
      FileUtils.mkdir_p(File.join(@root, ".github", ".git"))
      example.run
    end
  end

  def without_checkout!
    FileUtils.rm_rf(File.join(@root, ".github", ".git"))
  end

  def write_github(rel, content, mode: 0o644)
    path = File.join(@root, ".github", rel)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    File.chmod(mode, path)
    path
  end

  it "syncs the canonical files from .github to the family root" do
    write_github("mise.toml", "[tools]\n")
    write_github("mise-family.tasks.toml", "[tasks.x]\n")
    write_github("Gemfile", "source \"https://gem.coop\"\n")

    results = described_class.new(root: @root).run

    expect(results.map(&:first).uniq).to eq([:synced])
    expect(results.map(&:last)).to eq(["mise.toml", "mise-family.tasks.toml", "Gemfile"])
    expect(File.read(File.join(@root, "mise.toml"))).to eq("[tools]\n")
    expect(File.read(File.join(@root, "mise-family.tasks.toml"))).to eq("[tasks.x]\n")
    expect(File.read(File.join(@root, "Gemfile"))).to eq("source \"https://gem.coop\"\n")
  end

  it "never syncs .kettle/family.yml (read natively from the canonical .github copy)" do
    write_github(".kettle/family.yml", "family:\n  name: fam\n")

    results = described_class.new(root: @root).run

    expect(results).to be_empty
    expect(File.exist?(File.join(@root, ".kettle", "family.yml"))).to be(false)
  end

  it "syncs bin scripts except the wrapper, preserving executable mode" do
    write_github("bin/kettle-family", "#!/usr/bin/env ruby\n", mode: 0o755)
    write_github("bin/sync-family-root", "#!/usr/bin/env bash\n", mode: 0o755)

    described_class.new(root: @root).run

    synced = File.join(@root, "bin", "kettle-family")
    expect(File.file?(synced)).to be(true)
    expect(File.executable?(synced)).to be(true)
    expect(File.exist?(File.join(@root, "bin", "sync-family-root"))).to be(false)
  end

  it "never syncs .kettle/sponsors.yml to the root" do
    write_github(".kettle/sponsors.yml", "sponsors: []\n")

    results = described_class.new(root: @root).run

    expect(results).to be_empty
    expect(File.exist?(File.join(@root, ".kettle", "sponsors.yml"))).to be(false)
  end

  it "skips files absent from the .github checkout" do
    write_github("mise.toml", "[tools]\n")

    results = described_class.new(root: @root).run

    expect(results).to eq([[:synced, "mise.toml"]])
  end

  it "reports ok and drift in check mode without writing" do
    write_github("mise.toml", "[tools]\n")
    write_github("Gemfile", "source \"https://gem.coop\"\n")
    File.write(File.join(@root, "mise.toml"), "[tools]\n")
    File.write(File.join(@root, "Gemfile"), "source \"https://rubygems.org\"\n")

    results = described_class.new(root: @root).run(check: true)

    expect(results).to contain_exactly([:ok, "mise.toml"], [:drift, "Gemfile"])
    expect(File.read(File.join(@root, "Gemfile"))).to eq("source \"https://rubygems.org\"\n")
  end

  it "reports drift in check mode when the root copy is missing" do
    write_github("mise.toml", "[tools]\n")

    results = described_class.new(root: @root).run(check: true)

    expect(results).to eq([[:drift, "mise.toml"]])
  end

  it "syncs nothing when .github is not its own git checkout (monorepo in-repo .github)" do
    without_checkout!
    write_github("mise.toml", "[tools]\n")

    results = described_class.new(root: @root).run

    expect(results).to be_empty
    expect(File.exist?(File.join(@root, "mise.toml"))).to be(false)
  end
end
