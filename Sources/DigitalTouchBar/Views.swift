import SwiftUI
import AppKit

final class HoverState: ObservableObject { @Published var on = false }

/// Drives the slide-up / slide-down animation of the whole bar.
final class BarModel: ObservableObject { @Published var shown = false }

/// Backs a drag slider (volume / brightness).
final class SliderModel: ObservableObject {
    @Published var value: Double = 0.5
    @Published var dragging = false

    private let read: () -> Double
    private let write: (Double) -> Void
    private var lastDetent = -1

    init(read: @escaping () -> Double, write: @escaping (Double) -> Void) {
        self.read = read
        self.write = write
        self.value = read()
    }

    func sync() {
        if !dragging { value = read() }
    }

    func begin() {
        dragging = true
        lastDetent = Int((value * 16).rounded())
    }

    func drag(to v: Double) {
        let c = min(max(v, 0), 1)
        value = c
        write(c)
        let detent = Int((c * 16).rounded())
        if detent != lastDetent {
            lastDetent = detent
            let kind: NSHapticFeedbackManager.FeedbackPattern =
                (detent == 0 || detent == 16) ? .alignment : .levelChange
            NSHapticFeedbackManager.defaultPerformer.perform(kind, performanceTime: .now)
        }
    }

    func end() { dragging = false }
}

/// Liquid Glass on macOS 26+, frosted material before that.
struct GlassCapsule: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: .capsule)
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
        }
    }
}

/// The AirDrop logo: a dot with three rings that are open at the bottom.
struct AirDropGlyph: View {
    let color: Color

    var body: some View {
        GeometryReader { g in
            let s = min(g.size.width, g.size.height)
            ZStack {
                ForEach([0.92, 0.66, 0.40], id: \.self) { f in
                    Circle()
                        .trim(from: 0, to: 0.75)
                        .rotation(.degrees(135))
                        .stroke(color, style: StrokeStyle(lineWidth: s * 0.085, lineCap: .round))
                        .frame(width: s * f, height: s * f)
                }
                Circle()
                    .fill(color)
                    .frame(width: s * 0.15, height: s * 0.15)
            }
            .frame(width: g.size.width, height: g.size.height)
        }
    }
}

struct BarButton: View {
    let symbol: String
    let label: String
    let icon: NSImage?
    let accent: Color
    let active: Bool
    let tap: () -> Void
    @StateObject private var h = HoverState()

    var body: some View {
        Button(action: tap) {
            Group {
                if let icon {
                    Image(nsImage: icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 24, height: 24)
                } else if symbol == "custom.airdrop" {
                    AirDropGlyph(color: active ? accent : Color.primary)
                        .frame(width: 22, height: 22)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundColor(active ? accent : Color.primary)
                }
            }
            .frame(width: 40, height: 40)
            .background(
                Circle().fill(active ? accent.opacity(h.on ? 0.34 : 0.24)
                                     : Color.primary.opacity(h.on ? 0.16 : 0)))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .onHover { h.on = $0 }
        .animation(.easeOut(duration: 0.18), value: h.on)
        .animation(.easeOut(duration: 0.2), value: active)
    }
}

func volumeSymbol(_ v: Double) -> String {
    if v <= 0.001 { return "speaker.slash.fill" }
    if v < 0.34 { return "speaker.wave.1.fill" }
    if v < 0.67 { return "speaker.wave.2.fill" }
    return "speaker.wave.3.fill"
}

func brightnessSymbol(_ v: Double) -> String {
    v < 0.5 ? "sun.min.fill" : "sun.max.fill"
}

/// Drag slider: the track thickens and a knob pops out while you drag, with a haptic tick at each step.
struct GlassSlider: View {
    @ObservedObject var model: SliderModel
    let symbol: (Double) -> String
    let accent: Color

    private let trackWidth: CGFloat = 84

    var body: some View {
        let thick: CGFloat = model.dragging ? 11 : 6
        let knob: CGFloat = model.dragging ? 22 : 0

        HStack(spacing: 6) {
            Image(systemName: symbol(model.value))
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(model.dragging ? accent : Color.primary)
                .frame(width: 24)

            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.18))
                    .frame(width: trackWidth, height: thick)
                Capsule().fill(model.dragging ? accent : Color.primary.opacity(0.85))
                    .frame(width: max(thick, trackWidth * model.value), height: thick)
                Circle().fill(.white)
                    .frame(width: knob, height: knob)
                    .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
                    .offset(x: trackWidth * model.value - knob / 2)
            }
            .frame(width: trackWidth, height: 36)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        if !model.dragging { model.begin() }
                        model.drag(to: g.location.x / trackWidth)
                    }
                    .onEnded { _ in model.end() }
            )
        }
        .animation(.spring(response: 0.26, dampingFraction: 0.68), value: model.dragging)
    }
}

