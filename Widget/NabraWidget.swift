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
                    Text(context.attributes.goal).font(.headline).lineLimit(1)
                    Text(context.state.detail.isEmpty ? context.state.status : context.state.detail)
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
                if !context.state.phase.isOver { StopButton(label: context.attributes.stopLabel) }
            }
            .padding(16)
            .activityBackgroundTint(Color(red: 0.05, green: 0.06, blue: 0.09))
            .activitySystemActionForegroundColor(.white)
            .environment(\.colorScheme, .dark)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { PhaseIcon(phase: context.state.phase).font(.title2).padding(.leading, 4) }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.step > 0 { Text(context.state.step, format: .number).monospacedDigit().padding(.trailing, 4) }
                }
                DynamicIslandExpandedRegion(.center) { Text(context.attributes.goal).font(.headline).lineLimit(1) }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text(context.state.detail.isEmpty ? context.state.status : context.state.detail)
                            .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        Spacer(minLength: 8)
                        if !context.state.phase.isOver { StopButton(label: context.attributes.stopLabel) }
                    }
                }
            } compactLeading: {
                PhaseIcon(phase: context.state.phase)
            } compactTrailing: {
                Text(context.state.step, format: .number).monospacedDigit().foregroundStyle(.secondary)
            } minimal: {
                PhaseIcon(phase: context.state.phase)
            }
        }
    }
}

private struct StopButton: View {
    let label: String
    var body: some View {
        Button(intent: StopTaskIntent()) { Label(label, systemImage: "stop.fill").labelStyle(.iconOnly) }
            .tint(.red)
            .buttonBorderShape(.circle)
    }
}

private struct PhaseIcon: View {
    let phase: NabraActivityAttributes.ContentState.Phase
    var body: some View {
        switch phase {
        case .thinking: Image(systemName: "ellipsis").foregroundStyle(.teal)
        case .acting: Image(systemName: "hand.tap.fill").foregroundStyle(.teal)
        case .waiting: Image(systemName: "questionmark.circle.fill").foregroundStyle(.yellow)
        case .paused: Image(systemName: "pause.circle.fill").foregroundStyle(.yellow)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }
}

extension NabraActivityAttributes.ContentState.Phase {
    var isOver: Bool { self == .done || self == .failed }
}
