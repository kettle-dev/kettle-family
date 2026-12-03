# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require "kettle/family"

setup do
  @tmpdir = Dir.mktmpdir("kettle-family-planning-duel")
  @source_root = File.join(@tmpdir, "worktree")
  @destination_root = File.join(@tmpdir, "repo")
  @source_dir = File.join(@source_root, "gems", "gem-34")
  @destination_dir = File.join(@destination_root, "gems", "gem-34")
  FileUtils.mkdir_p([@source_dir, @destination_dir])

  # 34-member layered DAG modeled on structuredmerge/ruby (4 layers with cross-layer edges).
  @members = Array.new(34) do |index|
    number = index + 1
    name = format("gem-%<number>02d", number: number)
    deps =
      if number <= 6
        []
      elsif number <= 16
        [format("gem-%<dep>02d", dep: ((number - 7) % 6) + 1)]
      elsif number <= 28
        [
          format("gem-%<dep>02d", dep: ((number - 17) % 6) + 1),
          format("gem-%<dep>02d", dep: ((number - 17) % 10) + 7)
        ]
      else
        [
          format("gem-%<dep>02d", dep: ((number - 29) % 10) + 7),
          format("gem-%<dep>02d", dep: ((number - 29) % 12) + 17)
        ]
      end
    release_deps = deps + ((number > 10) ? [format("gem-%<dep>02d", dep: ((number - 1) % 6) + 1)] : [])

    Kettle::Family::Member.new(
      name: name,
      root: File.join(@destination_root, "gems", name),
      gemspec_path: File.join(@destination_root, "gems", name, "#{name}.gemspec"),
      version_file: File.join(@destination_root, "gems", name, "lib", "#{name}/version.rb"),
      version: "1.0.0",
      dependencies: deps,
      release_dependencies: release_deps.uniq
    )
  end

  @configured_waves = [
    %w[gem-01 gem-02 gem-03 gem-04 gem-05 gem-06],
    %w[gem-07 gem-08 gem-09 gem-10 gem-11 gem-12]
  ]
  @hints = %w[gem-03 gem-01 gem-10 gem-20]
  @waves = Kettle::Family::ReleaseWaves.new(members: @members, configured_waves: @configured_waves).waves

  @lockfile = File.join(@destination_dir, "Gemfile.lock")
  path_sections = @members.map do |member|
    <<~SECTION
      PATH
        remote: ../#{member.name}
        specs:
          #{member.name} (1.0.0)
    SECTION
  end
  @lockfile_content = <<~LOCKFILE
    #{path_sections.join("\n")}
    PATH
      remote: .
      specs:
        gem-34 (1.0.0)

    GEM
      remote: https://rubygems.org/
      specs:
        rake (13.2.1)

    PLATFORMS
      ruby

    DEPENDENCIES
      gem-34!
      rake
  LOCKFILE

  config = Kettle::Family::Config.new(
    root: @destination_root,
    path: File.join(@destination_root, ".kettle", "family.yml"),
    data: {"family" => {"name" => "duel-family"}}
  )
  @workflow = Kettle::Family::Workflow.new(command: "template", config: config, members: @members)
end

teardown { FileUtils.rm_rf(@tmpdir) if @tmpdir && Dir.exist?(@tmpdir) }

duel "planning: order + release waves + selection (34-member DAG)" do
  ordered = Kettle::Family::Orderer.new(members: @members, mode: "dependency", hints: @hints).ordered
  waves = Kettle::Family::ReleaseWaves.new(members: ordered, configured_waves: @configured_waves).waves
  Kettle::Family::Selection.new(members: ordered, waves: waves).apply(
    only: "wave2,wave3,gem-34",
    exclude: "gem-12,gem-20",
    start_at: "gem-09"
  )
end

duel "workflow: rebase_lockfile_path_remotes (35 PATH remotes)" do
  File.write(@lockfile, @lockfile_content)
  @workflow.send(
    :rebase_lockfile_path_remotes,
    @lockfile,
    source_dir: @source_dir,
    source_root: @source_root,
    destination_root: @destination_root
  )
end
