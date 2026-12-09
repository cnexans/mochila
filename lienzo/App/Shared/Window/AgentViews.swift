import LienzoCore
import SwiftUI

/// Toolbar pill "Claude conectado" shown while an agent wrote in the last 60 s. Click opens the
/// activity panel.
struct AgentIndicatorPill: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        // Redrawn every 5 s only while an agent is present, and once more when the pill expires: with no
        // agent around the pill schedules nothing (a perpetual timeline woke the app up forever).
        TimelineView(AgentPresenceSchedule(presence: app.library.agentPresence)) { context in
            if let presence = app.library.agentPresence, presence.isActive(at: context.date) {
                Button {
                    app.inspector = .activity
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Theme.agent)
                            .frame(width: 7, height: 7)
                            .overlay(Circle().stroke(Theme.agent.opacity(0.35), lineWidth: 3))
                        Text("\(presence.displayName) conectado")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.agent)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Theme.agent.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .help("Último cambio de \(presence.displayName): \(Self.timeText(presence.at, now: context.date)). Haz clic para ver la actividad.")
                .accessibilityLabel("\(presence.displayName) conectado")
                .accessibilityValue(presence.actor)
                .accessibilityIdentifier(AccessibilityID.toolbarAgentIndicator)
            }
        }
    }

    static func timeText(_ date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        return seconds < 5 ? "ahora" : "hace \(seconds) s"
    }
}

/// Update times of `AgentIndicatorPill`: every `interval` while the agent counts as present, then the
/// moment the presence expires (the pill disappears), then nothing.
struct AgentPresenceSchedule: TimelineSchedule {
    let presence: AgentPresence?
    var interval: TimeInterval = 5

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> [Date] {
        guard let presence else { return [startDate] }
        let end = presence.at.addingTimeInterval(AgentPresence.window)
        guard startDate < end else { return [startDate] }
        var dates = Array(stride(from: startDate, to: end, by: interval))
        dates.append(end)
        return dates
    }
}

/// "Claude añadió N tarjetas y M conexiones · Ver cambios · Deshacer todo" after agent batches
/// (Aceptar / Descartar when the board asks for confirmation).
struct AgentToastView: View {
    @Environment(AppModel.self) private var app

    /// Arrival and departure of the toast: short, and scoped to the toast (never the canvas behind it). It was a
    /// spring on the whole detail view; the arrival kept the iPad's main run loop busy for 1.3 s, now about 0.4 s
    /// (docs/MOBILE_NOTES.md "Idle after an agent batch": the system may still tick for a few seconds after
    /// the departure, with nothing to draw).
    static let transitionAnimation = Animation.easeOut(duration: 0.2)

    var body: some View {
        ZStack {
            if let toast = app.agentToast {
                toastView(toast)
            }
        }
        .animation(Self.transitionAnimation, value: app.agentToast?.id)
    }

    private func toastView(_ toast: AgentToastState) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Theme.agent))
            VStack(alignment: .leading, spacing: 1) {
                Text(toast.message)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(2)
                if toast.isPending {
                    Text("Pendiente de tu confirmación")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            Divider().frame(height: 18)
            Button("Ver cambios") { app.showAgentChanges() }
                .accessibilityIdentifier(AccessibilityID.agentToastShowChanges)
            if toast.isPending {
                Button("Aceptar") { app.acceptAgentToast() }
                    .accessibilityIdentifier(AccessibilityID.agentToastAccept)
                Button("Descartar") { app.undoAgentToast() }
                    .accessibilityIdentifier(AccessibilityID.agentToastDiscard)
            } else {
                Button("Deshacer todo") { app.undoAgentToast() }
                    .accessibilityIdentifier(AccessibilityID.agentToastUndoAll)
            }
            Button {
                app.dismissAgentToast()
            } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
            }
            .accessibilityLabel("Cerrar")
            .accessibilityIdentifier(AccessibilityID.agentToastClose)
        }
        .buttonStyle(.borderless)
        .font(.system(size: 12, weight: .medium))
        .tint(Theme.agent)
        .padding(.leading, 8)
        .padding(.trailing, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.agent.opacity(0.45), lineWidth: 1))
        .shadow(color: .black.opacity(0.15), radius: 10, y: 3)
        .id(toast.id)
        .transition(.move(edge: .top).combined(with: .opacity))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(toast.message)
        .accessibilityIdentifier(AccessibilityID.agentToast)
    }
}
