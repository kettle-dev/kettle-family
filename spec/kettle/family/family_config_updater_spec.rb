# frozen_string_literal: true

require "tmpdir"
require "yaml"

RSpec.describe Kettle::Family::FamilyConfigUpdater do
  let(:sample_yaml) do
    <<~YAML
      # Top comment preserved
      family:
        name: demo
        mode: sibling_repos

      members:
        # Roots comment
        roots:
          - alpha
        order:
          mode: dependency
          hints:
            - alpha

      release:
        graph_contract: registry_only
        waves:
          - [alpha]
    YAML
  end

  it "updates roots, excludes, order hints, and waves while preserving comments via ast-crispr-yaml-psych" do
    result = described_class.new(content: sample_yaml).update(
      add_roots: %w[beta alpha],
      add_excludes: %w[scratch-fork],
      order_hints: %w[alpha beta],
      waves: [%w[alpha], %w[beta]]
    )

    expect(result.changed).to be(true)
    expect(result.added_roots).to eq(%w[beta])
    expect(result.added_excludes).to eq(%w[scratch-fork])
    expect(result.content).to include("# Top comment preserved")
    expect(result.content).to include("# Roots comment")

    parsed = YAML.safe_load(result.content)
    expect(parsed.dig("members", "roots")).to eq(%w[alpha beta])
    expect(parsed.dig("members", "exclude")).to eq(%w[scratch-fork])
    expect(parsed.dig("members", "order", "hints")).to eq(%w[alpha beta])
    expect(parsed.dig("release", "waves")).to eq([%w[alpha], %w[beta]])
  end

  it "is a no-op when no roots, excludes, hints, or waves change" do
    result = described_class.new(content: sample_yaml).update(
      add_roots: %w[alpha],
      order_hints: %w[alpha],
      waves: [%w[alpha]]
    )

    expect(result.changed).to be(false)
    expect(result.content).to eq(sample_yaml)
  end

  it "evaluates newly cloned RubyGem repos and slots them into runtime dependency waves" do
    Dir.mktmpdir("family-config-updater") do |dir|
      config_path = File.join(dir, ".kettle", "family.yml")
      FileUtils.mkdir_p(File.dirname(config_path))
      File.write(config_path, sample_yaml)

      alpha_dir = File.join(dir, "alpha")
      beta_dir = File.join(dir, "beta")
      gamma_dir = File.join(dir, "gamma")
      FileUtils.mkdir_p([alpha_dir, beta_dir, gamma_dir])

      File.write(File.join(alpha_dir, "alpha.gemspec"), <<~RUBY)
        Gem::Specification.new do |spec|
          spec.name = "alpha"
          spec.version = "1.0.0"
          spec.summary = "alpha"
          spec.authors = ["Test"]
        end
      RUBY

      File.write(File.join(beta_dir, "beta.gemspec"), <<~RUBY)
        Gem::Specification.new do |spec|
          spec.name = "beta"
          spec.version = "1.0.0"
          spec.summary = "beta"
          spec.authors = ["Test"]
          spec.add_dependency "alpha", "~> 1.0"
        end
      RUBY

      File.write(File.join(gamma_dir, "gamma.gemspec"), <<~RUBY)
        Gem::Specification.new do |spec|
          spec.name = "gamma"
          spec.version = "1.0.0"
          spec.summary = "gamma"
          spec.authors = ["Test"]
        end
      RUBY

      result = described_class.evaluate_and_update(
        config_path: config_path,
        family_root: dir,
        cloned_gem_names: %w[beta gamma],
        excluded_names: %w[temp-fork]
      )

      expect(result.changed).to be(true)
      expect(result.added_roots).to eq(%w[beta gamma])
      expect(result.added_excludes).to eq(%w[temp-fork])

      parsed = YAML.safe_load_file(config_path)
      expect(parsed.dig("members", "roots")).to eq(%w[alpha beta gamma])
      expect(parsed.dig("members", "exclude")).to eq(%w[temp-fork])
      # gamma has no runtime dep on alpha so it joins wave 1; beta depends on alpha so it lands in wave 2.
      expect(parsed.dig("release", "waves")).to eq([%w[alpha gamma], %w[beta]])
    end
  end
end
