import SwiftUI

enum Palette {
    static let base = Color(red: 248/255, green: 247/255, blue: 241/255)
    static let ink = Color(red: 24/255, green: 45/255, blue: 40/255)
    static let muted = Color(red: 77/255, green: 104/255, blue: 96/255)
    static let mint = Color(red: 24/255, green: 169/255, blue: 153/255)
    static let dark = Color(red: 8/255, green: 112/255, blue: 101/255)
    static let pale = Color(red: 219/255, green: 245/255, blue: 235/255)
    static let yellow = Color(red: 1, green: 201/255, blue: 60/255)
    static let lemonSoft = Color(red: 1, green: 242/255, blue: 204/255)
    static let red = Color(red: 242/255, green: 84/255, blue: 91/255)
    static let coralSoft = Color(red: 252/255, green: 235/255, blue: 227/255)
    static let line = Color(red: 229/255, green: 235/255, blue: 227/255)
    static let hero = LinearGradient(colors: [Color(red: 189/255, green: 238/255, blue: 221/255),
                                              Color(red: 231/255, green: 247/255, blue: 232/255)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing)
}

extension View {
    func card(radius: CGFloat = 18, color: Color = .white, outlined: Color = Palette.line) -> some View {
        background(color, in: RoundedRectangle(cornerRadius: radius))
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(outlined, lineWidth: 1).allowsHitTesting(false) }
            .shadow(color: Palette.ink.opacity(0.065), radius: 10, x: 0, y: 4)
    }
}

struct IconChip: View {
    let system: String
    var tint = Palette.dark
    var fill = Palette.pale
    var side: CGFloat = 36

    var body: some View {
        Image(systemName: system)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: side, height: side)
            .background(fill, in: RoundedRectangle(cornerRadius: 11))
            .accessibilityHidden(true)
    }
}

struct IconAction: View {
    let key: String
    let system: String
    let id: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 44, height: 44)
                .card(radius: 14)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(L.t(key)))
        .accessibilityIdentifier(id)
    }
}

struct ActionButton: View {
    let title: String
    let symbol: String
    let id: String
    var badge: String? = nil
    var prominent = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if !symbol.isEmpty { Image(systemName: symbol).accessibilityHidden(true) }
                Text(title).multilineTextAlignment(.center)
                if let badge {
                    Text(badge).font(.caption.bold()).padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.white.opacity(0.22), in: RoundedRectangle(cornerRadius: 5))
                }
            }
            .font(.subheadline.bold())
            .frame(maxWidth: .infinity, minHeight: prominent ? 52 : 44)
            .padding(.horizontal, 8)
            .foregroundStyle(prominent ? Color.white : Palette.dark)
            .background(prominent ? Palette.dark : Palette.pale, in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

struct SectionHeading: View {
    let key: String
    var detail: String? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(L.t(key)).font(.headline).accessibilityAddTraits(.isHeader)
            if let detail {
                Spacer()
                Text(detail).font(.caption).foregroundStyle(Palette.muted).multilineTextAlignment(.trailing)
            }
        }
    }
}

struct WaveBars: View {
    let values: [Double]
    var progress: Double = 1
    static let idle = [0.15, 0.21, 0.24, 0.37, 0.28, 0.58, 0.46, 0.33, 0.62, 0.83, 0.48, 0.66,
                       0.93, 0.59, 0.71, 0.43, 0.78, 1.0, 0.68, 0.41, 0.65, 0.88, 0.58, 0.36, 0.67,
                       0.76, 0.48, 0.69, 0.39, 0.52, 0.31, 0.45, 0.21, 0.32, 0.22, 0.17, 0.11]

    var body: some View {
        let bars = values.isEmpty ? Self.idle : values
        GeometryReader { space in
            HStack(spacing: 3) {
                ForEach(bars.indices, id: \.self) { index in
                    Capsule().fill(Double(index) / Double(bars.count) < progress ? Palette.dark.opacity(0.8) : Palette.mint.opacity(0.28))
                        .frame(width: max(1, min(4, space.size.width / CGFloat(bars.count) - 3)),
                               height: max(3, space.size.height * bars[index]))
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityHidden(true)
    }
}

struct EffectTile: View {
    let effect: Effect
    let selected: Bool
    let playing: Bool
    let locked: Bool
    var prefix = "effect."
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(effect.id)
                    .resizable().scaledToFit().padding(4)
                    .frame(width: 43, height: 43)
                    .background(fill, in: RoundedRectangle(cornerRadius: 11))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(effect.name).font(.subheadline.bold())
                    Text(effect.detail).font(.caption2).foregroundStyle(Palette.muted)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                if playing || locked {
                    Image(systemName: playing ? "waveform" : "lock.fill")
                        .font(.caption2.bold()).foregroundStyle(Palette.dark)
                        .accessibilityHidden(true)
                }
            }
            .padding(6).frame(minHeight: 62)
            .card(radius: 16, color: selected ? Palette.pale : .white,
                  outlined: selected ? Palette.mint : Palette.line)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(effect.name))
        .accessibilityValue(Text(playing ? L.t("editor.playing") : (locked ? L.t("paywall.premium") : effect.detail)))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(prefix + effect.id)
    }

    private var fill: Color {
        switch effect {
        case .chipmunk, .reverse, .phone, .speed, .puppet, .vinyl, .synth: return Palette.lemonSoft
        case .deep, .echo, .choir, .slow, .distortion, .theater, .bubbles: return Palette.coralSoft
        default: return Palette.pale
        }
    }
}

struct NoticeBar: View {
    let text: String
    let close: () -> Void
    var body: some View {
        HStack {
            Image(systemName: "info.circle")
            Text(text).font(.footnote).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(action: close) {
                Image(systemName: "xmark").frame(width: 44, height: 44)
            }.buttonStyle(.plain).accessibilityLabel(Text(L.t("action.close"))).accessibilityIdentifier("notice.close")
        }
        .padding(.leading, 12).foregroundStyle(Palette.ink)
        .background(Palette.lemonSoft, in: RoundedRectangle(cornerRadius: 13))
        .accessibilityIdentifier("notice")
    }
}
