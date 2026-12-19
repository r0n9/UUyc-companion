// 更新核心逻辑回归测试（版本比较、Release JSON 解析、SHA-256、签名对比、安装策略与替换脚本）
import Foundation

@main
enum UpdaterTests {
    static func main() throws {
        testVersionParsingAndOrdering()
        try testGitHubReleaseParsingAndSHA256()
        testAutoCheckAndInstallPolicy()
        testSigningRequirement()
        try testInstallScriptSyntaxAndQuoting()
        print("PASS: release version ordering, GitHub Release JSON parsing, SHA-256, signing DR preservation, policies and install script quoting")
    }

    private static func v(_ s: String) -> ReleaseVersion {
        guard let parsed = ReleaseVersion.parse(s) else {
            preconditionFailure("Expected valid version: \(s)")
        }
        return parsed
    }

    private static func testVersionParsingAndOrdering() {
        precondition(ReleaseVersion.parse("") == nil)
        precondition(ReleaseVersion.parse("v1.2") == nil)
        precondition(ReleaseVersion.parse("not-a-version") == nil)

        precondition(v("v1.2.0-r0n9") == v("1.2.0-r0n9"))
        precondition(v("1.2.0-r0n9") == v("1.2.0"))
        precondition(v("1.2.0-r0n9+build.7") == v("1.2.0-r0n9"))

        precondition(v("1.2.0-alpha.1") < v("1.2.0-beta.1"))
        precondition(v("1.2.0-beta.1") < v("1.2.0-beta.2"))
        precondition(v("1.2.0-beta.2") < v("1.2.0-rc.1"))
        precondition(v("1.2.0-rc.1") < v("1.2.0-r0n9"))
        precondition(v("1.2.0-r0n9") < v("1.2.0-r0n9.1"))
        precondition(v("1.2.0-r0n9.1") < v("1.2.0-r0n9.2"))
        precondition(v("1.2.0-r0n9.2") < v("1.2.1-r0n9"))
        precondition(v("1.2.1-r0n9") < v("1.10.0-r0n9"))
        precondition(v("1.2.0-beta.1").isPrerelease)
        precondition(v("1.2.0-r0n9-rc.1").isPrerelease)
        precondition(!v("1.2.0-r0n9").isPrerelease)
        precondition(!v("1.2.0").isPrerelease)
    }

