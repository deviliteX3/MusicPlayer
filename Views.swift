import SwiftUI
import UniformTypeIdentifiers

// MARK: - Root

struct RootView: View {
    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var library: LibraryStore
    @Environment(\.scenePhase) private var phase
    @State private var showNowPlaying = false

    var body: some View {
        TabView {
            LibraryView().tabItem { Label("Library", systemImage: "music.note.list") }
            PlaylistsView().tabItem { Label("Playlists", systemImage: "rectangle.stack") }
            FavoritesView().tabItem { Label("Liked", systemImage: "heart.fill") }
        }
        .overlay(alignment: .bottom) {
            if player.current != nil {
                MiniPlayer(open: { showNowPlaying = true })
                    .padding(.horizontal, 8)
                    .padding(.bottom, 54)
            }
        }
        .sheet(isPresented: $showNowPlaying) { NowPlayingView() }
        .onChange(of: phase) { _, p in
            if p == .active { Task { await library.syncFolder() } }
        }
    }
}

// MARK: - Rows & menus

struct TrackRow: View {
    let track: Track
    let context: [Track]
    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var library: LibraryStore

    var body: some View {
        Button { player.play(context, startAt: track) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).lineLimit(1)
                        .foregroundStyle(player.current?.id == track.id ? Color.green : Color.primary)
                    Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if library.favorites.contains(track.id) {
                    Image(systemName: "heart.fill").font(.caption).foregroundStyle(.green)
                }
                Text(track.duration.clock).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { TrackMenu(track: track) }
    }
}

struct TrackMenu: View {
    let track: Track
    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var library: LibraryStore

    var body: some View {
        Button { player.playNext(track) } label: { Label("Play Next", systemImage: "text.insert") }
        Button { player.addToQueue(track) } label: { Label("Add to Queue", systemImage: "text.append") }
        Button { library.toggleFavorite(track) } label: {
            library.favorites.contains(track.id)
            ? Label("Remove from Liked", systemImage: "heart.slash")
            : Label("Like", systemImage: "heart")
        }
        if !library.playlists.isEmpty {
            Menu {
                ForEach(library.playlists) { p in
                    Button(p.name) { library.add(track, to: p.id) }
                }
            } label: { Label("Add to Playlist", systemImage: "plus.rectangle.on.rectangle") }
        }
    }
}

struct PlayShuffleButtons: View {
    let tracks: [Track]
    @EnvironmentObject var player: PlayerManager
    var body: some View {
        HStack(spacing: 12) {
            Button { player.play(tracks, shuffled: false) } label: {
                Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent)
            Button { player.play(tracks, shuffled: true) } label: {
                Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity)
            }.buttonStyle(.bordered)
        }
        .disabled(tracks.isEmpty)
        .listRowSeparator(.hidden)
    }
}

// MARK: - Library

struct LibraryView: View {
    enum Sort: String, CaseIterable { case recent = "Recently Added", title = "Title", artist = "Artist" }
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var player: PlayerManager
    @State private var search = ""
    @State private var sort: Sort = .recent
    @State private var showImporter = false

