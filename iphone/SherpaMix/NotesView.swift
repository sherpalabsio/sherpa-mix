import SwiftUI

/// All notes, grouped by video. Tap the time to play from there.
struct NotesScreen: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player
    @State private var done = false
    var openPlayer: () -> Void

    var body: some View {
        let groups = self.groups
        VStack(spacing: 0) {
            Header(title: "Notes")
            HStack(spacing: 22) {
                Button { done = false } label: { SpacedLabel(text: "To check", active: !done) }
                Button { done = true } label: { SpacedLabel(text: "Done", active: done) }
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 4)
            List {
                ForEach(groups, id: \.item.id) { group in
                    Section {
                        ForEach(group.notes) { note in
                            row(note, group.item)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button { store.setDone(note, !done) } label: {
                                        Label(done ? "Back" : "Done", systemImage: done ? "arrow.uturn.backward" : "checkmark")
                                    }
                                    .tint(Theme.ink)
                                    Button(role: .destructive) { store.deleteNote(note) } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        }
                    } header: {
                        HStack(spacing: 10) {
                            Thumb(item: group.item).frame(width: 48, height: 27)
                            Text(group.item.displayTitle.uppercased())
                                .font(Theme.text(10, .bold)).tracking(2).foregroundStyle(Theme.ink).lineLimit(1)
                        }
                        .padding(.top, 8)
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 6, trailing: 16))
                    }
                }
                if groups.isEmpty {
                    Text(done ? "Nothing done yet." : "No notes.")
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

    private func row(_ note: Note, _ item: Item) -> some View {
        HStack(spacing: 10) {
            Button { play(item, from: note) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "play.fill").font(.system(size: 9))
                    Text(Fmt.clock(Double(note.atSeconds))).font(Theme.text(11, .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(Capsule().fill(Files.hasAudio(item.id) ? Theme.ink : Theme.grey))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Play from \(Fmt.clock(Double(note.atSeconds)))")
            Text(note.text).font(Theme.text(13)).foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 48)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    /// Videos with notes in the chosen list, A to Z by title.
    private var groups: [(item: Item, notes: [Note])] {
        let items = Dictionary((store.todo + store.listened).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let shown = store.notes.filter { ($0.doneAt != nil) == done }
        return Dictionary(grouping: shown, by: \.itemId)
            .compactMap { id, notes in items[id].map { ($0, notes.sorted { $0.atSeconds < $1.atSeconds }) } }
            .sorted { $0.item.displayTitle.localizedCaseInsensitiveCompare($1.item.displayTitle) == .orderedAscending }
    }

    private func play(_ item: Item, from note: Note) {
        guard Files.hasAudio(item.id) else { return }
        player.play(item)
        player.seek(to: Double(note.atSeconds))
        openPlayer()
    }
}
