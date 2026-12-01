import ActivityKit
import SwiftUI
import WidgetKit

// House palette (app/static/style.css)
private extension Color {
    static let paperHi = Color(red: 0xf3 / 255, green: 0xe9 / 255, blue: 0xd3 / 255)
    static let navy = Color(red: 0x16 / 255, green: 0x26 / 255, blue: 0x33 / 255)
    static let vermilion = Color(red: 0xb2 / 255, green: 0x3e / 255, blue: 0x28 / 255)
    static let muted = Color(red: 0x6b / 255, green: 0x68 / 255, blue: 0x58 / 255)
    static let gold = Color(red: 0xc9 / 255, green: 0xa0 / 255, blue: 0x43 / 255)
}

@main
struct KenjiroWidgets: WidgetBundle {
    var body: some Widget { RestLiveActivity() }
}

struct RestLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RestAttributes.self) { ctx in
            LockScreenRest(state: ctx.state)
                .activityBackgroundTint(.paperHi)
                .activitySystemActionForegroundColor(.navy)
        } dynamicIsland: { ctx in
            let s = ctx.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("REST", systemImage: "timer").font(.caption.weight(.semibold)).foregroundColor(.vermilion)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(timerInterval: Date()...max(Date(), s.end), countsDown: true)
                        .font(.title2.monospacedDigit().weight(.semibold)).multilineTextAlignment(.trailing)
                        .frame(maxWidth: 90)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(timerInterval: s.end.addingTimeInterval(-Double(s.total))...s.end, countsDown: true) {
                            EmptyView()
                        } currentValueLabel: { EmptyView() }
                        .tint(.vermilion)
                        Text(s.next).font(.subheadline).lineLimit(1)
                    }
                }
            } compactLeading: {
                Image(systemName: "dumbbell.fill").foregroundColor(.vermilion)
            } compactTrailing: {
                Text(timerInterval: Date()...max(Date(), s.end), countsDown: true)
                    .monospacedDigit().frame(maxWidth: 44)
            } minimal: {
                Text(timerInterval: Date()...max(Date(), s.end), countsDown: true)
                    .monospacedDigit().font(.caption2).frame(maxWidth: 36)
            }
        }
    }
}

struct LockScreenRest: View {
    let state: RestAttributes.ContentState
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("REST").font(.caption.weight(.semibold)).tracking(1.5).foregroundColor(.vermilion)
                Spacer()
                Text(timerInterval: Date()...max(Date(), state.end), countsDown: true)
                    .font(.system(size: 34, weight: .semibold, design: .serif).monospacedDigit())
                    .foregroundColor(.navy).multilineTextAlignment(.trailing)
            }
            ProgressView(timerInterval: state.end.addingTimeInterval(-Double(state.total))...state.end, countsDown: true) {
                EmptyView()
            } currentValueLabel: { EmptyView() }
            .tint(.vermilion)
            HStack {
                Text(state.next).font(.subheadline.weight(.medium)).foregroundColor(.navy).lineLimit(1)
                Spacer()
                Text(state.done).font(.caption).foregroundColor(.muted).lineLimit(1)
            }
        }
        .padding(16)
    }
}
