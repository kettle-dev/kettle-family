# frozen_string_literal: true

RSpec.describe Kettle::Family::Selection do
  def member(name)
    Kettle::Family::Member.new(name: name, root: name, gemspec_path: "#{name}.gemspec", version: "1.0.0", dependencies: [])
  end

  # A branch-stack member reports one result per branch, all sharing a member
  # name. Selection must not be decided by whichever branch came last.
  describe "branch-stack members" do
    let(:members) { [member("alpha"), member("beta")] }

    it "selects a stack member when any of its branches matches, not only the last" do
      results = [
        branch_state("alpha", "r1_8-even-v0", "pending_release" => true),
        branch_state("alpha", "r2_1-even-v6", "pending_release" => true),
        branch_state("alpha", "main", "pending_release" => false),
        branch_state("beta", "main", "pending_release" => false)
      ]

      selected = described_class.new(members: members, release_state_results: results).apply(only: "pending")

      expect(selected.map(&:name)).to eq(["alpha"])
    end

    it "ANDs tokens within one branch rather than across a member's branches" do
      results = [
        branch_state("alpha", "r1_8-even-v0", "unreleased_entries" => true, "prepared_release_pending" => false),
        branch_state("alpha", "main", "unreleased_entries" => false, "prepared_release_pending" => true),
        branch_state("beta", "main", "unreleased_entries" => false, "prepared_release_pending" => false)
      ]
      selection = described_class.new(members: members, release_state_results: results)

      expect { selection.apply(only: "unreleased,prepared") }.to raise_error(Kettle::Family::Error, /selection is empty/)
    end

    it "reports a failed branch probe once per member" do
      results = [
        branch_state("alpha", "r1_8-even-v0", {"pending_release" => false}, status: 1, success: false),
        branch_state("alpha", "main", {"pending_release" => false}, status: 1, success: false)
      ]

      expect { described_class.new(members: members, release_state_results: results).apply(only: "pending") }
        .to raise_error(Kettle::Family::Error, /release-state check failed for: alpha\z/)
    end

    it "reports only branches whose own state matches" do
      results = [
        branch_state("alpha", "r1_8-even-v0", "unreleased_entries" => true, "bump_release_pending" => false),
        branch_state("alpha", "r2_1-even-v6", "unreleased_entries" => true, "bump_release_pending" => true),
        branch_state("alpha", "main", "unreleased_entries" => false, "bump_release_pending" => false),
        branch_state("beta", "main", "unreleased_entries" => true, "bump_release_pending" => true)
      ]

      expect(described_class.branches_matching(results, member_name: "alpha", tokens: %w[bump])).to eq(["r2_1-even-v6"])
      expect(described_class.branches_matching(results, member_name: "beta", tokens: %w[bump])).to eq(["main"])
    end

    it "reports no branches when the member has no matching branch state" do
      results = [branch_state("alpha", "main", "bump_release_pending" => false)]

      expect(described_class.branches_matching(results, member_name: "alpha", tokens: %w[bump])).to be_empty
      expect(described_class.branches_matching(results, member_name: "alpha", tokens: %w[not-a-token])).to be_empty
    end
  end

  it "selects only one member" do
    selected = described_class.new(members: [member("alpha"), member("beta")]).apply(only: "beta")

    expect(selected.map(&:name)).to eq(["beta"])
  end

  it "selects comma-separated members in family order" do
    selected = described_class.new(members: [member("alpha"), member("beta"), member("gamma")]).apply(only: "gamma, alpha")

    expect(selected.map(&:name)).to eq(%w[alpha gamma])
  end

  it "selects members by release-state token" do
    members = [member("alpha"), member("beta"), member("gamma")]
    results = [
      release_state("alpha", "unreleased_entries" => true, "prepared_release_pending" => false, "pending_release" => true),
      release_state("beta", "unreleased_entries" => false, "prepared_release_pending" => true, "pending_release" => true),
      release_state("gamma", "unreleased_entries" => false, "prepared_release_pending" => false, "pending_release" => false)
    ]

    selected = described_class.new(members: members, release_state_results: results).apply(only: "pending")

    expect(selected.map(&:name)).to eq(%w[alpha beta])
  end

  it "selects members by shortened release-state table tokens" do
    members = [member("alpha"), member("beta"), member("gamma")]
    results = [
      release_state("alpha", "unreleased_entries" => true, "prepared_release_pending" => false, "pending_release" => true),
      release_state("beta", "unreleased_entries" => false, "prepared_release_pending" => true, "pending_release" => true),
      release_state("gamma", "unreleased_entries" => true, "prepared_release_pending" => true, "pending_release" => true)
    ]

    selected = described_class.new(members: members, release_state_results: results).apply(only: "pend,prep")

    expect(selected.map(&:name)).to eq(%w[beta gamma])
  end

  it "selects members by bump release-state token" do
    members = [member("alpha"), member("beta"), member("gamma")]
    results = [
      release_state("alpha", "unreleased_entries" => true, "bump_release_pending" => true),
      release_state("beta", "unreleased_entries" => true, "bump_release_pending" => false),
      release_state("gamma", "unreleased_entries" => false, "bump_release_pending" => false)
    ]

    selected = described_class.new(members: members, release_state_results: results).apply(only: "bump")

    expect(selected.map(&:name)).to eq(["alpha"])
  end

  it "keeps bump selection exact even when a family shares a version" do
    members = [member("alpha"), member("beta"), member("gamma")]
    results = [
      release_state("alpha", "bump_release_pending" => true),
      release_state("beta", "bump_release_pending" => false),
      release_state("gamma", "bump_release_pending" => false)
    ]

    selected = described_class.new(
      members: members,
      release_state_results: results
    ).apply(only: "bump")

    expect(selected.map(&:name)).to eq(["alpha"])
  end

  it "keeps pending selection exact" do
    members = [member("alpha"), member("beta"), member("local")]
    results = [
      release_state("alpha", "pending_release" => true),
      release_state("beta", "pending_release" => false),
      release_state("local", "pending_release" => false)
    ]

    selected = described_class.new(
      members: members,
      release_state_results: results
    ).apply(only: "pending")

    expect(selected.map(&:name)).to eq(["alpha"])
  end

  it "ANDs multiple release-state tokens" do
    members = [member("alpha"), member("beta"), member("gamma")]
    results = [
      release_state("alpha", "unreleased_entries" => true, "prepared_release_pending" => false, "pending_release" => true),
      release_state("beta", "unreleased_entries" => false, "prepared_release_pending" => true, "pending_release" => true),
      release_state("gamma", "unreleased_entries" => true, "prepared_release_pending" => true, "pending_release" => true)
    ]

    selected = described_class.new(members: members, release_state_results: results).apply(only: "pending,prepared")

    expect(selected.map(&:name)).to eq(%w[beta gamma])
  end

  it "intersects release-state tokens with explicit member names" do
    members = [member("alpha"), member("beta"), member("gamma")]
    results = [
      release_state("alpha", "pending_release" => true),
      release_state("beta", "pending_release" => false),
      release_state("gamma", "pending_release" => true)
    ]
    selection = described_class.new(members: members, release_state_results: results)

    expect(selection.apply(only: "pending,alpha,beta").map(&:name)).to eq(["alpha"])
  end

  it "rejects release-state selection when a state probe failed" do
    failed_result = release_state("alpha", {"pending_release" => true}, {status: 1, success: false})
    selection = described_class.new(members: [member("alpha")], release_state_results: [failed_result])

    expect { selection.apply(only: "pending") }.to raise_error(Kettle::Family::Error, /release-state check failed for: alpha/)
  end

  it "rejects release-state selection when state results were not collected" do
    selection = described_class.new(members: [member("alpha")])

    expect { selection.apply(only: "pending") }
      .to raise_error(Kettle::Family::Error, /require release-state results/)
  end

  it "excludes comma-separated members from the family order" do
    selected = described_class.new(members: [member("alpha"), member("beta"), member("gamma")]).apply(exclude: "beta, gamma")

    expect(selected.map(&:name)).to eq(["alpha"])
  end

  it "rejects unknown only selections" do
    selection = described_class.new(members: [member("alpha")])

    expect { selection.apply(only: "missing,beta") }.to raise_error(Kettle::Family::Error, /unknown member\(s\): missing, beta/)
  end

  it "rejects empty only selections" do
    selection = described_class.new(members: [member("alpha")])

    expect { selection.apply(only: ",") }.to raise_error(Kettle::Family::Error, /--only requires at least one member/)
  end

  it "rejects unknown exclude selections" do
    selection = described_class.new(members: [member("alpha")])

    expect { selection.apply(exclude: "missing,beta") }.to raise_error(Kettle::Family::Error, /unknown member\(s\): missing, beta/)
  end

  it "rejects empty exclude selections" do
    selection = described_class.new(members: [member("alpha")])

    expect { selection.apply(exclude: ",") }.to raise_error(Kettle::Family::Error, /--exclude requires at least one member/)
  end

  it "rejects unknown start-at selections" do
    selection = described_class.new(members: [member("alpha")])

    expect { selection.apply(start_at: "missing") }.to raise_error(Kettle::Family::Error, /unknown member/)
  end

  # --start-at is positional, but template and test dispatch in dependency waves
  # and a concurrent queue, so a positional resume silently drops members that
  # never ran. Rejecting it points the operator at --only, which selects by name
  # and re-derives wave grouping from the chosen subset.
  describe ".validate_positional_start_at!" do
    it "rejects start-at for wave-dispatched commands" do
      %w[template test].each do |command|
        expect {
          described_class.validate_positional_start_at!(command, "nomono")
        }.to raise_error(Kettle::Family::Error, /--start-at is not supported for #{command}/)
      end
    end

    it "points at the equivalent --only selection" do
      expect {
        described_class.validate_positional_start_at!("template", "nomono")
      }.to raise_error(Kettle::Family::Error, /Use --only nomono/)
    end

    it "allows branch-qualified start-at for template branch stacks only" do
      expect {
        described_class.validate_positional_start_at!("template", "rubocop-lts", branch: "r2_2-even-v8")
      }.not_to raise_error
      expect {
        described_class.validate_positional_start_at!("test", "rubocop-lts", branch: "r2_2-even-v8")
      }.to raise_error(Kettle::Family::Error, /--start-at is not supported for test/)
    end

    it "allows start-at for sequentially dispatched commands" do
      %w[lint bup check docs install sync push pull bump release].each do |command|
        expect { described_class.validate_positional_start_at!(command, "beta") }.not_to raise_error
      end
    end

    it "is a no-op without a start-at value" do
      expect { described_class.validate_positional_start_at!("template", nil) }.not_to raise_error
      expect { described_class.validate_positional_start_at!("template", "") }.not_to raise_error
    end

    it "classifies dispatch positionality from a single source of truth" do
      expect(described_class.non_positional_dispatch?("template")).to be(true)
      expect(described_class.non_positional_dispatch?("test")).to be(true)
      expect(described_class.non_positional_dispatch?("lint")).to be(false)
      # release uses configured waves but already resumes with --only, so it is
      # not classified here and keeps its own release-specific hints.
      expect(described_class.non_positional_dispatch?("release")).to be(false)
    end
  end

  it "selects the parent member when --only names a branch sub-member" do
    rubocop = member("rubocop-lts")
    other = member("other")
    selection = described_class.new(members: [rubocop, other])

    expect(selection.apply(only: "rubocop-lts@r2_2-even-v8")).to eq([rubocop])
    expect(described_class.branch_selectors("rubocop-lts@r2_2-even-v8,rubocop-lts@main")).to eq([
      ["rubocop-lts", "r2_2-even-v8"],
      ["rubocop-lts", "main"]
    ])
  end

  it "rejects malformed branch sub-member selectors" do
    expect { described_class.branch_selectors("rubocop-lts@") }
      .to raise_error(Kettle::Family::Error, /invalid branch selector/)
    expect { described_class.branch_selectors("@r2_2-even-v8") }
      .to raise_error(Kettle::Family::Error, /invalid branch selector/)
  end

  it "rejects empty selections" do
    selection = described_class.new(members: [])

    expect { selection.apply }.to raise_error(Kettle::Family::Error, /selection is empty/)
  end

  describe "wave slicers in --only" do
    def dep_member(name, dependencies: [])
      Kettle::Family::Member.new(name: name, root: name, gemspec_path: "#{name}.gemspec", version: "1.0.0", dependencies: dependencies)
    end

    let(:alpha) { dep_member("alpha") }
    let(:beta) { dep_member("beta", dependencies: ["alpha"]) }
    let(:gamma) { dep_member("gamma", dependencies: ["alpha"]) }
    let(:delta) { dep_member("delta", dependencies: ["beta"]) }
    let(:family) { [alpha, beta, gamma, delta] }

    it "selects a single wave from inferred dependency waves" do
      selection = described_class.new(members: family)

      expect(selection.apply(only: "wave1").map(&:name)).to eq(["alpha"])
      expect(selection.apply(only: "wave2").map(&:name)).to eq(%w[beta gamma])
      expect(selection.apply(only: "wave3").map(&:name)).to eq(["delta"])
    end

    it "selects multiple waves as a union in family order" do
      selection = described_class.new(members: family)

      expect(selection.apply(only: "wave3,wave1").map(&:name)).to eq(%w[alpha delta])
      expect(selection.apply(only: "WAVE1, wave-3").map(&:name)).to eq(%w[alpha delta])
    end

    it "uses explicitly passed waves (e.g. configured release.waves) when provided" do
      configured = [[alpha, gamma], [beta], [delta]]
      selection = described_class.new(members: family, waves: configured)

      expect(selection.apply(only: "wave1").map(&:name)).to eq(%w[alpha gamma])
      expect(selection.apply(only: "wave2,wave3").map(&:name)).to eq(%w[beta delta])
    end

    it "combines wave slicers with explicit member names additively and respects --exclude" do
      selection = described_class.new(members: family)

      # Member outside the wave is added to the wave's members.
      expect(selection.apply(only: "wave1,delta").map(&:name)).to eq(%w[alpha delta])
      # Member already in the wave is a no-op (never narrows the wave).
      expect(selection.apply(only: "wave2,beta").map(&:name)).to eq(%w[beta gamma])
      expect(selection.apply(only: "wave2", exclude: "gamma").map(&:name)).to eq(["beta"])
    end

    it "intersects wave slicers with release-state tokens" do
      results = [
        release_state("alpha", "pending_release" => true),
        release_state("beta", "pending_release" => true),
        release_state("gamma", "pending_release" => false),
        release_state("delta", "pending_release" => true)
      ]
      selection = described_class.new(members: family, release_state_results: results)

      expect(selection.apply(only: "wave2,pending").map(&:name)).to eq(["beta"])
      expect(selection.apply(only: "pending,wave1,wave2").map(&:name)).to eq(%w[alpha beta])
    end

    it "intersects wave slicers and explicit member names with release-state tokens" do
      results = [
        release_state("alpha", "pending_release" => true),
        release_state("beta", "pending_release" => true),
        release_state("gamma", "pending_release" => false),
        release_state("delta", "pending_release" => true)
      ]
      selection = described_class.new(members: family, release_state_results: results)

      expect(selection.apply(only: "wave1,pending,delta").map(&:name)).to eq(%w[alpha delta])
    end

    it "rejects wave0 and out-of-range wave numbers clearly" do
      selection = described_class.new(members: family)

      expect { selection.apply(only: "wave0") }
        .to raise_error(Kettle::Family::Error, /invalid wave selector "wave0"; wave numbers start at 1/)
      expect { selection.apply(only: "wave4") }
        .to raise_error(Kettle::Family::Error, /unknown wave selector\(s\): wave4 \(available: wave1..wave3\)/)
      expect { selection.apply(only: "wave1,wave9") }
        .to raise_error(Kettle::Family::Error, /unknown wave selector\(s\): wave9 \(available: wave1..wave3\)/)
    end

    it "reports no waves available when wave list is empty" do
      selection = described_class.new(members: family, waves: [])

      expect { selection.apply(only: "wave1") }
        .to raise_error(Kettle::Family::Error, /unknown wave selector\(s\): wave1 \(no waves available\)/)
    end
  end

  describe "CI snapshot slicers" do
    let(:alpha) { member("alpha") }
    let(:beta) { member("beta") }
    let(:gamma) { member("gamma") }
    let(:delta) { member("delta") }
    let(:epsilon) { member("epsilon") }
    let(:family) { [alpha, beta, gamma, delta, epsilon] }
    let(:ci_snapshots) do
      {
        "alpha" => {code: "P", state: :ok},
        "beta" => {code: "R", state: :pending},
        "gamma" => {code: "F", state: :pending, failed: [["perf.yml", "failure", "https://example.test/1"]]},
        "delta" => {code: "U", state: :unpushed},
        "epsilon" => {code: "?", state: :error}
      }
    end

    it "selects members by CI tokens and ORs multiple CI tokens together" do
      selection = described_class.new(members: family, ci_snapshots: ci_snapshots)

      expect(selection.apply(only: "ci:pass").map(&:name)).to eq(["alpha"])
      expect(selection.apply(only: "ci:r,ci:p").map(&:name)).to eq(%w[alpha beta])
      expect(selection.apply(only: "ci:fail").map(&:name)).to eq(["gamma"])
      expect(selection.apply(only: "ci:u").map(&:name)).to eq(["delta"])
      expect(selection.apply(only: "ci:?").map(&:name)).to eq(["epsilon"])
    end

    it "ANDs release-state tokens with CI tokens and supports --exclude ci:fail" do
      results = [
        release_state("alpha", "pending_release" => true),
        release_state("beta", "pending_release" => true),
        release_state("gamma", "pending_release" => true),
        release_state("delta", "pending_release" => false),
        release_state("epsilon", "pending_release" => true)
      ]
      selection = described_class.new(members: family, release_state_results: results, ci_snapshots: ci_snapshots)

      expect(selection.apply(only: "pending,ci:r,ci:p").map(&:name)).to eq(%w[alpha beta])
      expect(selection.apply(only: "pending", exclude: "ci:fail").map(&:name)).to eq(%w[alpha beta epsilon])
      expect(selection.apply(only: "pending", exclude: "ci:f,ci:?").map(&:name)).to eq(%w[alpha beta])
    end

    it "pre-filters non-CI criteria via apply_before_ci without requiring CI snapshots" do
      results = [
        release_state("alpha", "pending_release" => true),
        release_state("beta", "pending_release" => false),
        release_state("gamma", "pending_release" => true),
        release_state("delta", "pending_release" => false),
        release_state("epsilon", "pending_release" => false)
      ]
      selection = described_class.new(members: family, release_state_results: results)

      pre_ci = selection.apply_before_ci(only: "pending,ci:pass", exclude: "gamma,ci:fail")
      expect(pre_ci.map(&:name)).to eq(["alpha"])
    end

    it "rejects unknown ci:* selectors clearly" do
      selection = described_class.new(members: family, ci_snapshots: ci_snapshots)

      expect { selection.apply(only: "ci:bogus") }
        .to raise_error(Kettle::Family::Error, /unknown CI selector\(s\): ci:bogus/)
    end

    it "reports CI codes when CI filtering empties the selection" do
      selection = described_class.new(members: [beta, gamma], ci_snapshots: ci_snapshots)

      expect { selection.apply(only: "ci:pass") }
        .to raise_error(Kettle::Family::Error, /selection is empty \(filtered by CI: beta \[R\], gamma \[F\]\)/)
    end

    it "defers downstream members transitively when an upstream pending dependency is excluded" do
      m_alpha = Kettle::Family::Member.new(name: "alpha", root: "/tmp/alpha", dependencies: [], release_dependencies: [])
      m_beta = Kettle::Family::Member.new(name: "beta", root: "/tmp/beta", dependencies: ["alpha"], release_dependencies: [])
      m_gamma = Kettle::Family::Member.new(name: "gamma", root: "/tmp/gamma", dependencies: ["beta"], release_dependencies: [])
      m_solo = Kettle::Family::Member.new(name: "solo", root: "/tmp/solo", dependencies: [], release_dependencies: [])

      result = described_class.defer_unsatisfied_dependencies(
        selected: [m_beta, m_gamma, m_solo],
        family_members: [m_alpha, m_beta, m_gamma, m_solo],
        excluded_pending_names: ["alpha"],
        ci_snapshots: {"alpha" => {code: "F"}, "beta" => {code: "P"}, "gamma" => {code: "P"}, "solo" => {code: "P"}}
      )

      expect(result[:selected].map(&:name)).to eq(["solo"])
      expect(result[:deferred].map { |entry| [entry[:member].name, entry[:dependency], entry[:root_dependency], entry[:dependency_ci]] })
        .to eq([["beta", "alpha", "alpha", "F"], ["gamma", "beta", "alpha", "F"]])
    end
  end

  def release_state(member_name, state, options = {})
    Kettle::Family::ReleaseStateResult.new(
      member_name: member_name,
      command: %w[kettle-changelog --release-state --json],
      workdir: member_name,
      status: options.fetch(:status, 0),
      success: options.fetch(:success, true),
      stdout: "",
      stderr: "",
      elapsed_seconds: 0.0,
      state: state,
      branch: options[:branch]
    )
  end

  def branch_state(member_name, branch, state, options = {})
    release_state(member_name, state, options.merge(branch: branch))
  end
end
