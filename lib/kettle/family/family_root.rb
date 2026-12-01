# frozen_string_literal: true

module Kettle
  module Family
    # Identity of the family root as a workflow participant, kept discrete from
    # the members.
    #
    # The family root (the repository holding the shared Gemfile.lock, mise
    # tasks, and changelog) is not a member, but it runs commands and reports
    # results under a name, and the family's name is the natural one. When a
    # member shares that name (the kettle-dev member inside the kettle-dev
    # family) every name-keyed structure — progress rows, started/failed
    # bookkeeping, result grouping, release state — would merge the two. So the
    # root takes a distinct name exactly when a member would collide with it;
    # otherwise it keeps the family name and existing output is unchanged.
    module FamilyRoot
      SUFFIX = " (family root)"

      # @param config [#family_name]
      # @param members [Array<#name>] members the root will be reported next to
      # @return [String]
      def self.name(config, members = [])
        family_name = config.family_name.to_s
        collides = Array(members).any? { |member| member.name.to_s == family_name }
        collides ? "#{family_name}#{SUFFIX}" : family_name
      end

      # The root as a Member, for running commands in config.root.
      def self.member(config, members = [], version_file: nil, **options)
        Member.new(
          name: name(config, members),
          root: config.root,
          gemspec_path: nil,
          version_file: version_file,
          version: nil,
          dependencies: []
        )
      end
    end
  end
end
