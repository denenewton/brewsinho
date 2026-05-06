import Foundation
import CryptoKit

// MARK: - ANSI (UI Enhancements)
enum ANSI {
    static let reset = "\u{001B}[0m"
    static let bold = "\u{001B}[1m"
    static let red = "\u{001B}[31m"
    static let green = "\u{001B}[32m"
    static let yellow = "\u{001B}[33m"
    static let hideCursor = "\u{001B}[?25l"
    static let showCursor = "\u{001B}[?25h"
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

// MARK: - Arch Helper
extension ProcessInfo {
    var isAppleSilicon: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }
}

// MARK: - Paths (Foco em Isolamento Total)
let home = FileManager.default.homeDirectoryForCurrentUser
let baseDir = home.appendingPathComponent(".mypm")
let appsDir = baseDir.appendingPathComponent("Applications")
let binDir = baseDir.appendingPathComponent("bin")
let sourcesFile = baseDir.appendingPathComponent("sources.json") // Adicionado
let cacheFile = baseDir.appendingPathComponent("cache.json")
let installedFile = baseDir.appendingPathComponent("installed.json")

func ensureDirs() {
    [baseDir, appsDir, binDir].forEach {
        try? FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true)
    }
}

// MARK: - JSON Helpers
func loadJSON<T: Decodable>(_ url: URL) -> T? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(T.self, from: data)
}

func saveJSON<T: Encodable>(_ obj: T, to url: URL) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .prettyPrinted
    if let data = try? encoder.encode(obj) {
        try? data.write(to: url)
    }
}

// MARK: - Sources & Installed Management
func loadSources() -> [String] { loadJSON(sourcesFile) ?? [] }
func saveSources(_ s: [String]) { saveJSON(s, to: sourcesFile) }

func addSource(_ url: String) {
    var s = loadSources()
    if !s.contains(url) {
        s.append(url)
        saveSources(s)
        print("\(ANSI.green)✔ Tap adicionado\(ANSI.reset)")
    } else {
        print("\(ANSI.yellow)⚠ Tap já existe\(ANSI.reset)")
    }
}

func loadInstalled() -> [String: String] { loadJSON(installedFile) ?? [:] }
func saveInstalled(_ db: [String: String]) { saveJSON(db, to: installedFile) }

// MARK: - SHA256 Verification
func verifySHA256(file: URL, expected: String?) -> Bool {
    guard let expected = expected else { return true }
    guard let data = try? Data(contentsOf: file) else { return false }
    let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    return hash == expected.lowercased()
}

// MARK: - Spinner UI
final class LiveUI {
    private let frames = ["⠋","⠙","⠹","⠸","⠼","⠴","⠦","⠧","⠇","⠏"]
    private var i = 0
    private var running = false
    private var text = ""

    func start(_ initial: String) {
        print(ANSI.hideCursor, terminator: "")
        text = initial
        running = true
        DispatchQueue.global().async {
            while self.running {
                let frame = self.frames[self.i % self.frames.count]
                print("\r\(ANSI.green)\(frame)\(ANSI.reset) \(self.text)", terminator: "")
                fflush(stdout)
                usleep(100_000)
                self.i += 1
            }
        }
    }

    func update(_ newText: String) { self.text = newText }

    func stop(success: Bool, message: String) {
        running = false
        print(ANSI.showCursor, terminator: "")
        let symbol = success ? "\(ANSI.green)✔\(ANSI.reset)" : "\(ANSI.red)✖\(ANSI.reset)"
        print("\r\(symbol) \(message)           \n")
    }
}

// MARK: - Shell Execution
@discardableResult
func shell(_ cmd: String) -> Int32 {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    task.arguments = ["sh", "-c", cmd]
    try? task.run()
    task.waitUntilExit()
    return task.terminationStatus
}

// MARK: - Downloader
final class Downloader: NSObject, URLSessionDownloadDelegate {
    var completion: ((URL?) -> Void)?
    var progress: ((Double) -> Void)?

    func download(url: URL) {
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        session.downloadTask(with: url).resume()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let p = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        progress?(p)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // Movemos para um local temporário estável antes de retornar
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.moveItem(at: location, to: tempURL)
        completion?(tempURL)
    }
}
// MARK: - Installer
final class Installer {
    private func finalizarInstalacaoApp(caminhoApp: String, ui: LiveUI) {
        ui.update("Finalizando permissões e quarentena...")

        // 1. Remove quarentena (Gatekeeper)
        shell("xattr -rd com.apple.quarantine \"\(caminhoApp)\"")

        // 2. Garante permissão de execução
        shell("chmod -R 755 \"\(caminhoApp)\"")

        // 3. Atualiza o ícone no Finder
        shell("touch \"\(caminhoApp)\"")
    }

