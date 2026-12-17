import Foundation

/// 合并覆盖窗口与 UU 被控设备表格，保留切屏期间的断开防抖。
struct UUConnectionState {
    enum Event: Equatable { case connected, controllerChanged, disconnected }
    private(set) var connected = false
    private var lastSeen = Date.distantPast
    private var controller: String?
    private let debounce: TimeInterval = 1.5

    mutating func switchSource() {
        controller = nil
    }

    mutating func update(overlay: Bool, controllers: [String]?, now: Date) -> Event? {
        let name = controllers?.first
        if overlay || name != nil {
            lastSeen = now
            if !connected {
                connected = true
                controller = name
                return .connected
            }
            if let name, name != controller {
                controller = name
                return .controllerChanged
            }
        } else if connected, now.timeIntervalSince(lastSeen) > debounce {
            connected = false
            controller = nil
            return .disconnected
        }
        return nil
    }
}

enum RemoteSource: Equatable {
    case uu, kuku
}

/// 追踪 UU 与 KuKu 两路会话：各自独立 1.5 秒断开防抖，后连入的一方优先；后连方断开后若另一方仍在线则自动切回。
struct ActiveSourceTracker {
    private(set) var active: RemoteSource?
    private var uuLastSeen: Date?
    private var kukuLastSeen: Date?
    private let debounce: TimeInterval = 1.5

    mutating func update(uuPresent: Bool, kukuPresent: Bool, now: Date) -> RemoteSource? {
        let wasUUOnline = isOnline(lastSeen: uuLastSeen, now: now)
        let wasKuKuOnline = isOnline(lastSeen: kukuLastSeen, now: now)

        if uuPresent { uuLastSeen = now }
        if kukuPresent { kukuLastSeen = now }

        let uuOnline = isOnline(lastSeen: uuLastSeen, now: now)
        let kukuOnline = isOnline(lastSeen: kukuLastSeen, now: now)

        if !uuOnline { uuLastSeen = nil }
        if !kukuOnline { kukuLastSeen = nil }

        let uuNewlyConnected = !wasUUOnline && uuOnline
        let kukuNewlyConnected = !wasKuKuOnline && kukuOnline

        if uuNewlyConnected && kukuNewlyConnected {
            active = .kuku
        } else if uuNewlyConnected {
            active = .uu
        } else if kukuNewlyConnected {
            active = .kuku
        } else if active == .uu && !uuOnline {
            active = kukuOnline ? .kuku : nil
        } else if active == .kuku && !kukuOnline {
            active = uuOnline ? .uu : nil
        } else if active == nil {
            if kukuOnline { active = .kuku }
            else if uuOnline { active = .uu }
        }
        return active
    }

    private func isOnline(lastSeen: Date?, now: Date) -> Bool {
        guard let lastSeen else { return false }
        return now.timeIntervalSince(lastSeen) <= debounce
    }
}
