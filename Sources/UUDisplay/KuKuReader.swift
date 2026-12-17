// 读取 KuKu Remote 状态与审计日志：覆盖层检测、已连入过的设备列表、当前控制端设备名
import CoreGraphics
import Foundation

struct KuKuDevice: Hashable {
    let name: String
    let rawName: String
    let platform: String

    var isComputerGroup: Bool {
        switch platform.lowercased() {
        case "macos", "windows", "win", "linux": return true
        default: return false
        }
    }
}

enum KuKuReader {
    static let ownerName = "KuKu Remote"
    static let overlayLayers: Set<Int> = [5, 1001]

    static var defaultAuditLogURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.kukuvm.remote/security_audit.jsonl")
    }

    /// KuKu 被控时会在屏幕显示 L=5 悬浮控制栏与 L=1001 全屏覆盖层，断开后 1 秒内消失（无需辅助功能权限）
    static func overlayPresent() -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { isOverlayWindow($0) }
    }

    static func isOverlayWindow(_ window: [String: Any]) -> Bool {
        guard (window[kCGWindowOwnerName as String] as? String) == ownerName,
              let layer = window[kCGWindowLayer as String] as? Int else { return false }
        return overlayLayers.contains(layer)
    }

    /// 从 KuKu 审计日志中提取曾连接/授权过的控制端设备（按出现顺序去重，保留最新平台信息）
    static func readDevices(auditURL: URL = defaultAuditLogURL) -> [KuKuDevice]? {
        guard let data = try? Data(contentsOf: auditURL),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return parseDevices(from: text)
    }

    static func parseDevices(from text: String) -> [KuKuDevice] {
        var devices: [KuKuDevice] = []
        var indexByName: [String: Int] = [:]
        for entry in parseEntries(from: text) {
            let name = DeviceName.normalize(entry.client)
            guard !name.isEmpty else { continue }
            if let i = indexByName[name] {
                let platform = entry.platform.isEmpty ? devices[i].platform : entry.platform
                devices[i] = KuKuDevice(name: name, rawName: entry.client, platform: platform)
            } else {
                indexByName[name] = devices.count
                devices.append(KuKuDevice(name: name, rawName: entry.client, platform: entry.platform))
            }
        }
        return devices
    }

    /// 仅当 KuKu 覆盖层在屏时返回最新一次 session_connected 的控制端名称（未连接返回 nil）
    static func readActiveController(overlay: () -> Bool = overlayPresent,
                                     auditURL: URL = defaultAuditLogURL) -> String? {
        guard overlay(),
              let data = try? Data(contentsOf: auditURL),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return parseLatestConnectedController(from: text)
    }

    static func parseLatestConnectedController(from text: String) -> String? {
        for entry in parseEntries(from: text).reversed() where entry.event == "session_connected" {
            let name = DeviceName.normalize(entry.client)
            if !name.isEmpty { return name }
        }
        return nil
    }

    // MARK: - 审计日志解析

    private struct AuditEntry {
        let event: String
        let client: String
        let platform: String
    }

    private static let detailKeys = ["client=", "platform=", "peer=", "relay=", "fp=", "scopes=", "enrolled="]

    private static func parseEntries(from text: String) -> [AuditEntry] {
        var result: [AuditEntry] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let event = obj["event"] as? String,
                  let detail = obj["detail"] as? String else { continue }
            let fields = parseDetailFields(detail)
            guard let client = fields["client"], !client.isEmpty else { continue }
            result.append(AuditEntry(event: event, client: client, platform: fields["platform"] ?? ""))
        }
        return result
    }

    /// 解析 `client=mbp14 (macOS) platform=macos peer=...`；允许值中包含空格与括号
    private static func parseDetailFields(_ detail: String) -> [String: String] {
        var matches: [(key: String, start: String.Index, valueStart: String.Index)] = []
        for marker in detailKeys {
            var searchStart = detail.startIndex
            while let r = detail.range(of: marker, range: searchStart..<detail.endIndex) {
                let atBoundary = r.lowerBound == detail.startIndex || detail[detail.index(before: r.lowerBound)] == " "
                if atBoundary {
                    let key = String(marker.dropLast())
                    matches.append((key: key, start: r.lowerBound, valueStart: r.upperBound))
                }
                searchStart = r.upperBound
            }
        }
        matches.sort { $0.start < $1.start }
        var out: [String: String] = [:]
        for (idx, m) in matches.enumerated() {
            let end = idx + 1 < matches.count ? matches[idx + 1].start : detail.endIndex
            let val = detail[m.valueStart..<end].trimmingCharacters(in: .whitespaces)
            out[m.key] = val
        }
        return out
    }
}
