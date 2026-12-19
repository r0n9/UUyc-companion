// 设置窗口（上中下结构）
// 上：工作原理图「控制端 ⇢ 被控 Mac ⇢ 兜底」，点各自按钮向下展开对应面板（同一时间只展开一个）
// 中：立即恢复所有屏幕 / 权限设置 / 功能导览
// 下：关于本应用 / 完全退出（右对齐）
import AppKit
import ServiceManagement
import SwiftUI
import SystemSettingsKit

enum SettingsPane: String, CaseIterable, Identifiable {
    case controller, controlled, fallback
    var id: String { rawValue }
}

final class SettingsModel: ObservableObject {
    // 注意：SwiftUI 的 @State 在仅有 Command Line Tools 时无法编译（宏插件缺失），界面状态统一放在 ObservableObject 里
    @Published var expanded: SettingsPane?
    @Published var autoVirtual: Bool
    @Published var disablePhysical: Bool
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var loginError: String?
    @Published var watchdogEnabled: Bool
    @Published var watchdogRunning = Watchdog.isRunning
    @Published var physicalOff = PhysicalDisplays.pending != nil
    @Published var savedHint = false
    @Published var quickStartShown = false
    @Published var audioRecovery = AudioRecoveryStatus()
    @Published var audioCapture = AudioCaptureStatus()

    let devices = WizardModel()
    var onConfigChanged: (() -> Void)?
    var onLayoutChanged: (() -> Void)?
    var setDisablePhysical: ((Bool) -> Void)?
    var setPaused: ((Bool) -> Void)?
    var restorePhysical: (() -> Void)?
    var openPermissions: (() -> Void)?
    var openTour: (() -> Void)?
    var checkForUpdates: (() -> Void)?
    var availableUpdateVersion: (() -> String?)?
    @Published var updateVersion: String?
    var beginAudioRecovery: (() -> Void)?
    var audioRecoveryStatus: (() -> AudioRecoveryStatus)?
    var audioCaptureStatus: (() -> AudioCaptureStatus)?
    var refreshAudioCapture: (() -> Void)?
    private var timer: Timer?
    private let store = ConfigStore.shared

    init() {
        autoVirtual = !store.config.paused
        disablePhysical = store.config.shouldDisablePhysical
        watchdogEnabled = store.config.shouldRunWatchdog
        devices.onSaved = { [weak self] in self?.devicesSaved() }
    }

    var fallbackAvailable: Bool { autoVirtual && disablePhysical }

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func stop() { timer?.invalidate() }

    func refresh() {
        if let audioRecoveryStatus { audioRecovery = audioRecoveryStatus() }
        if let audioCaptureStatus { audioCapture = audioCaptureStatus() }
        let running = Watchdog.isRunning
        if running != watchdogRunning { watchdogRunning = running }
        let off = PhysicalDisplays.pending != nil
        if off != physicalOff { physicalOff = off }
        let login = SMAppService.mainApp.status == .enabled
        if login != launchAtLogin { launchAtLogin = login }
        let latest = availableUpdateVersion?()
        if latest != updateVersion { updateVersion = latest }
    }

    /// 点同一个按钮再次收起；兜底面板只在开启软关闭后可展开
    func toggle(_ pane: SettingsPane) {
        if pane == .fallback && !fallbackAvailable { return }
        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
            expanded = expanded == pane ? nil : pane
        }
        onLayoutChanged?()
    }

    /// 设备列表自动保存后：按新配置重新应用，并短暂显示「已自动保存」
    func devicesSaved() {
        onConfigChanged?()
        savedHint = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.savedHint = false }
    }

    func toggleLaunchAtLogin(_ on: Bool) {
        loginError = nil
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            loginError = "开机启动没有设置成功：\(error.localizedDescription)。请先把本应用放进「应用程序」文件夹，再试一次。"
            Log.info("⚠️ 开机启动设置失败：\(error.localizedDescription)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func toggleAutoVirtual(_ on: Bool) {
        autoVirtual = on
        setPaused?(!on)
        Log.info("设置：自动启动虚拟屏 → \(on ? "开" : "关")")
        if !fallbackAvailable && expanded == .fallback {
            withAnimation { expanded = nil }
            onLayoutChanged?()
        }
    }

    func toggleDisablePhysical(_ on: Bool) {
        disablePhysical = on
        setDisablePhysical?(on)
        Log.info("设置：自动软关闭物理屏 → \(on ? "开" : "关")")
        if !on && expanded == .fallback {
            withAnimation { expanded = nil }
            onLayoutChanged?()
        }
    }

    /// 只有在这里开启，看门狗才会安装为 LaunchAgent 并加载；关闭即卸载
    func toggleWatchdog(_ on: Bool) {
        watchdogEnabled = on
        store.config.watchdogEnabled = on
        Log.info("设置：看门狗 → \(on ? "开" : "关")")
        if on { WatchdogAgent.ensureInstalled() } else { WatchdogAgent.uninstall() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.refresh() }
    }

    func showAbout() { AboutPage.show() }

    /// 完全退出：停掉本次登录中的看门狗（不卸载，下次打开 App 或重新登录时恢复），再退出主程序
    func quitCompletely() {
        Log.info("完全退出：停止看门狗并退出主程序")
        WatchdogAgent.stopForSession()
        NSApp.terminate(nil)
    }
}