    func formatAppName(_ name: String) -> String {
        return name.hasSuffix(".app") ? name : "\(name).app"
    }

    func install(name: String, pkg: Package) {
        let ui = LiveUI()
        ui.start("Preparando \(name)...")

        guard let url = URL(string: pkg.url()) else {
            ui.stop(success: false, message: "URL Inválida")
            return
        }

        let sem = DispatchSemaphore(value: 0)
        let downloader = Downloader()
        var downloadedURL: URL?

        downloader.progress = { p in ui.update("Baixando \(name) (\(Int(p*100))%)") }
        downloader.completion = { loc in downloadedURL = loc; sem.signal() }
        downloader.download(url: url)
        sem.wait()

        guard let tempFile = downloadedURL else {
            ui.stop(success: false, message: "Download falhou")
            return
        }

        defer { try? FileManager.default.removeItem(at: tempFile) }

        if !verifySHA256(file: tempFile, expected: pkg.sha256) {
            ui.stop(success: false, message: "Falha na verificação SHA256")
            return
        }

        ui.update("Instalando \(name) em \(baseDir.path)...")
        var ok = false
        var finalAppPath: String? // Variável para armazenar o caminho do .app final

        switch pkg.type {
            case "dmg":
                // Aqui o 'if let' resolve o erro: ele testa se não é nil e extrai o valor
                if let appNameEncontrado = installDMG(tempFile.path, name: name) {
                    let appPath = appsDir.appendingPathComponent(appNameEncontrado).path
                    finalizarInstalacaoApp(caminhoApp: appPath, ui: ui)
                    finalAppPath = appPath
                    ok = true
                }


                case "zip":
                    ui.update("Extraindo \(name)...")
                    // 1. Extrai o ZIP
                    if shell("unzip -q -o \"\(tempFile.path)\" -d \"\(appsDir.path)\"") == 0 {

                        // 2. Procura o que foi extraído (busca por um .app dentro da pasta Applications)
                        // Isso resolve o problema de nomes diferentes ou extensões duplicadas
                        let findCmd = "find \"\(appsDir.path)\" -name \"*.app\" -type d -maxdepth 2 -mmin -2"
                        let pipe = Pipe()
                        let task = Process()
                        task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                        task.arguments = ["sh", "-c", findCmd]
                        task.standardOutput = pipe
                        try? task.run()
                        task.waitUntilExit()

                        let data = pipe.fileHandleForReading.readDataToEndOfFile()
                        if let appPathString = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !appPathString.isEmpty {

                            // 3. Usa o caminho real encontrado pelo 'find'
                            let appPath = appPathString
                            finalizarInstalacaoApp(caminhoApp: appPath, ui: ui)
                            finalAppPath = appPath
                            ok = true
                        } else {
                            // Caso o find falhe, tenta usar o nome do JSON como último recurso (limpo)
                            let fallbackName = pkg.app.hasSuffix(".app") ? pkg.app : "\(pkg.app).app"
                            let fallbackPath = appsDir.appendingPathComponent(fallbackName).path
                            if FileManager.default.fileExists(atPath: fallbackPath) {
                                finalizarInstalacaoApp(caminhoApp: fallbackPath, ui: ui)
                                finalAppPath = fallbackPath
                                ok = true
                            }
                        }
                    }


        case "pkg":
            let tempExtractPath = appsDir.appendingPathComponent("\(name)_tmp_extract")
            ui.update("Extraindo conteúdo de \(name)...")
            let extractionOk = shell("pkgutil --expand-full \"\(tempFile.path)\" \"\(tempExtractPath.path)\"") == 0

            if extractionOk {
                let findCmd = "find \"\(tempExtractPath.path)\" -name \"*.app\" -type d -maxdepth 4"
                let pipe = Pipe()
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                task.arguments = ["sh", "-c", findCmd]
                task.standardOutput = pipe
                try? task.run()
                task.waitUntilExit()

                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                if let appPathString = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !appPathString.isEmpty {

                    let foundAppURL = URL(fileURLWithPath: appPathString)
                    let finalAppDest = appsDir.appendingPathComponent(foundAppURL.lastPathComponent)

                    try? FileManager.default.removeItem(at: finalAppDest)
                                if shell("cp -R \"\(appPathString)\" \"\(appsDir.path)\"") == 0 {
                                    let appPath = finalAppDest.path
                                    finalizarInstalacaoApp(caminhoApp: appPath, ui: ui) // Mesma lógica aqui!
                                    finalAppPath = appPath
                                    shell("rm -rf \"\(tempExtractPath.path)\"")
                                    ok = true
                                }
                }
            }

        case "binary":
            let dest = binDir.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.moveItem(at: tempFile, to: dest)
            ok = shell("chmod +x \"\(dest.path)\"") == 0

        default: break
        }

        if ok {
            ui.stop(success: true, message: "\(name) instalado com sucesso")

            // Registra no banco de dados
            var installed = loadInstalled()
            installed[name] = pkg.version ?? "latest"
            saveInstalled(installed)

            // CRIA O ALIAS PARA O SPOTLIGHT (Apenas se for um .app)
            if let appPath = finalAppPath, pkg.type != "binary" {
                let aliasPath = "/Applications/\(name).app"
                shell("rm -f \"\(aliasPath)\"") // Remove se já existir
                shell("ln -s \"\(appPath)\" \"\(aliasPath)\"")
            }

        } else {
            ui.stop(success: false, message: "Erro ao instalar \(name)")
        }
    }


