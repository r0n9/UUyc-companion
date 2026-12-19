// 更新检查与热更新的核心纯逻辑（不依赖 AppKit，便于独立回归测试）
import CryptoKit
import Foundation

struct ReleaseVersion: Comparable, Equatable, CustomStringConvertible {
    let raw: String
    let major: Int
    let minor: Int
    let patch: Int
    /// alpha / beta / rc / pre / dev 等预发布标识
    let isPrerelease: Bool
    /// 预发布比较令牌（仅 isPrerelease == true 时使用）
    private let preTokens: [VersionToken]
    /// 稳定版维护者后缀之后的数字修订（例如 1.2.0-r0n9.1 → [1]，1.2.0 / 1.2.0-r0n9 → []）
    private let stableRevision: [Int]

    private enum VersionToken: Comparable, Equatable {
        case number(Int)
        case text(String)

        static func < (lhs: VersionToken, rhs: VersionToken) -> Bool {
            switch (lhs, rhs) {
            case let (.number(a), .number(b)): return a < b
            case let (.text(a), .text(b)): return a < b
            case (.number, .text): return true
            case (.text, .number): return false
            }
        }
    }

    private static let prereleasePrefixes = ["alpha", "beta", "rc", "pre", "dev", "nightly", "canary"]

    var description: String { raw }

    static func parse(_ input: String) -> ReleaseVersion? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("v") || text.hasPrefix("V") {
            text.removeFirst()
        }
        // 剥离 +build 元数据（SemVer 不参与版本排序）
        let withoutBuild = text.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)[0]
        let parts = withoutBuild.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let coreParts = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        guard coreParts.count == 3,
              let major = Int(coreParts[0]), major >= 0,
              let minor = Int(coreParts[1]), minor >= 0,
              let patch = Int(coreParts[2]), patch >= 0 else {
            return nil
        }

        guard parts.count == 2, !parts[1].isEmpty else {
            return ReleaseVersion(raw: String(text), major: major, minor: minor, patch: patch,
                                  isPrerelease: false, preTokens: [], stableRevision: [])
        }

        let suffix = String(parts[1])
        let lower = suffix.lowercased()
        let rawSegments = suffix.split(whereSeparator: { $0 == "." || $0 == "-" }).map(String.init)
        let isPrerelease = rawSegments.contains { seg in
            let s = seg.lowercased()
            return prereleasePrefixes.contains { prefix in
                s == prefix || s.hasPrefix(prefix) && s.dropFirst(prefix.count).allSatisfy(\.isNumber)
            }
        } || lower.hasPrefix("alpha") || lower.hasPrefix("beta") || lower.hasPrefix("rc")

        if isPrerelease {
            let tokens = rawSegments.map { seg -> VersionToken in
                if let n = Int(seg) { return .number(n) }
                return .text(seg.lowercased())
            }
            return ReleaseVersion(raw: String(text), major: major, minor: minor, patch: patch,
                                  isPrerelease: true, preTokens: tokens, stableRevision: [])
        }

        // 维护者后缀（如 r0n9 或 r0n9.1 或 r0n9.2.1）：视作正式版，提取尾随纯数字修订号
        var revision: [Int] = []
        for seg in rawSegments.reversed() {
            guard let n = Int(seg), n >= 0 else { break }
            revision.append(n)
        }
        revision.reverse()
        // 去掉末尾无意义的 0，保持 [] 与 [0] 等价
        while revision.last == 0 { revision.removeLast() }

        return ReleaseVersion(raw: String(text), major: major, minor: minor, patch: patch,
                              isPrerelease: false, preTokens: [], stableRevision: revision)
    }

    static func == (lhs: ReleaseVersion, rhs: ReleaseVersion) -> Bool {
        if lhs.major != rhs.major || lhs.minor != rhs.minor || lhs.patch != rhs.patch { return false }
        if lhs.isPrerelease != rhs.isPrerelease { return false }
        if lhs.isPrerelease { return lhs.preTokens == rhs.preTokens }
        return lhs.stableRevision == rhs.stableRevision
    }

    static func < (lhs: ReleaseVersion, rhs: ReleaseVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        if lhs.isPrerelease != rhs.isPrerelease { return lhs.isPrerelease && !rhs.isPrerelease }
        if lhs.isPrerelease {
            for (a, b) in zip(lhs.preTokens, rhs.preTokens) where a != b {
                return a < b
            }
            return lhs.preTokens.count < rhs.preTokens.count
        }
        for (a, b) in zip(lhs.stableRevision, rhs.stableRevision) where a != b {
            return a < b
        }
        return lhs.stableRevision.count < rhs.stableRevision.count
    }
}

