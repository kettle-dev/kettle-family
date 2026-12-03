# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require "yaml"
require "kettle/family"

setup do
  @tmpdir = Dir.mktmpdir("kettle-family-discovery-duel")
  FileUtils.mkdir_p(File.join(@tmpdir, ".kettle"))

  member_names = (1..16).map { |index| format("gem-%<index>02d", index: index) }
  File.write(
    File.join(@tmpdir, ".kettle", "family.yml"),
    YAML.dump(
      "family" => {"name" => "duel-family", "mode" => "sibling_repos"},
      "members" => {"roots" => member_names}
    )
  )

  member_names.each_with_index do |name, idx|
    root = File.join(@tmpdir, name)
    FileUtils.mkdir_p(File.join(root, "lib", name.tr("-", "_")))
    File.write(File.join(root, "lib", name.tr("-", "_"), "version.rb"), "VERSION = '1.0.0'\n")
    dep_line = idx.positive? ? %(  spec.add_dependency "#{member_names[idx - 1]}"\n) : ""
    File.write(File.join(root, "#{name}.gemspec"), <<~RUBY)
      Gem::Specification.new do |spec|
        spec.name = "#{name}"
        spec.version = "1.0.0"
      #{dep_line}end
    RUBY
    File.write(File.join(root, "Gemfile"), "source 'https://rubygems.org'\ngemspec\n")

    # Realistic scratch/vendored/fixture noise that discovery must prune without
    # spawning per-file git check-ignore subprocesses.
    %w[tmp/scratch vendor/bundle spec/fixtures].each do |noise_dir|
      dir = File.join(root, noise_dir)
      FileUtils.mkdir_p(dir)
      4.times do |n|
        File.write(File.join(dir, "noise-#{n}.gemspec"), "Gem::Specification.new { |s| s.name = 'noise-#{n}' }\n")
      end
    end
  end

  # Hidden dot-directory baseline worktree (like Duel's own ../<dot-hash> cache)
  hidden = File.join(@tmpdir, ".deadbeef0123")
  FileUtils.mkdir_p(hidden)
  File.write(File.join(hidden, "gem-01.gemspec"), "Gem::Specification.new { |s| s.name = 'gem-01'; s.version = '1.0.0' }\n")

  @config = Kettle::Family::Config.load(root: @tmpdir)
end

teardown do
  FileUtils.rm_rf(@tmpdir) if @tmpdir && Dir.exist?(@tmpdir)
end

duel "discovery: 16 sibling repos with scratch gemspecs" do
  Kettle::Family::Discovery.new(config: @config).members
end