    private static func testGitHubReleaseParsingAndSHA256() throws {
        let json = """
        {
          "tag_name": "v1.3.0-r0n9",
          "name": "KuUu companion 1.3.0-r0n9",
          "body": "<!-- uuyc-upgrade-permissions:start -->\\n> warning\\n<!-- uuyc-upgrade-permissions:end -->\\n\\n## 更新内容\\n- 修复若干问题",
          "html_url": "https://github.com/r0n9/UUyc-companion/releases/tag/v1.3.0-r0n9",
          "draft": false,
          "prerelease": false,
          "published_at": "2026-12-20T00:00:00Z",
          "assets": [
            { "name": "KuUu-companion-1.3.0-r0n9.dmg", "browser_download_url": "https://example.com/app.dmg" },
            { "name": "KuUu-companion-1.3.0-r0n9.dmg.sha256", "browser_download_url": "https://example.com/app.dmg.sha256" },
            { "name": "KuUu-companion-1.3.0-r0n9.zip", "browser_download_url": "https://example.com/app.zip" },
            { "name": "KuUu-companion-1.3.0-r0n9.zip.sha256", "browser_download_url": "https://example.com/app.zip.sha256" }
          ]
        }
        """
        let info = try UpdateParser.parseLatestRelease(from: Data(json.utf8))
        precondition(info.version == "1.3.0-r0n9")
        precondition(info.assetName == "KuUu-companion-1.3.0-r0n9.zip")
        precondition(info.downloadURL?.absoluteString == "https://example.com/app.zip")
        precondition(info.sha256URL?.absoluteString == "https://example.com/app.zip.sha256")
        precondition(info.canHotUpdate)
        precondition(!info.notes.contains("uuyc-upgrade-permissions"))
        precondition(info.notes.contains("修复若干问题"))

        precondition(UpdateParser.isUpdateAvailable(candidate: info, currentVersion: "1.2.0-r0n9"))
        precondition(!UpdateParser.isUpdateAvailable(candidate: info, currentVersion: "1.3.0-r0n9"))
        precondition(!UpdateParser.isUpdateAvailable(candidate: info, currentVersion: "1.2.0-r0n9", skippedVersion: "1.3.0-r0n9"))

        let preJSON = """
        [
          { "tag_name": "v2.0.0-beta.1", "name": "beta", "body": "", "html_url": "https://example.com/b", "draft": false, "prerelease": true, "assets": [] },
          { "tag_name": "v1.4.0-r0n9", "name": "stable", "body": "", "html_url": "https://example.com/s", "draft": false, "prerelease": false, "assets": [] },
          { "tag_name": "v3.0.0-r0n9", "name": "draft", "body": "", "html_url": "https://example.com/d", "draft": true, "prerelease": false, "assets": [] }
        ]
        """
        let latest = try UpdateParser.selectLatestStable(from: Data(preJSON.utf8))
        precondition(latest?.version == "1.4.0-r0n9")
        precondition(UpdateParser.cleanReleaseNotes("<!-- uuyc-upgrade-permissions:start -->x<!-- uuyc-upgrade-permissions:end -->").contains("查看发布页"))

        let sample = "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08  KuUu-companion-1.3.0-r0n9.zip\n"
        precondition(UpdateParser.parseSHA256(sample) == "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08")
        precondition(UpdateParser.parseSHA256("not-a-hash file.zip") == nil)

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("updater-sha-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data("test".utf8).write(to: tmp)
        let digest = try UpdateParser.sha256Hex(of: tmp)
        precondition(digest == "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08")
    }

    private static func testAutoCheckAndInstallPolicy() {
        precondition(!UpdateCheckPolicy.shouldAutoCheck(enabled: false, lastCheck: nil, now: 100))
        precondition(UpdateCheckPolicy.shouldAutoCheck(enabled: true, lastCheck: nil, now: 100))
        precondition(!UpdateCheckPolicy.shouldAutoCheck(enabled: true, lastCheck: 100, now: 100 + 3600))
        precondition(UpdateCheckPolicy.shouldAutoCheck(enabled: true, lastCheck: 100, now: 100 + 24 * 3600))

        precondition(UpdateCheckPolicy.installBlockReason(isAppBundle: false, targetWritable: true) == .notAppBundle)
        precondition(UpdateCheckPolicy.installBlockReason(isAppBundle: true, targetWritable: false) == .readOnlyLocation)
        precondition(UpdateCheckPolicy.installBlockReason(isAppBundle: true, targetWritable: true) == nil)
    }

    private static func testSigningRequirement() {
        let adHocOut = """
        Executable=/Applications/KuUu companion.app/Contents/MacOS/UUDisplay
        # designated => cdhash H"140c28cc5fd7387ffb3158bab5217716ee68c38b"
        """
        let certAOut = """
        Executable=/Applications/KuUu companion.app/Contents/MacOS/UUDisplay
        designated => identifier "com.r0n9.kuuudisplay" and certificate leaf = H"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        """
        let certBOut = """
        Executable=/Applications/KuUu companion.app/Contents/MacOS/UUDisplay
        designated => identifier "com.r0n9.kuuudisplay" and certificate leaf = H"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        """
        let adHoc = SigningRequirement.extractDesignated(from: adHocOut)
        let certA = SigningRequirement.extractDesignated(from: certAOut)
        let certB = SigningRequirement.extractDesignated(from: certBOut)

        precondition(SigningRequirement.isAdHoc(adHoc))
        precondition(!SigningRequirement.isAdHoc(certA))
        precondition(!SigningRequirement.preservesAuthorization(current: adHoc, candidate: adHoc))
        precondition(!SigningRequirement.preservesAuthorization(current: adHoc, candidate: certA))
        precondition(!SigningRequirement.preservesAuthorization(current: certA, candidate: adHoc))
        precondition(!SigningRequirement.preservesAuthorization(current: certA, candidate: certB))
        precondition(SigningRequirement.preservesAuthorization(current: certA, candidate: certA))
    }

    private static func testInstallScriptSyntaxAndQuoting() throws {
        let script = UpdateInstallScript.makeScript(
            oldPID: 12345,
            sourceApp: URL(fileURLWithPath: "/tmp/stage'dir/KuUu companion.app"),
            targetApp: URL(fileURLWithPath: "/Applications/KuUu companion.app"),
            stagingDir: URL(fileURLWithPath: "/tmp/stage'dir"),
            logFile: URL(fileURLWithPath: "/tmp/UUDisplay updater.log")
        )
        precondition(script.contains("'/Applications/KuUu companion.app'"))
        precondition(script.contains("'/tmp/stage'\\''dir/KuUu companion.app'"))

        let tmpScript = FileManager.default.temporaryDirectory.appendingPathComponent("updater-script-\(UUID().uuidString).zsh")
        defer { try? FileManager.default.removeItem(at: tmpScript) }
        try script.write(to: tmpScript, atomically: true, encoding: .utf8)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-n", tmpScript.path]
        try p.run()
        p.waitUntilExit()
        precondition(p.terminationStatus == 0, "Install script failed zsh -n syntax check")
    }
}
