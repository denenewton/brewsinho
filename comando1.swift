import Foundation

struct Formula {
    let name = "visual-studio-code"
    // LINK DIRETO FUNCIONAL (Intel - mude para arm64 se precisar)
    let downloadURL = "https://update.code.visualstudio.com/latest/darwin/stable"
}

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
        print("❌ Erro ao executar comando: \(command)")
        return -1
    }
}

func instalar(formula: Formula) {
    let tempZip = "/tmp/\(formula.name).zip"
    print("🍺 Instalando \(formula.name)...")

    // Download
    shell("curl -L \(formula.downloadURL) -o \(tempZip)")

    // Verifica se arquivo existe
    guard FileManager.default.fileExists(atPath: tempZip) else {
        print("❌ Download falhou")
        return
    }

    // Detecta MIME
    let fileTask = Process()
    fileTask.executableURL = URL(fileURLWithPath: "/usr/bin/file")
    fileTask.arguments = ["--mime-type", "-b", tempZip]

    let pipe = Pipe()
    fileTask.standardOutput = pipe

    do {
        try fileTask.run()
    } catch {
        print("❌ Erro ao verificar tipo do arquivo")
        return
    }

    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    let mimeType = String(data: data, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

    if mimeType.contains("zip") || mimeType.contains("octet-stream") {
        print("✅ Binário validado: \(mimeType). Extraindo...")

        // Extrai (sem sudo por segurança)
        let unzipStatus = shell("unzip -q -o \(tempZip) -d /Applications")

        if unzipStatus == 0 {
            shell("rm \(tempZip)")
            print("🍺 Sucesso! VS Code instalado em /Applications.")
        } else {
            print("❌ Falha ao extrair o arquivo.")
        }
    } else {
        print("❌ ERRO: O link retornou '\(mimeType)' em vez de ZIP.")
    }
}

instalar(formula: Formula())
