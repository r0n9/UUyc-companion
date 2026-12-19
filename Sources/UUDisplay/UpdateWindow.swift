// 更新窗口：展示版本对比、更新日志、下载校验进度与热更新操作
import AppKit
import SwiftUI

struct UpdateView: View {
    @ObservedObject var manager: UpdateManager
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text("软件更新").font(.title2.bold())
                    Text("当前版本：\(manager.currentVersion)").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }

            contentCard

            Toggle("自动检查更新", isOn: Binding(
                get: { manager.autoCheckEnabled },
                set: { manager.setAutoCheckEnabled($0) }
            ))
            .font(.callout)

            Divider()

            footerButtons
        }
        .padding(22)
        .frame(width: 520)
    }

    @ViewBuilder
    private var contentCard: some View {
        switch manager.phase {
        case .idle:
            statusBox(icon: "arrow.triangle.2.circlepath", color: .secondary,
                      title: "点击「立即检查」查询最新正式版本",
                      detail: "也可开启自动检查，有新版本时会提示并支持校验后一键更新重启。")
        case .checking:
            HStack(spacing: 12) {
                ProgressView().controlSize(.small)
                Text("正在查询 GitHub Releases 最新版本…").font(.callout)
                Spacer()
            }
            .padding(14)
            .background(cardBackground)
        case .upToDate(let version):
            statusBox(icon: "checkmark.circle.fill", color: .green,
                      title: "当前已是最新版本（\(version)）",
                      detail: "无需更新。")
        case .available(let info):
            releaseDetails(info)
        case .downloading(let info, let progress):
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("下载中…").font(.headline)
                    Spacer()
                    Text("\(Int((progress * 100).rounded()))%").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
                ProgressView(value: progress)
                Text(info.version).font(.caption).foregroundStyle(.secondary)
            }
            .padding(14)
            .background(cardBackground)
        case .verifying(let info):
            HStack(spacing: 12) {
                ProgressView().controlSize(.small)
                Text("校验中…").font(.headline)
                Spacer()
                Text(info.version).font(.caption).foregroundStyle(.secondary)
            }
            .padding(14)
            .background(cardBackground)
        case .readyToInstall(let info, _, let preserved):
            VStack(alignment: .leading, spacing: 10) {
                Label("版本 \(info.version) 已校验完成，可以安装", systemImage: "checkmark.seal.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                if preserved {
                    Label("签名与当前版本一致，重启后自动保留「辅助功能」授权。", systemImage: "lock.shield.fill")
                        .font(.callout)
                        .foregroundStyle(.green)
                } else {
                    Label("新旧版本签名不一致（如首次从 ad-hoc 或旧包标识升级），本次重启后需重新授权辅助功能一次；若曾开启登录自启，也需重新切换一次。", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let block = manager.currentInstallBlockReason {
                    Label(block.message, systemImage: "exclamationmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else if manager.isRemoteSessionActive {
                    Label("重启期间屏幕会短暂切换，新版启动后会自动恢复连接状态。", systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(cardBackground)
        case .installing(let info):
            HStack(spacing: 12) {
                ProgressView().controlSize(.small)
                Text("正在退出旧版并安装 \(info.version)，完成后会自动重新打开…").font(.callout)
                Spacer()
            }
            .padding(14)
            .background(cardBackground)
        case .failed(let message):
            statusBox(icon: "exclamationmark.triangle.fill", color: .orange,
                      title: "更新未能完成",
                      detail: message)
        }
    }

    private func releaseDetails(_ info: UpdateInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Label("发现新版本：\(info.version)", systemImage: "sparkles")
                    .font(.headline)
                    .foregroundStyle(.tint)
                Spacer()
                if !info.canHotUpdate {
                    Text("仅支持手动下载").font(.caption).foregroundStyle(.orange)
                }
            }
            ScrollView {
                Text(info.notes)
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(height: 150)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))

            if let block = manager.currentInstallBlockReason, info.canHotUpdate {
                Label(block.message, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(cardBackground)
    }

    private func statusBox(icon: String, color: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(14)
        .background(cardBackground)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor))
    }

    @ViewBuilder
    private var footerButtons: some View {
        HStack(spacing: 10) {
            switch manager.phase {
            case .idle, .upToDate:
                Button("打开发布页") { NSWorkspace.shared.open(UpdateParser.releasesPageURL) }
                Spacer()
                Button("关闭") { onClose() }
                Button("立即检查") { manager.check(silent: false) }
                    .keyboardShortcut(.defaultAction)
            case .checking:
                Spacer()
                Button("关闭") { onClose() }
            case .available(let info):
                Button("跳过此版本") { manager.skipVersion(info.version); onClose() }
                Button("查看发布页") { NSWorkspace.shared.open(info.releasePageURL) }
                Spacer()
                Button("稍后") { onClose() }
                if info.canHotUpdate {
                    Button("下载并更新") { manager.downloadAndPrepare(info) }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("前往下载") { NSWorkspace.shared.open(info.releasePageURL) }
                        .keyboardShortcut(.defaultAction)
                }
            case .downloading:
                Spacer()
                Button("取消下载") { manager.cancelDownload() }
            case .verifying, .installing:
                Spacer()
            case .readyToInstall(let info, _, _):
                Button("查看发布页") { NSWorkspace.shared.open(info.releasePageURL) }
                Spacer()
                Button("稍后") { onClose() }
                Button("立即安装并重启") { manager.installAndRelaunch() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(manager.currentInstallBlockReason != nil)
            case .failed:
                Button("打开发布页") { NSWorkspace.shared.open(manager.latestAvailable?.releasePageURL ?? UpdateParser.releasesPageURL) }
                Spacer()
                Button("关闭") { onClose() }
                Button("重新检查") { manager.check(silent: false) }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}

@MainActor
final class UpdateWindowController {
    static let shared = UpdateWindowController()
    private var window: NSWindow?

    func show(manager: UpdateManager) {
        if let w = window {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = UpdateView(manager: manager) { [weak self] in
            self?.window?.close()
        }
        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = [.preferredContentSize]
        let w = NSWindow(contentViewController: hosting)
        w.styleMask = [.titled, .closable]
        w.title = "软件更新"
        w.isReleasedWhenClosed = false
        w.setContentSize(hosting.view.fittingSize)
        w.center()
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.window = nil }
        }
        window = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    static func render(to url: URL) {
        let manager = UpdateManager()
        manager.phase = .available(UpdateInfo(
            version: "1.3.0-r0n9",
            tagName: "v1.3.0-r0n9",
            title: "KuUu companion 1.3.0-r0n9",
            notes: "- 支持自动与手动检查更新\n- 支持下载校验与原子替换重启\n- 固定签名下覆盖升级保留辅助功能授权",
            releasePageURL: UpdateParser.releasesPageURL,
            downloadURL: URL(string: "https://example.com/app.zip"),
            assetName: "KuUu-companion-1.3.0-r0n9.zip",
            sha256URL: URL(string: "https://example.com/app.zip.sha256"),
            isPrerelease: false,
            publishedAt: nil
        ))
        let view = NSHostingView(rootView: UpdateView(manager: manager) {}
            .environment(\.colorScheme, .light)
            .background(Color(nsColor: .windowBackgroundColor)))
        view.appearance = NSAppearance(named: .aqua)
        view.frame = NSRect(origin: .zero, size: view.fittingSize)
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
    }
}
