import SwiftUI

/// Folder tabs: small spaced capitals, the chosen one underlined.
struct FolderTabs: View {
    let folders: [String]
    @Binding var selected: String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            // The gaps around each label are part of its tap area, up to the ridge above.
            HStack(spacing: 0) {
                ForEach(folders, id: \.self) { name in
                    Button { selected = name } label: {
                        SpacedLabel(text: name, active: name == selected)
                            .padding(.horizontal, 11)
                            .padding(.top, 14)
                            .padding(.bottom, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
        }
    }
}

struct ItemRow: View {
    @EnvironmentObject var store: Store
    let item: Item
    var listened = false
    /// The last row of a list has no line under it.
    var last = false

    var body: some View {
        HStack(spacing: 12) {
            Thumb(item: item).frame(width: 96, height: 54)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.displayTitle)
                    .font(Theme.text(13, .semibold))
                    .foregroundStyle(listened ? Theme.soft : Theme.ink)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    if item.pinned {
                        Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(Theme.ink)
                    }
                    Text(listened ? "Listened \(Fmt.day(item.listenedAt) ?? "")" : item.meta)
                        .font(Theme.text(12))
                        .foregroundStyle(Theme.soft)
                        .lineLimit(1)
                }
                if !listened, let total = item.durationSeconds, total > 0, Positions.get(item.id) > 0 {
                    ProgressLine(fraction: Positions.get(item.id) / Double(total), height: 3)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // On the phone is the normal case, and Listened needs no mark either.
            if !listened && store.state(item) != .onPhone {
                Badge(state: store.state(item))
            }
        }
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1).opacity(last ? 0 : 1) }
        .contentShape(Rectangle())
    }
}

/// The round status mark on the right of a row.
struct Badge: View {
    let state: RowState

    var body: some View {
        ZStack {
            switch state {
            case .onPhone:
                Circle().fill(Theme.ink)
                Image(systemName: "checkmark").font(.system(size: 12, weight: .heavy)).foregroundStyle(.white)
            case .phoneDownloading(let p), .serverDownloading(let p?):
                Circle().stroke(Theme.ink.opacity(0.15), lineWidth: 2)
                Circle().trim(from: 0, to: CGFloat(p) / 100).stroke(Theme.ink, lineWidth: 2).rotationEffect(.degrees(-90))
                Text("\(p)%").font(Theme.text(8, .bold))
            case .serverDownloading(nil), .onServer, .waiting:
                Circle().stroke(Color(white: 0.71), lineWidth: 2)
                Image(systemName: "cloud").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.grey)
            case .serverRaising:
                Circle().stroke(Theme.ink, lineWidth: 2)
                Image(systemName: "speaker.wave.2.fill").font(.system(size: 10, weight: .semibold))
            case .failed:
                Circle().stroke(Color(white: 0.71), lineWidth: 2)
                Image(systemName: "exclamationmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.grey)
            }
        }
        .foregroundStyle(Theme.ink)
        .frame(width: 30, height: 30)
        .frame(width: 34)
        .accessibilityLabel(label)
    }

    private var label: String {
        switch state {
        case .onPhone: "On phone"
        case .phoneDownloading, .serverDownloading: "Downloading"
        case .serverRaising: "Making louder"
        case .onServer, .waiting: "Still on the server"
        case .failed: "Download failed"
        }
    }
}

struct ProgressLine: View {
    let fraction: Double
    var height: CGFloat = 5

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.line)
                Capsule()
                    .fill(LinearGradient(colors: [Theme.ink, Color(white: 0.53)], startPoint: .leading, endPoint: .trailing))
                    .frame(width: geo.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: height)
    }
}

/// Pods: what's left to listen to, with the listened ones folded away at the bottom.
struct ListScreen: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player
    @AppStorage("folder") private var folder = "All"
    @AppStorage("showListened") private var showListened = false
    /// The row whose swipe buttons are showing.
    @State private var openRow: Int?
    /// The row sliding to its new place after a pin, drawn over the others on its way.
    @State private var moving: Int?
    var openPlayer: () -> Void

    var body: some View {
        let items = store.todo(in: shownFolder)
        let listened = store.listened(in: shownFolder)
        VStack(spacing: 0) {
            Header(title: "Pods")
            FolderTabs(folders: store.folders, selected: $folder)
            if let error = store.error {
                Text(error).font(Theme.text(11, .semibold)).foregroundStyle(Theme.soft)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.top, 6)
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(items) { item in
                        row(item, listened: false, last: item.id == items.last?.id)
                            .padding(.bottom, item.id == lastPinned(items) ? 18 : 0)
                            .zIndex(item.id == moving ? 1 : 0)
                    }
                    if items.isEmpty {
                        Text("Nothing to listen to.")
                            .font(Theme.text(11, .semibold)).tracking(2).textCase(.uppercase)
                            .foregroundStyle(Theme.grey)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 24)
                    }
                    if !listened.isEmpty {
                        Button { withAnimation { showListened.toggle() } } label: {
                            HStack {
                                Text("Listened · \(listened.count)")
                                    .font(Theme.text(10, .bold)).tracking(2.5).textCase(.uppercase)
                                Spacer()
                                Image(systemName: "chevron.down").font(.system(size: 12, weight: .bold))
                                    .rotationEffect(.degrees(showListened ? 180 : 0))
                            }
                            .foregroundStyle(Theme.ink)
                            .frame(height: 48)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 14)
                        if showListened {
                            ForEach(listened) { item in
                                row(item, listened: true, last: item.id == listened.last?.id)
                                    .zIndex(item.id == moving ? 1 : 0)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            .refreshable { await store.sync() }
        }
    }

    private func row(_ item: Item, listened: Bool, last: Bool) -> some View {
        SwipeRow(id: item.id, open: $openRow, pinned: item.pinned, lifted: item.id == moving,
                 onTap: { tap(item) },
                 onPin: { togglePin(item) },
                 onDelete: {
                     player.stop(ifPlaying: item.id)
                     withAnimation(.snappy) { store.delete(item) }
                 }) {
            ItemRow(item: item, listened: listened, last: last)
        }
    }

    /// The row slides to its new place while the swipe closes.
    private func togglePin(_ item: Item) {
        var now = Transaction()
        now.disablesAnimations = true
        withTransaction(now) { moving = item.id }
        withAnimation(.snappy(duration: 0.35)) {
            openRow = nil
            store.setPinned(item, !item.pinned)
        } completion: {
            withAnimation(.easeOut(duration: 0.2)) { moving = nil }
        }
    }

    /// The pinned section ends with a gap, when there are unpinned videos below it.
    private func lastPinned(_ items: [Item]) -> Int? {
        guard items.contains(where: { !$0.pinned }) else { return nil }
        return items.last(where: \.pinned)?.id
    }

    /// The saved folder, or the first one when it's gone.
    private var shownFolder: String {
        store.folders.contains(folder) ? folder : (store.folders.first ?? folder)
    }

    private func tap(_ item: Item) {
        guard Files.hasAudio(item.id) else { return }
        player.open(item)
        openPlayer()
    }
}
