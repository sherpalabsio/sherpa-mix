import SwiftUI

/// The v3 look: white, black, tall condensed headings, small spaced capitals, a pine ridge.
enum Theme {
    static let ink = Color(red: 0.067, green: 0.067, blue: 0.067)
    static let grey = Color(red: 0.54, green: 0.54, blue: 0.54)
    static let soft = Color(red: 0.33, green: 0.33, blue: 0.33)
    static let line = Color(red: 0.886, green: 0.886, blue: 0.875)
    static let background = LinearGradient(colors: [.white, Color(red: 0.945, green: 0.945, blue: 0.937)],
                                           startPoint: .top, endPoint: .bottom)

    static func display(_ size: CGFloat) -> Font { .custom("BigShouldersDisplayThin-ExtraBold", size: size) }

    static func text(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        switch weight {
        case .bold, .heavy, .black: .custom("MontserratThin-Bold", size: size)
        case .semibold: .custom("MontserratThin-SemiBold", size: size)
        default: .custom("MontserratThin-Medium", size: size)
        }
    }
}

/// Small, widely spaced capitals, with a short thick bar under it when active.
struct SpacedLabel: View {
    let text: String
    var active = true
    var size: CGFloat = 11
    var tracking: CGFloat = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text.uppercased())
                .font(Theme.text(size, active ? .bold : .semibold))
                .tracking(tracking)
                .foregroundStyle(active ? Theme.ink : Theme.grey)
            Rectangle().fill(Theme.ink).frame(width: 26, height: 3).opacity(active ? 1 : 0)
        }
    }
}

/// Big title with the pine ridge running under it.
struct Header: View {
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: -18) {
            Text(title.uppercased())
                .font(Theme.display(58))
                .tracking(1)
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .zIndex(1)
            Ridge()
                .fill(LinearGradient(stops: [.init(color: Theme.ink.opacity(0.08), location: 0),
                                             .init(color: Theme.ink.opacity(0.45), location: 0.55),
                                             .init(color: Theme.ink, location: 1)],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(height: 46)
        }
    }
}

/// A line of pine trees, drawn from fixed points in a 375 x 46 box and stretched to fit.
struct Ridge: Shape {
    private static let points: [CGPoint] = {
        let raw: [CGFloat] = [0, 46, 3, 36, 7, 40, 10, 29, 12, 42, 15, 29, 18, 44, 22, 37, 25, 43, 29, 23, 33, 43, 36, 27, 39, 38, 43, 31, 48, 38, 50, 22, 53, 42, 56, 35, 59, 42, 64, 34, 69, 41, 73, 30, 78, 41, 80, 36, 83, 43, 87, 29, 92, 42, 96, 28, 101, 42, 105, 23, 110, 43, 115, 26, 119, 39, 123, 30, 128, 38, 131, 27, 134, 39, 137, 26, 140, 44, 144, 19, 149, 41, 154, 29, 159, 40, 163, 23, 168, 41, 173, 14, 178, 41, 182, 34, 187, 40, 191, 12, 195, 39, 199, 26, 202, 40, 205, 24, 207, 43, 210, 33, 213, 39, 216, 29, 219, 42, 224, 33, 229, 41, 233, 13, 237, 39, 242, 27, 248, 42, 251, 12, 255, 38, 258, 29, 261, 43, 264, 21, 267, 40, 270, 34, 274, 41, 277, 19, 281, 38, 285, 20, 290, 40, 294, 32, 299, 39, 304, 9, 309, 39, 312, 22, 316, 43, 320, 31, 325, 44, 328, 28, 331, 42, 334, 33, 336, 43, 339, 22, 342, 44, 347, 15, 352, 43, 355, 22, 359, 42, 362, 7, 364, 38, 368, 18, 372, 43, 375, 22, 375, 46]
        return stride(from: 0, to: raw.count, by: 2).map { CGPoint(x: raw[$0], y: raw[$0 + 1]) }
    }()

    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 375, sy = rect.height / 46
        var path = Path()
        path.addLines(Self.points.map { CGPoint(x: rect.minX + $0.x * sx, y: rect.minY + $0.y * sy) })
        path.closeSubpath()
        return path
    }
}

/// Black square-cornered button, filled or outlined.
struct BlockButtonStyle: ButtonStyle {
    var filled = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.text(10, .bold))
            .tracking(2.5)
            .textCase(.uppercase)
            .frame(maxWidth: .infinity, minHeight: 42)
            .foregroundStyle(filled ? .white : Theme.ink)
            .background(filled ? Theme.ink : .clear)
            .overlay(Rectangle().stroke(Theme.ink, lineWidth: 2))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Outlined pill switch with a black knob; filled black when on.
struct InkToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack {
                configuration.label
                Spacer()
                Capsule()
                    .fill(configuration.isOn ? Theme.ink : .white)
                    .overlay(Capsule().stroke(Theme.ink, lineWidth: 2))
                    .frame(width: 46, height: 26)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(configuration.isOn ? .white : Theme.ink).frame(width: 18, height: 18).padding(.horizontal, 4)
                    }
                    .animation(.easeOut(duration: 0.15), value: configuration.isOn)
            }
        }
        .buttonStyle(.plain)
    }
}

/// A video thumbnail: the saved copy when there is one, so it shows offline.
struct Thumb: View {
    let item: Item

    var body: some View {
        Group {
            if let image = UIImage(contentsOfFile: Files.thumb(item.youtubeId).path) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                AsyncImage(url: item.thumbURL) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color(white: 0.87)
                }
            }
        }
        .grayscale(1)
        .contrast(1.1)
        .clipped()
    }
}
