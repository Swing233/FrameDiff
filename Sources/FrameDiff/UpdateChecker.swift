import AppKit
import Combine
import CryptoKit
import Foundation

@MainActor
final class UpdateChecker: ObservableObject {
    @Published private(set) var activity: String?

    func check(reopening sources: [URL]) async {
        guard activity == nil else { return }
        activity = "正在检查更新…"
        defer { activity = nil }
        let bundle = Bundle.main
        let current = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
        do {
            let client = await UpdateClient.make()
            defer { client.finish() }
            let release = try await client.latest()
            guard let version = ReleaseVersion(release.tagName), let installed = ReleaseVersion(current) else {
                throw UpdateError.invalidRelease
            }
            guard version > installed else {
                _ = await alert("FrameDiff 已是最新版本", message: "当前版本 \(current)。")
                return
            }
            let files = try release.files(for: version)
            let proceed = await alert("可更新到 FrameDiff \(version)",
                                      message: "FrameDiff 将下载、校验并安装新版，然后重启。",
                                      action: "更新并重启")
            guard proceed else { return }

            activity = "正在下载新版…"
            let stage = try UpdateStage(installed: bundle.bundleURL)
            var handedOff = false
            defer { if !handedOff { stage.cleanup() } }
            let archive = try await client.download(files.archive, into: stage.directory)
            let signature = try await client.download(files.signature, into: stage.directory)
            activity = "正在校验更新…"
            try await Task.detached(priority: .utility) {
                try stage.prepare(archive: archive, signature: signature, expected: version)
            }.value
            try stage.launchInstaller(sources: sources)
            handedOff = true
            NSApp.terminate(nil)
        } catch {
            activity = nil
            _ = await alert("更新未完成", message: error.localizedDescription)
        }
    }

    private func alert(_ title: String, message: String, action: String? = nil) async -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: action ?? "好")
        if action != nil {
            alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            return await withCheckedContinuation { continuation in
                alert.beginSheetModal(for: window) { response in
                    continuation.resume(returning: response == .alertFirstButtonReturn)
                }
            }
        }
        return alert.runModal() == .alertFirstButtonReturn
    }
}

private enum UpdateError: LocalizedError {
    case access, invalidRelease, missingSignature, invalidSignature, invalidBundle, unwritableLocation, download

    var errorDescription: String? {
        switch self {
        case .access: "请确认本机 GitHub CLI 已登录拥有该私有仓库访问权限的账户。"
        case .invalidRelease: "GitHub 发布的版本信息格式不受支持。"
        case .missingSignature: "此版本缺少可校验的更新包。"
        case .invalidSignature: "更新包签名校验失败。"
        case .invalidBundle: "更新包内应用的版本、标识或签名校验失败。"
        case .unwritableLocation: "应用所在文件夹无法写入。请将应用放到可写的应用程序目录后重试。"
        case .download: "新版未完整下载。请检查网络后重试。"
        }
    }
}

private struct ReleaseVersion: Comparable, CustomStringConvertible, Sendable {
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

private struct GitHubRelease: Decodable {
    struct Asset: Decodable {
        let id: Int
        let name: String
        let size: Int
    }

    let tagName: String
    let assets: [Asset]

    func files(for version: ReleaseVersion) throws -> (archive: Asset, signature: Asset) {
        let filename = "FrameDiff-\(version)-macOS-arm64.zip"
        guard let archive = assets.first(where: { $0.name == filename }),
              let signature = assets.first(where: { $0.name == filename + ".sig" }),
              archive.id > 0, signature.id > 0, (1...150_000_000).contains(archive.size), signature.size == 64
        else { throw UpdateError.missingSignature }
        return (archive, signature)
    }
}

private final class ReleaseRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, url.scheme == "https", let host = url.host,
              host == "api.github.com" || host == "github.com" || host.hasSuffix(".githubusercontent.com")
        else { completionHandler(nil); return }
        var forwarded = request
        if host != "api.github.com" { forwarded.setValue(nil, forHTTPHeaderField: "Authorization") }
        completionHandler(forwarded)
    }
}

