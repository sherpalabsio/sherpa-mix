import SwiftUI

/// All notes, grouped by video. The time plays from there, the words open the note.
struct NotesScreen: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player
    @State private var editing: (item: Item, note: Note)?
    var openPlayer: () -> Void

    var body: some View {
        let groups = self.groups
        VStack(spacing: 0) {
            Header(title: "Notes")
            List {
                ForEach(groups, id: \.item.id) { group in
                    Section {
                        ForEach(group.notes) { note in
                            HStack(spacing: 10) {
                                NoteTime(seconds: note.atSeconds, dimmed: !Files.hasAudio(group.item.id)) {
                                    play(group.item, from: note)
                                }
                                Button { editing = (group.item, note) } label: {
                                    Text(note.text).font(Theme.text(13)).foregroundStyle(Theme.ink)
                                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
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
                    Text("No notes.")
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
        .sheet(item: Binding(get: { editing.map { NoteBox.edit($0.note) } }, set: { if $0 == nil { editing = nil } })) { box in
            if let item = editing?.item { NoteSheet(item: item, box: box) }
        }
    }

    /// Videos with notes, A to Z by title.
    private var groups: [(item: Item, notes: [Note])] {
        let items = Dictionary((store.todo + store.listened).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return Dictionary(grouping: store.notes, by: \.itemId)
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
