import Combine
import Foundation

@MainActor
final class UpdateChecker: ObservableObject {
    static let releasePage = GitHubRelease.releasePage
    @Published private(set) var checking = false
    @Published var notice: Notice?

    struct Notice {
        let message: String
        var download: URL?
    }

    func check() async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
        do {
            let release = try await GitHubRelease.latest()
            guard let available = GitHubRelease.Version(release.tagName),
                  let installed = GitHubRelease.Version(current) else { throw UpdateError.unreadableVersion }
            if available <= installed {
                notice = Notice(message: "当前版本 \(current) 已是最新版本。")
            } else if let download = release.download {
                notice = Notice(message: "可下载 FrameDiff \(available)。下载后退出当前应用，再用新版替换。",
                                download: download)
            } else {
                notice = Notice(message: "已发布 FrameDiff \(available)。请在发布页查看可用的下载。")
            }
        } catch {
            notice = Notice(message: "暂时无法查询更新。\(error.localizedDescription)")
        }
    }
}

private enum UpdateError: LocalizedError {
    case cannotReadRelease, unreadableVersion

    var errorDescription: String? {
        switch self {
        case .cannotReadRelease: "请通过发布页登录有仓库访问权限的 GitHub 账户，或在本机登录 GitHub CLI 后重试。"
        case .unreadableVersion: "发布页没有可识别的版本号。"
        }
    }
}

struct GitHubRelease: Decodable, Sendable {
    private static let repository = "Swing233/FrameDiff"
    static let releasePage = URL(string: "https://github.com/\(repository)/releases/latest")!
    struct Asset: Decodable, Sendable {
        let name: String
        let browserDownloadUrl: URL
    }

    struct Version: Comparable, CustomStringConvertible {
        private let parts: [Int]

        init?(_ value: String) {
            let version = value.hasPrefix("v") ? value.dropFirst() : value[...]
            let components = version.split(separator: ".", omittingEmptySubsequences: false)
            let numbers = components.compactMap { component -> Int? in
                guard !component.isEmpty, component.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
                return Int(component)
            }
            guard numbers.count == 3, numbers.count == components.count else { return nil }
            parts = numbers
        }

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.parts.lexicographicallyPrecedes(rhs.parts) }
        var description: String { parts.map(String.init).joined(separator: ".") }
    }

    let tagName: String
    let assets: [Asset]

    var download: URL? {
        assets.first { asset in
            let url = asset.browserDownloadUrl
            return asset.name.hasSuffix("-macOS-arm64.zip") && url.scheme == "https" && url.host == "github.com"
                && url.path.hasPrefix("/\(Self.repository)/releases/download/")
        }?.browserDownloadUrl
    }

    static func latest() async throws -> Self {
        let endpoint = "repos/\(repository)/releases/latest"
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        if let cli = GitHubCLI.executable, let data = await GitHubCLI.readRelease(cli, endpoint: endpoint),
           let release = try? decoder.decode(Self.self, from: data) {
            return release
        }

        var request = URLRequest(url: URL(string: "https://api.github.com/\(endpoint)")!, timeoutInterval: 12)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw UpdateError.cannotReadRelease }
        return try decoder.decode(Self.self, from: data)
    }
}

private enum GitHubCLI {
    static var executable: URL? {
        let fm = FileManager.default
        let candidates = [fm.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/gh").path,
                          "/opt/homebrew/bin/gh", "/usr/local/bin/gh"]
        return candidates.first(where: fm.isExecutableFile(atPath:)).map { URL(fileURLWithPath: $0) }
    }

    static func readRelease(_ executable: URL, endpoint: String) async -> Data? {
        await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = executable
            process.arguments = ["api", "--hostname", "github.com", endpoint, "--jq",
                "{tag_name, assets: [.assets[] | select(.name | endswith(\"-macOS-arm64.zip\")) | {name, browser_download_url}][:1]}"]
            var environment = ProcessInfo.processInfo.environment
            environment["GH_PROMPT_DISABLED"] = "1"
            process.environment = environment
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            do {
                try process.run()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 8, execute: timeout)
                defer { timeout.cancel() }
                let data = try output.fileHandleForReading.readToEnd()
                process.waitUntilExit()
                return process.terminationStatus == 0 ? data : nil
            } catch {
                return nil
            }
        }.value
    }
}
