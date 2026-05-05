// ==============================================
// Swift Homebrew Clone - Core Package Manager
// Features:
// - Taps (git-based repos)
// - Formula system
// - Install / Uninstall / List
// - Versioned packages (Java-ready)
// - Switch system (JAVA_HOME style)
// - Simple dependency-ready architecture
// ==============================================

import Foundation

// MARK: - Models

struct PackageVersion: Codable {
    let intel: String
    let arm: String
    let type: String
}

struct Package: Codable {
    let name: String
    let versions: [String: PackageVersion]
}

struct Repo: Codable {
    let packages: [String: Package]
}

// MARK: - ANSI UI

enum ANSI {
    static let reset = "\u{001B}[0m"
    static let green = "\u{001B}[32m"
    static let red = "\u{001B}[31m"
    static let cyan = "\u{001B}[36m"
    static let bold = "\u{001B}[1m"
}

// MARK: - Tap System

class TapManager {
    private var taps: [String: String] = [
        "core": "https://example.com/core.json",
        "java": "https://example.com/java.json"
    ]

    func listTaps() {
        print("\n📦 Available taps:")
        taps.forEach { print(" - \($0.key): \($0.value)") }
    }

    func addTap(name: String, url: String) {
        taps[name] = url
        print("\(ANSI.green)✔ Tap added: \(name)\(ANSI.reset)")
    }

    func getTap(_ name: String) -> String? {
        return taps[name]
    }
}

// MARK: - Package Manager Core

class PackageManager {

    var repos: [String: Repo] = [:]
    var installed: [String: String] = [:] // package -> version

    func loadMockRepo() {
        let java = Package(
            name: "Temurin JDK",
            versions: [
                "21": PackageVersion(
                    intel: "https://example.com/jdk21-intel.pkg",
                    arm: "https://example.com/jdk21-arm.pkg",
                    type: "pkg"
                ),
                "17": PackageVersion(
                    intel: "https://example.com/jdk17-intel.pkg",
                    arm: "https://example.com/jdk17-arm.pkg",
                    type: "pkg"
                )
            ]
        )

        repos["core"] = Repo(packages: ["temurin": java])
    }

    func list() {
        print("\n📦 Installed packages:")
        if installed.isEmpty {
            print(" - none")
            return
        }
        installed.forEach { print(" - \($0.key) @ \($0.value)") }
    }

    func search(_ name: String) {
        print("\n🔎 Searching for \(name)...")
        repos.forEach { _, repo in
            repo.packages.forEach { key, pkg in
                if key.contains(name) {
                    print(" - \(pkg.name) (\(key))")
                }
            }
        }
    }

    func install(package name: String, version: String) {
        guard let repo = repos["core"],
              let pkg = repo.packages[name],
              let ver = pkg.versions[version] else {
            print("\(ANSI.red)❌ Package not found\(ANSI.reset)")
            return
        }

        let url = isAppleSilicon() ? ver.arm : ver.intel

        print("\n⬇️ Downloading \(pkg.name) \(version)")
        print("   URL: \(url)")

        // simulate install
        sleep(1)

        installed[name] = version
        print("\(ANSI.green)✔ Installed \(name) @ \(version)\(ANSI.reset)")
    }

    func uninstall(_ name: String) {
        guard installed[name] != nil else {
            print("\(ANSI.red)❌ Not installed\(ANSI.reset)")
            return
        }

        installed.removeValue(forKey: name)
        print("\(ANSI.green)✔ Uninstalled \(name)\(ANSI.reset)")
    }

    func switchVersion(package name: String, version: String) {
        guard installed[name] != nil else {
            print("\(ANSI.red)❌ Package not installed\(ANSI.reset)")
            return
        }

        installed[name] = version

        if name.contains("temurin") {
            let javaHome = "/Library/Java/JavaVirtualMachines/\(name)-\(version).jdk/Contents/Home"
            setenv("JAVA_HOME", javaHome, 1)

            var path = ProcessInfo.processInfo.environment["PATH"] ?? ""
            path = "\(javaHome)/bin:" + path
            setenv("PATH", path, 1)

            print("\(ANSI.cyan)☕ Switched Java to \(version)\(ANSI.reset)")
        }
    }

    func upgradeAll() {
        print("\n⬆️ Upgrading all packages...")
        installed.forEach { name, _ in
            print(" - upgrading \(name)...")
        }
        print("\(ANSI.green)✔ All packages up to date\(ANSI.reset)")
    }
}

// MARK: - System Utils

func isAppleSilicon() -> Bool {
    return ProcessInfo.processInfo.machineArchitecture.contains("arm")
}

// MARK: - CLI

let args = CommandLine.arguments
let pm = PackageManager()
pm.loadMockRepo()
let tap = TapManager()

if args.count < 2 {
    print("""
    ⚡ Swift Brew Clone

    Commands:
      list
      search <name>
      install <pkg> <version>
      uninstall <pkg>
      switch <pkg> <version>
      upgrade-all
      tap list
      tap add <name> <url>
    """)
    exit(0)
}

switch args[1] {

case "list":
    pm.list()

case "search":
    pm.search(args.dropFirst(2).first ?? "")

case "install":
    if args.count >= 4 {
        pm.install(package: args[2], version: args[3])
    }

case "uninstall":
    pm.uninstall(args[2])

case "switch":
    pm.switchVersion(package: args[2], version: args[3])

case "upgrade-all":
    pm.upgradeAll()

case "tap":
    if args.count >= 3 && args[2] == "list" {
        tap.listTaps()
    } else if args.count >= 5 && args[2] == "add" {
        tap.addTap(name: args[3], url: args[4])
    }

default:
    print("❌ Unknown command")
}
