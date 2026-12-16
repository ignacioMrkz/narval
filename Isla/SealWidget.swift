import ActivityKit
import SwiftUI
import WidgetKit

@main
struct SealBundle: WidgetBundle { var body: some Widget { SealWidget() } }

struct SealWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SealAttributes.self) { c in
            if !c.state.isIdle {
                HStack(spacing: 12) {
                    Seal(state: c.state, large: true)
                    VStack(alignment: .leading, spacing: 4) { Words(state: c.state) }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .foregroundStyle(.white).activityBackgroundTint(.black)
            } else {
                // En la pantalla bloqueada iOS siempre dibuja la tarjeta: que al menos diga algo util.
                HStack(spacing: 10) {
                    Image("escucha_s_3").resizable().scaledToFit().frame(height: 34)
                    if let d = c.state.savedAt { Text("Note saved").bold(); Spacer(); Text(d, style: .time).foregroundStyle(.secondary) }
                    else { Text("Narval").bold(); Spacer(); Text(c.state.canHold == true ? "Press, hold and speak" : "Tap 4 times and speak").foregroundStyle(.secondary) }
                }
                .font(.subheadline).foregroundStyle(.white)
                .padding(.horizontal, 16).padding(.vertical, 8).activityBackgroundTint(.black)
            }
        } dynamicIsland: { c in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { if !c.state.isIdle { Seal(state: c.state, large: true) } }
                DynamicIslandExpandedRegion(.trailing) {
                    if !c.state.isIdle { VStack(alignment: .trailing, spacing: 4) { Words(state: c.state) }.frame(maxHeight: .infinity) }
                }
            } compactLeading: {
                if !c.state.isIdle { Seal(state: c.state) }
            } compactTrailing: {
                if c.state.recordingSince != nil { Clock(state: c.state).frame(maxWidth: 44) }
            } minimal: {
                if !c.state.isIdle { Seal(state: c.state) }
            }
            .keylineTint(c.state.recordingSince == nil ? nil : .red)
        }
    }
}

private struct Seal: View {
    let state: SealAttributes.ContentState
    var large = false
    var body: some View { SealAnimation(action: state.syncing && state.recordingSince == nil ? "pesca" : "escucha", large: large, start: state.loop) }
}

private struct Words: View {
    let state: SealAttributes.ContentState
    var body: some View {
        Text(state.recordingSince != nil ? "Listening" : "Getting your note").font(.headline)
        if state.recordingSince != nil {
            Clock(state: state).font(.title2.bold())
            Text(state.live == true ? String(localized: "Release to finish") : String(localized: "Press and hold to stop")).font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct Clock: View {
    let state: SealAttributes.ContentState
    var body: some View {
        if let s = state.recordingSince {
            Text(timerInterval: s...s.addingTimeInterval(7200), countsDown: false)
                .monospacedDigit().foregroundStyle(.red).multilineTextAlignment(.trailing)
        }
    }
}
