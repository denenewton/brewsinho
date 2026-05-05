import Foundation

// MARK: - Formula

struct Formula {
    let name: String
    let intelURL: String
    let armURL: String

    func downloadURL() -> String {
        #if arch(arm64)
        return armURL
        #else
        return intelURL
        #endif
    }
}

// MARK: - Database de apps

let formulas: [String: Formula] = [
    "vscode": Formula(
        name: "visual-studio-code",
        intelURL: "https://update.code.visualstudio.com/latest/darwin/stable",
        armURL: "https://update.code.visualstudio.com/latest/darwin-arm64/stable"
    )
]

// MARK: - Shell helper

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
        print("❌ Erro: \(command)")
        return -1
    }
}

// MARK: - Installer

class PackageManager {

    func install(_ name: String) {
        guard let formula = formulas[name] else {
            print("❌ Pacote '\(name)' não encontrado.")
            return
        }

        let url = formula.downloadURL()
        let tempZip = "/tmp/\(formula.name).zip"

        print("🍺 Instalando \(name)...")

        shell("curl -L \(url) -o \(tempZip)")

        guard FileManager.default.fileExists(atPath: tempZip) else {
            print("❌ Download falhou")
            return
        }

        let mimeType = getMimeType(path: tempZip)

        if mimeType.contains("zip") || mimeType.contains("octet-stream") {
            print("📦 Extraindo...")

            let status = shell("unzip -q -o \(tempZip) -d /Applications")

            if status == 0 {
                shell("rm \(tempZip)")
                print("✅ \(name) instalado com sucesso!")
            } else {
                print("❌ Erro ao extrair.")
            }
        } else {
            print("❌ Arquivo inválido: \(mimeType)")
        }
    }

    func list() {
        print("📦 Pacotes disponíveis:\n")
        for key in formulas.keys {
            print(" - \(key)")
        }
    }

    private func getMimeType(path: String) -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/file")
        task.arguments = ["--mime-type", "-b", path]

        let pipe = Pipe()
        task.standardOutput = pipe

        try? task.run()

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

// MARK: - CLI

let manager = PackageManager()
let args = CommandLine.arguments

if args.count < 2 {
    print("""
    Uso:
      install <pacote>
      list
    """)
} else {
    let command = args[1]

    switch command {
    case "install":
        if args.count >= 3 {
            manager.install(args[2])
        } else {
            print("❌ Informe o pacote")
        }

    case "list":
        print(manager.list())

    default:
        print("❌ Comando desconhecido")
    }
}
