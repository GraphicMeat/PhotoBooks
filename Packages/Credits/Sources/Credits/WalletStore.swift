import Foundation
import Security
import Synchronization

/// This device's wallet: its ID, the device secret that authorizes spending,
/// and the last lifetime pass. All of it lives only in the Keychain.
public struct Wallet: Codable, Equatable, Sendable, CustomStringConvertible {
    public var walletID: String
    public var secret: String
    public var environment: CreditsEnvironment
    public var pass: String?

    public init(walletID: String, secret: String, environment: CreditsEnvironment, pass: String? = nil) {
        self.walletID = walletID
        self.secret = secret
        self.environment = environment
        self.pass = pass
    }

    /// Never prints the secret or the pass.
    public var description: String {
        "Wallet(\(walletID), \(environment.rawValue))"
    }
}

/// Where the wallet is kept, one per environment.
public protocol WalletStoring: Sendable {
    func wallet(in environment: CreditsEnvironment) throws -> Wallet?
    func save(_ wallet: Wallet) throws
}

public struct KeychainError: Error, Equatable {
    public let status: OSStatus
}

/// The wallet in the Keychain: service
/// `com.graphicMeat.PhotoBooks.credits.<appstore|direct>[.debug]`, account =
/// environment. Never synced through iCloud: the server already shares one
/// wallet across an Apple account's devices.
public struct KeychainWalletStore: WalletStoring {
    public let service: String

    public init(store: StoreKind, debug: Bool = KeychainWalletStore.isDebugBuild) {
        service = Self.service(store: store, debug: debug)
    }

    public static var isDebugBuild: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    static func service(store: StoreKind, debug: Bool) -> String {
        "com.graphicMeat.PhotoBooks.credits." + buildName(store: store, debug: debug)
    }

    /// `appstore` or `direct`, plus `.debug`: which build this is.
    static func buildName(store: StoreKind, debug: Bool) -> String {
        store.rawValue + (debug ? ".debug" : "")
    }

    private func query(_ environment: CreditsEnvironment) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: environment.rawValue,
            kSecAttrSynchronizable as String: false
        ]
    }

    public func wallet(in environment: CreditsEnvironment) throws -> Wallet? {
        var search = query(environment)
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }
        return try JSONDecoder().decode(Wallet.self, from: data)
    }

    public func save(_ wallet: Wallet) throws {
        let data = try JSONEncoder().encode(wallet)
        let item = query(wallet.environment)
        let status = SecItemUpdate(item as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = item
            add[kSecValueData as String] = data
            #if !os(macOS)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            #endif
            let added = SecItemAdd(add as CFDictionary, nil)
            guard added == errSecSuccess else { throw KeychainError(status: added) }
        } else if status != errSecSuccess {
            throw KeychainError(status: status)
        }
    }
}

/// A wallet store in memory, for tests and the debug fake server.
public final class InMemoryWalletStore: WalletStoring {
    private let wallets: Mutex<[CreditsEnvironment: Wallet]>

    public init(_ wallets: [Wallet] = []) {
        self.wallets = Mutex(Dictionary(wallets.map { ($0.environment, $0) }, uniquingKeysWith: { _, last in last }))
    }

    public func wallet(in environment: CreditsEnvironment) throws -> Wallet? {
        wallets.withLock { $0[environment] }
    }

    public func save(_ wallet: Wallet) throws {
        wallets.withLock { $0[wallet.environment] = wallet }
    }
}
