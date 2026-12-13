import Foundation

enum Paths {
    static let audioExts: Set<String> = ["mp3", "m4a", "aac", "wav", "aiff", "aif", "flac", "caf"]
    static let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    static let musicDir: URL = {
        let d = documents.appendingPathComponent("Music", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    static let libraryFile = documents.appendingPathComponent("library.json")
}

struct Track: Identifiable, Codable, Hashable {
    var id = UUID()
    var fileName: String
    var title: String
    var artist: String
    var album: String
    var duration: Double
    var url: URL { Paths.musicDir.appendingPathComponent(fileName) }
}

struct Playlist: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var trackIDs: [UUID] = []
}

enum RepeatMode: String, Codable { case off, all, one }

extension Double {
    var clock: String {
        guard isFinite, self >= 0 else { return "0:00" }
        let s = Int(self), h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }
}
