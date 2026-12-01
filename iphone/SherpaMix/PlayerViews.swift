import SwiftUI

/// Full player. Swipe down to close.
struct PlayerView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player
    @Environment(\.dismiss) private var dismiss
    @State private var dragging: Double?
    @State private var noteBox: NoteBox?

    var body: some View {
        if let item = player.current {
            VStack(alignment: .leading, spacing: 16) {
                Thumb(item: item)
                    .frame(maxWidth: .infinity)
                    .frame(height: 160)
                    .clipped()

                VStack(alignment: .leading, spacing: 10) {
                    Text(item.displayTitle.uppercased())
                        .font(Theme.display(32))
                        .lineSpacing(-4)
                        .tracking(0.5)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                    HStack(alignment: .bottom, spacing: 14) {
                        if let channel = item.channel { SpacedLabel(text: channel, size: 10) }
                        if let day = Fmt.day(item.publishedOn) {
                            Text(day).font(Theme.text(13)).foregroundStyle(Theme.soft).padding(.bottom, 8)
                        }
                    }
                }
                .padding(.horizontal, 20)

                HStack(spacing: 10) {
                    Menu {
                        ForEach(store.folders.filter { $0 != item.folder }, id: \.self) { name in
                            Button(name) { store.move(item, to: name) }
                        }
                    } label: {
                        Text("Move to folder").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(BlockButtonStyle(filled: false))
                    let listened = store.isListened(item)
                    Button("Listened") {
                        if listened { store.markTodo(item) } else { store.markListened(item) }
                    }
                    .buttonStyle(BlockButtonStyle(filled: listened))
                }
                .padding(.horizontal, 20)

                let notes = store.notes(for: item.id)
                if notes.isEmpty {
                    Spacer(minLength: 0)
                } else {
                    VideoNotes(notes: notes) { player.seek(to: Double($0.atSeconds)) } edit: { noteBox = .edit($0) }
                }

                VStack(spacing: 8) {
                    Scrubber(value: dragging ?? player.time, total: max(player.duration, 1),
                             marks: notes.map { Double($0.atSeconds) }) { dragging = $0 } onEnd: {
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

                HStack(spacing: 40) {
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
                }
                .frame(maxWidth: .infinity)

                Button { noteBox = .new(Int(player.time)) } label: {
                    Label("Note", systemImage: "pencil")
                }
                .buttonStyle(BlockButtonStyle(filled: false))
                .padding(.horizontal, 20)
            }
            .padding(.bottom, 16)
            .background(Theme.background.ignoresSafeArea())
            .sheet(item: $noteBox) { box in NoteSheet(item: item, box: box) }
        } else if player.track != nil {
            TrackPlayerView()
        } else {
            Color.clear.onAppear { dismiss() }
        }
    }
}

/// What the note box is for: a new note at a second, or changing one.
enum NoteBox: Identifiable {
    case new(Int), edit(Note)
    var id: String {
        switch self {
        case .new(let seconds): "new-\(seconds)"
        case .edit(let note): note.id
        }
    }
}

/// The black time button on a note. Tap to play from there.
struct NoteTime: View {
    let seconds: Int
    var dimmed = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "play.fill").font(.system(size: 9))
                Text(Fmt.clock(Double(seconds))).font(Theme.text(11, .bold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .frame(minWidth: 64, minHeight: 30, maxHeight: 30, alignment: .leading)
            .background(Capsule().fill(dimmed ? Theme.grey : Theme.ink))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Play from \(Fmt.clock(Double(seconds)))")
    }
}

/// The notes of the video in the player. The time jumps there, the words open the note.
struct VideoNotes: View {
    let notes: [Note]
    let jump: (Note) -> Void
    let edit: (Note) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("NOTES · \(notes.count)").font(Theme.text(10, .bold)).tracking(3).foregroundStyle(Theme.soft)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(notes) { note in
                        HStack(spacing: 10) {
                            NoteTime(seconds: note.atSeconds) { jump(note) }
                            Button { edit(note) } label: {
                                Text(note.text).font(Theme.text(13)).foregroundStyle(Theme.ink).lineLimit(1)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .frame(height: 44)
                        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// Write or change a note. Playback pauses while it's open.
/// Hold the time and slide: a small wheel opens beside the finger, up goes back in seconds.
struct NoteSheet: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player
    @Environment(\.dismiss) private var dismiss
    let item: Item
    let note: Note?
    @State private var seconds: Int
    @State private var dragStart: Int?
    @State private var finger: CGPoint?
    @State private var text: String
    @State private var wasPlaying = false
    @FocusState private var focused: Bool

    init(item: Item, box: NoteBox) {
        self.item = item
        switch box {
        case .new(let seconds):
            note = nil
            _seconds = State(initialValue: seconds)
            _text = State(initialValue: "")
        case .edit(let note):
            self.note = note
            _seconds = State(initialValue: note.atSeconds)
            _text = State(initialValue: note.text)
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button("CANCEL") { dismiss() }
                    .font(Theme.text(10, .bold)).tracking(2.5).foregroundStyle(Theme.soft)
                    .frame(height: 44)
                Spacer()
                SpacedLabel(text: "Note at \(Fmt.clock(Double(seconds)))")
                    .frame(height: 44)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("noteBox"))
                        .onChanged { drag in
                            let start = dragStart ?? seconds
                            dragStart = start
                            finger = drag.location
                            let limit = item.durationSeconds ?? Int.max
                            seconds = min(max(start + Int(drag.translation.height / 14), 0), limit)
                        }
                        .onEnded { _ in
                            dragStart = nil
                            finger = nil
                        })
                    .accessibilityAdjustableAction { direction in
                        seconds = max(0, seconds + (direction == .increment ? 1 : -1))
                    }
                Spacer()
                Button("SAVE") {
                    if let note { store.editNote(note, at: seconds, text: text) } else { store.addNote(item, at: seconds, text: text) }
                    dismiss()
                }
                .font(Theme.text(10, .bold)).tracking(2.5).foregroundStyle(.white)
                .padding(.horizontal, 16).frame(height: 36)
                .background(Theme.ink)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            TextField("", text: $text, axis: .vertical)
                .accessibilityLabel("Note")
                .lineLimit(3, reservesSpace: true)
                .font(Theme.text(15))
                .focused($focused)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .overlay(Rectangle().stroke(Theme.ink, lineWidth: 2))
            if let note {
                Button("Delete note") {
                    store.deleteNote(note)
                    dismiss()
                }
                .buttonStyle(BlockButtonStyle(filled: false))
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .frame(maxHeight: .infinity, alignment: .top)
        .overlay {
            if let finger {
                // Beside the finger, not under it, so the time stays in sight.
                TimeWheel(seconds: seconds, limit: item.durationSeconds ?? Int.max)
                    .position(x: max(finger.x - 90, 50), y: max(finger.y, 76))
                    .allowsHitTesting(false)
            }
        }
        .coordinateSpace(name: "noteBox")
        .presentationDetents([.height(note == nil ? 190 : 250)])
        .presentationDragIndicator(.visible)
        .background(Color.white)
        .onAppear {
            wasPlaying = player.isPlaying
            if wasPlaying { player.toggle() }
            focused = true
        }
        .onDisappear {
            if wasPlaying && !player.isPlaying { player.toggle() }
        }
    }
}

/// The small wheel shown while sliding the note time: the chosen second in the middle,
/// later ones above and earlier ones below, so sliding up rolls back.
struct TimeWheel: View {
    let seconds: Int
    let limit: Int

    var body: some View {
        VStack(spacing: 0) {
            ForEach([2, 1, 0, -1, -2], id: \.self) { offset in
                let value = seconds + offset
                Text(value >= 0 && value <= limit ? Fmt.clock(Double(value)) : " ")
                    .font(Theme.text(offset == 0 ? 17 : 14, offset == 0 ? .bold : .medium))
                    .foregroundStyle(Theme.ink)
                    .opacity([1, 0.5, 0.25][abs(offset)])
                    .monospacedDigit()
                    .frame(height: 26)
            }
        }
        .frame(width: 76)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 10).fill(.white).shadow(color: .black.opacity(0.18), radius: 10, y: 4))
        .overlay(Rectangle().fill(Theme.line).frame(height: 26).opacity(0.6).allowsHitTesting(false).blendMode(.multiply))
    }
}

struct SkipButton: View {
    let forward: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: forward ? "goforward.10" : "gobackward.10")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(Theme.ink)
                .frame(width: 52, height: 52)
        }
        .accessibilityLabel(forward ? "Forward 10 seconds" : "Back 10 seconds")
    }
}

