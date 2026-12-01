import SwiftUI

/// Music and Books share this screen: their folders, or the files of the open one.
struct LibraryScreen: View {
    @EnvironmentObject var store: Store
    let kind: String
    var openPlayer: () -> Void
    @AppStorage private var openFolder: Int   // 0: none open

    init(kind: String, openPlayer: @escaping () -> Void) {
        self.kind = kind
        self.openPlayer = openPlayer
        _openFolder = AppStorage(wrappedValue: 0, "openFolder.\(kind)")
    }

    var body: some View {
        if let folder = store.library.first(where: { $0.id == openFolder }) {
            FolderScreen(folder: folder, back: { openFolder = 0 }, openPlayer: openPlayer)
        } else {
            let folders = store.library(kind)
            VStack(spacing: 0) {
                Header(title: kind == "music" ? "Music" : "Books")
                if let error = store.error {
                    Text(error).font(Theme.text(11, .semibold)).foregroundStyle(Theme.soft)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.top, 6)
                }
                List {
                    if kind == "book", let book = folders.first(where: { $0.id == Bookmarks.lastBook }) {
                        ContinueCard(book: book, openPlayer: openPlayer)
                            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                    ForEach(folders) { folder in
                        FolderRow(folder: folder, last: folder.id == folders.last?.id)
                            .onTapGesture { openFolder = folder.id }
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                    if folders.isEmpty {
                        Text("Nothing here yet.")
                            .font(Theme.text(11, .semibold)).tracking(2).textCase(.uppercase)
                            .foregroundStyle(Theme.grey)
                            .padding(.top, 24)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .refreshable { await store.sync() }
            }
        }
    }
}

/// The book's cover, or a grey square with a note or a book.
struct FolderArt: View {
    let folder: LibFolder?
    var size: CGFloat = 20

    var body: some View {
        if let image = Files.coverImage(folder) {
            Image(uiImage: image).resizable().scaledToFit()
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        let isBook = folder?.isBook ?? false
        return Rectangle().fill(Color(white: 0.87))
            .overlay {
                Image(systemName: isBook ? "book.closed.fill" : "music.note")
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(Theme.ink)
            }
    }
}

struct FolderRow: View {
    @EnvironmentObject var store: Store
    let folder: LibFolder
    /// The last row of a list has no line under it.
    var last = false

    var body: some View {
        HStack(spacing: 12) {
            FolderArt(folder: folder).frame(width: 54, height: 54)
            VStack(alignment: .leading, spacing: 3) {
                Text(folder.name).font(Theme.text(13, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                Text(meta).font(Theme.text(12)).foregroundStyle(Theme.soft).lineLimit(1)
                if let fraction = BookProgress.fraction(folder), fraction > 0 {
                    ProgressLine(fraction: fraction, height: 3).padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            let state = store.folderState(folder)
            if state != .onPhone { Badge(state: state) }
        }
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1).opacity(last ? 0 : 1) }
        .contentShape(Rectangle())
    }

    private var meta: String {
        let count = folder.tracks.count
        var parts = ["\(count) \(count == 1 ? "file" : "files")"]
        if folder.isBook, let i = BookProgress.index(folder) { parts = ["\(i + 1) of \(count)"] }
        if let length = Fmt.length(folder.seconds) { parts.append(length) }
        return parts.joined(separator: " · ")
    }
}

/// How far into a book you are: the file you were last on, and that as a share of the whole book.
enum BookProgress {
    static func index(_ folder: LibFolder) -> Int? {
        guard let id = Bookmarks.get(folder.id) else { return nil }
        return folder.tracks.firstIndex { $0.id == id }
    }

    static func fraction(_ folder: LibFolder) -> Double? {
        guard folder.isBook, let i = index(folder), folder.seconds > 0 else { return nil }
        let before = folder.tracks[..<i].reduce(0) { $0 + ($1.durationSeconds ?? 0) }
        return (Double(before) + Positions.get(track: folder.tracks[i].id)) / Double(folder.seconds)
    }
}

/// The book you were last on, at the top of Books. Tap to open the player, or play right here.
struct ContinueCard: View {
    @EnvironmentObject var player: Player
    let book: LibFolder
    var openPlayer: () -> Void

    var body: some View {
        if let i = BookProgress.index(book) {
            let track = book.tracks[i]
            let ready = Files.hasTrack(track)
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("CONTINUE").font(Theme.text(9, .bold)).tracking(2.5).foregroundStyle(.white.opacity(0.6))
                    Text(book.name).font(Theme.text(15, .bold)).foregroundStyle(.white).lineLimit(1)
                    Text("\(track.name) · \(i + 1) of \(book.tracks.count)")
                        .font(Theme.text(12)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(.white.opacity(0.2))
                            Rectangle().fill(.white).frame(width: geo.size.width * min(BookProgress.fraction(book) ?? 0, 1))
                        }
                    }
                    .frame(height: 2)
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    player.open(track, in: book)
                    player.toggle()
                } label: {
                    Image(systemName: playing(track) ? "pause.fill" : "play.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(Theme.ink)
                        .frame(width: 52, height: 52)
                        .background(Circle().fill(.white))
                }
                .buttonStyle(.plain)
                .disabled(!ready)
                .accessibilityLabel(playing(track) ? "Pause" : "Play")
            }
            .padding(16)
            .background(Theme.ink)
            .opacity(ready ? 1 : 0.5)
            .contentShape(Rectangle())
            .onTapGesture {
                guard ready else { return }
                player.open(track, in: book)
                player.play()
                openPlayer()
            }
        }
    }

    private func playing(_ track: Track) -> Bool { player.isPlaying && player.track?.id == track.id }
}

/// One folder's files, in play order, with the switch that keeps them on the phone.
struct FolderScreen: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player
    let folder: LibFolder
    let back: () -> Void
    var openPlayer: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: back) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left").font(.system(size: 12, weight: .bold))
                    Text(folder.isBook ? "BOOKS" : "MUSIC").font(Theme.text(10, .bold)).tracking(2.5)
                }
                .foregroundStyle(Theme.ink)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Text(folder.name.uppercased())
                .font(Theme.display(40))
                .tracking(0.5)
                .foregroundStyle(Theme.ink)
                .lineLimit(2)
                .minimumScaleFactor(0.6)

            Toggle(isOn: Binding(get: { store.onPhone.contains(folder.id) }, set: { store.setOnPhone(folder, $0) })) {
                HStack(spacing: 10) {
                    Text("On phone").font(Theme.text(14, .semibold))
                    Text(ByteCountFormatter.string(fromByteCount: folder.bytes, countStyle: .file))
                        .font(Theme.text(12)).foregroundStyle(Theme.soft)
                }
            }
            .toggleStyle(InkToggleStyle())
            .frame(minHeight: 46)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }

