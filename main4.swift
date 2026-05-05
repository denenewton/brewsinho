import Foundation
import CryptoKit

// MARK: - ANSI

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

// MARK: - Progress

func progressBar(_ progress: Double) -> String {
    let width = 28
    let filled = Int(progress * Double(width))
    return "[\(String(repeating: "█", count: filled))\(String(repeating: "░", count: width - filled))] \(Int(progress * 100))%"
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

let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".mypm")

let sourcesFile = base.appendingPathComponent("sources.json")
let cacheFile = base.appendingPathComponent("cache.json")
let installedFile = base.appendingPathComponent("installed.json")

func ensureDirs() {
    try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
}

// MARK: - JSON

func loadJSON<T: Decodable>(_ url: URL) -> T? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(T.self, from: data)
}

func saveJSON<T: Encodable>(_ obj: T, to url: URL) {
    if let data = try? JSONEncoder().encode(obj) {
        try? data.write(to: url)
    }
}

// MARK: - Sources

func loadSources() -> [String] {
    loadJSON(sourcesFile) ?? []
}

func saveSources(_ s: [String]) {
    saveJSON(s, to: sourcesFile)
}

func addSource(_ url: String) {
    var s = loadSources()
    if !s.contains(url) {
        s.append(url)
        saveSources(s)
        Log.success("Tap adicionado")
    } else {
        Log.warn("Tap já existe")
    }
}

// MARK: - Installed

func loadInstalled() -> [String: String] {
    loadJSON(installedFile) ?? [:]
}

func saveInstalled(_ db: [String: String]) {
    saveJSON(db, to: installedFile)
}

// MARK: - SHA

func sha256(file: String) -> String? {
    guard let data = FileManager.default.contents(atPath: file) else { return nil }
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

// MARK: - Downloader

final class Downloader: NSObject, URLSessionDownloadDelegate {

    var progressHandler: ((Double) -> Void)?
    var completion: ((URL?) -> Void)?

    func download(url: URL) {
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        session.downloadTask(with: url).resume()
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

// MARK: - Installer

final class Installer {

    func install(name: String, pkg: Package) -> Bool {

        Log.step("Installing \(pkg.name)")

        guard let url = URL(string: pkg.url()) else {
            Log.error("URL inválida")
            return false
        }

        let downloader = Downloader()
        let sem = DispatchSemaphore(value: 0)

        var filePath: String?

        downloader.progressHandler = {
            print("\r\(progressBar($0))", terminator: "")
            fflush(stdout)
        }

        downloader.completion = { location in
            print("")
            guard let location else { sem.signal(); return }

            let dest = "/tmp/\(UUID().uuidString).\(pkg.type)"
            try? FileManager.default.moveItem(at: location, to: URL(fileURLWithPath: dest))
            filePath = dest
            sem.signal()
        }

        downloader.download(url: url)
        sem.wait()

        guard let file = filePath else {
            Log.error("Download falhou")
            return false
        }

        if let expected = pkg.sha256 {
            Log.step("Verificando SHA...")
            if sha256(file: file) != expected {
                Log.error("SHA inválido")
                return false
            }
            Log.success("SHA OK")
        }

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

// MARK: - Fetch

func fetchPackages(from url: String) -> PackageList? {
    Log.step("Atualizando \(url)")
    guard let u = URL(string: url),
          let data = try? Data(contentsOf: u),
          let decoded = try? JSONDecoder().decode(PackageList.self, from: data) else {
        Log.warn("Falha, usando cache")
        return loadJSON(cacheFile)
    }

    try? data.write(to: cacheFile)
    return decoded
}

// MARK: - Manager

final class PackageManager {

    private var packages: [String: Package] = [:]
    private let installer = Installer()

    init() {
        ensureDirs()

        if loadSources().isEmpty {
            addSource("https://raw.githubusercontent.com/denenewton/brewsinho/master/packages.json")
        }

        update()
    }

    func update() {
        packages.removeAll()

        for src in loadSources() {
            if let p = fetchPackages(from: src) {
                packages.merge(p.packages) { $1 }
            }
        }

        Log.success("\(packages.count) pacotes carregados")
    }

    func list() {
        let db = loadInstalled()

        for (k, p) in packages.sorted(by: { $0.key < $1.key }) {
            let status = db[k] != nil ? "✔" : "•"
            print("\(status) \(k) (\(p.version ?? "-"))")
        }
    }

    func install(_ names: [String]) {

        let group = DispatchGroup()
        let queue = DispatchQueue(label: "pm", attributes: .concurrent)

        var ok: [String] = []
        var fail: [String] = []

        for name in names {
            guard let pkg = packages[name] else {
                Log.error("Não encontrado: \(name)")
                continue
            }

            group.enter()

            queue.async {
                let result = self.installer.install(name: name, pkg: pkg)

                DispatchQueue.main.async {
                    if result {
                        ok.append(name)
                        var db = loadInstalled()
                        db[name] = pkg.version ?? "unknown"
                        saveInstalled(db)
                    } else {
                        fail.append(name)
                    }
                    group.leave()
                }
            }
        }

        group.wait()

        print("\n📊 Resultado:")
        print("\(ANSI.green)✔ \(ok.count) sucesso\(ANSI.reset)")
        ok.forEach { print("  - \($0)") }

        if !fail.isEmpty {
            print("\(ANSI.red)✖ \(fail.count) falhas\(ANSI.reset)")
            fail.forEach { print("  - \($0)") }
        }
    }

    func uninstall(_ names: [String]) {
        for n in names {
            guard let pkg = packages[n] else {
                Log.error("Não encontrado: \(n)")
                continue
            }

            shell("rm -rf \"/Applications/\(pkg.app)\"")
            pkg.uninstall?.forEach { shell("rm -rf \"\($0)\"") }

            var db = loadInstalled()
            db.removeValue(forKey: n)
            saveInstalled(db)

            Log.success("Removido \(n)")
        }
    }

    func upgradeAll() {
        install(Array(loadInstalled().keys))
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

// MARK: - CLI

let pm = PackageManager()
let args = CommandLine.arguments

func help() {
    print("""
\(ANSI.bold)mypm - package manager\(ANSI.reset)

Commands:
  list
  install <pkg...>
  uninstall <pkg...>
  upgrade-all
  update
  tap <url>
""")
}

guard args.count >= 2 else {
    help()
    exit(0)
}

switch args[1] {

case "list":
    pm.list()

case "install":
    pm.install(Array(args.dropFirst(2)))

case "uninstall":
    pm.uninstall(Array(args.dropFirst(2)))

case "upgrade-all":
    pm.upgradeAll()

case "update":
    pm.update()

case "tap":
    if args.count >= 3 {
        addSource(args[2])
    }

default:
    help()
}
