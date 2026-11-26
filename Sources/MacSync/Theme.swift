import SwiftUI

enum Neon {
    static let bg = Color(red: 0.027, green: 0.024, blue: 0.059)
    static let panel = Color(red: 0.055, green: 0.043, blue: 0.118)
    static let cyan = Color(red: 0, green: 0.94, blue: 1)
    static let magenta = Color(red: 1, green: 0.17, blue: 0.84)
    static let yellow = Color(red: 0.99, green: 0.93, blue: 0.04)
    static let green = Color(red: 0.22, green: 1, blue: 0.53)
    static let red = Color(red: 1, green: 0.22, blue: 0.38)
    static let dim = Color.white.opacity(0.45)
    static let palette = [cyan, magenta, yellow, green]

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

/// Rectangle with two cut corners.
struct Chamfer: Shape {
    var cut: CGFloat = 12
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + cut, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - cut))
        p.addLine(to: CGPoint(x: r.maxX - cut, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + cut))
        p.closeSubpath()
        return p
    }
}

struct GridBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Neon.bg, Color(red: 0.07, green: 0.02, blue: 0.14)],
                           startPoint: .top, endPoint: .bottom)
            Canvas { ctx, size in
                var path = Path()
                let step: CGFloat = 36
                var x: CGFloat = 0
                while x <= size.width { path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height)); x += step }
                var y: CGFloat = 0
                while y <= size.height { path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y)); y += step }
                ctx.stroke(path, with: .color(Neon.cyan.opacity(0.05)), lineWidth: 1)
            }
            RadialGradient(colors: [Neon.magenta.opacity(0.14), .clear], center: .topTrailing, startRadius: 0, endRadius: 500)
            RadialGradient(colors: [Neon.cyan.opacity(0.12), .clear], center: .bottomLeading, startRadius: 0, endRadius: 500)
        }
        .ignoresSafeArea()
    }
}

struct NeonButtonStyle: ButtonStyle {
    var color: Color
    var filled = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Neon.mono(12, .bold))
            .tracking(1)
            .foregroundColor(filled ? Neon.bg : color)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Chamfer(cut: 8).fill(filled ? color : color.opacity(0.08)))
            .overlay(Chamfer(cut: 8).stroke(color, lineWidth: 1))
            .shadow(color: color.opacity(configuration.isPressed ? 0.9 : 0.5), radius: configuration.isPressed ? 10 : 6)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(enabled ? 1 : 0.35)
    }
}

struct NeonToggle: ToggleStyle {
    var color: Color
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: configuration.isOn ? "square.fill" : "square")
                    .shadow(color: configuration.isOn ? color : .clear, radius: 5)
                configuration.label
            }
            .font(Neon.mono(11, .bold))
            .foregroundColor(configuration.isOn ? color : Neon.dim)
        }
        .buttonStyle(.plain)
    }
}

struct NeonField: View {
    @Binding var text: String
    var prompt: String
    var color: Color = Neon.cyan
    var secure = false

    var body: some View {
        Group {
            if secure {
                SecureField("", text: $text, prompt: Text(prompt).foregroundColor(Neon.dim))
            } else {
                TextField("", text: $text, prompt: Text(prompt).foregroundColor(Neon.dim))
            }
        }
        .textFieldStyle(.plain)
        .font(Neon.mono(13))
        .foregroundColor(.white)
        .padding(8)
        .background(Neon.bg.opacity(0.85))
        .overlay(Rectangle().stroke(color.opacity(0.6), lineWidth: 1))
    }
}

struct Panel<Accessory: View, Content: View>: View {
    let title: String
    let color: Color
    let accessoryLeading: Bool
    let accessory: Accessory
    let content: Content

    init(title: String, color: Color, accessoryLeading: Bool = false,
         @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.title = title; self.color = color; self.accessoryLeading = accessoryLeading
        self.accessory = accessory(); self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("▌" + title)
                    .font(Neon.mono(12, .black)).tracking(2)
                    .foregroundColor(color)
                    .shadow(color: color, radius: 5)
                if accessoryLeading {
                    accessory
                } else {
                    Spacer()
                    accessory
                }
            }
            content
        }
        .padding(14)
        .background(Chamfer().fill(Neon.panel.opacity(0.92)))
        .overlay(Chamfer().stroke(color.opacity(0.7), lineWidth: 1))
        .shadow(color: color.opacity(0.25), radius: 10)
    }
}

extension Panel where Accessory == EmptyView {
    init(title: String, color: Color, @ViewBuilder content: () -> Content) {
        self.init(title: title, color: color, accessory: { EmptyView() }, content: content)
    }
}
