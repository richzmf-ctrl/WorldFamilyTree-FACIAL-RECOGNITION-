import Foundation
#if canImport(SQLite3)
import SQLite3
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

// MARK: - Encrypted persistent memory (SQLite + AES-GCM)

public protocol KeyProvider: Sendable {
    /// 32-byte symmetric key material.
    func keyData() throws -> Data
}

public struct StaticKeyProvider: KeyProvider {
    let data: Data
    public init(_ data: Data) { self.data = data }
    public func keyData() throws -> Data { data }
}

public enum VaultError: Error, LocalizedError {
    case unavailable, badKey, corrupted, sqlite(String)
    public var errorDescription: String? {
        switch self {
        case .unavailable: return "Encryption is unavailable on this platform"
        case .badKey: return "Encryption key is invalid"
        case .corrupted: return "Encrypted data could not be authenticated"
        case .sqlite(let m): return "Database error: \(m)"
        }
    }
}

public struct Vault: Sendable {
    let keyProvider: KeyProvider
    public init(keyProvider: KeyProvider) { self.keyProvider = keyProvider }

    public func seal(_ plaintext: Data) throws -> Data {
        #if canImport(CryptoKit)
        let key = try keyProvider.keyData()
        guard key.count == 32 else { throw VaultError.badKey }
        let box = try AES.GCM.seal(plaintext, using: SymmetricKey(data: key))
        guard let combined = box.combined else { throw VaultError.corrupted }
        return combined
        #else
        throw VaultError.unavailable
        #endif
    }

    public func open(_ ciphertext: Data) throws -> Data {
        #if canImport(CryptoKit)
        let key = try keyProvider.keyData()
        guard key.count == 32 else { throw VaultError.badKey }
        do {
            let box = try AES.GCM.SealedBox(combined: ciphertext)
            return try AES.GCM.open(box, using: SymmetricKey(data: key))
        } catch { throw VaultError.corrupted }
        #else
        throw VaultError.unavailable
        #endif
    }
}

#if canImport(SQLite3)
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Record store: one SQLite table per logical collection; every payload is AES-GCM encrypted.
/// Indexed plaintext columns hold only non-sensitive sort keys (kind, id, updated timestamp).
public final class EarthwatchStore: @unchecked Sendable {
    public enum Collection: String, CaseIterable, Sendable {
        case persons, parentLinks, partnerships, sources, dnaMatches, checkIns, checkInRequests, consents,
             faceProfiles, faceTemplates, media, cameras, proposals, researchTasks, refreshLog, archiveItems, settings, chat
    }

    private var db: OpaquePointer?
    private let vault: Vault
    private let lock = NSLock()
    public let url: URL

