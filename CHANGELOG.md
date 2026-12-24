# Changelog

[![SemVer 2.0.0][📌semver-img]][📌semver] [![Keep-A-Changelog 1.0.0][📗keep-changelog-img]][📗keep-changelog]

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog][📗keep-changelog],
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html),
and [yes][📌major-versions-not-sacred], platform and engine support are part of the [public API][📌semver-breaking].
Please file a bug if you notice a violation of semantic versioning.

[📌semver]: https://semver.org/spec/v2.0.0.html
[📌semver-img]: https://img.shields.io/badge/semver-2.0.0-FFDD67.svg?style=flat
[📌semver-breaking]: https://github.com/semver/semver/issues/716#issuecomment-869336139
[📌major-versions-not-sacred]: https://tom.preston-werner.com/2022/05/23/major-version-numbers-are-not-sacred.html
[📗keep-changelog]: https://keepachangelog.com/en/1.0.0/
[📗keep-changelog-img]: https://img.shields.io/badge/keep--a--changelog-1.0.0-FFDD67.svg?style=flat

## [Unreleased]

### Added

### Changed

### Deprecated

### Removed

### Fixed

### Security

## [1.3.87] - 2026-12-24

- TAG: [v1.3.87][1.3.87t]
- COVERAGE: 93.56% -- 12197/13037 lines in 64 files
- BRANCH COVERAGE: 78.10% -- 5171/6621 branches in 64 files
- 43.78% documented

### Added

