<a href="https://github.com/kettle-dev"><img alt="kettle-dev Logo by GitHub" src="https://github.com/kettle-dev.png?size=192" width="14%" align="right"/></a>

# 👩‍👩‍👧‍👧 Kettle::Family

[![Version][👽versioni]][👽version] [![Ruby Users Forum][✉️ruby-forum-top-img]][✉️ruby-forum] [![GitHub tag (latest SemVer)][⛳️tag-img]][⛳️tag] [![License: AGPL-3.0-only][📄license-img]][📄license] [![Total downloads][👽dl-ranki]][👽dl-rank] [![CodeCov Test Coverage][🏀codecovi]][🏀codecov] [![Coveralls Test Coverage][🏀coveralls-img]][🏀coveralls] [![QLTY Test Coverage][🏀qlty-covi]][🏀qlty-cov] [![QLTY Maintainability][🏀qlty-mnti]][🏀qlty-mnt] [![CI Heads][🚎3-hd-wfi]][🚎3-hd-wf] [![CI Runtime Dependencies @ HEAD][🚎12-crh-wfi]][🚎12-crh-wf] [![CI Current][🚎11-c-wfi]][🚎11-c-wf] [![Deps Locked][🚎13-🔒️-wfi]][🚎13-🔒️-wf] [![Deps Unlocked][🚎14-🔓️-wfi]][🚎14-🔓️-wf] [![CI Test Coverage][🚎2-cov-wfi]][🚎2-cov-wf] [![CI Style][🚎5-st-wfi]][🚎5-st-wf] [![Duel][⚔️duel-img]][⚔️duel]

`if ci_badges.map(&:color).detect { it != "green"}` ☝️ [let me know on Discord][✉️discord-invite] or [RubyForum][✉️ruby-forum], as I may have missed the notification.

`if ci_badges.map(&:color).all? { it == "green"}` 👇️ send money so I can do more of this. FLOSS maintenance is now my full-time job.

[![OpenCollective Backers][🖇osc-backers-i]][🖇osc-backers] [![OpenCollective Sponsors][🖇osc-sponsors-i]][🖇osc-sponsors] [![Sponsor Me on Github][🖇sponsor-img]][🖇sponsor] [![Liberapay Goal Progress][⛳liberapay-img]][⛳liberapay] [![Donate on PayPal][🖇paypal-img]][🖇paypal] [![Buy me a coffee][🖇buyme-small-img]][🖇buyme] [![Donate at ko-fi.com][🖇kofi-img]][🖇kofi]

<!-- kettle-sponsors:shields:start -->
<a href="#corporate-sponsorship"><img src="https://logos.galtzo.com/assets/images/sponsors/shield/github.svg" alt="services: GitHub"></a> <a href="#corporate-sponsorship"><img src="https://logos.galtzo.com/assets/images/sponsors/shield/healthsherpa.svg" alt="sponsor: HealthSherpa"></a> <a href="#corporate-sponsorship"><img src="https://logos.galtzo.com/assets/images/sponsors/shield/microsoft.svg" alt="compute: Microsoft"></a>
<!-- kettle-sponsors:shields:end -->

## 🌻 Synopsis <a href="https://discord.gg/3qme4XHNKN"><img alt="Galtzo FLOSS Logo by Aboling0, CC BY-SA 4.0" src="https://logos.galtzo.com/assets/images/galtzo-floss/avatar-128px.svg" width="8%" align="right"/></a> <a href="https://ruby-toolbox.com"><img alt="ruby-lang Logo, Yukihiro Matsumoto, Ruby Visual Identity Team, CC BY-SA 2.5" src="https://logos.galtzo.com/assets/images/ruby-lang/avatar-128px.svg" width="8%" align="right"/></a>

`kettle-family` coordinates repeated maintenance workflows across related Ruby
gems. It can discover member gems, order them by dependency or explicit hints,
run shared check/test/lint/docs/template workflows, bump aligned versions, and
drive release preparation or publishing.

Families can be monorepos, sibling repository workspaces, or a single flat gem
that releases from several long-lived branches. For branch-stacked gems,
`release.target_branches` lists the branches to process; the release workflow
checks each branch out sequentially, rediscovers that branch's gem metadata, and
runs the normal flat-repo release flow.

Publish runs are resumable. Before invoking `kettle-release`, `kettle-family`
checks whether the current gem/version is already published and skips it when it
is, avoiding duplicate release-prep commits after a failure/fix/retry cycle.
`kettle-release` runs its own `kettle-pre-release` gate for full publish flows;
options such as `start_step=N` and `--local-ci` pass through, CI failures still
abort by default, and gem signing passphrases are cached once per family run
while RubyGems MFA prompts remain interactive unless an opt-in release secrets
provider supplies them. Resume options are deliberately scoped: use them only
when the member's prepared release commit is unchanged. If a CI failure requires
code, version, changelog, or lockfile changes, rerun that member from step 0.

An explicitly configured multi-gem monorepo creates one aggregate GitHub Release
from the shared repository root after its member gems publish; member releases
skip individual GitHub Release creation to avoid competing for the shared tag.
Standalone gems, including gems using the default monorepo mode without a family
configuration, create their own GitHub Release through `kettle-release`.

## ✨ Installation

Install the gem and add to the application's Gemfile by executing:

```console
bundle add kettle-family
```

If bundler is not being used to manage dependencies, install the gem by executing:

```console
gem install kettle-family
```

## ⚙️ Configuration

`kettle-family` reads `.kettle/family.yml` from the family root by default
(legacy `.kettle-family.yml` and `.structuredmerge/kettle-family.yml` files are
migrated automatically on load and removed). Use `--config PATH` to load a
different file.

Family sponsors live in `.kettle/sponsors.yml` at the family root (any legacy
embedded `readme.corporate_sponsors` entries in `.kettle-family.yml` are
extracted there automatically during migration) and are seeded into each
member's `.kettle/sponsors.yml` when running `kettle-family template` with
`kettle-jem`. Entries are matched by slug: existing member entries take
precedence, and member-only sponsors are retained. Edit the member
`.kettle/sponsors.yml` to customize a sponsor for a single repo; standalone
`kettle-jem` and `kettle-sponsors` runs read that file too.

Member discovery is recursive under the family member search roots. Discovery
skips gemspecs ignored by git and any configured `members.exclude` glob patterns
before loading gemspec metadata, so fixture or temporary gemspecs do not create
duplicate members. Exclude patterns are matched relative to the family root and
to each member root.

Use `members.roots` as the normal configured member list. Each root is a member
directory with one primary gemspec. When `members.roots` is present,
`kettle-family` still discovers additional matching gems by default, includes
them in the operative member set, and reports warnings so the config can be
updated. Set `members.discover: false` when a family must operate only on the
configured roots.

Use `members.explicit` only when the member directory and gemspec cannot be
resolved by the one-gemspec rule. For example, use it when a member directory has
multiple gemspecs or the intended gemspec filename does not match the directory.

```yaml
family:
  members_root: gems

members:
  roots:
    - gems/alpha
    - gems/beta
  explicit:
    - root: gems/compat
      gemspec: compat-runtime.gemspec
  exclude:
    - "**/tmp/**"
    - "**/vendor/**"
```

Member pre-release checks can skip project-specific volatile image URLs with
shell-style URL patterns. `kettle-family` treats this as family policy and
passes the active config path to the member's standalone `kettle-dev` release
command. URL matching and validation remain owned by `kettle-pre-release`, so
the same setting also works when a member is released directly.

```yaml
pre_release:
  image_url_skip_patterns:
    - https://assets.example.com/generated/*
```

Member branch-stack releases can be configured in the member repository itself:

```yaml
release:
  target_branches:
    - r1_8-even-v0
    - r1_9-even-v2
```

Family root configs can override a member's branch targets explicitly by member
name. Members not listed here still inherit their member-local branch target
config when present.

```yaml
release:
  member_target_branches:
    rubocop-lts:
      - r1_8-even-v0
      - r1_9-even-v2
```

Monorepo families whose member gems share release metadata from the repository
root can configure readiness and changelog ownership explicitly:

```yaml
family:
  name: structuredmerge-ruby
  local_path_env: STRUCTUREDMERGE_DEV

check:
  required_files:
    - Gemfile
    - Rakefile
    - README.md
    - LICENSE.md
  required_bins:
    - bin/rake
    - bin/rspec
  root_required_files:
    - CHANGELOG.md
    - SECURITY.md

changelog:
  mode: root
  path: CHANGELOG.md
  version_file: gems/tree_haver/lib/tree_haver/version.rb

release:
  env:
    KETTLE_DEV_DEV: false
  local_path_strategy: waves
  disable_local_path_env:
    - TSLP_DEV
  family_changelog:
    enabled: true
    command: bundle exec kettle-changelog
  aggregate_validation:
    enabled: true
    exclude_members:
      - kettle-jem
```

`family.local_path_env` names the environment variable that activates the
family's development path graph. It does not, by itself, make a path valid in
CI or safe to retain in a release lockfile. For an explicitly configured
`family.mode: monorepo`, `kettle-family` derives a release-lock policy only
when that path is contained by the family repository; this is the case when
the CI checkout contains the same member graph. The tracked `Gemfile.lock`
may then retain those member `PATH` sources.

A monorepo can also reference a separate checkout, for example a shared base
gem in its parent workspace. That is an external development override, not an
internal monorepo path: it is removed for release unless
`release.allowed_local_path_roots` and `release.allowed_local_path_env`
explicitly describe matching CI checkout provisioning.

Sibling-repository families do not receive this exception. Their canonical
lockfiles must use released dependencies: a local Kettle Dev workspace, or
any other sibling workspace, is never allowed merely because its `*_DEV`
variable is set. Use `release.allowed_local_path_roots` together with
`release.allowed_local_path_env` only for an intentionally CI-available path
layout that cannot be inferred from a monorepo configuration.

`release.disable_local_path_env` is different: it is an extra release-lockfile
normalization shutoff list for path-injecting env vars that are not themselves
discoverable as family roots, such as vendored parser/tooling paths.

`release.local_path_strategy: waves` is for sibling families that explicitly
choose wave-local development resolution. An explicit monorepo instead keeps
its configured member-root path available throughout its waves, because its
canonical development lockfile and CI checkout share that path graph. In both
cases, release normalization rejects every path outside the configured allow
list.

