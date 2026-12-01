import AppKit
import Darwin
import Foundation

func relaunch(_ target: String, sources: [String]) -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    process.arguments = ["-n", "-a", target] + sources
    do {
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    } catch {
        return false
    }
}

func showFailure(_ message: String) {
    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)
    application.activate()
    let alert = NSAlert()
    alert.messageText = "FrameDiff 更新未完成"
    alert.informativeText = message
    alert.addButton(withTitle: "好")
    alert.runModal()
}

let args = CommandLine.arguments
guard args.count >= 5, let oldPid = pid_t(args[1]), oldPid > 1 else { exit(2) }
let installed = args[2]
let staged = args[3]
let directory = args[4]
let sources = Array(args.dropFirst(5))

for _ in 0..<150 where kill(oldPid, 0) == 0 { Thread.sleep(forTimeInterval: 0.1) }
guard kill(oldPid, 0) != 0, errno == ESRCH else {
    showFailure("旧版仍在运行。请退出后重试。")
    exit(1)
}

guard renamex_np(installed, staged, UInt32(RENAME_SWAP)) == 0 else {
    _ = relaunch(installed, sources: sources)
    showFailure("无法替换应用。请检查安装文件夹的权限。")
    exit(1)
}
guard relaunch(installed, sources: sources) else {
    if renamex_np(installed, staged, UInt32(RENAME_SWAP)) == 0 {
        _ = relaunch(installed, sources: sources)
        showFailure("新版未能启动，已恢复旧版。")
    } else {
        showFailure("新版未能启动。旧版副本位于 \(staged)。")
    }
    exit(1)
}
try? FileManager.default.removeItem(atPath: directory)
