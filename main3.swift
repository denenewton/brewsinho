import Foundation
import CryptoKit

// MARK: - Logger

enum Log {
    static func step(_ msg: String) { print("🔹 \(msg)") }
    static func info(_ msg: String) { print("ℹ️ \(msg)") }
    static func success(_ msg: String) { print("✅ \(msg)") }
    static func warn(_ msg: String) { print("⚠️ \(msg)") }
    static func error(_ msg: String) { print("❌ \(msg)") }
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

// MARK: - System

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

let home = FileManager.default.homeDirectoryForCurrentUser
let base = home.appendingPathComponent(".mypm")

let sourcesFile = base.appendingPathComponent("sources.json")
let cacheFile = base.appendingPathComponent("cache.json")
let installedFile = base.appendingPathComponent("installed.json")

func ensureDirs() {
    try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
}

// MARK: - Errors

enum PMError: Error {
    case invalidURL
    case downloadFailed
    case shaMismatch
    case installFailed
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

// MARK: - URL Normalize

func normalizeGitHubURL(_ url: String) -> String {
    var fixed = url

    if fixed.contains("github.com") {
        fixed = fixed
            .replacingOccurrences(of: "github.com", with: "raw.githubusercontent.com")
            .replacingOccurrences(of: "/blob/", with: "/")
            .replacingOccurrences(of: "/refs/heads/", with: "/")
    }

    if fixed.hasSuffix("package.json") {
        fixed = fixed.replacingOccurrences(of: "package.json", with: "packages.json")
    }

    return fixed
}

// MARK: - Sources

func loadSources() -> [String] {
    loadJSON(sourcesFile) ?? []
}

func saveSources(_ sources: [String]) {
    saveJSON(sources, to: sourcesFile)
}

func addSource(_ url: String) {
    let fixed = normalizeGitHubURL(url)

    var sources = loadSources()
    if !sources.contains(fixed) {
        sources.append(fixed)
        saveSources(sources)
        Log.success("Tap adicionado: \(fixed)")
    } else {
        Log.warn("Tap já existe")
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

func downloadFile(url: String, to path: String) throws {
    guard let u = URL(string: url) else { throw PMError.invalidURL }

    let sem = DispatchSemaphore(value: 0)
    var ok = false

    let start = Date()

    let task = URLSession.shared.downloadTask(with: u) { tmp, _, err in
        defer { sem.signal() }
        guard err == nil, let tmp else { return }

        do {
            try FileManager.default.moveItem(at: tmp, to: URL(fileURLWithPath: path))
            ok = true
        } catch {
            ok = false
        }
    }

    Log.step("Baixando...")
    task.resume()

    while task.state == .running {
        let p = Int(task.progress.fractionCompleted * 100)
        let elapsed = Date().timeIntervalSince(start)
        let speed = task.countOfBytesReceived > 0
            ? Double(task.countOfBytesReceived) / elapsed / 1024
            : 0

        print("\r⬇️ \(p)% (\(Int(speed)) KB/s)", terminator: "")
        fflush(stdout)
        usleep(200_000)
    }

    sem.wait()
    print("")

    if !ok { throw PMError.downloadFailed }

    Log.success("Download concluído")
}

// MARK: - SHA256

func sha256(file: String) -> String? {
    guard let data = FileManager.default.contents(atPath: file) else { return nil }
    let hash = SHA256.hash(data: data)
    return hash.map { String(format: "%02x", $0) }.joined()
}

// MARK: - Fetch

func fetchPackages(from src: String) -> PackageList? {
    if src.starts(with: "http") {
        return fetchRemote(src)
    } else {
        return loadJSON(URL(fileURLWithPath: src))
    }
}

func fetchRemote(_ url: String) -> PackageList? {
    Log.step("Atualizando: \(url)")

    guard let u = URL(string: url) else {
        Log.error("URL inválida")
        return loadJSON(cacheFile)
    }

    do {
        let data = try Data(contentsOf: u)

        if let txt = String(data: data, encoding: .utf8),
           txt.contains("<html") {
            Log.error("Recebeu HTML (URL errada)")
            return loadJSON(cacheFile)
        }

        let decoded = try JSONDecoder().decode(PackageList.self, from: data)
        try? data.write(to: cacheFile)

        Log.success("Atualizado")
        return decoded

    } catch {
        Log.warn("Falha: \(error.localizedDescription)")
        Log.info("Usando cache")
        return loadJSON(cacheFile)
    }
}

// MARK: - DMG

func installDMG(_ path: String) throws {
    let mount = "/Volumes/mypm_\(UUID().uuidString)"

    Log.step("Montando DMG...")

    guard shell("hdiutil attach \"\(path)\" -mountpoint \"\(mount)\" -nobrowse -quiet") == 0 else {
        throw PMError.installFailed
    }

    defer { shell("hdiutil detach \"\(mount)\" -quiet") }

    guard let files = try? FileManager.default.contentsOfDirectory(atPath: mount),
          let app = files.first(where: { $0.hasSuffix(".app") }) else {
        throw PMError.installFailed
    }

    Log.step("Copiando app para /Applications...")
    guard shell("cp -R \"\(mount)/\(app)\" /Applications") == 0 else {
        throw PMError.installFailed
    }
}

// MARK: - Manager

final class PackageManager {

    private var packages: [String: Package] = [:]

    init() {
        ensureDirs()

        if loadSources().isEmpty {
            Log.step("Adicionando source padrão...")
            addSource("https://raw.githubusercontent.com/denenewton/brewsinho/refs/heads/master/package.json")
        }

        loadAll()
    }

    private func loadAll() {
        packages.removeAll()

        for src in loadSources() {
            if let result = fetchPackages(from: src) {
                packages.merge(result.packages) { $1 }
            }
        }

        Log.info("\(packages.count) pacotes disponíveis")
    }

    func list() {
        let db = loadInstalled()

        print("\n📦 Pacotes:\n")

        for (k, pkg) in packages.sorted(by: { $0.key < $1.key }) {
            let installed = db[k] != nil
            let icon = installed ? "✔" : "•"

            print("\(icon) \(k)")
            print("   Nome: \(pkg.name)")
            print("   Versão: \(pkg.version ?? "-")")
            print("   Status: \(installed ? "Instalado" : "Não instalado")\n")
        }
    }

    func install(_ names: [String]) {

        var successList: [String] = []
        var failList: [String] = []

        for name in names {
            guard let pkg = packages[name] else {
                Log.error("Não encontrado: \(name)")
                failList.append(name)
                continue
            }

            do {
                Log.step("Instalando \(pkg.name)")
                Log.info("Versão: \(pkg.version ?? "latest")")
                Log.info("Tipo: \(pkg.type)")

                let temp = "/tmp/\(UUID().uuidString).\(pkg.type)"

                try downloadFile(url: pkg.url(), to: temp)

                if let expected = pkg.sha256 {
                    Log.step("Verificando SHA256...")

                    if let actual = sha256(file: temp), expected != actual {
                        throw PMError.shaMismatch
                    }

                    Log.success("SHA256 OK")
                }

                switch pkg.type {

                case "zip":
                    Log.step("Extraindo ZIP...")
                    shell("unzip -q -o \"\(temp)\" -d /Applications")

                case "dmg":
                    try installDMG(temp)

                case "pkg":
                    Log.step("Executando PKG...")
                    shell("sudo installer -pkg \"\(temp)\" -target /")

                default:
                    throw PMError.installFailed
                }

                var db = loadInstalled()
                db[name] = pkg.version ?? "unknown"
                saveInstalled(db)

                try? FileManager.default.removeItem(atPath: temp)

                Log.success("\(name) instalado")
                successList.append(name)

            } catch {
                Log.error("Falha ao instalar \(name)")
                failList.append(name)
            }
        }

        print("\n📊 Resultado:")
        print("✅ Sucesso: \(successList.count)")
        successList.forEach { print("  - \($0)") }

        if !failList.isEmpty {
            print("❌ Falhas: \(failList.count)")
            failList.forEach { print("  - \($0)") }
        }
    }

    func uninstall(_ names: [String]) {
        for name in names {
            guard let pkg = packages[name] else {
                Log.error("Não encontrado: \(name)")
                continue
            }

            Log.step("Removendo \(name)")

            shell("rm -rf \"/Applications/\(pkg.app)\"")
            pkg.uninstall?.forEach { shell("rm -rf \"\($0)\"") }

            var db = loadInstalled()
            db.removeValue(forKey: name)
            saveInstalled(db)

            Log.success("Removido")
        }
    }

    func upgradeAll() {
        Log.step("Atualizando pacotes instalados...")
        install(Array(loadInstalled().keys))
    }

    func update() {
        Log.step("Atualizando fontes...")
        loadAll()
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
  install <pkg...>
  uninstall <pkg...>
  upgrade-all
  update
""")
    exit(0)
}

switch args[1] {

case "tap":
    guard args.count >= 3 else { exit(1) }
    addSource(args[2])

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

default:
    Log.error("Comando inválido")
}
