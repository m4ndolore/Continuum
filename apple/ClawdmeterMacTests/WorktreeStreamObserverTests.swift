import XCTest
import ClawdmeterShared
@testable import Clawdmeter

@MainActor
final class WorktreeStreamObserverTests: XCTestCase {
    private var stores: [SessionChatStore] = []

    override func tearDown() async throws {
        for store in stores {
            store.stop()
        }
        stores.removeAll()
        try await super.tearDown()
    }

    func testSyncRetriesSessionWhoseStoreWasInitiallyUnavailable() async throws {
        let session = makeSession()
        let observer = WorktreeStreamObserver()

        let unresolved = observer.sync(activeSessions: [session]) { _ in nil }

        XCTAssertTrue(unresolved, "Rows can mount before their live chat store is resident; the cable must keep retrying.")
        XCTAssertFalse(observer.isStreaming)

        let store = makeStore(sessionId: session.id)
        store.setCurrentTurnState(.streaming)

        let storeStreaming = await waitUntil {
            store.liveStatusSlice.currentTurnState == .streaming
        }
        XCTAssertTrue(storeStreaming)

        let resolved = observer.sync(activeSessions: [session]) { candidate in
            candidate.id == session.id ? store : nil
        }

        XCTAssertFalse(resolved)
        XCTAssertTrue(observer.isStreaming, "A stream already in flight must light the cable as soon as the store resolves.")
    }

    func testObserverClearsWhenObservedTurnCompletes() async throws {
        let session = makeSession()
        let store = makeStore(sessionId: session.id)
        let observer = WorktreeStreamObserver()

        store.setCurrentTurnState(.streaming)
        let storeStreaming = await waitUntil {
            store.liveStatusSlice.currentTurnState == .streaming
        }
        XCTAssertTrue(storeStreaming)

        observer.sync(activeSessions: [session]) { _ in store }
        XCTAssertTrue(observer.isStreaming)

        store.setCurrentTurnState(.completed)
        let observerCleared = await waitUntil {
            observer.isStreaming == false
        }

        XCTAssertTrue(observerCleared, "The cable should disappear on the same turn-state boundary as the chat Stop/Send state.")
    }

    private func makeStore(sessionId: UUID) -> SessionChatStore {
        let store = SessionChatStore(sessionId: sessionId, sdkOnly: true)
        store.start()
        stores.append(store)
        return store
    }

    private func makeSession(id: UUID = UUID()) -> AgentSession {
        let now = Date(timeIntervalSince1970: 1_000)
        return AgentSession(
            id: id,
            repoKey: "/tmp/repo",
            repoDisplayName: "repo",
            agent: .codex,
            model: nil,
            goal: nil,
            worktreePath: "/tmp/repo/.claude/worktrees/providence",
            tmuxWindowId: nil,
            tmuxPaneId: nil,
            status: .running,
            planText: nil,
            createdAt: now,
            lastEventAt: now,
            lastEventSeq: 0,
            mode: .worktree
        )
    }

    private func waitUntil(
        _ predicate: @escaping @MainActor () -> Bool,
        timeout: TimeInterval = 2
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return predicate()
    }
}
