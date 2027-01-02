import Foundation
import SanductorDomain

/// A bounded snapshot followed by live JSONL records from the same byte offset.
struct RecentTranscript {
    // MARK: Internal

    static let maximumBytes = 262_144

    private(set) var entries: [TranscriptEntry] = []

    /// Publish the opening window once, then only when a visible record arrives.
    mutating func append(_ packet: Data) throws -> Bool {
        let loading = lines == nil || initialBytesRemaining > 0
        var body = packet
        if lines == nil {
            // The size line can straddle packets or share one with the first records.
            let end = packet.firstIndex(of: UInt8(ascii: "\n")) ?? packet.endIndex
            header.append(packet[..<end])
            guard header.count <= String(Int.max).utf8.count,
                  let text = String(data: header, encoding: .utf8), let size = Int(text), size >= 0
            else {
                throw RemoteError("Could not read the agent's transcript size.")
            }
            guard end < packet.endIndex else {
                return false
            }

            initialBytesRemaining = min(size, Self.maximumBytes + 1)
            lines = RemoteLines(skippingRecordsOver: Self.maximumBytes, skippingFirst: size > Self.maximumBytes)
            body = packet[end...].dropFirst()
        }
        initialBytesRemaining = max(0, initialBytesRemaining - body.count)
        let count = entries.count
        for line in try lines?.append(body) ?? [] {
            let start = entries.count
            TranscriptParser.append(line, to: &entries)
            if start < entries.count, entries[start].role == .user {
                // One Claude prompt can contain several text blocks.
                userInputs.append(entries[start].id)
                if userInputs.count > Self.maximumTurns {
                    userInputs.removeFirst()
                }
            }
        }
        guard entries.count > count else {
            return loading && initialBytesRemaining == 0
        }

        let firstID = userInputs.count == Self.maximumTurns ? userInputs[0] : 0
        var bytes = 0
        let keep = entries.suffix(Self.maximumEntries)
            .reversed()
            .prefix { entry in
                bytes += entry.text.utf8.count
                return entry.id >= firstID && bytes <= Self.maximumBytes
            }
            .count
        entries.removeFirst(entries.count - keep)
        return initialBytesRemaining == 0
    }

    // MARK: Private

    private static let maximumTurns = 3
    private static let maximumEntries = 100

    private var header: Data = .init()
    private var initialBytesRemaining = 0
    private var lines: RemoteLines?
    private var userInputs: [Int] = []
}