struct ArtView: View {
    @ObservedObject var np: NowPlaying

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: [.pink.opacity(0.85), .purple.opacity(0.85)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: "music.note")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
            if let art = np.artwork {
                Image(nsImage: art)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 44, height: 44)
                    .transition(.opacity)
            }
        }
        .frame(width: 44, height: 44)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.28), lineWidth: 0.6))
        .shadow(color: .black.opacity(0.3), radius: np.isPlaying ? 7 : 2, y: 2)
        .scaleEffect(np.isPlaying ? 1 : 0.88)
        .animation(.spring(response: 0.35, dampingFraction: 0.65), value: np.isPlaying)
        .animation(.easeInOut(duration: 0.3), value: np.artVersion)
    }
}

/// Tap to jump to wherever the music is playing.
struct NowPlayingView: View {
    @ObservedObject var np: NowPlaying
    let open: () -> Void
    @StateObject private var h = HoverState()

    var body: some View {
        Button(action: open) {
            HStack(spacing: 9) {
                ArtView(np: np)
                VStack(alignment: .leading, spacing: 1) {
                    Text(np.title.isEmpty ? "Nothing playing" : np.title)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Text(np.artist.isEmpty ? " " : np.artist)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .opacity(np.title.isEmpty ? 0.5 : 1)
                .frame(width: 112, alignment: .leading)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 17, style: .continuous)
                .fill(.primary.opacity(h.on ? 0.12 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h.on = $0 }
        .animation(.easeOut(duration: 0.12), value: h.on)
    }
}

/// Battery drawn like on iPhone: the level fills the body and the number sits inside it.
struct BatteryGlyph: View {
    let percent: Int
    let charging: Bool
    let accent: Color

    private let width: CGFloat = 36
    private let height: CGFloat = 16

    var body: some View {
        let level = CGFloat(min(max(percent, 0), 100)) / 100
        let low = percent <= 10 && !charging
        let green = Color(red: 0.20, green: 0.78, blue: 0.35)   // Apple's charging green
        let fill: Color = charging ? green : (low ? Color.red : accent)
        let onFill = Color.white
        let shape = RoundedRectangle(cornerRadius: 5.5, style: .continuous)

        HStack(spacing: 2) {
            ZStack {
                shape.fill(Color.primary.opacity(0.25))
                GeometryReader { g in
                    shape.fill(fill)
                        .frame(width: g.size.width * level)
                }
                label(Color.primary)
                label(onFill)
                    .mask(
                        GeometryReader { g in
                            Rectangle()
                                .frame(width: g.size.width * level)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    )
            }
            .frame(width: width, height: height)
            .clipShape(shape)

            RoundedRectangle(cornerRadius: 1.5, style: .continuous)   // the little terminal on the right
                .fill(Color.primary.opacity(0.4))
                .frame(width: 2.5, height: 6)
        }
        .animation(.easeOut(duration: 0.3), value: percent)
        .animation(.easeOut(duration: 0.2), value: charging)
    }

    /// Bolt (while charging) and the number, both in the same colour.
    private func label(_ color: Color) -> some View {
        HStack(spacing: 1) {
            if charging {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 8.5, weight: .heavy))
            }
            Text("\(percent)")
                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                .monospacedDigit()
        }
        .foregroundColor(color)
    }
}

struct BatteryView: View {
    @ObservedObject var state: SystemState
    let accent: Color

    var body: some View {
        if state.hasBattery {
            BatteryGlyph(percent: state.batteryPercent, charging: state.charging, accent: accent)
                .padding(.horizontal, 6)
        }
    }
}

struct BarView: View {
    let segments: [Segment]
    @ObservedObject var model: BarModel
    @ObservedObject var nowPlaying: NowPlaying
    @ObservedObject var volume: SliderModel
    @ObservedObject var brightness: SliderModel
    @ObservedObject var state: SystemState
    let accent: Color
    let onPress: (BarItem) -> Void
    let onOpenNowPlaying: () -> Void

    private func symbol(for item: BarItem) -> String {
        item.isPlayPause ? (nowPlaying.isPlaying ? "pause.fill" : "play.fill") : item.symbol
    }

    private func isActive(_ item: BarItem) -> Bool {
        switch item.active {
        case .none: return false
        case .playing: return nowPlaying.isPlaying
        case .airdrop: return state.airDropOn
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(segments.indices, id: \.self) { i in
                if i > 0 {
                    Capsule().fill(.primary.opacity(0.2))
                        .frame(width: 1, height: 22)
                        .padding(.horizontal, 6)
                }
                switch segments[i] {
                case .buttons(let items):
                    ForEach(items) { item in
                        BarButton(symbol: symbol(for: item), label: item.label, icon: item.icon, accent: accent, active: isActive(item)) { onPress(item) }
                    }
                case .slider(let kind):
                    if kind == .volume {
                        GlassSlider(model: volume, symbol: volumeSymbol, accent: accent)
                    } else {
                        GlassSlider(model: brightness, symbol: brightnessSymbol, accent: accent)
                    }
                case .battery:
                    BatteryView(state: state, accent: accent)
                case .nowPlaying:
                    NowPlayingView(np: nowPlaying, open: onOpenNowPlaying)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .modifier(GlassCapsule())
        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
        .padding(18)
        .scaleEffect(model.shown ? 1 : 0.9, anchor: .bottom)
        .offset(y: model.shown ? 0 : 40)
        .opacity(model.shown ? 1 : 0)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: model.shown)
    }
}
