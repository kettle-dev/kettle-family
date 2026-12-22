# frozen_string_literal: true

RSpec.describe Kettle::Family::ConfigProject do
  around do |example|
    Dir.mktmpdir("kettle-family-config-project") do |dir|
      @tmpdir = dir
      example.run
    end
  end

  let(:root) { File.join(@tmpdir, "family") }
  let(:github) { File.join(root, ".github") }

  def git(dir, *args)
    system("git", "-C", dir, *args, out: File::NULL, err: File::NULL) || raise("git #{args.join(" ")} failed in #{dir}")
  end

  def capture(dir, *args)
    Open3.capture3("git", "-C", dir, *args).first.strip
  end

  # <root>/.github cloned from a bare origin, holding the family config and
  # root tooling, as an org .github repo does for a sibling-repo family.
  def make_config_project
    origin = File.join(@tmpdir, "github-origin.git")
    system("git", "init", "--bare", "--quiet", "--initial-branch=main", origin, exception: true)
    FileUtils.mkdir_p(root)
    system("git", "clone", "--quiet", origin, github, err: File::NULL, exception: true)
    git(github, "config", "user.email", "spec@example.test")
    git(github, "config", "user.name", "Spec")
    git(github, "switch", "--quiet", "-c", "main")
    FileUtils.mkdir_p(File.join(github, ".kettle"))
    File.write(File.join(github, ".kettle", "family.yml"), "family:\n  name: fam\n  mode: sibling_repos\n")
    File.write(File.join(github, "mise.toml"), "[env]\nFOO = \"bar\"\n")
    git(github, "add", ".")
    git(github, "commit", "--quiet", "-m", "init")
    git(github, "push", "--quiet", "-u", "origin", "main")
    origin
  end

  def workflow(command, **options)
    config = Kettle::Family::Config.load(root: root)
    Kettle::Family::Workflow.new(command: command, config: config, members: [], execute: true, **options)
  end

  it "is present only when <root>/.github is its own checkout" do
    FileUtils.mkdir_p(github)
    expect(described_class.present?(root)).to be(false)

    FileUtils.rm_rf(github)
    make_config_project
    expect(described_class.present?(root)).to be(true)
  end

  it "writes managed mise tasks into the .github checkout and syncs them to the root" do
    make_config_project

    Kettle::Family::MiseTasks.materialize_managed_suite(context: {project_root: root})

    expect(File.read(File.join(github, "mise.toml"))).to include("mise-family.tasks.toml")
    expect(File).to exist(File.join(github, "mise-family.tasks.toml"))
    expect(File.read(File.join(root, "mise.toml"))).to eq(File.read(File.join(github, "mise.toml")))
    expect(File.read(File.join(root, "mise-family.tasks.toml"))).to eq(File.read(File.join(github, "mise-family.tasks.toml")))
    # The canonical copy now carries the change, so the pre-flight sees no drift.
    expect(Kettle::Family::RootSync.new(root: root).run(check: true).map(&:first)).to all(eq(:ok))
  end

  it "pulls the .github checkout with the family and refreshes the root copies" do
    origin = make_config_project
    other = File.join(@tmpdir, "other")
    system("git", "clone", "--quiet", origin, other, err: File::NULL, exception: true)
    git(other, "config", "user.email", "spec@example.test")
    git(other, "config", "user.name", "Spec")
    File.write(File.join(other, "mise.toml"), "[env]\nFOO = \"baz\"\n")
    git(other, "commit", "--quiet", "-am", "update tooling")
    git(other, "push", "--quiet")

    results = workflow("pull").results

    expect(results).to all(be_ok)
    expect(results.map(&:phase)).to include("pull", "sync_root")
    expect(results.find { |result| result.phase == "pull" }.member_name).to eq("fam (.github)")
    expect(File.read(File.join(root, "mise.toml"))).to include("baz")
  end

  it "pushes .github commits with up" do
    origin = make_config_project
    File.write(File.join(github, "mise.toml"), "[env]\nFOO = \"local\"\n")
    git(github, "commit", "--quiet", "-am", "local tooling")

    results = workflow("up").results

    expect(results).to all(be_ok)
    expect(capture(origin, "log", "-1", "--format=%s", "main")).to eq("local tooling")
  end

  it "rebases .github onto its default branch with sync and refreshes the root copies" do
    origin = make_config_project
    other = File.join(@tmpdir, "other")
    system("git", "clone", "--quiet", origin, other, err: File::NULL, exception: true)
    git(other, "config", "user.email", "spec@example.test")
    git(other, "config", "user.name", "Spec")
    File.write(File.join(other, "mise.toml"), "[env]\nFOO = \"synced\"\n")
    git(other, "commit", "--quiet", "-am", "update tooling")
    git(other, "push", "--quiet")
    git(github, "remote", "set-head", "origin", "main")

    results = workflow("sync").results

    expect(results).to all(be_ok)
    expect(results.map(&:phase)).to include("sync", "sync_root")
    expect(File.read(File.join(root, "mise.toml"))).to include("synced")
  end

  it "includes .github in the rebase pre-flight of commands that read the family config" do
    make_config_project
    flow = workflow("bup")
    allow(Kettle::Family::RebaseCheck).to receive(:call).and_return([])

    results = flow.send(:rebase_preflight_results)

    expect(Kettle::Family::RebaseCheck).to have_received(:call).with(hash_including(members: [have_attributes(name: "fam (.github)")]))
    expect(results.map(&:phase)).to eq(["sync_root"])
  end

  it "includes .github when fixing remotes" do
    make_config_project
    allow(Kettle::Family::RemoteCheck).to receive(:fix).and_return([])

    workflow("fix-remotes").send(:fix_remotes_results, [])

    expect(Kettle::Family::RemoteCheck).to have_received(:fix).with(hash_including(members: [have_attributes(name: "fam (.github)")]))
  end

  it "trusts the .github mise config with mise-trust" do
    make_config_project
    adapter = instance_double(Kettle::Family::MiseAdapter)
    allow(adapter).to receive(:trust_argv) { |dir| ["true", dir] }
    allow(Kettle::Family).to receive(:mise_adapter).and_return(adapter)
    config = Kettle::Family::Config.load(root: root)

    results = Kettle::Family::CLI.new.send(:mise_trust_results, config: config, members: [])

    expect(results.map(&:member_name)).to include("fam (.github)")
    expect(adapter).to have_received(:trust_argv).with(github)
  end

  it "writes, syncs, and commits mise-tasks changes in the .github checkout" do
    make_config_project
    out = StringIO.new

    Kettle::Family::CLI.call(["mise-tasks", "--root", root], out: out, err: StringIO.new)

    expect(out.string).to include("committed root tooling in .github")
    expect(capture(github, "log", "-1", "--format=%s")).to eq("🔧 Refresh managed family mise tasks")
    expect(capture(github, "status", "--porcelain")).to eq("")
    expect(File.read(File.join(root, "mise.toml"))).to eq(File.read(File.join(github, "mise.toml")))

    second_out = StringIO.new
    Kettle::Family::CLI.call(["mise-tasks", "--root", root], out: second_out, err: StringIO.new)

    expect(second_out.string).to include("root tooling in .github already up to date")
    expect(second_out.string).not_to include("committed root tooling in .github")
  end

  it "leaves .github out of an explicit member selection" do
    make_config_project
    config = Kettle::Family::Config.load(root: root)
    member = Kettle::Family::Member.new(name: "alpha", root: File.join(root, "alpha"), gemspec_path: nil, version: nil, dependencies: [])
    other = Kettle::Family::Member.new(name: "beta", root: File.join(root, "beta"), gemspec_path: nil, version: nil, dependencies: [])
    flow = Kettle::Family::Workflow.new(command: "pull", config: config, members: [member], family_members: [member, other])

    expect(flow.send(:with_config_project, [member]).map(&:name)).to eq(["alpha"])
  end

  it "reports unpushed and uncommitted .github changes in readiness checks" do
    make_config_project
    File.write(File.join(github, "mise.toml"), "[env]\nFOO = \"local\"\n")
    git(github, "commit", "--quiet", "-am", "local tooling")
    File.write(File.join(github, "scratch.txt"), "wip\n")

    result = workflow("check").send(:config_project_check_result)

    expect(result).not_to be_ok
    expect(result.stderr).to include("1 unpushed commit", "uncommitted changes", "scratch.txt")
  end

  it "passes readiness when .github is clean and pushed" do
    make_config_project

    expect(workflow("check").send(:config_project_check_result)).to be_ok
  end
end
