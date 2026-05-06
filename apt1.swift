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
        self.text = newText
    }

    func stop(success: Bool, message: String) {
        running = false
        let symbol = success ? "✔" : "✖"
        print("\r\(symbol) \(message)           ")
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

@discardableResult
func shellOutput(_ cmd: String) -> String? {
    let task = Process()
    let pipe = Pipe()

    task.executableURL = URL(fileURLWithPath: "/bin/zsh")
    task.arguments = ["-c", cmd]
    task.standardOutput = pipe
    task.standardError = pipe

    try? task.run()
    task.waitUntilExit()

    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    return String(data: data, encoding: .utf8)
}

func configureJava() {
    let javaHome = shellOutput("/usr/libexec/java_home -v 21")?
        .trimmingCharacters(in: .whitespacesAndNewlines)

    guard let home = javaHome, !home.isEmpty else {
        print("⚠ JAVA_HOME não encontrado")
        return
    }

    let line = "\nexport JAVA_HOME=\(home)\nexport PATH=$JAVA_HOME/bin:$PATH\n"

    let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".zshrc")

    if var content = try? String(contentsOf: file) {
        if !content.contains("JAVA_HOME") {
            content += line
            try? content.write(to: file, atomically: true, encoding: .utf8)
        }
    } else {
        try? line.write(to: file, atomically: true, encoding: .utf8)
    }

    print("✔ Java configurado: \(home)")
}

// MARK: - Java Helpers (NEW)

func javaInfo() {
    print("\n☕ Java status:")
    _ = shell("java -version")
    _ = shell("/usr/libexec/java_home 2>/dev/null || true")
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
            ui.update("Installing \(name) (downloading \(percent)%)")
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
            ui.stop(success: false, message: "Download failed \(name)")
            return false
        }

        if let expected = pkg.sha256 {
            ui.update("Installing \(name) (verifying)")
            if sha256(file: file) != expected {
                ui.stop(success: false, message: "SHA mismatch \(name)")
                return false
            }
        }

        ui.update("Installing \(name) (installing)")

        let ok: Bool

        switch pkg.type {

        case "dmg":
            ok = installDMG(file)

        case "zip":
            ok = shell("unzip -q -o \"\(file)\" -d /Applications") == 0

        case "pkg":
            ok = shell("sudo installer -pkg \"\(file)\" -target /") == 0

        // ✅ JAVA LTS SUPPORT ADDED
        // JAVA LTS SUPPORT ADDED
        case "jdk", "java-lts", "pkg-java":

            let okInstall = shell("sudo installer -pkg \"\(file)\" -target /") == 0

            if okInstall {
                ui.update("Verificando Java...")

                if isJavaInstalled() {
                    configureJava()
                    _ = shell("java -version")
                    ui.stop(success: true, message: "Java instalado com sucesso")
                    ok = true
                } else {
                    ui.stop(success: false, message: "Java não apareceu no sistema")
                    ok = false
                }
            } else {
                ui.stop(success: false, message: "Falha na instalação do Java")
                ok = false
            }

            return ok

        default:
            ok = false
        }

        if ok {
            ui.stop(success: true, message: "Installed \(name)")
        } else {
            ui.stop(success: false, message: "Failed \(name)")
        }

        return ok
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

// MARK: - Manager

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
        for (k, p) in packages.sorted(by: { $0.key < $1.key }) {
            if db[k] != nil {
                print("✔ \(k) \(p.version ?? "")")
            }
        }

        print("\nAvailable:\n")
        for (k, p) in packages.sorted(by: { $0.key < $1.key }) {
            if db[k] == nil {
                print("• \(k) \(p.version ?? "")")
            }
        }
    }

    func install(_ names: [String]) {

        var ok: [String] = []
        var fail: [String] = []

        for name in names {
            guard let pkg = packages[name] else {
                print("✖ Não encontrado: \(name)")
                continue
            }

            let result = installer.install(name: name, pkg: pkg)

            if result {
                ok.append(name)
                var db = loadInstalled()
                db[name] = pkg.version ?? "unknown"
                saveInstalled(db)
            } else {
                fail.append(name)
            }
        }

        print("\nResult:")
        print("✔ \(ok.count) success")
        ok.forEach { print("  - \($0)") }

        if !fail.isEmpty {
            print("✖ \(fail.count) failed")
            fail.forEach { print("  - \($0)") }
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

func help() {
    print("""
mypm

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

case "update":
    pm.update()

case "tap":
    if args.count >= 3 {
        addSource(args[2])
    }

default:
    help()
}
