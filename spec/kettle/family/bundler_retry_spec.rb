# frozen_string_literal: true

require "tmpdir"

TRANSIENT_SIGNATURE = "isn't a Gem::Specification (NilClass instead)"

# A thread-safe plain fake runner (no doubles) returning scripted results.
class ScriptedRunner
  attr_reader :calls

  def initialize(results)
    @results = results
    @calls = 0
  end

  def call(member:, phase:, **_options)
    @calls += 1
    @results.fetch(@calls - 1, @results.last)
  end
end

RSpec.describe Kettle::Family::BundlerRetry do
  around do |example|
    Dir.mktmpdir("kettle-family-bundler-retry-spec") do |dir|
      @tmpdir = dir
      example.run
    end
  end

  def member_at(name)
    Kettle::Family::Member.new(name: name, root: @tmpdir, gemspec_path: File.join(@tmpdir, "#{name}.gemspec"), version: "1.0.0", dependencies: [])
  end

  def result_for(success:, stdout: "", stderr: "", output_streamed: false)
    Kettle::Family::CommandResult.new(
      member_name: "alpha",
      phase: "template",
      status: success ? 0 : 1,
      success: success,
      stdout: stdout,
      stderr: stderr,
      skipped: false,
      output_streamed: output_streamed
    )
  end

  describe ".transient?" do
    it "classifies the known transient Bundler races from stderr" do
      transient_stderr = result_for(success: false, stderr: "#{TRANSIENT_SIGNATURE}\n", output_streamed: true)
      expect(described_class.transient?(transient_stderr)).to be(true)

      transient_address = result_for(success: false, stderr: "undefined method 'content_address' for nil\n")
      expect(described_class.transient?(transient_address)).to be(true)

      transient_gemspec = result_for(
        success: false,
        stderr: "The gemspec for rubocop-packaging-0.6.0 at /gems/bundler/gems/rubocop-packaging-3539ba858d37/rubocop-packaging.gemspec was missing or broken. Try running `gem pristine rubocop-packaging -v 0.6.0` to fix the cached spec. (Bundler::GemspecError)\n",
        output_streamed: true
      )
      expect(described_class.transient?(transient_gemspec)).to be(true)

      transient_busy = result_for(success: false, stderr: "Errno::ETXTBSY: Text file busy - /gems/bin/kettle-jem\n")
      expect(described_class.transient?(transient_busy)).to be(true)

      transient_busy_url = result_for(
        success: false,
        stderr: "https://github.com/ruby/rubygems/search?q=Text+file+busy+-+%2Fgems%2Fbin%2Fkettle-jem&type=Issues\n",
        output_streamed: true
      )
      expect(described_class.transient?(transient_busy_url)).to be(true)
    end

    it "classifies streamed output (stderr tail only) the same way" do
      result = result_for(success: false, stderr: "last line #{TRANSIENT_SIGNATURE}\n", output_streamed: true)
      expect(described_class.transient?(result)).to be(true)
    end

    it "does not classify genuine failures as transient" do
      result = result_for(success: false, stderr: "RuboCop offenses detected\n")
      expect(described_class.transient?(result)).to be(false)
    end
  end

  describe Kettle::Family::BundlerRetry::Runner do
    let(:sleeps) { [] }
    let(:sleeper) { ->(seconds) { sleeps << seconds } }

    it "retries a transient failure and reports success with the attempt count" do
      inner = ScriptedRunner.new([
        result_for(success: false, stderr: "#{TRANSIENT_SIGNATURE}\n", output_streamed: true),
        result_for(success: true, stdout: "template ok\n", output_streamed: true)
      ])
      runner = described_class.new(inner, sleeper: sleeper)

      final = runner.call(member: member_at("alpha"), phase: "template", command: ["fake", "command"])

      expect(final.ok?).to be(true)
      expect(final.attempts).to eq(2)
      expect(inner.calls).to eq(2)
      expect(sleeps).to eq([2.0])
    end

    it "does not retry a genuine failure" do
      inner = ScriptedRunner.new([result_for(success: false, stderr: "RuboCop offenses detected\n")])
      runner = described_class.new(inner, sleeper: sleeper)

      final = runner.call(member: member_at("alpha"), phase: "template", command: ["fake", "command"])

      expect(final.ok?).to be(false)
      expect(final.attempts).to eq(1)
      expect(inner.calls).to eq(1)
      expect(sleeps).to be_empty
    end

    it "fails after the bounded attempts when the race never clears, with the original error text" do
      inner = ScriptedRunner.new([result_for(success: false, stderr: "#{TRANSIENT_SIGNATURE}\n")])
      runner = described_class.new(inner, sleeper: sleeper)

      final = runner.call(member: member_at("alpha"), phase: "template", command: ["fake", "command"])

      expect(final.ok?).to be(false)
      expect(final.attempts).to eq(Kettle::Family::BundlerRetry::ATTEMPTS)
      expect(inner.calls).to eq(Kettle::Family::BundlerRetry::ATTEMPTS)
      expect(sleeps).to eq([2.0, 4.0, 8.0, 16.0, 16.0])
      expect(sleeps.sum).to eq(46.0)
      expect(final.stderr).to include(TRANSIENT_SIGNATURE)
    end

    it "does not retry prepare_template_dependencies (the workflow owns its _retry phase) or non-Bundler phases" do
      inner = ScriptedRunner.new([result_for(success: false, stderr: "#{TRANSIENT_SIGNATURE}\n")])
      runner = described_class.new(inner, sleeper: sleeper)

      prepared = runner.call(member: member_at("alpha"), phase: "prepare_template_dependencies", command: ["fake", "command"])
      expect(prepared.ok?).to be(false)
      expect(inner.calls).to eq(1)

      synced = runner.call(member: member_at("alpha"), phase: "template_sync", command: ["git", "pull"])
      expect(synced.ok?).to be(false)
      expect(inner.calls).to eq(2)
      expect(sleeps).to be_empty
    end
  end

  describe "streamed stderr bounding (CommandRunner)" do
    before do
      Kettle::Family.mise_adapter = build_mise_adapter(executable: nil)
    end

    it "keeps only a bounded tail of stderr when output is streamed" do
      member = member_at("alpha")
      script = File.join(@tmpdir, "fail_with_tail.rb")
      File.write(script, <<~RUBY)
        warn "filler-line-#{"x" * 20}\n" * 2000
        warn "#{TRANSIENT_SIGNATURE}"
        exit 1
      RUBY
      lines = []
      runner = Kettle::Family::CommandRunner.new(execute: true)
      result = runner.call(
        member: member,
        phase: "template",
        command: ["ruby", script],
        stdout_line_handler: ->(line) { lines << line }
      )

      expect(result.ok?).to be(false)
      expect(result.output_streamed?).to be(true)
      expect(result.stderr.length).to be <= Kettle::Family::BundlerRetry::STDERR_TAIL_LIMIT
      expect(result.stderr).to end_with("#{TRANSIENT_SIGNATURE}\n")
    end

    it "keeps full stderr when output is not streamed" do
      member = member_at("alpha")
      runner = Kettle::Family::CommandRunner.new(execute: true)
      script = File.join(@tmpdir, "fail_full.rb")
      File.write(script, <<~RUBY)
        warn "filler-line-#{"x" * 20}\n" * 2000
        warn "#{TRANSIENT_SIGNATURE}"
        exit 1
      RUBY
      result = runner.call(member: member, phase: "template", command: ["ruby", script])

      expect(result.ok?).to be(false)
      expect(result.output_streamed?).to be(false)
      expect(result.stderr.length).to be > Kettle::Family::BundlerRetry::STDERR_TAIL_LIMIT
      expect(result.stderr).to include("filler-line-")
    end
  end
end
