// 更新管理器：自动/手动检查 GitHub Releases、下载校验、签名对比与原子替换重启
import AppKit
import Foundation

enum UpdatePhase: Equatable {
    case idle
    case checking
    case upToDate(String)
    case available(UpdateInfo)
    case downloading(UpdateInfo, Double)
    case verifying(UpdateInfo)
    case readyToInstall(UpdateInfo, URL, signaturePreserved: Bool)
    case installing(UpdateInfo)
    case failed(String)
}

@MainActor
final class UpdateManager: NSObject, ObservableObject {
    @Published var phase: UpdatePhase = .idle
    @Published var latestAvailable: UpdateInfo?
    @Published var autoCheckEnabled: Bool = ConfigStore.shared.config.shouldAutoCheckUpdates

    /// 由 AppDelegate 注入：判断是否处于远程连接中
    var isSessionActive: () -> Bool = { false }
    /// 状态变化回调（用于刷新菜单栏「检查更新…」/「发现新版本…」文案）
    var onChange: (() -> Void)?
    /// 安装脚本启动后触发主程序优雅退出
    var onRequestQuit: (() -> Void)?

    let currentVersion: String
    private var periodicTimer: Timer?
    private var activeDownloadTask: URLSessionDownloadTask?
    private var activeDownloadContinuation: CheckedContinuation<URL, Error>?
    private var activeDownloadInfo: UpdateInfo?
    private var stagedDir: URL?
    private var stagedAppURL: URL?
    private var downloadSession: URLSession?
    private let feedURL: URL

    private static let updaterLogURL = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Logs/KuUuDisplay-updater.log")

    init(feedURL: URL = UpdateParser.latestReleaseAPI) {
        self.feedURL = feedURL
        let info = Bundle.main.infoDictionary
        self.currentVersion = info?["UUDisplayReleaseVersion"] as? String
            ?? info?["CFBundleShortVersionString"] as? String
            ?? "0.0.0"
        super.init()
    }

    var availableVersion: String? { latestAvailable?.version }

    var currentInstallBlockReason: UpdateCheckPolicy.BlockReason? {
        let bundleURL = Bundle.main.bundleURL
        let isApp = bundleURL.pathExtension == "app"
        let writable = isApp && Self.isDirectoryWritable(bundleURL.deletingLastPathComponent())
            && !bundleURL.path.hasPrefix("/Volumes/")
        return UpdateCheckPolicy.installBlockReason(
            isAppBundle: isApp,
            targetWritable: writable
        )
    }

    /// 仅作轻提示，不阻断安装
    var isRemoteSessionActive: Bool { isSessionActive() }

