# frozen_string_literal: true

RSpec.describe Kettle::Family do
  it "has a version number" do
    expect(Kettle::Family::VERSION).not_to be_nil
  end

  it "exposes the generated namespace" do
    expect(described_class::Error).to be < StandardError
  end

  it "declares lazy autoloads for DependencyFloor and VersionBump" do
    expect(described_class.const_defined?(:DependencyFloor, false)).to be(true)
    expect(described_class.const_defined?(:VersionBump, false)).to be(true)
  end
end