    private func installDMG(_ path: String, name: String) -> String? {
        let mount = "/Volumes/mypm_\(UUID().uuidString)"
        // Se falhar o attach, retorna nil
        guard shell("hdiutil attach \"\(path)\" -mountpoint \"\(mount)\" -nobrowse -quiet") == 0 else { return nil }

        defer { shell("hdiutil detach \"\(mount)\" -quiet") }

        let files = (try? FileManager.default.contentsOfDirectory(atPath: mount)) ?? []
        if let appName = files.first(where: { $0.hasSuffix(".app") }) {
            let dest = appsDir.appendingPathComponent(appName)
            try? FileManager.default.removeItem(at: dest)

            // Se a cópia der certo, retorna o nome do app encontrado
            if shell("cp -R \"\(mount)/\(appName)\" \"\(appsDir.path)\"") == 0 {
                return appName
            }
        }
        return nil
    }

}


// MARK: - Fetch Logic
func fetchPackages(from url: String) -> PackageList? {
    guard let u = URL(string: url) else { return nil }

    // Tenta baixar os dados mais recentes
    if let data = try? Data(contentsOf: u) {
        // Se baixar com sucesso, salva no cache e decodifica
        try? data.write(to: cacheFile)
        return try? JSONDecoder().decode(PackageList.self, from: data)
    }

    // Se falhar o download (sem internet), tenta carregar do cache local
    print("\(ANSI.yellow)⚠ Offline: carregando pacotes do cache...\(ANSI.reset)")
    return loadJSON(cacheFile)
}


// MARK: - Manager
final class PackageManager {
    var packages: [String: Package] = [:] // Removido private para facilitar acesso
    private let installer = Installer()

    init() {
        ensureDirs()
        // Adiciona o tap padrão se estiver vazio
        if loadSources().isEmpty {
            addSource("https://raw.githubusercontent.com/denenewton/brewsinho/refs/heads/master/package.json")
        }
        update(silent: true)
    }

    func update(silent: Bool = false) {
        packages.removeAll()
        let sources = loadSources()
        for src in sources {
            if let pList = fetchPackages(from: src) {
                packages.merge(pList.packages) { (_, new) in new }
            }
        }
        if !silent {
            print("\(ANSI.green)✔ \(packages.count) pacotes carregados de \(sources.count) fontes\(ANSI.reset)")
        }
    }

    func list() {
        let installed = loadInstalled()

        print("\n\(ANSI.bold)--- Instalados ---\(ANSI.reset)")
        let installedKeys = packages.keys.filter { installed[$0] != nil }.sorted()
        if installedKeys.isEmpty { print("  (nenhum)") }
        for k in installedKeys {
            print("\(ANSI.green)✔\(ANSI.reset) \(k) (\(installed[k] ?? ""))")
        }

        print("\n\(ANSI.bold)--- Disponíveis ---\(ANSI.reset)")
        let availableKeys = packages.keys.filter { installed[$0] == nil }.sorted()
        for k in availableKeys {
            print("  • \(k) \(packages[k]?.version ?? "")")
        }
        print("")
    }

