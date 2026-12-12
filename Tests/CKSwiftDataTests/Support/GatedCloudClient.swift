import CKSwiftData

/// Wraps a client and holds chosen calls until the test releases them, so that a
/// test decides how requests and local edits interleave.
actor GatedCloudClient: CloudDatabaseClient {
    /// The n-th call of one kind, counting from 1.
    enum Call: Hashable, Sendable {
        case fetch(Int)
        case modify(Int)
    }

    /// Where a held call waits and what it returns once released.
    enum Hold: Sendable {
        /// Waits before the request reaches the base client.
        case request
        /// Waits after the base client has answered.
        case response
        /// A fetch that waits like `response`, then reports its first record as a conflict.
        case conflictingPage
        /// A modification that waits, then reports a conflict without being forwarded.
        case rejection
    }

    private let base: any CloudDatabaseClient
    private let holds: [Call: Hold]
    private var fetchCount = 0
    private var modifyCount = 0
    private var held: [Call: CheckedContinuation<Void, Never>] = [:]
    private var arrivals: [Call: CheckedContinuation<Void, Never>] = [:]
    private var released: Set<Call> = []

    init(base: any CloudDatabaseClient, holding holds: [Call: Hold]) {
        self.base = base
        self.holds = holds
    }

    /// Suspends until the call is being held.
    func waitUntilHeld(_ call: Call) async {
        guard held[call] == nil, !released.contains(call) else { return }
        await withCheckedContinuation { arrivals[call] = $0 }
    }

    /// Lets the call continue. A call released early is not held at all.
    func release(_ call: Call) {
        released.insert(call)
        held.removeValue(forKey: call)?.resume()
    }

    func fetch(_ request: CloudRecordFetchRequest) async throws -> CloudRecordPage {
        fetchCount += 1
        let call = Call.fetch(fetchCount)
        guard let hold = holds[call] else {
            return try await base.fetch(request)
        }
        if hold == .request {
            await suspend(call)
            return try await base.fetch(request)
        }

        let page = try await base.fetch(request)
        await suspend(call)
        guard hold == .conflictingPage, let snapshot = page.snapshots.first else {
            return page
        }
        return try CloudRecordPage(
            snapshots: [],
            failures: [CloudRecordFailure(
                id: snapshot.id,
                operation: .fetch,
                error: .conflict(
                    snapshot.id,
                    expectedChangeTag: "c0",
                    actualChangeTag: snapshot.changeTag
                )
            )]
        )
    }

    func modify(
        saving mutations: [CloudRecordMutation],
        deleting recordIDs: [CloudRecordIdentifier],
        atomic: Bool
    ) async throws -> CloudModifyResult {
        modifyCount += 1
        let call = Call.modify(modifyCount)

        switch holds[call] {
        case .request:
            await suspend(call)
        case .rejection:
            guard let id = mutations.first?.id ?? recordIDs.first else { break }
            await suspend(call)
            return try CloudModifyResult(failures: [CloudRecordFailure(
                id: id,
                operation: mutations.isEmpty ? .delete : .save,
                error: .conflict(id, expectedChangeTag: "c1", actualChangeTag: "c2")
            )])
        case .response:
            let result = try await base.modify(saving: mutations, deleting: recordIDs, atomic: atomic)
            await suspend(call)
            return result
        case .conflictingPage, nil:
            break
        }
        return try await base.modify(saving: mutations, deleting: recordIDs, atomic: atomic)
    }

    private func suspend(_ call: Call) async {
        arrivals.removeValue(forKey: call)?.resume()
        guard !released.contains(call) else { return }
        await withCheckedContinuation { held[call] = $0 }
    }
}
