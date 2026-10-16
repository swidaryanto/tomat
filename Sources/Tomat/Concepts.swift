import SwiftUI

#if DEV_TOOLS

// Design exploration for Tomat's own identity (tomato kitchen timer).
// Static mock-ups only, rendered with `Tomat --concepts <dir>`; nothing here is wired to the app.

private enum Palette {
    static let tomato = Color(red: 0.89, green: 0.27, blue: 0.20)
    static let tomatoLight = Color(red: 0.98, green: 0.45, blue: 0.36)
    static let tomatoDeep = Color(red: 0.66, green: 0.15, blue: 0.12)
    static let leaf = Color(red: 0.31, green: 0.62, blue: 0.32)
    static let leafDeep = Color(red: 0.20, green: 0.45, blue: 0.22)
    static let cream = Color(red: 0.98, green: 0.95, blue: 0.90)
    static let ink = Color(red: 0.18, green: 0.14, blue: 0.13)
}

/// Pie slice from 12 o'clock, clockwise: the time left on a kitchen timer.
private struct Wedge: Shape {
    var fraction: Double
    func path(in r: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: r.midX, y: r.midY)
        p.move(to: c)
        p.addArc(center: c, radius: r.width / 2, startAngle: .degrees(-90),
                 endAngle: .degrees(-90 + 360 * fraction), clockwise: false)
        p.closeSubpath()
        return p
    }
}

/// Three leaves + stem, sitting on top of a tomato.
private struct Calyx: View {
    var size: CGFloat = 40
    var body: some View {
        ZStack {
            ForEach([CGFloat(-50), 0, 50], id: \.self) { (angle: CGFloat) in
                let dx: CGFloat = angle * size / 220
                let dy: CGFloat = angle == 0 ? -size * 0.12 : 0
                Image(systemName: "leaf.fill")
                    .font(.system(size: size * 0.5))
                    .foregroundStyle(Palette.leaf)
                    .rotationEffect(.degrees(Double(angle) - 45))
                    .offset(x: dx, y: dy)
            }
            Capsule().fill(Palette.leafDeep).frame(width: size * 0.09, height: size * 0.3).offset(y: -size * 0.28)
        }
        .frame(width: size, height: size * 0.6)
    }
}

/// Four little tomatoes = the Pomodoro cycle (filled = done).
private struct CycleDots: View {
    let done: Int
    var color: Color = Palette.tomato
    var empty: Color = .gray.opacity(0.3)
    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<4, id: \.self) { i in
                Circle().fill(i < done ? color : empty).frame(width: 8, height: 8)
                    .overlay(alignment: .top) {
                        if i < done { Capsule().fill(Palette.leaf).frame(width: 4, height: 2.5).offset(y: -1) }
                    }
            }
        }
    }
}

private struct RoundButton: View {
    let symbol: String
    var fill: Color
    var tint: Color
    var size: CGFloat = 38
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.36, weight: .bold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(Circle().fill(fill).shadow(color: .black.opacity(0.18), radius: 2, y: 1.5))
    }
}

// MARK: - A. Ripe: the device *is* a tomato with a timer dial

struct ConceptRipe: View {
    var body: some View {
        VStack(spacing: 16) {
            HStack {
                CycleDots(done: 1)
                Text("Session 2 of 4").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.55))
                Spacer()
                Text("OCT 08").font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.45))
            }
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [Palette.tomatoLight, Palette.tomato, Palette.tomatoDeep],
                                         center: UnitPoint(x: 0.35, y: 0.3), startRadius: 4, endRadius: 150))
                    .frame(width: 210, height: 210)
                    .shadow(color: Palette.tomatoDeep.opacity(0.5), radius: 10, y: 6)
                // remaining time as a lighter band around the dial
                Circle().trim(from: 0, to: 18.4 / 60)
                    .stroke(.white.opacity(0.28), style: StrokeStyle(lineWidth: 26, lineCap: .butt))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 150, height: 150)
                ForEach(0..<60, id: \.self) { (i: Int) in
                    let major: Bool = i % 5 == 0
                    Capsule().fill(Color.white.opacity(major ? 0.85 : 0.35))
                        .frame(width: major ? 2.2 : 1.2, height: major ? 9 : 5)
                        .offset(y: -92)
                        .rotationEffect(.degrees(Double(i) * 6))
                }
                Circle().fill(Palette.cream).frame(width: 112, height: 112)
                    .shadow(color: .black.opacity(0.2), radius: 3, y: 2)
                VStack(spacing: 1) {
                    Text("One way").font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.ink.opacity(0.55))
                    Text("18:24").font(.system(size: 32, weight: .semibold, design: .rounded))
                        .monospacedDigit().foregroundStyle(Palette.tomatoDeep)
                }
                Calyx(size: 54).offset(y: -112)
            }
            .padding(.top, 14)
            HStack(spacing: 22) {
                RoundButton(symbol: "minus", fill: Color(white: 0.22), tint: .white.opacity(0.8))
                RoundButton(symbol: "pause.fill", fill: Palette.tomato, tint: .white, size: 52)
                RoundButton(symbol: "plus", fill: Color(white: 0.22), tint: .white.opacity(0.8))
            }
        }
        .padding(18)
        .frame(width: 332)
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color(white: 0.12)))
    }
}