// MARK: - 快捷键示意图（⌃ ⌥ ⌘ 9 四个键）

private struct HotkeyCap: View {
    let symbol: String
    var name: String? = nil

    var body: some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(Color.accentColor)
            .shadow(color: .black.opacity(0.18), radius: 1, y: 2)
            .overlay(
                VStack(spacing: 2) {
                    Text(symbol).font(.system(size: name == nil ? 28 : 24, weight: .semibold))
                    if let name { Text(name).font(.system(size: 11, weight: .medium)) }
                }
                .foregroundStyle(.white)
            )
            .frame(width: name == nil ? 64 : 78, height: 64)
    }
}

struct HotkeyKeysView: View {
    var body: some View {
        HStack(spacing: 10) {
            HotkeyCap(symbol: "⌃", name: "control")
            plus
            HotkeyCap(symbol: "⌥", name: "option")
            plus
            HotkeyCap(symbol: "⌘", name: "command")
            plus
            HotkeyCap(symbol: "9")
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.06)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("快捷键：同时按下 control、option、command 和 9")
    }

    private var plus: some View {
        Image(systemName: "plus").font(.system(size: 16, weight: .bold)).foregroundStyle(.secondary)
    }
}

// MARK: - 面板

private struct Card<Content: View>: View {
    let icon: String
    let title: String
    let tag: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.title3).foregroundStyle(.tint).frame(width: 24)
                Text(title).font(.headline)
                Text(tag).font(.caption).foregroundStyle(.secondary)
            }
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
    }
}

// MARK: - 工作原理图

/// 虚线箭头，中间带说明文字；纵向对齐到图标中线
private struct DashedConnector: View {
    let label: String

    var body: some View {
        VStack(spacing: 6) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            GeometryReader { geo in
                let w = geo.size.width
                ZStack {
                    Path { p in
                        p.move(to: CGPoint(x: 0, y: 5))
                        p.addLine(to: CGPoint(x: w - 8, y: 5))
                    }
                    .stroke(Color.secondary, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [6, 6]))
                    Path { p in
                        p.move(to: CGPoint(x: w - 10, y: 0))
                        p.addLine(to: CGPoint(x: w, y: 5))
                        p.addLine(to: CGPoint(x: w - 10, y: 10))
                    }
                    .stroke(Color.secondary, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
            }
            .frame(height: 10)
        }
        .padding(.top, 44)  // 文字 + 线大约落在 128 图标的垂直中部
        .frame(minWidth: 70, maxWidth: .infinity)
    }
}

/// 控制端图标：平板 + 手机 组合
private struct ControllerIcon: View {
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Image(systemName: "ipad.landscape")
                .resizable().aspectRatio(contentMode: .fit)
                .frame(width: 112)
                .offset(x: -8, y: -14)
            Image(systemName: "iphone")
                .resizable().aspectRatio(contentMode: .fit)
                .frame(height: 64)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .windowBackgroundColor)))
        }
        .frame(width: 128, height: 128)
    }
}

private struct FlowNode<Icon: View>: View {
    let caption: String
    let buttonTitle: String
    var enabled = true
    var selected = false
    var hint: String? = nil
    let action: () -> Void
    @ViewBuilder var icon: () -> Icon

