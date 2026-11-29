import SwiftUI

/// Full player. Swipe down to close.
struct PlayerView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player
    @Environment(\.dismiss) private var dismiss
    @State private var dragging: Double?

    var body: some View {
        if let item = player.current {
            VStack(alignment: .leading, spacing: 16) {
                Thumb(item: item)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 10) {
                    Text(item.displayTitle.uppercased())
                        .font(Theme.display(38))
                        .lineSpacing(-4)
                        .tracking(0.5)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(3)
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
                    Button("Listened") {
                        player.stop(ifPlaying: item.id)
                        store.markListened(item)
                        dismiss()
                    }
                    .buttonStyle(BlockButtonStyle())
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
                .padding(.bottom, 10)
            }
            .padding(.bottom, 16)
            .background(Theme.background.ignoresSafeArea())
        } else {
            Color.clear.onAppear { dismiss() }
        }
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
    let onDrag: (Double) -> Void
    let onEnd: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let fraction = min(max(value / total, 0), 1)
            ZStack(alignment: .leading) {
                ProgressLine(fraction: fraction)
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
        if let item = player.current {
            HStack(spacing: 12) {
                Thumb(item: item).frame(width: 40, height: 40).clipShape(Circle())
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.displayTitle).font(Theme.text(13, .semibold)).foregroundStyle(.white).lineLimit(1)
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
