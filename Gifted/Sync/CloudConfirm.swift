//
//  CloudConfirm.swift
//  Gifted
//
//  CloudKit can report a failed zone inside a call that didn't throw, so zone saves
//  and deletes are confirmed by each zone's own result, never by the call returning.
//

import CloudKit

enum CloudConfirm {
    /// Throws unless every zone was saved.
    static func zonesSaved(_ results: [CKRecordZone.ID: Result<CKRecordZone, Error>],
                           _ zoneIDs: [CKRecordZone.ID]) throws {
        for zoneID in zoneIDs {
            guard let result = results[zoneID] else { throw CKError(.serverResponseLost) }
            _ = try result.get()
        }
    }

    /// Throws unless every zone was deleted. A zone that was already gone counts.
    static func zonesDeleted(_ results: [CKRecordZone.ID: Result<Void, Error>],
                             _ zoneIDs: [CKRecordZone.ID]) throws {
        for zoneID in zoneIDs {
            guard let result = results[zoneID] else { throw CKError(.serverResponseLost) }
            do {
                try result.get()
            } catch let error as CKError where isAlreadyGone(error) {
                continue
            }
        }
    }

    static func isAlreadyGone(_ error: CKError) -> Bool {
        [.zoneNotFound, .userDeletedZone, .unknownItem].contains(error.code)
    }
}
