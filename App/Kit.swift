import SwiftUI

// Pieces shared by all screens: sports, dates, badges, stat grid, segmented choice, body map, jar.

enum Sport {
    static let labels = ["ride": "Ride", "run": "Run", "swim": "Swim", "hike": "Hike", "walk": "Walk", "padel": "Padel", "strength": "Strength", "other": "Other"]
    static func label(_ g: String) -> String { labels[g] ?? "Other" }
    static func color(_ g: String) -> Color {
        switch g {
        case "ride": return Ink.vermilion
        case "run": return Ink.navy
        case "swim": return Color(hex: 0x3f6878)
        case "hike": return Color(hex: 0x5b7347)
        case "walk": return Color(hex: 0x7f8a4c)
        case "padel": return Color(hex: 0xc47f22)
        case "strength": return Color(hex: 0x6e4f33)
        default: return Color(hex: 0x8a8576)
        }
    }
    static func icon(_ g: String) -> Image { Image(labels[g] == nil ? "other" : g) }
}

enum Day {
    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian); f.locale = Locale(identifier: "en_GB"); f.dateFormat = format
        return f
    }
    private static let iso = formatter("yyyy-MM-dd"), long = formatter("d MMMM"), short = formatter("d MMM"), full = formatter("d MMM yyyy"), month = formatter("MMMM yyyy")
    /// The first ten characters say the day; a time after it is wall-clock time and is shown as it is
    static func date(_ s: String) -> Date { iso.date(from: String(s.prefix(10))) ?? Date() }
    static func iso(_ d: Date) -> String { iso.string(from: d) }
    static func short(_ s: String) -> String { short.string(from: date(s)) }
    static func long(_ s: String) -> String { long.string(from: date(s)) }
    static func full(_ s: String) -> String { full.string(from: date(s)) }
    static func month(_ s: String) -> String { month.string(from: date(s)) }
    static func number(_ s: String) -> Int { Int(s.dropFirst(8).prefix(2)) ?? 0 }
    static func time(_ s: String) -> String { String(s.dropFirst(11).prefix(5)) }
    static func add(_ n: Int, to s: String) -> String { iso(Calendar(identifier: .gregorian).date(byAdding: .day, value: n, to: date(s)) ?? date(s)) }
}

/// 65 -> "1h 05m"
func hoursMinutes(_ s: Int) -> String { s >= 3600 ? String(format: "%dh %02dm", s / 3600, s / 60 % 60) : "\(s / 60)m" }
/// 3908 -> "3 908"
func grouped(_ n: Int) -> String {
    let f = NumberFormatter(); f.numberStyle = .decimal; f.groupingSeparator = "\u{202f}"; f.usesGroupingSeparator = true; f.groupingSize = 3
    return f.string(from: NSNumber(value: n)) ?? String(n)
}

/// Round badge of a sport. Planned = outline; a race has a gold edge.
struct SportBadge: View {
    let group: String
    var size: CGFloat = 34
    var planned = false
    var race = false
    var body: some View {
        Sport.icon(group).resizable().scaledToFit()
            .frame(width: size * 0.62, height: size * 0.62)
            .foregroundStyle(planned ? Sport.color(group) : Ink.paperHi)
            .frame(width: size, height: size)
            .background { if !planned { Circle().fill(Sport.color(group)) } }
            .overlay { if planned { Circle().strokeBorder(race ? Ink.gold : Sport.color(group), lineWidth: race ? 2.5 : 1.5) } }
            .accessibilityLabel(Sport.label(group))
    }
}

struct JarIcon: View {
    let taken: Bool
    var size: CGFloat = 26
    var body: some View {
        ZStack {
            if taken {
                Image("jar-fill").resizable().foregroundStyle(Ink.indigo)
                Image("jar-lid").resizable().foregroundStyle(Ink.vermilion)
            }
            Image("jar").resizable().foregroundStyle(taken ? Ink.sumi : Ink.muted.opacity(0.65))
        }
        .frame(width: size, height: size)
    }
}

struct StatGrid: View {
    let stats: [Stat]
    var columns = 2
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .topLeading), count: columns), alignment: .leading, spacing: 16) {
            ForEach(stats, id: \.label) { s in StatCell(label: s.label, value: s.value, unit: s.unit) }
        }
    }
}