    func startAutomaticChecks() {
        periodicTimer?.invalidate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            self?.checkAutomaticallyIfDue()
        }
        // 每 6 小时评估一次是否已满 24 小时检查周期，覆盖长期驻留菜单栏场景
        periodicTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkAutomaticallyIfDue() }
        }
    }

    func stopAutomaticChecks() {
        periodicTimer?.invalidate()
        periodicTimer = nil
    }

    func setAutoCheckEnabled(_ enabled: Bool) {
        autoCheckEnabled = enabled
        ConfigStore.shared.config.autoCheckUpdates = enabled
        if enabled { checkAutomaticallyIfDue() }
    }

    func checkManually() {
        UpdateWindowController.shared.show(manager: self)
        check(silent: false)
    }

    func checkAutomaticallyIfDue() {
        let cfg = ConfigStore.shared.config
        let now = Date().timeIntervalSince1970
        guard UpdateCheckPolicy.shouldAutoCheck(
            enabled: cfg.shouldAutoCheckUpdates,
            lastCheck: cfg.lastUpdateCheck,
            now: now
        ) else { return }
        check(silent: true)
    }

    func skipVersion(_ version: String) {
        ConfigStore.shared.config.skippedUpdateVersion = version
        if latestAvailable?.version == version {
            latestAvailable = nil
            onChange?()
        }
        phase = .idle
        Log.info("已跳过更新版本：\(version)")
    }

    func check(silent: Bool) {
        if case .checking = phase { return }
        if case .downloading = phase { return }
        if case .verifying = phase { return }
        if case .installing = phase { return }

        phase = .checking
        onChange?()

        Task {
            do {
                var request = URLRequest(url: feedURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                request.setValue("KuUu-companion/\(currentVersion)", forHTTPHeaderField: "User-Agent")

                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    if http.statusCode == 404 {
                        throw UpdaterError.message("仓库尚未发布正式 Release，请稍后再试。")
                    }
                    if http.statusCode == 403 {
                        throw UpdaterError.message("GitHub API 请求受限（HTTP 403），请稍后再试或手动打开发布页。")
                    }
                    throw UpdaterError.message("检查更新失败（HTTP \(http.statusCode)）。")
                }

                let release = try UpdateParser.parseLatestRelease(from: data)
                let now = Date()
                ConfigStore.shared.config.lastUpdateCheck = now.timeIntervalSince1970

                let skipped = silent ? ConfigStore.shared.config.skippedUpdateVersion : nil
                if UpdateParser.isUpdateAvailable(
                    candidate: release,
                    currentVersion: currentVersion,
                    skippedVersion: skipped
                ) {
                    latestAvailable = release
                    phase = .available(release)
                    Log.info("发现新版本：\(release.version)（当前 \(currentVersion)）")
                    onChange?()
                    if silent {
                        UpdateWindowController.shared.show(manager: self)
                    }
                } else {
                    latestAvailable = nil
                    phase = .upToDate(currentVersion)
                    if !silent { Log.info("检查更新：当前已是最新版本 \(currentVersion)") }
                    onChange?()
                }
            } catch {
                let message = Self.userFacingError(error)
                if silent {
                    // 自动检查失败不弹窗打扰用户，仅记录日志
                    phase = .idle
                    Log.info("自动检查更新跳过：\(message)")
                } else {
                    phase = .failed(message)
                    Log.info("手动检查更新失败：\(message)")
                }
                onChange?()
            }
        }
    }

    func downloadAndPrepare(_ info: UpdateInfo) {
        guard let downloadURL = info.downloadURL else {
            phase = .failed("该版本未提供可直接热更新的 zip 包，请打开发布页手动下载。")
            return
        }
        guard let sha256URL = info.sha256URL else {
            phase = .failed("该版本缺少 SHA-256 校验文件，为保障安全请打开发布页手动下载。")
            return
        }
        cleanStaging()
        activeDownloadInfo = info
        phase = .downloading(info, 0)
        onChange?()

        Task {
            do {
                let staging = FileManager.default.temporaryDirectory
                    .appendingPathComponent("kuuudisplay-update-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                stagedDir = staging

                // 1. 拉取预期 SHA-256 校验文件
                var shaReq = URLRequest(url: sha256URL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
                shaReq.setValue("KuUu-companion/\(currentVersion)", forHTTPHeaderField: "User-Agent")
                let (shaData, shaResp) = try await URLSession.shared.data(for: shaReq)
                if let http = shaResp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    throw UpdaterError.message("下载校验文件失败（HTTP \(http.statusCode)）。")
                }
                guard let shaText = String(data: shaData, encoding: .utf8),
                      let expectedSHA = UpdateParser.parseSHA256(shaText) else {
                    throw UpdaterError.message("校验文件格式无效，无法验证安装包完整性。")
                }

                // 2. 下载 zip 安装包并实时回报进度
                let tempZip = try await downloadFile(from: downloadURL)
                let zipURL = staging.appendingPathComponent(info.assetName ?? "update.zip")
                try? FileManager.default.removeItem(at: zipURL)
                try FileManager.default.moveItem(at: tempZip, to: zipURL)

                // 3. 校验 SHA-256 + ditto 解压 + codesign 严格验签 + 签名要求对比
                let verifyStartedAt = ContinuousClock.now
                phase = .verifying(info)
                onChange?()

                let result = try await Task.detached(priority: .userInitiated) { [currentBundleURL = Bundle.main.bundleURL] () -> (URL, Bool) in
                    let actualSHA = try UpdateParser.sha256Hex(of: zipURL)
                    guard actualSHA == expectedSHA else {
                        throw UpdaterError.message("安装包 SHA-256 校验不匹配，已终止安装。")
                    }

                    let extractDir = staging.appendingPathComponent("extracted", isDirectory: true)
                    try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
                    try Self.runProcess("/usr/bin/ditto", ["-x", "-k", zipURL.path, extractDir.path])

                    let appURL = try Self.findExtractedApp(in: extractDir)
                    try Self.runProcess("/usr/bin/codesign", ["--verify", "--strict", "--deep", appURL.path])

                    let currentReq = SigningRequirement.extractDesignated(
                        from: Self.runProcessOutput("/usr/bin/codesign", ["-d", "-r-", currentBundleURL.path])
                    )
                    let candidateReq = SigningRequirement.extractDesignated(
                        from: Self.runProcessOutput("/usr/bin/codesign", ["-d", "-r-", appURL.path])
                    )
                    let preserved = SigningRequirement.preservesAuthorization(
                        current: currentReq,
                        candidate: candidateReq
                    )
                    return (appURL, preserved)
                }.value

                // 最短展示 2 秒校验状态，避免一闪而过
                let elapsed = verifyStartedAt.duration(to: ContinuousClock.now)
                let minDuration = Duration.seconds(2)
                if elapsed < minDuration {
                    try await Task.sleep(for: minDuration - elapsed)
                }

                stagedAppURL = result.0
                phase = .readyToInstall(info, result.0, signaturePreserved: result.1)
                Log.info("更新包准备完成：\(info.version) 保留授权=\(result.1)")
                onChange?()
            } catch {
                cleanStaging()
                let message = Self.userFacingError(error)
                phase = .failed(message)
                Log.info("下载/校验更新失败：\(message)")
                onChange?()
            }
        }
    }

    func installAndRelaunch() {
        guard case let .readyToInstall(info, appURL, _) = phase else { return }
        if let reason = currentInstallBlockReason {
            phase = .failed(reason.message)
            onChange?()
            return
        }
        guard let staging = stagedDir else {
            phase = .failed("更新临时目录已失效，请重新下载。")
            return
        }

        phase = .installing(info)
        onChange?()

        let script = UpdateInstallScript.makeScript(
            oldPID: getpid(),
            sourceApp: appURL,
            targetApp: Bundle.main.bundleURL,
            stagingDir: staging,
            logFile: Self.updaterLogURL
        )
        let scriptURL = staging.appendingPathComponent("install-update.zsh")
        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

            // 先停掉看门狗，防止主程序退出瞬间被误判异常或占用旧二进制
            WatchdogAgent.stopForSession()

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = [scriptURL.path]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()

            Log.info("已启动热更新安装脚本（pid=\(process.processIdentifier)），即将重启主程序")
            // 脚本已接管 staging 清理职责，主程序不再删除
            stagedDir = nil
            stagedAppURL = nil
            onRequestQuit?()
        } catch {
            phase = .failed("启动安装脚本失败：\(Self.userFacingError(error))")
            onChange?()
        }
    }

    func cancelDownload() {
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        activeDownloadContinuation = nil
        cleanStaging()
        if let latestAvailable {
            phase = .available(latestAvailable)
        } else {
            phase = .idle
        }
        onChange?()
    }

    private func downloadFile(from url: URL) async throws -> URL {
        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        downloadSession = session

        var request = URLRequest(url: url)
        request.setValue("KuUu-companion/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        return try await withCheckedThrowingContinuation { continuation in
            activeDownloadContinuation = continuation
            let task = session.downloadTask(with: request)
            activeDownloadTask = task
            task.resume()
        }
    }

    private func cleanStaging() {
        if let stagedDir {
            try? FileManager.default.removeItem(at: stagedDir)
        }
        stagedDir = nil
        stagedAppURL = nil
    }

    private static func isDirectoryWritable(_ dir: URL) -> Bool {
        FileManager.default.isWritableFile(atPath: dir.path)
    }

    private static func userFacingError(_ error: Error) -> String {
        if let e = error as? UpdaterError { return e.message }
        return error.localizedDescription
    }

    nonisolated private static func findExtractedApp(in dir: URL) throws -> URL {
        let fm = FileManager.default
        let items = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        if let exact = items.first(where: { $0.lastPathComponent == "KuUu companion.app" }) {
            return exact
        }
        if let anyApp = items.first(where: { $0.pathExtension == "app" }) {
            return anyApp
        }
        throw UpdaterError.message("解压后未找到 .app 应用包。")
    }

    nonisolated private static func runProcess(_ executable: String, _ arguments: [String]) throws {
        let p = Process()
        let errPipe = Pipe()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        p.standardError = errPipe
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw UpdaterError.message(errText.isEmpty ? "执行 \(URL(fileURLWithPath: executable).lastPathComponent) 失败（退出码 \(p.terminationStatus)）。" : errText)
        }
    }

    nonisolated private static func runProcessOutput(_ executable: String, _ arguments: [String]) -> String {
        let p = Process()
        let outPipe = Pipe()
        let errPipe = Pipe()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        p.standardOutput = outPipe
        p.standardError = errPipe
        do {
            try p.run()
            p.waitUntilExit()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let out = String(data: outData, encoding: .utf8) ?? ""
            let err = String(data: errData, encoding: .utf8) ?? ""
            return out + "\n" + err
        } catch {
            return ""
        }
    }
}

