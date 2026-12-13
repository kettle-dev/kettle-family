# frozen_string_literal: true

module Kettle
  module Family
    # The org `.github` repository checked out at <family-root>/.github in a
    # sibling-repo family: the tracked home of the family config
    # (.kettle/family.yml) and of the root tooling RootSync copies to the
    # family root (mise.toml, mise-family.tasks.toml, Gemfile, bin/*).
    #
    # It is not a gem member, but it is a git project the family depends on,
    # so git commands sync it, root-tooling writers update it (not the
    # untracked root copies RootSync would overwrite), and readiness checks
    # report its state. Absent for monorepos, whose in-repo .github is part of
    # the root repository.
    module ConfigProject
      DIR = ".github"
      SUFFIX = " (.github)"

      module_function

      # @param family_root [String]
      def root(family_root)
        File.join(File.expand_path(family_root), DIR)
      end

      # @param family_root [String]
      def present?(family_root)
        RootSync.new(root: family_root).checkout?
      end

      # The config project as a Member, for running git commands in it.
      # @param config [Config]
      def member(config)
        Member.new(
          name: "#{config.family_name}#{SUFFIX}",
          root: root(config.root),
          gemspec_path: nil,
          version: nil,
          dependencies: []
        )
      end
    end
  end
end
