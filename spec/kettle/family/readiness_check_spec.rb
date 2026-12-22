# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Kettle::Family::ReadinessCheck do
  around do |example|
    Dir.mktmpdir("kettle-family-readiness-spec") do |dir|
      @tmpdir = dir
      example.run
    end
  end

  it "passes when required files and binstubs are present" do
    member = ready_member("alpha")

    result = described_class.call(member: member)

    expect(result).to be_ok
    expect(result.stdout).to eq("")
  end

  it "checks binstub presence without Unix executable bits on Windows" do
    member = ready_member("alpha")
    allow(Gem).to receive(:win_platform?).and_return(true)
    allow(File).to receive(:executable?).and_return(false)

    result = described_class.call(member: member)

    expect(result).to be_ok
  end

  it "reports missing files, missing binstubs, and local lockfile remotes" do
    root = File.join(@tmpdir, "alpha")
    FileUtils.mkdir_p(root)
    File.write(File.join(root, "Gemfile.lock"), "PATH\n  remote: ../beta\n")
    member = Kettle::Family::Member.new(name: "alpha", root: root, gemspec_path: "alpha.gemspec", version: "1.0.0", dependencies: [])

    result = described_class.call(member: member)

    expect(result).not_to be_ok
    expect(result.stdout).to include("missing required file Gemfile")
    expect(result.stdout).to include("missing executable binstub bin/rake")
    expect(result.stdout).to include("local path remote")
  end

  it "allows local lockfile remotes under an explicit allowed root" do
    local_root = File.join(@tmpdir, "local-family")
    FileUtils.mkdir_p(File.join(local_root, "beta"))
    member = ready_member("alpha")
    File.write(File.join(member.root, "Gemfile.lock"), "PATH\n  remote: #{File.join(local_root, "beta")}\n")

    result = described_class.call(member: member, allowed_local_path_roots: [local_root])

    expect(result).to be_ok
  end

  it "still rejects local lockfile remotes outside an explicit allowed root" do
    local_root = File.join(@tmpdir, "local-family")
    FileUtils.mkdir_p([File.join(local_root, "beta"), File.join(@tmpdir, "other-family", "gamma")])
    member = ready_member("alpha")
    File.write(File.join(member.root, "Gemfile.lock"), "PATH\n  remote: #{File.join(@tmpdir, "other-family", "gamma")}\n")

    result = described_class.call(member: member, allowed_local_path_roots: [local_root])

    expect(result).not_to be_ok
    expect(result.stdout).to include("local path remote")
  end

  it "recognizes Windows drive-letter lockfile remotes" do
    member = ready_member("alpha")
    File.write(File.join(member.root, "Gemfile.lock"), "PATH\n  remote: C:/workspace/other/gamma\n")

    result = described_class.call(member: member)

    expect(result).not_to be_ok
    expect(result.stdout).to include("local path remote")
  end

  it "uses configured member and root readiness requirements" do
    File.write(File.join(@tmpdir, "CHANGELOG.md"), "## [Unreleased]\n")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      check:
        required_files:
          - Gemfile
          - Rakefile
          - README.md
          - LICENSE.md
        required_bins:
          - bin/rake
        root_required_files:
          - CHANGELOG.md
        member_required_dirs:
          - docs
        readme_links:
          CHANGELOG.md: CHANGELOG.md
    YAML
    config = Kettle::Family::Config.load(root: @tmpdir)
    root = File.join(@tmpdir, "alpha")
    FileUtils.mkdir_p([File.join(root, "bin"), File.join(root, "docs")])
    %w[Gemfile Rakefile README.md LICENSE.md].each do |path|
      File.write(File.join(root, path), (path == "README.md") ? "../CHANGELOG.md\n" : "stub\n")
    end
    rake = File.join(root, "bin", "rake")
    File.write(rake, "#!/bin/sh\n")
    FileUtils.chmod("u+x", rake)
    member = Kettle::Family::Member.new(name: "alpha", root: root, gemspec_path: nil, version: "1.0.0", dependencies: [])

    result = described_class.call(member: member, config: config)

    expect(result).to be_ok
  end

  it "reports missing configured root files, member directories, and README links" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      check:
        required_files:
          - README.md
        required_bins: []
        root_required_files:
          - SECURITY.md
        member_required_dirs:
          - docs
        readme_links:
          CHANGELOG.md: CHANGELOG.md
    YAML
    config = Kettle::Family::Config.load(root: @tmpdir)
    root = File.join(@tmpdir, "alpha")
    FileUtils.mkdir_p(root)
    File.write(File.join(root, "README.md"), "# Alpha\n")
    member = Kettle::Family::Member.new(name: "alpha", root: root, version: "1.0.0", dependencies: [])

    result = described_class.call(member: member, config: config)

    expect(result).not_to be_ok
    expect(result.stdout).to include(
      "missing root required file SECURITY.md",
      "missing required directory docs",
      "README.md missing link to root CHANGELOG.md"
    )
  end

  it "ignores empty, false, and nonexistent allowed local-path roots" do
    member = ready_member("alpha")
    missing_root = File.join(@tmpdir, "missing-family")
    File.write(File.join(member.root, "Gemfile.lock"), "PATH\n  remote: ../beta\n")

    result = described_class.call(
      member: member,
      allowed_local_path_roots: [nil, "", "false", missing_root]
    )

    expect(result).not_to be_ok
    expect(result.stdout).to include("local path remote")
  end

  it "rejects tracked forbidden member directories but allows configured exceptions" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      check:
        forbidden_tracked_member_dirs:
          - generated
        forbidden_tracked_member_dirs_except:
          - beta
    YAML
    alpha = ready_member("alpha")
    beta = ready_member("beta")
    [alpha, beta].each do |member|
      FileUtils.mkdir_p(File.join(member.root, "generated"))
      File.write(File.join(member.root, "generated", "artifact"), "tracked\n")
    end
    system("git", "init", "--quiet", "--initial-branch", "main", @tmpdir, exception: true)
    system("git", "-C", @tmpdir, "add", ".", exception: true)
    config = Kettle::Family::Config.load(root: @tmpdir)

    alpha_result = described_class.call(member: alpha, config: config)
    beta_result = described_class.call(member: beta, config: config)

    expect(alpha_result.stdout).to include("forbidden tracked directory generated")
    expect(beta_result).to be_ok
  end

  it "allows an untracked forbidden member directory" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      check:
        forbidden_tracked_member_dirs:
          - generated
    YAML
    member = ready_member("alpha")
    FileUtils.mkdir_p(File.join(member.root, "generated"))
    system("git", "init", "--quiet", "--initial-branch", "main", @tmpdir, exception: true)
    config = Kettle::Family::Config.load(root: @tmpdir)

    expect(described_class.call(member: member, config: config)).to be_ok
  end

  it "reports undefined Markdown reference links in member and root READMEs" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      check:
        required_files:
          - README.md
        required_bins: []
    YAML
    File.write(File.join(@tmpdir, "README.md"), <<~MD)
      # Family

      See the [shared fixtures][structuredmerge-fixtures] and [`alpha`][defined-ref].

      [defined-ref]: https://example.com/alpha
    MD
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")
    File.write(File.join(member.root, "README.md"), <<~MD)
      # Alpha

      See [`guide`][missing-guide], [collapsed][], and [![badge][missing-img]][missing-link].
    MD

    result = described_class.call(member: member, config: config)

    expect(result).not_to be_ok
    expect(result.stdout).to include(
      "README.md has undefined reference link [missing-guide]",
      "README.md has undefined reference link [collapsed]",
      "README.md has undefined reference link [missing-img]",
      "README.md has undefined reference link [missing-link]",
      "root README.md has undefined reference link [structuredmerge-fixtures]"
    )
    expect(result.stdout).not_to include("defined-ref")
  end

  it "ignores Markdown reference syntax in code blocks and matches labels case-insensitively" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      check:
        required_files:
          - README.md
        required_bins: []
    YAML
    File.write(File.join(@tmpdir, "README.md"), <<~MD)
      # Family

      Read the [Docs][My  Ref] and ignore `[inline][nope]` and `arr[0][1]`.

      ```ruby
      matrix[0][1]
      # [fenced][nope]
      ```

      ~~~markdown
      [tilde-fenced][nope]
      ~~~

      [my ref]: https://example.com/docs
    MD
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = ready_member("alpha")

    result = described_class.call(member: member, config: config)

    expect(result).to be_ok
  end

  it "does not duplicate undefined README reference diagnostics when member root is the family root" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      check:
        required_files:
          - README.md
        required_bins: []
    YAML
    File.write(File.join(@tmpdir, "README.md"), "See [broken][missing-ref].\n")
    config = Kettle::Family::Config.load(root: @tmpdir)
    member = Kettle::Family::Member.new(name: "root", root: @tmpdir, version: "1.0.0", dependencies: [])

    result = described_class.call(member: member, config: config)

    expect(result).not_to be_ok
    expect(result.stdout.lines.map(&:strip)).to eq(["README.md has undefined reference link [missing-ref]"])
  end

  def ready_member(name)
    root = File.join(@tmpdir, name)
    FileUtils.mkdir_p(File.join(root, "bin"))
    %w[Gemfile Rakefile README.md CHANGELOG.md LICENSE.md].each do |path|
      File.write(File.join(root, path), "stub\n")
    end
    %w[bin/rake bin/rspec].each do |path|
      full_path = File.join(root, path)
      File.write(full_path, "#!/bin/sh\n")
      FileUtils.chmod("u+x", full_path)
    end
    Kettle::Family::Member.new(name: name, root: root, gemspec_path: File.join(root, "#{name}.gemspec"), version: "1.0.0", dependencies: [])
  end
end
