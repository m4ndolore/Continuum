import XCTest
@testable import ClawdmeterShared

/// Routing decision for a cross-vendor live model switch (e.g. a Codex session
/// asked to run Opus). Pure + table-driven so the daemon `handleChangeModel`,
/// the Mac `SessionsModel.switchModel`, and `switchAgentInPlace` all agree on
/// which switches respawn a Claude PTY, which respawn a harness bridge, and
/// which are deferred — without spinning up the daemon.
final class CrossVendorSwitchTargetTests: XCTestCase {

    func test_sameVendor_isNotCrossVendor() {
        for agent: AgentKind in [.claude, .codex, .cursor, .grok, .gemini, .opencode] {
            XCTAssertEqual(crossVendorSwitchTarget(from: agent, to: agent), .notCrossVendor,
                           "\(agent.rawValue) → \(agent.rawValue) is a same-vendor swap")
        }
    }

    func test_intoClaude_spawnsClaudePty() {
        for from: AgentKind in [.codex, .cursor, .grok, .gemini] {
            XCTAssertEqual(crossVendorSwitchTarget(from: from, to: .claude), .claudePty,
                           "\(from.rawValue) → Claude must spawn a fresh Claude PTY")
        }
    }

    func test_intoReconfigurableHarness_spawnsHarness() {
        // Claude → any managed harness, and harness → a different managed harness.
        XCTAssertEqual(crossVendorSwitchTarget(from: .claude, to: .codex), .harness)
        XCTAssertEqual(crossVendorSwitchTarget(from: .claude, to: .cursor), .harness)
        XCTAssertEqual(crossVendorSwitchTarget(from: .codex, to: .cursor), .harness)
        XCTAssertEqual(crossVendorSwitchTarget(from: .grok, to: .gemini), .harness)
    }

    func test_opencodeSourceOrTarget_isDeferred() {
        // OpenCode either side has no in-place teardown/respawn analogue yet —
        // must be an honest `.unsupported`, never a silent no-op.
        if case .unsupported = crossVendorSwitchTarget(from: .opencode, to: .claude) {} else {
            XCTFail("opencode → Claude should be unsupported")
        }
        if case .unsupported = crossVendorSwitchTarget(from: .codex, to: .opencode) {} else {
            XCTFail("codex → opencode should be unsupported")
        }
        if case .unsupported = crossVendorSwitchTarget(from: .opencode, to: .codex) {} else {
            XCTFail("opencode → codex should be unsupported")
        }
    }

    func test_unknownTarget_isDeferred() {
        if case .unsupported = crossVendorSwitchTarget(from: .codex, to: .unknown) {} else {
            XCTFail("→ unknown agent should be unsupported")
        }
    }

    func test_unsupportedCarriesUserFacingReason() {
        guard case .unsupported(let reason) = crossVendorSwitchTarget(from: .codex, to: .opencode) else {
            return XCTFail("expected unsupported")
        }
        XCTAssertFalse(reason.isEmpty, "unsupported must carry user-facing copy for the toast")
    }
}

/// Quick-spawn provisioning-race reconcile decision: after a fixed-vendor "+"
/// spawn finishes, did the user's model-chip toggle outrun the launch-config
/// write? `pendingChipReconcileEntry` answers "switch the runtime to this entry"
/// vs. "nil — the chip already matches what spawned." This is the exact bug from
/// the screenshot: quick-spawn Codex, toggle to Opus 4.8 (1M) mid-load, runtime
/// stranded on Codex under an Opus chip.
final class PendingChipReconcileEntryTests: XCTestCase {

    private let catalog = ModelCatalog.bundled
    // The screenshot's pairing: Codex quick-spawn (gpt-5.5) vs. an Opus chip.
    private let opusModelId = "claude-opus-4-8-1m"
    private let codexModelId = "gpt-5.5"

    func test_chipOutranSpawn_returnsCrossVendorEntry() {
        // Spawned Codex, chip now shows a Claude model → reconcile to Claude.
        let entry = pendingChipReconcileEntry(
            spawnedAgent: .codex,
            chipModelId: opusModelId,
            chipCustomProviderId: nil,
            catalog: catalog
        )
        XCTAssertEqual(entry?.id, opusModelId)
        XCTAssertEqual(entry?.provider, .claude,
                       "Codex spawned under an Opus chip must converge the runtime to Claude")
    }

    func test_chipMatchesSpawn_returnsNil() {
        // Spawned Codex, chip is the same vendor (the spawn default) → no respawn.
        XCTAssertNil(pendingChipReconcileEntry(
            spawnedAgent: .codex,
            chipModelId: codexModelId,
            chipCustomProviderId: nil,
            catalog: catalog
        ), "a same-vendor chip must not trigger a needless reconcile respawn")
    }

    func test_noChipModel_returnsNil() {
        // The user never toggled (or the composer store hasn't a model yet).
        XCTAssertNil(pendingChipReconcileEntry(
            spawnedAgent: .codex, chipModelId: nil, chipCustomProviderId: nil, catalog: catalog))
        XCTAssertNil(pendingChipReconcileEntry(
            spawnedAgent: .codex, chipModelId: "   ", chipCustomProviderId: nil, catalog: catalog),
            "blank chip ids must resolve to nil, not crash the lookup")
    }

    func test_unknownChipModel_returnsNil() {
        // A chip id the catalog can't resolve must never force a switch.
        XCTAssertNil(pendingChipReconcileEntry(
            spawnedAgent: .codex,
            chipModelId: "model-that-does-not-exist",
            chipCustomProviderId: nil,
            catalog: catalog))
    }

    func test_claudeSpawnWithClaudeChip_returnsNil() {
        // The reverse direction: when the toggle WON the race and Claude actually
        // spawned, the live agent already matches the chip → no double-switch loop.
        XCTAssertNil(pendingChipReconcileEntry(
            spawnedAgent: .claude,
            chipModelId: opusModelId,
            chipCustomProviderId: nil,
            catalog: catalog),
            "Claude spawned under a Claude chip must not re-switch (loop guard)")
    }
}