// MARK: - B. Leaf: calm cream card, progress ring that ripens

struct ConceptLeaf: View {
    var body: some View {
        VStack(spacing: 14) {
            HStack {
                CycleDots(done: 1, empty: Palette.ink.opacity(0.12))
                Spacer()
                Text("OCT 08").font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(Palette.ink.opacity(0.4))
            }
            ZStack {
                Circle().stroke(Palette.ink.opacity(0.07), lineWidth: 14)
                Circle().trim(from: 0, to: 18.4 / 25)
                    .stroke(AngularGradient(colors: [Palette.leaf, Palette.tomatoLight, Palette.tomato], center: .center),
                            style: StrokeStyle(lineWidth: 14, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: "leaf.fill").font(.system(size: 14)).foregroundStyle(Palette.leaf)
                    .rotationEffect(.degrees(-30)).offset(y: -92)
                VStack(spacing: 4) {
                    Text("18:24").font(.system(size: 46, weight: .medium, design: .rounded)).monospacedDigit()
                        .foregroundStyle(Palette.ink)
                    Text("One way").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.ink.opacity(0.5))
                }
            }
            .frame(width: 184, height: 184)
            HStack(spacing: 22) {
                RoundButton(symbol: "minus", fill: .white, tint: Palette.ink.opacity(0.6))
                RoundButton(symbol: "pause.fill", fill: Palette.tomato, tint: .white, size: 50)
                RoundButton(symbol: "plus", fill: .white, tint: Palette.ink.opacity(0.6))
            }
        }
        .padding(18)
        .frame(width: 332)
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Palette.cream))
    }
}

// MARK: - C. Kitchen Timer: twist the dial, like the original Pomodoro

struct ConceptKitchen: View {
    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 46, style: .continuous)
                    .fill(LinearGradient(colors: [Palette.tomatoLight, Palette.tomato, Palette.tomatoDeep],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 240, height: 210)
                    .shadow(color: Palette.tomatoDeep.opacity(0.4), radius: 8, y: 5)
                Calyx(size: 60).offset(y: -112)
                // white dial face with the minutes around it
                Circle().fill(Palette.cream).frame(width: 164, height: 164)
                Wedge(fraction: 18.4 / 60).fill(Palette.tomato.opacity(0.85)).frame(width: 128, height: 128)
                ForEach(0..<12, id: \.self) { (i: Int) in
                    let angle: Double = Double(i) * 30
                    Text(String(i * 5))
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundStyle(Palette.ink.opacity(0.6))
                        .rotationEffect(.degrees(-angle))
                        .offset(y: -72)
                        .rotationEffect(.degrees(angle))
                }
                // knob with a grip line, pointing at the remaining time
                Circle().fill(Palette.cream).frame(width: 46, height: 46).shadow(color: .black.opacity(0.25), radius: 3, y: 2)
                Capsule().fill(Palette.tomatoDeep).frame(width: 4, height: 30)
                    .offset(y: -8).rotationEffect(.degrees(360 * 18.4 / 60))
            }
            .padding(.top, 18)
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("One way").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.55))
                    Text("18:24").font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(.white)
                }
                Spacer()
                CycleDots(done: 1, empty: .white.opacity(0.2))
                RoundButton(symbol: "pause.fill", fill: Palette.tomato, tint: .white, size: 44)
            }
            .padding(.horizontal, 6)
            Text("Turn the dial to set the time").font(.system(size: 10)).foregroundStyle(.white.opacity(0.35))
        }
        .padding(18)
        .frame(width: 332)
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color(white: 0.13)))
    }
}

/// Shared app icon idea: a tomato whose face is a timer dial.
struct ConceptIcon: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 230, style: .continuous).fill(Palette.cream)
            Circle()
                .fill(RadialGradient(colors: [Palette.tomatoLight, Palette.tomato, Palette.tomatoDeep],
                                     center: UnitPoint(x: 0.35, y: 0.3), startRadius: 10, endRadius: 420))
                .frame(width: 720, height: 720).offset(y: 50)
            Wedge(fraction: 0.3).fill(.white.opacity(0.9)).frame(width: 380, height: 380).offset(y: 50)
            Circle().fill(Palette.tomatoDeep).frame(width: 60, height: 60).offset(y: 50)
            Calyx(size: 300).offset(y: -300)
        }
        .frame(width: 1024, height: 1024)
    }
}

@MainActor
enum ConceptRenderer {
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--concepts"), i + 1 < args.count else { return }
        let dir = URL(fileURLWithPath: args[i + 1])
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let items: [(String, AnyView, CGFloat)] = [
            ("A-ripe", AnyView(ConceptRipe()), 2),
            ("B-leaf", AnyView(ConceptLeaf()), 2),
            ("C-kitchen", AnyView(ConceptKitchen()), 2),
            ("icon", AnyView(ConceptIcon()), 0.5),
        ]
        for (name, view, scale) in items {
            let r = ImageRenderer(content: view.padding(name == "icon" ? 0 : 20))
            r.scale = scale
            if let img = r.nsImage, let tiff = img.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: dir.appendingPathComponent("\(name).png"))
            }
        }
        exit(0)
    }
}

#endif
