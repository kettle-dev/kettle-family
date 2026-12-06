# Release State Report Contract

`state` is a read-only inspection command, not a release gate. A successful
inspection does not mean every target is published or ready for release.

## Ordering and Progress

Use configured dependency order or fixed order, including hints. A cyclic
dependency graph must remain inspectable: only for state inspection, fall back
to hints followed by alphabetical order when topological ordering fails.
Commands that execute dependency-ordered work must still reject cycles.

Each target completes five phases: changelog probe, computed booleans, Git
state, GitHub release, and transfer changelog. Shared-changelog subgems and
branch targets must emit the same phase events as ordinary members.

## Release Identity

- Ordinary independently versioned repositories use their latest GitHub release.
- Shared-root changelog members query the exact registry release version's tag.
- Branch-stack targets also query their exact release version's tag, never the
  repository-wide latest release belonging to another branch.
- When a member's current checkout is a configured stack target, its current
  row uses that branch's release line, Git refs, and exact GitHub release tag.
  It includes uncommitted checkout changes; the separate branch row inspects
  the committed branch ref in a temporary worktree. Other current checkouts
  keep their ordinary reporting behavior.
- The text report does not repeat a branch row that adds nothing. When a
  member's checkout is a stack target and every compared cell of its branch row
  (`br`, `V.rb`, `ch`, `rel`, `GH`, `git`, `wt`, `state`) equals the current
  row's, only the current row renders, and a note lists the collapsed
  `member@branch` rows. A branch row that differs always renders: uncommitted
  changes make the current row differ from the committed branch ref, and a
  branch that is not checked out is read from its own worktree, so its `V.rb`
  is the branch's real value, never inferred from the checkout. JSON and
  selection keep both results.
- Member-local changelogs in a shared-changelog monorepo also query their exact
  released version: publishing the cohort later must not replace their identity
  with the repository-wide latest release.

For exact-tag queries, `missing` means GitHub explicitly reported that no release
exists. `error` means lookup failed, for example due to authentication or rate
limits. JSON retains the expected tag and diagnostic. `unknown` means no release
value was obtained without a classified exact-tag result. Missing releases must
not be replaced by an unrelated newer release, and inspection must not create
releases or move tags.

## Release Wave Column

The first text column, headed 🌊, is the member's release wave: the 1-based
position of its wave in the plan `release` would use and the number `--only
waveN` selects. It is informational and never affects selection or any release
decision.

- **Source.** `ReleaseWaves` over the complete family with the configured
  `release.waves` (members the configuration omits are slotted after the waves
  they depend on) and cycles tolerated, matching the cyclic-inspection rule in
  Ordering and Progress. The whole family is planned, not just the selected
  rows, so `--only` and `--exclude` never renumber a member.
- **Rows.** Every row of a member, including its release target branch rows,
  shows that member's wave. A member with no wave renders `-`.
- **Absence.** If waves cannot be planned (for example a configuration with a
  member listed in two waves), the column is omitted rather than guessed and the
  rest of the report is unchanged. JSON carries the number as `wave` inside each result's `release_state`
  when known.
- **Legend.** A legend line names the column and the `--only waveN` selector.

## Count Scope

Text output reports identical shared checkout, changelog version, GitHub
release, and Git counts on the first selected row of each explicitly shared
changelog/version/branch cohort. Later matching cells display `-`. Independently
versioned members retain their own cells. Member versions, registry versions,
transfer applicability and release-selection flags are never suppressed. JSON
retains every value and identifies the shared changelog root.

Git ahead/behind counts compare repository refs against the selected version's
tag. They are not path-filtered member change counts. Commits the release flow
itself makes after tagging, whose subjects start `chore(checksums):` or
`chore(release):`, are not counted as ahead: the tag sits on the "prepare
release" commit and the artifact checksums can only be committed afterwards, so
counting them would show every freshly released gem as ahead. The exclusion is
display-only and depends on that subject format. Subgems sharing a tag and
repository therefore legitimately share counts; independent versions can have
different counts in the same repository. Parenthesized values are remote-ref
counts, not additional local commits.

Transfer lag currently comes from Kettle Jem's project-root status API. It
applies member-specific filters and reads transfer keys from that project's
`CHANGELOG.md`. It does not infer applied entries from the historical replay
cursor when the status API is available. A subgem without a local changelog can
therefore report all applicable entries missing. Shared-changelog transfer
ownership needs to be represented by that API before those counts can be
interpreted as family-root replay status; changing the root blindly would also
change member-specific applicability filters.

## Open Activity Columns

`state` can append count columns for open work outside the release state. They
are informational and never affect selection, `--only` tokens, or any release
decision.

