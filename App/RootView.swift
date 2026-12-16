import SwiftUI
import WebKit

/// Native tab bar: Week · Gym · Map · Routes. Gym is native SwiftUI; the others are the site's pages for now.
struct RootView: View {
    @EnvironmentObject var account: Account
    @State private var tab: Tab = Self.initialTab
    @ObservedObject private var habits = Habits.shared
    enum Tab: Hashable { case week, gym, map, routes }

    static var initialTab: Tab {
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-tab"), i + 1 < a.count {
            return ["week": .week, "map": .map, "routes": .routes][a[i + 1]] ?? .gym
        }
        return .gym
    }
    private var demo: Bool { ProcessInfo.processInfo.arguments.contains("-demo") }

    var body: some View {
        if account.isLoggedIn || (demo && !ProcessInfo.processInfo.arguments.contains("-login")) {
            TabView(selection: $tab) {
                WebTab(path: "/").tabItem { Label("Week", systemImage: "calendar") }.tag(Tab.week)
                GymTab().tabItem { Label("Gym", systemImage: "dumbbell") }.tag(Tab.gym)
                WebTab(path: "/map").tabItem { Label("Map", systemImage: "map") }.tag(Tab.map)
                WebTab(path: "/routes/plan").tabItem { Label("Routes", systemImage: "point.topleft.down.curvedto.point.bottomright.up") }.tag(Tab.routes)
            }
            .tint(Ink.vermilion)
            .onAppear { if habits.openWeek > 0 { tab = .week }; Task { await habits.appear() } }   // also right after logging in
            .onChange(of: habits.openWeek) { _ in tab = .week }                                   // tapped the reminder
        } else {
            LoginView()
        }
    }
}

/// A site page in a native tab (one web view per tab, kept alive while switching)
struct WebTab: UIViewControllerRepresentable {
    let path: String
    func makeUIViewController(context: Context) -> ShellViewController { ShellViewController(start: .site(path)) }
    func updateUIViewController(_ vc: ShellViewController, context: Context) {}
}

/// The watch link screen (bundled page: watch status + Bluetooth test); native in a later step
struct WatchScreen: View {
    var body: some View {
        BundledPage(name: "watch").ignoresSafeArea(edges: .bottom)
            .navigationTitle("Watch").navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
    }
}

struct BundledPage: UIViewControllerRepresentable {
    let name: String
    func makeUIViewController(context: Context) -> ShellViewController { ShellViewController(start: .bundled(name)) }
    func updateUIViewController(_ vc: ShellViewController, context: Context) {}
}

// MARK: - login (once; the token goes to the Keychain)

struct LoginView: View {
    @EnvironmentObject var account: Account
    @State private var user = UserDefaults.standard.string(forKey: "username") ?? ""
    @State private var pass = ""
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focus: Field?
    enum Field { case user, pass }

    var body: some View {
        GeometryReader { g in
            ScrollView {
                VStack(spacing: 0) {
                    Image("Landscape").resizable().scaledToFill()
                        .frame(width: g.size.width, height: g.size.height * 0.46).clipped()
                        .overlay(alignment: .bottom) { Rectangle().fill(Ink.sumi).frame(height: 3) }
                    VStack(alignment: .leading, spacing: 22) {
                        Image("BrandMark").resizable().scaledToFit().frame(height: 46).padding(.top, 28)
                        VStack(alignment: .leading, spacing: 18) {
                            UnderlineField(label: "Username", text: $user, secure: false)
                                .focused($focus, equals: .user).submitLabel(.next).onSubmit { focus = .pass }
                                .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                            UnderlineField(label: "Password", text: $pass, secure: true)
                                .focused($focus, equals: .pass).submitLabel(.go).onSubmit { submit() }
                                .textContentType(.password)
                        }
                        if let e = error { Text(e).font(.footnote).foregroundStyle(Ink.vermilion) }
                        Button { submit() } label: { Text(busy ? "Logging in…" : "Log in") }
                            .buttonStyle(PrimaryButtonStyle()).disabled(busy || user.isEmpty || pass.isEmpty)
                        Text("You stay logged in on this iPhone.").font(.footnote).foregroundStyle(Ink.muted)
                    }
                    .padding(.horizontal, 26).padding(.bottom, 40)
                }
            }
            .background(PaperBackground())
            .ignoresSafeArea(edges: .top)
        }
    }

    private func submit() {
        guard !user.isEmpty, !pass.isEmpty, !busy else { return }
        busy = true; error = nil
        Task {
            do { try await account.logIn(username: user.trimmingCharacters(in: .whitespaces), password: pass) }
            catch { self.error = error.localizedDescription }
            busy = false
        }
    }
}

/// Underline-only input (no boxes), small uppercase label above
struct UnderlineField: View {
    let label: String
    @Binding var text: String
    let secure: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Caps(label)
            Group { if secure { SecureField("", text: $text) } else { TextField("", text: $text) } }
                .font(.system(size: 18)).foregroundStyle(Ink.navy).padding(.vertical, 6)
            Rectangle().fill(Ink.navy.opacity(0.5)).frame(height: 1)
        }
    }
}
