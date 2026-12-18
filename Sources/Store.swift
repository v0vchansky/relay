import Foundation
import Security
import CryptoKit

enum Store {
    static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Relay/library.bin")
    }

    private static func key(create: Bool) throws -> SymmetricKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "io.github.v0vchansky.relay",
            kSecAttrAccount as String: "library-v1"
        ]
        var lookup = query
        lookup[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data, data.count == 32 {
            return SymmetricKey(data: data)
        }
        if status == errSecItemNotFound && create {
            let key = SymmetricKey(size: .bits256)
            var entry = query
            entry[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
            if SecItemAdd(entry as CFDictionary, nil) == errSecSuccess { return key }
        }
        throw Problem("Разрешите Relay доступ к связке ключей и откройте приложение заново.")
    }

    static func load() throws -> Library {
        guard FileManager.default.fileExists(atPath: file.path) else { return Library() }
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: file))
        let plain = try AES.GCM.open(box, using: key(create: false))
        return try JSONDecoder().decode(Library.self, from: plain)
    }

    static func save(_ library: Library) throws {
        let data = try JSONEncoder().encode(library)
        let box = try AES.GCM.seal(data, using: key(create: !FileManager.default.fileExists(atPath: file.path)))
        guard let bytes = box.combined else { throw Problem("Не удалось зашифровать настройки.") }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try bytes.write(to: file, options: .atomic)
    }
}
