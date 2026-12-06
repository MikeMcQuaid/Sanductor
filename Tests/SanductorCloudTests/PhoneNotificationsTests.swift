import CloudKit
import Foundation
@testable import SanductorCloud
import Testing

struct PhoneNotificationsTests {
    @Test
    func `a process not signed for iCloud gets no client rather than trapping`() {
        // Only the Mac reads its signature; the iPhone always has one.
        #if os(macOS)
            #expect(PhoneNotifications(bundleIdentifier: "com.mikemcquaid.Sanductor") == nil)
        #endif
        #expect(PhoneNotifications(bundleIdentifier: nil) == nil)
    }

    @Test
    func `records are one per worktree and kind on each UTC day`() {
        let start = Date(timeIntervalSince1970: 0)
        let done = PhoneNotifications.recordName(.done, path: "/repo/branch", sentAt: start)
        #expect(done == PhoneNotifications.recordName(.done, path: "/repo/branch", sentAt: start))
        #expect(done != PhoneNotifications.recordName(.blocked, path: "/repo/branch", sentAt: start))
        #expect(done != PhoneNotifications.recordName(.done, path: "/repo/other", sentAt: start))
        #expect(done.hasPrefix("done-"))
        #expect(PhoneNotifications.recordName(.done, path: "/repo", sentAt: start)
            == PhoneNotifications.recordName(.done, path: "/repo", sentAt: start.addingTimeInterval(86_399)))
        #expect(PhoneNotifications.recordName(.done, path: "/repo", sentAt: start)
            != PhoneNotifications.recordName(.done, path: "/repo", sentAt: start.addingTimeInterval(86_400)))
    }

    @Test
    func `expiry scans past fresh rows and item failures without deleting recent alerts`() async {
        let cutoff = Date.now
        let id = CKRecord.ID(recordName: "expired")
        var pages = 0
        var removed = [CKRecord.ID]()
        await #expect(throws: CKError.self) {
            try await PhoneNotifications.expirePages(before: cutoff) { (cursor: Int?) in
                pages += 1
                if cursor == nil {
                    return ([(id, .failure(CKError(.permissionFailure))), (id, .success(.distantFuture))], 1)
                }
                return ([(id, .success(cutoff)), (id, .success(nil)), (id, .failure(CKError(.unknownItem)))], nil)
            } delete: { removed += $0 }
        }
        #expect(pages == 2)
        #expect(removed == [id])
    }

    @Test
    func `delivered alerts expire and a newer copy supersedes the same phone alert`() {
        let cutoff = Date.now
        let recent = cutoff.addingTimeInterval(1)
        let ids = PhoneNotifications.obsolete([
            .init(id: "new", date: recent.addingTimeInterval(1), record: "repo"),
            .init(id: "older", date: recent, record: "repo"),
            .init(id: "other", date: recent, record: "other-repo"),
            .init(id: "local", date: recent, record: nil),
            .init(id: "legacy", date: cutoff, record: nil),
        ], before: cutoff)
        #expect(Set(ids) == ["older", "legacy"])
    }

    @Test
    func `each kind has its own subscription and published key`() {
        let subscriptions = PhoneNotificationKind.allCases.map(PhoneNotifications.subscriptionID)
        #expect(subscriptions == ["agent-done", "agent-blocked"])
        #expect(PhoneNotificationKind.allCases.map(\.defaultsKey) == ["phone-notify-done", "phone-notify-blocked"])
    }
}