| Column | Meaning | Source |
|--------|---------|--------|
| 🔀 | Open, non-draft pull requests | GitHub GraphQL search via `gh` |
| 🐛 | Open issues | GitHub GraphQL via `gh` |
| 🔓 | Open Dependabot alerts | GitHub GraphQL `vulnerabilityAlerts` via `gh` |
| 💬 | Open Ruby Users Forum topics (not closed or archived) | Public Discourse `/filter.json?q=tag:<tag> status:open` |

All four are fetched by default. `--no-prs`, `--no-iss`, `--no-sec`, and
`--no-rf` skip them; none of them is affected by `--no-ci`.

- **Values.** A positive count renders as the number, `0` as `-`, and a count
  that could not be determined as `?`. `?` is never rendered as `-`: a failed
  fetch must not look like a clean repository. A column is hidden when every
  count is `0` or nothing was fetched; an unknown count keeps it visible.
- **Scope.** Counts belong to a repository (🔀 🐛 🔓) or a forum tag (💬), not to
  a member. A repository or tag shared by several members is asked about once
  and reported on the first of them (in member order); the other members' cells
  are `-`. Repositories are deduplicated by canonical git root. Per release
  target branch, only a member's first result carries the counts.
- **GitHub.** One aliased GraphQL request per 20 repositories, through
  `gh api graphql --hostname github.com`. Only GitHub-hosted remotes are
  queried; others yield no data. Repository security advisories (GHSA) are not
  counted.
- **Forum.** A member's tag is `rubyforum.project_tag`, else
  `rubyforum.family_tag`, from its `.structuredmerge/kettle-jem.yml`, else the
  same keys in the family root's file. `KJ_RUBYFORUM_FAMILY_TAG` is not read.
  Results are paged 30 per request. The filter endpoint answers 200 with no
  topics for a tag that does not exist, so `state` shows `-`/hidden for a
  mistyped tag; only the `rf` command makes the extra `/tag/<tag>.json` request
  that reports a missing tag.
- **Commands.** `prs`, `iss`, `sec`, and `rf` list the items per repository or
  tag. `prs` excludes drafts unless `--drafts`; `prs` and `iss` hide
  bot-authored items unless `--bots` (the result says how many were hidden).
  JSON carries the complete items in each result's `diagnostics`.
- **Feedback and events.** Progress lines go to stderr unless `--json` or
  `--events` is given. Every step is also taped, and streamed with `--events`,
  as NDJSON events. The `fetch_*` events carry `"member": "family"`; the
  per-repository and per-tag events carry the first member of that repository
  or tag:
  - `repo_activity` with `action` `fetch_start` (`repos`, `kinds`),
    `fetch_chunk` (`repos`, `status`, `elapsed_seconds`), `repo` (`member`,
    `repo`, `counts`), and `fetch_complete` (`status` `ok` or `partial`,
    `unknown`, `elapsed_seconds`).
  - `forum_activity` with `action` `fetch_start` (`tags`), `tag` (`member`,
    `tag`, `count`, `status`, plus `tag_exists` for `rf`), and `fetch_complete`
    (`status`, `unknown`, `elapsed_seconds`).

## Regression Coverage

CLI specs exercise dependency ordering and cyclic inspection. State-check specs
exercise shared-root phase parity, independent member changelogs, branch targets,
and exact-tag missing/error results. Report specs distinguish missing, error,
and unknown values, the wave column's presence and placement, and the activity columns' hide, `-`, and `?` rules. Activity
specs cover request batching, pagination, unknown counts, shared repositories
and tags, and tag precedence. Existing shared-version selection tests protect release
selection independently of GitHub release presentation.

## Incremental Shared GitHub Releases

Aggregate monorepo member commands delegate GitHub publication to the family.
That delegation is per member, not conditional on the entire train succeeding.
After each member finalizes, push the shared ref and invoke `kettle-gh-release`
with that member's gem and available SHA-256/SHA-512 files. The existing uploader
creates the release if absent and preserves existing assets while adding missing
ones. Never collect artifacts from unexecuted members merely because their
package files exist locally.

In a partially failed worktree wave, finalize successfully published and
materialized members before returning the worker failure. Do not advance to the
next wave. A GitHub upload failure is also a hard failure, with the aggregate
command retained as the recovery command. A process killed before finalization
can still require explicit reconciliation; no in-memory scheduler can guarantee
completion after process termination.

Sibling repositories and independent monorepo members retain their own GitHub
release lifecycle. Branch-stack releases retain their branch-specific identity.
Read-only state inspection never publishes or reconciles a release itself.

Regression specs cover sequential interruption, partial worker failure,
per-member shared release updates, upload failure propagation and shared-cell
rendering without mutation of the underlying state.
