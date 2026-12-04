import Foundation

struct RecordingBookmark: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let time: TimeInterval
    var note: String

    init(id: UUID = UUID(), time: TimeInterval, note: String = "") {
        self.id = id
        self.time = max(0, time)
        self.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var timestamp: String {
        formatShortClock(time)
    }
}

enum BookmarkStore {
    static func exists(_ key: String) -> Bool {
        FileManager.default.fileExists(atPath: file(for: key).path)
    }

    static func load(_ key: String) -> [RecordingBookmark] {
        guard let data = try? Data(contentsOf: file(for: key)),
              let decoded = try? JSONDecoder().decode([RecordingBookmark].self, from: data) else {
            return []
        }
        return decoded.sorted { $0.time < $1.time }
    }

    static func save(_ bookmarks: [RecordingBookmark], for key: String) throws {
        let sorted = bookmarks.sorted { $0.time < $1.time }
        let url = file(for: key)
        if sorted.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(sorted).write(to: url, options: .atomic)
    }

    static func remove(_ key: String) {
        try? FileManager.default.removeItem(at: file(for: key))
    }

    private static func file(for key: String) -> URL {
        AppStorage.migrateLegacyDirectoriesIfNeeded()
        return AppStorage.appSupportFolder
            .appendingPathComponent("Bookmarks", isDirectory: true)
            .appendingPathComponent("\(key).json")
    }
}
