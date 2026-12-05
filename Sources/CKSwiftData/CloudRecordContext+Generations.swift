import Foundation

extension CloudRecordContext {
    func bumpRevision(for id: CloudRecordIdentifier) {
        nextRevision &+= 1
        revisions[id] = nextRevision
    }

    func beginFetchGeneration() -> UInt64 {
        nextFetchGeneration &+= 1
        return nextFetchGeneration
    }

    func acceptFetchGeneration(
        for id: CloudRecordIdentifier,
        generation: UInt64
    ) -> Bool {
        guard generation >= (latestFetchGenerations[id] ?? 0) else { return false }
        latestFetchGenerations[id] = generation
        return true
    }

    func acceptDiscardFetchGeneration(
        for id: CloudRecordIdentifier,
        generation: UInt64
    ) -> Bool {
        guard generation >= (latestDiscardFetchGenerations[id] ?? 0) else {
            return false
        }
        latestDiscardFetchGenerations[id] = generation
        return true
    }

    func shouldSkipOrdinaryFetch(
        for id: CloudRecordIdentifier,
        discardEpochAtStart: UInt64,
        discardWasInFlightAtStart: Bool
    ) -> Bool {
        guard let barrierEpoch = discardBarrierEpochs[id] else { return false }
        return barrierEpoch > discardEpochAtStart ||
            (discardWasInFlightAtStart && barrierEpoch == discardEpochAtStart)
    }

    func beginSaveGeneration() -> UInt64 {
        nextSaveGeneration &+= 1
        return nextSaveGeneration
    }

    func acceptSaveGeneration(
        for id: CloudRecordIdentifier,
        generation: UInt64
    ) -> Bool {
        guard generation >= (latestSaveGenerations[id] ?? 0) else { return false }
        latestSaveGenerations[id] = generation
        return true
    }
}
