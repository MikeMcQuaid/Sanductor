import CloudKit
import Foundation
import os
import UserNotifications

extension PhoneNotifications {
    /// Runs on either device, including when sending or receiving has since been disabled.
    public static func removeExpired() async {
        let center = UNUserNotificationCenter.current()
        let cutoff = Date.now.addingTimeInterval(-lifetime)
        let delivered = await center.deliveredNotifications().map { note in
            Delivered(
                id: note.request.identifier,
                date: note.date,
                record: recordID(of: note.request.content.userInfo)?.recordName,
            )
        }
        center.removeDeliveredNotifications(withIdentifiers: obsolete(delivered, before: cutoff))
        guard let cloud = PhoneNotifications(), await cloud.accountIsAvailable() else {
            return
        }

        do {
            try await cloud.removeExpired(before: cutoff)
        } catch {
            Logger().error("Expiring Sanductor alerts: \(error.localizedDescription)")
        }
    }

    struct Delivered {
        let id: String
        let date: Date
        let record: String?
    }

    static func obsolete(_ delivered: [Delivered], before cutoff: Date) -> [String] {
        var seen = Set<String>()
        return delivered.sorted { $0.date > $1.date }.compactMap { note in
            if note.date <= cutoff || note.record.map({ seen.insert($0).inserted == false }) == true {
                return note.id
            }
            return nil
        }
    }

    static let secondsPerDay = 86_400
    static let lifetime: TimeInterval = 604_800

    typealias RecordDate = (CKRecord.ID, Result<Date?, any Error>)

    /// A missing row may have been swept on another device. Other item errors
    /// are reported after processing the remaining pages.
    static func expirePages<Cursor>(
        before cutoff: Date,
        read: (Cursor?) async throws -> ([RecordDate], Cursor?),
        delete: ([CKRecord.ID]) async throws -> Void,
    ) async throws {
        var cursor: Cursor?
        var failure: any Error?
        repeat {
            try Task.checkCancellation()
            let (rows, next) = try await read(cursor)
            var expired = [CKRecord.ID]()
            for (id, result) in rows {
                do {
                    if let date = try result.get(), date <= cutoff {
                        expired.append(id)
                    }
                } catch CKError.unknownItem {
                    continue
                } catch {
                    failure = error
                }
            }
            if expired.isEmpty == false {
                do {
                    try await delete(expired)
                } catch {
                    failure = error
                }
            }
            cursor = next
        } while cursor != nil
        if let failure {
            throw failure
        }
    }

    private func removeExpired(before cutoff: Date) async throws {
        let database = cloud.container.privateCloudDatabase
        // The deployed schema already indexes record IDs. Fetch only system fields.
        let query = CKQuery(recordType: Self.recordType, predicate: NSPredicate(value: true))
        let batch = 100
        try await Self.expirePages(before: cutoff) { (cursor: CKQueryOperation.Cursor?) in
            let page =
                if let cursor {
                    try await database.records(continuingMatchFrom: cursor, desiredKeys: [], resultsLimit: batch)
                } else {
                    try await database.records(matching: query, desiredKeys: [], resultsLimit: batch)
                }
            return (page.matchResults.map { ($0.0, $0.1.map(\.modificationDate)) }, page.queryCursor)
        } delete: { expired in
            let (_, deleted) = try await database.modifyRecords(saving: [], deleting: expired, atomically: false)
            for result in deleted.values {
                do {
                    try result.get()
                } catch CKError.unknownItem {
                    continue
                }
            }
        }
    }
}
