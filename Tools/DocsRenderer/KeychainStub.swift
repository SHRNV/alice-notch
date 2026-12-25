import Foundation

/// Подмена Keychain.swift для рендера документации: настоящая связка ключей не читается и не меняется.
enum Keychain {
    static func save(_ token: String) {}
    static func load() -> String? { "docs-renderer" }
    static func delete() {}
}
