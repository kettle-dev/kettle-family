# frozen_string_literal: true

require "json"
require "open3"

module Kettle
  module Family
    # Evaluate the member's actual Gemfile in a separate Ruby process without
    # resolving the bundle or changing its lockfile.
    class GemfileProbe
      SCRIPT = <<~RUBY
        require "bundler"
        require "json"
        require "stringio"

        output = $stdout
        $stdout = StringIO.new
        dsl = Bundler::Dsl.new
        dsl.eval_gemfile(ARGV.fetch(0))
        requirements = Hash.new { |h, k| h[k] = [] }
        dsl.gemspecs.each do |spec|
          spec.runtime_dependencies.each { |dep| requirements[dep.name].concat(dep.requirement.as_list) }
        end
        paths = dsl.dependencies.filter_map do |dep|
          next unless dep.source.is_a?(Bundler::Source::Path)
          next if dep.source.is_a?(Bundler::Source::Git)

          root = File.expand_path(dep.source.path.to_s, File.dirname(ARGV.fetch(0)))
          version = begin
            Dir.chdir(root) do
              Dir.glob("*.gemspec").filter_map { |path| Gem::Specification.load(File.expand_path(path)) }
                .find { |spec| spec.name == dep.name }&.version&.to_s
            end
          rescue StandardError, LoadError, SyntaxError
            nil
          end
          {"name" => dep.name, "path" => dep.source.path.to_s,
           "version" => version, "requirements" => dep.requirement.as_list + requirements[dep.name]}
        end
        $stdout = output
        puts JSON.generate(paths)
      RUBY

      def self.call(member:, env:, mise_adapter: nil, **options)
        gemfile = File.join(member.root, "Gemfile")
        unless File.file?(gemfile)
          return {"paths" => []} unless member.gemspec_path

          return {"error" => "Gemfile not found at #{gemfile}"}
        end

        child_env = env.to_h.merge("BUNDLE_GEMFILE" => gemfile)
        argv = ["ruby", "-e", SCRIPT, gemfile]
        argv = mise_adapter.exec_argv(member_root: member.root, argv: argv) if mise_adapter
        stdout, stderr, status = Open3.capture3(child_env, *argv, chdir: member.root, unsetenv_others: true)
        return {"error" => stderr.strip.empty? ? stdout.strip : stderr.strip} unless status.success?

        {"paths" => JSON.parse(stdout)}
      rescue JSON::ParserError, SystemCallError => e
        {"error" => "#{e.class}: #{e.message}"}
      end
    end
  end
end
