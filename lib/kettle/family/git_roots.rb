# frozen_string_literal: true

require "open3"

module Kettle
  module Family
    # Resolves the git work tree root for a path. Members of a monorepo share
    # one root, so commands that act on the repository (push, pull, rebase)
    # should run once per root rather than once per member.
    module GitRoots
      CACHE = {}
      CACHE_MUTEX = Mutex.new

      module_function

      # Absolute git toplevel for +path+, or the expanded path itself when it
      # is not inside a git work tree. Only successful lookups are cached.
      def root_for(path)
        key = File.expand_path(path.to_s)
        cached = CACHE_MUTEX.synchronize { CACHE[key] }
        return cached if cached

        stdout, _stderr, status = Open3.capture3("git", "rev-parse", "--show-toplevel", chdir: key)
        return key unless status.success?

        CACHE_MUTEX.synchronize { CACHE[key] = stdout.strip }
      rescue SystemCallError
        key
      end

      # True when +path+ is inside a git work tree.
      def repository?(path)
        _stdout, _stderr, status = Open3.capture3("git", "rev-parse", "--is-inside-work-tree", chdir: File.expand_path(path.to_s))
        status.success?
      rescue SystemCallError
        false
      end

      # Members grouped by git root, preserving member order.
      def group(members)
        Array(members).group_by { |member| root_for(member.root) }
      end

      # The first member of each distinct git root.
      def unique(members)
        group(members).values.map(&:first)
      end

      def clear_cache!
        CACHE_MUTEX.synchronize { CACHE.clear }
      end
    end
  end
end
