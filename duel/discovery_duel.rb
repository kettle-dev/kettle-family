# frozen_string_literal: true

require "gem_mine"
require "tmpdir"
require "yaml"
require "kettle/family"

setup do
  @tmpdir = Dir.mktmpdir("kettle-family-discovery-duel")
  FileUtils.mkdir_p(File.join(@tmpdir, ".kettle"))

  member_names = (1..8).map { |index| format("gem-%<index>02d", index: index) }
  File.write(
    File.join(@tmpdir, ".kettle", "family.yml"),
    YAML.dump("family" => {"name" => "duel-family", "mode" => "sibling_repos"}, "members" => {"roots" => member_names})
  )

  member_names.each do |name|
    root = File.join(@tmpdir, name)
    GemMine.scaffold(name, root: root, build: false, install: false)
    %w[tmp/scratch vendor/bundle spec/fixtures].each do |noise|
      GemMine.scaffold("noise", root: File.join(root, noise), build: false, install: false)
    end
  end
  GemMine.scaffold("gem-01", root: File.join(@tmpdir, ".deadbeef0123"), build: false, install: false)

  @config = Kettle::Family::Config.load(root: @tmpdir)
end

teardown { GemMine.clean(@tmpdir) }

duel "discovery: sibling repos with scratch gemspecs" do
  Kettle::Family::Discovery.new(config: @config).members
end