### Template concurrency

Executed `kettle-jem` templating for monorepo members uses detached worktrees
when a dependency wave contains multiple ready members and the worker budget is
greater than one. Before a worker starts, Family copies that member's current
tracked and untracked state into its worktree. This preserves development
lockfile changes produced by local dependency updates instead of assuming that
the primary checkout matches `HEAD`.

After the worker succeeds, Family verifies that the same member in the primary
checkout has not changed since the snapshot. It then materializes the worker's
final member-scoped state and serializes the normal template commit. Changes
outside the member root are rejected, as are concurrent edits to that member;
in either case the primary member is left untouched. Template summaries count
a member only after worktree materialization and any required commit succeed.

### Test concurrency

`kettle-family test --execute` runs independent sibling repositories in
parallel. Its default outer width is half of the CPUs detected on the current
machine, capped by the number of selected members; `--jobs` and `test.jobs`
override that width. The same budget is passed to member `kettle-release`
commands, because their local test phase uses the same process pool.

Family sets `TURBO_TESTS2_MAX_PROCESSES` for each active wave. This is an
inclusive ceiling for TurboTests2: it includes the member's primary test
process, not merely additional workers. Given `C` detected CPUs and `W` active
Family wave slots, the ceiling is `min(floor(C / 2), 1 + floor((C - W) / W))`.
An explicit `turbo_tests2 --count`/`--workers` value, or an explicitly supplied
`TURBO_TESTS2_MAX_PROCESSES`, takes precedence.

Monorepos default to `test.monorepo_mode: aggregate`: one selected member runs
the shared root suite and the remaining selected subgems are reported as
skipped. Set `test.aggregate_member` to choose that owner when it is selected.
For monorepos with genuinely member-scoped suites, opt in to disposable
worktrees instead:

```yaml
test:
  monorepo_mode: worktrees
  jobs: 4
```

Those worktrees isolate coverage, temporary files, and Bundler state. Their
changes are always discarded; test execution never materializes or commits
worktree artifacts.

### Release waves and dependency refresh

Release waves are both a sequencing mechanism and a dependency propagation
mechanism. `kettle-family` does not start a later wave until every member in
the current wave has succeeded. Members in one wave may run concurrently; if
one member fails, other members already running in that wave are allowed to
finish, but later waves do not start.

After a wave succeeds during an executed publish run, `kettle-family`
automatically reconciles declared family dependency floors in the remaining
members. This propagation still runs when a member's declared floor already
matches the newly released version: its lockfiles may still resolve the prior
published release. Once all selected family dependencies of a later member have
completed, it waits for their published versions to become available in the
registry and runs a targeted lockfile refresh equivalent to:

```console
bundle lock --update RELEASED_MEMBER_NAMES --add-checksums
```

It then installs that exact locked bundle before starting the dependent release.

The root lockfile refresh and dependency-floor changes are committed before
that member's release starts, so later waves test and publish against the
versions produced by earlier waves rather than stale published versions. A
resumed `--only pend` publish also reconciles family dependencies that were
published by an earlier invocation.

Use `--validate-ci-bundles` (or `release.validate_ci_bundles: true`) to also
resolve each CI/Appraisal Gemfile into a temporary lockfile after the root
refresh. These temporary lockfiles are not committed; this is an optional
early registry-resolution gate for coordinated releases where waiting for CI
would be too late to discover an incompatible dependency floor.

Parallel waves (`release.jobs` > 1) update the Ruby advisory database once,
serially, before fan-out (`bundle audit update`; failure is only a warning) and
pass `KETTLE_DEV_SKIP_AUDIT_UPDATE=true` to member releases so they do not each
`git pull` the shared `ruby-advisory-db`. Disable with
`release.advisory_db_update: false` or `KETTLE_FAMILY_SKIP_AUDIT_UPDATE=true`.
This propagation runs for `kettle-family release --execute --publish` when
`release.auto_dependency_floors` is enabled (the default). It is distinct from
`release.normalize_lockfiles`, which removes local-path and checksum problems
before an individual release. A dry run or a standalone member
`kettle-release` cannot update downstream family lockfiles. Registry
propagation is retried before the family reports a dependency refresh failure.

Lockfile normalization is on by default for `template` and `release`. The
default command refreshes the nomono bootstrap, sets the standard platform list
(`aarch64-linux-gnu`, `aarch64-linux-musl`, `arm-linux-gnu`, `arm-linux-musl`,
`arm64-darwin`, `x86_64-linux`, `x86_64-linux-gnu`, `x86_64-linux-musl`, and
drops the generic `aarch64-linux` and `x86_64-darwin`), and adds checksums, so
every family commits lockfiles in the same shape. Override it with
`template.normalize_lockfiles_command` (and `release.normalize_lockfiles_command`
for releases), or opt out with `template.normalize_lockfiles: false`.

For `changelog.mode: root`, release commands pass `K_CHANGELOG_GEM_NAME` as the
configured family name and `K_CHANGELOG_VERSION_FILE` when `version_file` is
configured, so `kettle-changelog` can operate from a repository root without a
root gemspec.

### Aggregate release validation

Set `release.aggregate_validation.enabled: true` only for a shared-changelog
family whose root suite validates the release graph. `kettle-family` then:

1. Runs `family_changelog` once, which runs the root coverage suite once.
2. Marks the first selected non-excluded member's release-prep commit as the
   aggregate CI validation and waits for that one CI run.
3. Skips member changelog generation, the duplicate `bin/rake` test task, and
   remote CI monitoring for the remaining aggregate members.

The marker is explicit (`[kettle-family:aggregate-ci]` for the validation
commit and `[kettle-family:aggregate-member]` for later members), allowing the
repository workflow to run one root suite for the validation commit and skip
redundant jobs for later release-only commits. Configure that workflow behavior
before enabling this policy.

Use `release.aggregate_validation.exclude_members` for a member that remains
independently releasable. Excluded members keep their own changelog coverage,
local test task, and monitored CI release flow. This is appropriate for a tool
such as `kettle-jem`, whose independent releases must not rely on a coordinated
family release having run first.

For a flat repository that releases from multiple long-lived branches, list the
release branches under `release.target_branches`. The branch list is processed
in order. Each branch must be clean enough for `git checkout`, and each branch
is treated as a normal flat gem after checkout.

```yaml
release:
  target_branches:
    - r1_8-even-v0
    - r1_9-even-v2
    - r2_0-even-v4
```

Publish runs use `bundle exec kettle-release` by default, which means full
publish flows inherit the `kettle-pre-release` gate from `kettle-release`. The
release command can be overridden when a family needs a custom wrapper:

```yaml
release:
  publish_command: bundle exec kettle-release
```

Resume and security-release options pass through to `kettle-release`. Passing
`--start-step N` appends `start_step=N`; as with direct `kettle-release` usage,
`N > 0` skips the pre-release gate and should be used only for the same
prepared release commit after the earlier prerequisites passed. A code or
metadata fix requires a new full release run from step 0:

```console
kettle-family release --publish --start-step 10 --local-ci
```

For `release.target_branches`, a resume position applies only to the first
selected branch, which is the one whose already-pushed release commit is being
resumed. Each later branch starts from step 0 so it creates, commits, and pushes
its own release candidate before `kettle-release` begins remote CI monitoring.
Use `--start-at member@branch` when the resumed branch is not the first target.

`--skip-changelog` skips only `kettle-changelog`; `--skip-appraisals` skips
only the Appraisal generation portion of release step 5 and still runs
`bin/rake yard`; and `--skip-ci` skips only remote CI monitoring. The generic
`--skip-steps LIST` remains available when a numbered release step is the
intended boundary.

Executed publish runs skip versions that are already published. CI failures
abort by default; pass `--continue-ci-failures` to set
`K_RELEASE_CI_CONTINUE=true` for the underlying `kettle-release` process.
That option still monitors CI and only changes whether a failed result blocks
the release. It does not skip monitoring. Use `--fast-recovery retry-ci`
for a selected same-commit member when the failure was transient, or
`--fast-recovery skip-ci` only when you intentionally accept the CI result.
Use `--skip-ci` when every selected member should run from step 0 while
skipping remote CI monitoring; it is not a substitute for fixing code and
creating a new release commit.

Executed publish runs can also use a release secrets provider. The default
provider is `interactive`. The `1password` provider is supplied by
`kettle-dev`, uses the local `op` CLI, and expects that `op` is installed,
unlocked, and signed in before the release starts.

```yaml
release:
  secrets:
    provider: 1password
    item: Rubygems
    gem_signing_passphrase_field: GEM-SIGN-PASSPHRASE
    rubygems_otp_field: one-time password
```

Other providers are pluggable adapters, selected the same way. For
Bitwarden-compatible tools (Bitwarden `bw`, Vaultwarden), unlock first with
`export BW_SESSION=$(bw unlock --raw)`:

```yaml
release:
  secrets:
    provider: bitwarden        # also: bw, vaultwarden, rbw, command
    item: Rubygems             # item that holds the TOTP
    gem_signing_passphrase_field: GEM-SIGN-PASSPHRASE   # custom field on that item
```

`provider: command` runs one configured command per secret (no shell), for any
other tool: set `gem_signing_passphrase_command` and `rubygems_otp_command`.
Anything an adapter cannot supply (an unsupported secret, or access not
approved, such as a locked vault) is asked for at the terminal instead, without
echo. The OTP is always fetched fresh; the signing passphrase is read once.
Custom adapters register with `Kettle::Family::Secrets::Registry.register`.

Use `--secrets-provider 1password` to opt in explicitly for a release run, or
`--secrets-provider interactive` to force prompts even when the family config
has a provider configured. Family publish runs pass `--yes` to child
`kettle-release` commands by default, making release confirmation approval
explicit instead of relying on terminal prompt detection. Pass `--no-accept` to
leave child release confirmation prompts interactive. When publishing through
`kettle-release`, `kettle-family` owns release secret prompts by default: it
loads the signing passphrase once, watches child release prompts, and fetches
RubyGems OTP values from 1Password when each MFA prompt arrives. A child
`kettle-release` command owns its own secrets provider only when the configured
publish command explicitly includes `--secrets-provider`.

### Bump recommendations

`kettle-family bump rec` reads how changes map to a bump level from `bump.rec`
in the family config. Every key is optional.