            if folder.isBook, let i = BookProgress.index(folder), Files.hasTrack(folder.tracks[i]) {
                Button { play(folder.tracks[i]) } label: {
                    Label("Continue · \(i + 1) of \(folder.tracks.count)", systemImage: "play.fill")
                }
                .buttonStyle(BlockButtonStyle())
                .padding(.top, 12)
            }

            List {
                ForEach(Array(folder.tracks.enumerated()), id: \.element.id) { index, track in
                    TrackRow(number: index + 1, track: track, lastPlayed: folder.isBook && Bookmarks.get(folder.id) == track.id, current: player.track?.id == track.id, last: track.id == folder.tracks.last?.id)
                        .onTapGesture { play(track) }
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .refreshable { await store.sync() }
            .padding(.top, 8)
        }
        .padding(.horizontal, 20)
    }

    private func play(_ track: Track) {
        guard Files.hasTrack(track) else { return }
        player.open(track, in: folder)
        player.play()
        openPlayer()
    }
}

struct TrackRow: View {
    @EnvironmentObject var store: Store
    let number: Int
    let track: Track
    /// The book file you were last on: the only one that shows how far in you are.
    let lastPlayed: Bool
    let current: Bool
    /// The last row of a list has no line under it.
    var last = false

    var body: some View {
        let state = store.trackState(track)
        HStack(spacing: 12) {
            Group {
                if current {
                    Image(systemName: "speaker.wave.2.fill").font(.system(size: 11))
                } else {
                    Text("\(number)").font(Theme.text(12, .semibold))
                }
            }
            .foregroundStyle(current ? Theme.ink : Theme.grey)
            .frame(width: 26, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Text(track.name)
                    .font(Theme.text(13, current ? .bold : .semibold))
                    .foregroundStyle(state == .onPhone ? Theme.ink : Theme.grey)
                    .lineLimit(1)
                if lastPlayed, let total = track.durationSeconds, total > 0, Positions.get(track: track.id) > 0 {
                    ProgressLine(fraction: Positions.get(track: track.id) / Double(total), height: 3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let length = Fmt.clockLength(track.durationSeconds) {
                Text(length).font(Theme.text(12)).foregroundStyle(Theme.soft)
            }
            if state != .onPhone { Badge(state: state).scaleEffect(0.8).frame(width: 28) }
        }
        .frame(minHeight: 48)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1).opacity(last ? 0 : 1) }
        .contentShape(Rectangle())
    }
}

/// Full player for a music or audiobook file.
struct TrackPlayerView: View {
    @EnvironmentObject var player: Player
    @State private var dragging: Double?