    var body: some View {
        VStack(spacing: 10) {
            icon()
                .font(.system(size: 96, weight: .light))
                .foregroundStyle(enabled ? Color.accentColor : Color.secondary.opacity(0.45))
                .frame(width: 128, height: 128)
            Text(caption).font(.subheadline.weight(.medium)).foregroundStyle(enabled ? .primary : .secondary)
            Group {
                if selected {
                    Button(action: action) { Label(buttonTitle, systemImage: "chevron.up") }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button(action: action) { Label(buttonTitle, systemImage: "chevron.down") }
                        .buttonStyle(.bordered)
                }
            }
            .controlSize(.large)
            .disabled(!enabled)
            .help(hint ?? "")
        }
        .frame(width: 180)
    }
}

// MARK: - 展开面板

/// 被控制端：开机启动 / 自动启动虚拟屏 / 自动软关闭物理屏
struct ControlledPanel: View {
    @ObservedObject var model: SettingsModel

    private func row(_ title: String, _ detail: String, isOn: Binding<Bool>, enabled: Bool = true) -> some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).foregroundStyle(enabled ? .primary : .secondary)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Toggle("", isOn: isOn).toggleStyle(.switch).labelsHidden().disabled(!enabled)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("被控端设置").font(.title3.bold())
            row("开机启动",
                "待机时内存占用约60MB。",
                isOn: Binding(get: { model.launchAtLogin }, set: { model.toggleLaunchAtLogin($0) }))
            if let err = model.loginError {
                Text(err).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            row("自动准备虚拟屏",
                "远程开始时自动准备名为\"KuUu companion\"的虚拟屏，供平板或手机使用，须手工选择此屏幕，则可实现远程时上下无黑边且文字清晰；\n远程结束时会自动关闭。",
                isOn: Binding(get: { model.autoVirtual }, set: { model.toggleAutoVirtual($0) }))
            Divider()
            row("远程时关闭除虚拟屏之外的所有屏幕",
                "若不想手工选择虚拟屏，或者想确保远程时所有内容只显示在虚拟屏中，请打开此功能；远程结束时自动恢复。\n若担心恢复失败，可以在「恢复兜底」里打开守护助手。",
                isOn: Binding(get: { model.disablePhysical }, set: { model.toggleDisablePhysical($0) }),
                enabled: model.autoVirtual)
            if !model.autoVirtual {
                Text("要先打开「自动准备虚拟屏」。").font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text("远程没有声音？").font(.headline)
                AudioCaptureStatusView(status: model.audioCapture, onRefresh: {
                    model.refreshAudioCapture?()
                    model.refresh()
                })
                AudioRecoveryStepsView(introduction: "先点「查看恢复步骤…」阅读指引，准备好后再开始 15 秒计时。")
                HStack(spacing: 12) {
                    Button("查看恢复步骤…") {
                        model.beginAudioRecovery?()
                        model.refresh()
                    }
                    if model.audioRecovery.remainingSeconds > 0 {
                        Text("剩余 \(model.audioRecovery.remainingSeconds) 秒")
                            .font(.callout).foregroundStyle(.secondary)
                    } else if !model.audioRecovery.available {
                        Text("窗口可随时查看，虚拟屏就绪且物理屏关闭后可开始恢复。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let instruction = model.audioRecovery.instruction {
                    Text(instruction).font(.callout).foregroundStyle(.blue)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let error = model.audioRecovery.error {
                    Text(error).font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 兜底选项：快捷键 + 看门狗
struct FallbackPanel: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("恢复兜底").font(.title3.bold())
                Text("远程结束时，虚拟屏之外的屏幕会自动恢复。万一失败，请用下面的方法兜底找回。").foregroundStyle(.secondary)
            }

            Card(icon: "keyboard", title: "快捷键人肉兜底", tag: "随时可用") {
                Text("有人在本机前时、同时按下 **⌃ control + ⌥ option + ⌘ command + 9**，所有屏幕会立刻恢复，远程不受影响。")
                    .fixedSize(horizontal: false, vertical: true)
                HotkeyKeysView()
                Text("若没人在本机前，再次远程本机，点设置窗口的「立即恢复所有屏幕」，效果一样。")
                    .font(.callout).foregroundStyle(.secondary)
            }

            Card(icon: "shield.lefthalf.filled", title: "守护助手", tag: "可选") {
                Text("打开后，守护助手会在后台每 5 秒检查所有屏幕。遇到下面任一情况，它会自动把屏幕点亮：")
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("• 本程序 崩溃或意外退出")
                    Text("• 本程序 卡住超过 10 秒没响应")
                    Text("• 远程已经断开，但屏幕却没亮")
                }
                .font(.callout)
                Text("守护助手若自身意外退出，会在 5 秒内恢复。")
                    .font(.callout).foregroundStyle(.secondary)

                Divider()
                Text("需要你允许的事").font(.subheadline.bold())
                Text("守护助手打开后，macOS 会提示「UUDisplayWatchdog已添加后台项目」，占用内存3MB。守护助手无需其他权限；关掉此处开关就会被彻底移除。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 12) {
                    Toggle(isOn: Binding(get: { model.watchdogEnabled }, set: { model.toggleWatchdog($0) })) {
                        Text("打开守护助手")
                    }
                    .toggleStyle(.switch)
                    if model.watchdogEnabled {
                        Label(model.watchdogRunning ? "正在值守" : "没有运行",
                              systemImage: model.watchdogRunning ? "checkmark.circle.fill" : "exclamationmark.circle")
                            .foregroundStyle(model.watchdogRunning ? .green : .orange)
                        if !model.watchdogRunning {
                            Button("去系统设置里允许") { SystemSettings.open(.loginItems) }
                        }
                    }
                }
            }

            if !model.watchdogEnabled {
                Label("若本程序意外退出，远程结束时被关闭的屏幕不会自动恢复。",
                      systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 快速上手

private struct QuickStartView: View {
    private let steps = [
        "将控制端设备接入 UU远程 或 KuKu远程，并在「控制端设置」中点「导入 UU 设备」或「导入 KuKu 设备」（同名设备共用同一份自定义分辨率）。",
        "咨询AI您设备的物理分辨率，并将分辨率填入列表中。不要除以2，填查到的分辨率就好。",
        "启用“自动准备虚拟屏”功能，远程时会多一个名为\"KuUu companion\"的虚拟屏幕（多数情况会自动切换，或手动选择它即可实现无黑边的高清的画面）。",
        "若不想手工切，或多显示器下，遇上窗口跑不见，Dock栏到处跑的情况，请打开“远程时关闭除虚拟屏之外的所有屏幕”功能。",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("快速上手").font(.headline)
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(i + 1).").monospacedDigit().foregroundStyle(.secondary)
                    Text(step).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(18)
        .frame(width: 420)
    }
}

// MARK: - 整体

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    /// 离屏渲染时展开内容不放进 ScrollView（便于检查完整排版）
    var forRender = false

    @ViewBuilder private var expandedContent: some View {
        switch model.expanded {
        case .controller:
            WizardView(model: model.devices, openPermissions: model.openPermissions, embedded: true,
                       savedHint: model.savedHint)
                .frame(minHeight: 460, idealHeight: 500)
        case .controlled:
            ControlledPanel(model: model)
        case .fallback:
            FallbackPanel(model: model)
        case .none:
            EmptyView()
        }
    }

    private var scrollableBody: some View {
        VStack(spacing: 0) {
            // 上：工作原理图
            HStack(alignment: .top, spacing: 0) {
                FlowNode(caption: "用于远程的设备", buttonTitle: "控制端设置",
                         selected: model.expanded == .controller, action: { model.toggle(.controller) }) {
                    ControllerIcon()
                }
                DashedConnector(label: "使用 UU / KuKu 操控")
                FlowNode(caption: "本机", buttonTitle: "设置被控端",
                         selected: model.expanded == .controlled, action: { model.toggle(.controlled) }) {
                    Image(systemName: "desktopcomputer")
                }
                DashedConnector(label: "只保留虚拟屏时")
                FlowNode(caption: "万一物理屏没恢复", buttonTitle: "恢复兜底",
                         enabled: model.fallbackAvailable, selected: model.expanded == .fallback,
                         hint: model.fallbackAvailable ? nil : "先在「设置被控端」里打开「远程时关闭除虚拟屏之外的所有屏幕」",
                         action: { model.toggle(.fallback) }) {
                    Image(systemName: "lifepreserver")
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 28)
            .padding(.bottom, 20)

            if model.expanded != nil {
                expandedContent
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04)))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
                    .padding(.horizontal, 24)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var footerBar: some View {
        VStack(spacing: 0) {
            Divider()

            // 中：常用操作
            HStack(spacing: 14) {
                Button { model.restorePhysical?() } label: {
                    Label("立即恢复所有屏幕", systemImage: "display.2")
                }
                .disabled(!model.physicalOff)
                .help(model.physicalOff ? "也可以按 ⌃ control + ⌥ option + ⌘ command + 9" : "现在没有熄灭的屏幕")
                Button { model.openPermissions?() } label: { Label("权限设置", systemImage: "hand.raised") }
                Button { model.openTour?() } label: { Label("功能介绍", systemImage: "sparkles") }
                Button { model.quickStartShown.toggle() } label: { Label("快速上手", systemImage: "list.number") }
                    .popover(isPresented: $model.quickStartShown, arrowEdge: .bottom) { QuickStartView() }
            }
            .controlSize(.large)
            .padding(.vertical, 16)

            Divider()

            // 下：关于 / 完全退出
            HStack(spacing: 10) {
                Button(model.updateVersion.map { "发现新版本 \($0)…" } ?? "检查更新…") { model.checkForUpdates?() }
                Spacer()
                Button("关于 KuUu 远程伴侣") { model.showAbout() }
                Button("完全退出", role: .destructive) { model.quitCompletely() }
                    .help("关闭 KuUu 远程伴侣，守护助手也会一起停下（下次打开时恢复）")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    var body: some View {
        if forRender {
            VStack(spacing: 0) {
                scrollableBody
                footerBar
            }
            .frame(width: 900)
            .clipped()
        } else {
            VStack(spacing: 0) {
                ScrollView(.vertical) {
                    scrollableBody
                }
                footerBar
            }
            .frame(minWidth: 720, idealWidth: 900, maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

final class SettingsWindowController {
    private static let minContentSize = NSSize(width: 720, height: 340)
    private static let idealContentWidth: CGFloat = 900
    private static let screenMargin: CGFloat = 24

    private var window: NSWindow?
    private var model: SettingsModel?
    private var screenObserver: NSObjectProtocol?
    /// 自测用：当前设置窗口的模型与窗口
    var currentModel: SettingsModel? { model }
    var currentWindow: NSWindow? { window }
    var openPermissions: (() -> Void)?
    var openTour: (() -> Void)?
    var checkForUpdates: (() -> Void)?
    var availableUpdateVersion: (() -> String?)?
    var onConfigChanged: (() -> Void)?
    var onLayoutChanged: (() -> Void)?
    var setDisablePhysical: ((Bool) -> Void)?
    var setPaused: ((Bool) -> Void)?
    var restorePhysical: (() -> Void)?
    var beginAudioRecovery: (() -> Void)?
    var audioRecoveryStatus: (() -> AudioRecoveryStatus)?
    var audioCaptureStatus: (() -> AudioCaptureStatus)?
    var refreshAudioCapture: (() -> Void)?

    /// - Parameter pane: 打开时展开的面板，nil 表示全部收起
    func show(pane: SettingsPane? = nil) {
        if let window, let model {
            if let pane, model.expanded != pane { model.toggle(pane) }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let model = SettingsModel()
        model.expanded = (pane == .fallback && !model.fallbackAvailable) ? nil : pane
        model.onConfigChanged = onConfigChanged
        model.setDisablePhysical = setDisablePhysical
        model.setPaused = setPaused
        model.restorePhysical = restorePhysical
        model.beginAudioRecovery = beginAudioRecovery
        model.audioRecoveryStatus = audioRecoveryStatus
        model.audioCaptureStatus = audioCaptureStatus
        model.refreshAudioCapture = refreshAudioCapture
        model.openPermissions = openPermissions
        model.openTour = openTour
        model.checkForUpdates = checkForUpdates
        model.availableUpdateVersion = availableUpdateVersion
        model.onLayoutChanged = { [weak self] in
            DispatchQueue.main.async { self?.fitWindow(animated: true, centerIfNew: false) }
        }
        model.start()
        self.model = model
        // 禁用 preferredContentSize 自动撑满：改由 controller 按屏幕 visibleFrame 夹紧窗口尺寸，
        // 中间内容区可滚动、底部操作栏固定可见，且允许用户自由拖拽缩放。
        let hosting = NSHostingController(rootView: SettingsView(model: model))
        hosting.sizingOptions = []
        let w = NSWindow(contentViewController: hosting)
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        w.title = "设置"
        w.isReleasedWhenClosed = false
        w.contentMinSize = Self.minContentSize
        window = w
        fitWindow(animated: false, centerIfNew: true)
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.clampWindowToVisibleScreen()
        }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
            if let obs = self?.screenObserver {
                NotificationCenter.default.removeObserver(obs)
                self?.screenObserver = nil
            }
            self?.model?.stop()
            self?.model = nil
            self?.window = nil
        }
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 测量完整（非滚动）内容的自然尺寸，用于大屏自动展开与小屏上限夹紧
    private func measureNaturalContentSize(for model: SettingsModel) -> NSSize {
        let measureView = NSHostingView(rootView: SettingsView(model: model, forRender: true))
        measureView.frame = NSRect(origin: .zero, size: NSSize(width: Self.idealContentWidth, height: 100))
        measureView.layoutSubtreeIfNeeded()
        let size = measureView.fittingSize
        return NSSize(
            width: max(Self.minContentSize.width, size.width),
            height: max(Self.minContentSize.height, size.height)
        )
    }

    private func availableFrame(for window: NSWindow) -> NSRect {
        let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let inset = min(Self.screenMargin, visible.width * 0.05, visible.height * 0.05)
        return visible.insetBy(dx: inset, dy: inset)
    }

    private func fitWindow(animated: Bool, centerIfNew: Bool) {
        guard let window, let model else { return }
        let available = availableFrame(for: window)
        let chromeHeight = window.frame.height - window.contentLayoutRect.height
        let maxContentWidth = max(Self.minContentSize.width, available.width)
        let maxContentHeight = max(Self.minContentSize.height, available.height - chromeHeight)

        let natural = measureNaturalContentSize(for: model)
        let currentWidth = window.contentLayoutRect.width
        let targetWidth = centerIfNew
            ? min(natural.width, maxContentWidth)
            : min(max(currentWidth, Self.minContentSize.width), maxContentWidth)
        let targetHeight = min(natural.height, maxContentHeight)
        let newContentSize = NSSize(width: targetWidth, height: targetHeight)
        var targetFrame = window.frameRect(forContentRect: NSRect(origin: .zero, size: newContentSize))

        if centerIfNew {
            targetFrame.origin = NSPoint(
                x: available.midX - targetFrame.width / 2,
                y: available.midY - targetFrame.height / 2
            )
        } else {
            // 保持顶部边缘尽量不动，同时确保整个窗口落在屏幕可见区域内
            targetFrame.origin = NSPoint(
                x: window.frame.origin.x,
                y: window.frame.maxY - targetFrame.height
            )
        }
        targetFrame = clamp(frame: targetFrame, inside: available)
        window.setFrame(targetFrame, display: true, animate: animated)
    }

    private func clampWindowToVisibleScreen() {
        guard let window else { return }
        let available = availableFrame(for: window)
        var frame = window.frame
        frame.size.width = min(frame.width, available.width)
        frame.size.height = min(frame.height, available.height)
        frame = clamp(frame: frame, inside: available)
        window.setFrame(frame, display: true, animate: false)
    }

    private func clamp(frame: NSRect, inside bounds: NSRect) -> NSRect {
        var result = frame
        if result.width <= bounds.width {
            result.origin.x = min(max(result.origin.x, bounds.minX), bounds.maxX - result.width)
        } else {
            result.origin.x = bounds.minX
        }
        if result.height <= bounds.height {
            result.origin.y = min(max(result.origin.y, bounds.minY), bounds.maxY - result.height)
        } else {
            result.origin.y = bounds.maxY - result.height
        }
        return result
    }

    /// 调试：渲染各状态为 PNG（--render-settings <目录>）
    static func render(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cases: [(String, SettingsPane?, Bool, Bool)] = [
            ("collapsed-physical-off", nil, false, false),
            ("collapsed-physical-on", nil, true, false),
            ("controller", .controller, false, false),
            ("controlled", .controlled, true, false),
            ("controlled-audio-disconnect", .controlled, true, false),
            ("controlled-audio-reconnect", .controlled, true, false),
            ("fallback", .fallback, true, true),
        ]
        for (name, pane, physical, watchdog) in cases {
            let model = SettingsModel()
            model.autoVirtual = true
            model.disablePhysical = physical
            model.watchdogEnabled = watchdog
            model.watchdogRunning = false
            model.expanded = pane
            model.audioRecovery.available = physical
            if name == "controlled-audio-disconnect" {
                model.audioRecovery = AudioRecoveryStatus(remainingSeconds: 15)
            } else if name == "controlled-audio-reconnect" {
                model.audioRecovery = AudioRecoveryStatus(remainingSeconds: 10, waitingForReconnect: true)
            }
            let view = NSHostingView(rootView: SettingsView(model: model, forRender: true)
                .environment(\.colorScheme, .light)
                .background(Color(nsColor: .windowBackgroundColor)))
            view.appearance = NSAppearance(named: .aqua)
            view.frame = NSRect(origin: .zero, size: view.fittingSize)
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("settings-\(name).png"))
            }
        }
    }
}
