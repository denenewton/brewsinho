import Foundation
import CryptoKit

// MARK: - ANSI

enum ANSI {
    static let reset = "\u{001B}[0m"
    static let bold = "\u{001B}[1m"
    static let red = "\u{001B}[31m"
    static let green = "\u{001B}[32m"
    static let yellow = "\u{001B}[33m"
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
        print("✔ Tap adicionado")
    } else {
        print("⚠ Tap já existe")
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

// MARK: - Shell

@discardableResult
func shell(_ cmd: String) -> Int32 {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/zsh")
    task.arguments = ["-c", cmd]
    try? task.run()
    task.waitUntilExit()
    return task.terminationStatus
}

@discardableResult
func shellFull(_ cmd: String) -> (Int32, String) {
    let task = Process()
    let pipe = Pipe()

    task.executableURL = URL(fileURLWithPath: "/bin/zsh")
    task.arguments = ["-c", cmd]
    task.standardOutput = pipe
    task.standardError = pipe

    try? task.run()
    task.waitUntilExit()

    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    let output = String(data: data, encoding: .utf8) ?? ""

    return (task.terminationStatus, output)
}

// MARK: - PKG Installer FIX (CORE)

func installPKG(_ file: String, name: String) -> Bool {

    print("📦 Installing PKG: \(name)")

    guard FileManager.default.fileExists(atPath: file) else {
        print("✖ File not found")
        return false
    }

    let (code, output) = shellFull("sudo installer -pkg \"\(file)\" -target /")

    print(output)

    if code != 0 {
        print("✖ installer failed: \(code)")
        return false
    }

    // verify system receipt (best effort)
    let (_, receipts) = shellFull("pkgutil --pkgs")

    if receipts.lowercased().contains(name.lowercased()) {
        print("✔ Receipt detected")
        return true
    }

    // fallback verification
    let (_, apps) = shellFull("ls /Applications")

    if apps.lowercased().contains(name.lowercased()) {
        print("✔ Installed (Applications check)")
        return true
    }

    print("⚠ Installed but not verifiable")
    return true
}

// MARK: - Spinner UI

final class LiveUI {
    private let frames = ["⠋","⠙","⠹","⠸","⠼","⠴","⠦","⠧","⠇","⠏"]
    private var i = 0
    private var running = false
    private var text = ""

    func start(_ initial: String) {
        text = initial
        running = true

        DispatchQueue.global().async {
            while self.running {
                let frame = self.frames[self.i % self.frames.count]
                print("\r\(frame) \(self.text)", terminator: "")
                fflush(stdout)
                usleep(100_000)
                self.i += 1
            }
        }
    }

    func update(_ newText: String) {
        text = newText
    }

    func stop(success: Bool, message: String) {
        running = false
        let symbol = success ? "✔" : "✖"
        print("\r\(symbol) \(message)           ")
    }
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

    func isJavaInstalled() -> Bool {
        let path = "/Library/Java/JavaVirtualMachines"
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: path) else {
            return false
        }
        return items.contains { $0.contains("jdk") || $0.contains("temurin") }
    }

    func install(name: String, pkg: Package) -> Bool {

        let ui = LiveUI()
        ui.start("Installing \(name)")

        guard let url = URL(string: pkg.url()) else {
            ui.stop(success: false, message: "Invalid URL")
            return false
        }

        let downloader = Downloader()
        let sem = DispatchSemaphore(value: 0)

        var filePath: String?

        downloader.progressHandler = { progress in
            let percent = Int(progress * 100)
            ui.update("Installing \(name) (\(percent)%)")
        }

        downloader.completion = { location in
            guard let location else {
                sem.signal()
                return
            }

            let dest = "/tmp/\(UUID().uuidString).\(pkg.type)"
            try? FileManager.default.moveItem(at: location, to: URL(fileURLWithPath: dest))
            filePath = dest
            sem.signal()
        }

        downloader.download(url: url)
        sem.wait()

        guard let file = filePath else {
            ui.stop(success: false, message: "Download failed")
            return false
        }

        ui.update("Installing \(name)")

        var ok = false

        switch pkg.type {

        case "pkg":
            ok = installPKG(file, name: name)

        case "dmg":
            ok = shell("hdiutil attach \"\(file)\" -nobrowse -quiet") == 0

        case "zip":
            ok = shell("unzip -q -o \"\(file)\" -d /Applications") == 0

        case "jdk", "java-lts":
            ok = installPKG(file, name: name)

            if ok && isJavaInstalled() {
                shell("java -version")
                ui.stop(success: true, message: "Java instalado")
                return true
            }

        default:
            ok = false
        }

        ui.stop(success: ok, message: ok ? "Installed \(name)" : "Failed \(name)")
        return ok
    }
}

// MARK: - Manager (unchanged)

final class PackageManager {

    private var packages: [String: Package] = [:]
    private let installer = Installer()

    init() {
        ensureDirs()

        if loadSources().isEmpty {
            addSource("https://raw.githubusercontent.com/denenewton/brewsinho/refs/heads/master/package.json")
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

        print("✔ \(packages.count) pacotes carregados")
    }

    func list() {
        let db = loadInstalled()

        print("\nInstalled:\n")
        for (k, _) in packages {
            if db[k] != nil {
                print("✔ \(k)")
            }
        }

        print("\nAvailable:\n")
        for (k, _) in packages {
            if db[k] == nil {
                print("• \(k)")
            }
        }
    }

    func install(_ names: [String]) {

        for name in names {
            guard let pkg = packages[name] else {
                print("✖ Não encontrado: \(name)")
                continue
            }

            let ok = installer.install(name: name, pkg: pkg)

            if ok {
                var db = loadInstalled()
                db[name] = pkg.version ?? "unknown"
                saveInstalled(db)
            }
        }
    }
}

// MARK: - Fetch

func fetchPackages(from url: String) -> PackageList? {
    guard let u = URL(string: url),
          let data = try? Data(contentsOf: u),
          let decoded = try? JSONDecoder().decode(PackageList.self, from: data) else {
        return loadJSON(cacheFile)
    }

    try? data.write(to: cacheFile)
    return decoded
}

// MARK: - CLI

let pm = PackageManager()
let args = CommandLine.arguments

guard args.count >= 2 else {
    print("list | install | update | tap")
    exit(0)
}

switch args[1] {

case "list":
    pm.list()

case "install":
    pm.install(Array(args.dropFirst(2)))

case "tap":
    if args.count > 2 {
        addSource(args[2])
    }

default:
    print("unknown command")
}
