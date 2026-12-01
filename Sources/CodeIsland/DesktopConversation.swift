import Foundation
import CodeIslandCore

/// A conversation the user opened in one of the four desktop clients.
enum DesktopConversation: Hashable, Sendable {
    case claude(String), codex(String), hermes(String), antigravity(String)

    init?(session: SessionSnapshot, id: String) {
        switch session.source {
        case "claude":
            guard let host = session.claudeDesktopSessionId, ClaudeDesktopCodeSession.isValidHostSessionId(host) else { return nil }
            self = .claude(host)
        case "codex" where session.isNativeAppMode:
            let thread = session.providerSessionId ?? id
            self = .codex(thread.hasPrefix("codexapp:") ? String(thread.dropFirst("codexapp:".count)) : thread)
        case "hermes" where session.isNativeAppMode && id.hasPrefix("hermes:"):
            self = .hermes(String(id.dropFirst("hermes:".count)))
        case "google-antigravity" where session.isNativeAppMode && UUID(uuidString: id) != nil:
            self = .antigravity(id)
        default:
            return nil
        }
    }

    func lastViewed(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Date? {
        switch self {
        case .antigravity(let id):
            guard UUID(uuidString: id) != nil else { return nil }
            let path = home.appendingPathComponent(".gemini/antigravity/annotations/\(id).pbtxt")
            guard let record = try? String(contentsOf: path, encoding: .utf8),
                  record.range(of: #"\bmarked_as_unread\s*:\s*true\b"#, options: .regularExpression) == nil,
                  let stamp = record.range(of: #"\blast_user_view_time\s*:?[\s]*\{[^}]*\}"#, options: .regularExpression)
            else { return nil }
            let fields = record[stamp]
            func number(_ field: String) -> Double? {
                guard let r = fields.range(of: "\\b" + field + #"\s*:\s*\d+"#, options: .regularExpression) else { return nil }
                return Double(fields[r].split(separator: ":")[1].trimmingCharacters(in: .whitespacesAndNewlines))
            }
            guard let seconds = number("seconds") else { return nil }
            return Date(timeIntervalSince1970: seconds + (number("nanos") ?? 0) / 1_000_000_000)
        case .claude, .codex, .hermes:
            return nil
        }
    }

}

/// Claude Desktop's Code tab publishes the host session when a conversation is
/// selected in its sidebar. Its session record's lastFocusedAt also changes on forks.
/// Being in Claude Desktop at all counts as having seen every Claude conversation
/// (Jarvis, 11-19: 「进 Claude 就全清」).
struct ClaudeDesktopFocus {
    static let file = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Claude/main.log")
    struct Cursor: Equatable, Sendable {
        let inode: UInt64
        let size: UInt64
        init?(file: URL = ClaudeDesktopFocus.file) {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
                  let number = attrs[.systemFileNumber] as? NSNumber, let bytes = attrs[.size] as? NSNumber else { return nil }
            inode = number.uint64Value
            size = bytes.uint64Value
        }
    }
    var selected: String?
    private var visits: [String: (date: Date, offset: UInt64)] = [:]
    private var inode: UInt64?

    init(file: URL = Self.file) {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }
        var stat = Darwin.stat()
        guard fstat(handle.fileDescriptor, &stat) == 0 else { return }
        inode = UInt64(stat.st_ino)
        let end = UInt64(stat.st_size)
        let start = end > 262_144 ? end - 262_144 : 0
        guard (try? handle.seek(toOffset: start)) != nil,
              let data = try? handle.read(upToCount: Int(end - start)) else { return }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = .current
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let prefix = Data(" [info] [CCD] LocalSessions.setFocusedSession: sessionId=".utf8)
        var pos = data.startIndex
        while let newline = data[pos...].firstIndex(of: 10) {
            let line = data[pos..<newline]
            defer { pos = newline + 1 }
            guard line.count >= 19 + prefix.count, line.dropFirst(19).starts(with: prefix) else { continue }
            let id = String(decoding: line.dropFirst(19 + prefix.count), as: UTF8.self)
            selected = ClaudeDesktopCodeSession.isValidHostSessionId(id) ? id : nil
            if let selected, let date = format.date(from: String(decoding: line.prefix(19), as: UTF8.self)) {
                visits[selected] = (date, start + UInt64(pos))
            }
        }
    }

    func saw(_ host: String, since finishedAt: Date, cursor: Cursor?, frontmost: Bool) -> Bool {
        if frontmost { return true }
        guard let visit = visits[host] else { return false }
        if let cursor, inode == cursor.inode, visit.offset >= cursor.size { return true }
        return visit.date >= finishedAt
    }
}
