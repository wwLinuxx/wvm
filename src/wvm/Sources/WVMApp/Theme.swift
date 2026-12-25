import SwiftUI

/// The colours of the logo: a dark plate for the system in the VM, a blue one for WVM, aluminium for the Mac.
enum Plate {
    static let windows = Color(red: 0.129, green: 0.141, blue: 0.176)
    static let blue = Color(red: 0.020, green: 0.196, blue: 0.867)
    static let on = Color(red: 0.31, green: 0.86, blue: 0.47)
    static let wait = Color(red: 1.0, green: 0.76, blue: 0.28)
    static let radius: CGFloat = 20
    /// How far a plate reaches under the one above it.
    static let tuck: CGFloat = 26

    static func stage(_ scheme: ColorScheme) -> LinearGradient {
        scheme == .dark ? LinearGradient(colors: [Color(white: 0.105), Color(white: 0.075)], startPoint: .top, endPoint: .bottom)
            : LinearGradient(colors: [Color(red: 0.845, green: 0.852, blue: 0.870), Color(red: 0.770, green: 0.780, blue: 0.804)], startPoint: .top, endPoint: .bottom)
    }
    static func mac(_ scheme: ColorScheme) -> Color { scheme == .dark ? Color(red: 0.225, green: 0.235, blue: 0.262) : Color(red: 0.965, green: 0.970, blue: 0.980) }
}

/// One plate of the stack: a fill, a bright upper edge and a shadow on what lies under it.
struct PlateBackground: View {
    var color: Color
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Plate.radius, style: .continuous)
        shape.fill(color)
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .shadow(color: .black.opacity(0.30), radius: 14, y: 9)
    }
}

/// The logo as a drawing: three plates that move apart when `open` grows.
struct PlateStack: View {
    var open: CGFloat = 1
    var side: CGFloat = 170
    @Environment(\.colorScheme) private var scheme

    private func plate(_ top: Color, _ edge: Color, thickness: Int, glass: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: side * 0.13, style: .continuous)
        return ZStack {
            ForEach(0..<thickness, id: \.self) { step in
                shape.fill(edge).frame(width: side, height: side).rotationEffect(.degrees(45)).scaleEffect(x: 1, y: 0.56).offset(y: CGFloat(thickness - step))
            }
            shape.fill(top).overlay(shape.strokeBorder(.white.opacity(glass ? 0.75 : 0.22), lineWidth: 1.5))
                .frame(width: side, height: side).rotationEffect(.degrees(45)).scaleEffect(x: 1, y: 0.56)
        }
    }

    var body: some View {
        let gap = side * (0.20 + 0.24 * open)
        ZStack {
            plate(scheme == .dark ? .white.opacity(0.16) : .white.opacity(0.55), .white.opacity(0.10), thickness: 5, glass: true).offset(y: gap)
            plate(Plate.blue, Color(red: 0.01, green: 0.12, blue: 0.62), thickness: 12)
            ZStack {
                plate(Plate.windows, Color(red: 0.07, green: 0.08, blue: 0.10), thickness: 14)
                Text("WVM").font(.system(size: side * 0.34, weight: .black)).fontWidth(.compressed).foregroundStyle(.white)
                    .rotationEffect(.degrees(-45)).scaleEffect(x: 1, y: 0.56)
            }.offset(y: -gap)
        }
        .frame(width: side * 1.5, height: side * 0.9 + gap * 2)
        .accessibilityHidden(true)
    }
}

/// Quiet buttons on the dark and the blue plate.
struct PlateButton: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium)).lineLimit(1)
            .padding(.horizontal, 12).frame(minHeight: 30)
            .foregroundStyle(prominent ? Plate.windows : .white)
            .background(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.13)), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(enabled ? (configuration.isPressed ? 0.65 : 1) : 0.4)
            .contentShape(Rectangle())
    }
}

/// The power button of the PC. Its ring is the light: green when the VM runs, amber while it starts or shuts down.
struct PowerButton: View {
    var state: Machine.State
    var system: String
    var action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var dim = false
    private var light: Color { switch state { case .off: .white.opacity(0.28); case .running: Plate.on; default: Plate.wait } }
    private var waits: Bool { state == .starting || state == .stopping }

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(LinearGradient(colors: [Color(white: 0.27), Color(white: 0.13)], startPoint: .top, endPoint: .bottom))
                Circle().strokeBorder(light, lineWidth: 3).shadow(color: light.opacity(state == .off ? 0 : 0.8), radius: 5).opacity(waits && dim ? 0.25 : 1)
                Image(systemName: "power").font(.system(size: 25, weight: .semibold)).foregroundStyle(.white)
            }
            .frame(width: 68, height: 68)
        }
        .buttonStyle(.plain).disabled(waits)
        .accessibilityLabel(state == .off ? "Start \(system)" : "Shut \(system) down")
        .help(state == .off ? "Start \(system)" : state == .running ? "Shut \(system) down" : "")
        .onChange(of: waits, initial: true) { _, now in
            guard now, !still else { dim = false; return }
            withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { dim = true }
        }
    }
}