struct UpdateInfo: Equatable {
    let version: String
    let tagName: String
    let title: String
    let notes: String
    let releasePageURL: URL
    let downloadURL: URL?
    let assetName: String?
    let sha256URL: URL?
    let isPrerelease: Bool
    let publishedAt: String?

    var parsedVersion: ReleaseVersion? { ReleaseVersion.parse(version) }
    var canHotUpdate: Bool { downloadURL != nil && sha256URL != nil }
}

struct GitHubReleasePayload: Decodable {
    struct Asset: Decodable {
        let name: String
        let browserDownloadURL: URL
        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
        }
    }

    let tagName: String
    let name: String?
    let body: String?
    let htmlURL: URL
    let draft: Bool
    let prerelease: Bool
    let publishedAt: String?
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case draft
        case prerelease
        case publishedAt = "published_at"
        case assets
    }
}

enum UpdateParser {
    static let defaultRepository = "r0n9/UUyc-companion"
    static let latestReleaseAPI = URL(string: "https://api.github.com/repos/\(defaultRepository)/releases/latest")!
    static let releasesPageURL = URL(string: "https://github.com/\(defaultRepository)/releases")!

    private static let permissionsStartMarker = "<!-- uuyc-upgrade-permissions:start -->"
    private static let permissionsEndMarker = "<!-- uuyc-upgrade-permissions:end -->"

    static func parseLatestRelease(from data: Data) throws -> UpdateInfo {
        let payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        return toUpdateInfo(payload)
    }

    /// 兼容 /releases 数组接口：选出最新的正式版（非 draft、非 prerelease）
    static func selectLatestStable(from data: Data) throws -> UpdateInfo? {
        let payloads = try JSONDecoder().decode([GitHubReleasePayload].self, from: data)
        let candidates = payloads
            .filter { !$0.draft && !$0.prerelease }
            .map(toUpdateInfo)
            .filter { !($0.parsedVersion?.isPrerelease ?? true) }
        return candidates.max { a, b in
            guard let va = a.parsedVersion, let vb = b.parsedVersion else { return false }
            return va < vb
        }
    }

    static func toUpdateInfo(_ payload: GitHubReleasePayload) -> UpdateInfo {
        let version = payload.tagName.hasPrefix("v") || payload.tagName.hasPrefix("V")
            ? String(payload.tagName.dropFirst())
            : payload.tagName
        let parsed = ReleaseVersion.parse(version)
        let zipAsset = payload.assets.first { asset in
            asset.name.hasSuffix(".zip") && asset.name.contains("KuUu-companion")
        } ?? payload.assets.first { $0.name.hasSuffix(".zip") }
        let shaAsset = zipAsset.flatMap { zip in
            payload.assets.first { $0.name == "\(zip.name).sha256" }
        }
        return UpdateInfo(
            version: version,
            tagName: payload.tagName,
            title: payload.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? payload.name!.trimmingCharacters(in: .whitespacesAndNewlines)
                : "KuUu 远程伴侣 \(version)",
            notes: cleanReleaseNotes(payload.body ?? ""),
            releasePageURL: payload.htmlURL,
            downloadURL: zipAsset?.browserDownloadURL,
            assetName: zipAsset?.name,
            sha256URL: shaAsset?.browserDownloadURL,
            isPrerelease: payload.prerelease || (parsed?.isPrerelease ?? false),
            publishedAt: payload.publishedAt
        )
    }

    /// 去掉 CI 自动插入的权限提醒块，更新弹窗里聚焦真正的更新日志
    static func cleanReleaseNotes(_ body: String) -> String {
        var text = body
        if let start = text.range(of: permissionsStartMarker),
           let end = text.range(of: permissionsEndMarker, range: start.upperBound..<text.endIndex) {
            text.removeSubrange(start.lowerBound..<end.upperBound)
        }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "请点击「查看发布页」了解本次更新详情。" : cleaned
    }

    /// 解析 `shasum -a 256` 文本，返回小写 64 位十六进制摘要
    static func parseSHA256(_ content: String) -> String? {
        for rawLine in content.split(whereSeparator: \.isNewline) {
            let token = rawLine.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1).first
            guard let candidate = token.map(String.init),
                  candidate.count == 64,
                  candidate.allSatisfy({ $0.isHexDigit }) else {
                continue
            }
            return candidate.lowercased()
        }
        return nil
    }

    static func sha256Hex(of fileURL: URL) throws -> String {
        let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func isUpdateAvailable(candidate: UpdateInfo, currentVersion: String, skippedVersion: String? = nil,
                                  includePrereleases: Bool = false) -> Bool {
        if !includePrereleases && candidate.isPrerelease { return false }
        if let skippedVersion, !skippedVersion.isEmpty, skippedVersion == candidate.version { return false }
        guard let current = ReleaseVersion.parse(currentVersion),
              let latest = candidate.parsedVersion else {
            return false
        }
        return latest > current
    }
}