    var body: some View {
        if let track = player.track, let folder = player.trackFolder {
            let index = folder.tracks.firstIndex(of: track) ?? 0
            VStack(alignment: .leading, spacing: 16) {
                FolderArt(folder: folder, size: 44)
                    .frame(maxWidth: .infinity)
                    .frame(height: 160)

                VStack(alignment: .leading, spacing: 10) {
                    Text(track.name.uppercased())
                        .font(Theme.display(32))
                        .tracking(0.5)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                    HStack(alignment: .bottom, spacing: 14) {
                        SpacedLabel(text: folder.name, size: 10)
                        Text("\(index + 1) of \(folder.tracks.count)")
                            .font(Theme.text(13)).foregroundStyle(Theme.soft).padding(.bottom, 8)
                    }
                }
                .padding(.horizontal, 20)

                Spacer(minLength: 0)

                VStack(spacing: 8) {
                    Scrubber(value: dragging ?? player.time, total: max(player.duration, 1)) { dragging = $0 } onEnd: {
                        player.seek(to: $0)
                        dragging = nil
                    }
                    HStack {
                        Text(Fmt.clock(dragging ?? player.time))
                        Spacer()
                        Text("-" + Fmt.clock(player.duration - (dragging ?? player.time)))
                    }
                    .font(Theme.text(12)).foregroundStyle(Theme.soft)
                }
                .padding(.horizontal, 20)

                HStack(spacing: 18) {
                    if folder.isBook { jumpButton(-1) }
                    SkipButton(forward: false) { player.skip(-10) }
                    Button { player.toggle() } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(.white)
                            .frame(width: 64, height: 64)
                            .background(Circle().fill(Theme.ink))
                            .shadow(color: .black.opacity(0.25), radius: 10, y: 8)
                    }
                    .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                    SkipButton(forward: true) { player.skip(10) }
                    if folder.isBook { jumpButton(1) }
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 24)
            }
            .padding(.bottom, 16)
            .background(Theme.background.ignoresSafeArea())
        }
    }

    private func jumpButton(_ step: Int) -> some View {
        let enabled = step < 0 || player.neighbour(step).map(Files.hasTrack) == true
        return Button { player.jump(step) } label: {
            Image(systemName: step < 0 ? "backward.end.fill" : "forward.end.fill")
                .font(.system(size: 18))
                .foregroundStyle(enabled ? Theme.ink : Theme.line)
                .frame(width: 40, height: 52)
        }
        .disabled(!enabled)
        .accessibilityLabel(step < 0 ? "Previous" : "Next")
    }
}

extension Fmt {
    /// 1834 -> "30:34", for a file's length in a list.
    static func clockLength(_ seconds: Int?) -> String? {
        guard let seconds, seconds > 0 else { return nil }
        return clock(Double(seconds))
    }
}