struct StatCell: View {
    let label: String
    let value: String
    var unit = ""
    var size: CGFloat = 25
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Caps(label).lineLimit(1).minimumScaleFactor(0.7)
            (Text(value).font(Typo.serif(size)) + Text(unit.isEmpty ? "" : " " + unit).font(.system(size: 13)).foregroundColor(Ink.muted))
                .foregroundColor(Ink.navy).lineLimit(1).minimumScaleFactor(0.6)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A row of choices; the chosen one is filled
struct Segmented<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value
    var wide = false
    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { value, label in
                Button { selection = value } label: {
                    Text(label).font(.system(size: 13, weight: .semibold)).lineLimit(1).fixedSize()
                        .foregroundStyle(selection == value ? Ink.paperHi : Ink.navy)
                        .frame(maxWidth: wide ? .infinity : nil).frame(height: 36).padding(.horizontal, 11)
                        .background(selection == value ? Ink.navy : .clear)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == value ? .isSelected : [])
            }
        }
        .background(Ink.paperHi).clipShape(RoundedRectangle(cornerRadius: 2))
        .overlay(RoundedRectangle(cornerRadius: 2).stroke(Ink.rule, lineWidth: 1))
    }
}

/// The page under a pushed screen: paper, title in the house font, scrolls
struct Page<Content: View>: View {
    var title: String?
    var offline = false
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let t = title { Text(t).font(Typo.serif(32)).foregroundStyle(Ink.navy).fixedSize(horizontal: false, vertical: true) }
                if offline { OfflineNote() }
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 32)
            .id("page")
        }
        .demoBottom()
        .background(PaperBackground())
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Ink.paper, for: .navigationBar)
    }
}

extension View {
    /// CI screenshots further down a page (-demo -bottom or -middle), once its data is there
    @ViewBuilder func demoBottom() -> some View {
        let args = ProcessInfo.processInfo.arguments
        if #available(iOS 17.0, *), Cloud.demo, args.contains("-bottom") || args.contains("-middle") {
            ScrollViewReader { page in
                defaultScrollAnchor(.bottom).task {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    page.scrollTo("page", anchor: args.contains("-middle") ? .center : .bottom)
                }
            }
        } else { self }
    }
}

struct OfflineNote: View {
    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(Ink.gold).frame(width: 7, height: 7)
            Text("No connection. This is the copy on your iPhone.").font(.footnote).foregroundStyle(Ink.muted)
        }
    }
}

/// While there is nothing to show yet: a quiet spinner, or what went wrong with a way to try again
struct Waiting: View {
    let error: String?
    let retry: () async -> Void
    var body: some View {
        VStack(spacing: 14) {
            if let e = error {
                Text(e).font(.subheadline).foregroundStyle(Ink.muted).multilineTextAlignment(.center)
                Button("Try again") { Task { await retry() } }.buttonStyle(QuietButtonStyle())
            } else { ProgressView().tint(Ink.vermilion) }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 70)
    }
}

// MARK: - body map (same drawing as app/templates/body.svg: front and back, 360 x 312)

struct BodyMap: View {
    let muscles: [String: Int]          // muscle -> number of exercises that hit it
    private static let size = CGSize(width: 360, height: 312)

    var body: some View {
        Canvas { ctx, size in
            let k = min(size.width / Self.size.width, size.height / Self.size.height)
            ctx.translateBy(x: (size.width - Self.size.width * k) / 2, y: (size.height - Self.size.height * k) / 2)
            ctx.scaleBy(x: k, y: k)
            for dx in [CGFloat(0), 180] { silhouette(ctx, dx) }
            for part in Self.parts {
                let n = muscles[part.muscle] ?? 0
                let color = n >= 2 ? Ink.vermilion : n == 1 ? Color(hex: 0xe58c3a) : Color(hex: 0xd3c199)
                ctx.fill(part.path, with: .color(color))
                ctx.stroke(part.path, with: .color(Ink.paperHi), lineWidth: 1)
            }
        }
        .aspectRatio(Self.size.width / Self.size.height, contentMode: .fit)
        .accessibilityLabel(muscles.isEmpty ? "No muscles trained" : "Trained: " + muscles.keys.sorted().map { $0.replacingOccurrences(of: "_", with: " ") }.joined(separator: ", "))
    }

    private func silhouette(_ base: GraphicsContext, _ dx: CGFloat) {
        var ctx = base
        ctx.translateBy(x: dx, y: 0)
        let skin = GraphicsContext.Shading.color(Color(hex: 0xe3d5b3))
        ctx.fill(oval(90, 24, 15, 15), with: skin)
        ctx.fill(Path(roundedRect: CGRect(x: 83, y: 36, width: 14, height: 14), cornerRadius: 4), with: skin)
        ctx.fill(shape("M62 52 Q90 44 118 52 L122 92 Q120 120 114 148 L66 148 Q60 120 58 92 Z"), with: skin)
        ctx.stroke(shape("M61 58 L45 104 L37 150 M119 58 L135 104 L143 150"), with: skin, style: StrokeStyle(lineWidth: 17, lineCap: .round, lineJoin: .round))
        ctx.stroke(shape("M77 146 L73 220 L70 292 M103 146 L107 220 L110 292"), with: skin, style: StrokeStyle(lineWidth: 24, lineCap: .round, lineJoin: .round))
        for (x, y, rx, ry) in [(36, 160, 7, 7), (144, 160, 7, 7), (68, 301, 10, 5), (112, 301, 10, 5)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
            ctx.fill(oval(x, y, rx, ry), with: skin)
        }
    }

