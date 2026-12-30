import AppKit
import Foundation
import Security

/// 自动更新：定期看 GitHub 上最新的 Release，有新版就下载、核对签名、替换自己、重启。
/// 只有用 Developer ID 签名的正式版才会自动更新；本机打的开发版（out/ 里那个）不动。
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case downloading(String)
        case installing(String)
        case failed(String)
        case disabled

        var text: String? {
            switch self {
            case .idle, .disabled: return nil
            case .checking: return "正在检查更新…"
            case .upToDate: return "已是最新版"
            case .downloading(let v): return "正在下载新版 \(v)…"
            case .installing(let v): return "正在安装新版 \(v)，马上重启…"
            case .failed(let m): return "更新失败：\(m)"
            }
        }
    }

    @Published private(set) var state: State = .idle

    /// 不走 api.github.com（没登录每小时只给 60 次，共用出口 IP 时很容易被限流，返回的是错误而不是版本信息）。
    /// 改用网页地址：github.com/…/releases/latest 会跳到 …/releases/tag/vX.Y.Z，从跳转后的地址读版本号。
    private let latestPage = URL(string: "https://github.com/lkyxuan/kiki-mic/releases/latest")!
    private let assetName = "KikiMic-macOS.zip"
    /// 新版必须满足：Developer ID 证书、团队 DX27S6R5JX、同一个 App、经过苹果公证
    private let requirementText =
        #"identifier "com.lkyxuan.kiki.mic" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "DX27S6R5JX" and notarized"#
    private var timer: Timer?

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// 自己是不是正式发布版（Developer ID 签名）；不是就不自动更新
    var canAutoUpdate: Bool { satisfiesRequirement(Bundle.main.bundleURL) }

    func start() {
        guard canAutoUpdate else {
            state = .disabled
            kmLog.notice("updater: not a Developer ID build, auto-update off")
            return
        }
        // 启动 20 秒后查一次，之后每 6 小时查一次
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.check(userInitiated: false) }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check(userInitiated: false) }
        }
    }

    func check(userInitiated: Bool) {
        switch state {
        case .checking, .downloading, .installing: return
        default: break
        }
        guard canAutoUpdate else {
            state = userInitiated ? .failed("这是本机打的开发版，不能自动更新") : .disabled
            return
        }
        state = .checking
        Task {
            do {
                try await self.run()
            } catch {
                kmLog.notice("updater error: \(error.localizedDescription, privacy: .public)")
                self.state = .failed(error.localizedDescription)
            }
        }
    }

    private func run() async throws {
        var req = URLRequest(url: latestPage)
        req.httpMethod = "HEAD"
        req.setValue("KikiMic-Updater", forHTTPHeaderField: "User-Agent")
        let (_, resp) = try await URLSession.shared.data(for: req)
        guard let final = resp.url, final.path.contains("/releases/tag/") else {
            throw err("没读到最新版本（\((resp as? HTTPURLResponse)?.statusCode ?? 0)）")
        }
        let tag = final.lastPathComponent
        let latest = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        kmLog.notice("updater: current \(self.currentVersion, privacy: .public), latest \(latest, privacy: .public)")
        guard Self.isNewer(latest, than: currentVersion) else {
            state = .upToDate
            return
        }
        guard let downloadURL = URL(string: "https://github.com/lkyxuan/kiki-mic/releases/download/\(tag)/\(assetName)") else {
            throw err("下载地址不对")
        }

        state = .downloading(latest)
        let (zipTmp, _) = try await URLSession.shared.download(from: downloadURL)
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("KikiMicUpdate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let zip = work.appendingPathComponent(assetName)
        try FileManager.default.moveItem(at: zipTmp, to: zip)
        try runTool("/usr/bin/ditto", ["-x", "-k", zip.path, work.path])
        let newApp = work.appendingPathComponent("KikiMic.app")
        guard FileManager.default.fileExists(atPath: newApp.path) else { throw err("安装包里没有 KikiMic.app") }
        guard satisfiesRequirement(newApp) else { throw err("新版签名核对不通过，已放弃更新") }
        let newVersion = Bundle(url: newApp)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        guard Self.isNewer(newVersion, than: currentVersion) else { throw err("安装包版本号不对（\(newVersion)）") }

        state = .installing(latest)
        let current = Bundle.main.bundleURL
        // 去掉「从网上下载」标记，替换当前 App（同一个签名，系统权限会保留）
        try? runTool("/usr/bin/xattr", ["-dr", "com.apple.quarantine", newApp.path])
        _ = try FileManager.default.replaceItemAt(current, withItemAt: newApp)
        try? FileManager.default.removeItem(at: work)
        kmLog.notice("updater: installed \(latest, privacy: .public), relaunching")
        relaunch(current)
    }

    private func relaunch(_ app: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", app.path]
        try? p.run()
        NSApp.terminate(nil)
    }

    private func satisfiesRequirement(_ url: URL) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return false }
        var req: SecRequirement?
        guard SecRequirementCreateWithString(requirementText as CFString, [], &req) == errSecSuccess, let req else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(code, flags, req) == errSecSuccess
    }

    private func runTool(_ path: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 { throw err("\(URL(fileURLWithPath: path).lastPathComponent) 失败") }
    }

    private func err(_ m: String) -> NSError {
        NSError(domain: "KikiMicUpdater", code: 1, userInfo: [NSLocalizedDescriptionKey: m])
    }

    /// "0.3.10" > "0.3.9"
    static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}