    private var shown: [Track] {
        let base = library.tracks.filter {
            search.isEmpty || $0.title.localizedCaseInsensitiveContains(search)
            || $0.artist.localizedCaseInsensitiveContains(search)
            || $0.album.localizedCaseInsensitiveContains(search)
        }
        switch sort {
        case .recent: return base.reversed()
        case .title: return base.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .artist: return base.sorted { $0.artist.localizedStandardCompare($1.artist) == .orderedAscending }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if !shown.isEmpty { PlayShuffleButtons(tracks: shown) }
                ForEach(shown) { TrackRow(track: $0, context: shown) }
                    .onDelete { offsets in
                        let doomed = offsets.map { shown[$0] }
                        for t in doomed { player.purge(t.id); library.delete(t) }
                    }
            }
            .contentMargins(.bottom, 72, for: .scrollContent)
            .overlay {
                if library.tracks.isEmpty {
                    ContentUnavailableView("No Music Yet", systemImage: "music.note",
                        description: Text("Tap + to import MP3 files from the Files app."))
                } else if shown.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
                if library.isImporting {
                    ProgressView("Importing…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .navigationTitle("Library")
            .searchable(text: $search)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Picker("Sort", selection: $sort) { ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    } label: { Image(systemName: "arrow.up.arrow.down") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showImporter = true } label: { Image(systemName: "plus") }
                }
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.audio, .folder], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { Task { await library.importURLs(urls) } }
            }
            .alert("Import", isPresented: Binding(get: { library.message != nil }, set: { if !$0 { library.message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(library.message ?? "") }
        }
    }
}

// MARK: - Liked

struct FavoritesView: View {
    @EnvironmentObject var library: LibraryStore
    var body: some View {
        NavigationStack {
            let liked = library.likedTracks
            List {
                if !liked.isEmpty { PlayShuffleButtons(tracks: liked) }
                ForEach(liked) { TrackRow(track: $0, context: liked) }
            }
            .contentMargins(.bottom, 72, for: .scrollContent)
            .overlay {
                if liked.isEmpty {
                    ContentUnavailableView("No Liked Songs", systemImage: "heart",
                        description: Text("Press and hold a song, then choose Like."))
                }
            }
            .navigationTitle("Liked Songs")
        }
    }
}

// MARK: - Playlists

struct PlaylistsView: View {
    @EnvironmentObject var library: LibraryStore
    @State private var showNew = false
    @State private var name = ""

    var body: some View {
        NavigationStack {
            List {
                ForEach(library.playlists) { p in
                    NavigationLink(value: p.id) {
                        VStack(alignment: .leading) {
                            Text(p.name)
                            Text("\(p.trackIDs.count) songs").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { offsets in offsets.map { library.playlists[$0].id }.forEach(library.deletePlaylist) }
            }
            .contentMargins(.bottom, 72, for: .scrollContent)
            .overlay {
                if library.playlists.isEmpty {
                    ContentUnavailableView("No Playlists", systemImage: "rectangle.stack",
                        description: Text("Tap + to create one."))
                }
            }
            .navigationTitle("Playlists")
            .navigationDestination(for: UUID.self) { PlaylistDetailView(id: $0) }
            .toolbar {
                Button { name = ""; showNew = true } label: { Image(systemName: "plus") }
            }
            .alert("New Playlist", isPresented: $showNew) {
                TextField("Name", text: $name)
                Button("Create") { library.createPlaylist(named: name) }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
}

struct PlaylistDetailView: View {
    let id: UUID
    @EnvironmentObject var library: LibraryStore
    @State private var showRename = false
    @State private var name = ""

    var body: some View {
        let tracks = library.tracks(in: id)
        let title = library.playlists.first { $0.id == id }?.name ?? "Playlist"
        List {
            if !tracks.isEmpty { PlayShuffleButtons(tracks: tracks) }
            ForEach(tracks) { TrackRow(track: $0, context: tracks) }
                .onDelete { library.remove(at: $0, from: id) }
                .onMove { library.move(from: $0, to: $1, in: id) }
        }
        .contentMargins(.bottom, 72, for: .scrollContent)
        .overlay {
            if tracks.isEmpty {
                ContentUnavailableView("Empty Playlist", systemImage: "music.note",
                    description: Text("Press and hold a song in your Library and choose Add to Playlist."))
            }
        }
        .navigationTitle(title)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Rename") { name = title; showRename = true }
                    EditButton()
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .alert("Rename Playlist", isPresented: $showRename) {
            TextField("Name", text: $name)
            Button("Save") { library.rename(id, to: name) }
            Button("Cancel", role: .cancel) {}
        }
    }
}

// MARK: - Mini player

struct MiniPlayer: View {
    let open: () -> Void
    @EnvironmentObject var player: PlayerManager

    var body: some View {
        if let t = player.current {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Button(action: open) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(t.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Button { player.toggle() } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title3)
                    }
                    Button { player.next() } label: { Image(systemName: "forward.fill").font(.title3) }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                ProgressView(value: min(player.currentTime, max(player.duration, 1)), total: max(player.duration, 1))
                    .progressViewStyle(.linear).padding(.horizontal, 14).padding(.bottom, 6)
            }
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .shadow(radius: 4, y: 2)
        }
    }
}

// MARK: - Now playing

struct NowPlayingView: View {
    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var library: LibraryStore
    @State private var showQueue = false

    var body: some View {
        VStack(spacing: 22) {
            Group {
                if let img = player.artwork {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    ZStack {
                        Rectangle().fill(Color.gray.opacity(0.25))
                        Image(systemName: "music.note").font(.system(size: 80)).foregroundStyle(.secondary)
                    }
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .shadow(radius: 10, y: 6)

            if let t = player.current {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(t.title).font(.title3.bold()).lineLimit(2)
                        Text(t.artist).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button { library.toggleFavorite(t) } label: {
                        Image(systemName: library.favorites.contains(t.id) ? "heart.fill" : "heart").font(.title2)
                    }
                }
            }

            VStack(spacing: 4) {
                Slider(value: $player.currentTime, in: 0...max(player.duration, 1)) { editing in
                    player.isScrubbing = editing
                    if !editing { player.seek(to: player.currentTime) }
                }
                HStack {
                    Text(player.currentTime.clock)
                    Spacer()
                    Text("-" + max(player.duration - player.currentTime, 0).clock)
                }
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }

            HStack {
                Button { player.toggleShuffle() } label: {
                    Image(systemName: "shuffle").foregroundStyle(player.shuffle ? Color.green : Color.primary)
                }
                Spacer()
                Button { player.previous() } label: { Image(systemName: "backward.fill").font(.title) }
                Spacer()
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 68))
                }
                Spacer()
                Button { player.next() } label: { Image(systemName: "forward.fill").font(.title) }
                Spacer()
                Button { player.cycleRepeat() } label: {
                    Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                        .foregroundStyle(player.repeatMode == .off ? Color.primary : Color.green)
                }
            }
            .font(.title2).buttonStyle(.plain)

            HStack {
                Menu {
                    ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { r in
                        Button { player.setRate(Float(r)) } label: {
                            if Float(r) == player.rate { Label("\(r, specifier: "%g")×", systemImage: "checkmark") }
                            else { Text("\(r, specifier: "%g")×") }
                        }
                    }
                } label: { Label("\(player.rate, specifier: "%g")×", systemImage: "speedometer") }
                Spacer()
                Menu {
                    ForEach([15, 30, 45, 60], id: \.self) { m in
                        Button("\(m) minutes") { player.setSleepTimer(minutes: m) }
                    }
                    if player.sleepEndsAt != nil { Button("Turn Off", role: .destructive) { player.setSleepTimer(minutes: nil) } }
                } label: {
                    Image(systemName: player.sleepEndsAt != nil ? "moon.zzz.fill" : "moon.zzz")
                }
                Spacer()
                Button { showQueue = true } label: { Image(systemName: "list.bullet") }
            }
            .font(.title3).padding(.top, 4)
        }
        .padding(24)
        .sheet(isPresented: $showQueue) { QueueView() }
    }
}

struct QueueView: View {
    @EnvironmentObject var player: PlayerManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(player.queue.enumerated()), id: \.offset) { i, t in
                    Button { player.jump(to: i) } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(t.title).lineLimit(1)
                                    .foregroundStyle(i == player.index ? Color.green : Color.primary)
                                Text(t.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if i == player.index { Image(systemName: "speaker.wave.2.fill").foregroundStyle(.green) }
                        }
                    }.buttonStyle(.plain)
                    .deleteDisabled(i == player.index)
                }
                .onDelete { offsets in offsets.sorted(by: >).forEach { player.removeFromQueue(at: $0) } }
            }
            .navigationTitle("Queue")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
