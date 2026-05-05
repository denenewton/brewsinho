import Foundation

// MARK: - Errors

enum BrewError: Error {
    case installFailed
}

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
        print("❌ \(command)")
        return -1
    }
}

func fetchPackages(from urlString: String) -> PackageList? {
    guard let url = URL(string: urlString) else { return nil }

    do {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(PackageList.self, from: data)
    } catch {
        print("❌ JSON:", error)
        return nil
    }
}

// MARK: - Package Manager

final class PackageManager {

    let sourceURL = "file://\(FileManager.default.currentDirectoryPath)/packages.json"
    var packages: [String: Package] = [:]

    init() {
        loadPackages()
    }

    func loadPackages() {
        guard let result = fetchPackages(from: sourceURL) else {
            print("❌ Falha ao carregar")
            return
        }

        packages = result.packages
        print("✅ \(packages.count) pacotes")
    }

    func list() {
        for (key, pkg) in packages {
            print("• \(key) → \(pkg.name)")
        }
    }

    func install(_ name: String) {
        guard let pkg = packages[name] else {
            print("❌ Não encontrado")
            return
        }

        let tempPath = "/tmp/\(name).\(pkg.type)"

        print("⬇️ \(pkg.name)")
        shell("curl -L \(pkg.downloadURL()) -o \(tempPath)")

        switch pkg.type {
        case "zip":
            installZIP(tempPath)

        case "dmg":
            installDMG(tempPath)

        case "pkg":
            installPKG(pkg, tempPath)

        default:
            print("❌ Tipo inválido")
        }
    }

    // MARK: Installers

    private func installZIP(_ path: String) {
        shell("unzip -q -o \(path) -d /Applications")
        shell("rm \(path)")
        print("✅ ZIP instalado")
    }

    private func installDMG(_ path: String) {
        shell("hdiutil attach \(path) -nobrowse")
        shell("cp -R /Volumes/*/*.app /Applications")
        shell("hdiutil detach /Volumes/*")
        shell("rm \(path)")
        print("✅ DMG instalado")
    }

    private func installPKG(_ pkg: Package, _ path: String) {
        shell("sudo installer -pkg \"\(path)\" -target /")
        shell("rm \(path)")
        print("✅ \(pkg.name)")
    }

    // MARK: Uninstall

    func uninstall(_ name: String) {
        guard let pkg = packages[name] else {
            print("❌ Não encontrado")
            return
        }

        switch pkg.type {
        case "zip", "dmg":
            uninstallApp(pkg)

        case "pkg":
            uninstallPKG(pkg)

        default:
            break
        }
    }

    private func uninstallApp(_ pkg: Package) {
        let appPath = "/Applications/\(pkg.app)"

        shell("rm -rf \"\(appPath)\"")

        pkg.uninstall?.forEach {
            shell("sudo rm -rf \"\($0)\"")
        }

        print("✅ Removido")
    }

    private func uninstallPKG(_ pkg: Package) {
        pkg.uninstall?.forEach {
            shell("sudo rm -rf \"\($0)\"")
        }

        print("⚠️ PKG removido parcialmente")
    }
}

// MARK: CLI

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
        print("❌ Informe pacote")
        exit(1)
    }
    manager.install(args[2])

case "uninstall":
    guard args.count >= 3 else {
        print("❌ Informe pacote")
        exit(1)
    }
    manager.uninstall(args[2])

default:
    print("❌ Comando inválido")
}
