import Foundation
import CryptoKit

// MARK: - ANSI

enum ANSI {
    static let reset = "\u{001B}[0m"
    static let bold = "\u{001B}[1m"
    static let red = "\u{001B}[31m"
    static let green = "\u{001B}[32m"
    static let yellow = "\u{001B}[33m"
    static let cyan = "\u{001B}[36m"
}

// MARK: - Logger

enum Log {
    static func info(_ msg: String) {
        print("\(ANSI.cyan)➜ \(msg)\(ANSI.reset)")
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

// MARK: - Installer

final class Installer {

    func install(name: String, pkg: Package) -> Bool {

        Log.info("Installing \(name)")

        guard let url = URL(string: pkg.url()) else {
            Log.error("Invalid URL")
            return false
        }

        let tmp = "/tmp/\(UUID().uuidString).\(pkg.type)"

        guard let data = try? Data(contentsOf: url) else {
            Log.error("Download failed")
            return false
        }

        try? data.write(to: URL(fileURLWithPath: tmp))

        if let expected = pkg.sha256 {
            Log.info("Verifying SHA256...")
            if sha256(file: tmp) != expected {
                Log.error("SHA mismatch")
                return false
            }
        }

        let ok: Bool

        switch pkg.type {
        case "dmg":
            ok = installDMG(tmp)
        case "zip":
            ok = shell("unzip -q -o \"\(tmp)\" -d /Applications") == 0
        case "pkg":
            ok = shell("sudo installer -pkg \"\(tmp)\" -target /") == 0
        default:
            ok = false
        }

        ok ? Log.success("Installed \(name)") : Log.error("Failed \(name)")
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

// MARK: - Fetch

func fetchPackages(from url: String) -> PackageList? {
    guard let u = URL(string: url),
          let data = try? Data(contentsOf: u),
          let decoded = try? JSONDecoder().decode(PackageList.self, from: data) else {
        Log.warn("Usando cache local")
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

        Log.success("\(packages.count) pacotes carregados")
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

    // 🔍 SEARCH COMMAND
    func search(_ query: String) {
        let q = query.lowercased()

        let results = packages.filter {
            $0.key.lowercased().contains(q) ||
            $0.value.name.lowercased().contains(q)
        }

        if results.isEmpty {
            Log.warn("Nenhum pacote encontrado para '\(query)'")
            return
        }

        print("\nResultados:\n")

        for (k, p) in results.sorted(by: { $0.key < $1.key }) {
            print("• \(ANSI.bold)\(k)\(ANSI.reset) \(p.version ?? "") - \(p.name)")
        }
    }

    func install(_ names: [String]) {

        var ok: [String] = []
        var fail: [String] = []

        for name in names {
            guard let pkg = packages[name] else {
                Log.error("Não encontrado: \(name)")
                continue
            }

            if installer.install(name: name, pkg: pkg) {
                ok.append(name)
                var db = loadInstalled()
                db[name] = pkg.version ?? "unknown"
                saveInstalled(db)
            } else {
                fail.append(name)
            }
        }

        print("\nResumo:")
        Log.success("\(ok.count) sucesso")
        ok.forEach { print("  - \($0)") }

        if !fail.isEmpty {
            Log.error("\(fail.count) falharam")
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

            Log.success("Removed \(n)")
        }
    }

    func upgradeAll() {
        install(Array(loadInstalled().keys))
    }
}

// MARK: - CLI

let pm = PackageManager()
let args = CommandLine.arguments

func help() {
    print("""
mypm

Commands:
  list
  search <term>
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

case "search":
    if args.count >= 3 {
        pm.search(args[2])
    } else {
        Log.warn("Use: search <termo>")
    }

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