    public init(url: URL, vault: Vault) throws {
        self.url = url
        self.vault = vault
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(handle)
            throw VaultError.sqlite(msg)
        }
        db = handle
        try exec("PRAGMA journal_mode=WAL;")
        try exec("PRAGMA foreign_keys=ON;")
        try exec("""
        CREATE TABLE IF NOT EXISTS records (
            collection TEXT NOT NULL,
            id TEXT NOT NULL,
            updated REAL NOT NULL,
            payload BLOB NOT NULL,
            PRIMARY KEY (collection, id)
        );
        CREATE INDEX IF NOT EXISTS idx_records_updated ON records(collection, updated);
        CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        INSERT OR IGNORE INTO meta(key, value) VALUES ('schema_version', '3');
        """)
    }

    deinit { sqlite3_close(db) }

    private func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(err)
            throw VaultError.sqlite(msg)
        }
    }

    public var schemaVersion: Int {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT value FROM meta WHERE key='schema_version'", -1, &stmt, nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW, let c = sqlite3_column_text(stmt, 0) else { return 0 }
        return Int(String(cString: c)) ?? 0
    }

    public func put<T: Encodable & Identifiable>(_ value: T, in collection: Collection) throws where T.ID == UUID {
        try putRaw(id: value.id.uuidString, collection: collection, data: try JSONEncoder.store.encode(value))
    }

    public func putRaw(id: String, collection: Collection, data: Data) throws {
        let sealed = try vault.seal(data)
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = "INSERT INTO records(collection, id, updated, payload) VALUES(?,?,?,?) ON CONFLICT(collection, id) DO UPDATE SET updated=excluded.updated, payload=excluded.payload"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw VaultError.sqlite(String(cString: sqlite3_errmsg(db))) }
        sqlite3_bind_text(stmt, 1, collection.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, id, -1, SQLITE_TRANSIENT)
        sqlite3_bind_double(stmt, 3, Date().timeIntervalSince1970)
        _ = sealed.withUnsafeBytes { sqlite3_bind_blob(stmt, 4, $0.baseAddress, Int32(sealed.count), SQLITE_TRANSIENT) }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw VaultError.sqlite(String(cString: sqlite3_errmsg(db))) }
    }

    public func getRaw(id: String, collection: Collection) throws -> Data? {
        lock.lock()
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT payload FROM records WHERE collection=? AND id=?", -1, &stmt, nil) == SQLITE_OK else {
            lock.unlock(); throw VaultError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
        sqlite3_bind_text(stmt, 1, collection.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, id, -1, SQLITE_TRANSIENT)
        var blob: Data?
        if sqlite3_step(stmt) == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) {
            blob = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
        }
        lock.unlock()
        return try blob.map { try vault.open($0) }
    }

    public func all<T: Decodable>(_ type: T.Type, in collection: Collection) throws -> [T] {
        lock.lock()
        var stmt: OpaquePointer?
        var blobs: [Data] = []
        if sqlite3_prepare_v2(db, "SELECT payload FROM records WHERE collection=? ORDER BY updated", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, collection.rawValue, -1, SQLITE_TRANSIENT)
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let bytes = sqlite3_column_blob(stmt, 0) { blobs.append(Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))) }
            }
        }
        sqlite3_finalize(stmt)
        lock.unlock()
        return try blobs.map { try JSONDecoder.store.decode(T.self, from: try vault.open($0)) }
    }

    public func delete(id: String, from collection: Collection) throws {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "DELETE FROM records WHERE collection=? AND id=?", -1, &stmt, nil) == SQLITE_OK else { throw VaultError.sqlite("prepare") }
        sqlite3_bind_text(stmt, 1, collection.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, id, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw VaultError.sqlite(String(cString: sqlite3_errmsg(db))) }
    }

    public func deleteAll(in collection: Collection) throws {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "DELETE FROM records WHERE collection=?", -1, &stmt, nil) == SQLITE_OK else { throw VaultError.sqlite("prepare") }
        sqlite3_bind_text(stmt, 1, collection.rawValue, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw VaultError.sqlite(String(cString: sqlite3_errmsg(db))) }
    }

    public func count(in collection: Collection) -> Int {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM records WHERE collection=?", -1, &stmt, nil) == SQLITE_OK else { return 0 }
        sqlite3_bind_text(stmt, 1, collection.rawValue, -1, SQLITE_TRANSIENT)
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
    }

    /// Re-run VACUUM after bulk deletions so removed biometric data does not linger in free pages.
    public func compact() throws {
        lock.lock(); defer { lock.unlock() }
        try exec("PRAGMA wal_checkpoint(TRUNCATE); VACUUM;")
    }

    // MARK: Family tree convenience

    public func loadTree() throws -> FamilyTree {
        FamilyTree(persons: try all(Person.self, in: .persons), parentLinks: try all(ParentLink.self, in: .parentLinks),
                   partnerships: try all(Partnership.self, in: .partnerships), sources: try all(SourceCitation.self, in: .sources),
                   dnaMatches: try all(DNAMatch.self, in: .dnaMatches))
    }

    public func saveTree(_ tree: FamilyTree) throws {
        for c in [Collection.persons, .parentLinks, .partnerships, .sources, .dnaMatches] { try deleteAll(in: c) }
        for p in tree.persons.values { try put(p, in: .persons) }
        for l in tree.parentLinks { try put(l, in: .parentLinks) }
        for p in tree.partnerships { try put(p, in: .partnerships) }
        for s in tree.sources.values { try put(s, in: .sources) }
        for d in tree.dnaMatches { try put(d, in: .dnaMatches) }
    }
}
#endif

extension JSONEncoder {
    public static var store: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }
}

extension JSONDecoder {
    public static var store: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }
}