```yaml
bump:
  rec:
    strategy: semver            # semver (default), semver-pragmatic, zerover
    levels:                     # single rows that replace the strategy's
      value_changed: minor
    internal:                   # namespaces that are not public API
      - MyGem::Internal
    members:
      my-gem:                   # the same keys for one member
        strategy: zerover
        internal:
          - MyGem::Guts
```

| Strategy | Mapping |
| --- | --- |
| `semver` | Strict SemVer. Anything that can break a caller is major: removed or narrowed public API, a changed signature whose compatibility cannot be shown, a changed default or constant value, a raised Ruby or dependency floor, a `Removed` changelog entry. New API, deprecations and `Added`, `Changed` or `Deprecated` changelog entries are minor. Everything else is patch. Below `1.0.0` a major becomes a minor. |
| `semver-pragmatic` | As `semver`, but a signature whose compatibility cannot be shown, a changed default or constant value, and a raised Ruby or dependency floor are minor. |
| `zerover` | As `semver`, and below `1.0.0` a major becomes a minor and a minor becomes a patch. |

`levels` maps one kind of change to `major`, `minor`, `patch` or `none`. The
kinds are the ones `bump rec` prints: `removed`, `added`,
`visibility_restricted`, `visibility_loosened`, `signature_narrowed`,
`signature_widened`, `signature_changed`, `default_changed`, `value_changed`,
`body_changed`, `load_time_changed`, `ancestor_added`, `ancestor_removed`,
`deprecated`, `dynamic_definition_changed`, `file_added`, `file_removed`,
`ruby_floor_raised`, `ruby_floor_lowered`, `dependency_added`,
`dependency_removed`, `dependency_floor_raised`, `dependency_floor_lowered`,
and `changelog_<section>` for each Unreleased changelog section with entries.
A member's `levels` and `internal` add to the family's.

Code marked `@api private`, `@private`, `:nodoc:` or `private_constant` is
never public API; `internal` is for namespaces that carry no such mark.

## 🔧 Basic Usage

### Command reference

The command names below are available from `kettle-family --help`:

| Command | Purpose |
|---------|---------|
| `version` | Print the kettle-family version. |
| `help` | Print top-level or command-specific help. |
| `mise-trust` | Trust mise configuration for the family. |
| `mise-tasks` | Refresh managed family mise tasks and migrate standard root task definitions. |
| `sync-root` | Sync canonical family-root tooling from the org `.github` checkout to the family root; `--check` audits drift. |
| `clone` | Clone missing family repositories (manifest mode by default, `--from-org` / `--interactive` for org discovery) and register new RubyGem members in `family.yml`. |
| `discover` | Discover members and print their execution order. |
| `plan` | Alias for `discover`. |
| `report` | Print family discovery and configuration details. |
| `metadata` | Print member version, Ruby floor, license, and author metadata. |
| `check` | Run internal read-only readiness checks. |
| `clean-unreleased` | Uninstall locally installed family versions newer than released versions. |
| `clean-blockers` | Uninstall unreleased gems, from any family, pinned by members' lockfiles — removes cross-family blockers such as an unreleased StructuredMerge gem pinned by a kettle-dev member. |
| `clean-installed` | The deterministic inverse of `install`: uninstall each selected member's current source version (plus configured install local dependencies) when that version is unreleased, including cached `.gem` files. Sees installed-but-unpinned pollution the other two cleanups miss. |
| `reconcile-releases` | Check for missing GitHub Releases; `--execute` creates verified backfills. |
| `reset` | Reset a managed family artifact, such as release lockfiles. |
| `test` | Run the configured test workflow for each selected member. |
| `lint` | Run the configured lint workflow for each selected member. |
| `ci` | Monitor GitHub Actions CI for the current branch across family members. |
| `docs` | Run the configured documentation workflow for each selected member. |
| `template` | Apply the configured `kettle-jem` template for each selected member. |
| `gha-sha-pins` | Inspect or update GitHub Actions SHA pins. |
| `bup` | Run `bundle update --all`, or update a named dependency, at the family root and per member. |
| `bupb` | Run `bundle update --bundler` at the family root and per member. |
| `update-bundler` | Install the latest stable Bundler from RubyGems, then update family lockfiles. |
| `bex` | Run an arbitrary `bundle exec` command per member. |
| `install` | Build and install selected local family gems. |
| `bump` | Check, plan, or execute family version alignment. |
| `bump-version` | Deprecated alias for `bump`. |
| `add-changelog` | Add a structured entry to a member's `Unreleased` section. |
| `release` | Prepare or publish selected member releases in dependency waves. |
| `push` | Push selected member repositories. |
| `pull` | Pull selected member repositories with rebase. |
| `sync` | Fetch and rebase selected member repositories and branches. |
| `up` | Pull with rebase, then push selected member repositories. |
| `fix-remotes` | Plan or execute git remote URL updates for permanently redirected repositories. |
| `branch-lanes` | Audit configured long-lived release branches. |
| `release-state` | Report release state for selected members. |
| `state` | Alias for `release-state`. |
| `prs` | List open pull requests per family repository (drafts excluded unless `--drafts`; bot-authored hidden unless `--bots`). Requires the GitHub CLI (`gh`). |
| `iss` | List open issues per family repository (bot-authored hidden unless `--bots`). Requires `gh`. |
| `sec` | List open Dependabot security alerts per family repository. Requires `gh` with access to the alerts. |
| `rf` | List open Ruby Users Forum topics for each project's forum tag. Plain HTTPS, no `gh`. |

Use `kettle-family help COMMAND` for command-specific options. Most workflow
commands also accept `--only`, `--exclude`, `--start-at`, `--jobs`,
`--execute`, `--dry-run`, `--commit`, and `--no-commit` as applicable.
`test` and ordinary `template` runs do not accept a positional `--start-at`:
use `--only` or the report's retry hint because their parallel dispatch is not
positional. `template` also accepts `MEMBER@BRANCH` for a branch-stack resume.

`mise-tasks` writes its managed task file and updates `mise.toml` directly; it
does not require `--execute`. It warns about duplicate task definitions by
default. Use `--clean` to remove those duplicates from the root configuration,
or `--task-file PATH` to choose a different managed task file.

When the family root keeps its canonical tooling in the org `.github` checkout
(`<root>/.github` is its own git repository), every command except
`sync-root`, `version`, and `help` first heals any drifted root copies
(`mise.toml`, `mise-family.tasks.toml`, `Gemfile`, root `bin/` scripts) from
the checkout, re-trusting mise if `mise.toml` changed. Root copies therefore
never drift from the canonical versions. `.kettle/family.yml` and
`.kettle/sponsors.yml` are never synced: both are read natively from the
checkout.

Inspect discovery and release plans before executing them:

```console
kettle-family discover
kettle-family release
```

Audit changelog release state across the selected family members:

```console
kettle-family release-state
kettle-family state
kettle-family state --jobs 8
```

`state` is an alias for `release-state`. The release-state report lists each
gem's current `version.rb`, latest versioned `CHANGELOG.md` section, latest
published RubyGems release, latest GitHub release tag, transfer-changelog count,
whether pending changelog work exists in either `Unreleased` or an unpublished
prepared release section, and how many commits the current branch is ahead of or
behind the latest release tag. Commits the release flow itself makes after
tagging (subjects starting `chore(checksums):` or `chore(release):`, such as the
artifact checksums commit) are not counted as ahead. The version columns are ordered as `V.rb`,
`V.ch.md`, `V.rel`, `GH.rel`, and `T(n)`; `GH.rel` is prefixed with a red circle
when it does not match `V.rel`. The `T(n)` header shows the total number of
kettle-jem transfer changelog entries. Each row value in that column shows how
many entries are after that member's stored replay cursor.

#### GitHub activity columns and the GitHub CLI

