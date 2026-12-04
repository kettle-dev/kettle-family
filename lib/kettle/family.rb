# frozen_string_literal: true

require_relative "family/member"
require_relative "family/git_roots"
require_relative "family/command_result"
require_relative "family/release_state_result"
require_relative "family/mise_adapter"
require_relative "family/command_runner"
require_relative "family/bundler_retry"
require_relative "family/readiness_check"
require_relative "family/published_version_check"
require_relative "family/bundler_version_check"
require_relative "family/branch_checkout_check"
require_relative "family/remote_check"
require_relative "family/changelog_check"
require_relative "family/git_status"
require_relative "family/branch_lane_audit"
require_relative "family/config"
require_relative "family/secrets"
require_relative "family/secrets_broker"
require_relative "family/branch_target_config"
require_relative "family/release_state_event_tape"
require_relative "family/member_reporter"
require_relative "family/concurrency"
require_relative "family/release_state_check"
require_relative "family/release_reconciler"
require_relative "family/gem_uninstall_support"
require_relative "family/member_loader"
require_relative "family/unreleased_gem_cleanup"
require_relative "family/blocker_cleanup"
require_relative "family/family_root"
require_relative "family/clean_installed"
require_relative "family/release_pre_clean"
require_relative "family/local_install"
require_relative "family/nomono_bootstrap"
require_relative "family/debugger_bootstrap"
require_relative "family/appraisal_bootstrap"
require_relative "family/release_waves"
require_relative "family/release_graph"
require_relative "family/execution_profile"
require_relative "family/mise_tasks"
require_relative "family/ci_monitor"
require_relative "family/workflow"
require_relative "family/discovery"
require_relative "family/orderer"
require_relative "family/selection"
require_relative "family/report"
require_relative "family/cli"
require_relative "family/version"

module Kettle
  module Family
    class Error < StandardError; end

    autoload :DependencyFloor, "kettle/family/dependency_floor"
    autoload :VersionBump, "kettle/family/version_bump"

    # Default MiseAdapter for the whole family stack. CommandRunner, Workflow,
    # and CLI use this when no adapter is injected; specs swap it to control
    # mise availability without spawning the real binary (mise is operational
    # glue, absent in CI).
    #
    # @return [MiseAdapter]
    # rubocop:disable ThreadSafety/ClassInstanceVariable
    def self.mise_adapter
      @mise_adapter ||= MiseAdapter.new
    end
    # rubocop:enable ThreadSafety/ClassInstanceVariable

    # @param adapter [MiseAdapter]
    # rubocop:disable ThreadSafety/ClassInstanceVariable
    def self.mise_adapter=(adapter)
      @mise_adapter = adapter
    end
    # rubocop:enable ThreadSafety/ClassInstanceVariable

    # kettle-jem plugin registration (kettle-jem-appraisals pattern). The gem
    # name "kettle-family" resolves to this module as the plugin handle, and
    # kettle-jem calls +register_kettle_jem_plugin(registrar)+ on it when the
    # family opts in via `plugins: [kettle-family]` in its kettle-jem config.
    module_function

    def register_kettle_jem_plugin(registrar)
      registrar.on_phase("remaining_files", timing: :after) do |context:, **|
        # kettle-jem passes a PluginContext object; materialize_managed_suite
        # takes the same Hash shape the CLI and workflow pass.
        project_root = context.respond_to?(:project_root) ? context.project_root : context[:project_root]
        suite_result = MiseTasks.materialize_managed_suite(context: {project_root: project_root})
        MiseTasks.warn_redefinitions(suite_result&.redefinitions)
      end
    end
  end
end