private struct UpdateClient {
    private let token: String?
    private let session = URLSession(configuration: .ephemeral, delegate: ReleaseRedirects(), delegateQueue: nil)
    private let endpoint = "https://api.github.com/repos/Swing233/FrameDiff/releases"

    static func make() async -> Self {
        let token = await Task.detached(priority: .utility) {
            let fm = FileManager.default
            let candidates = [fm.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/gh").path,
                              "/opt/homebrew/bin/gh", "/usr/local/bin/gh"]
            guard let path = candidates.first(where: fm.isExecutableFile(atPath:)) else { return nil as String? }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = ["auth", "token", "--hostname", "github.com"]
            var environment = ProcessInfo.processInfo.environment
            environment["GH_PROMPT_DISABLED"] = "1"
            process.environment = environment
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5, execute: timeout)
            defer { timeout.cancel() }
            let data = (try? output.fileHandleForReading.readToEnd()) ?? Data()
            process.waitUntilExit()
            let token = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard process.terminationStatus == 0, !token.isEmpty else { return nil }
            return token
        }.value
        return UpdateClient(token: token)
    }

    func finish() { session.finishTasksAndInvalidate() }

    func latest() async throws -> GitHubRelease {
        let (data, response) = try await session.data(for: request(path: "latest", accept: "application/vnd.github+json"))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw UpdateError.access }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(GitHubRelease.self, from: data)
    }

    func download(_ asset: GitHubRelease.Asset, into directory: URL) async throws -> URL {
        let (temporary, response) = try await session.download(for: request(path: "assets/\(asset.id)", accept: "application/octet-stream"))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              (try temporary.resourceValues(forKeys: [.fileSizeKey])).fileSize == asset.size else {
            throw UpdateError.download
        }
        let destination = directory.appendingPathComponent(asset.name)
        try FileManager.default.moveItem(at: temporary, to: destination)
        return destination
    }

    private func request(path: String, accept: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "\(endpoint)/\(path)")!, timeoutInterval: 30)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }
}

private struct UpdateStage: Sendable {
    private static let publicKey = "9uw2pzzFtiZHo9gqHhAJyg7PHO3IgZP2lVwiq7XD8EI="
    let directory: URL
    let installed: URL

    private var proposed: URL { directory.appendingPathComponent("Unpacked/FrameDiff.app") }
    private var helper: URL { directory.appendingPathComponent("FrameDiffUpdater") }

    init(installed: URL) throws {
        let fm = FileManager.default
        let resolved = installed.resolvingSymlinksInPath()
        guard resolved.pathExtension == "app", !resolved.path.contains("/AppTranslocation/"),
              fm.isWritableFile(atPath: resolved.deletingLastPathComponent().path) else {
            throw UpdateError.unwritableLocation
        }
        self.installed = resolved
        directory = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: resolved, create: true)
    }

    func prepare(archive: URL, signature: URL, expected: ReleaseVersion) throws {
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: Data(base64Encoded: Self.publicKey)!)
        let archiveData = try Data(contentsOf: archive, options: .mappedIfSafe)
        let signatureData = try Data(contentsOf: signature)
        guard key.isValidSignature(signatureData, for: archiveData) else { throw UpdateError.invalidSignature }

        try run("/usr/bin/ditto", ["-x", "-k", archive.path, proposed.deletingLastPathComponent().path])
        guard let bundle = Bundle(url: proposed), bundle.bundleIdentifier == "local.framediff.review",
              bundle.infoDictionary?["CFBundleShortVersionString"] as? String == expected.description else {
            throw UpdateError.invalidBundle
        }
        try run("/usr/bin/codesign", ["--verify", "--strict", "--deep", proposed.path])
        let executable = installed.appendingPathComponent("Contents/Helpers/FrameDiffUpdater")
        try FileManager.default.copyItem(at: executable, to: helper)
    }

    func launchInstaller(sources: [URL]) throws {
        let process = Process()
        process.executableURL = helper
        process.arguments = [String(ProcessInfo.processInfo.processIdentifier), installed.path, proposed.path, directory.path]
            + sources.filter(\.isFileURL).map(\.path)
        try process.run()
    }

    func cleanup() { try? FileManager.default.removeItem(at: directory) }

    private func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw UpdateError.invalidBundle }
    }
}