extension UpdateManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                                totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let progress = min(1, max(0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        Task { @MainActor [weak self] in
            guard let self, let info = self.activeDownloadInfo else { return }
            self.phase = .downloading(info, progress)
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        // 必须同步将系统临时文件移动到自有临时路径，delegate 返回后原文件会被清理
        let keepURL = FileManager.default.temporaryDirectory.appendingPathComponent("kuuudisplay-dl-\(UUID().uuidString).zip")
        do {
            try FileManager.default.moveItem(at: location, to: keepURL)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let cont = self.activeDownloadContinuation
                self.activeDownloadContinuation = nil
                self.activeDownloadTask = nil
                self.downloadSession?.finishTasksAndInvalidate()
                self.downloadSession = nil
                cont?.resume(returning: keepURL)
            }
        } catch {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let cont = self.activeDownloadContinuation
                self.activeDownloadContinuation = nil
                self.activeDownloadTask = nil
                self.downloadSession?.finishTasksAndInvalidate()
                self.downloadSession = nil
                cont?.resume(throwing: error)
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let cont = self.activeDownloadContinuation
            self.activeDownloadContinuation = nil
            self.activeDownloadTask = nil
            self.downloadSession?.finishTasksAndInvalidate()
            self.downloadSession = nil
            cont?.resume(throwing: error)
        }
    }
}

private enum UpdaterError: LocalizedError {
    case message(String)
    var message: String {
        switch self {
        case .message(let text): return text
        }
    }
    var errorDescription: String? { message }
}
