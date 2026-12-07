import AppKit
import CoreGraphics
import SwiftUI
import PointCapture

@MainActor @Observable
final class WelcomeModel {
    var accessibility = Inspector.isTrusted
    var screenRecording = CGPreflightScreenCaptureAccess()
    var mcpCommand = ""
    var copied = false
    /// Problems Point found at launch that would otherwise look like a dead feature.
    var warnings: [String] = []
    var onStart: () -> Void = {}
    var onClose: () -> Void = {}

    func refresh() {
        accessibility = Inspector.isTrusted
        screenRecording = CGPreflightScreenCaptureAccess()
    }
}

/// Shown on first launch and whenever Point is opened again: the shortcut, what Point is allowed
/// to do, and the one command that connects an agent. It's also the way in when the menu bar icon is hidden.
struct WelcomeView: View {
    @Bindable var model: WelcomeModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Surface(padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Point").font(.system(size: 20, weight: .semibold))
                    Text("Point at anything on your Mac, say what's wrong, and your coding agent gets the note.")
                        .font(Theme.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 6) {
                    ForEach(["⌥", "⇧", "A"], id: \.self) { Keycap(key: $0) }
                    Text("starts pointing. Esc stops.").font(Theme.body).foregroundStyle(.secondary).padding(.leading, 4)
                }
                ForEach(model.warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(Theme.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(spacing: 0) {
                    permission("Accessibility", detail: "To see which element you click", granted: model.accessibility) {
                        Inspector.requestTrust()
                    }
                    Divider().opacity(0.5)
                    permission("Screen Recording", detail: "Optional. Attaches a picture; reopen Point after allowing it", granted: model.screenRecording) {
                        Inspector.requestScreenRecording()
                    }
                }
                .background(.white.opacity(0.05), in: .rect(cornerRadius: Theme.innerRadius, style: .continuous))
                VStack(alignment: .leading, spacing: 6) {
                    Text("Pin colour").font(Theme.caption.weight(.semibold)).foregroundStyle(.secondary)
                    PinColorPicker(alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Connect Claude Code").font(Theme.caption.weight(.semibold)).foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Text(model.mcpCommand)
                            .font(Theme.mono)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        PillButton(title: model.copied ? "Copied" : "Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(model.mcpCommand, forType: .string)
                            withAnimation(Theme.quick) { model.copied = true }
                        }
                    }
                    .padding(8)
                    .background(.white.opacity(0.05), in: .rect(cornerRadius: Theme.innerRadius, style: .continuous))
                }
                HStack {
                    Spacer()
                    PillButton(title: "Close", action: model.onClose).keyboardShortcut(.cancelAction)
                    PillButton(title: "Start pointing", prominent: true, action: model.onStart)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.accessibility)
                }
            }
        }
        .draggableWindow()
        .frame(width: 400)
        .task(id: model.copied) {
            guard model.copied, (try? await Task.sleep(for: .seconds(1.5))) != nil else { return }
            withAnimation(Theme.quick) { model.copied = false }
        }
    }

    private func permission(_ title: String, detail: String, granted: Bool, request: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(granted ? .green : .secondary)
                .contentTransition(.symbolEffect(.replace))
                // Granting a permission is rare and was the hard part, so the check gets a small bounce.
                .symbolEffect(.bounce, value: granted && !reduceMotion)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Theme.body)
                Text(detail).font(Theme.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !granted { PillButton(title: "Allow…", action: request) }
        }
        .padding(10)
        .animation(Theme.quick, value: granted)
    }
}

/// A key on the shortcut line: a little raised, the way the key under your finger is.
/// `lit` presses it in and colours it, for the onboarding practice that watches your keys.
struct Keycap: View {
    let key: String
    var lit = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Text(key)
            .font(.system(size: 13, weight: .medium, design: .rounded))
            .foregroundStyle(lit ? .white : .primary)
            .frame(minWidth: 26, minHeight: 26)
            .background(lit ? Theme.pin : .white.opacity(0.10), in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.10), lineWidth: 0.5))
            .background(shape.fill(.black.opacity(0.5)).offset(y: lit ? 0.5 : 1.5))
            .offset(y: lit ? 1 : 0)
            .animation(Theme.quick, value: lit)
    }
}
