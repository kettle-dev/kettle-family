# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Kettle::Family::Workflow do
  describe "worktree mise env pins" do
    subject(:workflow) { described_class.allocate }

    around do |example|
      Dir.mktmpdir("worktree-env-pins") do |dir|
        @source = File.join(dir, "checkout")
        @worktree = File.join(@source, "tmp", "worktrees", "alpha")
        FileUtils.mkdir_p(File.join(@source, "gems", "alpha"))
        example.run
      end
    end

    let(:member_root) { File.join(@source, "gems", "alpha") }

    def pins
      workflow.send(:worktree_mise_env_pins, @source, @worktree, member_root)
    end

    it "pins values that escape the checkout and lets in-checkout values follow the worktree" do
      File.write(File.join(@source, "mise.toml"), <<~TOML)
        [env]
        CORE_DEV = "{{config_root}}/../core" # sibling checkout
        GEMS_DEV = "{{config_root}}/gems"
        PLAIN = "x"

        [tasks.t]
        run = "echo {{config_root}}/../elsewhere"
      TOML

      expect(pins).to eq("CORE_DEV" => File.expand_path(File.join(@source, "..", "core")))
    end

    it "drops a pin when a deeper config overrides the key" do
      File.write(File.join(@source, "mise.toml"), %([env]\nCORE_DEV = "{{config_root}}/../core"\n))
      File.write(File.join(member_root, "mise.toml"), %([env]\nCORE_DEV = "false"\n))

      expect(pins).to eq({})
    end

    it "attaches pins to the relocated member, which the runner applies after mise" do
      File.write(File.join(@source, "mise.toml"), %([env]\nCORE_DEV = "{{ config_root }}/../core"\n))
      member = Kettle::Family::Member.new("alpha", member_root)

      relocated = workflow.send(:relocate_member_to_worktree, member, @worktree, source_root: @source)

      expect(relocated.root).to eq(File.join(@worktree, "gems", "alpha"))
      expect(relocated.env_pins).to eq("CORE_DEV" => File.expand_path(File.join(@source, "..", "core")))
      expect(member.env_pins).to be_nil
    end

    it "makes the command runner inject pins after mise, letting explicit env win" do
      File.write(File.join(member_root, "mise.toml"), "")
      adapter = instance_double(Kettle::Family::MiseAdapter)
      allow(adapter).to receive(:exec_argv) { |**kwargs| kwargs }
      runner = Kettle::Family::CommandRunner.new(execute: false, mise_adapter: adapter)
      member = Kettle::Family::Member.new("alpha", member_root).tap { |m| m.env_pins = {"CORE_DEV" => "/pinned", "OTHER" => "/o"} }

      call = runner.send(:command_argv, member: member, command: ["true"], env: {"OTHER" => "/explicit"})

      expect(call.fetch(:set_env)).to eq("CORE_DEV" => "/pinned", "OTHER" => "/explicit")
    end
  end
end
