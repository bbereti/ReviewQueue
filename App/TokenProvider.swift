import Foundation
import Security

/// Finds a GitHub token: a token saved in Settings wins, otherwise we borrow the
/// GitHub CLI's (`gh auth token`), so most devs need zero setup.
enum TokenProvider {
    enum Source: Equatable { case saved, githubCLI, missing }

    static func resolve() async -> (token: String?, source: Source) {
        if let saved = Keychain.read() { return (saved, .saved) }
        if let cli = await githubCLIToken() { return (cli, .githubCLI) }
        return (nil, .missing)
    }

    /// GUI apps don't inherit the shell's PATH, so look for `gh` where installers put it.
    private static func githubCLIToken() async -> String? {
        let candidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
        guard let gh = candidates.first(where: FileManager.default.isExecutableFile) else { return nil }

        return await Task.detached {
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: gh)
            process.arguments = ["auth", "token"]
            process.standardOutput = output
            process.standardError = Pipe()
            guard (try? process.run()) != nil else { return nil }
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let token = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return token.isEmpty ? nil : token
        }.value
    }
}

enum Keychain {
    private static var query: [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "ReviewQueue",
        kSecAttrAccount as String: "github-token",
    ] }

    static func read() -> String? {
        var item: CFTypeRef?
        var search = query
        search[kSecReturnData as String] = true
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ token: String) {
        delete()
        var item = query
        item[kSecValueData as String] = Data(token.utf8)
        SecItemAdd(item as CFDictionary, nil)
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
    }
}
