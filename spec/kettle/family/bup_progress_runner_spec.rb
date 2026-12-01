# frozen_string_literal: true

RSpec.describe Kettle::Family::Workflow::BupProgressRunner do
  let(:progress) { instance_double(Kettle::Family::WorkflowProgress, update: nil) }
  let(:inner) { instance_double(Kettle::Family::CommandRunner) }
  let(:started) { [] }
  let(:runner) { described_class.new(inner, progress, started, family_name: "kettle-dev") }
  let(:ok) { instance_double(Kettle::Family::CommandResult, ok?: true) }

  before { allow(inner).to receive(:call).and_return(ok) }

  def member(gemspec_path:)
    Struct.new(:name, :gemspec_path).new("kettle-dev", gemspec_path)
  end

  it "gives the family root its own row when a member shares the family name" do
    root = member(gemspec_path: nil)

    runner.call(member: root, phase: "family_root_bup")

    expect(progress).to have_received(:update).with(root, hash_including(key: "kettle-dev (family root)", label: "kettle-dev (family root)")).twice
    expect(started).to be_empty
  end

  it "keeps the real member on its own row" do
    real = member(gemspec_path: "/x/kettle-dev.gemspec")

    runner.call(member: real, phase: "bup")

    expect(progress).to have_received(:update).with(real, status: "bup started")
    expect(started).to eq(["kettle-dev"])
  end
end