`state` also reports open pull requests (🔀), open issues (🐛), and open
Dependabot alerts (🔓) for each GitHub repository. The counts come from the
[GitHub CLI](https://cli.github.com/) (`gh`), in aliased GraphQL requests of up
to 20 repositories each. **`gh` must be installed and authenticated**
(`gh auth login`, or `GH_TOKEN`/`GITHUB_TOKEN`); the `prs`, `iss`, and `sec`
commands need it too.

Repository access covers pull requests and issues. Reading Dependabot alerts
needs more, per GitHub's Dependabot alerts API documentation: a classic token
with the `repo` or `security_events` scope, or a fine-grained token with the
"Dependabot alerts: read" permission, and an account that has access to the
repository's security alerts. Without `gh`, auth, or access a count shows `?`
— never `-`, which means zero — and the run continues. A column is hidden when
every count is zero. Skip the lookups with `--no-prs`, `--no-iss`, and
`--no-sec`. Only GitHub-hosted remotes are queried;
a monorepo's shared repository is reported once, on its first member.

The 💬 column counts open [Ruby Users Forum](https://www.rubyforum.org) topics (not closed, including the
forum's automatic close after inactivity, and not archived) for each project's
forum tag, over the forum's public Discourse JSON API (no key and no `gh`). The
tag is `rubyforum.project_tag`, else `rubyforum.family_tag`, from the project's
`.structuredmerge/kettle-jem.yml` (templating writes the family tag there from
`KJ_RUBYFORUM_FAMILY_TAG`), else the same keys in the family root's file. A tag
shared by several members is queried once and reported on the first of them.
Skip it with `--no-rf`; `kettle-family rf` lists the topics.

Transfer entries are destination release notes. `kettle-jem` may replay one
only when the template change affects a destination gem's users or developers,
such as behavior, configuration, compatibility, packaging, documentation, or a
developer workflow. They are deliberately placed in `Unreleased` and count as
pending release work. The stable `kettle-jem-template-YYYYMMDD-NNN` prefix is a
replay identifier only; it does not make an entry exempt from `unreleased`,
`pending`, or `bump`. `T(n)` reports replay progress separately and never
changes those release-state decisions.

Use release-state tokens with `--only` to select gems by state instead of by
name. Multiple tokens are combined with logical AND, so this selects only gems
that are both unreleased and pending. Status tokens cannot be mixed with member
names in the same `--only` value.

```console
kettle-family release-state --only pending
kettle-family release-state --only unreleased,prepared
kettle-family release --execute --only unreleased,pending
```

The supported release-state tokens are:

| Token | Meaning |
|-------|---------|
| `unreleased` | The `Unreleased` changelog section contains entries. |
| `prepared` | The latest versioned changelog section matches the current `version.rb`. |
| `pending` | The member has unreleased changelog work or an unpublished prepared release. |
| `bump` | The member has unreleased changelog work and still needs a version bump. |

Use 1-based wave slicers (`wave1`, `wave2`, ...) with `--only` to select members
by their family wave (from configured `release.waves` when present, or inferred
from dependencies otherwise). `--only` follows one uniform rule across every
command (`plan`, `release-state`, `test`, `template`, `bump`, `release`, etc.):

- **Membership selectors (`waveN` and member names) are additive (union / OR):**
  - `--only wave1,wave3` selects all members in wave 1 or wave 3 (in family order).
  - `--only wave1,alpha` adds `alpha` to wave 1 (if `alpha` is already in wave 1,
    it is a no-op; it never narrows wave 1 down to `alpha`).
- **Release-state tokens (`unreleased`, `prepared`, `pending`, `bump`) are
  filters (intersection / AND)** applied to the selected set:
  - `--only wave2,pending` selects only the `pending` members in wave 2, in every
    command (not only `release`).
  - `--only wave1,wave2,unreleased,pending` selects members in wave 1 or wave 2
    that are both `unreleased` and `pending`.
  - Release-state tokens still cannot be combined with individual member names
    (for example `--only pending,alpha` is rejected).

```console
kettle-family plan --only wave1
kettle-family test --execute --only wave1,wave3
kettle-family test --execute --only wave1,kettle-jem
kettle-family release --execute --only wave2,pending
```

When `--only` is omitted, `kettle-family bump` defaults to `--only bump` and
`kettle-family release` defaults to `--only pending`.

Before starting release work, `kettle-family release` checks the selected
members' release state. If any selected member has `bump: yes`, the release
stops before family changelog generation or coverage and reports the members
that need a version bump. Run `kettle-family bump --execute patch` first, then
rerun the release.

State checks run concurrently by default, using up to half of the available CPU
cores and no more than the selected member count. Use `--jobs N` to set an
explicit limit; results remain in family order.

Most commands accept `--json` to print a machine-readable report instead of the
text report, and `--report PATH` to write that JSON report while still printing
the normal text report.

`pull --execute` and `up --execute` temporarily stash tracked and untracked
member changes before pulling with rebase. `up` pushes the rebased commits
before restoring the stash. If restoration fails for a stash containing only
the root `Gemfile.lock`, the pulled lockfile is left clean and the stash is
retained; the report identifies it and provides recovery commands. The member
is reported with a warning and the run continues. Other restore failures stop
the run, as do pull or push failures. `push` alone does not stash changes.

Refresh member dependencies before templating when the generated project should
be validated against the latest compatible releases:

```console
kettle-family bup --execute
kettle-family template --execute
```

`bup` first runs `bundle update --all` at the family root when that root has a
`Gemfile`, then runs it for every selected member. `bupb` follows the same
root-first order with `bundle update --bundler`. A root that is itself a member
is updated only once. A gem name may be passed to `bup` to update only that
dependency, for example `kettle-family bup --execute kettle-test`.

`update-bundler` installs the latest stable Bundler from `https://rubygems.org`
without enabling prereleases, then runs the same root-first lockfile update as
`bupb`. Family mise tasks select an installed stable Bundler explicitly to
start the command, so an installed prerelease cannot intercept startup.

Executed member updates commit successful lockfile changes by default. The
family-root lockfile is also validated and committed for monorepos, where the
root and members share one Git repository. A sibling-repository family root is
updated for its orchestration bundle but is not included in any member commit.
Use `--no-commit` for a working-tree-only refresh, or `--commit` to state the
default explicitly. `bup` and `bupb` validate the development graph selected
by their explicit local-path environment and commit it by default; this keeps
template synchronization from being blocked by expected local-path lockfile
changes. Release workflows separately normalize and validate their
CI/release graph. A normal family-local graph and an unreleased external
Kettle toolchain are separate choices; project task wrappers should not
silently enable the latter for ordinary `bup` or `bupb` runs.

Plan or update GitHub Actions workflow SHA pins across the selected family
members:

```console
kettle-family gha-sha-pins
kettle-family gha-sha-pins --execute
kettle-family gha-sha-pins --execute --upgrade minor
kettle-family gha-sha-pins --execute --upgrade major --ttl 0
```

The family command inventories action repositories across the selected members,
reviews the deduplicated set once using the shared cache, and then runs each
member's pin update in strict offline mode. `--ttl DAYS` controls when the
family review refreshes cached action metadata; `--ttl 0` forces a refresh. The
member-level `--upgrade` and `--check --cooldown-days DAYS` options remain
responsible for deciding whether individual pins need changes or should block a
release. The older `kettle-gha-sha-pins` executable is a legacy direct entrypoint.

Run release prep/build phases without publishing:

```console
kettle-family release --execute
```

When a remote mirror is temporarily unavailable, skip it for the underlying
`kettle-release` fetch/parity gate instead of removing the remote from each
member repository:

```console
kettle-family release --execute --publish --skip-remotes cb
kettle-family release --execute --publish --skip-remotes cb,mirror2
```

Publish through `kettle-release`. A full publish first runs the
`kettle-pre-release` gate, then prompts once for the gem signing key password
and leaves RubyGems MFA prompts interactive by default:

```console
kettle-family release --publish --execute
```

Release uses explicitly separate execution contexts. `release_bootstrap`
starts `kettle-release` from the family-root tool bundle, so a family can retain
its configured local sibling graph while it prepares a release wave. It never
uses a member's development Gemfile to boot the release tool. The
`release_registry` profile uses registry dependencies for the canonical release
lockfile. Explicit monorepo CI-local paths and configured wave transitions use
separate profiles with their own permitted-path rules; see
[Execution Profiles](EXECUTION_PROFILES.md) for those exceptions.

Use named recovery modes when a publish wave has already prepared a member:

```console
kettle-family release --publish --execute --fast-recovery retry-ci --fast-recovery-members gem_name
kettle-family release --publish --execute --fast-recovery skip-ci --fast-recovery-members gem_name
```

`retry-ci` resumes the named members at CI monitoring; `skip-ci` bypasses that
monitor and continues with the merge and publish steps. Both modes are intended
only for the same release commit. They apply only to the named members, so other
members continue their normal release flow. To run every selected member from
step 0 while skipping remote CI monitoring, use `--skip-ci` instead:

```console
kettle-family release --publish --execute --skip-ci
```

By default, family publish runs pass `--yes` to configured `kettle-changelog`
family changelog commands and child `kettle-release` commands. Use
`--no-accept` when you want each child command to ask its own confirmation
prompts.

Executed publish runs can use 1Password, Bitwarden (`bitwarden`, `bw`, or
`vaultwarden`), `rbw`, or a configured `command` adapter for release
credentials. Adapters can also be registered through `Secrets::Registry`.
The signing passphrase is cached in memory for the family run; RubyGems OTPs
are requested fresh. Where the installed `kettle-release` supports direct
secrets and 1Password is selected, the child requests secrets through the
family broker. Otherwise the family runner handles supported prompts. An
explicit child `--secrets-provider` controls that child's provider interaction.

For example, configure the local 1Password CLI:

```yaml
release:
  secrets:
    provider: 1password
    item: Rubygems
    gem_signing_passphrase_field: GEM-SIGN-PASSPHRASE
    rubygems_otp_field: one-time password
```

```console
kettle-family release --publish --execute --secrets-provider 1password
```

For vault-specific or field-specific references, configure explicit 1Password
secret references. `rubygems_otp_reference` is read with `op read`; otherwise
the OTP path uses `op item get ITEM --otp`.

```yaml
release:
  secrets:
    provider: 1password
    account: my.1password.com
    gem_signing_passphrase_reference: op://Private/Rubygems/GEM-SIGN-PASSPHRASE
    rubygems_otp_reference: op://Private/Rubygems/one-time password?attribute=otp
```

If an old failed release left local unpublished versions installed and Bundler
keeps selecting them, clean selected family members before retrying:

```console
kettle-family clean-unreleased --execute
```

The cleanup command compares installed local gem versions with each member's
latest released version and uninstalls only versions newer than the release
state reports.

Two companion cleanups cover what `clean-unreleased` cannot see:

```console
kettle-family clean-blockers --execute
kettle-family clean-installed --execute
```

`clean-blockers` targets cross-family pollution: unreleased gems from any
family whose versions are pinned by members' lockfiles (e.g. an unreleased
StructuredMerge gem pinned by a kettle-dev member). `clean-installed` is the
deterministic inverse of `install` — it uninstalls a selected member's own
current source version, and the local dependencies `install` covers, whenever
that version is unreleased, including cached `.gem` files. Use it when an
installed-but-unpinned version survives both other cleanups and breaks gem
activation with a dangling exact pin.

If a member lockfile has captured local sibling paths or checksum-less gem
versions from local development, reset the selected members' `Gemfile.lock`
files:

```console
kettle-family reset Gemfile.lock
kettle-family reset Gemfile.lock --execute
```

`reset Gemfile.lock` runs each member's `kettle-reset release-lockfiles`
through an unbundled `bundler/inline` helper, with configured, inferred, and
path-like local `*_DEV`/`*_LOCAL` environment variables disabled. The helper
declares its own `kettle-dev` dependency from `https://gem.coop`, so reset can
repair a member even when its current lockfile is too broken for `bundle exec`
to materialize. The member-level reset rewrites local sibling paths and
checksum-less local gem versions back to released registry versions with
`sha256=` checksums in `Gemfile.lock` and `Appraisal.root.gemfile.lock`.
Executed family resets fail if the resulting lockfiles still contain sibling
path remotes or checksum gaps. For a family with a shared root changelog,
member resets pass `--skip-changelog-dependency`: the root changelog is
prepared in its own bundle, and omitting the optional member development tool
prevents a partly published coordinated release from resolving an obsolete
registry dependency chain. Members with their own `CHANGELOG.md` retain the
normal dependency.

Resume a failed family publish after fixing the failure. Already published
versions are skipped automatically. A release report gives member-scoped
resume commands for failed children, including the recorded `--start-step`
when a child emitted a failed release-step event. Members with the same recovery
step may be grouped into one command. Run the commands one at a time. If any
members were never started, the report also gives a separate
normal-flow command for exactly those members. Use `--start-step` only after
the pre-release gate already passed or the failure was intentionally handled:

The generated command replays the original release's relevant options, such as
`--secrets-provider`, release skip controls, CI selection, dependency-floor
mode, explicit workflow environment values, and non-default commit or prompt
behavior. It replaces member selection and any original recovery position with
the failed member and its recorded child step; original `--start-step` and
fast-recovery selections are not replayed.

```console
kettle-family release --publish --execute --start-step 10
```

For security updates, publish locally before pushing commits/tags to remotes by
passing `--local-ci` through to `kettle-release`:

```console
kettle-family release --publish --execute --local-ci
```

If you intentionally need to continue after CI failures, opt in explicitly:

```console
kettle-family release --publish --execute --continue-ci-failures
```

To apply a soft CI time limit on CI-gated releases (proceeding with a warning if
required tests passed and nothing failed), pass `--ci-time-limit SECONDS` and
optionally `--ci-required-workflows LIST` (or configure `release.ci_time_limit`
and `release.ci_required_workflows` in `.kettle/family.yml`):

```console
kettle-family release --publish --execute --ci-time-limit 600
```

To monitor GitHub Actions CI for the current branch and `HEAD` commit across
family repositories without running a release (also available as `mise run ci`):

```console
kettle-family ci                  # watch until all repos settle
kettle-family ci --once           # single snapshot without waiting
kettle-family ci --only foo --all # include slow/platform workflows
```

Bump aligned member versions with `bump`. The older `bump-version` command still
works as a deprecated alias.

```console
kettle-family bump --execute --only pending patch
kettle-family bump --execute --only unreleased minor
```

Ask which level each member needs with `bump rec`. It changes nothing: it
compares each selected member's `lib`, gemspec and Unreleased changelog entries
with the member's last release tag and prints the level and the changes behind
it. `--strategy` overrides the configured strategy (see
[Bump recommendations](#bump-recommendations)).

```console
kettle-family bump rec
kettle-family bump rec --only my-gem --strategy semver-pragmatic
```

The level is a floor. A changed method body counts as a patch, and only you
know whether it changes behavior callers rely on. `bump rec` needs `ast-merge`
and `prism-merge` releases that provide `Ast::Merge::Impact.api`.

Run `kettle-jem` templating across the selected family members. Planning shows
the commands that would run; `--execute` runs them. Executed templating uses a
rolling outer wave of up to half the available CPU cores, bounded by ready
members; `--jobs` overrides that width.

For a Kettle Jem member command, Family exports the active outer width as
`KETTLE_FAMILY_WAVE_JOBS`. Kettle Jem retains the member's base process and
uses an equal share of CPUs left by that wave for its recipe and file worker
pools, capped at half the available CPUs. Explicit `KETTLE_JEM_*_WORKERS`
settings take precedence over this derived budget.

```console
kettle-family template
kettle-family template --execute --jobs 4
kettle-family template --execute --only kettle-family
kettle-family template --execute --no-cleanup
```

Templating uses `kettle-jem --events` as the default child interface, so
executed runs stream member-prefixed progress while still keeping the final
family report. Each member line includes a scheduled family-step counter and a
per-member elapsed timer. Child `kettle-jem` events can still add progress marks,
but only completed family steps advance the counter. Progress marks include:

Executed template runs clean up failed member output and restore autostashes by
default. Use `--no-cleanup` when debugging a failed template: the failed
member's generated files and autostash are left in place for inspection, while
successful or unreached members are restored normally. A successful run always
restores its autostashes regardless of this option.

Before creating any autostash, the workflow checks every selected member
checkout. Changes under `lib/`, `spec/`, and `test/` are eligible for stashing.
Managed `Gemfile.lock`, `Appraisal.root.gemfile.lock`,
`.structuredmerge/kettle-jem.lock`, and modular `*_local.gemfile` paths are
also allowed and are left in place. Other dirty paths, including changelogs,
configuration, and generated workflow files, fail the run before templating
starts and are listed in the error. This preflight is separate from
`--no-cleanup`: the latter preserves a failed template for debugging, while
`--no-autostash` disables even the permitted source/test stashes.

| Mark | Meaning |
|------|---------|
| `>` | A phase or command step started. |
| `.` | A phase, recipe, or step completed without changing files. |
| `*` | A recipe or step changed files. |
| `!` | A diagnostic was emitted. |
| `F` | A phase or step failed. |
| `done` | The member summary was emitted. |

Example progress:

```text
templating 1 member with 1 job:
[kettle-family]   (0/4)   00:00 > prepare_lockfiles
[kettle-family]   (1/4)   00:01 . prepare_lockfiles
[kettle-family]   (2/4)   00:05 . prepare_template_dependencies
[kettle-family]   (3/4)   00:12 . template
[kettle-family]   (4/4)   00:13 . normalize_lockfiles
[kettle-family]   (4/4)   00:13 done 2 files changed
.
template summary: 1/1 members ok, 2 files changed
```

Use `--verbose` when you need `kettle-jem` verbose diagnostics layered on top of
the event stream. Environment overrides pass through to every member workflow
command, which is useful when templating against local unreleased dependencies.

```console
kettle-family template --execute --verbose --jobs 1
kettle-family template --execute \
  --env K_JEM_TEMPLATING=true \
  --env STRUCTUREDMERGE_DEV=/home/me/src/structuredmerge/ruby/gems
```

### Template Bootstrap Environment

The complete path-gem, lockfile, install, platform, and mutation policy is
defined in [Execution Profiles](EXECUTION_PROFILES.md). The rules below are
the template-local portion of that policy.

Before invoking `kettle-jem`, `kettle-family template` may refresh `nomono` so
the member Gemfile can activate its generated local dependency wiring. The
template-local profile applies to every member phase: initial lockfile
preparation, bootstrap recovery, dependency preparation, template application
and its child processes, and final lockfile normalization. They all use the
same development dependency graph:

- `K_JEM_TEMPLATING=true` is enforced. It selects the templating Gemfile graph
  and activates generated local sibling closures. It is not a release-lockfile
  normalization setting.
- The configured family `*_DEV` selector is preserved or inferred from the
  family configuration. It tells `nomono` where that sibling closure lives.
- `BUNDLE_DISABLE_CHECKSUM_VALIDATION=true` is retained for template bootstrap
  and template application, where a template can legitimately update a
  lockfile before its checksums are normalized.
- `KETTLE_DEV_SKIP_CHANGELOG_DEPENDENCY` defaults to `false`. Set it explicitly
  only when the optional `kettle-changelog` dependency has an incompatible
  version constraint with the graph being bootstrapped. It does not select
  local dependencies and must not be used as a general Bundler-resolution or
  release-lockfile workaround.

Release lockfile normalization is a separate operation with its own local-path
policy; it must not be inferred from template bootstrap settings.

If template lockfile preparation needs a recovery update, that retry also uses
the template dependency graph. It must not invoke release-lockfile reset logic:
release normalization intentionally disables local paths, while template
recovery needs configured sibling paths to resolve unreleased family versions.

### Branch Worktree Equivalence

A release-target branch worktree is a separate checkout of the same template
member, not a reduced template workflow. Before its member template body runs,
it executes the same debugger, Appraisal, and Nomono bootstrap boundary as an
ordinary member. It then executes the same lockfile preparation, dependency
preparation and recovery, `kettle-jem` invocation, lockfile normalization, and
template commit path with the same `template_local` environment.

Only checkout mechanics differ: Family creates and trusts the linked worktree,
rebases that target branch on its own upstream when one exists, attaches the
branch name to the results, and removes the worktree after completion. These
steps are necessary because each target has a distinct Git ref and an absolute
`mise` configuration path. They do not change the dependency graph or omit a
template phase. Regression specs assert that branch worktrees call the shared
bootstrap boundary and cannot start a member template body when it fails.

## 🏢 Corporate Sponsorship

<!-- kettle-sponsors:cards:start -->
<a href="https://github.com"><picture><source media="(max-width: 600px)" srcset="https://logos.galtzo.com/assets/images/sponsors/phone/github.svg"><img src="https://logos.galtzo.com/assets/images/sponsors/github.svg" align="top" alt="Sponsor: GitHub - Copilot Max"></picture></a> <a href="https://healthsherpa.com"><picture><source media="(max-width: 600px)" srcset="https://logos.galtzo.com/assets/images/sponsors/phone/healthsherpa.svg"><img src="https://logos.galtzo.com/assets/images/sponsors/healthsherpa.svg" align="top" alt="Sponsor: HealthSherpa - GitHub Sponsors"></picture></a> <a href="https://opensource.microsoft.com"><picture><source media="(max-width: 600px)" srcset="https://logos.galtzo.com/assets/images/sponsors/phone/microsoft.svg"><img src="https://logos.galtzo.com/assets/images/sponsors/microsoft.svg" align="top" alt="Sponsor: Microsoft - Azure compute resources"></picture></a>

<sub>Create sponsorship badges for your project with [kettle-sponsors](https://github.com/kettle-dev/kettle-sponsors).</sub>
<!-- kettle-sponsors:cards:end -->

**If you're working in a company that's making significant use of kettle-dev tools we'd
appreciate it if you suggest to your company to become a kettle-dev sponsor.**

## 💡 Info you can shake a stick at

| Tokens to Remember | [![Gem name][⛳️name-img]][⛳️gem-name] [![Gem namespace][⛳️namespace-img]][⛳️gem-namespace] |
|-------------------------|---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| Works with MRI Ruby 4 | [![Ruby current Compat][💎ruby-c-i]][🚎11-c-wf] [![Ruby HEAD Compat][💎ruby-headi]][🚎3-hd-wf]|
| Support & Community | [![Join Me on Daily.dev's RubyFriends][✉️ruby-friends-img]][✉️ruby-friends] [![Get help from RubyForum][✉️ruby-forum-img]][✉️ruby-forum] [![Live Chat on Discord][✉️discord-invite-img-ftb]][✉️discord-invite] [![Get help from me on Upwork][👨🏼‍🏫expsup-upwork-img]][👨🏼‍🏫expsup-upwork] [![Get help from me on Codementor][👨🏼‍🏫expsup-codementor-img]][👨🏼‍🏫expsup-codementor] |
| Source | [![Source on GitLab.com][📜src-gl-img]][📜src-gl] [![Source on CodeBerg.org][📜src-cb-img]][📜src-cb] [![Source on GitHub.com][📜src-gh-img]][📜src-gh] [![The best SHA: dQw4w9WgXcQ!][🧮kloc-img]][🧮kloc] |
| Documentation | [![Current release on RubyDoc.info][📜docs-cr-rd-img]][🚎yard-current] [![YARD on Galtzo.com][📜docs-head-rd-img]][🚎yard-head] [![Maintainer Blog][🚂maint-blog-img]][🚂maint-blog] [![GitLab Wiki][📜gl-wiki-img]][📜gl-wiki] [![GitHub Wiki][📜gh-wiki-img]][📜gh-wiki] |
| Compliance | [![License: AGPL-3.0-only][📄license-img]][📄license] [![Apache license compatibility: Category X][📄license-compat-img]][📄license-compat] [![📄ilo-declaration-img]][📄ilo-declaration] [![Security Policy][🔐security-img]][🔐security] [![Contributor Covenant 3.0][🪇conduct-img]][🪇conduct] [![SemVer 2.0.0][📌semver-img]][📌semver] |
| Style | [![Enforced Code Style Linter][💎rlts-img]][💎rlts] [![Keep-A-Changelog 1.0.0][📗keep-changelog-img]][📗keep-changelog] [![Gitmoji Commits][📌gitmoji-img]][📌gitmoji] [![Compatibility appraised by: appraisal2][💎appraisal2-img]][💎appraisal2] |
| Maintainer 🎖️ | [![Follow Me on LinkedIn][💖🖇linkedin-img]][💖🖇linkedin] [![Follow Me on Ruby.Social][💖🐘ruby-mast-img]][💖🐘ruby-mast] [![Follow Me on Bluesky][💖🦋bluesky-img]][💖🦋bluesky] [![Contact Maintainer][🚂maint-contact-img]][🚂maint-contact] [![My technical writing][💖💁🏼‍♂️devto-img]][💖💁🏼‍♂️devto] |
| `...` 💖 | [![Find Me on WellFound:][💖✌️wellfound-img]][💖✌️wellfound] [![Find Me on CrunchBase][💖💲crunchbase-img]][💖💲crunchbase] [![My LinkTree][💖🌳linktree-img]][💖🌳linktree] [![More About Me][💖💁🏼‍♂️aboutme-img]][💖💁🏼‍♂️aboutme] [🧊][💖🧊berg] [🐙][💖🐙hub] [🛖][💖🛖hut] [🧪][💖🧪lab] |

### Compatibility

The gem's declared runtime compatibility floor is MRI Ruby 4.0.0+.
CI workflows and Appraisals are generated for MRI Ruby 4.0.0+.
The current MRI CI lane runs on Linux and macOS.
The test floor is configured by `ruby.test_minimum` in `.structuredmerge/kettle-jem.yml`.
When it is higher than the runtime floor, older runtime-compatible Rubies are
not covered by the generated CI or Appraisal matrix.

<a href="https://github.com/kettle-dev"><img alt="kettle-dev Logo by Aboling0, CC BY-SA 4.0" src="https://logos.galtzo.com/assets/images/kettle-dev/avatar-128px.svg" width="14%" align="right"/></a>

The _amazing_ test matrix is powered by the kettle-dev stack.

<details markdown="1">
<summary>How kettle-dev manages complexity in tests</summary>

| Gem | Source | Role | Total downloads |
|-----|--------|------|---------------------|
| [appraisal2](https://clickgems.clickhouse.com/dashboard/appraisal2) | [GitHub](https://github.com/appraisal-rb/appraisal2) | multi-dependency Appraisal matrix generation | [![Total downloads for appraisal2](https://img.shields.io/gem/dt/appraisal2.svg?style=flat-square)](https://clickgems.clickhouse.com/dashboard/appraisal2) |
| [appraisal2-rubocop](https://clickgems.clickhouse.com/dashboard/appraisal2-rubocop) | [GitHub](https://github.com/appraisal-rb/appraisal2-rubocop) | RuboCop Appraisal generator integration | [![Total downloads for appraisal2-rubocop](https://img.shields.io/gem/dt/appraisal2-rubocop.svg?style=flat-square)](https://clickgems.clickhouse.com/dashboard/appraisal2-rubocop) |
| [kettle-dev](https://clickgems.clickhouse.com/dashboard/kettle-dev) | [GitHub](https://github.com/kettle-dev/kettle-dev) | development, release, and CI workflow tooling | [![Total downloads for kettle-dev](https://img.shields.io/gem/dt/kettle-dev.svg?style=flat-square)](https://clickgems.clickhouse.com/dashboard/kettle-dev) |
| [kettle-jem](https://clickgems.clickhouse.com/dashboard/kettle-jem) | [GitHub](https://github.com/kettle-dev/kettle-jem) | Appraisals & CI workflow templates | [![Total downloads for kettle-jem](https://img.shields.io/gem/dt/kettle-jem.svg?style=flat-square)](https://clickgems.clickhouse.com/dashboard/kettle-jem) |
| [kettle-soup-cover](https://clickgems.clickhouse.com/dashboard/kettle-soup-cover) | [GitHub](https://github.com/kettle-dev/kettle-soup-cover) | SimpleCov coverage policy and reporting | [![Total downloads for kettle-soup-cover](https://img.shields.io/gem/dt/kettle-soup-cover.svg?style=flat-square)](https://clickgems.clickhouse.com/dashboard/kettle-soup-cover) |
| [kettle-test](https://clickgems.clickhouse.com/dashboard/kettle-test) | [GitHub](https://github.com/kettle-dev/kettle-test) | standard test runner and coverage harness | [![Total downloads for kettle-test](https://img.shields.io/gem/dt/kettle-test.svg?style=flat-square)](https://clickgems.clickhouse.com/dashboard/kettle-test) |
| [rubocop-lts](https://clickgems.clickhouse.com/dashboard/rubocop-lts) | [GitHub](https://github.com/rubocop-lts/rubocop-lts) | Ruby-version-aware linting | [![Total downloads for rubocop-lts](https://img.shields.io/gem/dt/rubocop-lts.svg?style=flat-square)](https://clickgems.clickhouse.com/dashboard/rubocop-lts) |
| [turbo_tests2](https://clickgems.clickhouse.com/dashboard/turbo_tests2) | [GitHub](https://github.com/galtzo-floss/turbo_tests2) | parallel test execution | [![Total downloads for turbo_tests2](https://img.shields.io/gem/dt/turbo_tests2.svg?style=flat-square)](https://clickgems.clickhouse.com/dashboard/turbo_tests2) |

</details>

### Federated DVCS

<details markdown="1">
 <summary>Find this repo on federated forges (Coming soon!)</summary>

| Federated [DVCS][💎d-in-dvcs] Repository | Status | Issues | PRs | Wiki | CI |
|-------------------------------------------------|-------------------------------------------|-------------------|------------------|-----------------|----------------|
| 🧪 [kettle-dev/kettle-family on GitLab][📜src-gl] | The Truth | [💚][🤝gl-issues] | [💚][🤝gl-pulls] | [💚][📜gl-wiki] | 🐭 Tiny Matrix |
| 🧊 [kettle-dev/kettle-family on CodeBerg][📜src-cb] | An Ethical Mirror ([Donate][🤝cb-donate]) | [💚][🤝cb-issues] | [💚][🤝cb-pulls] | ➖ | ⭕️ No Matrix |
| 🐙 [kettle-dev/kettle-family on GitHub][📜src-gh] | Another Mirror | [💚][🤝gh-issues] | [💚][🤝gh-pulls] | [💚][📜gh-wiki] | 💯 Full Matrix |

</details>

<details markdown="1">
 <summary>👣 How will this project approach the September 2025 hostile takeover of RubyGems? 🚑️</summary>

I've summarized my thoughts in [this blog post](https://dev.to/galtzo/hostile-takeover-of-rubygems-my-thoughts-5hlo).

</details>

### Enterprise Support

For enterprise support from the maintainer, use [Upwork][👨🏼‍🏫expsup-upwork] or [CodeMentor][👨🏼‍🏫expsup-codementor].

Other support channels:

- [![Ruby Users Forum][✉️ruby-forum-img]][✉️ruby-forum]
- [![Live Chat on Discord][✉️discord-invite-img-ftb]][✉️discord-invite]

## 🔐 Security

See [SECURITY.md][🔐security].

## 🤝 Contributing

If you need some ideas of where to help, you could work on adding more code coverage,
check [issues][🤝gh-issues] or [PRs][🤝gh-pulls], or use the gem and think about how it could be better.

We [![Keep A Changelog][📗keep-changelog-img]][📗keep-changelog] so if you make changes, remember to update it.

See [CONTRIBUTING.md][🤝contributing] for more detailed instructions.

Want to contribute with AI coding agents? This project is developed with [Cloudroom][🖇cloudroom] and ships an `AGENTS.md` with repo conventions so agents can jump straight in. Signing up with [my referral link][🖇cloudroom] also supports ongoing maintenance at no extra cost to you.

### 🚀 Release Instructions

See [CONTRIBUTING.md][🤝contributing].

### Code Coverage

<details markdown="1">
<summary>Coverage service badges</summary>

[![Coverage Graph][🏀codecov-g]][🏀codecov]

[![Coveralls Test Coverage][🏀coveralls-img]][🏀coveralls]

[![QLTY Test Coverage][🏀qlty-covi]][🏀qlty-cov]

</details>

### 🪇 Code of Conduct

Everyone interacting with this project's codebases, issue trackers,
chat rooms and mailing lists agrees to follow the [![Contributor Covenant 3.0][🪇conduct-img]][🪇conduct].

## 🌈 Contributors

[![Contributors][🖐contributors-img]][🖐contributors]

Made with [contributors-img][🖐contrib-rocks].

Also see GitLab Contributors: [https://gitlab.com/kettle-dev/kettle-family/-/graphs/main][🚎contributors-gl]

## 📌 Versioning

This library follows [![Semantic Versioning 2.0.0][📌semver-img]][📌semver] for its public API where practical.
For most applications, prefer the [Pessimistic Version Constraint][📌pvc] with two digits of precision.

For example:

```ruby
spec.add_dependency("kettle-family", "~> 1.0")
```

<details markdown="1">
<summary>📌 Is "Platform Support" part of the public API? More details inside.</summary>

Dropping support for a platform can be a breaking change for affected users.
If a release changes supported platforms, it should be called out clearly in the changelog and versioned with that impact in mind.

To get a better understanding of how SemVer is intended to work over a project's lifetime,
read this article from the creator of SemVer:

- ["Major Version Numbers are Not Sacred"][📌major-versions-not-sacred]

</details>

See [CHANGELOG.md][📌changelog] for a list of releases.

## 📄 License

The gem is available under the following license: [AGPL-3.0-only](https://github.com/kettle-dev/kettle-family/blob/main/AGPL-3.0-only.md).
See [LICENSE.md][📄license] for details.

If none of the available licenses suit your use case, please [contact us](mailto:floss@galtzo.com) to discuss a custom commercial license.

### © Copyright

See [LICENSE.md][📄license] for the official copyright notice.

<details markdown="1">
<summary>Copyright holders</summary>

- Copyright (c) 2026 Peter H. Boling

</details>

### Please give the project a star ⭐ ♥.

Many parts of this project are actively managed by a [kettle-jem](https://github.com/structuredmerge/structuredmerge-ruby/tree/main/gems/kettle-jem) smart template utilizing [StructuredMerge.org](https://structuredmerge.org) merge contracts.

If this project helps you, please consider supporting the maintainer. This is not gated on the project's license; it appears in every README:

[![Sponsor kettle-dev/kettle-family on Open Source Collective][🖇osc-all-bottom-img]][🖇osc] 💌 [![Sponsor me on GitHub Sponsors][🖇sponsor-bottom-img]][🖇sponsor] 💌 [![Sponsor me on Liberapay][⛳liberapay-bottom-img]][⛳liberapay] 💌 [![Donate on PayPal][🖇paypal-bottom-img]][🖇paypal] 💌 [![Buy me a coffee][🖇buyme-small-img]][🖇buyme] 💌 [![Donate at ko-fi.com][🖇kofi-img]][🖇kofi]

I use [Cloudroom][🖇cloudroom], an agentic AI coding environment, every day. It's the first AI product that made me say "shut up and take my money."
If you sign up with [my referral link][🖇cloudroom], I receive a share of your subscription for as long as you stay subscribed, at no extra cost to you.

[🖇cloudroom]: https://go.cloudroom.dev/u9f53f181a

Thanks for RTFM. ☺️

[⛳liberapay-img]: https://img.shields.io/liberapay/goal/pboling.svg?logo=liberapay&color=a51611&style=flat
[⛳liberapay-bottom-img]: https://img.shields.io/liberapay/goal/pboling.svg?style=for-the-badge&logo=liberapay&color=a51611
[⛳liberapay]: https://liberapay.com/pboling/donate
[🖇osc-all-img]: https://img.shields.io/opencollective/all/kettle-dev
[🖇osc-sponsors-img]: https://img.shields.io/opencollective/sponsors/kettle-dev
[🖇osc-backers-img]: https://img.shields.io/opencollective/backers/kettle-dev
[🖇osc-backers]: https://opencollective.com/kettle-dev#backer
[🖇osc-backers-i]: https://opencollective.com/kettle-dev/backers/badge.svg?style=flat
[🖇osc-sponsors]: https://opencollective.com/kettle-dev#sponsor
[🖇osc-sponsors-i]: https://opencollective.com/kettle-dev/sponsors/badge.svg?style=flat
[🖇osc-all-bottom-img]: https://img.shields.io/opencollective/all/kettle-dev?style=for-the-badge
[🖇osc-sponsors-bottom-img]: https://img.shields.io/opencollective/sponsors/kettle-dev?style=for-the-badge
[🖇osc-backers-bottom-img]: https://img.shields.io/opencollective/backers/kettle-dev?style=for-the-badge
[🖇osc]: https://opencollective.com/kettle-dev
[🖇sponsor-img]: https://img.shields.io/badge/Sponsor_Me!-pboling.svg?style=social&logo=github
[🖇sponsor-bottom-img]: https://img.shields.io/badge/Sponsor_Me!-pboling-blue?style=for-the-badge&logo=github
[🖇sponsor]: https://github.com/sponsors/pboling
[🖇kofi-img]: https://img.shields.io/badge/ko--fi-%E2%9C%93-a51611.svg?style=flat
[🖇kofi]: https://ko-fi.com/pboling
[🖇buyme-small-img]: https://img.shields.io/badge/buy_me_a_coffee-%E2%9C%93-a51611.svg?style=flat
[🖇buyme-img]: https://img.buymeacoffee.com/button-api/?text=Buy%20me%20a%20latte&emoji=&slug=pboling&button_colour=FFDD00&font_colour=000000&font_family=Cookie&outline_colour=000000&coffee_colour=ffffff
[🖇buyme]: https://www.buymeacoffee.com/pboling
[🖇paypal-img]: https://img.shields.io/badge/donate-paypal-a51611.svg?style=flat&logo=paypal
[🖇paypal-bottom-img]: https://img.shields.io/badge/donate-paypal-a51611.svg?style=for-the-badge&logo=paypal&color=0A0A0A
[🖇paypal]: https://www.paypal.com/paypalme/peterboling
[🖇floss-funding.dev]: https://floss-funding.dev
[🖇floss-funding-gem]: https://github.com/galtzo-floss/floss_funding
[✉️discord-invite]: https://discord.gg/3qme4XHNKN
[✉️discord-invite-img-ftb]: https://img.shields.io/discord/1373797679469170758?style=for-the-badge&logo=discord
[✉️ruby-friends-img]: https://img.shields.io/badge/daily.dev-%F0%9F%92%8E_Ruby_Friends-0A0A0A?style=for-the-badge&logo=dailydotdev&logoColor=white
[✉️ruby-friends]: https://app.daily.dev/squads/rubyfriends
[✉️ruby-forum-top-img]: https://img.shields.io/discourse/topics?server=https%3A%2F%2Fwww.rubyforum.org&style=flat&logo=discourse&label=Ruby%20Users%20Forum
[✉️ruby-forum-img]: https://img.shields.io/discourse/topics?server=https%3A%2F%2Fwww.rubyforum.org&style=for-the-badge&logo=discourse&label=Ruby%20Users%20Forum
[✉️ruby-forum]: https://www.rubyforum.org/tag/kettle-dev

[✇bundle-group-pattern]: https://gist.github.com/pboling/4564780
[⛳️gem-namespace]: https://github.com/kettle-dev/kettle-family
[⛳️namespace-img]: https://img.shields.io/badge/namespace-Kettle::Family-3C2D2D.svg?style=square&logo=ruby&logoColor=white
[⛳️gem-name]: https://clickgems.clickhouse.com/dashboard/kettle-family
[⛳️name-img]: https://img.shields.io/badge/name-kettle--family-3C2D2D.svg?style=square&logo=rubygems&logoColor=red
[⛳️tag-img]: https://img.shields.io/github/tag/kettle-dev/kettle-family.svg
[⛳️tag]: https://github.com/kettle-dev/kettle-family/releases
[🚂maint-blog]: http://www.railsbling.com/tags/kettle-family
[🚂maint-blog-img]: https://img.shields.io/badge/blog-railsbling-0093D0.svg?style=for-the-badge&logo=rubyonrails&logoColor=orange
[🚂maint-contact]: http://www.railsbling.com/contact
[🚂maint-contact-img]: https://img.shields.io/badge/Contact-Maintainer-0093D0.svg?style=flat&logo=rubyonrails&logoColor=red
[💖🖇linkedin]: http://www.linkedin.com/in/peterboling
[💖🖇linkedin-img]: https://img.shields.io/badge/LinkedIn-Profile-0B66C2?style=flat&logo=newjapanprowrestling
[💖✌️wellfound]: https://wellfound.com/u/peter-boling
[💖✌️wellfound-img]: https://img.shields.io/badge/peter--boling-orange?style=flat&logo=wellfound
[💖💲crunchbase]: https://www.crunchbase.com/person/peter-boling
[💖💲crunchbase-img]: https://img.shields.io/badge/peter--boling-purple?style=flat&logo=crunchbase
[💖🐘ruby-mast]: https://ruby.social/@galtzo
[💖🐘ruby-mast-img]: https://img.shields.io/mastodon/follow/109447111526622197?domain=https://ruby.social&style=flat&logo=mastodon&label=Ruby%20@galtzo
[💖🦋bluesky]: https://bsky.app/profile/galtzo.com
[💖🦋bluesky-img]: https://img.shields.io/badge/@galtzo.com-0285FF?style=flat&logo=bluesky&logoColor=white
[💖🌳linktree]: https://linktr.ee/galtzo
[💖🌳linktree-img]: https://img.shields.io/badge/galtzo-purple?style=flat&logo=linktree
[💖💁🏼‍♂️devto]: https://dev.to/galtzo
[💖💁🏼‍♂️devto-img]: https://img.shields.io/badge/dev.to-0A0A0A?style=flat&logo=devdotto&logoColor=white
[💖💁🏼‍♂️aboutme]: https://about.me/peter.boling
[💖💁🏼‍♂️aboutme-img]: https://img.shields.io/badge/about.me-0A0A0A?style=flat&logo=aboutme&logoColor=white
[💖🧊berg]: https://codeberg.org/pboling
[💖🐙hub]: https://github.org/pboling
[💖🛖hut]: https://sr.ht/~galtzo/
[💖🧪lab]: https://gitlab.com/pboling
[👨🏼‍🏫expsup-upwork]: https://www.upwork.com/freelancers/~014942e9b056abdf86?mp_source=share
[👨🏼‍🏫expsup-upwork-img]: https://img.shields.io/badge/UpWork-13544E?style=for-the-badge&logo=Upwork&logoColor=white
[👨🏼‍🏫expsup-codementor]: https://www.codementor.io/peterboling?utm_source=github&utm_medium=button&utm_term=peterboling&utm_campaign=github
[👨🏼‍🏫expsup-codementor-img]: https://img.shields.io/badge/CodeMentor-Get_Help-1abc9c?style=for-the-badge&logo=CodeMentor&logoColor=white
[💁🏼‍♂️peterboling]: http://www.peterboling.com
[🚂railsbling]: http://www.railsbling.com
[📜src-gl-img]: https://img.shields.io/badge/GitLab-FBA326?style=for-the-badge&logo=Gitlab&logoColor=orange
[📜src-gl]: https://gitlab.com/kettle-dev/kettle-family
[📜src-cb-img]: https://img.shields.io/badge/CodeBerg-4893CC?style=for-the-badge&logo=CodeBerg&logoColor=blue
[📜src-cb]: https://codeberg.org/kettle-dev/kettle-family
[📜src-gh-img]: https://img.shields.io/badge/GitHub-238636?style=for-the-badge&logo=GitHub&logoColor=green
[📜src-gh]: https://github.com/kettle-dev/kettle-family
[📜docs-cr-rd-img]: https://img.shields.io/badge/RubyDoc-Current_Release-943CD2?style=for-the-badge&logo=readthedocs&logoColor=white
[📜docs-head-rd-img]: https://img.shields.io/badge/YARD_on_Galtzo.com-HEAD-943CD2?style=for-the-badge&logo=readthedocs&logoColor=white
[📜gl-wiki]: https://gitlab.com/kettle-dev/kettle-family/-/wikis/home
[📜gh-wiki]: https://github.com/kettle-dev/kettle-family/wiki
[📜gl-wiki-img]: https://img.shields.io/badge/wiki-gitlab-943CD2.svg?style=for-the-badge&logo=gitlab&logoColor=white
[📜gh-wiki-img]: https://img.shields.io/badge/wiki-github-943CD2.svg?style=for-the-badge&logo=github&logoColor=white
[👽dl-rank]: https://clickgems.clickhouse.com/dashboard/kettle-family
[👽dl-ranki]: https://img.shields.io/gem/dt/kettle-family.svg
[👽version]: https://clickgems.clickhouse.com/dashboard/kettle-family
[👽versioni]: https://img.shields.io/gem/v/kettle-family.svg
[🏀qlty-mnt]: https://qlty.sh/gh/kettle-dev/projects/kettle-family
[🏀qlty-mnti]: https://qlty.sh/gh/kettle-dev/projects/kettle-family/maintainability.svg
[🏀qlty-cov]: https://qlty.sh/gh/kettle-dev/projects/kettle-family/metrics/code?sort=coverageRating
[🏀qlty-covi]: https://qlty.sh/gh/kettle-dev/projects/kettle-family/coverage.svg
[🏀codecov]: https://codecov.io/gh/kettle-dev/kettle-family
[🏀codecovi]: https://codecov.io/gh/kettle-dev/kettle-family/graph/badge.svg
[🏀coveralls]: https://coveralls.io/github/kettle-dev/kettle-family?branch=main
[🏀coveralls-img]: https://coveralls.io/repos/github/kettle-dev/kettle-family/badge.svg?branch=main
[🚎2-cov-wf]: https://github.com/kettle-dev/kettle-family/actions/workflows/coverage.yml
[🚎2-cov-wfi]: https://github.com/kettle-dev/kettle-family/actions/workflows/coverage.yml/badge.svg
[🚎3-hd-wf]: https://github.com/kettle-dev/kettle-family/actions/workflows/heads.yml
[🚎3-hd-wfi]: https://github.com/kettle-dev/kettle-family/actions/workflows/heads.yml/badge.svg
[🚎5-st-wf]: https://github.com/kettle-dev/kettle-family/actions/workflows/style.yml
[🚎5-st-wfi]: https://github.com/kettle-dev/kettle-family/actions/workflows/style.yml/badge.svg
[🚎11-c-wf]: https://github.com/kettle-dev/kettle-family/actions/workflows/current.yml
[🚎11-c-wfi]: https://github.com/kettle-dev/kettle-family/actions/workflows/current.yml/badge.svg
[🚎12-crh-wf]: https://github.com/kettle-dev/kettle-family/actions/workflows/dep-heads.yml
[🚎12-crh-wfi]: https://github.com/kettle-dev/kettle-family/actions/workflows/dep-heads.yml/badge.svg
[🚎13-🔒️-wf]: https://github.com/kettle-dev/kettle-family/actions/workflows/locked_deps.yml
[🚎13-🔒️-wfi]: https://github.com/kettle-dev/kettle-family/actions/workflows/locked_deps.yml/badge.svg
[🚎14-🔓️-wf]: https://github.com/kettle-dev/kettle-family/actions/workflows/unlocked_deps.yml
[🚎14-🔓️-wfi]: https://github.com/kettle-dev/kettle-family/actions/workflows/unlocked_deps.yml/badge.svg
[💎ruby-c-i]: https://img.shields.io/badge/Ruby-current-CC342D?style=for-the-badge&logo=ruby&logoColor=green
[💎ruby-headi]: https://img.shields.io/badge/Ruby-HEAD-CC342D?style=for-the-badge&logo=ruby&logoColor=blue
[🤝gh-issues]: https://github.com/kettle-dev/kettle-family/issues
[🤝gh-pulls]: https://github.com/kettle-dev/kettle-family/pulls
[🤝gl-issues]: https://gitlab.com/kettle-dev/kettle-family/-/issues
[🤝gl-pulls]: https://gitlab.com/kettle-dev/kettle-family/-/merge_requests
[🤝cb-issues]: https://codeberg.org/kettle-dev/kettle-family/issues
[🤝cb-pulls]: https://codeberg.org/kettle-dev/kettle-family/pulls
[🤝cb-donate]: https://donate.codeberg.org/
[🤝contributing]: https://github.com/kettle-dev/kettle-family/blob/main/CONTRIBUTING.md
[🏀codecov-g]: https://codecov.io/gh/kettle-dev/kettle-family/graph/badge.svg
[🖐contrib-rocks]: https://contrib.rocks
[🖐contributors]: https://github.com/kettle-dev/kettle-family/graphs/contributors
[🖐contributors-img]: https://contrib.rocks/image?repo=kettle-dev/kettle-family
[🚎contributors-gl]: https://gitlab.com/kettle-dev/kettle-family/-/graphs/main
[🪇conduct]: https://github.com/kettle-dev/kettle-family/blob/main/CODE_OF_CONDUCT.md
[🪇conduct-img]: https://img.shields.io/badge/Contributor_Covenant-3.0-259D6C.svg
[📌pvc]: http://guides.rubygems.org/patterns/#pessimistic-version-constraint
[📌semver]: https://semver.org/spec/v2.0.0.html
[📌semver-img]: https://img.shields.io/badge/semver-2.0.0-259D6C.svg?style=flat
[📌semver-breaking]: https://github.com/semver/semver/issues/716#issuecomment-869336139
[📌major-versions-not-sacred]: https://tom.preston-werner.com/2022/05/23/major-version-numbers-are-not-sacred.html
[📌changelog]: https://github.com/kettle-dev/kettle-family/blob/main/CHANGELOG.md
[📗keep-changelog]: https://keepachangelog.com/en/1.0.0/
[📗keep-changelog-img]: https://img.shields.io/badge/keep--a--changelog-1.0.0-34495e.svg?style=flat
[📌gitmoji]: https://gitmoji.dev
[📌gitmoji-img]: https://img.shields.io/badge/gitmoji_commits-%20%F0%9F%98%9C%20%F0%9F%98%8D-34495e.svg?style=flat-square
[🧮kloc]: https://www.youtube.com/watch?v=dQw4w9WgXcQ
[🧮kloc-img]: https://img.shields.io/badge/KLOC-13.037-FFDD67.svg?style=for-the-badge&logo=YouTube&logoColor=blue
[🔐security]: https://github.com/kettle-dev/kettle-family/blob/main/SECURITY.md
[🔐security-img]: https://img.shields.io/badge/security-policy-259D6C.svg?style=flat
[📄copyright-notice-explainer]: https://opensource.stackexchange.com/questions/5778/why-do-licenses-such-as-the-mit-license-specify-a-single-year
[📄license]: LICENSE.md
[📄license-ref]: https://github.com/kettle-dev/kettle-family/blob/main/AGPL-3.0-only.md
[📄license-img]: https://img.shields.io/badge/License-AGPL--3.0--only-259D6C.svg
[📄license-compat]: https://www.apache.org/legal/resolved.html#category-x
[📄license-compat-img]: https://img.shields.io/badge/Apache_Incompatible:_Category_X-%E2%9C%97-C0392B.svg?style=flat&logo=Apache

[⚔️duel]: https://github.com/sferik/duel-ruby
[⚔️duel-img]: https://raw.githubusercontent.com/sferik/duel-ruby/main/assets/badge.svg
[📄ilo-declaration]: https://www.ilo.org/declaration/lang--en/index.htm
[📄ilo-declaration-img]: https://img.shields.io/badge/ILO_Fundamental_Principles-✓-259D6C.svg?style=flat
[🚎yard-current]: http://rubydoc.info/gems/kettle-family
[🚎yard-head]: https://kettle-family.galtzo.com
[💎stone_checksums]: https://github.com/galtzo-floss/stone_checksums
[💎SHA_checksums]: https://gitlab.com/kettle-dev/kettle-family/-/tree/main/checksums
[💎rlts]: https://github.com/rubocop-lts/rubocop-lts
[💎rlts-img]: https://img.shields.io/badge/code_style_&_linting-rubocop--lts-34495e.svg?plastic&logo=ruby&logoColor=white
[💎appraisal2]: https://github.com/appraisal-rb/appraisal2
[💎appraisal2-img]: https://img.shields.io/badge/appraised_by-appraisal2-34495e.svg?plastic&logo=ruby&logoColor=white
[💎d-in-dvcs]: https://railsbling.com/posts/dvcs/put_the_d_in_dvcs/

<!-- kettle-jem:metadata:start -->

| Field | Value |
|---|---|
| Package | kettle-family |
| Description | 👩‍👩‍👧‍👧 Kettle::Family provides scripts and conventions for coordinating related Ruby gems as one family. |
| Homepage | https://github.com/kettle-dev/kettle-family |
| Source | https://github.com/kettle-dev/kettle-family |
| License | `AGPL-3.0-only` |
| Funding | https://github.com/sponsors/pboling, https://ko-fi.com/pboling, https://liberapay.com/pboling/donate, https://opencollective.com/kettle-dev, https://thanks.dev/u/gh/pboling, https://www.buymeacoffee.com/pboling |

<!-- kettle-jem:metadata:end -->
