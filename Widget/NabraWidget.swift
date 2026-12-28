import ActivityKit
import SwiftUI
import WidgetKit

@main
struct NabraWidgets: WidgetBundle {
    var body: some Widget { TaskActivity() }
}

struct TaskActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NabraActivityAttributes.self) { context in
            HStack(spacing: 14) {
                PhaseIcon(phase: context.state.phase).font(.title2).frame(width: 32)
                VStack(alignment: .leading, spacing: 3) {
                    Text(context.state.title).font(.headline).lineLimit(1)
                    Text(context.state.detail.isEmpty ? context.state.status : context.state.detail)
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
                if !context.state.phase.isOver { Buttons(phase: context.state.phase, labels: context.attributes.labels) }
            }
            .padding(16)
            .activityBackgroundTint(Color(red: 0.05, green: 0.06, blue: 0.09))
            .activitySystemActionForegroundColor(.white)
            .environment(\.colorScheme, .dark)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { PhaseIcon(phase: context.state.phase).font(.title2).padding(.leading, 4) }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.step > 0, !context.state.phase.isResting { Text(context.state.step, format: .number).monospacedDigit().padding(.trailing, 4) }
                }
                DynamicIslandExpandedRegion(.center) { Text(context.state.title).font(.headline).lineLimit(1) }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text(context.state.detail.isEmpty ? context.state.status : context.state.detail)
                            .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        Spacer(minLength: 8)
                        if !context.state.phase.isOver { Buttons(phase: context.state.phase, labels: context.attributes.labels) }
                    }
                }
            } compactLeading: {
                PhaseIcon(phase: context.state.phase)
            } compactTrailing: {
                if context.state.step > 0, !context.state.phase.isResting {
                    Text(context.state.step, format: .number).monospacedDigit().foregroundStyle(.secondary)
                } else {
                    Text(context.state.title).font(.caption2).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 56)
                }
            } minimal: {
                PhaseIcon(phase: context.state.phase)
            }
        }
    }
}

private struct Buttons: View {
    let phase: NabraActivityAttributes.ContentState.Phase
    let labels: NabraActivityAttributes.Labels
    var body: some View {
        HStack(spacing: 8) {
            if phase == .approval {
                Button(intent: AnswerIntent(approve: true)) { Label(labels.yes, systemImage: "checkmark") }.tint(.green)
                Button(intent: AnswerIntent(approve: false)) { Label(labels.no, systemImage: "xmark") }.tint(.gray)
            } else {
                Button(intent: StopTaskIntent()) { Label(labels.stop, systemImage: "stop.fill") }.tint(.red)
            }
        }
        .labelStyle(.iconOnly)
        .buttonBorderShape(.circle)
    }
}

private struct PhaseIcon: View {
    let phase: NabraActivityAttributes.ContentState.Phase
    var body: some View {
        switch phase {
        case .standby: Image(systemName: "waveform").foregroundStyle(.secondary)
        case .listening: Image(systemName: "waveform").foregroundStyle(.teal).symbolEffect(.variableColor.iterative)
        case .thinking: Image(systemName: "ellipsis").foregroundStyle(.teal)
        case .acting: Image(systemName: "hand.tap.fill").foregroundStyle(.teal)
        case .waiting, .approval: Image(systemName: "questionmark.circle.fill").foregroundStyle(.yellow)
        case .paused: Image(systemName: "pause.circle.fill").foregroundStyle(.yellow)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }
}

extension NabraActivityAttributes.ContentState.Phase {
    var isResting: Bool { self == .standby || self == .listening }
    var isOver: Bool { self == .done || self == .failed }
}
