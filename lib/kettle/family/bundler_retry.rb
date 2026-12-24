# frozen_string_literal: true

module Kettle
  module Family
    # Retry transient Bundler races in family-level template phases (issue #107).
    #
    # Parallel `kettle-family template` runs Bundler in many processes against
    # the same global git-gem checkouts. Bundler rewrites a git gem's gemspec in
    # place (not atomically) after install, so a `bundler/setup` that reads it
    # mid-write sees no specification and crashes. The read succeeds seconds
    # later once the writer finishes, so these failures are retried with
    # exponential backoff (about 46 seconds total) before a phase may fail.
    # Genuine failures (lint offenses, missing files) never match the
    # signatures and are never retried.
    module BundlerRetry
      # Phases whose commands invoke Bundler and may hit the shared-checkout
      # race. The member template command is included because a race escaping
      # kettle-jem's own retry (structuredmerge-ruby 46a1e63c6) surfaces here.
      # prepare_template_dependencies is deliberately absent: the workflow owns
      # its transient retry there (a3bd0ff1) and reports it as the distinct
      # "prepare_template_dependencies_retry" phase — decorating it too would
      # mask that phase and duplicate the wait.
      RETRYABLE_PHASES = %w[prepare_lockfiles normalize_lockfiles template bup bupb update-bundler].freeze

      # Total attempts per phase call (initial attempt plus retries).
      ATTEMPTS = 6
      # Exponential backoff between attempts: 46 seconds total, tens of seconds.
      BACKOFF_SECONDS = [2.0, 4.0, 8.0, 16.0, 16.0].freeze

      # Bounded stderr tail kept on streamed CommandResults so transient
      # failures can be classified even when the command's output was streamed
      # live (and the full text is therefore not retained).
      STDERR_TAIL_LIMIT = 16 * 1024

      TRANSIENT_ERRORS = [
        "isn't a Gem::Specification (NilClass instead)",
        "undefined method 'content_address' for nil",
        "was missing or broken. Try running `gem pristine ",
        "Text file busy",
        "Text+file+busy"
      ].freeze

      class << self
        # @return [Boolean] true when the result's output matches a known
        #   transient Bundler race signature.
        def transient?(result)
          text = [result.stdout, result.stderr].join("\n")
          TRANSIENT_ERRORS.any? { |signature| text.include?(signature) }
        end
      end

      # Decorator around a CommandRunner that retries RETRYABLE_PHASES when a
      # result classifies as a transient Bundler race. All other results
      # (including genuine failures) pass through on the first attempt.
      #
      # The sleeper is injectable so specs can assert backoff without waiting.
      class Runner
        def initialize(runner, sleeper: nil, **options)
          @runner = runner
          @sleeper = sleeper || ->(seconds) { sleep(seconds) }
        end

        def call(member:, phase:, **options)
          return @runner.call(member: member, phase: phase, **options) unless BundlerRetry::RETRYABLE_PHASES.include?(phase.to_s)

          attempts = 1
          result = @runner.call(member: member, phase: phase, **options)
          until result.ok? || !BundlerRetry.transient?(result) || attempts >= BundlerRetry::ATTEMPTS
            @sleeper.call(BundlerRetry::BACKOFF_SECONDS[attempts - 1])
            attempts += 1
            result = @runner.call(member: member, phase: phase, **options)
          end
          result.attempts = attempts if result.respond_to?(:attempts=)
          result
        end
      end
    end
  end
end
