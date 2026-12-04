# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe Kettle::Family::Workflow do
  around do |example|
    Dir.mktmpdir("kettle-family-ci-time-limit") do |tmpdir|
      @tmpdir = tmpdir
      example.run
    end
  end

  let(:member) do
    Kettle::Family::Member.new(
      name: "alpha",
      root: File.join(@tmpdir, "alpha"),
      gemspec_path: File.join(@tmpdir, "alpha", "alpha.gemspec"),
      version: "1.0.0",
      dependencies: []
    )
  end

  it "reads release.ci_time_limit and release.ci_required_workflows from config and forwards them to kettle-release" do
    config = Kettle::Family::Config.new(
      root: @tmpdir,
      path: File.join(@tmpdir, ".kettle", "family.yml"),
      data: {
        "family" => {"name" => "kettle-dev"},
        "release" => {
          "ci_time_limit" => 600,
          "ci_required_workflows" => "current,locked_deps"
        }
      }
    )

    workflow = described_class.new(
      command: "release",
      config: config,
      members: [member],
      publish: true
    )

    expect(workflow.send(:ci_time_limit)).to eq(600)
    expect(workflow.send(:ci_required_workflows)).to eq("current,locked_deps")

    cmd = workflow.send(:release_command_for, member)
    expect(cmd).to include("--ci-time-limit=600")
    expect(cmd).to include("--ci-required-workflows=current,locked_deps")

    env = workflow.send(:base_release_env)
    expect(env["K_RELEASE_CI_TIME_LIMIT"]).to eq("600")
    expect(env["K_RELEASE_CI_REQUIRED_WORKFLOWS"]).to eq("current,locked_deps")
  end

  it "rejects non-positive --ci-time-limit values" do
    config = Kettle::Family::Config.new(
      root: @tmpdir,
      path: File.join(@tmpdir, ".kettle", "family.yml"),
      data: {"family" => {"name" => "kettle-dev"}}
    )

    expect do
      described_class.new(
        command: "release",
        config: config,
        members: [member],
        ci_time_limit: 0
      )
    end.to raise_error(Kettle::Family::Error, /positive integer/)
  end
end