    private struct Part { let muscle: String; let path: Path }
    private static let parts: [Part] = {
        var p: [Part] = []
        func add(_ m: String, _ paths: Path...) { for x in paths { p.append(Part(muscle: m, path: x)) } }
        // front
        add("traps", shape("M76 50 Q90 46 104 50 L100 56 Q90 53 80 56 Z"))
        add("shoulders", oval(63, 61, 11, 10), oval(117, 61, 11, 10))
        add("chest", shape("M67 62 Q78 56 88 60 L88 84 Q76 90 67 82 Q62 72 67 62 Z"), shape("M113 62 Q102 56 92 60 L92 84 Q104 90 113 82 Q118 72 113 62 Z"))
        add("biceps", oval(52, 89, 6.5, 14, 18), oval(128, 89, 6.5, 14, -18))
        add("forearms", oval(41, 128, 6, 16, 10), oval(139, 128, 6, 16, -10))
        for y in [CGFloat(90), 104, 118] {
            for x in [CGFloat(79), 91] { add("abs", Path(roundedRect: CGRect(x: x, y: y, width: 10, height: 12), cornerRadius: 3)) }
        }
        add("obliques", shape("M66 92 Q72 96 76 102 L76 132 Q69 128 66 116 Q64 104 66 92 Z"), shape("M114 92 Q108 96 104 102 L104 132 Q111 128 114 116 Q116 104 114 92 Z"))
        add("quads", shape("M66 152 Q75 147 86 152 L84 206 Q76 214 68 206 Q63 180 66 152 Z"), shape("M114 152 Q105 147 94 152 L96 206 Q104 214 112 206 Q117 180 114 152 Z"))
        // back
        add("traps", shape("M270 44 L292 58 L270 96 L248 58 Z"))
        add("rear_delts", oval(243, 61, 11, 10), oval(297, 61, 11, 10))
        add("triceps", oval(232, 89, 6.5, 14, 18), oval(308, 89, 6.5, 14, -18))
        add("lats", shape("M246 70 Q256 72 266 96 L266 124 Q254 120 248 104 Q244 86 246 70 Z"), shape("M294 70 Q284 72 274 96 L274 124 Q286 120 292 104 Q296 86 294 70 Z"))
        add("lower_back", Path(roundedRect: CGRect(x: 262, y: 118, width: 16, height: 24), cornerRadius: 5))
        add("glutes", oval(259, 159, 12, 12), oval(281, 159, 12, 12))
        add("hamstrings", oval(258, 196, 9, 22), oval(282, 196, 9, 22))
        add("calves", oval(252, 250, 8.5, 20), oval(288, 250, 8.5, 20))
        return p
    }()
}

/// Ellipse around (x, y), turned by `degrees`
private func oval(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ degrees: CGFloat = 0) -> Path {
    let e = Path(ellipseIn: CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2))
    return e.applying(CGAffineTransform(translationX: x, y: y).rotated(by: degrees * .pi / 180))
}

/// The bit of SVG path language the body map uses: absolute M, L, Q and Z, separated by spaces
private func shape(_ d: String) -> Path {
    var path = Path(), command: Character = "M", numbers: [CGFloat] = []
    func flush() {
        switch command {
        case "M" where numbers.count >= 2: path.move(to: CGPoint(x: numbers[0], y: numbers[1]))
        case "L" where numbers.count >= 2: path.addLine(to: CGPoint(x: numbers[0], y: numbers[1]))
        case "Q" where numbers.count >= 4: path.addQuadCurve(to: CGPoint(x: numbers[2], y: numbers[3]), control: CGPoint(x: numbers[0], y: numbers[1]))
        default: break
        }
        numbers = []
    }
    for word in d.split(separator: " ") {
        var word = word
        if let c = word.first, c.isLetter {
            flush()
            command = c
            word = word.dropFirst()
            if c == "Z" { path.closeSubpath() }
        }
        if let n = Double(word) { numbers.append(CGFloat(n)) }
    }
    flush()
    return path
}
