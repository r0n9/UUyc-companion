import CoreGraphics
import Foundation

// 独立测试 KuKuReader、设备名归一化、同名设备分辨率合并，以及无 AX 权限时的 UUMonitor KuKu 监测链路。
enum UUReader {
    static var isTrusted: Bool { false }
    static func readControllers() -> [String]? { nil }
}
enum Log { static func info(_ message: String) {} }

@main struct KuKuTests {
    static func main() {
        // 1. 设备名归一化：去掉 KuKu 附加的系统后缀，保留其他括号描述
        precondition(DeviceName.normalize("mbp14 (macOS)") == "mbp14")
        precondition(DeviceName.normalize("WorkPC (Windows)") == "WorkPC")
        precondition(DeviceName.normalize("iPad Air (iPadOS)") == "iPad Air")
        precondition(DeviceName.normalize("iPhone 17 (iOS)") == "iPhone 17")
        precondition(DeviceName.normalize("MatePad (Android)") == "MatePad")
        precondition(DeviceName.normalize("iPad Pro (11 英寸, 第 4 代)") == "iPad Pro (11 英寸, 第 4 代)")
        precondition(DeviceName.same("mbp14", "mbp14 (macOS)"))

        // 2. 审计日志解析：支持多空格与括号、保留最新连接、识别平台与电脑/移动分组
        let sampleAudit = """
        {"ts_ms":1000,"event":"trusted_controller_enrolled","session_id":"s1","detail":"client=iPad Air (iPadOS) platform=ipados fp=ABCD scopes=desktop_view"}
        {"ts_ms":2000,"event":"session_connected","session_id":"krps_1","detail":"client=mbp14 (macOS) platform=macos peer=self-hosted-relay relay=true"}
        {"ts_ms":3000,"event":"session_connected","session_id":"krps_2","detail":"client=mbp14 (macOS) platform=macos peer=192.168.2.10 relay=false"}
        not-a-json-line
        """
        let devices = KuKuReader.parseDevices(from: sampleAudit)
        precondition(devices.count == 2)
        precondition(devices[0].name == "iPad Air" && devices[0].platform == "ipados" && !devices[0].isComputerGroup)
        precondition(devices[1].name == "mbp14" && devices[1].platform == "macos" && devices[1].isComputerGroup)
        precondition(KuKuReader.parseLatestConnectedController(from: sampleAudit) == "mbp14")

        // 3. readActiveController 仅在覆盖层在屏时生效
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("kuku-audit-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try! sampleAudit.write(to: tmp, atomically: true, encoding: .utf8)
        precondition(KuKuReader.readActiveController(overlay: { false }, auditURL: tmp) == nil)
        precondition(KuKuReader.readActiveController(overlay: { true }, auditURL: tmp) == "mbp14")

        // 4. 覆盖层窗口判定
        precondition(KuKuReader.isOverlayWindow([kCGWindowOwnerName as String: "KuKu Remote", kCGWindowLayer as String: 5]))
        precondition(KuKuReader.isOverlayWindow([kCGWindowOwnerName as String: "KuKu Remote", kCGWindowLayer as String: 1001]))
        precondition(!KuKuReader.isOverlayWindow([kCGWindowOwnerName as String: "KuKu Remote", kCGWindowLayer as String: 0]))
        precondition(!KuKuReader.isOverlayWindow([kCGWindowOwnerName as String: "UURemoteServer", kCGWindowLayer as String: 1001]))

        // 5. 同名设备保留 UU 原有自定义分辨率，并兼容查找
        let existingUU = [
            DeviceConfig(name: "mbp14", kind: .phone, width: 3130, height: 1964, hiDPI: true, uuComputer: true, platform: "macos"),
            DeviceConfig(name: "RHINO", kind: .computer, width: 0, height: 0, hiDPI: true, uuComputer: true, platform: "win"),
        ]
        let importedKuKu = devices.map { ImportedDevice(name: $0.name, isComputerGroup: $0.isComputerGroup, platform: $0.platform) }
        let merged = DeviceMerge.merge(importedKuKu, into: existingUU, preferGroupFromImport: false)
        precondition(merged.matched == 1 && merged.added == 1)
        precondition(merged.devices.count == 3)
        precondition(merged.devices[0].name == "mbp14" && merged.devices[0].kind == .phone && merged.devices[0].width == 3130 && merged.devices[0].height == 1964)
        precondition(merged.devices[1].name == "RHINO" && merged.devices[1].kind == .computer)
        precondition(merged.devices[2].name == "iPad Air" && merged.devices[2].kind == .tablet && !merged.devices[2].hasSize)

        let cfgURL = FileManager.default.temporaryDirectory.appendingPathComponent("kuku-cfg-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: cfgURL) }
        let store = ConfigStore(url: cfgURL)
        store.config.devices = merged.devices
        precondition(store.device(named: "mbp14")?.width == 3130)
        precondition(store.device(named: "mbp14 (macOS)")?.width == 3130)

        // 6. 无 AX 权限时 UUMonitor 也能完成 KuKu 连入、relay->直连去重、换设备与断开
        var overlay = false
        var activeName: String? = nil
        var events: [String] = []
        let monitor = UUMonitor(
            trusted: { false },
            readControllers: { nil },
            hasOverlay: { false },
            hasKuKuOverlay: { overlay },
            readKuKuController: { overlay ? activeName : nil }
        )
        monitor.onConnect = { events.append("connect:\(activeName ?? "-")") }
        monitor.onDisconnect = { events.append("disconnect") }
        monitor.start()

        overlay = true
        activeName = "mbp14"
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        precondition(monitor.connected && monitor.activeSourceIsKuKu == true && events == ["connect:mbp14"])

        // 同一设备从 relay 升级为直连不应重复触发
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        precondition(events == ["connect:mbp14"])

        // 切换到另一台 KuKu 设备
        activeName = "iPad Air"
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        precondition(events == ["connect:mbp14", "connect:iPad Air"])

        // 断开后在防抖窗口（1.5s）后触发 disconnect
        overlay = false
        activeName = nil
        RunLoop.main.run(until: Date().addingTimeInterval(2.2))
        precondition(!monitor.connected && events == ["connect:mbp14", "connect:iPad Air", "disconnect"])

        // 7. UU 与 KuKu 并发连接：后连者优先；先连方不断；后连方断开后自动切回先连方
        var uuOn = false
        var uuName: String? = nil
        var kukuOn = false
        var kukuName: String? = nil
        var dualLog: [String] = []
        let dual = UUMonitor(
            trusted: { true },
            readControllers: { uuName.map { [$0] } },
            hasOverlay: { uuOn },
            hasKuKuOverlay: { kukuOn },
            readKuKuController: { kukuOn ? kukuName : nil }
        )
        dual.onConnect = {
            let src = dual.activeSourceIsKuKu == true ? "kuku:\(kukuName ?? "-")" : "uu:\(uuName ?? "-")"
            dualLog.append(src)
        }
        dual.onDisconnect = { dualLog.append("disconnect") }
        dual.start()

        // UU 先连入
        uuOn = true
        uuName = "iPad Pro"
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        precondition(dual.connected && dual.activeSourceIsKuKu == false && dualLog == ["uu:iPad Pro"])

        // KuKu 后连入 -> 抢占为 KuKu
        kukuOn = true
        kukuName = "mbp14"
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        precondition(dual.connected && dual.activeSourceIsKuKu == true && dualLog == ["uu:iPad Pro", "kuku:mbp14"])

        // KuKu 断开超过 1.5s -> 自动切回仍在线的 UU
        kukuOn = false
        kukuName = nil
        RunLoop.main.run(until: Date().addingTimeInterval(2.2))
        precondition(dual.connected && dual.activeSourceIsKuKu == false && dualLog == ["uu:iPad Pro", "kuku:mbp14", "uu:iPad Pro"])

        // UU 也断开 -> 彻底断开
        uuOn = false
        uuName = nil
        RunLoop.main.run(until: Date().addingTimeInterval(2.2))
        precondition(!dual.connected && dual.activeSourceIsKuKu == nil && dualLog.last == "disconnect")

        print("PASS: KuKu name normalization, audit parsing, overlay check, shared custom resolution merge, and monitor lifecycle")
    }
}