- `kettle-family bump rec` recommends the bump level each member needs from what changed since its last release tag: public API changes, gemspec floors and dependencies, and Unreleased changelog entries. Mapping strategies (`semver`, `semver-pragmatic`, `zerover`) are selected with `--strategy` or `bump.rec` in the family config ([#183](https://github.com/kettle-dev/kettle-family/issues/183))

### Changed

- Declared `ast-merge` and `prism-merge` as direct runtime dependencies (previously only transitive via ast-crispr, which could drop them); `bump rec` now degrades to gemspec and changelog facts with a note naming the installed ast-merge version (via its version_gem query) when `Ast::Merge::Impact.api` is unavailable, instead of failing

## [1.3.86] - 2026-12-24

- TAG: [v1.3.86][1.3.86t]
- COVERAGE: 93.51% -- 12018/12852 lines in 63 files
- BRANCH COVERAGE: 78.02% -- 5095/6530 branches in 63 files
- 42.92% documented

### Added

- sync-root and the root-tooling pre-flight now warn when the canonical .github/mise-family.tasks.toml predates the installed kettle-family (missing generated managed tasks, e.g. `clone` after an upgrade), pointing at `kettle-family mise-tasks` as the refresh path; `sync-root --check` audits the staleness and exits 1

- Managed family mise task suite now includes a `mise-tasks` task wrapping `kettle-family mise-tasks`, so after a kettle-family upgrade the refresh named by the sync-root staleness warning is `mise run mise-tasks` (the bundle-exec form still works when the synced file itself predates the task)

### Changed

- [kc] kettle-jem/template: updated 9 project files since the last release:
  - code and tests (1)
  - dependencies (7)
  - documentation (1)

### Fixed

- kettle-jem-template-20261224-001 - Removed `gemfiles/modular/duel.gemfile` from the root `Gemfile` (keeping Duel in the `perf` appraisal / `gemfiles/perf.gemfile`) so Dependabot can resolve bundles on gems with `required_ruby_version` below Ruby 3.3.

## [1.3.85] - 2026-12-24

- TAG: [v1.3.85][1.3.85t]
- COVERAGE: 93.49% -- 11997/12832 lines in 63 files
- BRANCH COVERAGE: 77.95% -- 5081/6518 branches in 63 files
- 42.86% documented

### Added

- Add `kettle-family clone` command and `clone` mise task with manifest mode, GraphQL org discovery (`--from-org`), `--interactive` prompts for ambiguous forks/non-gem repos, and `ast-crispr-yaml-psych` + `ReleaseWaves` updates to `family.yml` for newly cloned RubyGem members

- kettle-jem-template-20261214-001 - Templating now adds new template defaults to `patterns` and `license_eye.dependency_licenses` in `.structuredmerge/kettle-jem.yml`, keeps project-added items, and drops only items the template itself removed (tracked under `config_defaults` in `.structuredmerge/kettle-jem.lock`). Empty `.github/FUNDING.yml` platform values (`open_collective`, `ko_fi`, `liberapay`, `buy_me_a_coffee`) are filled from configured funding values; existing values are never overwritten.

### Changed

- [kc] kettle-jem/template: updated 17 project files since the last release:
  - code and tests (1)
  - configuration (2)
  - dependencies (12)
  - other (1)
  - workflows (1)

- kettle-jem-template-20261215-001 - Default CI platforms to Linux for projects without a platform selection; macOS and Windows can be enabled in kettle-jem configuration.
- kettle-jem-template-20261216-002 - Duel performance regression guards are now enabled by default for `full`-profile gems (opt out with `workflows.duel: false`), seeding a starter `duel/boot_duel.rb` (`duel_process` using `code:` for Duel 0.4.0+) when no `duel/**/*_duel.rb` benchmarks exist yet; existing projects with custom `duel_process` benchmarks should rename `ruby:` to `code:` for Duel 0.4.0.

### Fixed

- Retry Bundler 4 `Bundler::GemspecError` missing/broken git-gemspec races in `Kettle::Family::BundlerRetry`
- kettle-jem-template-20261216-001 - `README.md` templating removes a stale duplicate `## 🦷 FLOSS Funding` section (with its dangling `OPENCOLLECTIVE-ORGANIZATIONS:END` marker and duplicate `[kettle-readme-backers]` reference) left by kettle-jem 8.0.0, and separates headings glued to a closing HTML tag so they are recognized.
- kettle-jem-template-20261217-001 - Copyright notices (`LICENSE.md` and related files) collapse author name aliases from kettle-jem's packaged defaults even when this project's `.structuredmerge/kettle-jem.yml` predates them, removing duplicate holder lines for the same person.
- kettle-jem-template-20261222-001 - `.gitignore` now ignores `Gemfile.local.lock` unanchored at any depth so local-path Bundler lockfiles in standalone gems and monorepo subgems are not accidentally committed.
- kettle-jem-template-20261223-001 - Ignore Combustion internal application test logs.

## [1.3.84] - 2026-12-22

- TAG: [v1.3.84][1.3.84t]
- COVERAGE: 93.87% -- 11638/12398 lines in 61 files
- BRANCH COVERAGE: 78.72% -- 4960/6301 branches in 61 files
- 41.14% documented

### Changed

- Populate descriptive `description` strings for all generated `mise-family.tasks.toml` tasks instead of falling back to `Run family <name>`, and avoid mid-sentence dots in `mise-trust` and `sync-root` CLI summaries

### Fixed

- Strip relayed `test_progress` NDJSON event lines from captured test stdout so they are not interleaved into final test reports

- Pass local-path env neutralization to `kettle-family` via `--env` instead of wrapping `bundle exec` in `env --` in generated `bup`/`bupb`/`update-bundler` mise tasks so `bundle exec` boots from the root's active lockfile

- Only print `committed root tooling in .github` from `kettle-family mise-tasks` when a commit is actually created; otherwise print `root tooling in .github already up to date`

## [1.3.83] - 2026-12-21

- TAG: [v1.3.83][1.3.83t]
- COVERAGE: 93.84% -- 11627/12390 lines in 61 files
- BRANCH COVERAGE: 78.63% -- 4953/6299 branches in 61 files
- 41.17% documented

### Added

- Validate member and monorepo root `README.md` files for undefined Markdown reference link definitions in `Kettle::Family::ReadinessCheck`

## [1.3.82] - 2026-12-15

- TAG: [v1.3.82][1.3.82t]
- COVERAGE: 93.81% -- 11573/12336 lines in 61 files
- BRANCH COVERAGE: 78.58% -- 4939/6285 branches in 61 files
- 41.52% documented

### Changed

- [kc] kettle-jem/template: updated 15 project files since the last release:
  - code and tests (1)
  - dependencies (8)
  - documentation (2)
  - other (4)

- kettle-jem-template-20261212-003 - Update the generated Discord notifier workflow to pin sarisia/actions-status-discord v1.17.0.

- Lockfile normalization is now on by default for `template` and `release`, using the standard command: `bundle update nomono`, the standard platform set (generic `aarch64-linux`/`x86_64-darwin` replaced by explicit gnu/musl/darwin platforms), and `bundle lock --add-checksums`. Families no longer need to copy the command into `.kettle/family.yml`; set `template.normalize_lockfiles: false` to opt out.

### Fixed

- Worktree commands (monorepo template/test/release workers, branch worktrees) now pin Mise `[env]` values built from `{{config_root}}` that point outside the checkout (e.g. `{{config_root}}/../structuredmerge`) to the source checkout's resolution. Previously Mise re-rendered them relative to the worktree, producing paths that do not exist. Values inside the checkout still follow the worktree, and explicit `--env` values still win.

- `release-state` no longer flags an independent-series member's namespaced GitHub release (e.g. `kettle-jem-v8.0.4`) with 🔴 as a version mismatch when it matches the released version

- kettle-jem-template-20261212-004 - Refresh the appraisal-root lockfile after templating changes direct sibling wiring so release tooling can find the locked nomono bootstrap gem.

- kettle-jem-template-20261212-005 - Generated `Appraisal.root.gemfile` now declares `gem "nomono"` outside the env-gated direct-sibling block (guarded by `!respond_to?(:generator_only)` and skipped below Ruby 3.2, nomono's own floor), so Bundler keeps nomono registry-locked in `Appraisal.root.gemfile.lock` across rewrites in every env while old-Ruby compatibility lanes can still bundle; previously the first plain-env `bundle` run dropped it and release bootstrap isolation failed with `Cannot isolate Gemfile bootstrap "nomono"`.

- kettle-jem-template-20261212-006 - Generated `Appraisal.root.gemfile` loads `gemfiles/modular/templating.gemfile` under plain Bundler (`bundle check`/`install`/`update`) when `K_JEM_TEMPLATING=true` or `STRUCTUREDMERGE_DEV` is set, not only inside `generator_only`, so unreleased StructuredMerge siblings resolve outside Appraisal generation.

- kettle-jem-template-20261213-001 - `.gitignore` no longer ignores the main `Gemfile.lock`: templating removes legacy `Gemfile.lock`, `/Gemfile.lock`, and `**/Gemfile.lock` rules, because the lockfile must be committed.

- kettle-jem-template-20261213-002 - Direct-sibling Gemfile wiring now covers sibling gems checked out in a directory with a different name (for example the `ruby-openid` gem in `ruby-openid2/`), passing nomono a `subdirs:` map, so the family `*_DEV` variable resolves them locally.

## [1.3.81] - 2026-12-14

- TAG: [v1.3.81][1.3.81t]
- COVERAGE: 93.80% -- 11537/12300 lines in 61 files
- BRANCH COVERAGE: 78.55% -- 4921/6265 branches in 61 files
- 41.30% documented

### Fixed

- `bup`/`update-bundler` also refresh a family root's local-path lockfile (`Gemfile.local.lock`) under the root's own mise env, so everyday root tasks such as `mise run state` pick up updated tools (e.g. a new kettle-family) instead of loading a stale local lock

## [1.3.80] - 2026-12-14

- TAG: [v1.3.80][1.3.80t]
- COVERAGE: 93.78% -- 11528/12293 lines in 61 files
- BRANCH COVERAGE: 78.54% -- 4914/6257 branches in 61 files
- 41.35% documented

### Added

- kettle-jem-template-20261206-002 - New optional `templates.include` / `templates.exclude` config keys layer durable per-project deviations over the template profile's default entries; both are re-applied on every templating run. Typical use: monorepos that lint at the root can exclude member RuboCop configs (`exclude: [.rubocop, .rubocop.yml, .rubocop_rspec.yml]`) without the profile sync restoring them.

### Changed

- [kc] kettle-jem/template: updated 40 project files since the last release:
  - code and tests (1)
  - dependencies (32)
  - documentation (2)
  - other (2)
  - workflows (3)

- kettle-jem-template-20261206-001 - The modular templating Gemfile now admits `tree_sitter_language_pack` 2.x
  (default requirements `"< 3", ">= 1.16.2"`, was `"~> 1.16", ">= 1.16.2"`), so bundles resolve the TSLP 2.0 alef-generated native binding; TSLP 2.0 requires Ruby >= 3.3, so older Rubies keep resolving 1.x.
- kettle-jem-template-20261207-001 - Documented the changelog and release policy in `AGENTS.md`: user-facing changes require an `## [Unreleased]` entry in `CHANGELOG.md` in the same PR (added via `bundle exec kettle-changelog --add-unreleased-entry`, the only approved method), purely internal changes need no entry, and no release should be proposed or cut when `## [Unreleased]` is empty.
- kettle-jem-template-20261210-003 - Gated `.github/workflows/platforms.yml` pull requests (macOS and Windows) on branch names (`platforms/*`, `macos/*`, `windows/*`, `feature/release*`) or `Release ` PR titles — matching JRuby and TruffleRuby workflows — and documented the branch conventions in `CONTRIBUTING.md`.

### Fixed

- kettle-jem-template-20261207-002 - Direct-sibling dependency blocks in generated `Gemfile`s indent the nomono bootstrap consistently with the enclosing `if` block; previously only its first line inherited indentation and the rest rendered flush-left, producing `Layout/IndentationConsistency` and `Layout/CommentIndentation` findings.

- kettle-jem-template-20261207-003 - Generated `gemfiles/modular/templating.gemfile` aligns the TSLP requirement branch with the project layout style (indented bodies, aligned `else`/`end`, no space inside hash braces).

- kettle-jem-template-20261207-004 - Generated `gemfiles/modular/style_local.gemfile` no longer ends its `local_gem_requirements` hash with a trailing comma (`Style/TrailingCommaInHashLiteral`).

- kettle-jem-template-20261207-005 - Generated `.simplecov` uses `SimpleCov::Configuration.method_defined?(:cover)`, satisfying RuboCop's `Style/ModuleMemberExistenceCheck`.

- kettle-jem-template-20261209-001 - Materialized every Ruby-series bucket and transitive modular gemfile referenced by static modular loaders (`gemfiles/modular/x_std_libs.gemfile`, `gemfiles/modular/rspec.gemfile`, `gemfiles/modular/runtime_heads.gemfile`, etc.), preventing Dependabot `dependency_file_not_found` errors on static `eval_gemfile` scans.

- kettle-jem-template-20261210-001 - Updated `.github/workflows/perf.yml` to pass HEAD's exact version-file Ruby (`steps.baseline.outputs.head_ruby`) to `setup-ruby-flash`, preventing Duel `c.ruby = :version_file` mismatches from floating minor caches or `mise.toml` task lines.

- kettle-jem-template-20261210-002 - Generated env-switched direct-sibling `eval_nomono_gems` wiring into `Appraisal.root.gemfile` (guarded by `!respond_to?(:generator_only)` so Appraisal2 skips it), allowing Bundler updates on `Appraisal.root.gemfile` to resolve unreleased sibling gems when `<FAMILY>_DEV` is set.

- kettle-jem-template-20261212-001 - License links in generated `LICENSE.md` and `README.md` percent-encode spaces in license file names (e.g. `Apache%20Software%20License%202.0.md`); raw spaces made the link target an invalid URI and crashed `rake yard` via `yard-relative_markdown_links`.

- kettle-jem-template-20261212-002 - The generated gemspec packages the RBS signature at `sig/<entrypoint_require>.rbs`, the path kettle-jem writes it to; gems whose name differs from their entrypoint (e.g. `ruby-openid` -> `openid`) no longer silently drop the signature from the package.

- Check actual Gemfile path dependencies before and after template synchronization so incompatible sibling checkouts are reported without blocking registry dependencies.

- `bupb`/`update-bundler` creates missing `Gemfile.lock` and `Appraisal.root.gemfile.lock` with `bundle lock` before pinning Bundler (#155)

- `template` commits legacy config migrations (`.kettle-family.yml` → `.kettle/family.yml`) on every branch in a member's stack, syncs each branch, and restores the original branch, instead of leaving one branch dirty and blocking the branch sync (#157)

- `bup`, `bupb`, `update-bundler`, and `template` process a member's whole branch stack (default branch plus every target branch) and leave the checkout on the default branch, instead of only the target lanes and wherever the last one ended (#158)

- Sibling-repo families treat the org `.github` checkout as a config project: `pull`/`push`/`up` sync it (and refresh the root tooling copies after a pull), managed mise task refreshes write and commit the tracked `.github` copies instead of root copies the next pre-flight overwrote, and `check` reports uncommitted, unpushed, or behind `.github` changes

- The `.github` config project is also covered by `sync`, the rebase pre-flight of config-reading commands (`template`, `bup`, `release`, …), `fix-remotes` and the push/sync remote check, and `mise-trust`; the `mise-tasks` command edits and commits the tracked `.github` copies

- Family releases now recover when a release child dies at Bundler boot with `version solving has failed` because a family dependency shipped after the bundle's last install: the offline boot-time re-resolve is detected, the bundle is installed once online (new `release_solve_remediate` phase, with the lockfile redirected to a disposable copy so the tooling checkout stays clean), and the release command is retried — instead of failing the whole wave with an opaque solver error ([#93](https://github.com/kettle-dev/kettle-dev/issues/93)).
- Member discovery no longer adopts gems nested inside a member (for example a kettle-fwd wrapper under `fwd/`, or an example gem): below the discovery root it stops at the first directory holding a gemspec, and it never treats a directory with `.kettle/fwd.yml` as a member.

## [1.3.79] - 2026-12-12

- TAG: [v1.3.79][1.3.79t]
- COVERAGE: 93.69% -- 11218/11973 lines in 58 files
- BRANCH COVERAGE: 78.33% -- 4760/6077 branches in 58 files
- 40.55% documented

### Added

- Merged-branch preflight for `up`, `pull`, `push`, `sync`, `bump`, `bup`,
  `template`, and `gha-sha-pins`: a member parked on a feature branch that is
  already merged (merge commit, rebase, or squash via a merged GitHub PR) is
  switched back to its default branch and the local branch is deleted.
  Unmerged branches are never deleted; dirty, upstream-gone, or never-pushed
  ones are excluded with a remedy while the rest of the family continues.

### Changed

- Development dependency `gem_mine` raised to `>= 0.1.13`; the `release_pre_clean`
  hot-load specs now install real multi-file fixture gems
  ([#147](https://github.com/kettle-dev/kettle-family/issues/147)).

### Fixed

- Release-mode `bupb` on the family root also unlocks the family gems the root
  lockfile locks. A local-path run (any root `bundle exec`) re-pins them to
  unpublished local versions, which the conservative `--bundler=` update could
  not move after `release_pre_clean` uninstalled them
  ([#144](https://github.com/kettle-dev/kettle-family/issues/144)).

- `bup` repairs the appraisal root bundle with `bundle update` instead of
  `bundle install`. A stale, untracked `Appraisal.root.gemfile.lock` could pin
  an unpublished gem that `release_pre_clean` had just uninstalled
  ([#142](https://github.com/kettle-dev/kettle-family/issues/142)).

- `release_pre_clean` hot-loads (requires every library file of) unreleased
  gems the running process loaded, then uninstalls them with the other
  candidates. Keeping them installed (#137) let the update re-pin them, so
  committed lockfiles failed validation. A gem that cannot be hot-loaded is
  still kept and reported
  ([#140](https://github.com/kettle-dev/kettle-family/issues/140)).

- Member and family shell commands run with `sh -c` instead of a login shell
  (`sh -lc`). On macOS a login shell's `path_helper` put `/usr/bin` ahead of
  the `PATH` from `mise exec`, so `bundle` resolved to the system Ruby and
  releases failed ([#136](https://github.com/kettle-dev/kettle-family/issues/136)).
- `release_pre_clean` no longer uninstalls gem versions the running process
  has loaded (such as an unreleased kettle-family or kettle-dev running the
  command), which crashed the run with a `LoadError`. They are kept and
  reported with the `gem uninstall` command to run afterwards
  ([#137](https://github.com/kettle-dev/kettle-family/issues/137)).

- The merged-branch preflight no longer blocks a merged feature branch that
  has uncommitted changes. It carries them to the default branch the same way
  `up` carries them across a pull (stash, switch, `git stash apply --index`,
  drop), keeping and naming the stash if they cannot be restored. Failure
  reasons now distinguish unmerged branches from a failed return home.

- `bup` now leaves the appraisal root bundle installed (`bundle check`, then
  `bundle install` only when needed), so a following `bupb` no longer fails
  with "This Bundle hasn't been installed yet" on the untracked
  `Appraisal.root.gemfile.lock`.

- `reconcile-releases` reconciles every release target branch row, not just the
  last row per member, and passes `--target <branch>` for maintenance-branch
  backfills ([#131](https://github.com/kettle-dev/kettle-family/issues/131)).

- Release preflight checks that the gem signing key
  (`~/.ssh/gem-private_key.pem`) exists when a selected gemspec signs with it,
  instead of failing at `rake build` after release prep
  ([#149](https://github.com/kettle-dev/kettle-family/issues/149)).

## [1.3.78] - 2026-12-11

- TAG: [v1.3.78][1.3.78t]
- COVERAGE: 93.64% -- 11036/11785 lines in 57 files
- BRANCH COVERAGE: 78.29% -- 4670/5965 branches in 57 files
- 40.43% documented

### Fixed

- Detect incompatible local sibling versions before templating, using the environment and local-gem exclusions passed to each member.

## [1.3.77] - 2026-12-10

- TAG: [v1.3.77][1.3.77t]
- COVERAGE: 93.64% -- 11026/11775 lines in 57 files
- BRANCH COVERAGE: 78.25% -- 4663/5959 branches in 57 files
- 40.43% documented

### Fixed

- Validate GitHub Actions SHA pins exclusively during release preflight (failing before Wave 1 publishes any gem when any member has outdated workflow pins) and pass `KETTLE_PRE_RELEASE_SKIP_GHA_SHA_PINS=true` to member releases so the release train is never interrupted mid-flight by GHA pin checks.

## [1.3.76] - 2026-12-10

- TAG: [v1.3.76][1.3.76t]
- COVERAGE: 93.64% -- 11004/11752 lines in 57 files
- BRANCH COVERAGE: 78.24% -- 4653/5947 branches in 57 files
- 40.43% documented

### Fixed

- Retry `gem uninstall` with `--ignore-dependencies` whenever `Gem::DependencyRemovalException` appears in stdout or stderr and candidates remain installed, even when RubyGems exits 0 (preventing misleading `"gem uninstall reported success but ... remains"` failures during `release_pre_clean`; [structuredmerge-ruby#187](https://github.com/structuredmerge/structuredmerge-ruby/issues/187)).

## [1.3.75] - 2026-12-09

- TAG: [v1.3.75][1.3.75t]
- COVERAGE: 93.63% -- 11002/11751 lines in 57 files
- BRANCH COVERAGE: 78.24% -- 4653/5947 branches in 57 files
- 40.43% documented

### Added

- Managed family mise tasks now include sync-root (bundle exec kettle-family sync-root), hoisting root-tooling sync into the generated mise-family.tasks.toml (#123)

### Changed

- sync-root (and the root-tooling pre-flight) no longer sync .kettle/family.yml: the .github checkout copy is canonical and read natively since 1.3.74, so a root copy can only drift (#121, #123)

### Fixed

- update-bundler --execute: lazy-require kettle/dev/bundler_pinning so the command works in family roots where nothing else loaded it (uninitialized constant Kettle::Dev::BundlerPinning) (#125)

## [1.3.74] - 2026-12-09

- TAG: [v1.3.74][1.3.74t]
- COVERAGE: 93.63% -- 11002/11750 lines in 57 files
- BRANCH COVERAGE: 78.26% -- 4654/5947 branches in 57 files
- 40.43% documented

### Added

- Config: treat `.github/.kettle/family.yml` (the org `.github` repo checkout) as the canonical family config; a root `.kettle/family.yml` becomes a legacy/synced fallback, read only when the `.github` copy is absent, and legacy migration never writes a root copy that would shadow it (#121)

- kettle-family sync-root: sync canonical family-root tooling (mise.toml, mise-family.tasks.toml, Gemfile, .kettle/family.yml, root bin scripts) from the org .github checkout to the family root, with --check drift audit (#123)

- Pre-flight root sync: every kettle-family command (except sync-root/version/help) heals drifted family-root tooling from the org .github checkout before running, re-trusting mise when mise.toml was healed, so canonical .github copies never drift (#123)

## [1.3.73] - 2026-12-06

- TAG: [v1.3.73][1.3.73t]
- COVERAGE: 93.59% -- 10918/11666 lines in 56 files
- BRANCH COVERAGE: 78.27% -- 4625/5909 branches in 56 files
- 39.79% documented

### Added

- `state` gains a 🌊 first column with each member's release wave (1-based, the numbering `--only waveN` selects), planned over the whole family so a selected subset keeps its real wave numbers; it is omitted when waves cannot be planned

### Changed

- [kc] kettle-jem/template: updated 20 project files since the last release:
  - code and tests (1)
  - dependencies (10)
  - other (2)
  - workflows (7)

- kettle-jem-template-20261204-002 - Gated the `AGENTS.md` `autoload` loading
  guidance on Ruby `>= 3.2` (and single-threaded CLIs), recommending eager `require_relative` (`require` on `< 1.9.2`) for multi-threaded `< 3.2` or TruffleRuby libraries.

### Fixed

- Recommended `git remote set-url` commands in `fix-remotes`, `check`, and remote-check reports now name the repository with `git -C <git root>`, so they edit the right checkout when pasted from the family root or any other directory (previously a bare `git remote set-url` ran against whatever repository the shell was in)

- `state` no longer prints a member's release-target branch row when it only repeats the current row (the checkout is that branch and every compared cell matches, for example `oauth2` on `1-4-stable`); a note names the collapsed rows, and rows that differ, such as a dirty checkout or a branch that is not checked out, still render. JSON and selection are unchanged

## [1.3.72] - 2026-12-05

- TAG: [v1.3.72][1.3.72t]
- COVERAGE: 93.55% -- 10881/11631 lines in 56 files
- BRANCH COVERAGE: 78.22% -- 4605/5887 branches in 56 files
- 39.84% documented

### Added

- `state` gains a 💬 column with the number of open Ruby Users Forum topics for each project's forum tag (`rubyforum.project_tag`, else `family_tag`, from the project's `.structuredmerge/kettle-jem.yml`, else the family root's), and an `rf` command lists them. Fetched by default over the forum's public Discourse JSON API (`/filter.json?q=tag:<tag> status:open`, no key and no `gh`); tags are deduplicated, a shared tag is reported once on its first member, the column self-hides at 0, an unavailable count renders `?`, `--no-rf` skips it. The `rf` command also reports a tag the forum does not have (the filter endpoint cannot tell it from an empty one, so `rf` makes a second request to `/tag/<tag>.json` for tags with no open topics); `state` never makes that request, to stay fast. Progress goes to stderr and `forum_activity` events to the event tape

### Changed

- `state` git column: commits the release flow makes after tagging (`chore(checksums):` / `chore(release):` subjects) no longer count as ahead, so a freshly released gem shows `-` instead of `^1`; the legend and README say so

## [1.3.71] - 2026-12-05

- TAG: [v1.3.71][1.3.71t]
- COVERAGE: 93.72% -- 10777/11499 lines in 55 files
- BRANCH COVERAGE: 78.41% -- 4572/5831 branches in 55 files
- 39.71% documented

### Added

- `prs`, `iss`, and `sec` commands list open pull requests (drafts excluded unless `--drafts`), open issues, and open Dependabot alerts for each family repository (bot-authored items are hidden unless `--bots`, with a count of how many were hidden; `--json` carries the complete items in `diagnostics`)

- `state` gains 🔀 (open non-draft PRs), 🐛 (open issues), and 🔓 (open Dependabot alerts) count columns, fetched by default in one aliased GraphQL request via `gh` (skip with `--no-prs`, `--no-iss`, `--no-sec`). Columns self-hide when every count is 0, `0` renders as `-`, a count that could not be determined renders as `?` (never `-`), and a repository shared by several members is reported once, on its first member. Progress is printed to stderr and every step is taped as `repo_activity` events (NDJSON via `--events` and the family event tape)

## [1.3.70] - 2026-12-04

- TAG: [v1.3.70][1.3.70t]
- COVERAGE: 93.85% -- 10569/11262 lines in 54 files
- BRANCH COVERAGE: 78.64% -- 4498/5720 branches in 54 files
- 39.86% documented

### Changed

- Compact the `state` / `release-state` table for higher signal-to-noise: chain matching versions across `V.rb`/`ch`/`rel`/`GH` with `←`, collapse `unrel`/`prep`/`pend`/`bump` into a single `state` column, compact `^ / v / ~` into `git`, auto-hide `T(n)` when all rows have zero lag, auto-hide `br` (renamed from `checkout`) when all rows share `main`/`master`, render `CI` with distinct-shape emoji (`✅`/`⏳`/`❌`/`🔼`/`❓`/`-`), and add TTY-only ANSI dimming/highlighting (respecting `NO_COLOR` / `CLICOLOR_FORCE`).

### Fixed

- Render remaining unfinished CI workflows (`ci:wait:<workflow>` / `ci:wait:<workflow> (+N)`) in release progress bars when `github_tick` events include `remaining`, instead of staying frozen on the last completed workflow.

## [1.3.69] - 2026-12-04

- TAG: [v1.3.69][1.3.69t]
- COVERAGE: 93.79% -- 10470/11163 lines in 54 files
- BRANCH COVERAGE: 78.48% -- 4434/5650 branches in 54 files
- 40.19% documented

### Added

- Add point-in-time GitHub Actions CI snapshot slicing (`ci:pass`/`ci:p`, `ci:run`/`ci:r`, `ci:fail`/`ci:f`, `ci:unpushed`/`ci:u`, `ci:error`/`ci:?`, `ci:none`/`ci:-`) to `--only` and `--exclude`, with single-request-per-repo snapshots (`CiMonitor#snapshots`, `poll_jobs: false`), fail-fast `F` precedence, and pre-filtering by non-CI selectors before querying GitHub.
- Show a 1-character `CI` snapshot column (`P`/`R`/`F`/`U`/`?`/`-`) in `state` / `release-state` by default, with `--no-ci` to skip GitHub Actions lookups.

### Changed

- Allow mixing explicit member names and wave selectors with release-state and CI tokens in `--only` and `--exclude`.
- Default `release` (when `--only` is empty and neither `--skip-ci` nor `--local-ci` is passed) to exclude known failing CI (`ci:fail`) and automatically defer downstream pending gems whose pending dependencies were excluded by CI (explicit member selection overrides deferral).

## [1.3.68] - 2026-12-04

- TAG: [v1.3.68][1.3.68t]
- COVERAGE: 93.69% -- 10282/10974 lines in 54 files
- BRANCH COVERAGE: 78.51% -- 4356/5548 branches in 54 files
- 40.08% documented

### Fixed

- Enable live `WorkflowProgress` output for `kettle-family ci` in `CLI#progress_io` (since `ci` is read-only and has no `--execute` flag, gating on `options[:execute]` made `kettle-family ci` appear silently hung while polling) and pass `count:` to `WorkflowProgress#finish_member` so settled repos show accurate `(done/total)` counts on first poll.

## [1.3.67] - 2026-12-04

- TAG: [v1.3.67][1.3.67t]
- COVERAGE: 93.69% -- 10280/10972 lines in 54 files
- BRANCH COVERAGE: 78.51% -- 4354/5546 branches in 54 files
- 40.08% documented

### Changed

- [kc] kettle-jem/template: updated 12 project files since the last release:
  - code and tests (1)
  - dependencies (9)
  - other (2)

- kettle-jem-template-20261204-001 - Documented the `autoload` library-loading
  convention and the `kettle-jem`-managed `version.rb` `require_relative` exception in `AGENTS.md`.

## [1.3.66] - 2026-12-04

- TAG: [v1.3.66][1.3.66t]
- COVERAGE: 93.69% -- 10280/10972 lines in 54 files
- BRANCH COVERAGE: 78.51% -- 4354/5546 branches in 54 files
- 40.08% documented

### Added

- Support optional `only: [member, ...]` member scoping on entries in `.github/.kettle/sponsors.yml` / `.kettle/sponsors.yml` (`Config#sponsors_config_for`), so org-wide sponsor configs can keep project-scoped sponsors (for the org profile README) while syncing them only to the listed family members during `template`.

### Changed

- Convert `Kettle::Family` (and `Kettle::Family::Secrets::Broker`) from eager/inline `require_relative` loading to `autoload` across `lib/kettle/family.rb` (keeping `kettle-jem`'s `require_relative "family/version"` setup intact) and remove redundant internal `require_relative` calls.

### Fixed

- Resolve `Kettle::Family::DependencyFloor` and `Kettle::Family::VersionBump` via `autoload` so referencing them before `ReleaseWaves` runs no longer fails with `NameError: uninitialized constant` under parallel/random spec ordering.

## [1.3.65] - 2026-12-04

- TAG: [v1.3.65][1.3.65t]
- COVERAGE: 93.70% -- 10287/10979 lines in 54 files
- BRANCH COVERAGE: 78.50% -- 4349/5540 branches in 54 files
- 40.33% documented

### Fixed

- Load org-level `.github/.kettle/sponsors.yml` (and sibling `../.github/.kettle/sponsors.yml` for monorepos) in `Kettle::Family::Config#sponsors_config`, merging any family-root `.kettle/sponsors.yml` overrides on top, so families whose canonical sponsor config lives in the org `.github` repo sync sponsors into every member during `template`.
- Recognize Bundler 4 / PubGrub registry-propagation errors (`<gem> <constraint> could not be found in rubygems repository ...`) in `Workflow#dependency_floor_registry_retryable?` so `dependency_floor_lockfiles` retries instead of failing after 1 attempt when a mirror like `gem.coop` lags behind a just-published wave.

## [1.3.64] - 2026-12-04

- TAG: [v1.3.64][1.3.64t]
- COVERAGE: 93.69% -- 10271/10963 lines in 54 files
- BRANCH COVERAGE: 78.47% -- 4338/5528 branches in 54 files
- 40.50% documented

### Changed

- Widen StructuredMerge runtime dependencies (`ast-crispr`, `ast-crispr-ruby-prism`, `ast-crispr-toml`, `kettle-jem`, `psych-merge`, `toml-merge`) from `~> 7.1` to `>= 7.1.x, < 9` to support StructuredMerge 8.x alongside 7.1.x.

## [1.3.63] - 2026-12-04

- TAG: [v1.3.63][1.3.63t]
- COVERAGE: 93.67% -- 10259/10952 lines in 54 files
- BRANCH COVERAGE: 78.47% -- 4333/5522 branches in 54 files
- 40.50% documented

### Fixed

- Advance pessimistic (`~> X.Y` / `~> X.Y, >= X.Y.Z`) family sibling dependency constraints in `Kettle::Family::VersionBump` when a major bump invalidates them (e.g., `~> 7.1, >= 7.1.8` → `~> 8.0` on a `7.x` → `8.0.0` bump), while keeping still-satisfied pessimistic constraints unchanged.
- Classify `Text file busy` / `Text+file+busy` (`Errno::ETXTBSY`) concurrent Bundler binstub races as transient in `Kettle::Family::BundlerRetry` (catching both direct stderr and truncated Bundler bug-report URLs), and guard `prepare_template_dependencies_install` `bundle install` with the shared XDG `bundle-install-<ruby-abi>.lock` flock.

## [1.3.62] - 2026-12-04

- TAG: [v1.3.62][1.3.62t]
- COVERAGE: 93.66% -- 10242/10935 lines in 54 files
- BRANCH COVERAGE: 78.50% -- 4330/5516 branches in 54 files
- 40.50% documented

### Added

- Add `release --ci-time-limit SECONDS` / `release.ci_time_limit` and `release --ci-required-workflows LIST` / `release.ci_required_workflows` options, plumbed through to `kettle-release` (`--ci-time-limit`, `--ci-required-workflows`, `K_RELEASE_CI_TIME_LIMIT`, `K_RELEASE_CI_REQUIRED_WORKFLOWS`)
- Add `kettle-family ci` command (and managed `mise run ci` task) to monitor GitHub Actions CI for the current branch and `HEAD` commit across family repos with `--once`, `--all`, `--only`, `--interval`, `--timeout`, monorepo deduplication, unpushed-`HEAD` detection, and live `✓pass ✗fail` progress columns

### Changed

- Render a `(family root)` member progress row with live `--events` updates in `template` (matching `bup`) before `template summary:`, so monorepo root templating shows active phase progress instead of going silent
- [kc] kettle-jem/template: updated 4 project files since the last release:
  - dependencies (3)
  - other (1)

## [1.3.61] - 2026-12-03

- TAG: [v1.3.61][1.3.61t]
- COVERAGE: 93.92% -- 9959/10604 lines in 53 files
- BRANCH COVERAGE: 78.94% -- 4206/5328 branches in 53 files
- 40.46% documented

### Changed

- Skip `PublishedVersionCheck` during `bup` when `Gemfile.lock` has no uncommitted git changes, and parallelize uncached registry lookups across 8 threads with a thread-safe `REGISTRY_MEMO` mutex

## [1.3.60] - 2026-12-03

- TAG: [v1.3.60][1.3.60t]
- COVERAGE: 93.91% -- 9925/10569 lines in 53 files
- BRANCH COVERAGE: 79.02% -- 4199/5314 branches in 53 files
- 40.58% documented

### Added

- kettle-jem-template-20261025-001 - Duel performance regression guards: the
  Perf workflow compares each pull request, each push to main, and, on a
  schedule, the last release, and `rake duel` compares local changes, with
  the benchmarks in `duel/`.

### Changed

- Remove gemspec dependency-wave barriers from `kettle-family template`: independent sibling repos and worktree-isolated monorepo members now run in a single flat `--jobs N` worker pool so each completed member immediately opens a slot for the next (shared mutable checkouts without worktrees remain serialized).

- Flatten `kettle-family install` (`LocalInstall`) into a single worker pool per group without dependency-wave barriers (`gem install` already passes `--ignore-dependencies`), and parallelize `lint`, `docs` (distinct git roots), `pull`/`push`/`up`, and sibling-repo `bup`/`bupb`/`update-bundler` (routed through `BundlerRetry::Runner` and throttled by `Concurrency.network_jobs`, default cap 4, to avoid upstream GitHub/RubyGems thundering herd).

- Speed up `Discovery#discover_members` by pruning scratch/vendored directories (`.git`, `tmp`, `vendor`, `spec`, `test`, `benchmarks`, `node_modules`, `pkg`, `coverage`) during traversal, filtering `members.exclude` patterns in memory before invoking git, and batching `git check-ignore --stdin -z` into a single subprocess instead of one per gemspec (cutting discovery on 16-member sibling families from ~28s to <1s).

- [kc] kettle-jem/template: updated 19 project files since the last release:
  - code and tests (1)
  - dependencies (10)
  - documentation (1)
  - other (3)
  - workflows (4)

- kettle-jem-template-20261203-007 - Split non-Linux CI lanes (macOS and
  Windows) out of `.github/workflows/current.yml` into `.github/workflows/platforms.yml`
  (with `fail-fast: false`) so macOS runner starvation does not turn the Current MRI badge red.

### Fixed

- Canonicalize absolute rebased `PATH` remotes in `rebase_lockfile_path_remotes` and canonicalize expected tmpdir paths in `workflow_template_spec.rb` so macOS `/var` → `/private/var` symlinked temp dirs match cleanly.

## [1.3.59] - 2026-12-03

- TAG: [v1.3.59][1.3.59t]
- COVERAGE: 94.37% -- 9852/10440 lines in 53 files
- BRANCH COVERAGE: 79.58% -- 4159/5226 branches in 53 files
- 40.55% documented

### Changed

- [kc] kettle-jem/prepare: updated 5 project files since the last release:
  - dependencies (5)

- kettle-jem-template-20261203-002 - Updated `CODE_OF_CONDUCT.md` and README
  badges from Contributor Covenant 2.1 to Contributor Covenant 3.0.
- kettle-jem-template-20261203-004 - Development Gemfiles now pass
  `relative_paths: true` to `nomono` (`>= 1.1.20`) so sibling `Gemfile.lock`
  PATH remotes stay relative and checkout-independent.
- kettle-jem-template-20261203-006 - Trimmed generated `AGENTS.md` to ~4k
  characters by removing duplicate sections, a hardcoded local path, and
  IDE-specific tool names.

- [kc] kettle-jem/template: updated 8 project files since the last release:
  - code and tests (1)
  - documentation (3)
  - other (4)

### Removed

- kettle-jem-template-20261203-005 - Removed retired Tidelift funding links
  and badges; `SECURITY.md` now directs vulnerability reports to GitHub Private
  Vulnerability Reporting.

## [1.3.58] - 2026-12-03

- TAG: [v1.3.58][1.3.58t]
- COVERAGE: 94.36% -- 9836/10424 lines in 53 files
- BRANCH COVERAGE: 79.54% -- 4147/5214 branches in 53 files
- 40.55% documented

### Added

- Monorepo template runs now honor repository-root outputs that a member declares in `<member>/.kettle/root_outputs.yml` (`paths:` written, `removed:` deleted), in addition to the configured `template.root_outputs`, so root files a member generates (for example kettle-jem workflow wrappers) are committed or materialized without a hand-kept list. Paths are validated like `template.root_outputs` entries and unmatched ones are ignored

- template: retry transient Bundler races (git-gem gemspec written in place, "isn't a Gem::Specification (NilClass instead)", "undefined method 'content_address' for nil") in family-level Bundler-using phases (prepare_lockfiles, normalize_lockfiles, template) with bounded exponential backoff (46s, 6 attempts); genuine failures are never retried, and streamed results now keep a bounded 16 KiB stderr tail so failures are classifiable (fixes #107)

- release.scheduler: dependency (or KETTLE_FAMILY_RELEASE_SCHEDULER=dependency) for monorepo releases: waves stay as structure and priority, but a member starts as soon as every selected dependency in an earlier wave is released, instead of waiting for the whole preceding wave. Default stays waves

- One central release probe dispatcher per publishing run (KETTLE_RELEASE_PROBE_DISPATCH_DIR): member kettle-release children ask it whether a gem is visible on the mirror instead of each running its own polling loop; requires a kettle-dev that ships Kettle::Dev::ProbeDispatch, otherwise children poll locally

- Monorepo template runs that cover the whole family now also template the family root when its kettle-jem config uses `profile: monorepo-root`: after all member waves succeed, `kettle-jem apply .` runs at the root with the member profile/topology env cleared, and root files (excluding the members directory and the root `Gemfile.lock`) are committed as `🎨 Template <family> by kettle-family`. `--only` runs leave the root alone.

### Changed

- [kc] kettle-jem/prepare: updated 11 project files since the last release:
  - configuration (1)
  - dependencies (8)
  - other (2)

- [kc] kettle-jem/template: updated 13 project files since the last release:
  - code and tests (1)
  - dependencies (3)
  - documentation (1)
  - other (5)
  - workflows (3)

- release waves: members missing from release.waves now join the earliest configured wave that follows all of their selected dependencies (a new trailing wave is only created when none is late enough), instead of always forming a separate wave after every configured wave. Dependency-free unconfigured members join the first wave

### Fixed

- The family root is now handled discretely from the members. When a member shares the family's name (the `kettle-dev` member inside the `kettle-dev` family) the root is named `<name> (family root)` everywhere it runs or reports (bup progress rows, started/failed bookkeeping, check results, aggregate release results, pre-clean and clean-installed hosts), instead of merging into that member. Families without a collision keep the plain family name

- bup progress and summary no longer merge the family root into a member that shares the family's name (for example the `kettle-dev` member inside the `kettle-dev` family): the root now gets its own `<name> (family root)` row, is not counted as the member having started, and a root failure is reported as the family root rather than the member

- `clean-installed --execute` now re-resolves (release mode, `bundle update --conservative`) the family root `Gemfile.lock` pins of the gems it just uninstalled. Previously the root bundle that `bundle exec kettle-family` boots from still pinned them, so the tool failed to start with "Could not find kettle-dev-X in locally installed gems" until the lockfile was updated by hand

- bup's release-mode pre-clean now runs before the family-root `bundle update` (and polices the family root `Gemfile.lock` too). It previously ran after, so Bundler re-resolved with unreleased installed gems and `family_root_bundle_update_readiness` failed with "unexpected local-path lockfile"

- The monorepo `commit_template` step now changes into the family root inside its script when root outputs are part of the commit. Its repository-root-relative pathspecs matched nothing when `git` ran from the member directory, and the runner's `mise exec -C <member root>` wrapper overrides any `chdir:`, so the step reported success without committing member or root output (the member-only pathspec `.` was unaffected)

- The kettle-jem plugin hook accepts kettle-jem's full callback keyword set and its PluginContext object, instead of crashing templating with `unknown keywords` / `undefined method '[]' for PluginContext`.

- Templating re-locks member Gemfile.lock files that contain PATH remotes outside the family (e.g. local-template wiring of sibling kettle-dev gems) through the reset path before the template commit, so machine-local paths are never committed while in-family monorepo PATH remotes are kept

- Materializing a monorepo template worktree rebases lockfile PATH remotes that are relative to (or point into) the disposable worktree onto the primary checkout, so worker-written lockfiles match a lock taken in the primary checkout (seeding a worktree from primary keeps lockfiles byte-for-byte identical so seed verification passes)

- Monorepo `up`, `pull`, and `push` reports now count siblings sharing a deduplicated git repository root as covered by their group leader, instead of marking them `pending` (`no command result recorded`) and failing the summary with exit 1 after a successful sync.

- `bup_bootstrap_dependencies` and `template_bootstrap_dependencies` now run `bundle install` when a member has no `Gemfile.lock` yet (for example after `kettle-reset`), instead of failing with Bundler's `This Bundle hasn't been installed yet` from `bundle update nomono`.

- `bup` summaries now require a member to have actually run its `bup` phase before counting it as `succeeded`, so an early failure during `bup_bootstrap_dependencies` reports remaining members as `pending` instead of falsely listing them under `succeeded`.

## [1.3.57] - 2026-11-29

- TAG: [v1.3.57][1.3.57t]
- COVERAGE: 94.30% -- 9577/10156 lines in 51 files
- BRANCH COVERAGE: 79.39% -- 4033/5080 branches in 51 files
- 39.41% documented

### Added

- `release` now runs an "upstream sync" preflight phase (the existing `RebaseCheck`) first, so each checkout is rebased onto its upstream before the changelog/release-prep commit is created, instead of conflicting when `kettle-release` syncs the trunk afterward. Skipped for members outside a git work tree and for branch-stack releases (`release.target_branches` or member target branches).
- selection: support 1-based wave slicers in `--only` (for example `--only wave1`, `--only wave2`, `--only wave1,wave3`, `--only wave1,member`, and `--only wave2,pending`), resolving against configured `release.waves` or dependency-inferred waves (#102)

### Changed

- `reset` now commits the reset lockfiles once per git root (covering every successfully reset member) instead of making one commit per member in a monorepo.
- `push`, `pull`, and `up` now run git once per distinct git root instead of once per member, labelling the progress row with the number of members the repo covers. The pre-command rebase preflight likewise syncs once per git root, and git root lookups are shared and memoized in `Kettle::Family::GitRoots`.
- Moved canonical family config to `.kettle/family.yml` with one-time automatic migration (`Kettle::Family::Config.migrate!`) that moves/deletes legacy `.kettle-family.yml` and `.structuredmerge/kettle-family.yml` and extracts embedded legacy sponsor entries into `.kettle/sponsors.yml` (#99).
- Replaced Psych splicing of member `.structuredmerge/kettle-jem.yml` during sponsor sync with slug-based merging into member `.kettle/sponsors.yml` (#99).

### Fixed

- Fixed sponsor propagation into member repos to emit canonical `target_href` and `logo` fields in `.kettle/sponsors.yml` (#99).

## [1.3.56] - 2026-11-29

- TAG: [v1.3.56][1.3.56t]
- COVERAGE: 94.08% -- 9393/9984 lines in 50 files
- BRANCH COVERAGE: 79.21% -- 3973/5016 branches in 50 files
- 39.88% documented

### Fixed

- `release`: update shared-changelog monorepo member README KLOC badges from member-scoped root `coverage/coverage.json` after `family_changelog` and include updated member READMEs in the changelog commit

## [1.3.55] - 2026-11-28

- TAG: [v1.3.55][1.3.55t]
- COVERAGE: 94.26% -- 9378/9949 lines in 50 files
- BRANCH COVERAGE: 79.47% -- 3967/4992 branches in 50 files
- 39.94% documented

### Fixed

- remotes: report stale `.gemspec` URLs cleanly (without suggesting a backwards `git remote set-url`) when the git remote already matches the configured org or family majority and only the gemspec org disagrees (#96)

## [1.3.54] - 2026-11-28

- TAG: [v1.3.54][1.3.54t]
- COVERAGE: 94.23% -- 9362/9935 lines in 50 files
- BRANCH COVERAGE: 79.45% -- 3955/4978 branches in 50 files
- 39.94% documented

### Fixed

- remotes: load member gemspecs via `Gem::Specification.load` and inspect only structured repository metadata (`source_code_uri`, `homepage`, `bug_tracker_uri`, `changelog_uri`, `homepage_uri`) instead of regex-matching raw gemspec text (which falsely matched comments and unrelated URLs like `simplecov-ruby` and `ruby-oauth`), and ignore the multi-pushurl aggregate `"all"` remote (#94)
- release: independently versioned monorepo members (`release.version_series.independent_members`, such as `kettle-jem`) now keep their own tracked GitHub Release at their own version tag instead of skipping step 18 and attaching their assets to the shared cohort's aggregate GitHub Release (#92)
- release: set `KETTLE_RELEASE_REQUIRE_GITHUB_RELEASE=true` (when not overridden) for publishing members that own their own GitHub Release so step-18 GitHub Release failures abort loudly instead of warning and exiting 0 (#92)
- template/add-changelog/release: route `K_CHANGELOG_PATH` and family-changelog/reset checks to the member's own `CHANGELOG.md` for `release.version_series.independent_members` (and member-local changelogs) inside shared-changelog monorepos (#92)
- reconcile-releases: attach existing local `.gem` and `.sha256`/`.sha512` checksum files via `--asset` when backfilling a missing GitHub Release (#92)

## [1.3.53] - 2026-11-28

- TAG: [v1.3.53][1.3.53t]
- COVERAGE: 94.22% -- 9326/9898 lines in 50 files
- BRANCH COVERAGE: 79.42% -- 3936/4956 branches in 50 files
- 40.19% documented

### Added

- `RemoteCheck`, `fix-remotes`, and `state` remote-drift reporting: inspect hosted git remotes across family members offline (comparing against explicit `remotes.expected_org`/`family.org`, gemspec homepage/source org, and family majority org while respecting `remotes.allowed_orgs`), surface mismatches in `state` (`git_remote_org`, `git_remote_issues`, conditional `remote` column, and `remote warnings:` with exact fix hints), probe flagged GitHub remotes on `fix-remotes` and `release`/`template`/`sync`/`push` preflight to auto-fix verified permanent redirects (`301`/`308`) under `--execute` while aborting on HTTP `404` or explicit org-policy violations (fixes #90)

- managed family mise tasks: wire a `fix-remotes` task (`bundle exec kettle-family fix-remotes --execute`) into the generated `mise-family.tasks.toml` for every family root, so redirected git remotes can be fixed fleet-wide via `mise run fix-remotes`

### Changed

- [kc] kettle-jem/prepare: updated 8 project files since the last release:
  - dependencies (8)

- [kc] kettle-jem/template: updated 2 project files since the last release:
  - code and tests (1)
  - other (1)

### Fixed

- release resume hints: preserve `--start-step N` (such as `--start-step 10` on CI monitoring timeouts/failures) in both per-result and final summary `resume:` commands by extracting the resume step from failed `ci_monitor` (`restart_hint`/`reason`), `summary` (`error_message`), and blocking `diagnostic` events as well as plain-text `kettle-release` restart output, while ignoring non-failed events and `summary["start_step"]` (fixes #88)

## [1.3.52] - 2026-11-27

- TAG: [v1.3.52][1.3.52t]
- COVERAGE: 94.38% -- 8960/9494 lines in 49 files
- BRANCH COVERAGE: 79.76% -- 3791/4753 branches in 49 files
- 41.52% documented

### Added

- `state` (`release-state`): report single-char git working-tree dirty state (`-` clean, `+` staged, `?` untracked, `*` unstaged, `!` conflict) in the `^ / v / ~` column, a conditional `wt` column (`-`, `N`, `@`, `@+N`) when linked git worktrees are present, and structured `git_dirty`/`git_state`/`git_*_count`/`git_worktree`/`git_linked_worktrees` fields in `--json` output (fixes #86)

### Fixed

- progress pane secondary ticker: move remaining `N/M` counters (`attempt/attempts` for `release_lockfile`, `release_probe`, and `github_release`; `queued/total` for `secret_provider`) out of TTY status row text and into the dedicated `secondary:` ticker column while keeping counts in plain log lines (fixes #83)
- release secrets broker: stop `CommandRunner` from concurrently selecting on `$stdin` while `Secrets::TerminalPrompter` reads a fallback RubyGems MFA code (which left the main loop blocked in `$stdin.readpartial` after the prompter consumed the line, freezing terminal output until a second Enter). Disable child stdin forwarding under `kettle-release --yes` with an active broker, coordinate exclusive terminal stdin handoff for `--no-accept` runs, exit Open3 interactive loops once child stdout/stderr close, and require a prompt delimiter (`:`/`?`) in `otp_response_prompt?` so intro sentences and invalid-OTP errors never double-fire

## [1.3.51] - 2026-11-26

- TAG: [v1.3.51][1.3.51t]
- COVERAGE: 94.25% -- 8742/9275 lines in 49 files
- BRANCH COVERAGE: 79.39% -- 3670/4623 branches in 49 files
- 41.69% documented

### Fixed

- release `family_changelog`: commit the updated root `CHANGELOG.md` and any files regenerated by `kettle-changelog` (such as YARD docs) immediately after `family_changelog` succeeds, before member publish worktrees and shared tags run, so releases never leave dirty files behind

## [1.3.50] - 2026-11-26

- TAG: [v1.3.50][1.3.50t]
- COVERAGE: 94.24% -- 8722/9255 lines in 49 files
- BRANCH COVERAGE: 79.44% -- 3660/4607 branches in 49 files
- 41.69% documented

### Fixed

- manual RubyGems MFA prompt: a typed code is validated (exactly six digits; spaces ignored). The same code pasted more than once (for example 12 characters from a keyboard whose first Enter only woke it) is reduced to its first six digits; anything else is rejected and the prompt asks again, without ever echoing the code, instead of being sent to RubyGems and failing the release

## [1.3.49] - 2026-11-25

- TAG: [v1.3.49][1.3.49t]
- COVERAGE: 94.22% -- 8704/9238 lines in 49 files
- BRANCH COVERAGE: 79.28% -- 3643/4595 branches in 49 files
- 41.76% documented

### Changed

- release report: a failed streamed step is summarized by its root-cause Ruby error header (class and message) instead of the last output line that mentions "error", which was often a backtrace frame such as bundler/friendly_errors.rb; backtrace frames are never chosen, and known failure signatures (Bundler/RubyGems mismatch, frozen path-gem lockfile, unauthorized gem push, 1Password authorization) now attach a recommended fix

### Fixed

- release: the aggregate GitHub release no longer fails with "all selected members must have the same version" when only independently versioned members (for example kettle-jem) are released; the shared-version release is taken from the family's shared cohort and the member's artifacts attach to it

- release: an independently versioned member (release.version_series.independent_members) no longer has its own changelog skipped when it rides the shared cohort; --skip-changelog now applies only to the cohort members the family changelog covers

## [1.3.48] - 2026-11-23

- TAG: [v1.3.48][1.3.48t]
- COVERAGE: 94.21% -- 8688/9222 lines in 49 files
- BRANCH COVERAGE: 79.26% -- 3639/4591 branches in 49 files
- 41.76% documented

### Fixed

- release resume hints no longer point a family changelog failure at its anchor member (often already released); the unfinished members are the resume set

## [1.3.47] - 2026-11-23

- TAG: [v1.3.47][1.3.47t]
- COVERAGE: 94.21% -- 8686/9220 lines in 49 files
- BRANCH COVERAGE: 79.25% -- 3637/4589 branches in 49 files
- 41.76% documented

### Changed

- release secrets broker: an empty Enter at the manual MFA/passphrase prompt now asks the vault again (up to 3 attempts) instead of failing every queued member; the prompt states exactly what to paste, and repeats a reminder every minute while waiting

## [1.3.46] - 2026-11-20

- TAG: [v1.3.46][1.3.46t]
- COVERAGE: 94.09% -- 8653/9197 lines in 49 files
- BRANCH COVERAGE: 79.20% -- 3628/4581 branches in 49 files
- 41.57% documented

### Added

- BundlerVersionCheck preflight: executing template and bup runs now stop before touching any member unless the family runs the latest stable Bundler — the installed stable and every member lockfile BUNDLED WITH must match the registrys newest non-held stable — and the failure names kettle-family update-bundler --execute as the remedy. The read-only check command reports the same drift. Plan (non-execute) runs and the remedy commands (bupb, update-bundler) are exempt, and the check fails open when the registry cannot be consulted

- BranchCheckoutCheck preflight: executing template, bup, and bump runs now stop before touching any member whose checkout is on an unexpected branch — expected means the default branch, a configured release/stack lane (member_target_branches, member-local release.target_branches, branch_lanes), or a new repeatable --branch MEMBER:BRANCH override. Under local sibling wiring (family *_DEV toggle or K_JEM_TEMPLATING) the check also fails when a member gemspec requirement cannot be satisfied by the sibling checkout version on its current branch (e.g. a member requiring oauth2 ~> 2.0 while oauth2 sits on 1-4-stable at 1.4.12). The read-only check command reports the same drift. Plan (non-execute) runs and release (which checks out its own lanes) are exempt

- Add per-member rebase preflight (Kettle::Family::RebaseCheck) gating bump, bup, template, and gha-sha-pins: each member checkout is synced to its upstream before the command touches it; a member that fails to sync is excluded while the rest continue, and the check emits live member_start/command_step/member_complete events on the family event tape. Member commands are spawned with KETTLE_REBASE_NESTED so nested kettle tools skip re-syncing

- BundlerVersionCheck preflight now also gates on the installed RubyGems version: when gem -v lags the registry's latest stable rubygems-update, gated commands stop with a diagnostic naming the vendored-uri clash (Gem::URI double-initialization warnings from the mismatched Bundler/RubyGems pair) and the gem update --system remedy. Skipped when the bundled kettle-dev predates the pair lookups or the registry is unreachable

### Changed

- [kc] kettle-jem/prepare: updated 17 project files:
  - dependencies (17)
- [kc] kettle-jem/template: updated 12 project files:
  - code and tests (2)
  - dependencies (6)
  - other (2)
  - workflows (2)

### Fixed

- Family templating seeds corporate sponsors into member kettle-jem configuration, so standalone README generation retains them while preserving member-specific sponsors. (#74)
- Cold-start templating of a freshly scaffolded member no longer fails with `cannot load such file -- parslet`; standalone `kettle-jem prepare` now uses the family-root bundle instead of the member's bare `Gemfile`.

- [kc] lazy-bundler-require: Stop requiring Bundler at load time (BundlerVersionCheck, workflow lockfile parsing): loading Bundler activates the machine's default Bundler, whose vendored uri clashes with RubyGems' own vendored copy when the pair is mismatched, flooding stderr with Gem::URI double-initialization warnings on every CLI invocation

## [1.3.45] - 2026-11-16

- TAG: [v1.3.45][1.3.45t]
- COVERAGE: 93.98% -- 8327/8860 lines in 46 files
- BRANCH COVERAGE: 78.61% -- 3461/4403 branches in 46 files
- 40.74% documented

### Fixed

- `mise run pins` now reports updated GitHub Actions and versions per family member without dumping discovery and review data.

## [1.3.44] - 2026-11-16

- TAG: [v1.3.44][1.3.44t]
- COVERAGE: 94.06% -- 8308/8833 lines in 46 files
- BRANCH COVERAGE: 78.75% -- 3453/4385 branches in 46 files
- 40.74% documented

### Fixed

- Family templating now self-heals a boot-time Bundler::GemNotFound in prepare_template_dependencies. kettle-jem prepare boots with RUBYOPT=-rbundler/setup, so a member lockfile pinning gems absent from the family runner's gemset crashed at process boot before prepare's own repair install could run, and lockfile recovery only re-locks (never installs), so the retry failed identically. The workflow now detects the materialize message, runs a RUBYOPT-stripped bundle install against the member bundle (new prepare_template_dependencies_install phase), and retries preparation once (#70)

## [1.3.43] - 2026-11-15

- TAG: [v1.3.43][1.3.43t]
- COVERAGE: 94.05% -- 8279/8803 lines in 46 files
- BRANCH COVERAGE: 78.71% -- 3439/4369 branches in 46 files
- 40.81% documented

### Changed

- `pull` and `up` temporarily stash member worktree changes before syncing and restore them afterward. `up` pushes the rebased commits before restoring the stash. If restoring a stash containing only `Gemfile.lock` fails, the pulled lockfile is left clean, the stash is retained for recovery, and the family run continues with a warning. (#67)

### Fixed

- A release tooling bundle check repaired by `bundle install` no longer causes a false failure summary or an unnecessary release resume command. (#65, #66)
- Correct the README command reference, release-state selectors, release profiles, and template dirty-file rules; document `pull` and `up` stash recovery.

## [1.3.42] - 2026-11-15

- TAG: [v1.3.42][1.3.42t]
- COVERAGE: 94.22% -- 8235/8740 lines in 46 files
- BRANCH COVERAGE: 79.06% -- 3416/4321 branches in 46 files
- 40.81% documented

### Added

- Parallel release waves update the Ruby advisory database once, serially, before fan-out (`bundle audit update`; failure is a warning) and pass `KETTLE_DEV_SKIP_AUDIT_UPDATE=true` to member releases, avoiding "cannot lock ref" races in the shared `ruby-advisory-db`. Disable with `release.advisory_db_update: false` or `KETTLE_FAMILY_SKIP_AUDIT_UPDATE=true`. (#38)

### Changed

- [kc] kettle-jem/prepare: updated 9 project files:
  - dependencies (9)

- [kc] kettle-jem/template: updated 6 project files:
  - code and tests (1)
  - dependencies (2)
  - documentation (1)
  - other (1)
  - workflows (1)

### Fixed

- Parallel release waves no longer start unless every Bundler version a member may use is installed and complete (`exe/bundle`, `lib/bundler.rb`, `lib/bundler/setup.rb` present). The prewarm now scans nested lockfiles (e.g. `gemfiles/**`), surfaces `gem install` failures instead of swallowing them, pre-installs the registry-latest stable Bundler that a member's release would otherwise install mid-wave, and aborts before fan-out, preventing `LoadError` under `bundler-X/lib/bundler` when members install Bundler into the shared gem dir concurrently. (#38)

## [1.3.41] - 2026-11-10

- TAG: [v1.3.41][1.3.41t]
- COVERAGE: 93.68% -- 7991/8530 lines in 45 files
- BRANCH COVERAGE: 77.96% -- 3222/4133 branches in 45 files
- 40.73% documented

### Added

- Pluggable release secrets adapters: `Secrets::Registry` selects a provider by name and third parties can register their own. Built-in adapters share one `CliAdapter` engine: `1password` (`op`), `bitwarden` (aliases `bw`, `vaultwarden`), `rbw`, and a generic `command` adapter that runs one configured command per secret without a shell. An adapter that cannot supply a secret (unsupported operation, or access not approved such as a locked vault) falls back to asking at the terminal without echo. (#35, #36)

### Changed

- The release secrets broker no longer depends on 1Password wording: adapters raise `Secrets::AuthorizationError` when access is not approved. After such a failure, requests already queued fail at once with one clear message instead of each raising its own prompt (previously one member failed per minute). The signing passphrase is read once; the RubyGems OTP is always fetched fresh. (#35, #36)
- When several release members fail at the same resume step, the report prints one merged `--only a,b,c [--start-step N]` command instead of one line per member. (#32, #34)

### Fixed

- Parallel release waves no longer race to install Bundler into the shared gem dir: each Bundler version named by members' `BUNDLED WITH`, plus the newest stable, is installed once, serially, before the fan-out. (#33, #34)

## [1.3.40] - 2026-11-09

- TAG: [v1.3.40][1.3.40t]
- COVERAGE: 93.22% -- 7802/8369 lines in 45 files
- BRANCH COVERAGE: 77.61% -- 3148/4056 branches in 45 files
- 39.49% documented

### Added

- Family bump lock: bump --execute holds an flock on <family-root>/tmp/kettle-family/bump.lock for the whole write-and-commit section; a concurrent bump fails closed naming the holder. flock releases on process death, so no stale lockfile cleanup is needed. (#28)

### Fixed

- bump --execute now refuses to bump a mid-prep member whose version already leads its latest release (double-bump guard; latest release from release state, falling back to the member changelog's latest released section when the explicit --only path carries no state). Pass --force to bump a mid-prep member deliberately. Shared-changelog cohorts are unchanged. (#28)

## [1.3.39] - 2026-11-08

- TAG: [v1.3.39][1.3.39t]
- COVERAGE: 93.21% -- 7755/8320 lines in 45 files
- BRANCH COVERAGE: 77.55% -- 3122/4026 branches in 45 files
- 39.49% documented

### Changed

- Executed bundle updates now show planning and per-member phase progress as they run, summarize completed, failed, unfinished, and unstarted members on failure or interruption, and omit routine successful command output from the text report. Discovery also avoids evaluating the same configured and discovered gemspec twice.

- Generated [pins] mise task now prefixes env KETTLE_GHA_PINS_OFFLINE_FALLBACK=true so member pins runs fetch live from the GitHub API on a persistent-cache miss (newly introduced actions no longer fail the family pins run with 'offline cache miss'). Env switch, not a CLI flag, so members resolving an older kettle-gha-pins ignore it.

### Fixed

- Release state now uses the checked-out branch's release line, Git counts, and exact GitHub release when a member is on a configured stack branch, while retaining the separate branch report.

## [1.3.38] - 2026-11-07

- TAG: [v1.3.38][1.3.38t]
- COVERAGE: 93.15% -- 7697/8263 lines in 45 files
- BRANCH COVERAGE: 77.57% -- 3089/3982 branches in 45 files
- 39.53% documented

### Added

- [kc] template-root-outputs: Monorepo template runs can now update explicitly configured repository-root output paths through the template.root_outputs setting, alongside the nested member being templated. Those outputs are isolated, validated, synchronized, and committed with the template changes.

### Changed

- [kc] kettle-jem/prepare: updated 13 project files:
  - configuration (2)
  - dependencies (11)

- [kc] kettle-jem/template: updated 7 project files:
  - code and tests (2)
  - dependencies (3)
  - documentation (1)
  - other (1)

## [1.3.37] - 2026-10-30

- TAG: [v1.3.37][1.3.37t]
- COVERAGE: 93.13% -- 7665/8230 lines in 45 files
- BRANCH COVERAGE: 77.52% -- 3076/3968 branches in 45 files
- 39.41% documented

### Added

- Release preflight now blocks on bootstrap dependency drift: a new `bootstrap dependency drift` phase compares each selected member's committed Gemfile.lock against the newest published version satisfying the member's declared floor for bootstrap-managed gems (`release.drift_check.gems`, default `[nomono]`), failing with a `bundle update <gem>` / family template sweep remediation hint; registry lookup failures skip non-fatally instead of blocking.

- New family config release.version_series.independent_members: members that keep their own monotonic version series in a shared-version family. They are skipped by lockstep shared-version raises and exempt from the aggregate GitHub Release same-version invariant, while their built artifacts still attach to the aggregate release.

### Fixed

- kettle-family bump now raises shared-changelog members to the family's next shared version when their release is pending, including a misaligned cohort that previously only aligned to the current maximum and reported ok, leaving the unreleased-entries bump gate uncleared with no documented command able to clear it (#17).

- Independently versioned members (release.version_series.independent_members) can no longer be captured by the lockstep shared-version raise: they bump on their own series, are never force-marked pending by the shared cohort, their higher own-series version no longer drags the cohort line, and the aggregate GitHub Release no longer fails its same-version check on them (#18).

### Security

- Generated resume commands no longer embed secret env values: secret-shaped keys (at minimum `KETTLE_RELEASE_GEM_SIGNING_PASSPHRASE`) are redacted to the shell-safe placeholder `<redacted-reauthorize>`; re-authorize the secret through the release secrets provider (1Password or the `KETTLE_RELEASE_SECRETS_BROKER` cache), or paste the real value over the placeholder, before resuming.

## [1.3.36] - 2026-10-28

- TAG: [v1.3.36][1.3.36t]
- COVERAGE: 93.12% -- 7601/8163 lines in 45 files
- BRANCH COVERAGE: 77.34% -- 3041/3932 branches in 45 files
- 38.89% documented

### Changed

- [kc] template-family-resume-hints: Template failures now produce one combined retry hint for failed and pending members, preserving member@branch selectors for branch-stack templates.

- [kc] kettle-jem/prepare: updated 7 project files:
  - configuration (1)
  - dependencies (6)

- [kc] kettle-jem/template: updated 5 project files:
  - code and tests (1)
  - documentation (1)
  - other (2)
  - workflows (1)

## [1.3.35] - 2026-10-26

- TAG: [v1.3.35][1.3.35t]
- COVERAGE: 93.07% -- 7558/8121 lines in 45 files
- BRANCH COVERAGE: 77.45% -- 3016/3894 branches in 45 files
- 38.89% documented

### Changed

- [kc] kettle-jem/prepare: updated 9 project files:
  - dependencies (9)

- [kc] kettle-jem/template: updated 4 project files:
  - dependencies (2)
  - other (1)
  - workflows (1)

### Fixed

- [kc] duplicate-family-member-diagnostics: Duplicate gem names found in different directories now report both roots and gemspecs, with guidance for excluding scratch checkouts or disabling discovery when `members.roots` is complete.

## [1.3.34] - 2026-10-25

- TAG: [v1.3.34][1.3.34t]
- COVERAGE: 93.08% -- 7556/8118 lines in 45 files
- BRANCH COVERAGE: 77.48% -- 3017/3894 branches in 45 files
- 38.89% documented

### Changed

- [kc] shared-dependency-floor-engine: Family workflows now emit and tape NDJSON through kettle-ndjson; the family runtime and local bundle declare kettle-ndjson directly. Dependency-floor updates use kettle-deps-floor with explicit sibling release targets and no registry lookups. Nomono bootstrap raises Gemfile and local activation-array floors.

- [kc] shared-ndjson-event-integration: Use kettle-ndjson for family command summaries and per-member event tape serialization; family child-event names and payloads remain compatible with downstream progress/report handling. Declare kettle-ndjson as a direct runtime and local development dependency.

- [kc] kettle-jem/prepare: updated 19 project files:
  - dependencies (19)

- [kc] kettle-jem/template: updated 3 project files:
  - code and tests (1)
  - documentation (1)
  - other (1)

## [1.3.33] - 2026-10-24

- TAG: [v1.3.33][1.3.33t]
- COVERAGE: 93.11% -- 7579/8140 lines in 45 files
- BRANCH COVERAGE: 77.55% -- 3036/3915 branches in 45 files
- 38.81% documented

### Changed

- [kc] local-template-bundles-and-family-sponsors: kettle-family: managed tasks generate local-template for current member bundles and unreleased-template for stale destinations using the family-root Gemfile; family sponsor configuration preserves target_href/image_src, sponsorship windows, and umbrella members when passed to kettle-jem.

- [kc] kettle-jem/prepare: updated 9 project files:
  - dependencies (9)

- [kc] kettle-jem/template: updated 13 project files:
  - code and tests (2)
  - dependencies (7)
  - documentation (1)
  - other (1)
  - workflows (2)

## [1.3.32] - 2026-10-23

- TAG: [v1.3.32][1.3.32t]
- COVERAGE: 93.10% -- 7548/8107 lines in 45 files
- BRANCH COVERAGE: 77.70% -- 3034/3905 branches in 45 files
- 38.69% documented

### Fixed

- MiseTasks.materialize_managed_suite no longer silently deletes root mise.toml task definitions that duplicate the managed suite. Root redefinitions shadow the managed file under mise precedence and may be deliberate local overrides; they are now REPORTED (template workflow, kettle-jem plugin, and mise-tasks CLI all warn with the same message and remediation hint) and removal stays opt-in via kettle-family mise-tasks --clean. Previously the CLI's documented warn-by-default path was dead code: materialize cleaned before the warning check ran, so redefinitions vanished without notice on every template run.

## [1.3.31] - 2026-10-23

- TAG: [v1.3.31][1.3.31t]
- COVERAGE: 93.06% -- 7540/8102 lines in 45 files
- BRANCH COVERAGE: 77.65% -- 3029/3901 branches in 45 files
- 38.57% documented

### Added

- release.preflight_commands family config: a list of {name, command} maintenance hooks run at the family root, in declaration order, as the FIRST release preflight phase — so template dependency floors, workflow pins, and similar generated-state maintenance land before version/state validation instead of failing the wave mid-publish. Commands may be strings or argv arrays; a failing command blocks the release; dry-run plans without executing. kettle-family ships only the mechanism — each family declares its own maintenance in its own .kettle-family.yml.

## [1.3.30] - 2026-10-22

- TAG: [v1.3.30][1.3.30t]
- COVERAGE: 93.05% -- 7526/8088 lines in 45 files
- BRANCH COVERAGE: 77.62% -- 3020/3891 branches in 45 files
- 38.45% documented

### Fixed

- Family templating and mise-tasks now refresh the generated family task suite and migrate standard task definitions out of mise.toml, preserving custom tasks and family release settings. Generated lint/template commands execute their workflows, and dependency-task env wrappers use valid shell syntax.

- Family templating no longer crashes with Errno::ENOENT when the mise executable is unavailable to the spawned command environment: CommandRunner resolves mise to an absolute PATH-derived path for the `mise exec -C` wrapper prefix and the post-template family root trust step (spawned envs strip the orchestrator's Ruby/gem bin dirs from PATH), runs commands UNWRAPPED when mise cannot be resolved at all (no member runtime exists to activate), and skips the trust step when mise is absent (it only enables subsequent nested mise runs).
+ Mise is now optional everywhere the template flow can reach: the new `Kettle::Family::MiseAdapter` seam resolves the binary at runtime, wraps member commands in `mise exec` when available, and passes them through UNWRAPPED (with `env(1)` injection preserved) when absent — no ENOENT on mise-less CI. The post-template family root trust step and worktree bootstraps skip when unresolvable. The adapter is injectable via `mise_adapter:` kwarg on `CommandRunner` and `Workflow`, with a module-level `Kettle::Family.mise_adapter` default for deep CLI construction. All eight `CommandRunner.new` sites, the family-root trust phase, `worktree_mise_trust_results`, and `CLI.mise_trust_results` delegate to it. Specs default to the nil flavor (hermetic, identical locally and in CI); examples asserting wrapped argv shapes opt into an available adapter locally.

## [1.3.29] - 2026-10-21

- TAG: [v1.3.29][1.3.29t]
- COVERAGE: 93.07% -- 7464/8020 lines in 44 files
- BRANCH COVERAGE: 77.56% -- 2996/3863 branches in 44 files
- 37.45% documented

### Fixed

- Release: the closing full-cohort aggregate GitHub Release now runs on execute runs, not only dry-runs. Per-member finalization appends only cover members published in the current run, so a resumed wave (--only on the unpublished remainder) previously never contributed artifacts published by earlier interrupted waves to the shared release. kettle-gh-release skips existing assets, so the full-cohort pass stays cheap on complete waves

## [1.3.28] - 2026-10-21

- TAG: [v1.3.28][1.3.28t]
- COVERAGE: 93.04% -- 7461/8019 lines in 44 files
- BRANCH COVERAGE: 77.50% -- 2994/3863 branches in 44 files
- 37.45% documented

### Fixed

- Order the release progress pane by wave plan (execution order), then queueing order within each wave, instead of raw member order

## [1.3.27] - 2026-10-20

- TAG: [v1.3.27][1.3.27t]
- COVERAGE: 93.04% -- 7460/8018 lines in 44 files
- BRANCH COVERAGE: 77.50% -- 2994/3863 branches in 44 files
- 37.45% documented

### Fixed

- Preserve branch identity in template reports and exact-branch resume hints, and support MEMBER@BRANCH selection and resume targets.

- Retry template preparation once when Bundler reports a cached gemspec evaluating to nil.

## [1.3.26] - 2026-10-20

- TAG: [v1.3.26][1.3.26t]
- COVERAGE: 93.00% -- 7399/7956 lines in 44 files
- BRANCH COVERAGE: 77.40% -- 2962/3827 branches in 44 files
- 37.68% documented

### Fixed

- Register template progress starts atomically with queue dispatch, and render progress rows in dependency-queue order.

## [1.3.25] - 2026-10-20

- TAG: [v1.3.25][1.3.25t]
- COVERAGE: 93.02% -- 7381/7935 lines in 44 files
- BRANCH COVERAGE: 77.32% -- 2953/3819 branches in 44 files
- 37.68% documented

### Fixed

- [kc] bup-nomono-bootstrap: Reconcile stale nomono floors and lockfiles before member bup; commit each bootstrap

## [1.3.24] - 2026-10-19

- TAG: [v1.3.24][1.3.24t]
- COVERAGE: 93.01% -- 7372/7926 lines in 44 files
- BRANCH COVERAGE: 77.25% -- 2947/3815 branches in 44 files
- 37.55% documented

### Fixed

- [kc] bup-nomono-bootstrap: Add a bup bootstrap phase that bumps stale nomono floors and reconciles member lockfiles with a pinned nomono update before member bundle update --all, so family-root floor raises no longer deadlock on older activated nomono releases. Dry-run bup plans the reconciliation without editing files.

## [1.3.23] - 2026-10-19

- TAG: [v1.3.23][1.3.23t]
- COVERAGE: 93.00% -- 7352/7905 lines in 44 files
- BRANCH COVERAGE: 77.31% -- 2937/3799 branches in 44 files
- 37.55% documented

### Fixed

- Template dependency preparation records its changelog entries where the family config says changelogs go (K_CHANGELOG_PATH resolved from changelog mode/path), so a shared-changelog family no longer gets transferred template entries written into a member-local CHANGELOG.md — which split a lock-step member into its own release lane.

## [1.3.22] - 2026-10-19

- TAG: [v1.3.22][1.3.22t]
- COVERAGE: 93.00% -- 7348/7901 lines in 44 files
- BRANCH COVERAGE: 77.29% -- 2930/3791 branches in 44 files
- 37.55% documented

### Fixed

- Family releases execute kettle-release from the family root bundle (BUNDLE_GEMFILE points member children at the family root Gemfile), so a stale member worktree lock can never resolve an ancient kettle-release whose fixes silently never load (observed: a member lock pinning kettle-dev 3.1.16 / kettle-family 1.3.11 skipped 3.1.17's task-lockfile materialization and the build failed on kettle-family 1.3.13).

## [1.3.21] - 2026-10-18

- TAG: [v1.3.21][1.3.21t]
- COVERAGE: 92.98% -- 7347/7902 lines in 44 files
- BRANCH COVERAGE: 77.22% -- 2929/3793 branches in 44 files
- 37.55% documented

### Added

- Managed family mise task suite generated from family config facts via a kettle-jem plugin: comprehensive delegations (test, lint, state, release-state, template, bump, changelog) plus bup/bupb/update-bundler with env wiring derived from family.local_path_env, release.disable_local_path_env, and family.members_root, replacing per-family hand-copied task definitions (and the buggy shell-spawned bundler pinning).

- mise-tasks registers the kettle-family plugin in the destination kettle-jem config (psych-merge, destination-wins sequence append), so templating runs load it and materialize the managed task suite with no hand-edited configs.

## [1.3.18] - 2026-10-18

- TAG: [v1.3.18][1.3.18t]
- COVERAGE: 93.01% -- 7275/7822 lines in 44 files
- BRANCH COVERAGE: 77.31% -- 2909/3763 branches in 44 files
- 37.01% documented

### Fixed

- Lockstep bump catches up siblings left behind the cohort line: a version-locked member whose checkout version sits behind the aggregate's version line is bump-pending on its own, independent of whether a sibling is actively bump-pending (the case after a cohort bump skips a brand-new member). The shared-changelog path (changelog mode: root) now applies lockstep normalization, and blank latest_released no longer parses as version 0 (Gem::Version.new("") => 0), which had made never-released members look mid-prep.

## [1.3.17] - 2026-10-18

- TAG: [v1.3.17][1.3.17t]
- COVERAGE: 93.01% -- 7264/7810 lines in 44 files
- BRANCH COVERAGE: 77.32% -- 2905/3757 branches in 44 files
- 37.01% documented

### Fixed

- Version-locked siblings bump in lockstep: when any member of an aggregate release (members not listed in release.aggregate_validation.exclude_members) needs a version bump, every member of that aggregate is marked bump-pending — including members without unreleased changelog entries of their own and brand-new members that have never been released. Independently releasable members (e.g. kettle-jem in structuredmerge-ruby) keep per-member bump semantics, and members already mid-prep (checkout version past their last release) are never double-bumped.

## [1.3.16] - 2026-10-18

- TAG: [v1.3.16][1.3.16t]
- COVERAGE: 93.00% -- 7251/7797 lines in 44 files
- BRANCH COVERAGE: 77.28% -- 2894/3745 branches in 44 files
- 37.01% documented

### Added

- branch_dependencies config (dep_member -> branch -> dependent_member): branch-stack facts for sibling-repo families live in family config, never inferred from member names. Workflow checks out the mapped dependency branch before member phases and exports KETTLE_JEM_LOCAL_GEM_EXCLUSIONS during templating so _local.gemfile wiring skips dependencies whose checkout branch cannot satisfy the member requirement.

## [1.3.15] - 2026-10-18

- TAG: [v1.3.15][1.3.15t]
- COVERAGE: 93.39% -- 7228/7740 lines in 44 files
- BRANCH COVERAGE: 77.69% -- 2883/3711 branches in 44 files
- 36.88% documented

### Fixed

- Convert registered worktree owner PIDs to integers before checking process liveness on Ruby 4.

## [1.3.14] - 2026-10-17

- TAG: [v1.3.14][1.3.14t]
- COVERAGE: 93.36% -- 7226/7740 lines in 44 files
- BRANCH COVERAGE: 77.69% -- 2883/3711 branches in 44 files
- 36.88% documented

### Added

- [kc] mise-tasks-command: kettle-family mise-tasks command — ensures the destination root mise.toml includes the kettle-family managed TOML task file ([task_config].includes), creates the managed file from the shipped baseline, warns on task redefinitions (redefinition allowed, root wins), removes duplicates with opt-in --clean, and registers the managed file as template-managed (keep_destination) in the destination kettle-jem config via psych-merge; backed by Kettle::Family::MiseTasks, ast-crispr-toml, and psych-merge

### Changed

- Release progress pane renders member lines in execution order with wave-number labels (e.g. 2.kettle-jem), and all report summary lists (succeeded/skipped/failed/pending) are now alphabetical regardless of parallel completion order

## [1.3.13] - 2026-10-17

- TAG: [v1.3.13][1.3.13t]
- COVERAGE: 93.44% -- 7099/7597 lines in 43 files
- BRANCH COVERAGE: 77.91% -- 2846/3653 branches in 43 files
- 35.42% documented

### Fixed

- Route aggregate GitHub Release NDJSON events into the TTY member row instead of printing raw step lines between pane redraws during family release (raw lines remain for --verbose/--debug and non-TTY output)

## [1.3.12] - 2026-10-16

- TAG: [v1.3.12][1.3.12t]
- COVERAGE: 93.44% -- 7099/7597 lines in 43 files
- BRANCH COVERAGE: 77.91% -- 2846/3653 branches in 43 files
- 35.42% documented

### Fixed

- Sync bundler-update command-shape specs with the pinned spawn: the nomono-bootstrap and lockfile-recovery specs now stub the installed stable bundler and assert the pinned argv (bundle _<stable>_ update [gems] --bundler=<stable>) that v1.3.11 shipped, un-red main

- Spec suite can no longer trigger real 1Password authorization prompts: a globally included with-mocked-release-secrets shared context stubs Secrets::Factory.build to the no-op base provider, with :real_release_secrets as the opt-out tag for provider-construction specs

- ReleasePreClean confirms a cache-missing installed version with a version-hinted registry re-fetch before uninstalling: the memoized TTL cache lags fast publishers (sorbet-runtime ships daily), and the stale read uninstalled a published, lockfile-pinned gem out from under the release tooling bundle; a fresh answer also updates the per-process memo

- ReleasePreClean pre-uninstall confirmation uses the registry confirm read when the installed kettle-dev offers it (feature-detected, hint-bust otherwise): a cached absence never alone justifies an uninstall

- Release flow probes the local tooling bundle after the pre-clean (bundle check, repaired via bundle install) so a pre-clean removal can no longer strand the bundle member children boot from; the committed lockfile, not the registry cache, is the authority on what the tooling bundle needs

- stub_stable_bundler_version now also stubs Gem::Specification.find_all_by_name("bundler"): the helper only stubbed loaded_specs, so stable_bundler_version fell through to the newest bundler installed on the runner and the bupb specs failed on CI images carrying a newer bundler (4.0.23) than local dev (4.0.22)

### Changed

- Bundler maintenance now delegates to Kettle::Dev::BundlerPinning (kettle-dev >= 3.1.15): stable_bundler_version, bupb_command, pinned_bundler_update_command, and update-bundler share the single implementation with kettle-release instead of a divergent copy

## [1.3.11] - 2026-10-15

- TAG: [v1.3.11][1.3.11t]
- COVERAGE: 93.43% -- 7082/7580 lines in 43 files
- BRANCH COVERAGE: 77.90% -- 2838/3643 branches in 43 files
- 35.42% documented

### Changed

- [kc] kettle-jem/prepare: updated 8 project files:
  - configuration (1)
  - dependencies (7)

- [kc] kettle-jem/template: updated 11 project files:
  - code and tests (1)
  - documentation (1)
  - other (1)
  - workflows (8)

### Fixed

- Pin every bundler-update spawn to the installed stable bundler: template_bootstrap_dependencies and the lockfile-reset bundler_recovery now go through pinned_bundler_update_command (bundle _<stable>_ update --bundler=<stable>), closing the recurring prerelease-Bundler infection vector

- Surface follow-up steps in streamed recommended-fix hints: merge an immediately-following Then/After/Next/Once continuation line into the reported fix so the console shows the full ordered remediation

## [1.3.10] - 2026-10-11

- TAG: [v1.3.10][1.3.10t]
- COVERAGE: 93.42% -- 7072/7570 lines in 43 files
- BRANCH COVERAGE: 77.96% -- 2837/3639 branches in 43 files
- 35.42% documented

### Fixed

- Family release now tapes every child and aggregate event

- the release command creates a ReleaseStateEventTape in execute mode and relays command_step, github_release, secret_provider and ci_monitor child events plus aggregate github_release events into it with the member attached; the tape preserves origin event type instead of rewriting it to release_state

## [1.3.9] - 2026-10-10

- TAG: [v1.3.9][1.3.9t]
- COVERAGE: 93.43% -- 7068/7565 lines in 43 files
- BRANCH COVERAGE: 77.95% -- 2832/3633 branches in 43 files
- 35.42% documented

### Added

- New `clean-blockers` command uninstalls locally installed gems, from any family, whose unreleased versions are pinned by members’ lockfiles. Unlike `clean-unreleased`, which can only remove a family sibling newer than its latest release, it removes cross-family offenders: a kettle-dev member blocked by unreleased StructuredMerge gems, or vice versa.

- Add clean-installed: the deterministic inverse of install. Uninstalls each selected member's current source version (plus configured install local_dependencies, which install also covers) when that version is unreleased, including cached .gem files. The other two cleanups cannot see this pollution class: clean-unreleased derives candidates from release state and can miss versions it judges released, and clean-blockers only sees lockfile pins, so an installed-but-unpinned gem (observed: commonmarker-merge 7.1.10) survives and then breaks gem activation with a dangling exact pin once the rest of its series is removed. Release state comes from the same ReleaseStateCheck clean-unreleased uses; members at a released source version are left alone. Also extracts MemberLoader from LocalInstall so install and clean-installed construct members identically.

- Add a release-mode pre-clean to bup, bupb, and update-bundler: before a registry-only re-resolution, installed gems whose versions no registry publishes are removed, including cross-family gems named in member lockfiles. Previously the release-mode update only detected such pins after the fact (PublishedVersionCheck) and its advice to re-run the update was circular, because bundler resolves against the local gem dir and >= floors always re-pin the installed unreleased version. Removal up front turns that opaque post-update failure into a resolved-before-it-mattered cleanup. Fails open when the registry is unreachable: a network blip never removes gems. Also adds the standalone clean-installed command, the deterministic inverse of install, which uninstalls each member's unreleased source version (plus install local_dependencies) including cached .gem files.

### Changed

- [kc] kettle-jem/prepare: updated 2 project files:
  - dependencies (2)

- [kc] kettle-jem/template: updated 3 project files:
  - code and tests (1)
  - documentation (1)
  - other (1)

### Fixed

- Add a structured CommandResult#diagnostics channel carrying complete, machine-readable findings. stdout is a human summary truncated to its last 20 lines, so a JSON consumer parsing it to decide what to act on silently acted on an incomplete set: a real cross-family release reported 28 unpublished lockfile pins and the JSON carried only 20, losing 8 gems. PublishedVersionCheck now emits each pin as gem, version, remote, member, and lockfile data alongside its message.

- clean-blockers (and clean-unreleased, sharing GemUninstallSupport): two uninstall bugs fixed. The batched gem uninstall now retries once with --ignore-dependencies when RubyGems aborts on a dependent outside the batch (Gem::DependencyRemovalException), re-batching only what survived the abort; the dependency refusal previously left a partial cleanup reported as failure. And the cleanup now removes the cached .gem files as well as the installed specifications -- gem uninstall leaves cache/<name>-<version>.gem behind, and the next bundle install was reinstalling the same unreleased versions from that cache without touching the network, so the cleanup did not hold.

- release: stop handing member kettle-release children the family-root dev bundle via BUNDLE_GEMFILE in release mode. That bundle resolves the family's own members, which are unreleased while any member is being released, so the child's kettle-release died booting (observed: "Could not find kettle-family-1.3.9 ... in locally installed gems" for every member). In release mode the child now resolves kettle-release from its own released dependency; local release tooling (KETTLE_DEV_DEV set) still pins the local kettle-dev bundle.

## [1.3.7] - 2026-10-09

- TAG: [v1.3.7][1.3.7t]
- COVERAGE: 93.30% -- 6778/7265 lines in 38 files
- BRANCH COVERAGE: 77.95% -- 2757/3537 branches in 38 files
- 34.47% documented

### Changed

- Reject --start-at for template and test instead of silently dropping members. Those commands dispatch in dependency waves and a concurrent queue, so the set of members that still need work is not a suffix of the configured order and no positional value can select it. The flag now exits 1 with a message pointing at the equivalent --only selection. release is deliberately left accepting --start-at: it uses MEMBER@BRANCH to select a branch lane via release_target_branches, and its own resume hints already use --only rather than --start-at. Sequentially dispatched commands (lint, bup, check, docs, install, sync, push, pull, bump) keep positional --start-at, which is correct because they abort at the first failure so pending genuinely is a suffix.

- [kc] kettle-jem/prepare: updated 5 project files:
  - dependencies (5)

- [kc] kettle-jem/template: updated 2 project files:
  - code and tests (1)
  - other (1)

### Fixed

- Fix clean-unreleased missing locally installed unreleased versions. Under `bundle exec`, every RubyGems enumeration API (find_all_by_name, stubs_for, Specification.all) reports only the versions the active bundle resolves, not everything installed in the gem home. An unreleased version that was built and installed but is not pinned by the lockfile was therefore invisible, so cleanup reported "no unreleased installed versions found" with outcome success while leaving the offender installed -- blind in exactly the state it exists to correct, since re-resolving the lockfile to released versions is what hides the offender. Installed versions are now read by scanning the specification directories under each Gem.path root, which sees every installed version regardless of bundle activation and still excludes PATH/git source checkouts. Verified against the kettle-dev family: the fix now surfaces 10 unreleased members (kettle-rb 0.1.16, kettle-test 2.0.24, token-resolver 2.0.13, and others) that the previous implementation reported as none, while correctly leaving the two released members (kettle-dev 3.1.8, kettle-family 1.3.6) alone.

- Fix clean-unreleased --execute reporting success when gem uninstall removes nothing. RubyGems exits 0 and prints "Gem 'name' is not installed" when the target is absent from GEM_HOME, so an exit-status check could not distinguish a completed cleanup from one that silently did nothing -- the same silent-success failure mode as the enumeration bug. The batch outcome is now verified by re-enumerating installed versions afterwards, and any survivor turns the result into a failure that names it. Investigated and deliberately not implemented: `gem uninstall -i <root>` is not a workaround for a gem home other than GEM_HOME, because it fails with the same "not installed in GEM_HOME" error even when the path equals GEM_HOME. That case already fails loudly with a non-zero exit rather than being reported as success.

- Fix the resume hint for template and test silently dropping members that never ran. Those commands do not dispatch positionally: template groups members into dependency waves derived from gemspec dependencies, test uses a concurrent work queue, and in both a failure only sets a stop flag that prevents threads from popping further work -- members already in flight finish while later waves never run. The pending set is therefore interleaved through the configured order rather than being a suffix of it, so the emitted positional `--start-at <failed member>` dropped every pending member ordered ahead of the failure. Measured on the kettle-dev family: nomono failed in template wave 1 and left kettle-dev, kettle-changelog, kettle-family and kettle-soup-cover pending at ordered positions 6, 8, 9 and 11 while kettle-drift at 7 and kettle-wash at 10 had succeeded, so `--start-at nomono` resumed only nomono and token-resolver and reported outcome success having never templated the other four. Resume hints for these commands are now set-based, mirroring release: one `--only` hint per failure plus a combined `--only` hint naming every member that never ran. Sequentially dispatched commands keep positional `--start-at`, which remains correct because they abort at the first failure. A failed family-root phase still restarts the whole command, since it aborts before member dispatch. Note that template and test ignore the configured `release.waves`, which only affect release ordering.

## [1.3.6] - 2026-10-07

- TAG: [v1.3.6][1.3.6t]
- COVERAGE: 93.25% -- 6743/7231 lines in 38 files
- BRANCH COVERAGE: 77.82% -- 2740/3521 branches in 38 files
- 34.02% documented

### Added

- [kc] published-version-check: `Kettle::Family::PublishedVersionCheck` detects lockfile pins that no registry serves — the signature of a locally built and installed gem leaking into a lockfile. Bundler resolves against the local gem dir, so an ordinary `bundle install` can pin such a version, and the entry it writes is a normal GEM-section line carrying a valid checksum taken from the installed spec, so nothing in the lockfile text distinguishes it and there is no offline marker either (installed specs look the same as fetched ones, and `Gem::Specification` has no `#remote`). Only asking the registry can tell. A pinned native gem is compared after splitting off its platform suffix, because a lockfile pins `nokogiri (1.19.4-x86_64-linux-gnu)` while the registry lists bare `1.19.4` once per platform; comparing the pinned string directly reported every native gem as unpublished, adding 10 false positives to one real lockfile. Prerelease versions are unaffected because they are dot-separated (`1.0.0.rc1`) and RubyGems version strings cannot contain a hyphen, so the first hyphen is always the version/platform boundary. Runs in `bup`/`bupb`/`update-bundler` before committing a lockfile update, and in release preflight, where a bad pin previously surfaced much later as an opaque bundler error during lockfile reset.

- [kc] published-version-memo: The published-version check fails open: when a registry cannot be consulted the version counts as unverifiable rather than unpublished, so a registry outage cannot turn every family member into a false failure. Registry answers are memoized per process keyed by gem, remote and version, so members sharing toolchain and sibling dependencies query the registry once for the whole run rather than once each. The memo is subordinate to the on-disk release marker that `kettle-release` writes after confirming a gem is available: a gem published during the current run is always re-queried rather than answered from a pre-publish memo entry, which would otherwise report the just-published version as unpublished and block a legitimate release.

- [kc] dependency-floor-published-version-gate: `kettle-family release` now gates the "Reconcile family dependencies" commit on the lockfile it is about to record. The preceding `bundle install` resolves against the local gem dir, so it can pin a locally built and installed version, and committing that produces a lockfile no isolated environment can resolve. The failure previously surfaced much later as an opaque bundler error during release lockfile reset ("Your bundle is locked to kettle-jem (7.1.29) ... but that version can no longer be found") rather than at the moment the bad pin was introduced; observed live, a release run's own reconcile commit flipped kettle-jem 7.1.28 to 7.1.29 in the tracked `Gemfile.lock` and then aborted at step 0. The existing floor diagnostics do not catch this, because they validate checksums only for released family members, while the pins that break resolution are typically toolchain dependencies that are not members at all and carry a valid checksum. Gems published during the same run are not blocked, since the check consults the on-disk release marker ahead of its process memo.

### Fixed

- [kc] clean-unreleased-batch: `kettle-family clean-unreleased` now removes every unreleased installed version across the family in a single `gem uninstall` invocation instead of one invocation per gem. This is not merely fewer processes: RubyGems' `uninstall_specific` builds a `Gem::DependencyList` from every requested gem and removes them via `strongly_connected_components.flatten.reverse`, a topological sort of the whole set that removes dependents before their dependencies. A per-gem invocation sees only one gem and cannot sort, so it raises `Gem::DependencyRemovalException` ("Uninstallation aborted due to dependent gem(s)") whenever another installed gem still depends on it. Because family members are interdependent and the release order is dependency order, per-gem removal failed on the foundations: observed live, removing tree_haver first failed while ast-merge still required it, and four repeated passes still left two gems installed. One batched invocation removed both. Versions are passed as `name:version` arguments since RubyGems rejects `--version` alongside multiple gems, and `--all` is deliberately omitted because with gem arguments it is redundant while with none it means `uninstall_all`, which would remove every gem in the gem home.

- [kc] clean-unreleased-source-checkouts: `kettle-family clean-unreleased` no longer reports source checkouts as unreleased installed gems. Under `bundle exec`, bundler adds PATH and git sources to the load path, so `Gem::Specification.find_all_by_name` also returns specs whose `full_gem_path` points at a working copy rather than a gem home — for example tree_haver 7.1.10 resolving to `gems/tree_haver`. Those are not installed gems and `gem uninstall` cannot remove them, so the command reported work that could never succeed; after uninstalling all 31 genuinely installed unreleased gems in the structuredmerge family, it still listed all 31. Candidates are now filtered to specs under `Gem.path`.

## [1.3.5] - 2026-10-05

- TAG: [v1.3.5][1.3.5t]
- COVERAGE: 93.16% -- 6636/7123 lines in 37 files
- BRANCH COVERAGE: 77.64% -- 2701/3479 branches in 37 files
- 33.64% documented

### Added

- `Kettle::Family::ReleaseStateCheck` accepts a `branches:` scope, and `Kettle::Family::Selection.branches_matching` reports which of a member branch stack currently satisfies a release-state token. Both are the seams for per-branch release and bump decisions.

### Changed

- A blocked release now reports phase `release_blocked` instead of `release_skip`, so a hard failure is never reported as a skipped member in the progress summary or report.

- [kc] kettle-jem/prepare: updated 12 project files:
  - dependencies (12)

- [kc] kettle-jem/template: updated 6 project files:
  - code and tests (1)
  - dependencies (1)
  - documentation (1)
  - other (2)
  - workflows (1)

### Fixed

- Already-released detection for branch-stack members is now scoped to the branch being released instead of the whole stack, so a clean published branch is no longer reported as having unreleased changes and blocked with a release_skip failure.

- A published version whose release tag is followed only by post-release maintenance commits (checksums, dependency-floor lockfile reconciliation) is now skipped as already released; only changes to the gemspec, version file, or changelog after the tag make the published version stale.

- Release-state status-token selection (`--only unreleased|prepared|pending|bump`) no longer collapses a branch-stack member to whichever branch happened to be evaluated last; a member is selected when any of its branches matches, and multiple tokens are still ANDed within a single branch.

- `kettle-family bump` now bumps each branch of a member branch stack independently: branches with no pending version bump are reported as skipped instead of being bumped, so an already-released branch is no longer given version bumps it never needed. An explicit `--only MEMBER` remains an unconditional request and is not filtered.

- Release-state worktrees orphaned by a killed run are reaped on the next run. Directories are named `worktree-PID-RANDOM`, so only those whose owning PID is no longer running are removed; live worktrees from concurrent runs are left alone.

## [1.3.4] - 2026-10-02

- TAG: [v1.3.4][1.3.4t]
- COVERAGE: 93.26% -- 6571/7046 lines in 37 files
- BRANCH COVERAGE: 77.70% -- 2666/3431 branches in 37 files
- 33.33% documented

### Added

- kettle-family installs the latest stable Bundler and updates family lockfiles with `update-bundler`.

### Fixed

- Lock each repository's worktree registry across process setup, parallel branch probes, and cleanup to prevent intermittent Git worktree failures.

- Family reports now include results from the update-bundler command.

## [1.3.3] - 2026-09-28

- TAG: [v1.3.3][1.3.3t]
- COVERAGE: 93.25% -- 6538/7011 lines in 37 files
- BRANCH COVERAGE: 77.76% -- 2660/3421 branches in 37 files
- 33.57% documented

### Fixed

- Compare filesystem paths by canonical identity throughout family workflows.

## [1.3.2] - 2026-09-28

- TAG: [v1.3.2][1.3.2t]
- COVERAGE: 93.25% -- 6537/7010 lines in 37 files
- BRANCH COVERAGE: 77.77% -- 2659/3419 branches in 37 files
- 33.57% documented

### Added

- kettle-jem-template-20260913-001 - Templating now also surfaces a review
  entry in `dependency_conflicts.resolve` when a direct development
  dependency doesn't support one or more of this project's declared
  `engines:` and has no template-managed modular home (e.g. `sqlite3` on
  `jruby`). Review each entry and pick a resolution per the project's own
  engine support needs.

### Changed

- [kc] kettle-jem/prepare: updated 13 project files:
  - dependencies (13)

- [kc] kettle-jem/template: updated 14 project files:
  - code and tests (2)
  - dependencies (2)
  - other (1)
  - workflows (9)

### Fixed

- Run local Kettle Jem through a prepared member bundle so local StructuredMerge dependencies are activated during templating.

- Pin bupb to an installed stable Bundler version, including its managed child updates.

- [kc] nomono-self-upgrade-bundler-env: Preserve RUBYOPT bundle activation for local Kettle Jem execution, but omit eager setup from nomono self-upgrade lockfile updates so the stale self-version can be reconciled without falling back from the local template stack.

- Recover template lockfiles with Bundler's valid bundle lock --update GEM syntax instead of passing gem names as invalid positional arguments.

- Template preparation now starts local Kettle Jem from its own bundle when the destination lockfile path-locks Nomono, allowing bootstrap repair before the destination bundle loads.

- Refresh dependent lockfiles before committing newly raised family dependency floors.

- Handle macOS canonical temp paths, Unix socket limits, and PTY EOF during family workflows.

- Canonicalize Windows system temporary paths for Git-based specs, launch the Mise integration fixture on Windows, and include WEBrick for local registry specs.

- Readiness checks accept existing binstub files on Windows, where Unix executable-bit checks are not portable.

- Make family specs portable on Windows and use valid generated gemspec fixtures.

- Support Windows pipe-driven interactive commands, absolute local-path lockfile remotes, and equivalent filesystem path spellings in family workflows.

- Apply workflow environment overrides portably after mise and normalize Windows filesystem paths in discovery and branch configuration.

- Normalize filesystem glob separators across supported platforms so family discovery, installs, and workflow asset lookup find paths on Windows.

- Normalize Windows path aliases and subprocess line endings in family workflows.

- Close the child input stream when a configured OTP provider returns no code, preventing interactive release commands from hanging.

- Start the Windows environment wrapper without inherited RUBYOPT so Bundler cannot activate the parent bundle before wrapper overrides are applied.

- Windows family workflows now reset lockfiles without relying on the POSIX env utility, terminate failed interactive child processes, and apply member exclusion patterns case-insensitively.

- Windows family workflow specs now preserve command arguments and handle case-insensitive checkout paths.

- Detect Windows drive-absolute local paths when preparing release lockfile normalization.

- Delegate canonical, identity, and containment path checks to kettle-dev so family workflows consistently handle symlink aliases and platform path semantics.

- Windows family discovery now applies exclusion globs across path separators, and branch-target config lookup uses shared path normalization.

- Resolve family-relative paths by filesystem identity so discovery exclusions and branch-stack configs work with Windows path aliases.

## [1.3.1] - 2026-09-10

- TAG: [v1.3.1][1.3.1t]
- COVERAGE: 93.48% -- 6352/6795 lines in 36 files
- BRANCH COVERAGE: 77.98% -- 2582/3311 branches in 36 files
- 33.49% documented

### Fixed

- Honor configured ordering in release-state reports, emit all five phases for shared-changelog members, and distinguish missing exact GitHub releases from lookup errors.

- Publish shared monorepo GitHub releases incrementally after each finalized member, retain successful workers from interrupted waves, attach both checksum formats, and report redundant family state cells once.

- Keep independent monorepo GitHub release identities exact and avoid false unlisted-member warnings during filtered state inspection.

## [1.3.0] - 2026-09-10

- TAG: [v1.3.0][1.3.0t]
- COVERAGE: 93.47% -- 6322/6764 lines in 36 files
- BRANCH COVERAGE: 77.95% -- 2559/3283 branches in 36 files
- 33.49% documented

### Fixed

- Serialize explicit release dependency graph contracts so CI-resident monorepo paths are preserved while sibling and branch-target releases reject ambient local paths.

## [1.2.100] - 2026-09-09

- TAG: [v1.2.100][1.2.100t]
- COVERAGE: 93.51% -- 6283/6719 lines in 35 files
- BRANCH COVERAGE: 78.15% -- 2553/3267 branches in 35 files
- 32.84% documented

### Fixed

- Run each family member through its own mise runtime instead of inheriting the orchestrator runtime.

- Refresh dependent release lockfiles after a runtime sibling publishes without waiting for later Gemfile-only tooling dependencies.

- Preserve the Mise launcher path when running commands in member worktrees from a Bundler environment.

## [1.2.99] - 2026-09-09

- TAG: [v1.2.99][1.2.99t]
- COVERAGE: 93.52% -- 6261/6695 lines in 35 files
- BRANCH COVERAGE: 78.19% -- 2542/3251 branches in 35 files
- 32.75% documented

### Fixed

- Keep resumed family releases on the prepared CI commit by skipping dependency-floor reconciliation and disabling sibling paths for child release validation.

- Scope branch-stack release resumes to the prepared branch so later targets run their complete release lifecycle before CI monitoring.

## [1.2.98] - 2026-09-09

- TAG: [v1.2.98][1.2.98t]
- COVERAGE: 93.50% -- 6245/6679 lines in 35 files
- BRANCH COVERAGE: 78.08% -- 2529/3239 branches in 35 files
- 32.75% documented

### Fixed

- Commit the final normalized Gemfile.lock after sibling and branch-worktree template runs.

- Bootstrap member releases from the family tool bundle before registry lockfile normalization.

## [1.2.97] - 2026-09-08

- TAG: [v1.2.97][1.2.97t]
- COVERAGE: 93.49% -- 6236/6670 lines in 35 files
- BRANCH COVERAGE: 77.99% -- 2523/3235 branches in 35 files
- 32.75% documented

### Fixed

- Attribute release-preflight failures to the selected member so retry hints do not target an unselected family sibling.

## [1.2.96] - 2026-09-08

- TAG: [v1.2.96][1.2.96t]
- COVERAGE: 93.49% -- 6235/6669 lines in 35 files
- BRANCH COVERAGE: 77.99% -- 2523/3235 branches in 35 files
- 32.75% documented

### Fixed

- Render branch-worktree template events in distinct live progress rows.

- Run release-state branch targets concurrently and render distinct branch progress rows.

- Preserve configured release waves for ordinary sibling members when another member has release-target branches.

- Restore the version_gem runtime dependency and preserve worktree integration documentation during template updates.

## [1.2.95] - 2026-09-07

- TAG: [v1.2.95][1.2.95t]
- COVERAGE: 93.49% -- 6199/6631 lines in 35 files
- BRANCH COVERAGE: 78.03% -- 2515/3223 branches in 35 files
- 32.58% documented

### Fixed

- Run release-target branch worktrees through the full template bootstrap workflow before member preparation.

## [1.2.94] - 2026-09-07

- TAG: [v1.2.94][1.2.94t]
- COVERAGE: 93.50% -- 6183/6613 lines in 35 files
- BRANCH COVERAGE: 78.04% -- 2512/3219 branches in 35 files
- 32.58% documented

### Fixed

- Restrict inferred monorepo release path allowances to CI-resident paths, preserving external development overrides for local-only dependency work.

- Allow bup and bupb to commit explicitly selected development path graphs while continuing to reject unrequested local lockfile paths.

## [1.2.93] - 2026-09-07

- TAG: [v1.2.93][1.2.93t]
- COVERAGE: 93.54% -- 6165/6591 lines in 35 files
- BRANCH COVERAGE: 78.08% -- 2507/3211 branches in 35 files
- 32.41% documented

### Fixed

- Update family-root bundles before member bundles for bup and bupb, committing the root lockfile only when the family is a monorepo.

## [1.2.92] - 2026-09-07

- TAG: [v1.2.92][1.2.92t]
- COVERAGE: 93.52% -- 6144/6570 lines in 35 files
- BRANCH COVERAGE: 77.98% -- 2490/3193 branches in 35 files
- 32.41% documented

### Fixed

- Preserve pre-existing monorepo member changes while templating in parallel worktrees, reject concurrent member edits without overwriting them, and count only fully materialized members as successful.

## [1.2.91] - 2026-09-06

- TAG: [v1.2.91][1.2.91t]
- COVERAGE: 93.58% -- 6109/6528 lines in 35 files
- BRANCH COVERAGE: 78.06% -- 2483/3181 branches in 35 files
- 32.41% documented

### Fixed

- Trust Mise configurations in disposable worktrees before member commands run.

- Remove retired appraisal declarations cleanly from files without a trailing newline during template bootstrap.

## [1.2.90] - 2026-09-06

- TAG: [v1.2.90][1.2.90t]
- COVERAGE: 93.13% -- 6048/6494 lines in 35 files
- BRANCH COVERAGE: 76.05% -- 2407/3165 branches in 35 files
- 32.41% documented

### Added

- Run sibling test workflows concurrently with dynamic TurboTests2 process budgets.

- Support aggregate and disposable-worktree monorepo test execution modes.

### Fixed

- Template ready monorepo sibling gems concurrently in isolated worktrees while materializing only member-scoped changes.

- Derive family command concurrency from the executing CPU count and pass template wave width to nested tools.

## [1.2.89] - 2026-09-06

- TAG: [v1.2.89][1.2.89t]
- COVERAGE: 93.10% -- 5816/6247 lines in 34 files
- BRANCH COVERAGE: 76.24% -- 2361/3097 branches in 34 files
- 31.79% documented

### Fixed

- Apply the template-local execution profile consistently to lockfile preparation, template application, child setup commands, and final lockfile normalization.

- Isolate member commands from outer Bundler activation so nested release and coverage processes cannot redirect member lockfile operations.

## [1.2.88] - 2026-09-06

- TAG: [v1.2.88][1.2.88t]
- COVERAGE: 93.10% -- 5813/6244 lines in 34 files
- BRANCH COVERAGE: 76.17% -- 2356/3093 branches in 34 files
- 31.79% documented

### Fixed

- Autostash managed template outputs while rebasing a template checkout.

## [1.2.87] - 2026-09-06

- TAG: [v1.2.87][1.2.87t]
- COVERAGE: 93.10% -- 5813/6244 lines in 34 files
- BRANCH COVERAGE: 76.17% -- 2356/3093 branches in 34 files
- 31.79% documented

### Fixed

- Allow template-managed local lockfiles and modular Gemfiles to continue a template run without autostashing.

## [1.2.86] - 2026-09-06

- TAG: [v1.2.86][1.2.86t]
- COVERAGE: 93.09% -- 5805/6236 lines in 34 files
- BRANCH COVERAGE: 76.16% -- 2354/3091 branches in 34 files
- 31.88% documented

### Fixed

- Recover template lockfiles in the configured local dependency graph instead of release normalization mode.

- Use the templating dependency graph during initial template lockfile preparation.

- Define execution profiles and add real Bundler compatibility scenarios for template and release lockfile isolation.

## [1.2.85] - 2026-09-06

- TAG: [v1.2.85][1.2.85t]
- COVERAGE: 93.08% -- 5785/6215 lines in 33 files
- BRANCH COVERAGE: 76.04% -- 2345/3084 branches in 33 files
- 30.69% documented

### Fixed

- Keep local template dependency activation enabled while bootstrapping nomono.

- Use the complete template dependency graph when bootstrapping nomono; reserve the changelog dependency opt-out for explicit constraint conflicts.

## [1.2.84] - 2026-09-05

- TAG: [v1.2.84][1.2.84t]
- COVERAGE: 93.08% -- 5783/6213 lines in 33 files
- BRANCH COVERAGE: 76.04% -- 2345/3084 branches in 33 files
- 30.69% documented

### Fixed

- Keep changelog tooling out of nomono-only template bootstrap resolution.

## [1.2.83] - 2026-09-02

- TAG: [v1.2.83][1.2.83t]
- COVERAGE: 93.08% -- 5782/6212 lines in 33 files
- BRANCH COVERAGE: 76.04% -- 2345/3084 branches in 33 files
- 30.69% documented

### Fixed

- Run aggregate monorepo release members in isolated worktrees and serialize shared release finalization.

## [1.2.82] - 2026-09-01

- TAG: [v1.2.82][1.2.82t]
- COVERAGE: 93.26% -- 5655/6064 lines in 33 files
- BRANCH COVERAGE: 76.34% -- 2310/3026 branches in 33 files
- 30.69% documented

### Fixed

- Keep the configured family local dependency graph active throughout template bootstrap and preparation; release-only lockfile cleanup remains isolated to release commands.

## [1.2.81] - 2026-09-01

- TAG: [v1.2.81][1.2.81t]
- COVERAGE: 93.27% -- 5670/6079 lines in 33 files
- BRANCH COVERAGE: 76.40% -- 2321/3038 branches in 33 files
- 30.69% documented

### Fixed

- Keep declared sibling dependencies available while bootstrapping template bundles.

## [1.2.80] - 2026-09-01

- TAG: [v1.2.80][1.2.80t]
- COVERAGE: 93.26% -- 5662/6071 lines in 33 files
- BRANCH COVERAGE: 76.39% -- 2316/3032 branches in 33 files
- 30.69% documented

### Added

- Template member target branches concurrently in isolated Git worktrees, while retaining the primary checkout for its current branch.

### Fixed

- Keep non-targeted members in the dependency-aware parallel template scheduler when another family member has release target branches.

- Leave an unrelated primary checkout untouched while templating configured target branches in worktrees.

## [1.2.79] - 2026-09-01

- TAG: [v1.2.79][1.2.79t]
- COVERAGE: 93.34% -- 5576/5974 lines in 33 files
- BRANCH COVERAGE: 76.67% -- 2294/2992 branches in 33 files
- 30.69% documented

### Fixed

- Skip sibling-repository dependency-floor reconciliation for configured monorepo releases, which intentionally retain family path dependencies.

## [1.2.78] - 2026-09-01

- TAG: [v1.2.78][1.2.78t]
- COVERAGE: 93.34% -- 5575/5973 lines in 33 files
- BRANCH COVERAGE: 76.66% -- 2292/2990 branches in 33 files
- 30.69% documented

### Fixed

- Retry dependency floor lockfile refreshes only while a newly released family gem is unavailable from the registry.

## [1.2.77] - 2026-08-31

- TAG: [v1.2.77][1.2.77t]
- COVERAGE: 93.33% -- 5568/5966 lines in 33 files
- BRANCH COVERAGE: 76.69% -- 2290/2986 branches in 33 files
- 30.69% documented

### Added

- Stream aggregate monorepo GitHub Release asset events through family release progress.

## [1.2.76] - 2026-08-31

- TAG: [v1.2.76][1.2.76t]
- COVERAGE: 93.32% -- 5558/5956 lines in 33 files
- BRANCH COVERAGE: 76.76% -- 2286/2978 branches in 33 files
- 30.69% documented

### Fixed

- Avoid invalid member-scoped resume hints for synthetic aggregate GitHub Release failures.

- Include all shared-family artifacts when recovering an interrupted aggregate GitHub Release.

## [1.2.75] - 2026-08-31

- TAG: [v1.2.75][1.2.75t]
- COVERAGE: 93.31% -- 5553/5951 lines in 33 files
- BRANCH COVERAGE: 76.70% -- 2281/2974 branches in 33 files
- 30.50% documented

### Fixed

- Restrict monorepo aggregate GitHub Releases to the shared-version cohort, preserving independently versioned excluded members' own releases.

## [1.2.74] - 2026-08-31

- TAG: [v1.2.74][1.2.74t]
- COVERAGE: 93.32% -- 5548/5945 lines in 33 files
- BRANCH COVERAGE: 76.73% -- 2279/2970 branches in 33 files
- 30.50% documented

### Fixed

- Merge configured and generated child release skip steps.

## [1.2.73] - 2026-08-31

- TAG: [v1.2.73][1.2.73t]
- COVERAGE: 93.32% -- 5535/5931 lines in 33 files
- BRANCH COVERAGE: 76.76% -- 2276/2965 branches in 33 files
- 30.50% documented

### Fixed

- Generate release resume hints only from explicit child release-step metadata.

## [1.2.72] - 2026-08-30

- TAG: [v1.2.72][1.2.72t]
- COVERAGE: 93.32% -- 5535/5931 lines in 33 files
- BRANCH COVERAGE: 76.73% -- 2275/2965 branches in 33 files
- 30.50% documented

### Fixed

- Exclude already-bumped local-changelog members from shared family bump selection.

- Propagate required shared-version bumps across shared-changelog members while keeping member-local changelogs independent.

## [1.2.71] - 2026-08-30

- TAG: [v1.2.71][1.2.71t]
- COVERAGE: 93.30% -- 5544/5942 lines in 33 files
- BRANCH COVERAGE: 76.62% -- 2281/2977 branches in 33 files
- 30.50% documented

### Fixed

- Preserve explicitly enabled monorepo template dependency graphs while reconciling release lockfiles.

## [1.2.70] - 2026-08-30

- TAG: [v1.2.70][1.2.70t]
- COVERAGE: 93.22% -- 5502/5902 lines in 33 files
- BRANCH COVERAGE: 76.41% -- 2258/2955 branches in 33 files
- 30.50% documented

### Fixed

- Allow monorepo bundle updates to retain configured in-repository path dependencies.

- Launch monorepo member release tools from the family bundle so configured in-repository dependencies remain available across release waves.

## [1.2.69] - 2026-08-30

- TAG: [v1.2.69][1.2.69t]
- COVERAGE: 93.22% -- 5500/5900 lines in 33 files
- BRANCH COVERAGE: 76.36% -- 2255/2953 branches in 33 files
- 30.50% documented

### Fixed

- Block release execution before family changelog generation when a selected member still requires a version bump.

- Avoid release-state probes for executed build-only releases.

- Replay original release options in member-scoped family release resume hints.

## [1.2.68] - 2026-08-30

- TAG: [v1.2.68][1.2.68t]
- COVERAGE: 93.17% -- 5457/5857 lines in 33 files
- BRANCH COVERAGE: 76.14% -- 2212/2905 branches in 33 files
- 30.32% documented

### Fixed

- Exclude the optional member changelog dependency when resetting locks for a shared root changelog family.

## [1.2.67] - 2026-08-30

- TAG: [v1.2.67][1.2.67t]
- COVERAGE: 93.17% -- 5453/5853 lines in 33 files
- BRANCH COVERAGE: 76.13% -- 2210/2903 branches in 33 files
- 30.32% documented

### Changed

- Add configurable aggregate release validation that runs shared changelog coverage and one monitored CI validation while preserving excluded independent members.

- [kc] release-recovery-docs: Clarify direct release recovery from later steps.

### Fixed

- Emit member-scoped family release recovery commands from failed child release steps.

## [1.2.66] - 2026-08-30

- TAG: [v1.2.66][1.2.66t]
- COVERAGE: 93.11% -- 5404/5804 lines in 33 files
- BRANCH COVERAGE: 76.06% -- 2179/2865 branches in 33 files
- 30.03% documented

### Fixed

- Derive monorepo release lockfile path policy from family configuration and keep sibling tool paths opt-in.

## [1.2.65] - 2026-08-30

- TAG: [v1.2.65][1.2.65t]
- COVERAGE: 93.10% -- 5383/5782 lines in 33 files
- BRANCH COVERAGE: 76.06% -- 2173/2857 branches in 33 files
- 30.00% documented

### Fixed

- Create individual GitHub Releases for standalone gems using the default monorepo mode.

## [1.2.64] - 2026-08-29

- TAG: [v1.2.64][1.2.64t]
- COVERAGE: 93.10% -- 5383/5782 lines in 33 files
- BRANCH COVERAGE: 76.04% -- 2171/2855 branches in 33 files
- 30.00% documented

### Changed

- Make temporary CI/Appraisal dependency-bundle validation opt-in with release.validate_ci_bundles or --validate-ci-bundles.

### Fixed

- Avoid refreshing inactive conditional Gemfile dependencies during release lockfile reconciliation.

- Avoid probing inactive conditional Gemfile dependencies before release reconciliation.

- Show dependency-floor reconciliation retries before release waves begin.

- Refresh each CI dependency bundle only for family dependencies declared by that bundle.

- Validate mixed release-state selectors before probing member release state.

## [1.2.63] - 2026-08-28

- TAG: [v1.2.63][1.2.63t]
- COVERAGE: 93.07% -- 5332/5729 lines in 33 files
- BRANCH COVERAGE: 76.07% -- 2152/2829 branches in 33 files
- 29.62% documented

### Changed

- Document release-wave dependency propagation and later-wave lockfile refresh behavior.

- Document kettle-family bup as the pre-templating bundle update workflow.

- Document the complete kettle-family command reference, including bup and workflow aliases.

- Clarify that executed kettle-family bup runs commit successful lockfile updates unless --no-commit is supplied.

- [kc] kettle-jem/prepare: updated 10 project files:
  - configuration (1)
  - dependencies (9)

- [kc] kettle-jem/template: updated 7 project files:
  - code and tests (1)
  - configuration (1)
  - dependencies (1)
  - documentation (2)
  - other (2)

### Fixed

- Reject template autostashes outside lib/, spec/, and test/ before any member is mutated.

- Family release waves now refresh dependent lockfiles even when their declared dependency floors already match a newly released family version.

- Restore the runtime version_gem dependency required by the version API.

- Install refreshed downstream release bundles before invoking their release commands.

## [1.2.62] - 2026-08-26

- TAG: [v1.2.62][1.2.62t]
- COVERAGE: 93.36% -- 5318/5696 lines in 33 files
- BRANCH COVERAGE: 76.20% -- 2142/2811 branches in 33 files
- 29.78% documented

### Added

- Add --no-cleanup to preserve failed template output and autostashes for debugging while keeping cleanup enabled by default.

## [1.2.61] - 2026-08-26

- TAG: [v1.2.61][1.2.61t]
- COVERAGE: 93.34% -- 5298/5676 lines in 33 files
- BRANCH COVERAGE: 76.17% -- 2135/2803 branches in 33 files
- 29.86% documented

### Fixed

- Run default family templating through standalone kettle-jem so it can bootstrap member bundles.

- Declare kettle-jem, kettle-changelog, and kettle-gha-pins as direct runtime dependencies for built-in workflows.

- Declare version_gem as a direct runtime dependency for the public version entrypoint.

## [1.2.60] - 2026-08-25

- TAG: [v1.2.60][1.2.60t]
- COVERAGE: 93.47% -- 5311/5682 lines in 33 files
- BRANCH COVERAGE: 76.24% -- 2140/2807 branches in 33 files
- 29.86% documented

### Changed

- Use kettle-dev lockfile inspection primitives for family release and reset validation.

### Removed

- Remove unused family-side pre-release image URL parsing; kettle-dev owns validation for both standalone and family releases.

## [1.2.59] - 2026-08-25

- TAG: [v1.2.59][1.2.59t]
- COVERAGE: 93.52% -- 5367/5739 lines in 33 files
- BRANCH COVERAGE: 76.27% -- 2173/2849 branches in 33 files
- 29.78% documented

### Fixed

- Reject configured release waves that place runtime gem dependencies after their dependents.

- Keep configured shared changelog version anchors authoritative during partial family releases.

## [1.2.58] - 2026-08-23

- TAG: [v1.2.58][1.2.58t]
- COVERAGE: 93.50% -- 5354/5726 lines in 33 files
- BRANCH COVERAGE: 76.29% -- 2169/2843 branches in 33 files
- 29.78% documented

### Added

- Family releases support member-scoped CI fast recovery and an explicit global remote-CI bypass.

## [1.2.57] - 2026-08-23

- TAG: [v1.2.57][1.2.57t]
- COVERAGE: 93.65% -- 5307/5667 lines in 33 files
- BRANCH COVERAGE: 76.42% -- 2142/2803 branches in 33 files
- 29.78% documented

### Fixed

- Release secret brokers now choose a compact repository-local Unix socket path when deep checkout paths exceed the platform socket limit.

## [1.2.56] - 2026-08-18

- TAG: [v1.2.56][1.2.56t]
- COVERAGE: 93.66% -- 5301/5660 lines in 33 files
- BRANCH COVERAGE: 76.31% -- 2136/2799 branches in 33 files
- 29.86% documented

### Fixed

- Family version bumps now apply shared targets only to shared-root members and independently bump local-changelog members when release state marks them pending.

## [1.2.55] - 2026-08-15

- TAG: [v1.2.55][1.2.55t]
- COVERAGE: 93.58% -- 5278/5640 lines in 33 files
- BRANCH COVERAGE: 76.23% -- 2123/2785 branches in 33 files
- 29.86% documented

### Fixed

- Do not prepare the shared family changelog when releasing an independent member with its own changelog.

## [1.2.54] - 2026-08-12

- TAG: [v1.2.54][1.2.54t]
- COVERAGE: 93.57% -- 5270/5632 lines in 33 files
- BRANCH COVERAGE: 76.23% -- 2120/2781 branches in 33 files
- 29.86% documented

### Fixed

- Family releases now reconcile already-published sibling dependency floors and remote lockfiles before resuming a selected release set.

## [1.2.53] - 2026-08-12

- TAG: [v1.2.53][1.2.53t]
- COVERAGE: 93.55% -- 5251/5613 lines in 33 files
- BRANCH COVERAGE: 76.20% -- 2110/2769 branches in 33 files
- 29.86% documented

### Fixed

- Report templating failures and pending members accurately instead of counting sync-only members as successfully templated.

## [1.2.52] - 2026-08-12

- TAG: [v1.2.52][1.2.52t]
- COVERAGE: 93.54% -- 5244/5606 lines in 33 files
- BRANCH COVERAGE: 76.13% -- 2102/2761 branches in 33 files
- 29.86% documented

### Fixed

- Template dependency preparation now invokes standalone kettle-jem before Bundler evaluates modular Gemfiles.

## [1.2.51] - 2026-08-11

- TAG: [v1.2.51][1.2.51t]
- COVERAGE: 93.42% -- 5223/5591 lines in 33 files
- BRANCH COVERAGE: 76.14% -- 2093/2749 branches in 33 files
- 29.86% documented

### Added

- Add --skip-changelog to release orchestration while retaining pre-release gates and specs.

### Fixed

- Shared-version release state now keeps members already at the highest local target out of the per-member bump flag while retaining complete-family selection.

- Run shared monorepo changelog gates with the family-local dependency graph.

- Preserve active workspace roots during release lockfile readiness checks.

- Run release action-pin preflight outside member Bundler environments.

- Run family changelog phases with the installed kettle-changelog executable outside member Bundler environments.

- Defer dependency-floor lockfile refreshes until all selected sibling dependencies are published.

- Honor configured release waves for sequential monorepo releases.

- Fix family release planning to use standalone tool executables and preserve the monorepo local dependency root.

- Allow child kettle-release to normalize local lockfile paths before family readiness checks.

- Resolve kettle-changelog through the active RubyGems bundle during family release-state checks so older global executables cannot hide pending entries.

- Fall back to the standalone kettle-changelog executable when the active appraisal bundle does not include it during release-state checks.

- Make GitHub Actions pin preflight coverage independent of ambient installed executables so dependency-head CI validates the review phase consistently.

## [1.2.50] - 2026-08-11

- TAG: [v1.2.50][1.2.50t]

### Changed

- Historical release notes are unavailable in this changelog.

## [1.2.48] - 2026-08-10

- TAG: [v1.2.48][1.2.48t]
- COVERAGE: 93.55% -- 5164/5520 lines in 33 files
- BRANCH COVERAGE: 76.09% -- 2069/2719 branches in 33 files
- 29.86% documented

### Fixed

- Let kettle-release own release lockfile normalization to prevent competing Bundler platform rewrites during family releases.

## [1.2.47] - 2026-08-10

- TAG: [v1.2.47][1.2.47t]
- COVERAGE: 93.58% -- 5161/5515 lines in 33 files
- BRANCH COVERAGE: 76.15% -- 2066/2713 branches in 33 files
- 29.86% documented

### Fixed

- Share one authenticated release secret session with member kettle-release processes without repeating 1Password authorization prompts.

- Review GitHub Actions pins once during family releases and run member pre-release pin checks from the reviewed cache.

- Keep centralized GitHub Actions pin review payloads in release logs instead of replaying verbose JSON in terminal reports.

- Continue release preflight after successful GitHub Actions pin review.

## [1.2.46] - 2026-08-10

- TAG: [v1.2.46][1.2.46t]
- COVERAGE: 93.63% -- 5083/5429 lines in 32 files
- BRANCH COVERAGE: 76.32% -- 2040/2673 branches in 32 files
- 29.72% documented

### Fixed

- Delegate configured release secrets to kettle-release so its native OTP retry can complete all remaining release steps.

## [1.2.45] - 2026-08-09

- TAG: [v1.2.45][1.2.45t]
- COVERAGE: 93.59% -- 5109/5459 lines in 32 files
- BRANCH COVERAGE: 76.10% -- 2051/2695 branches in 32 files
- 29.64% documented

### Fixed

- Run family release-state changelog probes outside the parent Bundler environment so --only pend can inspect all members.

- Retry the existing gem artifact with a fresh OTP when RubyGems rejects the first MFA code during a family release.

- Allow kettle-family to resolve against kettle-dev 3.x after the kettle-dev 3.0.0 executable split.

## [1.2.44] - 2026-08-09

- TAG: [v1.2.44][1.2.44t]
- COVERAGE: 93.57% -- 5091/5441 lines in 32 files
- BRANCH COVERAGE: 76.05% -- 2042/2685 branches in 32 files
- 29.72% documented

### Changed

- Review deduplicated GitHub Actions metadata once per family, then run member pin updates in strict offline mode with configurable cache TTL.

### Fixed

- Buffer interactive release prompts across PTY reads so split RubyGems MFA prompts are answered and surfaced through the dedicated notification line.

## [1.2.43] - 2026-08-08

- TAG: [v1.2.43][1.2.43t]
- COVERAGE: 93.59% -- 5056/5402 lines in 32 files
- BRANCH COVERAGE: 76.04% -- 2025/2663 branches in 32 files
- 29.72% documented

### Fixed

- Preserve the local kettle-dev release tooling for monorepo aggregate GitHub releases.

- Keep local kettle-dev tooling available while member release commands run.

- Run member release tooling from the local kettle-dev bundle when configured.

- Prefer the local kettle-dev gem bundle when release orchestration runs member kettle-release commands.

- Keep local monorepo sibling dependencies available while running shared-root release coverage.

- Updated the release workflow spec to track the publish phase emitted by configured family release workflows.

## [1.2.42] - 2026-08-07

- TAG: [v1.2.42][1.2.42t]
- COVERAGE: 93.58% -- 5047/5393 lines in 32 files
- BRANCH COVERAGE: 76.05% -- 2019/2655 branches in 32 files
- 29.72% documented

### Added

- Support wave-aware release environments that shrink local sibling paths as selected dependencies become available from the registry.

### Fixed

- Preserve explicitly requested local dependency paths during family bundle updates while keeping default updates release-safe.

- Keep aggregate monorepo GitHub-release execution out of release dry-runs.

## [1.2.41] - 2026-08-07

- TAG: [v1.2.41][1.2.41t]
- COVERAGE: 93.55% -- 5020/5366 lines in 32 files
- BRANCH COVERAGE: 76.05% -- 2010/2643 branches in 32 files
- 29.81% documented

### Fixed

- Propagate shared-version bump state across all family members.

- Align incomplete shared-version bumps to one family target version.

- Distinguish partial shared-version bumps from aligned family bumps.

## [1.2.40] - 2026-08-07

- TAG: [v1.2.40][1.2.40t]
- COVERAGE: 93.62% -- 5007/5348 lines in 32 files
- BRANCH COVERAGE: 76.09% -- 2002/2631 branches in 32 files
- 29.81% documented

### Fixed

- Compute bump release state for shared-changelog members.

- Select the complete shared-version family when any member requires a version bump.

## [1.2.39] - 2026-08-07

- TAG: [v1.2.39][1.2.39t]
- COVERAGE: 93.62% -- 5003/5344 lines in 32 files
- BRANCH COVERAGE: 76.12% -- 1995/2621 branches in 32 files
- 29.81% documented

### Fixed

- Allow partial releases to select a remaining member version file for shared root changelogs.

- Keep shared changelog release coverage stable while resuming partial family releases.

- Cover partial shared-changelog version selection and document its monorepo integration boundary.

## [1.2.38] - 2026-08-07

- TAG: [v1.2.38][1.2.38t]
- COVERAGE: 93.63% -- 5015/5356 lines in 32 files
- BRANCH COVERAGE: 76.07% -- 2000/2629 branches in 32 files
- 29.81% documented

### Fixed

- Monorepo releases defer GitHub release creation to the family aggregate.

- Restrict aggregate monorepo GitHub releases to explicitly configured monorepo families.

- Exclude monorepo-only release orchestration from sibling-repository coverage accounting.

## [1.2.37] - 2026-08-07

- TAG: [v1.2.37][1.2.37t]
- COVERAGE: 93.68% -- 5011/5349 lines in 32 files
- BRANCH COVERAGE: 76.09% -- 1999/2627 branches in 32 files
- 29.81% documented

### Fixed

- Monorepo member releases now monitor the shared root GitHub Actions workflow.

## [1.2.36] - 2026-08-07

- TAG: [v1.2.36][1.2.36t]
- COVERAGE: 93.68% -- 5008/5346 lines in 32 files
- BRANCH COVERAGE: 76.11% -- 1998/2625 branches in 32 files
- 29.81% documented

### Fixed

- Shared-root monorepo member releases no longer fail changelog coverage against aggregate root thresholds.

## [1.2.35] - 2026-08-07

- TAG: [v1.2.35][1.2.35t]
- COVERAGE: 93.68% -- 5008/5346 lines in 32 files
- BRANCH COVERAGE: 76.11% -- 1998/2625 branches in 32 files
- 29.81% documented

### Fixed

- Shared-changelog monorepos now release members with their own CHANGELOG.md independently.

## [1.2.34] - 2026-08-05

- TAG: [v1.2.34][1.2.34t]
- COVERAGE: 93.70% -- 4999/5335 lines in 32 files
- BRANCH COVERAGE: 76.06% -- 1992/2619 branches in 32 files
- 29.61% documented

### Fixed

- Show completed member counters at 1/1 when GitHub Actions pinning finishes.

## [1.2.33] - 2026-08-05

- TAG: [v1.2.33][1.2.33t]
- COVERAGE: 93.70% -- 4997/5333 lines in 32 files
- BRANCH COVERAGE: 76.04% -- 1990/2617 branches in 32 files
- 29.61% documented

### Fixed

- Stream GitHub Actions pinning progress per member through the family event tape.

## [1.2.32] - 2026-08-05

- TAG: [v1.2.32][1.2.32t]
- COVERAGE: 94.11% -- 4983/5295 lines in 32 files
- BRANCH COVERAGE: 76.52% -- 1975/2581 branches in 32 files
- 29.61% documented

### Fixed

- bupb now updates Appraisal.root.gemfile.lock and resets generated appraisal lockfiles through appraisal:reset

## [1.2.31] - 2026-08-05

- TAG: [v1.2.31][1.2.31t]
- COVERAGE: 94.10% -- 4976/5288 lines in 32 files
- BRANCH COVERAGE: 76.53% -- 1969/2573 branches in 32 files
- 29.61% documented

### Fixed

- Route kettle-family GHA pin maintenance through kettle-gha-pins instead of the legacy kettle-gha-sha-pins executable.

- Run kettle-family release-state checks concurrently with --jobs while preserving ordered results.

## [1.2.30] - 2026-08-04

- TAG: [v1.2.30][1.2.30t]
- COVERAGE: 94.10% -- 4944/5254 lines in 32 files
- BRANCH COVERAGE: 76.51% -- 1964/2567 branches in 32 files
- 29.86% documented

### Added

- Emit per-member NDJSON event tapes while deriving release state.

- Render plain state analysis as stable per-member TTY progress rows before the final release-state table.

### Fixed

- Anchor TTY progress redraws and reserve a terminal column to prevent stale or wrapped rows.

- Recover template autostashes when generated lockfiles are uncommitted.

- Keep release secret-provider notifications on the dedicated TTY line.

- Recover autostashes when generated lockfiles cause staged merge conflicts

- Recognize nested monorepo lockfiles during template autostash recovery

- TTY release progress now anchors redraws at column one so out-of-band notifications cannot concatenate with event tape rows.

- Keep transient progress notifications on a dedicated line above the event tape with independent row accounting.

- Preserve inherited local-path dependency environments during template bootstrap and lockfile recovery.

- Keep secret-provider notifications off the TTY event tape in verbose and debug modes.

- Normalize release-state event detail keys before writing NDJSON tapes.

- Forward --events so state analysis is streamed as NDJSON instead of falling back to the text report.

- Separate state analysis progress from the final release-state report on TTY output.

- Restore all generated lockfiles during monorepo template autostash recovery.

- Recover nested monorepo autostashes from the repository root.

- Restore generated Gemfile.lock files between branch-matrix test and lint targets.

## [1.2.29] - 2026-08-03

- TAG: [v1.2.29][1.2.29t]
- COVERAGE: 94.13% -- 4766/5063 lines in 31 files
- BRANCH COVERAGE: 76.61% -- 1873/2445 branches in 31 files
- 29.23% documented

### Fixed

- Keep release notifications above the live progress tape without allowing wide Unicode labels to wrap rows.

## [1.2.28] - 2026-08-03

- TAG: [v1.2.28][1.2.28t]
- COVERAGE: 93.95% -- 4722/5026 lines in 31 files
- BRANCH COVERAGE: 76.61% -- 1854/2420 branches in 31 files
- 29.31% documented

### Fixed

- Keep provider-backed OTP events inside the TTY progress renderer.

## [1.2.27] - 2026-08-03

- TAG: [v1.2.27][1.2.27t]
- COVERAGE: 93.95% -- 4720/5024 lines in 31 files
- BRANCH COVERAGE: 76.57% -- 1853/2420 branches in 31 files
- 29.31% documented

### Fixed

- Clear shortened release progress statuses on TTY redraws

- Redraw concurrent TTY progress rows from a stable block anchor.

- List release members in deterministic release-wave order.

## [1.2.26] - 2026-08-03

- TAG: [v1.2.26][1.2.26t]
- COVERAGE: 93.94% -- 4701/5004 lines in 31 files
- BRANCH COVERAGE: 76.58% -- 1847/2412 branches in 31 files
- 29.31% documented

### Fixed

- Install normalized release bundles before invoking kettle-release

## [1.2.25] - 2026-08-03

- TAG: [v1.2.25][1.2.25t]
- COVERAGE: 93.94% -- 4698/5001 lines in 31 files
- BRANCH COVERAGE: 76.54% -- 1843/2408 branches in 31 files
- 29.31% documented

### Fixed

- Fail release planning when dependency cycles lack an explicit release wave.

- Repair stale dependency checksums before retrying family release lockfiles

## [1.2.24] - 2026-08-03

- TAG: [v1.2.24][1.2.24t]
- COVERAGE: 93.93% -- 4691/4994 lines in 31 files
- BRANCH COVERAGE: 76.50% -- 1839/2404 branches in 31 files
- 29.31% documented

### Fixed

- Preserve explicit local dependency paths during template dependency bootstrap.

- Roll back failed member template output before restoring an autostash.

- Pass checksum-validation overrides through template command execution.

- Repair stale nomono floors in existing local modular Gemfiles before templating bootstrap Bundler evaluation.

- Preserve explicit family-local dependency paths while bootstrapping template dependencies.

- Serialize template waves for members that share a Git checkout.

## [1.2.23] - 2026-08-02

- TAG: [v1.2.23][1.2.23t]
- COVERAGE: 93.91% -- 4658/4960 lines in 31 files
- BRANCH COVERAGE: 76.23% -- 1822/2390 branches in 31 files
- 29.31% documented

### Changed

- Budget kettle-jem template workers across concurrent family members.

### Fixed

- Remove trailing blank lines when retiring legacy appraisal source declarations during templating.

- Allow direct --only member selections to proceed when unrelated member Gemfiles are temporarily unparsable.

- kettle-jem-template-20260802-001 - Devcontainer JSON files now merge as JSONC,
  preserving comments and trailing commas during template updates.

- Preserve the completed generated kettle-jem lockfile when restoring an autostash conflicts only on that file.

- Mise-managed template members now retain PATH when launching nested Bundler commands.

- Local kettle-jem template commands now bypass login-shell PATH resets.

- Nested Bundler commands now retain the active Ruby executable paths during autostashed templating.

- Autostashed mise configuration remains available while templating runs.

## [1.2.22] - 2026-08-01

- TAG: [v1.2.22][1.2.22t]
- COVERAGE: 93.87% -- 4626/4928 lines in 31 files
- BRANCH COVERAGE: 76.18% -- 1807/2372 branches in 31 files
- 29.31% documented

### Added

- Template runs can now use --autostash to preserve dirty worktrees while synchronizing and templating.

### Changed

- Template runs now pull configured upstream branches before planning; branch-target runs synchronize each checked-out branch.

- Template autostash is now enabled by default; use --no-autostash to fail on dirty worktrees.

- Clarify that replayed template changelog entries are destination release work and affect release state.

- Release state now reports filter-aware transfer changelog lag as missing versus applicable entries.

- kettle-jem-template-20260801-001 - Generated README gem dashboard links now
  use ClickGems instead of BestGems.

### Fixed

- Evaluate release-state GitHub release and commit counts against each configured target branch.

- kettle-jem-template-20260801-002 - Generated RSpec helpers now normalize
  managed configuration block bindings structurally, preventing mixed block
  parameter names from producing invalid configuration after a merge.
- kettle-jem-template-20260801-003 - Generated project metadata and
  documentation now normalize configured underscore hostnames to valid
  hyphenated hostnames.
- kettle-jem-template-20260801-004 - Generated organization README logos now
  use GitHub's stable organization avatar endpoint instead of assuming a
  matching Galtzo-hosted asset exists.

- Template autostash now recovers lockfile-only restore conflicts by keeping the normalized lockfile.

- Allow family configuration to define ordered single-member release waves.

- Remove retired pboling/appraisal declarations before templating legacy members.

## [1.2.21] - 2026-08-01

- TAG: [v1.2.21][1.2.21t]
- COVERAGE: 93.95% -- 4453/4740 lines in 30 files
- BRANCH COVERAGE: 76.28% -- 1733/2272 branches in 30 files
- 29.12% documented

### Added

- Add version and mise-trust commands and run template members in dependency waves.

- Add reconcile-releases for verified RubyGems to GitHub Release backfills.

### Fixed

- Template lockfile recovery preserves compound shell commands when appending lockfile bootstrap gems.

- Preserve the original template bootstrap failure when lockfile recovery finds no release lockfiles.

- Replace obsolete byebug debugger dependency stacks with debug before templating legacy members.

- Skip nomono-specific lockfile normalization until a legacy member declares nomono.

- Report actionable GitHub release reconciliation checks in family summaries.

- Honor KETTLE_DEV_DEV when release reconciliation invokes kettle-gh-release.

- Retry CI dependency installation while newly published family runtime floors propagate through gem.coop.

## [1.2.20] - 2026-07-31

- TAG: [v1.2.20][1.2.20t]
- COVERAGE: 94.15% -- 4281/4547 lines in 28 files
- BRANCH COVERAGE: 76.79% -- 1684/2193 branches in 28 files
- 28.88% documented

### Fixed

- Legacy Bundler recovery preserves shell operators in configured compound lockfile commands while removing an unsupported `--add-checksums` flag.

## [1.2.19] - 2026-07-31

- TAG: [v1.2.19][1.2.19t]
- COVERAGE: 94.13% -- 4282/4549 lines in 28 files
- BRANCH COVERAGE: 76.72% -- 1684/2195 branches in 28 files
- 28.88% documented

### Fixed

- Legacy Bundler recovery now retries template lock normalization without
  `--add-checksums` after that flag is rejected, instead of repeating the same
  unsupported command.

## [1.2.18] - 2026-07-31

- TAG: [v1.2.18][1.2.18t]
- COVERAGE: 94.14% -- 4277/4543 lines in 28 files
- BRANCH COVERAGE: 76.75% -- 1680/2189 branches in 28 files
- 28.88% documented

### Added

- Family template progress and final reports now aggregate checksum write
  bypasses, rendered-but-unchanged files, and changed files from Kettle-Jem
  NDJSON summaries.
- Template summaries now distinguish exact checksum hits from source-matched
  local destination changes protected by the template-only checksum policy.

## [1.2.17] - 2026-07-31

- TAG: [v1.2.17][1.2.17t]
- COVERAGE: 94.10% -- 4225/4490 lines in 28 files
- BRANCH COVERAGE: 76.58% -- 1658/2165 branches in 28 files
- 28.88% documented

### Fixed

- Template branch-target workflows now recover a sole locally sourced
  `Gemfile.lock` with the existing release-safe reset helper before checkout,
  and retry a failed Bundler lock normalization once after recovery.
- Checksum-aware template lock normalization now upgrades Bundler and retries
  once when the active Bundler rejects `--add-checksums`.

## [1.2.16] - 2026-07-31

- TAG: [v1.2.16][1.2.16t]
- COVERAGE: 94.03% -- 4193/4459 lines in 28 files
- BRANCH COVERAGE: 76.46% -- 1634/2137 branches in 28 files
- 28.88% documented

### Fixed

- Configured per-member branch-target workflows now preserve the parent
  family's local dependency root, preventing sibling local gems from resolving
  beneath the target member checkout.

## [1.2.15] - 2026-07-31

- TAG: [v1.2.15][1.2.15t]
- COVERAGE: 94.03% -- 4192/4458 lines in 28 files
- BRANCH COVERAGE: 76.46% -- 1634/2137 branches in 28 files
- 28.88% documented

### Fixed

- Family-owned release OTP lookups now render as structured secret-provider
  progress events, including a visible `👀 🔒` authorization prompt cue, instead
  of printing loose MFA status lines through the release tape.

## [1.2.14] - 2026-07-31

- TAG: [v1.2.14][1.2.14t]
- COVERAGE: 94.22% -- 4175/4431 lines in 28 files
- BRANCH COVERAGE: 76.69% -- 1622/2115 branches in 28 files
- 28.88% documented

### Added

- Release publish/build commands now write per-member transcript logs under
  `tmp/kettle-family/release-*`, and failure summaries include the log path.

- Release progress now renders child `kettle-release` `remote_parity` events,
  keeping remote fetch, skip, failure, and completion activity visible without
  scraping raw command output.

- Release progress now renders child `kettle-release` `ci_monitor` events with
  provider and workflow or pipeline context, so CI activity is visible as
  structured progress.

- Release progress now renders child `kettle-release` `pre_release` events, so
  pre-release checks are visible as structured progress while raw output stays
  in the transcript log.

- Release progress now renders child `kettle-changelog` `changelog` events, so
  release plan, coverage, and changelog update activity is visible as structured
  progress.

### Changed

- Family release now keeps raw child `kettle-release` output in the per-member
  transcript log by default and renders structured NDJSON progress in the
  terminal, with raw passthrough still available under verbose/debug output.
- Release summary footers now include the transcript log directory when release
  logs were written, including successful runs where raw output stayed quiet.
- Release progress now renders child `command_step` summaries, so phases can
  show context such as `release:bundle_lock:Gemfile` or
  `release:yard:documentation`.
- Release progress now renders child `release_lockfile` and `release_probe`
  events, so lockfile reset retries and published-gem availability probes show
  as structured progress.
- Release progress now renders GitHub CI wait/start/tick events with completion
  counts, so CI monitoring no longer appears stuck while waiting for workflows.
- Release preflight now renders through the shared progress event tape instead
  of printing separate start and finish lines for each successful phase.

### Fixed

- Release preflight no longer prints a nested 1Password authorization alert
  between the phase start and finish lines; the preflight phase itself is the
  user-facing authorization notice.

- Family release runs can now pass configured required release remotes through
  to `kettle-release`, allowing mirrors to remain optional while primary remotes
  still block release parity failures.

## [1.2.13] - 2026-07-31

- TAG: [v1.2.13][1.2.13t]
- COVERAGE: 94.09% -- 4043/4297 lines in 28 files
- BRANCH COVERAGE: 76.48% -- 1538/2011 branches in 28 files
- 28.84% documented

### Fixed

- Family publish runs now keep release secrets provider interaction in
  `kettle-family` by default, so `--secrets-provider` no longer gets passed down
  to child `kettle-release` commands unless the configured publish command
  explicitly includes it.

- Family release progress now renders child `kettle-release` `secret_provider`
  events, keeping keepalive and prompt-response activity visible when a release
  command emits NDJSON.

- `kettle-family state` now queries `kettle-jem` transfer changelog totals
  outside the active bundle when the root bundle does not include `kettle-jem`,
  so the transfer lag column header can show the real total instead of `T(?)`.

- `kettle-family` local development bundles now localize `kettle-dev`'s direct
  sibling runtime dependencies when `KETTLE_DEV_DEV` is enabled, so unreleased
  floors such as `kettle-ndjson >= 0.1.4` resolve during family development.

- Release dry-runs now stop after planned lockfile normalization when a member
  has local path remotes, avoiding a false readiness failure on lockfiles that
  would be normalized under `--execute`.

- Release state now reads kettle-jem transfer changelog replay cursors from
  `.structuredmerge/kettle-jem.lock`, so `T(n)` reports actual lag instead of
  treating every member as missing all transfer changelogs.

- `kettle-family state` now labels the transfer changelog column as `T(n)`,
  where `n` is the total transfer changelog count and row values are the lag
  after each member's stored replay cursor.

- `kettle-family state` now uses an ASCII `^ / v` ahead/behind column header so
  terminal table alignment is stable in monospace output.

- Text reports now repeat the command context in the final summary footer so the
  command, family, mode, config, order, and release target details remain visible
  after long runs.

- Failed streamed release commands now report the last useful output line when
  no explicit failure marker is present, avoiding empty `output omitted`
  summaries for Bundler boot failures.

- Template execution now aligns stale managed `nomono` Gemfile floors and
  lockfiles before member bundles run, avoiding already-activated `nomono`
  conflicts during family templating.

- `kettle-family` now loads `kettle-dev` through its public entrypoint instead
  of direct nested implementation files.

- Command summaries now include total elapsed wall time in the final footer.

- Parent-owned RubyGems MFA lookup failures during release now fall back to
  manual OTP entry when possible, and otherwise fail the member cleanly instead
  of escaping from a worker thread with a misleading release summary.

- Dependency-floor CI bundle validation now recognizes workflow `env:
  BUNDLE_GEMFILE` entries, including `${{ github.workspace }}` paths, so
  release waves wait for just-published floors before pushing dependent CI
  workflows that install through setup-ruby-flash.

## [1.2.12] - 2026-07-30

- TAG: [v1.2.12][1.2.12t]
- COVERAGE: 93.90% -- 3846/4096 lines in 27 files
- BRANCH COVERAGE: 76.54% -- 1475/1927 branches in 27 files
- 27.83% documented

### Fixed

- Publish release skip checks now use `kettle-dev`'s shared RubyGems version
  cache instead of a direct `gem.coop` HTTP request, matching the cached
  release-state path used by `kettle-family state`.

- Family release dependency-floor readiness now validates CI-facing direct
  appraisal Gemfiles, so generated workflows such as `dep-heads.yml` cannot fail
  after a just-published family dependency was only checked through release
  lockfiles.

## [1.2.11] - 2026-07-30

- TAG: [v1.2.11][1.2.11t]
- COVERAGE: 93.78% -- 3784/4035 lines in 27 files
- BRANCH COVERAGE: 76.34% -- 1452/1902 branches in 27 files
- 27.83% documented

### Added

- Release execution now prints a parent-process intent summary, a configurable
  countdown, and visible release preflight progress before member release work
  starts.

### Changed

- Releases using a configured secrets provider now authorize that provider as
  the first release preflight phase, making 1Password approval prompts appear
  before slower checks can consume operator attention.

## [1.2.10] - 2026-07-30

- TAG: [v1.2.10][1.2.10t]
- COVERAGE: 94.00% -- 3698/3934 lines in 27 files
- BRANCH COVERAGE: 76.24% -- 1409/1848 branches in 27 files
- 28.01% documented

### Fixed

- Shared-root changelog release phases now collect coverage from the family root
  bundle, preserving aggregate monorepo coverage stats while keeping
  `kettle-changelog` execution inside a member gem.

## [1.2.9] - 2026-07-30

- TAG: [v1.2.9][1.2.9t]
- COVERAGE: 94.00% -- 3698/3934 lines in 27 files
- BRANCH COVERAGE: 76.24% -- 1409/1848 branches in 27 files
- 28.01% documented

### Fixed

- Shared-root changelog release phases now run `kettle-changelog` inside the
  member gem that owns the configured shared version file, while passing the
  root changelog path explicitly.

## [1.2.8] - 2026-07-29

- TAG: [v1.2.8][1.2.8t]
- COVERAGE: 93.98% -- 3652/3886 lines in 27 files
- BRANCH COVERAGE: 76.43% -- 1394/1824 branches in 27 files
- 28.01% documented

### Fixed

- Monorepo `kettle-family template` now runs local `kettle-jem` through its
  checked-out `exe/kettle-jem` when `STRUCTUREDMERGE_DEV` points at a local
  stack, avoiding transient RubyGems executable wrapper failures during highly
  parallel templating.
- Deferred monorepo template commits now hold the same shared Git operation lock
  passed to `kettle-jem`, preventing `.git/index.lock` races with member
  templating Git preflight checks.
- `kettle-family bup` and `bupb` now disable family local-path envs even when
  `release.env` already sets those keys to false, avoiding leaked monorepo roots
  such as `STRUCTUREDMERGE_DEV=/path/to/family/root` during bundle updates.
- Family local-path env injection now defaults to `members_root` when no
  explicit `family.local_path_root` is configured, matching monorepo families
  whose sibling gems live under a subdirectory such as `gems/`.

## [1.2.7] - 2026-07-29

- TAG: [v1.2.7][1.2.7t]
- COVERAGE: 93.98% -- 3650/3884 lines in 27 files
- BRANCH COVERAGE: 76.43% -- 1394/1824 branches in 27 files
- 28.01% documented

### Fixed

- `kettle-family bup`, `bupb`, and release lockfile handling now treat truthy
  `*_DEV` and `*_LOCAL` environment values as local path dependency mode, so
  family local path envs such as `STRUCTUREDMERGE_DEV=true` are disabled for
  release-style bundle refreshes.

## [1.2.6] - 2026-07-29

- TAG: [v1.2.6][1.2.6t]
- COVERAGE: 94.00% -- 3649/3882 lines in 27 files
- BRANCH COVERAGE: 76.43% -- 1391/1820 branches in 27 files
- 28.01% documented

## [1.2.5] - 2026-07-29

- TAG: [v1.2.5][1.2.5t]
- COVERAGE: 94.00% -- 3649/3882 lines in 27 files
- BRANCH COVERAGE: 76.43% -- 1391/1820 branches in 27 files
- 28.01% documented

### Fixed

- `kettle-family template` now defers `kettle-jem` bootstrap commits for
  executed monorepo templating and runs a serialized member-scoped
  `commit_template` phase, avoiding parallel `.git/index.lock` races when many
  members share one Git repository.

- kettle-jem-template-20260730-001 - Gemspec package file enumeration now runs
  relative to the gemspec directory, so packaged template assets are included
  even when the gemspec is loaded from another working directory.

## [1.2.4] - 2026-07-29

- TAG: [v1.2.4][1.2.4t]
- COVERAGE: 93.92% -- 3629/3864 lines in 27 files
- BRANCH COVERAGE: 76.22% -- 1378/1808 branches in 27 files
- 28.01% documented

### Added

### Fixed

- Family release changelog phases now pass `--yes` to configured
  `kettle-changelog` commands by default, matching child `kettle-release`
  behavior and keeping publish runs non-interactive unless `--no-accept` is
  used.

- kettle-jem-template-20260728-004 - Generated dep-heads workflows now use the
  setup-ruby Bundler install path for direct appraisal Gemfiles, avoiding rv
  lockfile parser failures on Git and path dependencies.
- kettle-jem-template-20260728-005 - VersionGem bootstrap now creates the
  missing canonical version spec when a project only has shim namespace version
  specs.
- kettle-jem-template-20260729-002 - VersionGem bootstrap now preserves
  and templates dedicated `version_gem.rb` entrypoints even when the gemspec
  dependency is intentionally omitted, and generated anonymous-loader specs
  cover both `version.rb` and `version_gem.rb`.

## [1.2.3] - 2026-07-28

- TAG: [v1.2.3][1.2.3t]
- COVERAGE: 93.83% -- 3617/3855 lines in 27 files
- BRANCH COVERAGE: 76.18% -- 1369/1797 branches in 27 files
- 28.01% documented

### Fixed

- `kettle-family template` now removes Bundler-reported stale CHECKSUMS entries
  and retries pre-template lockfile normalization, allowing templating to
  recover from local pre-release checksum drift.
- `kettle-family template` now includes locked template bootstrap gems such as
  `nomono` and `kettle-dev` in pre-template lockfile normalization so legacy
  members can boot current `kettle-jem` preparation before their generated
  templating gemfiles have been refreshed.
- `kettle-family template` now uses `bundle install` for pre-template lockfile
  preparation when a member has no `Gemfile.lock`, instead of running a
  `bundle update` command before the bundle exists.

## [1.2.2] - 2026-07-28

- TAG: [v1.2.2][1.2.2t]
- COVERAGE: 93.87% -- 3569/3802 lines in 27 files
- BRANCH COVERAGE: 76.29% -- 1345/1763 branches in 27 files
- 28.10% documented

### Fixed

- `kettle-family template` now runs the `kettle-jem prepare` phase through the
  same member bundle shape as `kettle-jem install`, so local template-stack
  overrides are honored during preparation.
- Failed template preparation event streams are now summarized instead of being
  dumped raw into the final text report.

## [1.2.1] - 2026-07-28

- TAG: [v1.2.1][1.2.1t]
- COVERAGE: 93.86% -- 3561/3794 lines in 27 files
- BRANCH COVERAGE: 76.24% -- 1341/1759 branches in 27 files
- 28.10% documented

### Fixed

- `kettle-family reset Gemfile.lock` now launches `kettle-reset` outside each
  member bundle, so it can repair lockfiles that reference uninstalled
  unreleased dependency versions.

## [1.2.0] - 2026-07-27

- TAG: [v1.2.0][1.2.0t]
- COVERAGE: 93.85% -- 3557/3790 lines in 27 files
- BRANCH COVERAGE: 76.15% -- 1338/1757 branches in 27 files
- 28.20% documented

### Added

- `kettle-family reset Gemfile.lock` now resets selected member lockfiles with
  local sibling paths disabled and repairs missing checksum entries by updating
  the affected released gems.

- `kettle-family release` can now use an opt-in `1password` release secrets
  provider to load the gem signing passphrase and RubyGems MFA OTP from the
  local `op` CLI during executed publish flows.

- `kettle-family clean-unreleased` now scans installed versions of selected
  family gems and can uninstall local versions newer than each gem's latest
  released version, helping recover from failed local release attempts that
  leave unpublished gems installed.

- kettle-jem-template-20260726-001 - Projects now include YARD lint
  configuration and documentation dependencies so documentation issues fail
  before generated docs are refreshed.

- kettle-jem-template-20260727-001 - Spec harness documentation now lists the
  RSpec helpers provided by `kettle-test`.

### Changed

- Templating and release progress rows now show a scheduled family-step counter
  and per-member elapsed timer, making parallel family runs easier to scan.

- `kettle-family reset Gemfile.lock` now delegates to each member's
  `kettle-reset release-lockfiles`, keeping `Gemfile.lock` and
  `Appraisal.root.gemfile.lock` reset semantics aligned with `kettle-release`.

- Explicit `members.roots` lists now remain open to member discovery by default:
  newly discovered gems are included in family operations and reported as
  unlisted until the config is updated. Set `members.discover: false` to operate
  only on configured members.
- The `kettle-family` executable startup header is now shown only when
  `--verbose` is passed; `-v` and `--version` still print just the executable
  version and exit.
- README release guidance now documents release secrets provider overrides,
  release-state columns, default `--only` filters, JSON reports, and
  unreleased-gem cleanup recovery.
- Release secrets now use the shared `kettle-dev` provider implementation;
  family publish runs cache the signing passphrase once and let child
  `kettle-release` processes fetch RubyGems OTP values directly.
- Family publish runs now pass `--yes` to child `kettle-release` commands by
  default, so release-owned confirmation prompts are approved explicitly instead
  of being answered by terminal prompt detection.

- GitHub workflows now use the setup-ruby-flash revision that supports
  appraisal-only setup without installing the main Gemfile bundle.

- kettle-jem-template-20260728-001 - Generated Ruby workflows now use clearer
  setup-ruby-flash planning and can prepare appraisal-only jobs without
  installing the main Gemfile bundle.

### Fixed

- RuboCop Gradual now ignores gems installed under `gemfiles/vendor/bundle`,
  preventing vendored dependency source from being treated as project lint debt.

- Family releases now pass configured 1Password CLI paths through to child
  `kettle-release` processes and derive direct secret handoff from normalized
  provider config instead of parsing equivalent command-line spellings.

- Family release secrets now preserve `Kettle::Family::Error` failures when the
  shared `kettle-dev` provider reports 1Password lookup errors.

- Template summaries now count unique changed files from kettle-jem event
  streams instead of adding duplicate per-phase summary counts.
- Family release lockfile refreshes now disable the generated local-path
  toggles used by member Gemfiles, reject lockfile refreshes that still write
  path sources, and re-normalize lockfiles before family-managed release pushes.

- kettle-jem-template-20260726-002 - Generated version files now document their
  version namespace and constants, reducing warning-only YARD lint output.

- kettle-jem-template-20260726-003 - Coverage upload steps now treat Coveralls,
  QLTY, and Codecov as optional, so provider outages do not fail CI when local
  coverage thresholds still pass.

- kettle-jem-template-20260728-002 - Generated RuboCop configs now ignore the
  same `gemfiles/vendor/bundle` tree as `.gitignore`, so vendored dependency
  installs are not reported as project lint debt.

## [1.1.9] - 2026-07-25

- TAG: [v1.1.9][1.1.9t]
- COVERAGE: 95.23% -- 3197/3357 lines in 25 files
- BRANCH COVERAGE: 77.20% -- 1192/1544 branches in 25 files
- 28.16% documented

### Added

- `kettle-family state` now marks mismatched GitHub release tags and reports
  kettle-jem transfer changelog replay lag in a `T📰` column.

### Changed

- Bare `kettle-family bump` now defaults to `--only bump`, and bare
  `kettle-family release` now defaults to `--only pending`.

- kettle-jem-template-20260725-002 - Generated gemspec templates now include
  `anonymous_loader` as a development dependency, and version specs use it to
  execute generated `version.rb` files for coverage without redefining package
  constants. Managed version specs are removed when `version_gem` is disabled
  or incompatible with the project's runtime Ruby floor.

### Fixed

- Monorepo templating now passes a shared Git operation lock to `kettle-jem`,
  allowing template workers to serialize repo-wide Git config/index mutations
  instead of only bootstrap commits.

## [1.1.8] - 2026-07-25

- TAG: [v1.1.8][1.1.8t]
- COVERAGE: 95.48% -- 3147/3296 lines in 25 files
- BRANCH COVERAGE: 77.42% -- 1169/1510 branches in 25 files
- 28.26% documented

### Added

- `kettle-family state` now reports the latest GitHub release tag in a `GH.rel`
  column next to the local, changelog, and RubyGems version columns.

## [1.1.7] - 2026-07-25

- TAG: [v1.1.7][1.1.7t]
- COVERAGE: 95.52% -- 3113/3259 lines in 25 files
- BRANCH COVERAGE: 77.50% -- 1147/1480 branches in 25 files
- 28.26% documented

### Fixed

- Release and template orchestration now consume NDJSON event lines even when
  progress rendering is disabled, preventing raw `--events` payloads from
  leaking into interactive terminal output.
- TTY workflow progress now clamps member status text and summarizes structured
  diagnostics, preventing long event payloads from wrapping rows and corrupting
  multi-member progress displays.
- Automated lockfile, bundle-update, and workflow-pin commits now use the
  gitmoji grapheme accepted by generated commit hooks.

## [1.1.6] - 2026-07-25

- TAG: [v1.1.6][1.1.6t]
- COVERAGE: 95.19% -- 3084/3240 lines in 25 files
- BRANCH COVERAGE: 76.80% -- 1132/1474 branches in 25 files
- 28.68% documented

### Fixed

- Release summaries now count only members that reached a release terminal
  phase as succeeded, so dependency-floor side effects do not appear as
  published gems after an earlier failure.
- Dependency-floor lockfile refresh now uses checksum-aware Bundler locking
  (`bundle lock --update ... --add-checksums`) before validating just-published
  sibling floors, so missing or empty checksum entries still retry and fail
  instead of being accepted.
- Interactive release commands now suppress consumed `kettle-release --events`
  NDJSON lines from terminal output while keeping them captured for progress and
  failure summaries.

### Changed

## [1.1.5] - 2026-07-25

- TAG: [v1.1.5][1.1.5t]
- COVERAGE: 94.64% -- 3021/3192 lines in 25 files
- BRANCH COVERAGE: 76.45% -- 1110/1452 branches in 25 files
- 28.68% documented

### Added

- Release orchestration now passes `--events` through to `kettle-release` and
  maps release NDJSON events into the family progress display.

### Changed

- kettle-jem-template-initial - Initial templating by kettle-jem.

### Fixed

- Failed release command reports now summarize release NDJSON diagnostics and
  final status instead of dumping the raw event stream into the human report.

## [1.1.4] - 2026-07-24

- TAG: [v1.1.4][1.1.4t]
- COVERAGE: 94.56% -- 2972/3143 lines in 25 files
- BRANCH COVERAGE: 76.69% -- 1076/1403 branches in 25 files
- 28.68% documented

### Fixed

- Dependency floor propagation after a sibling release now retries
  `bundle update <released-gem>` before committing floor changes, so dependents
  wait for Bundler to install the just-published gem and write valid lockfile
  checksums.

## [1.1.3] - 2026-07-23

- TAG: [v1.1.3][1.1.3t]
- COVERAGE: 94.44% -- 2987/3163 lines in 25 files
- BRANCH COVERAGE: 76.40% -- 1078/1411 branches in 25 files
- 28.68% documented

### Fixed

- No-config single-member templating no longer injects a synthetic family-local
  path environment pointing at the member root.
- Template and release progress now keep each member locked to its own TTY row
  while parallel workers report events out of order.

## [1.1.2] - 2026-07-23

- TAG: [v1.1.2][1.1.2t]
- COVERAGE: 94.42% -- 2961/3136 lines in 25 files
- BRANCH COVERAGE: 76.31% -- 1060/1389 branches in 25 files
- 28.68% documented

### Fixed

- Release workflows now automatically normalize `Gemfile.lock` before readiness
  when a selected member lockfile contains local path remotes.
- `bump` summaries now list successfully bumped members instead of reporting
  `succeeded: none`.

## [1.1.1] - 2026-07-23

- TAG: [v1.1.1][1.1.1t]
- COVERAGE: 94.41% -- 2954/3129 lines in 25 files
- BRANCH COVERAGE: 76.28% -- 1058/1387 branches in 25 files
- 28.68% documented

### Fixed

- `bup` / `bupb` now run bundle updates with local sibling path environments
  disabled and refuse to auto-commit lockfiles containing local path remotes.

## [1.1.0] - 2026-07-23

- TAG: [v1.1.0][1.1.0t]
- COVERAGE: 94.37% -- 2934/3109 lines in 25 files
- BRANCH COVERAGE: 76.29% -- 1049/1375 branches in 25 files
- 28.68% documented

### Changed

- `kettle-family state` now includes a `bump` boolean column, documents the
  boolean release-state columns above the table, and accepts `--only bump` to
  select members with unreleased changes whose `V.rb` still matches `V.rel`.
- `--only` release-state filters now accept the short table column names
  `unrel`, `prep`, and `pend` in addition to `unreleased`, `prepared`, and
  `pending`.
- The `kettle-family` executable now supports `-v` / `--version` and prints a
  standard startup header on normal runs.
- Template and release workflows now use `tty-progressbar`-backed multi-line
  member progress in normal TTY output, with kettle-jem NDJSON marks rendered
  as a fixed-width sliding event tape instead of dots or raw event dumps.

## [1.0.6] - 2026-07-23

- TAG: [v1.0.6][1.0.6t]
- COVERAGE: 94.43% -- 2781/2945 lines in 24 files
- BRANCH COVERAGE: 76.66% -- 982/1281 branches in 24 files
- 29.23% documented

### Fixed

- Monorepo templating now passes a shared `kettle-jem` git commit lock so
  parallel member templating no longer races while updating `HEAD`.

## [1.0.5] - 2026-07-23

- TAG: [v1.0.5][1.0.5t]
- COVERAGE: 94.41% -- 2772/2936 lines in 24 files
- BRANCH COVERAGE: 76.59% -- 978/1277 branches in 24 files
- 29.23% documented

### Fixed

- Family releases now retry `bundle update` for dependent members after
  wave-aware dependency floor bumps, and reject empty lockfile checksum entries
  for the just-published gems, so a registry version endpoint becoming visible
  before Bundler's dependency index no longer breaks the next publish.
- Failed interactive release results now summarize streamed command output
  instead of replaying the full child-process transcript in the final report.
- `kettle-family state` now reports per-gem release-state rows for monorepos
  that use a shared root changelog, while still preferring member-local
  changelogs when present and retaining branch-stack release-state output.

## [1.0.4] - 2026-07-21

- TAG: [v1.0.4][1.0.4t]
- COVERAGE: 95.68% -- 2726/2849 lines in 24 files
- BRANCH COVERAGE: 77.97% -- 952/1221 branches in 24 files
- 28.68% documented

### Fixed

- `kettle-family release --publish` now skips already-published members with no
  unreleased changes even when post-release commits leave HEAD ahead of the
  release tag, allowing later pending members to continue.

## [1.0.3] - 2026-07-21

- TAG: [v1.0.3][1.0.3t]
- COVERAGE: 95.61% -- 2724/2849 lines in 24 files
- BRANCH COVERAGE: 77.97% -- 952/1221 branches in 24 files
- 28.68% documented

### Changed

- `kettle-family release-state` text tables now use compact column headings and
  truncate checkout branch names to 10 characters.

### Fixed

- `kettle-family release` now builds release waves from gemspec development
  dependencies and literal Gemfile dependencies, including dependencies in
  modular Gemfiles loaded with `eval_gemfile`, so development-tooling releases
  unblock dependent member releases before the next wave starts.

- `kettle-family bump` now rewrites exact family dependency pins according to
  release-wave order, so earlier members are not changed to require unreleased
  later member versions.

## [1.0.2] - 2026-07-21

- TAG: [v1.0.2][1.0.2t]
- COVERAGE: 95.51% -- 2637/2761 lines in 23 files
- BRANCH COVERAGE: 77.98% -- 928/1190 branches in 23 files
- 28.63% documented

### Added

- `kettle-family template` now passes family-level `readme.corporate_sponsors`
  config into member `kettle-jem` runs for template-managed README sponsor logos.
- `kettle-family state` is now an alias for `kettle-family release-state`.
- `kettle-family sync` now fetches the remote default branch, rebases the local
  default branch onto it, then rebases the original checked-out branch onto the
  updated local default branch.

### Changed

- `kettle-family release-state` now reports the checked-out branch and displays
  release distance as local/remote ahead and behind counts.
- kettle-jem-template-20260720-002 - Generated development Gemfiles now use the
  released `tree_sitter_language_pack` gem 1.13.3 or newer by default.
- kettle-jem-template-20260720-003 - Generated StructuredMerge Git diff driver
  config now uses the installed `smorg-rb` Ruby driver name.
- kettle-jem-template-20260720-004 - Generated multi-engine workflow files now
  omit JRuby and TruffleRuby jobs when project config declares MRI-only engines.
- kettle-jem-template-20260720-005 - Generated README Support & Community rows
  now include a RubyForum help badge.

### Fixed

- Default member discovery now excludes benchmark fixture gemspecs so benchmark
  projects are not treated as install/template/release family members.
- `kettle-family template` now keeps non-verbose `kettle-jem --events` progress
  compact and omits raw NDJSON event streams from failed text reports.
- Generated HEAD and runtime dependency HEAD CI workflows no longer include
  JRuby or TruffleRuby jobs for this MRI-only gem.

## [1.0.1] - 2026-07-20

- TAG: [v1.0.1][1.0.1t]
- COVERAGE: 95.44% -- 2534/2655 lines in 23 files
- BRANCH COVERAGE: 77.89% -- 877/1126 branches in 23 files
- 29.10% documented

### Added

- `kettle-family release-state` now includes an `ahead` column counting commits
  from the latest release tag to the local default branch when available.
- `kettle-family release` now accepts `--skip-remotes` and forwards the
  comma-separated remote skip list to member `kettle-release` runs.
- `kettle-family --only` now accepts release-state tokens `unreleased`,
  `prepared`, and `pending`; multiple tokens are combined with logical AND.
- `kettle-family template` now accepts `--verbose` and forwards verbose mode to
  member `kettle-jem` runs instead of forcing quiet JSON output.

- `kettle-family template` now runs `kettle-jem prepare` before full templating
  for Kettle Jem-powered members so templating-only dependency bootstraps, such
  as parser packages, are available before the full template command loads.

- `kettle-family template` now uses `kettle-jem --events` as its default
  templating interface, including verbose and single-job runs, and streams
  newline-delimited JSON template phase, recipe, post-apply, command-step,
  diagnostic, and summary events as member-prefixed progress lines.

### Deprecated

- `kettle-family bump-version` is now deprecated in favor of `kettle-family bump`.

### Fixed

- The templating prepare phase now disables only the implicit family local path
  environment variable unless it was explicitly provided, avoiding stale local
  Gemfile activation failures before the prepare payload can refresh generated
  modular Gemfiles.
- The templating prepare phase now runs outside each member's Bundler context so
  it can repair stale generated Gemfiles before Bundler evaluates them.

- `kettle-family` template preparation now handles custom non-`kettle-jem`
  template commands without treating no-op dependency preparation as failure.
- `kettle-family release-state` now counts `ahead` from the release tag to the
  checked-out member `HEAD`.
- Generated docs now retain the YARD `_index.html` content wrapper after
  regeneration with the shared YARD postprocessing stack.

## [1.0.0] - 2026-07-17

- TAG: [v1.0.0][1.0.0t]
- COVERAGE: 95.22% -- 2370/2489 lines in 23 files
- BRANCH COVERAGE: 76.87% -- 801/1042 branches in 23 files
- 29.29% documented

### Added

- `kettle-family release` now accepts `--ci-workflows` and forwards the
  comma-separated workflow subset to member `kettle-release` runs.

### Changed

- Promoted the gems that provide built-in `kettle-family` workflow commands to
  runtime dependencies: `kettle-dev` for release/changelog/SHA-pin/version
  tooling and `kettle-test` for test runs.
- Moved the `kettle-jem` templating provider to the templating Gemfile while
  the next `kettle-jem` release depends on unreleased `kettle-family` fixes.
- Raised the runtime Ruby floor to 4.0.0.

- kettle-jem-template-20260716-002 - Generated gemspec manifests now ship fewer
  repository-only files by default to reduce downstream distro packaging churn.

### Fixed

- Root-mode family changelog release commands now pass the configured family
  name to `kettle-changelog`, allowing shared root changelogs to run from
  repositories that do not have a root gemspec.
- `kettle-family bump-version` now recognizes exact same-version family
  dependencies written as `= #{spec.version}` instead of failing with a
  misleading ambiguous dependency error.
- `kettle-family release --ci-workflows` now validates workflow names before
  forwarding them to shell-backed `kettle-release` commands.

## [0.2.7] - 2026-07-15

- TAG: [v0.2.7][0.2.7t]
- COVERAGE: 95.20% -- 2342/2460 lines in 23 files
- BRANCH COVERAGE: 76.92% -- 780/1014 branches in 23 files
- 29.29% documented

### Fixed

- Family release now waits for just-published prerequisite family gems to appear
  in the gem server registry before continuing dependent lockfile normalization
  and release steps.

## [0.2.6] - 2026-07-14

- TAG: [v0.2.6][0.2.6t]
- COVERAGE: 95.14% -- 2311/2429 lines in 23 files
- BRANCH COVERAGE: 76.75% -- 769/1002 branches in 23 files
- 29.54% documented

### Fixed

- Command runner child processes now use a per-child unbundled environment
  instead of mutating global `ENV`, avoiding threaded release crashes on
  TruffleRuby.
- Family release commands no longer receive the implicit family local path
  environment variable by default, preventing `kettle-release` from committing
  sibling path sources into release lockfiles.

## [0.2.5] - 2026-07-11

- TAG: [v0.2.5][0.2.5t]
- COVERAGE: 95.22% -- 2309/2425 lines in 23 files
- BRANCH COVERAGE: 76.75% -- 766/998 branches in 23 files
- 29.54% documented

### Added

- Family workflows now inject a derived local family path environment variable
  by default, such as `RUBY_OAUTH_DEV=/path/to/ruby-oauth`, so in-flight family
  members can resolve unreleased sibling gems during orchestration.
- Family configs now expose `pre_release.image_url_skip_patterns` and pass the
  active config path to release commands so `kettle-pre-release` can skip
  project-specific volatile image URLs.
- `kettle-family release --skip-bundle-audit` now forwards
  `--skip-bundle-audit` and `KETTLE_DEV_SKIP_BUNDLE_AUDIT=true` to downstream
  `kettle-release` commands.

### Changed

- `require "kettle/family"` no longer loads `version_gem` by default; require
  `kettle/family/version_gem` for the optional `VersionGem::Basic` extension.
- Release lockfile normalization now forces configured local path environment
  variables off after caller overrides so release locks are cleaned
  deterministically.

## [0.2.4] - 2026-07-04

- TAG: [v0.2.4][0.2.4t]
- COVERAGE: 95.33% -- 2288/2400 lines in 22 files
- BRANCH COVERAGE: 76.42% -- 752/984 branches in 22 files
- 30.04% documented

### Added

- Family releases now raise downstream family dependency floors after each
  member release by default, with `--no-auto-floors` and
  `release.auto_dependency_floors: false` opt-outs.

## [0.2.3] - 2026-07-03

- TAG: [v0.2.3][0.2.3t]
- COVERAGE: 95.51% -- 2210/2314 lines in 21 files
- BRANCH COVERAGE: 76.41% -- 716/937 branches in 21 files
- 29.82% documented

### Fixed

- Root-configured member branch target commands now rediscover the checked-out
  member repository before version bumping, preventing old release lines from
  being bumped to the current branch's version.

## [0.2.2] - 2026-07-02

- TAG: [v0.2.2][0.2.2t]
- COVERAGE: 95.54% -- 2205/2308 lines in 21 files
- BRANCH COVERAGE: 76.53% -- 714/933 branches in 21 files
- 29.82% documented

### Fixed

- Branch-target workflows now fail before doing member work when a dirty
  worktree would block `git checkout` for configured release target branches.

## [0.2.1] - 2026-07-02

- TAG: [v0.2.1][0.2.1t]
- COVERAGE: 95.45% -- 2180/2284 lines in 21 files
- BRANCH COVERAGE: 76.39% -- 702/919 branches in 21 files
- 29.96% documented

## [0.2.0] - 2026-07-02

- TAG: [v0.2.0][0.2.0t]
- COVERAGE: 95.56% -- 2173/2274 lines in 21 files
- BRANCH COVERAGE: 76.50% -- 700/915 branches in 21 files
- 29.96% documented

### Changed

- `kettle-family bump-version` now delegates per-member version file,
  gemspec-version, and relative bump target handling to `kettle-dev`'s shared
  `kettle-bump` engine, leaving `kettle-family` responsible only for
  family-specific dependency pin updates and reporting.
- `kettle-dev` is now a runtime dependency because `kettle-family` reuses its
  version bump engine directly.
- Runtime dependency `kettle-dev` now requires 2.3.0 or newer.

### Fixed

- `kettle-family release --execute --publish` now skips already-published
  members whose release-state reports no pending release, even when current
  `HEAD` no longer matches the release tag.
- `kettle-family bump-version` now prefers `lib/<gem_name>/version.rb` over
  alphabetically earlier compatibility namespace version files when discovering
  each member's editable version file.

## [0.1.32] - 2026-07-01

- TAG: [v0.1.32][0.1.32t]
- COVERAGE: 95.46% -- 2227/2333 lines in 21 files
- BRANCH COVERAGE: 75.96% -- 714/940 branches in 21 files
- 29.82% documented

### Added

- `kettle-family` now supports `--exclude` anywhere member selection is
  available, selecting all members except the comma-separated exclusions.
- `kettle-family` now uses command-specific option parsing and help powered by
  `command_kit`, keeping naked help focused on global options.

### Fixed

- `kettle-family` reports a final summary for every command, including selected
  release members left pending when parallel release execution stops after a
  failure.

- `kettle-family release --execute` runs release members sequentially on
  TruffleRuby to avoid a TruffleRuby 24.2 internal `ENV.replace` crash from
  `Bundler.with_unbundled_env` inside parallel release threads
  ([truffleruby/truffleruby#4352](https://github.com/truffleruby/truffleruby/issues/4352)).

## [0.1.31] - 2026-06-30

- TAG: [v0.1.31][0.1.31t]
- COVERAGE: 95.32% -- 1974/2071 lines in 21 files
- BRANCH COVERAGE: 75.73% -- 696/919 branches in 21 files
- 37.71% documented

### Added

- `kettle-family bex` runs `bundle exec COMMAND` across selected family members,
  preserving command arguments after `--` and committing member changes by default.

### Fixed

- Package configured license files in gem release file lists.
- `kettle-family release --publish` now fails instead of skipping when the
  selected member version is already published but local `HEAD` is not the
  matching release tag, preventing unreleased commits from being hidden by an
  already-published version number.

## [0.1.30] - 2026-06-29

- TAG: [v0.1.30][0.1.30t]
- COVERAGE: 95.32% -- 1934/2029 lines in 21 files
- BRANCH COVERAGE: 75.31% -- 674/895 branches in 21 files
- 37.71% documented

### Added

- Family root configs can now set `release.member_target_branches` to override
  branch-stack targets for specific members while leaving other member-local
  branch configs inherited.

## [0.1.29] - 2026-06-28

- TAG: [v0.1.29][0.1.29t]
- COVERAGE: 95.29% -- 1922/2017 lines in 21 files
- BRANCH COVERAGE: 75.14% -- 668/889 branches in 21 files
- 38.37% documented

### Added

- `kettle-family --only` now accepts comma-separated member names for subset
  workflows.
- Parallel `kettle-family release` output now includes derived release waves so
  dependency-safe release groups are visible.

### Fixed

- Parallel `kettle-family release` waves now stop assigning queued releases as
  soon as any member fails.

## [0.1.28] - 2026-06-28

- TAG: [v0.1.28][0.1.28t]
- COVERAGE: 95.24% -- 1899/1994 lines in 21 files
- BRANCH COVERAGE: 74.86% -- 658/879 branches in 21 files
- 38.37% documented

### Added

- `kettle-family --start-at MEMBER@BRANCH` now resumes member-local and family
  branch-stack workflows at a specific release target branch.

## [0.1.27] - 2026-06-28

- TAG: [v0.1.27][0.1.27t]
- COVERAGE: 95.13% -- 1854/1949 lines in 21 files
- BRANCH COVERAGE: 74.79% -- 638/853 branches in 21 files
- 38.60% documented

### Added

- Added `kettle-family bup [GEM]` for family-wide `bundle update --all` or
  targeted `bundle update GEM`, and `kettle-family bupb` for family-wide
  `bundle update --bundler`.

### Fixed

- `kettle-family bup` and `bupb` now commit bundle lockfile changes after a
  successful member update so branch-stack runs can continue to the next branch.

## [0.1.26] - 2026-06-27

- TAG: [v0.1.26][0.1.26t]
- COVERAGE: 95.08% -- 1836/1931 lines in 21 files
- BRANCH COVERAGE: 74.47% -- 627/842 branches in 21 files
- 38.60% documented

### Added

- `kettle-family release --skip-steps LIST` now passes `skip_steps=LIST`
  through to `kettle-release` commands for recovery releases.

## [0.1.25] - 2026-06-27

- TAG: [v0.1.25][0.1.25t]
- COVERAGE: 95.07% -- 1833/1928 lines in 21 files
- BRANCH COVERAGE: 74.40% -- 625/840 branches in 21 files
- 38.60% documented

### Fixed

- `kettle-family` now renders `env -u` unset options before environment
  assignments so quiet release commands run correctly through `mise exec`.

## [0.1.24] - 2026-06-27

- TAG: [v0.1.24][0.1.24t]
- COVERAGE: 95.07% -- 1831/1926 lines in 21 files
- BRANCH COVERAGE: 74.47% -- 627/842 branches in 21 files
- 38.60% documented

### Fixed

- `kettle-family release --env NAME_LOCAL=/path` now allows release readiness
  checks to use matching local source lockfile paths for recovery releases.
- Quiet template and release commands now unset Bundler/RubyGems debug
  environment variables whose presence enables resolver/debug output.

## [0.1.23] - 2026-06-27

- TAG: [v0.1.23][0.1.23t]
- COVERAGE: 95.02% -- 1813/1908 lines in 21 files
- BRANCH COVERAGE: 74.58% -- 619/830 branches in 21 files
- 38.60% documented

### Fixed

- `kettle-family release --env KEY=VALUE` now applies explicit environment
  overrides to release commands and release lockfile normalization.

## [0.1.22] - 2026-06-27

- TAG: [v0.1.22][0.1.22t]
- COVERAGE: 95.01% -- 1808/1903 lines in 21 files
- BRANCH COVERAGE: 74.58% -- 619/830 branches in 21 files
- 38.60% documented

### Fixed

- `kettle-family template` now preserves template environment overrides during
  lockfile normalization so local path families remain active.
- `kettle-family release` now suppresses inherited Bundler/debug verbosity for
  member release commands unless `--debug` is enabled.

## [0.1.21] - 2026-06-26

- TAG: [v0.1.21][0.1.21t]
- COVERAGE: 95.01% -- 1807/1902 lines in 21 files
- BRANCH COVERAGE: 74.52% -- 617/828 branches in 21 files
- 38.60% documented

### Changed

- Local path environment suppression now uses `TSLP_DEV` for
  `tree_sitter_language_pack` overrides instead of
  `TREE_SITTER_LANGUAGE_PACK_DEV`.

### Fixed

- Release failure reports now suggest rerunning the full executed release command,
  preserving publish mode, instead of a `--start-at` hint that can skip
  unreleased siblings from a failed parallel wave.

## [0.1.20] - 2026-06-26

- TAG: [v0.1.20][0.1.20t]
- COVERAGE: 94.99% -- 1802/1897 lines in 21 files
- BRANCH COVERAGE: 74.39% -- 613/824 branches in 21 files
- 38.60% documented

### Added

- `kettle-family template --execute` now runs member templating in parallel by
  default, with `--jobs` and `template.jobs` controls plus compact live progress
  and changed-file summaries.
- `kettle-family release --execute` now runs dependency-safe member release
  waves in parallel for distinct Git worktrees, coordinating concurrent
  RubyGems MFA prompts.
- `kettle-family install --execute` now installs independent local gems in
  dependency-safe waves, using `--jobs` for parallelism.

### Changed

- Family templating now invokes `kettle-jem` in quiet JSON mode and suppresses
  noisy Bundler/debug environment by default, overriding inherited debug
  variables unless `--debug` is passed.

### Fixed

- Parallel release MFA coordination now shares an entered OTP only with prompts
  already queued at submission time, shows the live queued prompt count as
  `N / Y` for the current release wave capacity, and asks again for later
  RubyGems OTP prompts.

## [0.1.19] - 2026-06-25

- TAG: [v0.1.19][0.1.19t]
- COVERAGE: 94.74% -- 1531/1616 lines in 21 files
- BRANCH COVERAGE: 76.20% -- 538/706 branches in 21 files
- 39.63% documented

### Fixed

- Interactive release commands now leave RubyGems MFA/OTP prompts for the user
  instead of sending cached signing passphrases to the `Code:` prompt.
- Interactive command output is now normalized to UTF-8 before report rendering,
  avoiding encoding crashes when a release command fails after PTY output.

## [0.1.18] - 2026-06-25

- TAG: [v0.1.18][0.1.18t]
- COVERAGE: 94.72% -- 1524/1609 lines in 21 files
- BRANCH COVERAGE: 76.14% -- 536/704 branches in 21 files
- 39.63% documented

### Added

- `kettle-family release` now accepts `--accept` / `--no-accept` to control
  whether interactive confirmation prompts are answered automatically.

### Fixed

- Interactive release commands now answer `[y/N]` confirmation prompts before
  writing cached PEM passphrases, preventing confirmation prompts from consuming
  the signing password as input.

## [0.1.17] - 2026-06-25

- TAG: [v0.1.17][0.1.17t]
- COVERAGE: 94.67% -- 1510/1595 lines in 21 files
- BRANCH COVERAGE: 76.00% -- 532/700 branches in 21 files
- 39.63% documented

### Added

- `kettle-family push`, `kettle-family pull`, and `kettle-family up` now plan
  or execute family-wide git synchronization commands.
- `kettle-family gha-sha-pins` now plans or executes
  `kettle-gha-sha-pins` across family members, including branch stacks that
  include `main`.
- `kettle-family bump-version` now accepts the same relative bump targets as
  `kettle-bump` (`major`, `minor`, `patch`, and `pre`) and applies them per
  member from each member's current version.
- Text output from `kettle-family` now starts with the loaded `kettle-family`
  version so local runs show which executable is active.

### Fixed

- Branch-stack commands now allow `main` as a configured branch target for
  workflows like templating while excluding it from install and release
  traversals.
- `kettle-family bump-version` now leaves non-exact family dependency
  requirements unchanged instead of rejecting them as ambiguous, allowing
  families with loose inter-gem constraints to use relative version bumps.
- `kettle-family bump-version --execute` now reports actual writes as
  `updated`, includes each member's `current -> target` version change, commits
  version bump edits, and uses member-local branch target stacks so branch
  traversal can continue safely.
- Text reports now indent each line of multi-line command output consistently.
- `kettle-family release-state` now recovers member-local branch-stack release
  configuration from another local branch when the current branch does not carry
  `.kettle-family.yml`, restoring branch-matrix output for branch-stack families.
- Branch `release-state` rows now report the latest released version from that
  branch's major line instead of the repository-wide latest tag.
- Member-local branch-stack configuration is now discovered through the same
  shared path for `install`, `bump-version`, `add-changelog`, workflow commands,
  and `release-state`, including configs that only exist on another local
  branch.
- Branch lane audits now run as part of `kettle-family check`, and
  `branch-lanes` is no longer advertised as a separate user-facing command.

## [0.1.11] - 2026-06-23

- TAG: [v0.1.11][0.1.11t]
- COVERAGE: 94.51% -- 1342/1420 lines in 20 files
- BRANCH COVERAGE: 76.59% -- 458/598 branches in 20 files
- 40.40% documented

### Fixed

- Release reports now label plain `release` as build-only mode and
  `release --publish` as publish mode, making it clear when the workflow will
  run `kettle-release`.
- Branch-stack release workflows now reuse the cached gem signing password in
  member-local child workflows, avoiding a second signing prompt for the same
  family run.
- Release workflows now cache gem signing passwords for signed build commands,
  even when publishing is not enabled.
- Release workflows now normalize configured lockfiles before readiness checks
  with local path dependency environment variables disabled, then commit any
  resulting lockfile changes.

## [0.1.10] - 2026-06-23

- TAG: [v0.1.10][0.1.10t]
- COVERAGE: 94.34% -- 1300/1378 lines in 20 files
- BRANCH COVERAGE: 75.92% -- 432/569 branches in 20 files
- 40.14% documented

### Fixed

- Workflow commands now honor member-local `.kettle-family.yml` release target
  branches when the active family root has no branch stack, and reports list
  those member-local branch targets.

## [0.1.9] - 2026-06-23

- TAG: [v0.1.9][0.1.9t]
- COVERAGE: 94.43% -- 1255/1329 lines in 20 files
- BRANCH COVERAGE: 76.45% -- 409/535 branches in 20 files
- 39.73% documented

### Fixed

- Member workflow commands now run with the parent Bundler environment removed,
  so `bundle exec` inside a member uses that member's lockfile instead of
  pre-activated gems from the `kettle-family` process.
- CLI parsing now rejects stray positional arguments after options, catching
  missing repeated `--env` flags instead of silently ignoring environment
  overrides.

## [0.1.8] - 2026-06-23

- TAG: [v0.1.8][0.1.8t]
- COVERAGE: 94.48% -- 1250/1323 lines in 20 files
- BRANCH COVERAGE: 76.46% -- 406/531 branches in 20 files
- 39.73% documented

### Fixed

- `kettle-family release-state` now honors member-local `.kettle-family.yml`
  release target branches when the active family root has no branch stack,
  allowing mixed sibling workspaces to report stacked gems correctly.

## [0.1.7] - 2026-06-22

- TAG: [v0.1.7][0.1.7t]
- COVERAGE: 94.50% -- 1236/1308 lines in 20 files
- BRANCH COVERAGE: 76.49% -- 397/519 branches in 20 files
- 39.73% documented

### Added

- Added `kettle-family add-changelog` to pass one unreleased changelog entry to
  each selected member via the absolute installed `kettle-changelog`, including
  configured branch-lane traversal, so member binstubs cannot shadow it. Branch
  lane runs commit each member changelog update before checking out the next
  branch.

- Added support for JRuby 10.1 and TruffleRuby 34.0.

### Changed

- Retemplated project metadata and CI/development automation with `kettle-jem` v7.0.0.

### Fixed

- Corrected OpenCollective funding metadata to use the `kettle-dev` collective.
- Commands now traverse configured release target branches, matching release
  branch-lane behavior for gems with per-series branches, and `kettle-family
  template` commits post-template lockfile normalization changes before moving
  to the next branch.
- Family dependency ordering now ignores development dependencies, preventing
  false cycles between gems that only reference each other in test or release
  tooling.
- `kettle-family template` can bootstrap legacy members that do not yet have
  generated templating bundle wiring, and member command execution now respects
  `.tool-versions` mise configuration files.

## [0.1.6] - 2026-06-18

- TAG: [v0.1.6][0.1.6t]
- COVERAGE: 94.12% -- 1169/1242 lines in 20 files
- BRANCH COVERAGE: 76.97% -- 361/469 branches in 20 files
- 39.73% documented

### Changed

- `kettle-family template` now lets each member `kettle-jem` run create its own
  templating commit by default; use `--no-commit` to pass `--skip-commit` to
  member templating commands.

### Added

- Added `--env KEY=VALUE` workflow overrides so `kettle-family` commands can
  run a session with explicit environment values after member `mise.toml`
  defaults have loaded.

## [0.1.5] - 2026-06-17

- TAG: [v0.1.5][0.1.5t]
- COVERAGE: 94.24% -- 1162/1233 lines in 20 files
- BRANCH COVERAGE: 77.32% -- 358/463 branches in 20 files
- 39.73% documented

### Added

- Added `kettle-family install` to build and install selected local family gems,
  including config-defined `install.local_dependencies` resolved relative to the
  `.kettle-family.yml` file.

### Changed

- Development dependency `kettle-dev` now requires 2.2.10 or newer.

## [0.1.4] - 2026-06-16

- TAG: [v0.1.4][0.1.4t]
- COVERAGE: 93.72% -- 1060/1131 lines in 19 files
- BRANCH COVERAGE: 76.12% -- 322/423 branches in 19 files
- 40.14% documented

### Added

- Added configurable readiness checks, root/shared changelog support, release
  environment overrides, and an optional family changelog release phase for
  monorepo gem families whose members share root release metadata.

### Fixed

- Fixed the Ruby 3.2 CI appraisal so root changelog release-state checks have
  Prism available.

## [0.1.3] - 2026-06-14

- TAG: [v0.1.3][0.1.3t]
- COVERAGE: 94.34% -- 917/972 lines in 19 files
- BRANCH COVERAGE: 78.36% -- 268/342 branches in 19 files
- 44.00% documented

### Changed

- Runtime dependency `kettle-dev` now requires 2.2.8 or newer.
- `kettle-family release-state` now expands configured
  `release.target_branches` and reports release state for each branch
  independently.

- Project licensing changed from MIT to AGPL-3.0-only.
- `kettle-family release-state` now invokes `kettle-changelog` from the active
  toolchain instead of depending on `kettle-dev` as a published runtime
  dependency.

### Fixed

- Fixed release-state checks to use the active `kettle-dev` API instead of each
  member's potentially stale bundle.
- Fixed default discovery excludes so top-level `vendor/`, `tmp/`, `spec/`, and
  `test/` directories are ignored.

### Added

- Added `kettle-family metadata` to report each family member's version, Ruby
  requirement, licenses, and authors.

## [0.1.2] - 2026-06-13

- TAG: [v0.1.2][0.1.2t]
- COVERAGE: 94.17% -- 840/892 lines in 19 files
- BRANCH COVERAGE: 78.06% -- 242/310 branches in 19 files
- 41.80% documented

## [0.1.1] - 2026-06-13

- TAG: [v0.1.1][0.1.1t]
- COVERAGE: 94.16% -- 838/890 lines in 19 files
- BRANCH COVERAGE: 77.92% -- 240/308 branches in 19 files
- 41.80% documented

### Added

- Added configurable member discovery excludes via `members.exclude` /
  `members.ignore`.
- Added `kettle-family release-state` to report changelog release state across
  family members using `kettle-changelog --release-state --json`.

### Changed

- Retemplated generated project files with `kettle-dev` >= 2.2.7.

### Fixed

- Member discovery now filters configured excludes and git-ignored paths before
  loading gemspecs, avoiding duplicate fixture/tmp gemspecs in recursive family
  roots.
- Member discovery now skips default `spec/` and `test/` fixture trees before
  loading gemspecs, avoiding fixture load failures in family roots.

## [0.1.0] - 2026-06-10

- TAG: [v0.1.0][0.1.0t]
- COVERAGE: 94.28% -- 742/787 lines in 17 files
- BRANCH COVERAGE: 78.25% -- 223/285 branches in 17 files
- 42.34% documented

### Added

- Added the initial `kettle-family` CLI discovery slice with config loading, gemspec discovery, dependency ordering, selection, and JSON reports.
- Added workflow command planning/execution, readiness checks, and failure resume hints for `check`, `test`, `lint`, and `docs`.
- Added the `template` workflow with kettle-jem command planning, template environment, lockfile normalization hooks, and explicit family commit safety.
- Added `bump-version VERSION` with Prism-backed version constant edits, exact family dependency pin updates, and check/dry-run/execute modes.
- Added the `release` workflow with readiness/changelog gates, build-only and publish modes, fixed-order planning, and explicit tag/push phases.
- Added sibling-repository discovery, branch lane mappings, and a read-only `branch-lanes` audit command for multi-branch release planning.
- Added `release.target_branches` config so a flat repository can release sequentially across configured branch targets.
- Added `kettle-family release` passthroughs for `kettle-release` resume/security options and automatic already-published skips for resumable family releases.
- Added explicit runtime dependency wiring for extracted stdlib gems used by the CLI.

### Fixed

- Updated generated project metadata links to use the migrated `kettle-dev`
  GitHub organization.
- Restored `docs/CNAME` so the generated documentation site keeps its custom domain.
- Corrected misspelled contact metadata to use `galtzo.com`.
- Fixed CI load failures on engines without compatible `pty` support by falling back to Open3 for interactive release commands.
- Fixed Ruby 3.2 version-bump support by loading Prism lazily and wiring the Prism gem only for MRI versions that need it.

[Unreleased]: https://github.com/kettle-dev/kettle-family/compare/v1.3.87...HEAD
[1.3.87]: https://github.com/kettle-dev/kettle-family/compare/v1.3.86...v1.3.87
[1.3.87t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.87
[1.3.86]: https://github.com/kettle-dev/kettle-family/compare/v1.3.85...v1.3.86
[1.3.86t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.86
[1.3.85]: https://github.com/kettle-dev/kettle-family/compare/v1.3.84...v1.3.85
[1.3.85t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.85
[1.3.84]: https://github.com/kettle-dev/kettle-family/compare/v1.3.83...v1.3.84
[1.3.84t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.84
[1.3.83]: https://github.com/kettle-dev/kettle-family/compare/v1.3.82...v1.3.83
[1.3.83t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.83
[1.3.82]: https://github.com/kettle-dev/kettle-family/compare/v1.3.81...v1.3.82
[1.3.82t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.82
[1.3.81]: https://github.com/kettle-dev/kettle-family/compare/v1.3.80...v1.3.81
[1.3.81t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.81
[1.3.80]: https://github.com/kettle-dev/kettle-family/compare/v1.3.79...v1.3.80
[1.3.80t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.80
[1.3.79]: https://github.com/kettle-dev/kettle-family/compare/v1.3.78...v1.3.79
[1.3.79t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.79
[1.3.78]: https://github.com/kettle-dev/kettle-family/compare/v1.3.77...v1.3.78
[1.3.78t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.78
[1.3.77]: https://github.com/kettle-dev/kettle-family/compare/v1.3.76...v1.3.77
[1.3.77t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.77
[1.3.76]: https://github.com/kettle-dev/kettle-family/compare/v1.3.75...v1.3.76
[1.3.76t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.76
[1.3.75]: https://github.com/kettle-dev/kettle-family/compare/v1.3.74...v1.3.75
[1.3.75t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.75
[1.3.74]: https://github.com/kettle-dev/kettle-family/compare/v1.3.73...v1.3.74
[1.3.74t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.74
[1.3.73]: https://github.com/kettle-dev/kettle-family/compare/v1.3.72...v1.3.73
[1.3.73t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.73
[1.3.72]: https://github.com/kettle-dev/kettle-family/compare/v1.3.71...v1.3.72
[1.3.72t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.72
[1.3.71]: https://github.com/kettle-dev/kettle-family/compare/v1.3.70...v1.3.71
[1.3.71t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.71
[1.3.70]: https://github.com/kettle-dev/kettle-family/compare/v1.3.69...v1.3.70
[1.3.70t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.70
[1.3.69]: https://github.com/kettle-dev/kettle-family/compare/v1.3.68...v1.3.69
[1.3.69t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.69
[1.3.68]: https://github.com/kettle-dev/kettle-family/compare/v1.3.67...v1.3.68
[1.3.68t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.68
[1.3.67]: https://github.com/kettle-dev/kettle-family/compare/v1.3.66...v1.3.67
[1.3.67t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.67
[1.3.66]: https://github.com/kettle-dev/kettle-family/compare/v1.3.65...v1.3.66
[1.3.66t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.66
[1.3.65]: https://github.com/kettle-dev/kettle-family/compare/v1.3.64...v1.3.65
[1.3.65t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.65
[1.3.64]: https://github.com/kettle-dev/kettle-family/compare/v1.3.63...v1.3.64
[1.3.64t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.64
[1.3.63]: https://github.com/kettle-dev/kettle-family/compare/v1.3.62...v1.3.63
[1.3.63t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.63
[1.3.62]: https://github.com/kettle-dev/kettle-family/compare/v1.3.61...v1.3.62
[1.3.62t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.62
[1.3.61]: https://github.com/kettle-dev/kettle-family/compare/v1.3.60...v1.3.61
[1.3.61t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.61
[1.3.60]: https://github.com/kettle-dev/kettle-family/compare/v1.3.59...v1.3.60
[1.3.60t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.60
[1.3.59]: https://github.com/kettle-dev/kettle-family/compare/v1.3.58...v1.3.59
[1.3.59t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.59
[1.3.58]: https://github.com/kettle-dev/kettle-family/compare/v1.3.57...v1.3.58
[1.3.58t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.58
[1.3.57]: https://github.com/kettle-dev/kettle-family/compare/v1.3.56...v1.3.57
[1.3.57t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.57
[1.3.56]: https://github.com/kettle-dev/kettle-family/compare/v1.3.55...v1.3.56
[1.3.56t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.56
[1.3.55]: https://github.com/kettle-dev/kettle-family/compare/v1.3.54...v1.3.55
[1.3.55t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.55
[1.3.54]: https://github.com/kettle-dev/kettle-family/compare/v1.3.53...v1.3.54
[1.3.54t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.54
[1.3.53]: https://github.com/kettle-dev/kettle-family/compare/v1.3.52...v1.3.53
[1.3.53t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.53
[1.3.52]: https://github.com/kettle-dev/kettle-family/compare/v1.3.51...v1.3.52
[1.3.52t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.52
[1.3.51]: https://github.com/kettle-dev/kettle-family/compare/v1.3.50...v1.3.51
[1.3.51t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.51
[1.3.50]: https://github.com/kettle-dev/kettle-family/compare/v1.3.49...v1.3.50
[1.3.50t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.50
[1.3.49]: https://github.com/kettle-dev/kettle-family/compare/v1.3.48...v1.3.49
[1.3.49t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.49
[1.3.48]: https://github.com/kettle-dev/kettle-family/compare/v1.3.47...v1.3.48
[1.3.48t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.48
[1.3.47]: https://github.com/kettle-dev/kettle-family/compare/v1.3.46...v1.3.47
[1.3.47t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.47
[1.3.46]: https://github.com/kettle-dev/kettle-family/compare/v1.3.45...v1.3.46
[1.3.46t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.46
[1.3.45]: https://github.com/kettle-dev/kettle-family/compare/v1.3.44...v1.3.45
[1.3.45t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.45
[1.3.44]: https://github.com/kettle-dev/kettle-family/compare/v1.3.43...v1.3.44
[1.3.44t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.44
[1.3.43]: https://github.com/kettle-dev/kettle-family/compare/v1.3.42...v1.3.43
[1.3.43t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.43
[1.3.42]: https://github.com/kettle-dev/kettle-family/compare/v1.3.41...v1.3.42
[1.3.42t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.42
[1.3.41]: https://github.com/kettle-dev/kettle-family/compare/v1.3.40...v1.3.41
[1.3.41t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.41
[1.3.40]: https://github.com/kettle-dev/kettle-family/compare/v1.3.39...v1.3.40
[1.3.40t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.40
[1.3.39]: https://github.com/kettle-dev/kettle-family/compare/v1.3.38...v1.3.39
[1.3.39t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.39
[1.3.38]: https://github.com/kettle-dev/kettle-family/compare/v1.3.37...v1.3.38
[1.3.38t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.38
[1.3.37]: https://github.com/kettle-dev/kettle-family/compare/v1.3.36...v1.3.37
[1.3.37t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.37
[1.3.36]: https://github.com/kettle-dev/kettle-family/compare/v1.3.35...v1.3.36
[1.3.36t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.36
[1.3.35]: https://github.com/kettle-dev/kettle-family/compare/v1.3.34...v1.3.35
[1.3.35t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.35
[1.3.34]: https://github.com/kettle-dev/kettle-family/compare/v1.3.33...v1.3.34
[1.3.34t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.34
[1.3.33]: https://github.com/kettle-dev/kettle-family/compare/v1.3.32...v1.3.33
[1.3.33t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.33
[1.3.32]: https://github.com/kettle-dev/kettle-family/compare/v1.3.31...v1.3.32
[1.3.32t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.32
[1.3.31]: https://github.com/kettle-dev/kettle-family/compare/v1.3.30...v1.3.31
[1.3.31t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.31
[1.3.30]: https://github.com/kettle-dev/kettle-family/compare/v1.3.29...v1.3.30
[1.3.30t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.30
[1.3.29]: https://github.com/kettle-dev/kettle-family/compare/v1.3.28...v1.3.29
[1.3.29t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.29
[1.3.28]: https://github.com/kettle-dev/kettle-family/compare/v1.3.27...v1.3.28
[1.3.28t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.28
[1.3.27]: https://github.com/kettle-dev/kettle-family/compare/v1.3.26...v1.3.27
[1.3.27t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.27
[1.3.26]: https://github.com/kettle-dev/kettle-family/compare/v1.3.25...v1.3.26
[1.3.26t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.26
[1.3.25]: https://github.com/kettle-dev/kettle-family/compare/v1.3.24...v1.3.25
[1.3.25t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.25
[1.3.24]: https://github.com/kettle-dev/kettle-family/compare/v1.3.23...v1.3.24
[1.3.24t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.24
[1.3.23]: https://github.com/kettle-dev/kettle-family/compare/v1.3.22...v1.3.23
[1.3.23t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.23
[1.3.22]: https://github.com/kettle-dev/kettle-family/compare/v1.3.21...v1.3.22
[1.3.22t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.22
[1.3.21]: https://github.com/kettle-dev/kettle-family/compare/v1.3.18...v1.3.21
[1.3.21t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.21
[1.3.18]: https://github.com/kettle-dev/kettle-family/compare/v1.3.17...v1.3.18
[1.3.18t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.18
[1.3.17]: https://github.com/kettle-dev/kettle-family/compare/v1.3.16...v1.3.17
[1.3.17t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.17
[1.3.16]: https://github.com/kettle-dev/kettle-family/compare/v1.3.15...v1.3.16
[1.3.16t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.16
[1.3.15]: https://github.com/kettle-dev/kettle-family/compare/v1.3.14...v1.3.15
[1.3.15t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.15
[1.3.14]: https://github.com/kettle-dev/kettle-family/compare/v1.3.13...v1.3.14
[1.3.14t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.14
[1.3.13]: https://github.com/kettle-dev/kettle-family/compare/v1.3.12...v1.3.13
[1.3.13t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.13
[1.3.12]: https://github.com/kettle-dev/kettle-family/compare/v1.3.11...v1.3.12
[1.3.12t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.12
[1.3.11]: https://github.com/kettle-dev/kettle-family/compare/v1.3.10...v1.3.11
[1.3.11t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.11
[1.3.10]: https://github.com/kettle-dev/kettle-family/compare/v1.3.9...v1.3.10
[1.3.10t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.10
[1.3.9]: https://github.com/kettle-dev/kettle-family/compare/v1.3.7...v1.3.9
[1.3.9t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.9
[1.3.7]: https://github.com/kettle-dev/kettle-family/compare/v1.3.6...v1.3.7
[1.3.7t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.7
[1.3.6]: https://github.com/kettle-dev/kettle-family/compare/v1.3.5...v1.3.6
[1.3.6t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.6
[1.3.5]: https://github.com/kettle-dev/kettle-family/compare/v1.3.4...v1.3.5
[1.3.5t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.5
[1.3.4]: https://github.com/kettle-dev/kettle-family/compare/v1.3.3...v1.3.4
[1.3.4t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.4
[1.3.3]: https://github.com/kettle-dev/kettle-family/compare/v1.3.2...v1.3.3
[1.3.3t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.3
[1.3.2]: https://github.com/kettle-dev/kettle-family/compare/v1.3.1...v1.3.2
[1.3.2t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.2
[1.3.1]: https://github.com/kettle-dev/kettle-family/compare/v1.3.0...v1.3.1
[1.3.1t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.1
[1.3.0]: https://github.com/kettle-dev/kettle-family/compare/v1.2.100...v1.3.0
[1.3.0t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.3.0
[1.2.100]: https://github.com/kettle-dev/kettle-family/compare/v1.2.99...v1.2.100
[1.2.100t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.100
[1.2.99]: https://github.com/kettle-dev/kettle-family/compare/v1.2.98...v1.2.99
[1.2.99t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.99
[1.2.98]: https://github.com/kettle-dev/kettle-family/compare/v1.2.97...v1.2.98
[1.2.98t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.98
[1.2.97]: https://github.com/kettle-dev/kettle-family/compare/v1.2.96...v1.2.97
[1.2.97t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.97
[1.2.96]: https://github.com/kettle-dev/kettle-family/compare/v1.2.95...v1.2.96
[1.2.96t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.96
[1.2.95]: https://github.com/kettle-dev/kettle-family/compare/v1.2.94...v1.2.95
[1.2.95t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.95
[1.2.94]: https://github.com/kettle-dev/kettle-family/compare/v1.2.93...v1.2.94
[1.2.94t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.94
[1.2.93]: https://github.com/kettle-dev/kettle-family/compare/v1.2.92...v1.2.93
[1.2.93t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.93
[1.2.92]: https://github.com/kettle-dev/kettle-family/compare/v1.2.91...v1.2.92
[1.2.92t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.92
[1.2.91]: https://github.com/kettle-dev/kettle-family/compare/v1.2.90...v1.2.91
[1.2.91t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.91
[1.2.90]: https://github.com/kettle-dev/kettle-family/compare/v1.2.89...v1.2.90
[1.2.90t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.90
[1.2.89]: https://github.com/kettle-dev/kettle-family/compare/v1.2.88...v1.2.89
[1.2.89t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.89
[1.2.88]: https://github.com/kettle-dev/kettle-family/compare/v1.2.87...v1.2.88
[1.2.88t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.88
[1.2.87]: https://github.com/kettle-dev/kettle-family/compare/v1.2.86...v1.2.87
[1.2.87t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.87
[1.2.86]: https://github.com/kettle-dev/kettle-family/compare/v1.2.85...v1.2.86
[1.2.86t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.86
[1.2.85]: https://github.com/kettle-dev/kettle-family/compare/v1.2.84...v1.2.85
[1.2.85t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.85
[1.2.84]: https://github.com/kettle-dev/kettle-family/compare/v1.2.83...v1.2.84
[1.2.84t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.84
[1.2.83]: https://github.com/kettle-dev/kettle-family/compare/v1.2.82...v1.2.83
[1.2.83t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.83
[1.2.82]: https://github.com/kettle-dev/kettle-family/compare/v1.2.81...v1.2.82
[1.2.82t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.82
[1.2.81]: https://github.com/kettle-dev/kettle-family/compare/v1.2.80...v1.2.81
[1.2.81t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.81
[1.2.80]: https://github.com/kettle-dev/kettle-family/compare/v1.2.79...v1.2.80
[1.2.80t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.80
[1.2.79]: https://github.com/kettle-dev/kettle-family/compare/v1.2.78...v1.2.79
[1.2.79t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.79
[1.2.78]: https://github.com/kettle-dev/kettle-family/compare/v1.2.77...v1.2.78
[1.2.78t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.78
[1.2.77]: https://github.com/kettle-dev/kettle-family/compare/v1.2.76...v1.2.77
[1.2.77t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.77
[1.2.76]: https://github.com/kettle-dev/kettle-family/compare/v1.2.75...v1.2.76
[1.2.76t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.76
[1.2.75]: https://github.com/kettle-dev/kettle-family/compare/v1.2.74...v1.2.75
[1.2.75t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.75
[1.2.74]: https://github.com/kettle-dev/kettle-family/compare/v1.2.73...v1.2.74
[1.2.74t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.74
[1.2.73]: https://github.com/kettle-dev/kettle-family/compare/v1.2.72...v1.2.73
[1.2.73t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.73
[1.2.72]: https://github.com/kettle-dev/kettle-family/compare/v1.2.71...v1.2.72
[1.2.72t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.72
[1.2.71]: https://github.com/kettle-dev/kettle-family/compare/v1.2.70...v1.2.71
[1.2.71t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.71
[1.2.70]: https://github.com/kettle-dev/kettle-family/compare/v1.2.69...v1.2.70
[1.2.70t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.70
[1.2.69]: https://github.com/kettle-dev/kettle-family/compare/v1.2.68...v1.2.69
[1.2.69t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.69
[1.2.68]: https://github.com/kettle-dev/kettle-family/compare/v1.2.67...v1.2.68
[1.2.68t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.68
[1.2.67]: https://github.com/kettle-dev/kettle-family/compare/v1.2.66...v1.2.67
[1.2.67t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.67
[1.2.66]: https://github.com/kettle-dev/kettle-family/compare/v1.2.65...v1.2.66
[1.2.66t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.66
[1.2.65]: https://github.com/kettle-dev/kettle-family/compare/v1.2.64...v1.2.65
[1.2.65t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.65
[1.2.64]: https://github.com/kettle-dev/kettle-family/compare/v1.2.63...v1.2.64
[1.2.64t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.64
[1.2.63]: https://github.com/kettle-dev/kettle-family/compare/v1.2.62...v1.2.63
[1.2.63t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.63
[1.2.62]: https://github.com/kettle-dev/kettle-family/compare/v1.2.61...v1.2.62
[1.2.62t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.62
[1.2.61]: https://github.com/kettle-dev/kettle-family/compare/v1.2.60...v1.2.61
[1.2.61t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.61
[1.2.60]: https://github.com/kettle-dev/kettle-family/compare/v1.2.59...v1.2.60
[1.2.60t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.60
[1.2.59]: https://github.com/kettle-dev/kettle-family/compare/v1.2.58...v1.2.59
[1.2.59t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.59
[1.2.58]: https://github.com/kettle-dev/kettle-family/compare/v1.2.57...v1.2.58
[1.2.58t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.58
[1.2.57]: https://github.com/kettle-dev/kettle-family/compare/v1.2.56...v1.2.57
[1.2.57t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.57
[1.2.56]: https://github.com/kettle-dev/kettle-family/compare/v1.2.55...v1.2.56
[1.2.56t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.56
[1.2.55]: https://github.com/kettle-dev/kettle-family/compare/v1.2.54...v1.2.55
[1.2.55t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.55
[1.2.54]: https://github.com/kettle-dev/kettle-family/compare/v1.2.53...v1.2.54
[1.2.54t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.54
[1.2.53]: https://github.com/kettle-dev/kettle-family/compare/v1.2.52...v1.2.53
[1.2.53t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.53
[1.2.52]: https://github.com/kettle-dev/kettle-family/compare/v1.2.51...v1.2.52
[1.2.52t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.52
[1.2.51]: https://github.com/kettle-dev/kettle-family/compare/v1.2.50...v1.2.51
[1.2.51t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.51
[1.2.50]: https://github.com/kettle-dev/kettle-family/compare/e4a9ca8ed52605b6375bbdd4f745b905a68b8b24...v1.2.50
[1.2.50t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.50
[1.2.48]: https://github.com/kettle-dev/kettle-family/compare/v1.2.47...v1.2.48
[1.2.48t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.48
[1.2.47]: https://github.com/kettle-dev/kettle-family/compare/v1.2.46...v1.2.47
[1.2.47t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.47
[1.2.46]: https://github.com/kettle-dev/kettle-family/compare/v1.2.45...v1.2.46
[1.2.46t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.46
[1.2.45]: https://github.com/kettle-dev/kettle-family/compare/v1.2.44...v1.2.45
[1.2.45t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.45
[1.2.44]: https://github.com/kettle-dev/kettle-family/compare/v1.2.43...v1.2.44
[1.2.44t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.44
[1.2.43]: https://github.com/kettle-dev/kettle-family/compare/v1.2.42...v1.2.43
[1.2.43t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.43
[1.2.42]: https://github.com/kettle-dev/kettle-family/compare/v1.2.41...v1.2.42
[1.2.42t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.42
[1.2.41]: https://github.com/kettle-dev/kettle-family/compare/v1.2.40...v1.2.41
[1.2.41t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.41
[1.2.40]: https://github.com/kettle-dev/kettle-family/compare/v1.2.39...v1.2.40
[1.2.40t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.40
[1.2.39]: https://github.com/kettle-dev/kettle-family/compare/v1.2.38...v1.2.39
[1.2.39t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.39
[1.2.38]: https://github.com/kettle-dev/kettle-family/compare/v1.2.37...v1.2.38
[1.2.38t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.38
[1.2.37]: https://github.com/kettle-dev/kettle-family/compare/v1.2.36...v1.2.37
[1.2.37t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.37
[1.2.36]: https://github.com/kettle-dev/kettle-family/compare/v1.2.35...v1.2.36
[1.2.36t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.36
[1.2.35]: https://github.com/kettle-dev/kettle-family/compare/v1.2.34...v1.2.35
[1.2.35t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.35
[1.2.34]: https://github.com/kettle-dev/kettle-family/compare/v1.2.33...v1.2.34
[1.2.34t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.34
[1.2.33]: https://github.com/kettle-dev/kettle-family/compare/v1.2.32...v1.2.33
[1.2.33t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.33
[1.2.32]: https://github.com/kettle-dev/kettle-family/compare/v1.2.31...v1.2.32
[1.2.32t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.32
[1.2.31]: https://github.com/kettle-dev/kettle-family/compare/v1.2.30...v1.2.31
[1.2.31t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.31
[1.2.30]: https://github.com/kettle-dev/kettle-family/compare/v1.2.29...v1.2.30
[1.2.30t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.30
[1.2.29]: https://github.com/kettle-dev/kettle-family/compare/v1.2.28...v1.2.29
[1.2.29t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.29
[1.2.28]: https://github.com/kettle-dev/kettle-family/compare/v1.2.27...v1.2.28
[1.2.28t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.28
[1.2.27]: https://github.com/kettle-dev/kettle-family/compare/v1.2.26...v1.2.27
[1.2.27t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.27
[1.2.26]: https://github.com/kettle-dev/kettle-family/compare/v1.2.25...v1.2.26
[1.2.26t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.26
[1.2.25]: https://github.com/kettle-dev/kettle-family/compare/v1.2.24...v1.2.25
[1.2.25t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.25
[1.2.24]: https://github.com/kettle-dev/kettle-family/compare/v1.2.23...v1.2.24
[1.2.24t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.24
[1.2.23]: https://github.com/kettle-dev/kettle-family/compare/v1.2.22...v1.2.23
[1.2.23t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.23
[1.2.22]: https://github.com/kettle-dev/kettle-family/compare/v1.2.21...v1.2.22
[1.2.22t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.22
[1.2.21]: https://github.com/kettle-dev/kettle-family/compare/v1.2.20...v1.2.21
[1.2.21t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.21
[1.2.20]: https://github.com/kettle-dev/kettle-family/compare/v1.2.19...v1.2.20
[1.2.20t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.20
[1.2.19]: https://github.com/kettle-dev/kettle-family/compare/v1.2.18...v1.2.19
[1.2.19t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.19
[1.2.18]: https://github.com/kettle-dev/kettle-family/compare/v1.2.17...v1.2.18
[1.2.18t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.18
[1.2.17]: https://github.com/kettle-dev/kettle-family/compare/v1.2.16...v1.2.17
[1.2.17t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.17
[1.2.16]: https://github.com/kettle-dev/kettle-family/compare/v1.2.15...v1.2.16
[1.2.16t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.16
[1.2.15]: https://github.com/kettle-dev/kettle-family/compare/v1.2.14...v1.2.15
[1.2.15t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.15
[1.2.14]: https://github.com/kettle-dev/kettle-family/compare/v1.2.13...v1.2.14
[1.2.14t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.14
[1.2.13]: https://github.com/kettle-dev/kettle-family/compare/v1.2.12...v1.2.13
[1.2.13t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.13
[1.2.12]: https://github.com/kettle-dev/kettle-family/compare/v1.2.11...v1.2.12
[1.2.12t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.12
[1.2.11]: https://github.com/kettle-dev/kettle-family/compare/v1.2.10...v1.2.11
[1.2.11t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.11
[1.2.10]: https://github.com/kettle-dev/kettle-family/compare/v1.2.9...v1.2.10
[1.2.10t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.10
[1.2.9]: https://github.com/kettle-dev/kettle-family/compare/v1.2.8...v1.2.9
[1.2.9t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.9
[1.2.8]: https://github.com/kettle-dev/kettle-family/compare/v1.2.7...v1.2.8
[1.2.8t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.8
[1.2.7]: https://github.com/kettle-dev/kettle-family/compare/v1.2.6...v1.2.7
[1.2.7t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.7
[1.2.6]: https://github.com/kettle-dev/kettle-family/compare/v1.2.5...v1.2.6
[1.2.6t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.6
[1.2.5]: https://github.com/kettle-dev/kettle-family/compare/v1.2.4...v1.2.5
[1.2.5t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.5
[1.2.4]: https://github.com/kettle-dev/kettle-family/compare/v1.2.3...v1.2.4
[1.2.4t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.4
[1.2.3]: https://github.com/kettle-dev/kettle-family/compare/v1.2.2...v1.2.3
[1.2.3t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.3
[1.2.2]: https://github.com/kettle-dev/kettle-family/compare/v1.2.1...v1.2.2
[1.2.2t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.2
[1.2.1]: https://github.com/kettle-dev/kettle-family/compare/v1.2.0...v1.2.1
[1.2.1t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.1
[1.2.0]: https://github.com/kettle-dev/kettle-family/compare/v1.1.9...v1.2.0
[1.2.0t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.2.0
[1.1.9]: https://github.com/kettle-dev/kettle-family/compare/v1.1.8...v1.1.9
[1.1.9t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.1.9
[1.1.8]: https://github.com/kettle-dev/kettle-family/compare/v1.1.7...v1.1.8
[1.1.8t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.1.8
[1.1.7]: https://github.com/kettle-dev/kettle-family/compare/v1.1.6...v1.1.7
[1.1.7t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.1.7
[1.1.6]: https://github.com/kettle-dev/kettle-family/compare/v1.1.5...v1.1.6
[1.1.6t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.1.6
[1.1.5]: https://github.com/kettle-dev/kettle-family/compare/v1.1.4...v1.1.5
[1.1.5t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.1.5
[1.1.4]: https://github.com/kettle-dev/kettle-family/compare/v1.1.3...v1.1.4
[1.1.4t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.1.4
[1.1.3]: https://github.com/kettle-dev/kettle-family/compare/v1.1.2...v1.1.3
[1.1.3t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.1.3
[1.1.2]: https://github.com/kettle-dev/kettle-family/compare/v1.1.1...v1.1.2
[1.1.2t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.1.2
[1.1.1]: https://github.com/kettle-dev/kettle-family/compare/v1.1.0...v1.1.1
[1.1.1t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.1.1
[1.1.0]: https://github.com/kettle-dev/kettle-family/compare/v1.0.6...v1.1.0
[1.1.0t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.1.0
[1.0.6]: https://github.com/kettle-dev/kettle-family/compare/v1.0.5...v1.0.6
[1.0.6t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.0.6
[1.0.5]: https://github.com/kettle-dev/kettle-family/compare/v1.0.4...v1.0.5
[1.0.5t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.0.5
[1.0.4]: https://github.com/kettle-dev/kettle-family/compare/v1.0.3...v1.0.4
[1.0.4t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.0.4
[1.0.3]: https://github.com/kettle-dev/kettle-family/compare/v1.0.2...v1.0.3
[1.0.3t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.0.3
[1.0.2]: https://github.com/kettle-dev/kettle-family/compare/v1.0.1...v1.0.2
[1.0.2t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.0.2
[1.0.1]: https://github.com/kettle-dev/kettle-family/compare/v1.0.0...v1.0.1
[1.0.1t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.0.1
[1.0.0]: https://github.com/kettle-dev/kettle-family/compare/v0.2.7...v1.0.0
[1.0.0t]: https://github.com/kettle-dev/kettle-family/releases/tag/v1.0.0
[0.2.7]: https://github.com/kettle-dev/kettle-family/compare/v0.2.6...v0.2.7
[0.2.7t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.2.7
[0.2.6]: https://github.com/kettle-dev/kettle-family/compare/v0.2.5...v0.2.6
[0.2.6t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.2.6
[0.2.5]: https://github.com/kettle-dev/kettle-family/compare/v0.2.4...v0.2.5
[0.2.5t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.2.5
[0.2.4]: https://github.com/kettle-dev/kettle-family/compare/v0.2.3...v0.2.4
[0.2.4t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.2.4
[0.2.3]: https://github.com/kettle-dev/kettle-family/compare/v0.2.2...v0.2.3
[0.2.3t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.2.3
[0.2.2]: https://github.com/kettle-dev/kettle-family/compare/v0.2.1...v0.2.2
[0.2.2t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.2.2
[0.2.1]: https://github.com/kettle-dev/kettle-family/compare/v0.2.0...v0.2.1
[0.2.1t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.2.1
[0.2.0]: https://github.com/kettle-dev/kettle-family/compare/v0.1.32...v0.2.0
[0.2.0t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.2.0
[0.1.32]: https://github.com/kettle-dev/kettle-family/compare/v0.1.31...v0.1.32
[0.1.32t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.32
[0.1.31]: https://github.com/kettle-dev/kettle-family/compare/v0.1.30...v0.1.31
[0.1.31t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.31
[0.1.30]: https://github.com/kettle-dev/kettle-family/compare/v0.1.29...v0.1.30
[0.1.30t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.30
[0.1.29]: https://github.com/kettle-dev/kettle-family/compare/v0.1.28...v0.1.29
[0.1.29t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.29
[0.1.28]: https://github.com/kettle-dev/kettle-family/compare/v0.1.27...v0.1.28
[0.1.28t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.28
[0.1.27]: https://github.com/kettle-dev/kettle-family/compare/v0.1.26...v0.1.27
[0.1.27t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.27
[0.1.26]: https://github.com/kettle-dev/kettle-family/compare/v0.1.25...v0.1.26
[0.1.26t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.26
[0.1.25]: https://github.com/kettle-dev/kettle-family/compare/v0.1.24...v0.1.25
[0.1.25t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.25
[0.1.24]: https://github.com/kettle-dev/kettle-family/compare/v0.1.23...v0.1.24
[0.1.24t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.24
[0.1.23]: https://github.com/kettle-dev/kettle-family/compare/v0.1.22...v0.1.23
[0.1.23t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.23
[0.1.22]: https://github.com/kettle-dev/kettle-family/compare/v0.1.21...v0.1.22
[0.1.22t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.22
[0.1.21]: https://github.com/kettle-dev/kettle-family/compare/v0.1.20...v0.1.21
[0.1.21t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.21
[0.1.20]: https://github.com/kettle-dev/kettle-family/compare/v0.1.19...v0.1.20
[0.1.20t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.20
[0.1.19]: https://github.com/kettle-dev/kettle-family/compare/v0.1.18...v0.1.19
[0.1.19t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.19
[0.1.18]: https://github.com/kettle-dev/kettle-family/compare/v0.1.17...v0.1.18
[0.1.18t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.18
[0.1.17]: https://github.com/kettle-dev/kettle-family/compare/v0.1.11...v0.1.17
[0.1.17t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.17
[0.1.12]: https://github.com/kettle-dev/kettle-family/compare/v0.1.11...v0.1.12
[0.1.12t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.12
[0.1.11]: https://github.com/kettle-dev/kettle-family/compare/v0.1.10...v0.1.11
[0.1.11t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.11
[0.1.10]: https://github.com/kettle-dev/kettle-family/compare/v0.1.9...v0.1.10
[0.1.10t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.10
[0.1.9]: https://github.com/kettle-dev/kettle-family/compare/v0.1.8...v0.1.9
[0.1.9t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.9
[0.1.8]: https://github.com/kettle-dev/kettle-family/compare/v0.1.7...v0.1.8
[0.1.8t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.8
[0.1.7]: https://github.com/kettle-dev/kettle-family/compare/v0.1.6...v0.1.7
[0.1.7t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.7
[0.1.6]: https://github.com/kettle-dev/kettle-family/compare/v0.1.5...v0.1.6
[0.1.6t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.6
[0.1.5]: https://github.com/kettle-dev/kettle-family/compare/v0.1.4...v0.1.5
[0.1.5t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.5
[0.1.4]: https://github.com/kettle-dev/kettle-family/compare/v0.1.3...v0.1.4
[0.1.4t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.4
[0.1.3]: https://github.com/kettle-dev/kettle-family/compare/v0.1.2...v0.1.3
[0.1.3t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.3
[0.1.2]: https://github.com/kettle-dev/kettle-family/compare/v0.1.1...v0.1.2
[0.1.2t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.2
[0.1.1]: https://github.com/kettle-dev/kettle-family/compare/v0.1.0...v0.1.1
[0.1.1t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.1
[0.1.0]: https://github.com/kettle-dev/kettle-family/compare/e4a9ca8ed52605b6375bbdd4f745b905a68b8b24...v0.1.0
[0.1.0t]: https://github.com/kettle-dev/kettle-family/releases/tag/v0.1.0
