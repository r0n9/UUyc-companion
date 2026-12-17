// 合并覆盖窗口、UU 被控设备表格与 KuKu 审计日志；两路同时连入时后连者优先，断开后切回仍在的另一方。
import CoreGraphics
import Foundation

final class UUMonitor {
    var onConnect: (() -> Void)?
    var onDisconnect: (() -> Void)?
    private(set) var connected = false
    var activeSourceIsKuKu: Bool? { sourceTracker.active.map { $0 == .kuku } }

    private var timer: Timer?
    private var session = UUConnectionState()
    private var sourceTracker = ActiveSourceTracker()
    private let readerQueue = DispatchQueue(label: "uudisplay.controller-reader", qos: .utility)
    private var readInFlight = false
    private var uuControllers: [String]?
    private var kukuController: String?
    private var controllersReadAt = Date.distantPast
    private var pendingSourceSwitch = false

    private let trusted: () -> Bool
    private let readControllers: () -> [String]?
    private let hasOverlay: () -> Bool
    private let hasKuKuOverlay: () -> Bool
    private let readKuKuController: () -> String?

    init(trusted: @escaping () -> Bool = { UUReader.isTrusted },
         readControllers: @escaping () -> [String]? = { UUReader.readControllers() },
         hasOverlay: @escaping () -> Bool = { UUMonitor.uuOverlayPresent() },
         hasKuKuOverlay: @escaping () -> Bool = { KuKuReader.overlayPresent() },
         readKuKuController: @escaping () -> String? = { KuKuReader.readActiveController() }) {
        self.trusted = trusted
        self.readControllers = readControllers
        self.hasOverlay = hasOverlay
        self.hasKuKuOverlay = hasKuKuOverlay
        self.readKuKuController = readKuKuController
    }

    static func uuOverlayPresent() -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { ($0[kCGWindowOwnerName as String] as? String) == "UURemoteServer" }
    }

    static func overlayPresent() -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains {
            ($0[kCGWindowOwnerName as String] as? String) == "UURemoteServer" || KuKuReader.isOverlayWindow($0)
        }
    }

    func start() {
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        tick()
    }

    private func tick() {
        let isTrusted = trusted()
        let uuOverlay = hasOverlay()
        let kukuOverlay = hasKuKuOverlay()
        // 每次 tick 仍检测覆盖窗口；AX 卡顿不能阻塞原来的检测路径。
        let fresh = Date().timeIntervalSince(controllersReadAt) <= 1
        apply(uuOverlay: uuOverlay, kukuOverlay: kukuOverlay,
              uuControllers: fresh ? uuControllers : nil,
              kukuController: fresh ? kukuController : nil,
              fromReader: false)
        // AX 调用可能阻塞；后台串行读取且不堆积任务。KuKu 不需要辅助功能权限也要检测。
        guard !readInFlight else { return }
        readInFlight = true
        let started = Date()
        let readUU = readControllers
        let readKuKu = readKuKuController
        readerQueue.async { [weak self] in
            let kuku = readKuKu()
            let uu = isTrusted ? readUU() : nil
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.readInFlight = false
                // 不使用延迟过久的界面快照确认连接。
                let timely = Date().timeIntervalSince(started) <= 2
                self.uuControllers = timely ? uu : nil
                self.kukuController = timely ? kuku : nil
                self.controllersReadAt = Date()
                self.apply(uuOverlay: self.hasOverlay(), kukuOverlay: self.hasKuKuOverlay(),
                           uuControllers: self.uuControllers, kukuController: self.kukuController,
                           fromReader: true)
            }
        }
    }

    private func apply(uuOverlay: Bool, kukuOverlay: Bool, uuControllers: [String]?, kukuController: String?, fromReader: Bool) {
        let now = Date()
        // 仅实时覆盖层检测或本轮刚返回的读取结果可刷新在线时间，避免上一轮缓存延长断开防抖。
        let uuPresent = uuOverlay || (fromReader && uuControllers?.isEmpty == false)
        let kukuPresent = kukuOverlay || (fromReader && kukuController != nil)
        let prevSource = sourceTracker.active
        let newSource = sourceTracker.update(uuPresent: uuPresent, kukuPresent: kukuPresent, now: now)
        let sourceSwitched = prevSource != nil && newSource != nil && prevSource != newSource
        if sourceSwitched {
            session.switchSource()
            pendingSourceSwitch = true
        }
        let overlayActive = (newSource == .uu && uuOverlay) || (newSource == .kuku && kukuOverlay)
        let activeControllers: [String]?
        switch newSource {
        case .uu: activeControllers = uuControllers
        case .kuku: activeControllers = kukuController.map { [$0] }
        case nil: activeControllers = nil
        }

        switch session.update(overlay: overlayActive, controllers: activeControllers, now: now) {
        case .connected:
            connected = true
            pendingSourceSwitch = false
            Log.info("检测到远程连入（覆盖窗口或控制端记录）")
            onConnect?()
        case .controllerChanged:
            pendingSourceSwitch = false
            Log.info("检测到远程控制端变化")
            onConnect?()
        case .disconnected:
            connected = false
            pendingSourceSwitch = false
            Log.info("检测到远程断开")
            onDisconnect?()
        case nil:
            if pendingSourceSwitch && fromReader {
                pendingSourceSwitch = false
                Log.info("检测到远程会话切换")
                onConnect?()
            }
        }
    }
}
