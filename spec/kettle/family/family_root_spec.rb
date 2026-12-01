# frozen_string_literal: true

RSpec.describe Kettle::Family::FamilyRoot do
  let(:config) { instance_double(Kettle::Family::Config, family_name: "kettle-dev", root: "/repo") }

  def member(name)
    Struct.new(:name).new(name)
  end

  it "keeps the family name when no member shares it" do
    expect(described_class.name(config, [member("kettle-rb")])).to eq("kettle-dev")
  end

  it "takes a distinct name when a member shares the family name" do
    expect(described_class.name(config, [member("kettle-rb"), member("kettle-dev")])).to eq("kettle-dev (family root)")
  end

  it "builds a gemspec-less member rooted at the family root" do
    root = described_class.member(config, [member("kettle-dev")])

    expect(root).to have_attributes(name: "kettle-dev (family root)", root: "/repo", gemspec_path: nil)
  end
end