/// Thick rounded line with a black dot you can drag.
struct Scrubber: View {
    let value: Double
    let total: Double
    var marks: [Double] = []
    let onDrag: (Double) -> Void
    let onEnd: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let fraction = min(max(value / total, 0), 1)
            ZStack(alignment: .leading) {
                ProgressLine(fraction: fraction)
                ForEach(marks, id: \.self) { mark in
                    Rectangle().fill(Theme.ink).frame(width: 2, height: 17)
                        .offset(x: geo.size.width * min(max(mark / total, 0), 1) - 1)
                }
                Circle()
                    .fill(Theme.ink)
                    .frame(width: 15, height: 15)
                    .background(Circle().fill(Theme.ink.opacity(0.1)).frame(width: 23, height: 23))
                    .offset(x: geo.size.width * fraction - 7.5)
            }
            .frame(height: 24)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { onDrag(seconds($0.location.x, geo.size.width)) }
                .onEnded { onEnd(seconds($0.location.x, geo.size.width)) })
        }
        .frame(height: 24)
    }

    private func seconds(_ x: CGFloat, _ width: CGFloat) -> Double {
        Double(min(max(x / width, 0), 1)) * total
    }
}

/// The black pill above the menu while something is playing.
struct MiniPlayer: View {
    @EnvironmentObject var player: Player
    let open: () -> Void

    var body: some View {
        if player.current != nil || player.track != nil {
            HStack(spacing: 12) {
                Group {
                    if let item = player.current { Thumb(item: item) } else { FolderArt(isBook: player.trackFolder?.isBook ?? false, size: 14) }
                }
                .frame(width: 40, height: 40).clipShape(Circle())
                VStack(alignment: .leading, spacing: 6) {
                    Text(player.current?.displayTitle ?? player.track?.name ?? "")
                        .font(Theme.text(13, .semibold)).foregroundStyle(.white).lineLimit(1)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(.white.opacity(0.2))
                            Rectangle().fill(.white).frame(width: geo.size.width * min(player.time / max(player.duration, 1), 1))
                        }
                    }
                    .frame(height: 2)
                }
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.ink)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(.white))
                }
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            }
            .padding(8)
            .background(Capsule().fill(Theme.ink).shadow(color: .black.opacity(0.25), radius: 10, y: 8))
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
            .contentShape(Capsule())
            .onTapGesture(perform: open)
        }
    }
}
