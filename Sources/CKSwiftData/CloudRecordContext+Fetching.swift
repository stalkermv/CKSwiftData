import Foundation

extension CloudRecordContext {
    /// Fetches one page and merges only records without local changes.
    public func fetch(
        _ request: CloudRecordFetchRequest,
        retryPolicy: CloudRetryPolicy = .none
    ) async throws -> CloudRecordPage {
        let fetchGeneration = beginFetchGeneration()
        let discardEpochAtStart = discardRefreshEpochs[request.modelID] ?? 0
        let discardWasInFlightAtStart = (activeDiscardRefreshes[request.modelID] ?? 0) > 0
        let startingRevisions = revisions
        let startingStates = states
        let page = try await store.fetch(request, retryPolicy: retryPolicy)
        for snapshot in page.snapshots {
            guard shouldSkipOrdinaryFetch(
                for: snapshot.id,
                discardEpochAtStart: discardEpochAtStart,
                discardWasInFlightAtStart: discardWasInFlightAtStart
            ) == false else { continue }
            let revisionAtStart = startingRevisions[snapshot.id] ?? 0
            let revisionNow = revisions[snapshot.id] ?? 0
            let stateAtStart = startingStates[snapshot.id] ?? .detached
            let stateNow = states[snapshot.id] ?? .detached
            guard revisionAtStart == revisionNow, stateAtStart == stateNow else {
                // A local transition completed while the request was in
                // flight. The page is stale for this identity; keep the
                // newer local snapshot and let the typed layer preserve any
                // direct setter that is still visible on the bound model.
                continue
            }
            let previousFetchGeneration = latestFetchGenerations[snapshot.id]
            guard acceptFetchGeneration(for: snapshot.id, generation: fetchGeneration) else {
                continue
            }
            if mergeFetched(snapshot) == false {
                if let previousFetchGeneration {
                    latestFetchGenerations[snapshot.id] = previousFetchGeneration
                } else {
                    latestFetchGenerations.removeValue(forKey: snapshot.id)
                }
            }
        }
        mergeFetchFailures(
            page.failures.filter {
                shouldSkipOrdinaryFetch(
                    for: $0.id,
                    discardEpochAtStart: discardEpochAtStart,
                    discardWasInFlightAtStart: discardWasInFlightAtStart
                ) == false
            },
            generation: fetchGeneration,
            startingRevisions: startingRevisions,
            startingStates: startingStates
        )
        return page
    }

    /// Re-fetches a page. When `discardLocalChanges` is true, local staged
    /// changes for the returned records are rolled back before merging.
    public func refresh(
        _ request: CloudRecordFetchRequest,
        discardLocalChanges: Bool = false,
        retryPolicy: CloudRetryPolicy = .none
    ) async throws -> CloudRecordPage {
        guard discardLocalChanges else {
            return try await fetch(request, retryPolicy: retryPolicy)
        }
        guard request.desiredFields.isEmpty else {
            throw CloudContextError.partialRefreshRequiresFullFetch(request.modelID)
        }
        let fetchGeneration = beginFetchGeneration()
        let discardEpochAtStart = discardRefreshEpochs[request.modelID] ?? 0
        let startingMutations = stagedMutations
        let startingDeletes = stagedDeletes
        let startingCommittedSaveGenerations = latestCommittedSaveGenerations
        let discardEpochForRequest = discardEpochAtStart &+ 1
        discardRefreshEpochs[request.modelID] = discardEpochForRequest
        activeDiscardRefreshes[request.modelID, default: 0] += 1
        defer {
            let remaining = (activeDiscardRefreshes[request.modelID] ?? 1) - 1
            if remaining > 0 {
                activeDiscardRefreshes[request.modelID] = remaining
            } else {
                activeDiscardRefreshes.removeValue(forKey: request.modelID)
            }
        }
        let startingStates = states
        let startingRevisions = revisions
        let page = try await store.fetch(request, retryPolicy: retryPolicy)
        for snapshot in page.snapshots {
            if startingStates[snapshot.id] != nil,
               states[snapshot.id] == nil,
               revisions[snapshot.id] == nil
            {
                // An explicit detach completed while the discard request
                // was in flight. Do not let the older response resurrect
                // the identity-map entry.
                continue
            }
            guard latestCommittedSaveGenerations[snapshot.id] ==
                startingCommittedSaveGenerations[snapshot.id]
            else {
                // A newer successful save already established a server
                // baseline; this discard response was captured too early
                // and must not roll that state back.
                continue
            }
            guard acceptDiscardFetchGeneration(
                for: snapshot.id,
                generation: fetchGeneration
            ) else { continue }
            try mergeDiscardedFetched(
                snapshot,
                startingMutation: startingMutations[snapshot.id],
                hadStartingDelete: startingDeletes.contains(snapshot.id)
            )
            discardBarrierEpochs[snapshot.id] = discardEpochForRequest
        }
        // Records the page could not read keep their local state, but their
        // failure must be visible through `lastFailure(for:)` exactly as after
        // an ordinary fetch.
        mergeFetchFailures(
            page.failures,
            generation: fetchGeneration,
            startingRevisions: startingRevisions,
            startingStates: startingStates
        )
        return page
    }
}