    func install(_ names: [String]) {
        guard !names.isEmpty else {
            print("\(ANSI.red)✖ Informe ao menos um pacote.\(ANSI.reset)")
            return
        }

        for name in names {
            guard let pkg = packages[name] else {
                print("\(ANSI.red)✖ Pacote não encontrado: \(name)\(ANSI.reset)")
                continue
            }

            // O Installer já cuida da UI e do registro no installed.json
            installer.install(name: name, pkg: pkg)
        }
    }



    func uninstall(_ names: [String]) {
        var installed = loadInstalled()

        for name in names {
            // Buscamos o pacote no dicionário de disponíveis para saber o nome do .app
            let pkg = packages[name]
            let appFolderName = pkg?.app ?? name // Se não achar no JSON, tenta pelo nome digitado

            print("Removendo \(name)...")

            // 1. Remove o link simbólico na pasta global /Applications
            let globalAlias = "/Applications/\(name).app"
            shell("rm -f \"\(globalAlias)\"")

            // 2. Remove da sua pasta isolada ~/.mypm/Applications
            // Tentamos todas as combinações comuns de nome
            let localPath = appsDir.path
            shell("rm -rf \"\(localPath)/\(appFolderName)\"")
            shell("rm -rf \"\(localPath)/\(appFolderName).app\"")
            shell("rm -rf \"\(localPath)/\(name)\"")
            shell("rm -rf \"\(localPath)/\(name).app\"")

            // 3. Remove binários
            let binPath = binDir.appendingPathComponent(name).path
            shell("rm -rf \"\(binPath)\"")

            // 4. Limpeza de rastro de biblioteca (Application Support) com aspas reforçadas
            // O uso do $HOME direto no shell é mais seguro para caminhos com espaço
            //shell("rm -rf \"$HOME/Library/Application Support/\(appFolderName)\"")
            // // 4. Limpeza de rastro de biblioteca (Application Support) usando Swift nativo para o caminho
            if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
                let zoomSupportFolder = appSupport.appendingPathComponent(appFolderName).path
                // Agora passamos o caminho absoluto já resolvido pelo Swift entre aspas para o Shell
                shell("rm -rf \"\(zoomSupportFolder)\"")
            }


            // 5. Roda comandos extras do JSON se existirem
            pkg?.uninstall?.forEach { cmd in
                shell(cmd)
            }

            // 6. Remove do registro e salva
            installed.removeValue(forKey: name)
            print("\(ANSI.green)✔ Tentativa de remoção de \(name) concluída.\(ANSI.reset)")
        }
        saveInstalled(installed)
    }


    func upgradeAll() {
        let installed = Array(loadInstalled().keys)
        if installed.isEmpty {
            print("Nada para atualizar.")
        } else {
            install(installed)
        }
    }
}

// MARK: - CLI Entry Point
let pm = PackageManager()
let args = CommandLine.arguments

func help() {
    print("""
    \(ANSI.bold)MYPM - Gerenciador de Pacotes Minimalista\(ANSI.reset)

    Uso:
      ./apt list               Lista pacotes
      ./apt install <pkg...>   Instala pacotes
      ./apt uninstall <pkg...> Remove pacotes
      ./apt update             Atualiza lista de fontes
      ./apt upgrade-all        Atualiza pacotes instalados
      ./apt tap <url>          Adiciona nova fonte JSON
    """)
}

guard args.count >= 2 else {
    help()
    exit(0)
}

let command = args[1]
let params = Array(args.dropFirst(2))

switch command {
case "list":
    pm.list()
case "install":
    pm.install(params)
case "uninstall":
    pm.uninstall(params)
case "upgrade-all":
    pm.upgradeAll()
case "update":
    pm.update()
case "tap":
    if let url = params.first {
        addSource(url)
        pm.update()
    } else {
        print("Uso: ./apt tap <url>")
    }
case "help", "-h", "--help":
    help()
default:
    print("\(ANSI.red)Comando desconhecido: \(command)\(ANSI.reset)")
    help()
}

// Mensagem final de PATH (apenas se houver algo no binDir)
if let bins = try? FileManager.default.contentsOfDirectory(atPath: binDir.path), !bins.isEmpty {
    print("\n\(ANSI.yellow)💡 Dica: Adicione ao seu .zshrc:\(ANSI.reset)")
    print("export PATH=\"\(binDir.path):$PATH\"")
}
