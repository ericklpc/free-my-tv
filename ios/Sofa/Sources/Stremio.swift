import Foundation
import Security

/// Stremio's account API: sign in, the addons you installed, and the library (Continue watching, saved, seen).
/// The auth key lives only in this iPad's Keychain.
enum Stremio {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static var authKey: String? {
        get { Keychain.read("stremio.authKey") }
        set { if let v = newValue { Keychain.write("stremio.authKey", v) } else { Keychain.delete("stremio.authKey") } }
    }

    static func call(_ method: String, _ body: JSON, auth: Bool = true) async throws -> JSON {
        var b = body
        if auth, let k = authKey { b["authKey"] = .string(k) }
        var r = URLRequest(url: URL(string: "https://api.strem.io/api/" + method)!)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = b.data()
        r.timeoutInterval = 20
        let (data, _) = try await Net.session.data(for: r)
        guard let o = JSON.parse(data) else { throw Failure(message: "Resposta estranha do Stremio") }
        if !o["error"].isNull {
            throw Failure(message: o["error"]["message"].string ?? "O Stremio recusou")
        }
        return o["result"]
    }

    static func login(email: String, password: String) async throws -> String {
        let r = try await call("login", ["type": "Login", "email": .string(email), "password": .string(password), "facebook": false], auth: false)
        guard let key = r["authKey"].string, !key.isEmpty else { throw Failure(message: "E-mail ou senha não conferem") }
        return key
    }

    /// Checks a key someone pasted (it's what the TVs' config.properties carry).
    static func check(key: String) async throws {
        let old = authKey
        authKey = key
        do { _ = try await call("getUser", ["type": "GetUser"]) } catch { authKey = old; throw error }
    }

    static func logout() async {
        _ = try? await call("logout", ["type": "Logout"])
        authKey = nil
    }

    static func addons() async throws -> [Addon] {
        let r = try await call("addonCollectionGet", ["type": "AddonCollectionGet", "update": true])
        return r["addons"].array.compactMap(Addon.init)
    }

    static func library() async throws -> [JSON] {
        try await call("datastoreGet", ["collection": "libraryItem", "all": true]).array
    }

    static func put(_ items: [JSON]) async -> Bool {
        (try? await call("datastorePut", ["collection": "libraryItem", "changes": .array(items)])) != nil
    }
}

enum Keychain {
    private static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "io.sofa.player", kSecAttrAccount as String: key]
    }
    static func read(_ key: String) -> String? {
        var q = query(key)
        q[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func write(_ key: String, _ value: String) {
        delete(key)
        var q = query(key)
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(q as CFDictionary, nil)
    }
    static func delete(_ key: String) { SecItemDelete(query(key) as CFDictionary) }
}

/// One installed addon, from its manifest.
struct Addon: Identifiable {
    let id: String
    let name: String
    let base: String
    let manifest: JSON

    init?(_ j: JSON) {
        guard let t = j["transportUrl"].string else { return nil }
        manifest = j["manifest"]
        id = manifest["id"].string ?? t
        name = manifest["name"].string ?? id
        base = t.replacingOccurrences(of: "/manifest.json", with: "")
    }

    var isCinemeta: Bool { id == "com.linvo.cinemeta" }

    /// Whether this addon answers `resource` (stream, subtitles, meta) for this type and id.
    func serves(_ resource: String, type: String, id itemId: String) -> Bool {
        let types = manifest["types"].array.compactMap { $0.string }
        let prefixes = manifest["idPrefixes"].array.compactMap { $0.string }
        for r in manifest["resources"].array {
            if let name = r.string, name == resource {
                return types.contains(type) && (manifest["idPrefixes"].isNull || prefixes.contains { itemId.hasPrefix($0) })
            }
            if r["name"].string == resource {
                let ts = r["types"].isNull ? types : r["types"].array.compactMap { $0.string }
                let ps = r["idPrefixes"].isNull ? (manifest["idPrefixes"].isNull ? nil : prefixes) : r["idPrefixes"].array.compactMap { $0.string }
                return ts.contains(type) && (ps == nil || ps!.contains { itemId.hasPrefix($0) })
            }
        }
        return false
    }

    /// Catalogs that open without a search or a genre.
    var catalogs: [(type: String, id: String, name: String)] {
        manifest["catalogs"].array.compactMap { c in
            guard let type = c["type"].string, type == "movie" || type == "series", let id = c["id"].string else { return nil }
            let required = c["extra"].array.contains { $0["isRequired"].bool } || !c["extraRequired"].array.isEmpty
            if required { return nil }
            return (type, id, c["name"].string ?? id)
        }
    }
}
