import SwiftUI

/// The four tabs, or the login once
struct RootView: View {
    @EnvironmentObject var account: Account
    @EnvironmentObject var nav: Nav
    @ObservedObject private var habits = Habits.shared
    private var showLogin: Bool { Cloud.demo ? ProcessInfo.processInfo.arguments.contains("-login") : !account.isLoggedIn }

    var body: some View {
        if showLogin { LoginView() } else {
            TabView(selection: $nav.tab) {
                WeekTab().tabItem { Label("Week", systemImage: "calendar") }.tag(AppTab.week)
                GymTab().tabItem { Label("Gym", systemImage: "dumbbell") }.tag(AppTab.gym)
                HeatmapTab().tabItem { Label("Map", systemImage: "map") }.tag(AppTab.map)
                RoutesTab().tabItem { Label("Routes", systemImage: "point.topleft.down.curvedto.point.bottomright.up") }.tag(AppTab.routes)
            }
            .tint(Ink.vermilion)
            .preferredColorScheme(.light)                                    // the cream is the identity
            .task { await habits.appear(); await Cloud.shared.prepareOffline() }     // also right after logging in
            .onChange(of: habits.openWeek) { _ in nav.week = nil; nav.weekPath = []; nav.tab = .week }       // tapped the reminder
        }
    }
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