enum UpdateCheckPolicy {
    static let defaultInterval: TimeInterval = 24 * 60 * 60

    static func shouldAutoCheck(enabled: Bool, lastCheck: TimeInterval?, now: TimeInterval,
                                interval: TimeInterval = defaultInterval) -> Bool {
        guard enabled else { return false }
        guard let lastCheck else { return true }
        return now - lastCheck >= interval
    }

    enum BlockReason: Equatable {
        case notAppBundle
        case readOnlyLocation

        var message: String {
            switch self {
            case .notAppBundle:
                return "当前并非通过 .app 启动，无法执行自动替换更新。"
            case .readOnlyLocation:
                return "当前应用位于只读目录（例如 DMG），请先拖到「应用程序」再更新。"
            }
        }
    }

    /// 仅阻断无法写入的运行环境；退出时会自动恢复物理屏，新版启动后也会继续兜底恢复。
    static func installBlockReason(isAppBundle: Bool, targetWritable: Bool) -> BlockReason? {
        if !isAppBundle { return .notAppBundle }
        if !targetWritable { return .readOnlyLocation }
        return nil
    }
}

enum SigningRequirement {
    /// 从 `codesign -d -r-` 输出中提取 `designated => ...` 表达式
    static func extractDesignated(from output: String) -> String? {
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if let range = line.range(of: "designated =>") {
                let expr = line[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                return expr.isEmpty ? nil : expr
            }
        }
        return nil
    }

    static func isAdHoc(_ requirement: String?) -> Bool {
        guard let requirement else { return true }
        return requirement.contains("cdhash")
    }

    /// 只有新旧签名均为固定证书（非 cdhash）且 designated requirement 完全一致时，才判定为升级保留授权
    static func preservesAuthorization(current: String?, candidate: String?) -> Bool {
        guard let current, let candidate, !current.isEmpty, !candidate.isEmpty else { return false }
        if isAdHoc(current) || isAdHoc(candidate) { return false }
        return current == candidate
    }
}

enum UpdateInstallScript {
    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// 生成脱离主进程运行的原子替换并重启脚本；失败时自动回滚旧版
    static func makeScript(oldPID: pid_t, sourceApp: URL, targetApp: URL, stagingDir: URL, logFile: URL) -> String {
        let targetDir = targetApp.deletingLastPathComponent()
        let qSource = shellQuote(sourceApp.path)
        let qTarget = shellQuote(targetApp.path)
        let qTargetDir = shellQuote(targetDir.path)
        let qStaging = shellQuote(stagingDir.path)
        let qLog = shellQuote(logFile.path)
        return """
        #!/bin/zsh
        set -euo pipefail
        LOG=\(qLog)
        TARGET=\(qTarget)
        TARGET_DIR=\(qTargetDir)
        SOURCE=\(qSource)
        STAGING=\(qStaging)
        OLD_PID=\(oldPID)

        log() {
          printf '[%s] %s\\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG"
        }

        mkdir -p "$(dirname "$LOG")"
        log "开始安装更新：pid=$OLD_PID source=$SOURCE target=$TARGET"

        # 等待旧主进程退出（最多 15 秒）
        for _ in {1..150}; do
          if ! kill -0 "$OLD_PID" 2>/dev/null; then
            break
          fi
          sleep 0.1
        done

        # 若旧进程仍未退出，放弃替换以避免覆盖运行中文件
        if kill -0 "$OLD_PID" 2>/dev/null; then
          log "错误：旧进程未在 15 秒内退出，取消替换"
          exit 1
        fi

        # 在目标同目录创建临时目录，确保 mv 属于同卷原子操作
        WORK="$(mktemp -d "$TARGET_DIR/.kuuudisplay-update.XXXXXX")"
        BACKUP="$WORK/previous.app"
        NEW_STAGE="$WORK/new.app"
        cleanup() {
          rm -rf "$WORK" "$STAGING"
        }

        if ! ditto "$SOURCE" "$NEW_STAGE"; then
          log "错误：复制新版应用失败"
          cleanup
          exit 1
        fi

        if [[ -e "$TARGET" ]]; then
          if ! mv "$TARGET" "$BACKUP"; then
            log "错误：备份旧版应用失败"
            cleanup
            exit 1
          fi
        fi

        if ! mv "$NEW_STAGE" "$TARGET"; then
          log "错误：替换新版应用失败，正在回滚"
          if [[ -e "$BACKUP" ]]; then
            mv "$BACKUP" "$TARGET" || log "严重：回滚旧版失败，备份保留在 $BACKUP"
          fi
          exit 1
        fi

        log "替换完成，启动新版：$TARGET"
        open -n "$TARGET" >> "$LOG" 2>&1 || true
        cleanup
        log "更新流程结束"
        """
    }
}
