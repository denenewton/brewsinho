import Foundation
import CryptoKit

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

    func downloadURL() -> String {
        let arch = ProcessInfo.processInfo.machineHardwareName
        return arch.contains("arm") ? arm : intel
    }
}

// MARK: - System Info

extension ProcessInfo {
    var machineHardwareName: String {
        var sysinfo = utsname()
        uname(&sysinfo)
        return withUnsafePointer(to: &sysinfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(cString: $0)
            }
        }
    }
}

// MARK: - Paths

let home = FileManager.default.homeDirectoryForCurrentUser
let baseDir = home.appendingPathComponent(".mypm")

let sourcesFile = baseDir.appendingPathComponent("sources.json")
let cacheFile = baseDir.appendingPathComponent("cache.json")
let installedFile = baseDir.appendingPathComponent("installed.json")

func ensureDirs() {
    try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
}

// MARK: - Shell

@discardableResult
func shell(_ command: String) -> Int32 {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    task.arguments = ["sh", "-c", command]

    do {
        try task.run()
        task.waitUntilExit()
        return task.terminationStatus
    } catch {
        print("❌ Erro shell")
        return -1
    }
}

// MARK: - JSON Helpers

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

func saveSources(_ sources: [String]) {
    saveJSON(sources, to: sourcesFile)
}

func addSource(_ url: String) {
    var sources = loadSources()
    if !sources.contains(url) {
        sources.append(url)
        saveSources(sources)
        print("✅ Tap adicionado")
    }
}

// MARK: - Installed DB

func loadInstalled() -> [String: String] {
    loadJSON(installedFile) ?? [:]
}

func saveInstalled(_ db: [String: String]) {
    saveJSON(db, to: installedFile)
}

// MARK: - Download

func downloadFile(url: String, to path: String) -> Bool {
    let semaphore = DispatchSemaphore(value: 0)

    let task = URLSession.shared.downloadTask(with: URL(string: url)!) { tempURL, _, _ in
        if let tempURL = tempURL {
            try? FileManager.default.moveItem(at: tempURL, to: URL(fileURLWithPath: path))
        }
        semaphore.signal()
    }

    task.resume()

    while task.state == .running {
        let progress = task.progress.fractionCompleted * 100
        print("\r⬇️ \(Int(progress))%", terminator: "")
        fflush(stdout)
        usleep(200_000)
    }

    semaphore.wait()
    print("")
    return true
}

// MARK: - SHA256

func sha256(file: String) -> String? {
    guard let data = FileManager.default.contents(atPath: file) else { return nil }
    let hash = SHA256.hash(data: data)
    return hash.map { String(format: "%02x", $0) }.joined()
}

// MARK: - Fetch Packages

func fetchPackages(from source: String) -> PackageList? {
    if source.starts(with: "http") {
        return fetchRemote(source)
    } else {
        return loadJSON(URL(fileURLWithPath: source))
    }
}

func fetchRemote(_ url: String) -> PackageList? {
    print("🌐 Atualizando \(url)")

    guard let data = try? Data(contentsOf: URL(string: url)!) else {
        print("⚠️ Falha remota, usando cache")
        return loadJSON(cacheFile)
    }

    try? data.write(to: cacheFile)

    return try? JSONDecoder().decode(PackageList.self, from: data)
}

// MARK: - Package Manager

final class PackageManager {

    private var packages: [String: Package] = [:]

    init() {
        ensureDirs()
        loadAllSources()
    }

    private func loadAllSources() {
        let sources = loadSources()

        if sources.isEmpty {
            print("⚠️ Nenhum tap configurado")
        }

        for src in sources {
            if let result = fetchPackages(from: src) {
                packages.merge(result.packages) { $1 }
            }
        }

        print("📦 \(packages.count) pacotes disponíveis")
    }

    private func isInstalled(_ name: String) -> Bool {
        let db = loadInstalled()
        return db[name] != nil
    }

    // MARK: - Commands

    func list() {
        let db = loadInstalled()

        for (key, pkg) in packages {
            let status = db[key] != nil ? "✔" : "❌"
            print("\(status) \(key) (\(pkg.version ?? "-"))")
        }
    }

    func install(_ name: String) {
        guard let pkg = packages[name] else {
            print("❌ Pacote não encontrado")
            return
        }

        let db = loadInstalled()

        if let installedVersion = db[name],
           installedVersion == pkg.version {
            print("⚠️ Já atualizado")
            return
        }

        let temp = "/tmp/\(UUID().uuidString).\(pkg.type)"

        print("⬇️ \(pkg.name)...")
        downloadFile(url: pkg.downloadURL(), to: temp)

        if let expected = pkg.sha256,
           let actual = sha256(file: temp),
           expected != actual {
            print("❌ SHA256 inválido")
            return
        }

        switch pkg.type {
        case "zip":
            shell("unzip -q -o \"\(temp)\" -d /Applications")

        case "dmg":
            shell("hdiutil attach \"\(temp)\" -nobrowse -quiet")
            shell("cp -R /Volumes/*/*.app /Applications")
            shell("hdiutil detach /Volumes/* -quiet")

        case "pkg":
            shell("sudo installer -pkg \"\(temp)\" -target /")

        default:
            print("❌ Tipo inválido")
        }

        var newDB = db
        newDB[name] = pkg.version ?? "unknown"
        saveInstalled(newDB)

        shell("rm \"\(temp)\"")

        print("✅ Instalado")
    }

    func uninstall(_ name: String) {
        guard let pkg = packages[name] else { return }

        shell("rm -rf \"/Applications/\(pkg.app)\"")

        pkg.uninstall?.forEach {
            shell("rm -rf \"\($0)\"")
        }

        var db = loadInstalled()
        db.removeValue(forKey: name)
        saveInstalled(db)

        print("🗑 Removido")
    }

    func upgrade(_ name: String) {
        uninstall(name)
        install(name)
    }

    func upgradeAll() {
        let db = loadInstalled()
        for key in db.keys {
            upgrade(key)
        }
    }

    func update() {
        loadAllSources()
    }
}

// MARK: - CLI

let pm = PackageManager()
let args = CommandLine.arguments

guard args.count >= 2 else {
    print("""
Uso:
  tap <url>
  list
  install <pkg>
  uninstall <pkg>
  upgrade <pkg>
  upgrade-all
  update
""")
    exit(0)
}

switch args[1] {

case "tap":
    addSource(args[2])

case "list":
    pm.list()

case "install":
    pm.install(args[2])

case "uninstall":
    pm.uninstall(args[2])

case "upgrade":
    pm.upgrade(args[2])

case "upgrade-all":
    pm.upgradeAll()

case "update":
    pm.update()

default:
    print("❌ Comando inválido")
}
