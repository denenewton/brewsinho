import Foundation

// MARK: - Models

struct PackageList: Codable {
    let packages: [String: Package]
}

struct Package: Codable {
    let name: String
    let intel: String
    let arm: String
    let type: String
    let app: String
    let uninstall: [String]?

    func downloadURL() -> String {
        #if arch(arm64)
        return arm
        #else
        return intel
        #endif
    }
}

// MARK: - Utils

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
        print("❌ Erro ao executar: \(command)")
        return -1
    }
}

func expand(_ path: String) -> String {
    return NSString(string: path).expandingTildeInPath
}

func fetchPackages(path: String) -> PackageList? {
    let url = URL(fileURLWithPath: path)

    do {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(PackageList.self, from: data)
    } catch {
        print("❌ Erro JSON:", error)
        return nil
    }
}

// MARK: - Package Manager

final class PackageManager {

    private let source = "packages.json"
    private var packages: [String: Package] = [:]

    init() {
        load()
    }

    private func load() {
        guard let result = fetchPackages(path: source) else {
            fatalError("❌ Não carregou packages.json")
        }

        packages = result.packages
        print("✅ \(packages.count) pacotes carregados")
    }

    // MARK: - Status

    private func isInstalled(_ pkg: Package) -> Bool {
        let path = "/Applications/\(pkg.app)"
        return FileManager.default.fileExists(atPath: path)
    }

    // MARK: - List

    func list() {
        print("\n📦 Pacotes:\n")

        for (key, pkg) in packages {
            let status = isInstalled(pkg) ? "✔" : "❌"
            print(" \(status) \(key) → \(pkg.name)")
        }
    }

    // MARK: - Install

    func install(_ name: String) {
        guard let pkg = packages[name] else {
            print("❌ Pacote não encontrado")
            return
        }

        if isInstalled(pkg) {
            print("⚠️ \(pkg.name) já está instalado")
            return
        }

        let temp = "/tmp/\(UUID().uuidString).\(pkg.type)"

        print("⬇️ Baixando \(pkg.name)...")

        guard shell("curl -L \(pkg.downloadURL()) -o \"\(temp)\"") == 0 else {
            print("❌ Falha no download")
            return
        }

        switch pkg.type {
        case "zip":
            installZIP(temp)

        case "dmg":
            installDMG(temp)

        case "pkg":
            installPKG(pkg, temp)

        default:
            print("❌ Tipo não suportado")
        }

        shell("rm \"\(temp)\"")
    }

    // MARK: - ZIP

    private func installZIP(_ path: String) {
        print("📦 Extraindo ZIP...")
        shell("unzip -q -o \"\(path)\" -d /Applications")
        print("✅ Instalado")
    }

    // MARK: - DMG

    private func installDMG(_ path: String) {
        print("💿 Montando DMG...")

        let pipe = Pipe()
        let task = Process()

        task.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        task.arguments = ["attach", path, "-nobrowse"]
        task.standardOutput = pipe

        do {
            try task.run()
        } catch {
            print("❌ Falha ao montar DMG")
            return
        }

        task.waitUntilExit()

        let output = String(
            data: pipe.fileHandleForReading.readDataToEndOfFile(),
            encoding: .utf8
        ) ?? ""

        guard let mountLine = output.split(separator: "\n").last else {
            print("❌ Não conseguiu montar")
            return
        }

        let volume = mountLine.split(separator: "\t").last.map(String.init) ?? ""

        print("📂 Volume montado: \(volume)")

        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: volume),
              let app = contents.first(where: { $0.hasSuffix(".app") }) else {
            print("❌ Nenhum .app encontrado")
            return
        }

        let source = "\(volume)/\(app)"

        print("📦 Copiando \(app)...")
        shell("cp -R \"\(source)\" /Applications")

        print("🔌 Desmontando...")
        shell("hdiutil detach \"\(volume)\" -quiet")

        print("✅ Instalado")
    }

    // MARK: - PKG

    private func installPKG(_ pkg: Package, _ path: String) {
        print("📦 Instalando PKG (sudo necessário)...")
        shell("sudo installer -pkg \"\(path)\" -target /")
        print("✅ \(pkg.name) instalado")
    }

    // MARK: - Uninstall

    func uninstall(_ name: String) {
        guard let pkg = packages[name] else {
            print("❌ Pacote não encontrado")
            return
        }

        switch pkg.type {
        case "zip", "dmg":
            uninstallApp(pkg)

        case "pkg":
            uninstallPKG(pkg)

        default:
            print("⚠️ Tipo não suportado")
        }
    }

    private func uninstallApp(_ pkg: Package) {
        let appPath = "/Applications/\(pkg.app)"

        if FileManager.default.fileExists(atPath: appPath) {
            print("🗑 Removendo \(pkg.app)...")
            shell("rm -rf \"\(appPath)\"")
        } else {
            print("⚠️ App não encontrado")
        }

        pkg.uninstall?.forEach {
            let path = expand($0)
            shell("rm -rf \"\(path)\"")
        }

        print("✅ Removido")
    }

    private func uninstallPKG(_ pkg: Package) {
        print("⚠️ Removendo arquivos do PKG...")

        pkg.uninstall?.forEach {
            let path = expand($0)
            shell("sudo rm -rf \"\(path)\"")
        }

        print("⚠️ Remoção parcial (PKG)")
    }
}

// MARK: - CLI

let manager = PackageManager()
let args = CommandLine.arguments

guard args.count >= 2 else {
    print("""
Uso:
  list
  install <pkg>
  uninstall <pkg>
""")
    exit(0)
}

switch args[1] {

case "list":
    manager.list()

case "install":
    guard args.count >= 3 else {
        print("❌ Informe o pacote")
        exit(1)
    }
    manager.install(args[2])

case "uninstall":
    guard args.count >= 3 else {
        print("❌ Informe o pacote")
        exit(1)
    }
    manager.uninstall(args[2])

default:
    print("❌ Comando inválido")
}
