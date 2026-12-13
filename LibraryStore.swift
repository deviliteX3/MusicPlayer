import Foundation
import AVFoundation
import UIKit

/// Nonisolated helpers for reading audio metadata.
enum Media {
    static func makeTrack(_ url: URL) async -> Track {
        let asset = AVURLAsset(url: url)
        var dur = (try? await asset.load(.duration).seconds) ?? 0
        if !dur.isFinite { dur = 0 }
        let meta = (try? await asset.load(.commonMetadata)) ?? []

        func text(_ id: AVMetadataIdentifier) async -> String? {
            guard let item = AVMetadataItem.metadataItems(from: meta, filteredByIdentifier: id).first else { return nil }
            let s = (try? await item.load(.stringValue))?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (s?.isEmpty == false) ? s : nil
        }
        return Track(
            fileName: url.lastPathComponent,
            title: await text(.commonIdentifierTitle) ?? url.deletingPathExtension().lastPathComponent,
            artist: await text(.commonIdentifierArtist) ?? "Unknown Artist",
            album: await text(.commonIdentifierAlbumName) ?? "Unknown Album",
            duration: dur
        )
    }

    static func artwork(for url: URL) async -> UIImage? {
        let asset = AVURLAsset(url: url)
        guard let meta = try? await asset.load(.commonMetadata),
              let item = AVMetadataItem.metadataItems(from: meta, filteredByIdentifier: .commonIdentifierArtwork).first,
              let data = try? await item.load(.dataValue) else { return nil }
        return UIImage(data: data)
    }

    /// Copies audio file(s) (or every audio file inside a folder) into the app's Music folder.
    static func copyAudio(from url: URL) -> Int {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        var sources: [URL] = []
        if isDir.boolValue {
            if let e = fm.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                for case let f as URL in e where Paths.audioExts.contains(f.pathExtension.lowercased()) {
                    sources.append(f)
                }
            }
        } else if Paths.audioExts.contains(url.pathExtension.lowercased()) {
            sources = [url]
        }
        var count = 0
        for src in sources {
            let dest = Paths.musicDir.appendingPathComponent(src.lastPathComponent)
            if fm.fileExists(atPath: dest.path) { continue }
            var err: NSError?
            // Coordinated read also triggers iCloud downloads for not-yet-downloaded files.
            NSFileCoordinator().coordinate(readingItemAt: src, options: [], error: &err) { readURL in
                if (try? fm.copyItem(at: readURL, to: dest)) != nil { count += 1 }
            }
        }
        return count
    }
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var tracks: [Track] = []
    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var favorites: Set<UUID> = []
    @Published var isImporting = false
    @Published var message: String?

    private struct Snapshot: Codable { var tracks: [Track]; var playlists: [Playlist]; var favorites: [UUID] }
    private var syncing = false
    private var resync = false

    init() {
        if let data = try? Data(contentsOf: Paths.libraryFile),
           let s = try? JSONDecoder().decode(Snapshot.self, from: data) {
            tracks = s.tracks; playlists = s.playlists; favorites = Set(s.favorites)
        }
        Task { await syncFolder() }
    }

    private func save() {
        let snap = Snapshot(tracks: tracks, playlists: playlists, favorites: Array(favorites))
        if let data = try? JSONEncoder().encode(snap) {
            try? data.write(to: Paths.libraryFile, options: .atomic)
        }
    }

    // MARK: Import / sync

    func importURLs(_ urls: [URL]) async {
        isImporting = true
        var copied = 0
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            copied += await Task.detached { Media.copyAudio(from: url) }.value
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        await syncFolder()
        isImporting = false
        message = copied > 0 ? "Imported \(copied) song\(copied == 1 ? "" : "s")."
                             : "No new audio files were imported (already added, or unsupported type)."
    }

    /// Makes the library match the Music folder (also picks up files dropped in via the Files app).
    func syncFolder() async {
        if syncing { resync = true; return }
        syncing = true
        repeat { resync = false; await performSync() } while resync
        syncing = false
    }

    private func performSync() async {
        let files = (try? FileManager.default.contentsOfDirectory(at: Paths.musicDir, includingPropertiesForKeys: nil)) ?? []
        let audio = files.filter { Paths.audioExts.contains($0.pathExtension.lowercased()) }
        let names = Set(audio.map(\.lastPathComponent))
        tracks.removeAll { !names.contains($0.fileName) }
        let known = Set(tracks.map(\.fileName))
        for f in audio.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where !known.contains(f.lastPathComponent) {
            let t = await Media.makeTrack(f)
            if !tracks.contains(where: { $0.fileName == t.fileName }) { tracks.append(t) }
        }
        let ids = Set(tracks.map(\.id))
        favorites = favorites.filter { ids.contains($0) }
        for i in playlists.indices { playlists[i].trackIDs.removeAll { !ids.contains($0) } }
        save()
    }

    func delete(_ track: Track) {
        try? FileManager.default.removeItem(at: track.url)
        tracks.removeAll { $0.id == track.id }
        favorites.remove(track.id)
        for i in playlists.indices { playlists[i].trackIDs.removeAll { $0 == track.id } }
        save()
    }

    // MARK: Favorites

    func toggleFavorite(_ t: Track) {
        if favorites.contains(t.id) { favorites.remove(t.id) } else { favorites.insert(t.id) }
        save()
    }

    // MARK: Playlists

    @discardableResult
    func createPlaylist(named name: String) -> UUID {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = Playlist(name: n.isEmpty ? "New Playlist" : n)
        playlists.append(p); save()
        return p.id
    }

    func deletePlaylist(_ id: UUID) { playlists.removeAll { $0.id == id }; save() }

    func rename(_ id: UUID, to name: String) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].name = name; save()
    }

    func add(_ t: Track, to id: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == id }),
              !playlists[i].trackIDs.contains(t.id) else { return }
        playlists[i].trackIDs.append(t.id); save()
    }

    func remove(at offsets: IndexSet, from id: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].trackIDs.remove(atOffsets: offsets); save()
    }

    func move(from: IndexSet, to: Int, in id: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].trackIDs.move(fromOffsets: from, toOffset: to); save()
    }

    func tracks(in id: UUID) -> [Track] {
        guard let p = playlists.first(where: { $0.id == id }) else { return [] }
        let map = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        return p.trackIDs.compactMap { map[$0] }
    }

    var likedTracks: [Track] { tracks.filter { favorites.contains($0.id) } }
}
