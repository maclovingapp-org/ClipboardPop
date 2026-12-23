import Foundation

/// One forward-only schema step. The database schema is versioned with `PRAGMA user_version`,
/// independently of the app's marketing version.
public struct Migration: Sendable {
    public let version: Int
    public let statements: [String]

    public init(version: Int, statements: [String]) {
        self.version = version
        self.statements = statements
    }
}

public enum Schema {
    /// Schema versions shipped so far. Append new migrations; never edit a shipped one.
    public static let migrations: [Migration] = [
        Migration(version: 1, statements: [
            """
            CREATE TABLE meta (
                key TEXT PRIMARY KEY,
                value BLOB NOT NULL
            )
            """,
            // Plaintext columns are limited to what ordering, retention, pinning, de-duplication
            // and storage accounting need. All descriptive content lives in the encrypted `meta` blob.
            """
            CREATE TABLE items (
                id TEXT PRIMARY KEY,
                created_at REAL NOT NULL,
                last_used_at REAL NOT NULL,
                pinned INTEGER NOT NULL DEFAULT 0,
                pinned_at REAL,
                fingerprint BLOB NOT NULL,
                payload_bytes INTEGER NOT NULL,
                stored_bytes INTEGER NOT NULL,
                has_thumbnail INTEGER NOT NULL DEFAULT 0,
                meta BLOB NOT NULL
            )
            """,
            "CREATE UNIQUE INDEX items_fingerprint ON items(fingerprint)",
            "CREATE INDEX items_recency ON items(pinned, last_used_at)",
            """
            CREATE TABLE payloads (
                item_id TEXT PRIMARY KEY REFERENCES items(id) ON DELETE CASCADE,
                blob BLOB NOT NULL
            )
            """,
            """
            CREATE TABLE thumbnails (
                item_id TEXT PRIMARY KEY REFERENCES items(id) ON DELETE CASCADE,
                blob BLOB NOT NULL
            )
            """,
        ]),
    ]

    public static var latestVersion: Int { migrations.map(\.version).max() ?? 0 }

    /// Applies pending migrations, each in its own transaction together with its version bump.
    static func migrate(_ db: SQLiteDatabase, migrations: [Migration]) throws -> Int {
        let current = try db.scalarInt("PRAGMA user_version")
        let latest = migrations.map(\.version).max() ?? 0
        if current > latest { throw RepositoryError.newerSchema(current) }
        for migration in migrations.sorted(by: { $0.version < $1.version }) where migration.version > current {
            try db.transaction {
                for statement in migration.statements { try db.execute(statement) }
                try db.execute("PRAGMA user_version = \(migration.version)")
            }
        }
        return try db.scalarInt("PRAGMA user_version")
    }
}
