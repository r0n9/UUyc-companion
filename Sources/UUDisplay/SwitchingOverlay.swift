// 切屏提示浮层：识别到控制端并开始切换虚拟屏时，在屏幕上方醒目提示画面将短暂停顿数秒，切换收敛后自动淡出
import AppKit
import QuartzCore
import SwiftUI

private struct SwitchingOverlayView: View {
    let notice: SwitchingNotice

    private var subtitle: String {
        notice.disablingPhysical
            ? "目标分辨率 \(notice.sizeLabel) · 画面将短暂停顿数秒，随后仅保留虚拟屏"
            : "目标分辨率 \(notice.sizeLabel) · 画面将短暂停顿数秒，完成后自动恢复"
    }

    var body: some View {
        HStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.accentColor.opacity(0.22))
                    .frame(width: 48, height: 48)
                Image(systemName: "display.2")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("正在为「\(notice.deviceName)」切换虚拟屏")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                    ProgressView()
                        .controlSize(.small)
                        .environment(\.colorScheme, .dark)
                }
                Text(subtitle)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.85))
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        .background(
            VisualEffectBlur(material: .hudWindow, blendingMode: .behindWindow)
                .clipShape(RoundedRectangle(cornerRadius: 16))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.35), radius: 20, y: 8)
    }
}

private struct VisualEffectBlur: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blendingMode
        v.state = .active
        v.appearance = NSAppearance(named: .darkAqua)
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = material
        v.blendingMode = blendingMode
    }
}

@MainActor
final class SwitchingOverlayController {
    private var windows: [NSWindow] = []
    private var current: SwitchingNotice?
    private var safetyTimer: Timer?
    private var screenObserver: NSObjectProtocol?
    private var hideGeneration = 0

    func update(_ notice: SwitchingNotice?) {
        guard let notice else {
            hide()
            return
        }
        show(notice)
    }

    private func show(_ notice: SwitchingNotice) {
        hideGeneration += 1
        current = notice
        rebuildWindows(for: notice)
        safetyTimer?.invalidate()
        safetyTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in self?.hide() }
        }
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let current = self.current else { return }
                    self.rebuildWindows(for: current)
                }
            }
        }
    }

    private func hide() {
        current = nil
        safetyTimer?.invalidate()
        safetyTimer = nil
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        guard !windows.isEmpty else { return }
        hideGeneration += 1
        let gen = hideGeneration
        let closing = windows
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.25
            closing.forEach { $0.animator().alphaValue = 0 }
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.hideGeneration == gen else { return }
                closing.forEach { $0.orderOut(nil) }
                self.windows.removeAll { w in closing.contains(where: { $0 === w }) }
            }
        })
    }

    private func rebuildWindows(for notice: SwitchingNotice) {
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 10)
        for screen in NSScreen.screens {
            let view = NSHostingView(rootView: SwitchingOverlayView(notice: notice))
            view.frame = NSRect(origin: .zero, size: view.fittingSize)
            view.layoutSubtreeIfNeeded()
            let size = view.fittingSize
            let vf = screen.visibleFrame
            let origin = NSPoint(
                x: vf.midX - size.width / 2,
                y: vf.minY + vf.height * 0.72 - size.height / 2
            )
            let w = NSWindow(
                contentRect: NSRect(origin: origin, size: size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            w.contentView = view
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.ignoresMouseEvents = true
            w.level = level
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            w.isReleasedWhenClosed = false
            w.alphaValue = 1
            w.orderFrontRegardless()
            w.displayIfNeeded()
            windows.append(w)
        }
        CATransaction.flush()
    }
}
