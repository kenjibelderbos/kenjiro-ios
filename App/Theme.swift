import SwiftUI

/// The house style (CLAUDE.md "Design"): ukiyo-e print on cream washi. Same tokens as app/static/style.css.
enum Ink {
    static let paper = Color(hex: 0xebdfc4)
    static let dusk = Color(hex: 0xe8cda6)
    static let paperHi = Color(hex: 0xf3e9d3)
    static let navy = Color(hex: 0x162633)
    static let sumi = Color(hex: 0x1b1712)
    static let vermilion = Color(hex: 0xb23e28)
    static let gold = Color(hex: 0xc9a043)
    static let muted = Color(hex: 0x6b6858)
    static let rule = Color(hex: 0x1b1712).opacity(0.16)
    static let field = Color(hex: 0x4c7a4a)          // done sets
    static let fieldTint = Color(hex: 0x4c7a4a).opacity(0.14)
    static let indigo = Color(hex: 0x2c4a5e)         // the sea of the print
    static let agave = Color(hex: 0x3f6f8a)
    static let rose = Color(hex: 0xb5677a)
    /// superset colours by order in the workout (same as phone web + watch): gold, agave blue, rose
    static func superset(_ i: Int) -> Color { [gold, agave, rose][i % 3] }
}

enum Typo {
    /// Shippori Mincho (bundled, Latin subset) for headings; falls back to the system serif
    static func serif(_ size: CGFloat, bold: Bool = true) -> Font {
        .custom(bold ? "ShipporiMincho-Bold" : "ShipporiMincho-SemiBold", size: size, relativeTo: .title)
    }
    /// Uppercase, letter-spaced small label
    static let label = Font.system(size: 11, weight: .semibold)
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }
}

/// Cream gradient background of every page (paper -> dusk from 55 %)
struct PaperBackground: View {
    var body: some View {
        LinearGradient(stops: [.init(color: Ink.paper, location: 0.55), .init(color: Ink.dusk, location: 1)],
                       startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
    }
}

struct Caps: View {
    let text: String
    var color: Color = Ink.muted
    init(_ text: String, color: Color = Ink.muted) { self.text = text; self.color = color }
    var body: some View {
        Text(text.uppercased()).font(Typo.label).tracking(1.6).foregroundStyle(color)
    }
}

/// Vermilion primary button: 2 pt radius, uppercase, letter-spaced
struct PrimaryButtonStyle: ButtonStyle {
    var wide = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold)).tracking(1.6).textCase(.uppercase)
            .foregroundStyle(Ink.paperHi)
            .frame(maxWidth: wide ? .infinity : nil).padding(.vertical, 15).padding(.horizontal, 18)
            .background(Ink.vermilion.opacity(configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: 2))
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
    }
}

/// Outlined quiet button
struct QuietButtonStyle: ButtonStyle {
    var wide = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold)).tracking(1.4).textCase(.uppercase)
            .foregroundStyle(Ink.sumi)
            .frame(maxWidth: wide ? .infinity : nil).padding(.vertical, 12).padding(.horizontal, 14)
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(Ink.sumi, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// Card: paper-hi, 1 pt rule border, 2 pt radius
struct Card<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content
    var body: some View {
        content.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Ink.paperHi, in: RoundedRectangle(cornerRadius: 2))
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(Ink.rule, lineWidth: 1))
    }
}
