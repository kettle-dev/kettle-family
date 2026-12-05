# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "stringio"
require "tmpdir"

RSpec.describe Kettle::Family::CiMonitor do
  around do |example|
    Dir.mktmpdir("kettle-family-ci-monitor") do |tmpdir|
      @tmpdir = tmpdir
      example.run
    end
  end

  def create_git_member(name, workflows: %w[current.yml style.yml], subdir: nil)
    repo_root = subdir ? File.join(@tmpdir, "monorepo") : File.join(@tmpdir, name)
    member_root = subdir ? File.join(repo_root, subdir) : repo_root
    FileUtils.mkdir_p(member_root)
    FileUtils.mkdir_p(File.join(repo_root, ".github", "workflows"))

    workflows.each do |wf|
      File.write(File.join(repo_root, ".github", "workflows", wf), "name: #{wf}\non:\n  push:\n    branches: [main]\n")
    end

    unless Dir.exist?(File.join(repo_root, ".git"))
      system("git", "-C", repo_root, "init", "-q", "-b", "main")
      system("git", "-C", repo_root, "config", "user.name", "Test User")
      system("git", "-C", repo_root, "config", "user.email", "test@example.com")
      system("git", "-C", repo_root, "remote", "add", "origin", "https://github.com/kettle-dev/#{File.basename(repo_root)}.git")
    end
    File.write(File.join(member_root, "README.md"), "# #{name}\n")
    system("git", "-C", repo_root, "add", ".")
    system("git", "-C", repo_root, "-c", "commit.gpgsign=false", "commit", "-q", "-m", "init #{name}")

    Kettle::Family::Member.new(
      name: name,
      root: member_root,
      gemspec_path: File.join(member_root, "#{name}.gemspec"),
      version: "1.0.0",
      dependencies: []
    )
  end

  let(:config) do
    Kettle::Family::Config.new(
      root: @tmpdir,
      path: File.join(@tmpdir, ".kettle", "family.yml"),
      data: {"family" => {"name" => "kettle-dev"}}
    )
  end

  it "reports all-green completed workflows immediately without sleeping" do
    member = create_git_member("alpha", workflows: %w[current.yml style.yml platforms.yml])
    slept = []
    io = StringIO.new
    http_get = lambda do |_url, token:|
      {
        "workflow_runs" => [
          {"id" => 10, "path" => ".github/workflows/current.yml", "status" => "completed", "conclusion" => "success", "html_url" => "https://github.com/kettle-dev/alpha/actions/runs/10"},
          {"id" => 11, "path" => ".github/workflows/style.yml", "status" => "completed", "conclusion" => "success", "html_url" => "https://github.com/kettle-dev/alpha/actions/runs/11"}
        ]
      }
    end

    results = described_class.new(
      config: config,
      members: [member],
      progress_io: io,
      token: "tok",
      http_get: http_get,
      jobs_get: ->(**) { [] },
      sleep_proc: ->(s) { slept << s }
    ).run

    expect(slept).to be_empty
    expect(results.length).to eq(1)
    expect(results.first).to be_ok
    expect(results.first.stdout).to include("all green (2/2, ✓2 ✗0)")
    expect(io.string).to include("✓2 ✗0")
    expect(io.string).to include("ci summary: 1/1 repos green (✓2 ✗0)")
  end

  it "surfaces failing workflows with run URLs and pass/fail counts" do
    member = create_git_member("beta", workflows: %w[current.yml style.yml])
    io = StringIO.new
    http_get = lambda do |_url, token:|
      {
        "workflow_runs" => [
          {"id" => 20, "path" => ".github/workflows/current.yml", "status" => "completed", "conclusion" => "success", "html_url" => "https://github.com/kettle-dev/beta/actions/runs/20"},
          {"id" => 21, "path" => ".github/workflows/style.yml", "status" => "completed", "conclusion" => "failure", "html_url" => "https://github.com/kettle-dev/beta/actions/runs/21"}
        ]
      }
    end

    results = described_class.new(
      config: config,
      members: [member],
      progress_io: io,
      token: "tok",
      http_get: http_get,
      sleep_proc: ->(_) {}
    ).run

    expect(results.first).not_to be_ok
    expect(results.first.stdout).to include("FAIL: style.yml")
    expect(results.first.stdout).to include("https://github.com/kettle-dev/beta/actions/runs/21")
    expect(io.string).to include("✓1 ✗1")
  end

  it "polls until in-progress workflows complete" do
    member = create_git_member("gamma", workflows: %w[current.yml])
    calls = 0
    slept = []
    http_get = lambda do |_url, token:|
      calls += 1
      if calls == 1
        {"workflow_runs" => [{"id" => 30, "path" => ".github/workflows/current.yml", "status" => "in_progress", "conclusion" => nil}]}
      else
        {"workflow_runs" => [{"id" => 30, "path" => ".github/workflows/current.yml", "status" => "completed", "conclusion" => "success"}]}
      end
    end

    results = described_class.new(
      config: config,
      members: [member],
      interval: 2,
      token: "tok",
      http_get: http_get,
      jobs_get: ->(**) { [] },
      sleep_proc: ->(s) { slept << s }
    ).run

    expect(calls).to eq(2)
    expect(slept).to eq([2.0])
    expect(results.first).to be_ok
  end

  it "returns immediately in --once mode without waiting on in-progress runs" do
    member = create_git_member("delta", workflows: %w[current.yml])
    slept = []
    http_get = lambda do |_url, token:|
      {"workflow_runs" => [{"id" => 40, "path" => ".github/workflows/current.yml", "status" => "in_progress", "conclusion" => nil}]}
    end

    results = described_class.new(
      config: config,
      members: [member],
      once: true,
      token: "tok",
      http_get: http_get,
      jobs_get: ->(**) { [] },
      sleep_proc: ->(s) { slept << s }
    ).run

    expect(slept).to be_empty
    expect(results.first).not_to be_ok
    expect(results.first.stdout).to include("running: current.yml")
  end

  it "includes slow workflows when include_all is enabled" do
    member = create_git_member("epsilon", workflows: %w[current.yml platforms.yml])
    http_get = lambda do |_url, token:|
      {
        "workflow_runs" => [
          {"id" => 50, "path" => ".github/workflows/current.yml", "status" => "completed", "conclusion" => "success"},
          {"id" => 51, "path" => ".github/workflows/platforms.yml", "status" => "completed", "conclusion" => "success"}
        ]
      }
    end

    results = described_class.new(
      config: config,
      members: [member],
      include_all: true,
      token: "tok",
      http_get: http_get,
      sleep_proc: ->(_) {}
    ).run

    expect(results.first).to be_ok
    expect(results.first.stdout).to include("(2/2, ✓2 ✗0)")
  end

  it "deduplicates monorepo members sharing one git root into a single poll" do
    alpha = create_git_member("alpha", workflows: %w[current.yml], subdir: "gems/alpha")
    beta = create_git_member("beta", workflows: %w[current.yml], subdir: "gems/beta")
    calls = 0
    http_get = lambda do |_url, token:|
      calls += 1
      {"workflow_runs" => [{"id" => 60, "path" => ".github/workflows/current.yml", "status" => "completed", "conclusion" => "success"}]}
    end

    results = described_class.new(
      config: config,
      members: [alpha, beta],
      token: "tok",
      http_get: http_get,
      sleep_proc: ->(_) {}
    ).run

    expect(calls).to eq(1)
    expect(results.length).to eq(1)
    expect(results.first.member_name).to eq("kettle-dev")
    expect(results.first).to be_ok
  end

  it "settles immediately when HEAD has unpushed commits and no runs exist" do
    member = create_git_member("alpha", workflows: %w[current.yml])
    # Point a bare remote at an older commit so HEAD is ahead of @{u}
    remote_dir = File.join(@tmpdir, "alpha-remote.git")
    system("git", "init", "--bare", remote_dir, out: File::NULL, err: File::NULL)
    system("git", "remote", "set-url", "origin", "https://github.com/kettle-rb/alpha.git", chdir: member.root, out: File::NULL, err: File::NULL)
    system("git", "remote", "add", "local-upstream", remote_dir, chdir: member.root, out: File::NULL, err: File::NULL)
    system("git", "push", "--no-verify", "-u", "local-upstream", "main", chdir: member.root, out: File::NULL, err: File::NULL)
    File.write(File.join(member.root, "local.txt"), "unpushed\n")
    system("git", "add", "local.txt", chdir: member.root, out: File::NULL, err: File::NULL)
    system("git", "-c", "commit.gpgsign=false", "commit", "-m", "unpushed commit", chdir: member.root, out: File::NULL, err: File::NULL)

    slept = []
    http_get = ->(_url, token:) { {"workflow_runs" => []} }

    results = described_class.new(
      config: config,
      members: [member],
      token: "tok",
      http_get: http_get,
      sleep_proc: ->(sec) { slept << sec }
    ).run

    expect(slept).to be_empty
    expect(results.length).to eq(1)
    expect(results.first).not_to be_ok
    expect(results.first.reason).to include("HEAD not pushed")
  end

  it "registers a managed mise run ci task" do
    content = Kettle::Family::MiseTasks::ManagedSuite.new(config).content
    expect(content).to include("[ci]")
    expect(content).to include('run = "bundle exec kettle-family ci"')
  end

  it "dispatches kettle-family ci through the CLI" do
    create_git_member("alpha", workflows: %w[current.yml])
    File.write(File.join(@tmpdir, "alpha", "alpha.gemspec"), "Gem::Specification.new { |s| s.name = 'alpha'; s.version = '1.0.0' }\n")
    allow(Kettle::Dev::CIHelpers).to receive_messages(
      default_token: "tok",
      github_get_json: {"workflow_runs" => [{"id" => 99, "path" => ".github/workflows/current.yml", "status" => "completed", "conclusion" => "success"}]}
    )

    out = StringIO.new
    err = StringIO.new
    status = Kettle::Family::CLI.call(["ci", "--root", @tmpdir, "--once"], out: out, err: err)

    expect(status).to eq(0)
    expect(out.string).to include("ci 1 member with 1 job:")
    expect(out.string).to include("(1/1)")
    expect(out.string).to include("ci summary: 1/1 repos green (✓1 ✗0)")
    expect(out.string).to include("all green (1/1, ✓1 ✗0)")
  end

  it "suppresses live progress output when kettle-family ci runs with --json" do
    create_git_member("alpha", workflows: %w[current.yml])
    File.write(File.join(@tmpdir, "alpha", "alpha.gemspec"), "Gem::Specification.new { |s| s.name = 'alpha'; s.version = '1.0.0' }\n")
    allow(Kettle::Dev::CIHelpers).to receive_messages(
      default_token: "tok",
      github_get_json: {"workflow_runs" => [{"id" => 99, "path" => ".github/workflows/current.yml", "status" => "completed", "conclusion" => "success"}]}
    )

    out = StringIO.new
    err = StringIO.new
    status = Kettle::Family::CLI.call(["ci", "--root", @tmpdir, "--once", "--json"], out: out, err: err)

    expect(status).to eq(0)
    parsed = JSON.parse(out.string)
    expect(parsed.dig("summary", "outcome")).to eq("success")
  end

  it "prefers github remote over non-GitHub origin remote" do
    member = create_git_member("zeta", workflows: %w[current.yml])
    system("git", "-C", member.root, "remote", "set-url", "origin", "https://gitlab.com/kettle-dev/zeta.git")
    system("git", "-C", member.root, "remote", "add", "github", "https://github.com/kettle-dev/zeta.git")
    requested_url = nil
    http_get = lambda do |url, token:|
      requested_url = url
      {"workflow_runs" => [{"id" => 101, "path" => ".github/workflows/current.yml", "status" => "completed", "conclusion" => "success"}]}
    end

    results = described_class.new(
      config: config,
      members: [member],
      token: "tok",
      http_get: http_get,
      sleep_proc: ->(_) {}
    ).run

    expect(requested_url).to include("/repos/kettle-dev/zeta/actions/runs")
    expect(results.first).to be_ok
  end

  it "uses preferred_head_run so a rerun overrides an earlier failure" do
    member = create_git_member("eta", workflows: %w[current.yml])
    http_get = lambda do |_url, token:|
      {
        "workflow_runs" => [
          {
            "id" => 200,
            "path" => ".github/workflows/current.yml",
            "status" => "completed",
            "conclusion" => "failure",
            "created_at" => "2026-01-01T00:00:00Z",
            "updated_at" => "2026-01-01T00:05:00Z",
            "run_attempt" => 1
          },
          {
            "id" => 200,
            "path" => ".github/workflows/current.yml",
            "status" => "completed",
            "conclusion" => "success",
            "created_at" => "2026-01-01T00:00:00Z",
            "updated_at" => "2026-01-01T00:10:00Z",
            "run_attempt" => 2
          }
        ]
      }
    end

    results = described_class.new(
      config: config,
      members: [member],
      token: "tok",
      http_get: http_get,
      sleep_proc: ->(_) {}
    ).run

    expect(results.first).to be_ok
  end

  it "filters out workflows whose branch triggers do not match the current branch" do
    member = create_git_member("theta", workflows: %w[current.yml main_only.yml])
    File.write(
      File.join(member.root, ".github", "workflows", "current.yml"),
      "name: current\non:\n  push:\n    branches: [\"**\"]\n"
    )
    File.write(
      File.join(member.root, ".github", "workflows", "main_only.yml"),
      "name: main_only\non:\n  push:\n    branches: [main]\n"
    )
    system("git", "-C", member.root, "checkout", "-q", "-b", "feature-x")

    http_get = lambda do |_url, token:|
      {"workflow_runs" => [{"id" => 300, "path" => ".github/workflows/current.yml", "status" => "completed", "conclusion" => "success"}]}
    end

    results = described_class.new(
      config: config,
      members: [member],
      token: "tok",
      http_get: http_get,
      sleep_proc: ->(_) {}
    ).run

    expect(results.first).to be_ok
    expect(results.first.stdout).to include("(1/1, ✓1 ✗0)")
  end

  it "fails fast on CIAuthError and parks then retries on CIRateLimitError" do
    member = create_git_member("iota", workflows: %w[current.yml])

    auth_results = described_class.new(
      config: config,
      members: [member],
      token: "bad",
      http_get: ->(_url, token:) { raise Kettle::Dev::CIAuthError, "401 unauthorized" },
      sleep_proc: ->(_) {}
    ).run

    expect(auth_results.first).not_to be_ok
    expect(auth_results.first.reason).to include("401 unauthorized")

    calls = 0
    slept = []
    rl_http = lambda do |_url, token:|
      calls += 1
      raise Kettle::Dev::CIRateLimitError.new("rate limit", reset_at: Time.now.utc + 5) if calls == 1

      {"workflow_runs" => [{"id" => 400, "path" => ".github/workflows/current.yml", "status" => "completed", "conclusion" => "success"}]}
    end

    rl_results = described_class.new(
      config: config,
      members: [member],
      token: "tok",
      http_get: rl_http,
      sleep_proc: ->(s) { slept << s }
    ).run

    expect(calls).to eq(2)
    expect(slept.length).to eq(1)
    expect(slept.first).to be_between(1, 10)
    expect(rl_results.first).to be_ok
  end

  it "detects a failed job inside an in-progress run early and respects jobs_poll_interval" do
    member = create_git_member("kappa", workflows: %w[current.yml])
    job_calls = 0
    now = 100.0
    http_get = lambda do |_url, token:|
      {"workflow_runs" => [{"id" => 500, "path" => ".github/workflows/current.yml", "status" => "in_progress", "conclusion" => nil, "html_url" => "https://github.com/kettle-dev/kappa/actions/runs/500"}]}
    end
    jobs_get = lambda do |owner:, repo:, run_id:, token:|
      job_calls += 1
      [
        {"name" => "rspec (ubuntu, 3.4)", "status" => "completed", "conclusion" => "failure", "html_url" => "https://github.com/kettle-dev/kappa/actions/runs/500/job/9"},
        {"name" => "rspec (macos, 3.4)", "status" => "in_progress", "conclusion" => nil}
      ]
    end

    results = described_class.new(
      config: config,
      members: [member],
      token: "tok",
      http_get: http_get,
      jobs_get: jobs_get,
      jobs_poll_interval: 60.0,
      clock: -> { now },
      sleep_proc: ->(_) {}
    ).run

    expect(job_calls).to eq(1)
    expect(results.first).not_to be_ok
    expect(results.first.stdout).to include("FAIL current.yml (rspec (ubuntu, 3.4)) (failure) https://github.com/kettle-dev/kappa/actions/runs/500/job/9")
  end

  describe "#snapshots and .code_for" do
    it "classifies partial failures as F immediately without polling per-job endpoints when poll_jobs is false" do
      member = create_git_member("flag_shih_tzu", workflows: %w[current.yml perf.yml jruby.yml])
      http_calls = 0
      job_calls = 0
      http_get = lambda do |_url, token:|
        http_calls += 1
        {
          "workflow_runs" => [
            {"id" => 1, "path" => ".github/workflows/current.yml", "status" => "completed", "conclusion" => "success"},
            {"id" => 2, "path" => ".github/workflows/perf.yml", "status" => "completed", "conclusion" => "failure", "html_url" => "https://github.com/kettle-dev/flag_shih_tzu/actions/runs/2"},
            {"id" => 3, "path" => ".github/workflows/jruby.yml", "status" => "in_progress", "conclusion" => nil}
          ]
        }
      end
      jobs_get = lambda do |**|
        job_calls += 1
        []
      end

      snapshots = described_class.new(
        config: config,
        members: [member],
        once: true,
        poll_jobs: false,
        token: "tok",
        http_get: http_get,
        jobs_get: jobs_get
      ).snapshots

      expect(http_calls).to eq(1)
      expect(job_calls).to eq(0)
      expect(snapshots["flag_shih_tzu"][:code]).to eq("F")
      expect(snapshots["flag_shih_tzu"][:branch]).to eq("main")
    end

    it "deduplicates monorepo git roots and fans snapshots out to every member" do
      root = File.join(@tmpdir, "mono")
      FileUtils.mkdir_p(File.join(root, ".github", "workflows"))
      FileUtils.mkdir_p(File.join(root, "gems", "one"))
      FileUtils.mkdir_p(File.join(root, "gems", "two"))
      File.write(File.join(root, ".github", "workflows", "current.yml"), "name: Current\non:\n  push:\n    branches: [main]\n")
      system("git", "init", "-q", "-b", "main", root)
      system("git", "-C", root, "config", "user.email", "test@example.com")
      system("git", "-C", root, "config", "user.name", "Test")
      system("git", "-C", root, "remote", "add", "origin", "https://github.com/kettle-dev/mono.git")
      system("git", "-C", root, "add", ".")
      system("git", "-C", root, "commit", "-q", "-m", "init")

      one = Kettle::Family::Member.new(name: "one", root: File.join(root, "gems", "one"), version: "1.0.0", dependencies: [])
      two = Kettle::Family::Member.new(name: "two", root: File.join(root, "gems", "two"), version: "1.0.0", dependencies: [])

      http_calls = 0
      http_get = lambda do |_url, token:|
        http_calls += 1
        {"workflow_runs" => [{"id" => 10, "path" => ".github/workflows/current.yml", "status" => "completed", "conclusion" => "success"}]}
      end

      snapshots = described_class.new(
        config: config,
        members: [one, two],
        once: true,
        poll_jobs: false,
        token: "tok",
        http_get: http_get
      ).snapshots

      expect(http_calls).to eq(1)
      expect(snapshots["one"][:code]).to eq("P")
      expect(snapshots["two"][:code]).to eq("P")
    end

    it "maps all point-in-time states to P/R/F/U/?/-" do
      expect(described_class.code_for(state: :ok, failed: [])).to eq("P")
      expect(described_class.code_for(state: :pending, failed: [])).to eq("R")
      expect(described_class.code_for(state: :pending, failed: [["perf.yml", "failure", ""]])).to eq("F")
      expect(described_class.code_for(state: :failed, failed: [["perf.yml", "failure", ""]])).to eq("F")
      expect(described_class.code_for(state: :unpushed, failed: [])).to eq("U")
      expect(described_class.code_for(state: :skipped, failed: [])).to eq("-")
      expect(described_class.code_for(state: :error, failed: [])).to eq("?")
      expect(described_class.code_for(state: :rate_limited, failed: [])).to eq("?")
    end
  end
end
