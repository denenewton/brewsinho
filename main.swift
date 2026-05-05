import Foundation
import CryptoKit

// MARK: - ANSI Colors

enum ANSI {
    static let reset = "\u{001B}[0m"
    static let bold = "\u{001B}[1m"

    static let red = "\u{001B}[31m"
    static let green = "\u{001B}[32m"
    static let yellow = "\u{001B}[33m"
    static let blue = "\u{001B}[34m"
}

// MARK: - Logger

enum Log {
    static func step(_ msg: String) {
        print("\(ANSI.blue)➜ \(msg)\(ANSI.reset)")
    }

    static func info(_ msg: String) {
        print("  \(msg)")
    }

    static func success(_ msg: String) {
        print("\(ANSI.green)✔ \(msg)\(ANSI.reset)")
    }

    static func warn(_ msg: String) {
        print("\(ANSI.yellow)⚠ \(msg)\(ANSI.reset)")
    }

    static func error(_ msg: String) {
        print("\(ANSI.red)✖ \(msg)\(ANSI.reset)")
    }
}

// MARK: - Progress Bar

func progressBar(_ progress: Double) -> String {
    let width = 30
    let filled = Int(progress * Double(width))
    let empty = width - filled

    let bar = String(repeating: "█", count: filled) +
              String(repeating: "░", count: empty)

    return "[\(bar)] \(Int(progress * 100))%"
}

// MARK: - Spinner

final class Spinner {
    private let frames = ["⠋","⠙","⠹","⠸","⠼","⠴","⠦","⠧","⠇","⠏"]
    private var running = false

    func start(_ text: String) {
        running = true
        DispatchQueue.global().async {
            var i = 0
            while self.running {
                print("\r\(self.frames[i % self.frames.count]) \(text)", terminator: "")
                fflush(stdout)
                usleep(100_000)
                i += 1
            }
        }
    }

    func stop() {
        running = false
        print("\r", terminator: "")
    }
}

// MARK: - Models

struct PackageList: Codable {
    let packages: [String: Package]
}

struct Package: Codable {
    let name: String
    let version: String?
    let intel: String
    let arm: String
    let type: String
    let app: String
    let sha256: String?
    let uninstall: [String]?

    func url() -> String {
        ProcessInfo.processInfo.isAppleSilicon ? arm : intel
    }
}

// MARK: - Arch

extension ProcessInfo {
    var isAppleSilicon: Bool {
        var sysinfo = utsname()
        uname(&sysinfo)
        let arch = withUnsafePointer(to: &sysinfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(cString: $0)
            }
        }
        return arch.contains("arm")
    }
}

// MARK: - Paths

let base = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".mypm")

let installedFile = base.appendingPathComponent("installed.json")

func ensureDirs() {
    try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
}

// MARK: - SHA

func sha256(file: String) -> String? {
    guard let data = FileManager.default.contents(atPath: file) else { return nil }
    let hash = SHA256.hash(data: data)
    return hash.map { String(format: "%02x", $0) }.joined()
}

// MARK: - Downloader (REAL progress)

final class Downloader: NSObject, URLSessionDownloadDelegate {

    private var progressHandler: ((Double) -> Void)?
    private var completion: ((URL?) -> Void)?

    func download(url: URL,
                  progress: @escaping (Double) -> Void,
                  completion: @escaping (URL?) -> Void) {

        self.progressHandler = progress
        self.completion = completion

        let session = URLSession(configuration: .default,
                                 delegate: self,
                                 delegateQueue: nil)

        let task = session.downloadTask(with: url)
        task.resume()
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {

        let p = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        progressHandler?(p)
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        completion?(location)
    }
}

// MARK: - Installer Core

final class Installer {

    func install(pkg: Package, name: String) -> Bool {

        Log.step("Installing \(pkg.name)")

        guard let url = URL(string: pkg.url()) else {
            Log.error("Invalid URL")
            return false
        }

        let downloader = Downloader()
        let sem = DispatchSemaphore(value: 0)

        var tmpPath: String?

        downloader.download(url: url, progress: { p in
            print("\r\(progressBar(p))", terminator: "")
            fflush(stdout)
        }, completion: { location in
            print("")
            guard let location else {
                sem.signal()
                return
            }

            let dest = "/tmp/\(UUID().uuidString).\(pkg.type)"

            try? FileManager.default.moveItem(at: location,
                                             to: URL(fileURLWithPath: dest))

            tmpPath = dest
            sem.signal()
        })

        sem.wait()

        guard let file = tmpPath else {
            Log.error("Download failed")
            return false
        }

        // SHA
        if let expected = pkg.sha256 {
            Log.step("Verifying SHA256")
            if sha256(file: file) != expected {
                Log.error("SHA mismatch")
                return false
            }
            Log.success("SHA OK")
        }

        // Install
        switch pkg.type {

        case "dmg":
            return installDMG(file)

        case "zip":
            return shell("unzip -q -o \"\(file)\" -d /Applications") == 0

        case "pkg":
            return shell("sudo installer -pkg \"\(file)\" -target /") == 0

        default:
            return false
        }
    }

    private func installDMG(_ path: String) -> Bool {

        let mount = "/Volumes/mypm_\(UUID().uuidString)"

        guard shell("hdiutil attach \"\(path)\" -mountpoint \"\(mount)\" -nobrowse -quiet") == 0 else {
            return false
        }

        defer { shell("hdiutil detach \"\(mount)\" -quiet") }

        guard let files = try? FileManager.default.contentsOfDirectory(atPath: mount),
              let app = files.first(where: { $0.hasSuffix(".app") }) else {
            return false
        }

        return shell("cp -R \"\(mount)/\(app)\" /Applications") == 0
    }
}

// MARK: - Shell

@discardableResult
func shell(_ cmd: String) -> Int32 {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    task.arguments = ["sh", "-c", cmd]
    try? task.run()
    task.waitUntilExit()
    return task.terminationStatus
}

// MARK: - Manager

final class PackageManager {

    private let installer = Installer()

    func installParallel(_ pkgs: [String: Package]) {

        let group = DispatchGroup()
        let queue = DispatchQueue(label: "pm", attributes: .concurrent)

        var success: [String] = []
        var fail: [String] = []

        for (name, pkg) in pkgs {
            group.enter()

            queue.async {
                let ok = self.installer.install(pkg: pkg, name: name)

                DispatchQueue.main.async {
                    if ok {
                        success.append(name)
                    } else {
                        fail.append(name)
                    }
                    group.leave()
                }
            }
        }

        group.wait()

        print("\n📊 Result:")
        print("\(ANSI.green)✔ Success: \(success.count)\(ANSI.reset)")
        success.forEach { print("  - \($0)") }

        if !fail.isEmpty {
            print("\(ANSI.red)✖ Failed: \(fail.count)\(ANSI.reset)")
            fail.forEach { print("  - \($0)") }
        }
    }
}
