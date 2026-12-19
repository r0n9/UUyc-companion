import CoreGraphics
import Foundation

// 验证实际事务封装的错误传递与取消行为，不访问 WindowServer。
private enum TransactionSimulation {
    static var begin = CGError.success
    static var complete = CGError.success
    static var commits = 0
    static var cancellations = 0
}

func CGBeginDisplayConfiguration(_ configuration: UnsafeMutablePointer<CGDisplayConfigRef?>?) -> CGError {
    TransactionSimulation.begin
}

func CGCompleteDisplayConfiguration(_ configuration: CGDisplayConfigRef?, _ option: CGConfigureOption) -> CGError {
    TransactionSimulation.commits += 1
    return TransactionSimulation.complete
}

@discardableResult
func CGCancelDisplayConfiguration(_ configuration: CGDisplayConfigRef?) -> CGError {
    TransactionSimulation.cancellations += 1
    return .success
}

enum Log { static func info(_ message: String) {} }

@main struct DisplayConfigurationTests {
    static func main() {
        for error in [CGError.cannotComplete, CGError(rawValue: 1014)!] {
            TransactionSimulation.begin = error
            let result = applyDisplayConfig { _ in
                preconditionFailure("Configured after begin failed")
            }
            precondition(result == error)
        }
        precondition(TransactionSimulation.commits == 0 && TransactionSimulation.cancellations == 0)
        TransactionSimulation.begin = .success
        precondition(applyDisplayConfig { _ in .illegalArgument } == .illegalArgument)
        precondition(TransactionSimulation.commits == 0 && TransactionSimulation.cancellations == 1)
        TransactionSimulation.complete = CGError(rawValue: 1014)!
        precondition(applyDisplayConfig { _ in .success } == TransactionSimulation.complete)
        precondition(TransactionSimulation.commits == 1 && TransactionSimulation.cancellations == 2)
        TransactionSimulation.complete = .success
        precondition(applyDisplayConfig { _ in .success } == .success)
        precondition(TransactionSimulation.commits == 2 && TransactionSimulation.cancellations == 2)
        testLegacyConfigMigration()
        print("PASS: display transactions preserve begin/configure/commit errors, cancel only failed transactions, and migrate legacy config files safely")
    }

    private static func testLegacyConfigMigration() {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("kuuu-migration-\(UUID().uuidString)", isDirectory: true)
        let legacy = root.appendingPathComponent("UUDisplay", isDirectory: true)
        let target = root.appendingPathComponent("KuUuDisplay", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        try! fm.createDirectory(at: legacy, withIntermediateDirectories: true)
        try! Data("{\"paused\":true}".utf8).write(to: legacy.appendingPathComponent("config.json"))
        try! Data("[1,2]".utf8).write(to: legacy.appendingPathComponent("display-identities.json"))
        try! Data("123".utf8).write(to: legacy.appendingPathComponent("heartbeat-app"))

        // 首次迁移应复制持久文件，跳过临时心跳文件，并保留旧目录。
        ConfigStore.migrateLegacyDirectoryIfNeeded(from: legacy, to: target)
        precondition(fm.fileExists(atPath: target.appendingPathComponent("config.json").path))
        precondition(fm.fileExists(atPath: target.appendingPathComponent("display-identities.json").path))
        precondition(!fm.fileExists(atPath: target.appendingPathComponent("heartbeat-app").path))
        precondition(fm.fileExists(atPath: legacy.appendingPathComponent("config.json").path))

        // 目标文件已存在时不应被旧数据覆盖。
        try! Data("{\"paused\":false}".utf8).write(to: target.appendingPathComponent("config.json"))
        ConfigStore.migrateLegacyDirectoryIfNeeded(from: legacy, to: target)
        let content = try! String(contentsOf: target.appendingPathComponent("config.json"), encoding: .utf8)
        precondition(content == "{\"paused\":false}")
    }
}
