# frozen_string_literal: true

require_relative "family/version"

module Kettle
  module Family
    class Error < StandardError; end

    autoload :AppraisalBootstrap, "kettle/family/appraisal_bootstrap"
    autoload :BlockerCleanup, "kettle/family/blocker_cleanup"
    autoload :BranchCheckoutCheck, "kettle/family/branch_checkout_check"
    autoload :BranchStackRequirement, "kettle/family/branch_stack_requirement"
    autoload :ConfigProject, "kettle/family/config_project"
    autoload :GemfileProbe, "kettle/family/gemfile_probe"
    autoload :MergedBranchCheck, "kettle/family/merged_branch_check"
    autoload :BranchLaneAudit, "kettle/family/branch_lane_audit"
    autoload :BranchTargetConfig, "kettle/family/branch_target_config"
    autoload :BumpRec, "kettle/family/bump_rec"
    autoload :BundlerRetry, "kettle/family/bundler_retry"
    autoload :BundlerVersionCheck, "kettle/family/bundler_version_check"
    autoload :ChangelogCheck, "kettle/family/changelog_check"
    autoload :CiMonitor, "kettle/family/ci_monitor"
    autoload :RepoActivity, "kettle/family/repo_activity"
    autoload :ForumActivity, "kettle/family/forum_activity"
    autoload :CleanInstalled, "kettle/family/clean_installed"
    autoload :CLI, "kettle/family/cli"
    autoload :Cloner, "kettle/family/cloner"
    autoload :CommandResult, "kettle/family/command_result"
    autoload :CommandRunner, "kettle/family/command_runner"
    autoload :Concurrency, "kettle/family/concurrency"
    autoload :Config, "kettle/family/config"
    autoload :DebuggerBootstrap, "kettle/family/debugger_bootstrap"
    autoload :DependencyFloor, "kettle/family/dependency_floor"
    autoload :Discovery, "kettle/family/discovery"
    autoload :ExecutionProfile, "kettle/family/execution_profile"
    autoload :FamilyConfigUpdater, "kettle/family/family_config_updater"
    autoload :FamilyRoot, "kettle/family/family_root"
    autoload :GemUninstallSupport, "kettle/family/gem_uninstall_support"
    autoload :GitRoots, "kettle/family/git_roots"
    autoload :GitStatus, "kettle/family/git_status"
    autoload :LocalInstall, "kettle/family/local_install"
    autoload :Member, "kettle/family/member"
    autoload :MemberLoader, "kettle/family/member_loader"
    autoload :MemberReporter, "kettle/family/member_reporter"
    autoload :MiseAdapter, "kettle/family/mise_adapter"
    autoload :MiseTasks, "kettle/family/mise_tasks"
    autoload :NomonoBootstrap, "kettle/family/nomono_bootstrap"
    autoload :Orderer, "kettle/family/orderer"
    autoload :Paths, "kettle/family/paths"
    autoload :PublishedVersionCheck, "kettle/family/published_version_check"
    autoload :ReadinessCheck, "kettle/family/readiness_check"
    autoload :RebaseCheck, "kettle/family/rebase_check"
    autoload :ReleaseGraph, "kettle/family/release_graph"
    autoload :ReleasePreClean, "kettle/family/release_pre_clean"
    autoload :ReleaseReconciler, "kettle/family/release_reconciler"
    autoload :ReleaseStateCheck, "kettle/family/release_state_check"
    autoload :ReleaseStateEventTape, "kettle/family/release_state_event_tape"
    autoload :ReleaseStateResult, "kettle/family/release_state_result"
    autoload :ReleaseWaves, "kettle/family/release_waves"
    autoload :RemoteCheck, "kettle/family/remote_check"
    autoload :Report, "kettle/family/report"
    autoload :RootSync, "kettle/family/root_sync"
    autoload :Secrets, "kettle/family/secrets"
    autoload :Selection, "kettle/family/selection"
    autoload :UnreleasedGemCleanup, "kettle/family/unreleased_gem_cleanup"
    autoload :VersionBump, "kettle/family/version_bump"
    autoload :Workflow, "kettle/family/workflow"
    autoload :WorkflowProgress, "kettle/family/workflow_progress"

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
