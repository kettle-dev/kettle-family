# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Kettle::Family::Config do
  around do |example|
    Dir.mktmpdir("kettle-family-config-spec") do |dir|
      @tmpdir = dir
      example.run
    end
  end

  it "loads default config values when no config file exists" do
    config = described_class.load(root: @tmpdir)

    expect(config.path).to be_nil
    expect(config.family_name).to eq(File.basename(@tmpdir))
    expect(config.family_local_path_env_name).to eq("#{File.basename(@tmpdir).gsub(/[^A-Za-z0-9]+/, "_").upcase}_DEV")
    expect(config.family_local_path_root).to eq(@tmpdir)
    expect(config.family_local_path_env).to eq(config.family_local_path_env_name => @tmpdir)
    expect(config.members_root).to eq(@tmpdir)
    expect(config.discover_members?).to be(true)
    expect(config.member_exclude_patterns).to eq([
      "vendor/**",
      "**/vendor/**",
      "benchmarks/**",
      "**/benchmarks/**",
      "tmp/**",
      "**/tmp/**",
      "spec/**",
      "**/spec/**",
      "test/**",
      "**/test/**"
    ])
    expect(config.order_mode).to eq("dependency")
    expect(config.order_hints).to be_empty
  end

  it "loads configured family local path environment" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      family:
        name: ruby-oauth
        local_path_env: RUBY_OAUTH_DEV
        local_path_root: families/oauth
    YAML

    config = described_class.load(root: @tmpdir)

    expect(config.family_local_path_env_name).to eq("RUBY_OAUTH_DEV")
    expect(config.family_local_path_root).to eq(File.join(@tmpdir, "families", "oauth"))
    expect(config.family_local_path_env).to eq("RUBY_OAUTH_DEV" => File.join(@tmpdir, "families", "oauth"))
  end

  it "allows family local path environment injection to be disabled" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      family:
        local_path_env: false
    YAML

    config = described_class.load(root: @tmpdir)

    expect(config.family_local_path_env_name).to be_nil
    expect(config.family_local_path_env).to eq({})
  end

  it "loads configured values and stringifies keys" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      family:
        name: configured-family
        members_root: gems
      members:
        discover: false
        explicit:
          - root: alpha
        exclude:
          - "**/custom/**"
        order:
          mode: fixed
          hints:
            - alpha
    YAML

    config = described_class.load(root: @tmpdir)

    expect(config.family_name).to eq("configured-family")
    expect(config.members_root).to eq(File.join(@tmpdir, "gems"))
    expect(config.family_local_path_root).to eq(File.join(@tmpdir, "gems"))
    expect(config.family_local_path_env).to eq("CONFIGURED_FAMILY_DEV" => File.join(@tmpdir, "gems"))
    expect(config.discover_members?).to be(false)
    expect(config.member_exclude_patterns).to eq([
      "vendor/**",
      "**/vendor/**",
      "benchmarks/**",
      "**/benchmarks/**",
      "tmp/**",
      "**/tmp/**",
      "spec/**",
      "**/spec/**",
      "test/**",
      "**/test/**",
      "**/custom/**"
    ])
    expect(config.explicit_members).to eq([{"root" => File.join(@tmpdir, "alpha")}])
    expect(config.order_mode).to eq("fixed")
    expect(config.order_hints).to eq(["alpha"])
  end

  it "loads an explicit config path" do
    File.write(File.join(@tmpdir, "family.yml"), "family:\n  name: explicit\n")

    config = described_class.load(root: @tmpdir, path: "family.yml")

    expect(config.path).to eq(File.join(@tmpdir, "family.yml"))
    expect(config.family_name).to eq("explicit")
  end

  it "loads the canonical .github config when the root copy is absent" do
    FileUtils.mkdir_p(File.join(@tmpdir, ".github", ".kettle"))
    File.write(File.join(@tmpdir, ".github", ".kettle", "family.yml"), "family:\n  name: nested-family\n")

    config = described_class.load(root: @tmpdir)

    expect(config.path).to eq(File.join(@tmpdir, ".github", ".kettle", "family.yml"))
    expect(config.family_name).to eq("nested-family")
  end

  it "treats the .github config as canonical when a root copy also exists" do
    FileUtils.mkdir_p(File.join(@tmpdir, ".kettle"))
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), "family:\n  name: root-copy\n")
    FileUtils.mkdir_p(File.join(@tmpdir, ".github", ".kettle"))
    File.write(File.join(@tmpdir, ".github", ".kettle", "family.yml"), "family:\n  name: canonical-github\n")

    config = described_class.load(root: @tmpdir)

    expect(config.path).to eq(File.join(@tmpdir, ".github", ".kettle", "family.yml"))
    expect(config.family_name).to eq("canonical-github")
  end

  it "resolves existing_config_path_for across absent, github, and root layouts" do
    expect(described_class.existing_config_path_for(@tmpdir)).to be_nil

    FileUtils.mkdir_p(File.join(@tmpdir, ".github", ".kettle"))
    nested = File.join(@tmpdir, ".github", ".kettle", "family.yml")
    File.write(nested, "family:\n  name: nested\n")
    expect(described_class.existing_config_path_for(@tmpdir)).to eq(nested)

    FileUtils.mkdir_p(File.join(@tmpdir, ".kettle"))
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), "family:\n  name: root\n")
    expect(described_class.existing_config_path_for(@tmpdir)).to eq(nested)
  end

  it "skips legacy migration when the canonical .github config exists" do
    FileUtils.mkdir_p(File.join(@tmpdir, ".github", ".kettle"))
    File.write(File.join(@tmpdir, ".github", ".kettle", "family.yml"), "family:\n  name: canonical-github\n")
    legacy = File.join(@tmpdir, ".kettle-family.yml")
    File.write(legacy, "family:\n  name: legacy\n")

    result = described_class.migrate!(root: @tmpdir)

    expect(result[:migrated]).to be(false)
    expect(File.file?(legacy)).to be(true)
    expect(File.exist?(File.join(@tmpdir, ".kettle", "family.yml"))).to be(false)
  end

  it "falls back to members.root when family.members_root is absent" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), "members:\n  root: components\n")

    config = described_class.load(root: @tmpdir)

    expect(config.members_root).to eq(File.join(@tmpdir, "components"))
  end

  it "does not infer an external monorepo path as release-safe" do
    external_root = File.join(File.dirname(@tmpdir), "ur_brain")
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      family:
        name: ur-brain-adapters-ruby
        mode: monorepo
        local_path_env: UR_BRAIN_DEV
        local_path_root: ../ur_brain
        members_root: gems
    YAML

    config = described_class.load(root: @tmpdir)

    expect(config.family_local_path_env).to eq("UR_BRAIN_DEV" => external_root)
    expect(config.release_allowed_local_path_roots).to be_empty
    expect(config.release_allowed_local_path_env_names).to be_empty
  end

  it "loads release target branches from release config" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      release:
        target_branches:
          - r1_8-even-v0
          - r1_9-even-v2
    YAML

    config = described_class.load(root: @tmpdir)

    expect(config.release_target_branches).to eq(%w[r1_8-even-v0 r1_9-even-v2])
  end

  it "loads configured release waves" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      release:
        waves:
          - [alpha, beta]
          - gamma
    YAML

    config = described_class.load(root: @tmpdir)

    expect(config.release_waves).to eq([%w[alpha beta], ["gamma"]])
  end

  it "loads named release graph contracts" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      release:
        graph_contract: monorepo_ci_local
        branch_target_graph_contract: branch_terminal
    YAML

    config = described_class.load(root: @tmpdir)

    expect(config.release_graph_contract).to eq("monorepo_ci_local")
    expect(config.release_branch_target_graph_contract).to eq("branch_terminal")
  end

  it "loads release secrets provider config" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      release:
        secrets:
          provider: 1password
          item: Rubygems
          gem_signing_passphrase_field: GEM-SIGN-PASSPHRASE
          rubygems_otp_field: one-time password
    YAML

    config = described_class.load(root: @tmpdir)

    expect(config.release_secrets).to eq(
      "provider" => "1password",
      "item" => "Rubygems",
      "gem_signing_passphrase_field" => "GEM-SIGN-PASSPHRASE",
      "rubygems_otp_field" => "one-time password"
    )
  end

  it "loads release target branches from branch aliases" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      branches:
        release_targets:
          - r3_2-even-v24
    YAML

    config = described_class.load(root: @tmpdir)

    expect(config.release_target_branches).to eq(["r3_2-even-v24"])
  end

  it "loads member-specific release target branches from release config" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      release:
        member_target_branches:
          alpha:
            - r1
            - r2
          beta:
            - main
    YAML

    config = described_class.load(root: @tmpdir)

    expect(config.member_release_target_branches).to eq(
      "alpha" => %w[r1 r2],
      "beta" => ["main"]
    )
  end

  it "resolves install local dependencies relative to the config file" do
    FileUtils.mkdir_p(File.join(@tmpdir, "config"))
    File.write(File.join(@tmpdir, "config", "family.yml"), <<~YAML)
      install:
        local_dependencies:
          - ../deps/token-resolver
          - path: /absolute/example
    YAML

    config = described_class.load(root: @tmpdir, path: "config/family.yml")

    expect(config.install_local_dependencies).to eq([
      File.join(@tmpdir, "deps", "token-resolver"),
      "/absolute/example"
    ])
  end

  it "defaults publish releases to kettle-release" do
    config = described_class.load(root: @tmpdir)

    expect(config.release_publish_command).to eq("bundle exec kettle-release")
  end

  it "defaults release preflight commands to empty" do
    config = described_class.load(root: @tmpdir)

    expect(config.release_preflight_commands).to be_empty
  end

  it "reads release preflight commands from the family config" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      release:
        preflight_commands:
          - name: template dependency floors
            command: mise exec -C gems/kettle-jem -- bundle exec bin/kettle-jem-deps-floor --write
          - name: template workflow pins
            command: mise exec -C gems/kettle-jem -- bundle exec bin/kettle-jem-workflow-pins --write
    YAML

    config = described_class.load(root: @tmpdir)

    expect(config.release_preflight_commands).to eq([
      {"name" => "template dependency floors", "command" => "mise exec -C gems/kettle-jem -- bundle exec bin/kettle-jem-deps-floor --write"},
      {"name" => "template workflow pins", "command" => "mise exec -C gems/kettle-jem -- bundle exec bin/kettle-jem-workflow-pins --write"}
    ])
  end

  it "drops malformed release preflight command entries" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      release:
        preflight_commands:
          - name: only a name
          - command: only a command
          - name: valid
            command: true
    YAML

    config = described_class.load(root: @tmpdir)

    expect(config.release_preflight_commands).to eq([{"name" => "valid", "command" => "true"}])
  end

  it "enables release dependency floor updates by default" do
    config = described_class.load(root: @tmpdir)

    expect(config.release_auto_dependency_floors?).to be(true)
  end

  it "allows release dependency floor updates to be disabled" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      release:
        auto_dependency_floors: false
    YAML

    config = described_class.load(root: @tmpdir)

    expect(config.release_auto_dependency_floors?).to be(false)
  end

  it "does not validate CI bundles during releases by default" do
    config = described_class.load(root: @tmpdir)

    expect(config.release_validate_ci_bundles?).to be(false)
  end

  it "allows CI bundle validation during releases to be enabled" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      release:
        validate_ci_bundles: true
    YAML

    config = described_class.load(root: @tmpdir)

    expect(config.release_validate_ci_bundles?).to be(true)
  end

  it "defaults release lockfile normalization to template normalization" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      template:
        normalize_lockfiles: true
        normalize_lockfiles_command:
          - bundle
          - update
          - nomono
          - --bundler
    YAML

    config = described_class.load(root: @tmpdir)

    expect(config.release_normalize_lockfiles?).to be(true)
    expect(config.release_normalize_lockfiles_command).to eq(%w[bundle update nomono --bundler])
    expect(config.release_disable_local_path_env).to be_empty
  end

  it "allows release lockfile normalization overrides" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      template:
        normalize_lockfiles: true
      release:
        normalize_lockfiles: false
        normalize_lockfiles_command: bundle lock
        disable_local_path_env:
          - CUSTOM_DEV
    YAML

    config = described_class.load(root: @tmpdir)

    expect(config.release_normalize_lockfiles?).to be(false)
    expect(config.release_normalize_lockfiles_command).to eq("bundle lock")
    expect(config.release_disable_local_path_env).to eq(["CUSTOM_DEV"])
  end

  it "loads configurable checks, shared changelog, and release env" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      check:
        required_files:
          - Gemfile
          - Rakefile
        required_bins:
          - bin/rake
        root_required_files:
          - CHANGELOG.md
        member_required_dirs:
          - docs
        forbidden_tracked_member_dirs:
          - .github
        forbidden_tracked_member_dirs_except:
          - kettle-jem
        readme_links:
          CHANGELOG.md: CHANGELOG.md
      changelog:
        mode: root
        path: CHANGELOG.md
        version_file: gems/tree_haver/lib/tree_haver/version.rb
      family:
        name: configured-family
      release:
        env:
          KETTLE_DEV_DEV: false
          TSLP_DEV: ""
        local_path_strategy: waves
        family_changelog:
          enabled: true
          command: bundle exec kettle-changelog
    YAML

    config = described_class.load(root: @tmpdir)

    expect(config.check_required_files).to eq(%w[Gemfile Rakefile])
    expect(config.check_required_bins).to eq(["bin/rake"])
    expect(config.check_root_required_files).to eq(["CHANGELOG.md"])
    expect(config.check_member_required_dirs).to eq(["docs"])
    expect(config.check_forbidden_tracked_member_dirs).to eq([".github"])
    expect(config.check_forbidden_tracked_member_dirs_except).to eq(["kettle-jem"])
    expect(config.check_readme_links).to eq("CHANGELOG.md" => "CHANGELOG.md")
    expect(config.shared_changelog?).to be(true)
    expect(config.changelog_full_path(double(root: File.join(@tmpdir, "gems", "alpha")))).to eq(File.join(@tmpdir, "CHANGELOG.md"))
    expect(config.changelog_env).to eq(
      "K_CHANGELOG_GEM_NAME" => "configured-family",
      "K_CHANGELOG_VERSION_FILE" => "gems/tree_haver/lib/tree_haver/version.rb"
    )
    expect(config.release_env).to eq("KETTLE_DEV_DEV" => "false", "TSLP_DEV" => "")
    expect(config.release_local_path_strategy).to eq("waves")
    expect(config.release_family_changelog?).to be(true)
    expect(config.release_family_changelog_command).to eq("bundle exec kettle-changelog")
  end

  it "migrates legacy .kettle-family.yml and embedded sponsors to .kettle/family.yml and .kettle/sponsors.yml once and removes legacy paths" do
    File.write(File.join(@tmpdir, ".kettle-family.yml"), <<~YAML)
      # family comment preserved
      family:
        name: demo-family
      readme:
        corporate_sponsors:
          - name: Acme Corp
            url: https://acme.example
            img_src: docs/images/acme.svg
            kind: compute
    YAML
    FileUtils.mkdir_p(File.join(@tmpdir, ".structuredmerge"))
    File.write(File.join(@tmpdir, ".structuredmerge", "kettle-family.yml"), "family:\n  name: stale\n")

    config = described_class.load(root: @tmpdir)

    expect(config.family_name).to eq("demo-family")
    expect(config.path).to eq(File.join(@tmpdir, ".kettle", "family.yml"))
    expect(File).not_to exist(File.join(@tmpdir, ".kettle-family.yml"))
    expect(File).not_to exist(File.join(@tmpdir, ".structuredmerge", "kettle-family.yml"))
    expect(File.read(config.path)).to include("# family comment preserved")
    expect(File.read(config.path)).not_to include("corporate_sponsors")
    expect(config.readme_corporate_sponsors).to eq([
      {"name" => "Acme Corp", "target_href" => "https://acme.example", "logo" => "docs/images/acme.svg", "kind" => "compute"}
    ])
  end

  it "loads family sponsors from .github/.kettle/sponsors.yml when .kettle/sponsors.yml is absent" do
    FileUtils.mkdir_p(File.join(@tmpdir, ".kettle"))
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), "family:\n  name: demo-family\n  mode: sibling_repos\n")
    FileUtils.mkdir_p(File.join(@tmpdir, ".github", ".kettle"))
    File.write(File.join(@tmpdir, ".github", ".kettle", "sponsors.yml"), <<~YAML)
      server:
        url: https://logos.galtzo.com
      sponsors:
        - name: HealthSherpa
          target_href: https://healthsherpa.com
          kind: financial
    YAML

    config = described_class.load(root: @tmpdir)

    expect(config.sponsors_config.dig("server", "url")).to eq("https://logos.galtzo.com")
    expect(config.readme_corporate_sponsors).to eq([
      {"name" => "HealthSherpa", "target_href" => "https://healthsherpa.com", "kind" => "financial"}
    ])
  end

  it "merges .kettle/sponsors.yml overrides over .github/.kettle/sponsors.yml" do
    FileUtils.mkdir_p(File.join(@tmpdir, ".kettle"))
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), "family:\n  name: demo-family\n  mode: sibling_repos\n")
    FileUtils.mkdir_p(File.join(@tmpdir, ".github", ".kettle"))
    File.write(File.join(@tmpdir, ".github", ".kettle", "sponsors.yml"), <<~YAML)
      server:
        url: https://logos.galtzo.com
      sponsors:
        - name: HealthSherpa
          target_href: https://healthsherpa.com
          kind: financial
        - name: GitHub
          target_href: https://github.com
          kind: services
    YAML
    File.write(File.join(@tmpdir, ".kettle", "sponsors.yml"), <<~YAML)
      sponsors:
        - name: SerpApi
          target_href: https://serpapi.com
          kind: financial
    YAML

    config = described_class.load(root: @tmpdir)

    expect(config.sponsors_config.dig("server", "url")).to eq("https://logos.galtzo.com")
    expect(config.readme_corporate_sponsors.map { |entry| entry["name"] }).to eq(%w[GitHub HealthSherpa SerpApi])
  end

  it "loads sibling ../.github/.kettle/sponsors.yml for monorepo families" do
    monorepo_root = File.join(@tmpdir, "ruby")
    FileUtils.mkdir_p(File.join(monorepo_root, ".kettle"))
    File.write(File.join(monorepo_root, ".kettle", "family.yml"), "family:\n  name: demo-mono\n  mode: monorepo\n")
    FileUtils.mkdir_p(File.join(@tmpdir, ".github", ".kettle"))
    File.write(File.join(@tmpdir, ".github", ".kettle", "sponsors.yml"), <<~YAML)
      sponsors:
        - name: Microsoft
          target_href: https://opensource.microsoft.com
          kind: compute
    YAML

    config = described_class.load(root: monorepo_root)

    expect(config.readme_corporate_sponsors).to eq([
      {"name" => "Microsoft", "target_href" => "https://opensource.microsoft.com", "kind" => "compute"}
    ])
  end

  it "filters sponsors with an only: member list per member while keeping org-wide sponsors for all members" do
    FileUtils.mkdir_p(File.join(@tmpdir, ".kettle"))
    File.write(File.join(@tmpdir, ".kettle", "family.yml"), "family:\n  name: demo-family\n  mode: sibling_repos\n")
    FileUtils.mkdir_p(File.join(@tmpdir, ".github", ".kettle"))
    File.write(File.join(@tmpdir, ".github", ".kettle", "sponsors.yml"), <<~YAML)
      server:
        url: https://logos.galtzo.com
      sponsors:
        - name: HealthSherpa
          target_href: https://healthsherpa.com
          kind: financial
        - name: Sonar (Tidelift)
          target_href: https://www.sonarsource.com
          until: "2026-12-31"
          kind: financial
          only:
            - oauth2
            - version_gem
    YAML

    config = described_class.load(root: @tmpdir)

    expect(config.sponsors_config_for("oauth2").fetch("sponsors").map { |s| s["name"] }).to eq(["HealthSherpa", "Sonar (Tidelift)"])
    expect(config.sponsors_config_for("auth-sanitizer").fetch("sponsors").map { |s| s["name"] }).to eq(["HealthSherpa"])
    expect(config.sponsors_config.fetch("sponsors").map { |s| s["name"] }).to eq(["HealthSherpa", "Sonar (Tidelift)"])
  end

  describe "lockfile normalization defaults" do
    before { allow(described_class).to receive(:normalize_lockfiles_by_default).and_call_original }

    it "normalizes lockfiles with the standard command when unconfigured" do
      config = described_class.new(root: Dir.pwd, path: nil, data: {})

      expect(config.normalize_lockfiles?).to be(true)
      expect(config.release_normalize_lockfiles?).to be(true)
      expect(config.normalize_lockfiles_command).to eq(described_class::DEFAULT_NORMALIZE_LOCKFILES_COMMAND)
      expect(config.normalize_lockfiles_command).to start_with("bundle update nomono && ")
      expect(config.normalize_lockfiles_command).to include("bundle lock --add-platform=x86_64-linux-musl")
      expect(config.normalize_lockfiles_command).to end_with("bundle lock --add-checksums")
    end

    it "honors an explicit opt-out" do
      config = described_class.new(root: Dir.pwd, path: nil, data: {"template" => {"normalize_lockfiles" => false}})

      expect(config.normalize_lockfiles?).to be(false)
      expect(config.release_normalize_lockfiles?).to be(false)
    end

    it "honors an explicit command" do
      config = described_class.new(root: Dir.pwd, path: nil, data: {"template" => {"normalize_lockfiles_command" => "bundle lock"}})

      expect(config.normalize_lockfiles_command).to eq("bundle lock")
    end
  end
end
