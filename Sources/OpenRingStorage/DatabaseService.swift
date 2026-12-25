import Foundation
import SQLite3
import OpenRingCore

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// SQLite errors with descriptive failure reasons.
public enum SQLiteStorageError: Error, LocalizedError, Sendable, Equatable {
    case connectionFailed(String)
    case executionFailed(String)
    case prepareFailed(String)
    case stepFailed(String)
    case queryFailed(String)
    case migrationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .connectionFailed(let msg): return "SQLite connection error: \(msg)"
        case .executionFailed(let msg): return "SQLite execution error: \(msg)"
        case .prepareFailed(let msg): return "SQLite prepare statement error: \(msg)"
        case .stepFailed(let msg): return "SQLite step error: \(msg)"
        case .queryFailed(let msg): return "SQLite query error: \(msg)"
        case .migrationFailed(let msg): return "SQLite migration error: \(msg)"
        }
    }
}

/// Canonical error alias used across storage callers.
public typealias DatabaseError = SQLiteStorageError

/// Swift 6 isolated actor managing local persistence using native SQLite3 in Write-Ahead Logging (WAL) mode.
/// Zero external package dependencies. Thread-safe write serialization and high-performance range queries.
public actor DatabaseService {
    private nonisolated(unsafe) var db: OpaquePointer?
    private var transactionDepth: Int = 0
    public let databasePath: String
    public let fileProtectionLevel: String
    public let logger: DiagnosticLogger

    /// Returns the canonical `sqlite3_open_v2` flags, enabling native Apple hardware AES-256 Data Protection
    /// (`SQLITE_OPEN_FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION`) for on-disk iOS stores so locked-screen
    /// `willRestoreState` background BLE syncs work reliably after first unlock (`v1.0`, FR-DAT-01 / DEC-021).
    public static func sqliteOpenFlags(inMemory: Bool) -> Int32 {
        var flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        #if os(iOS)
        if !inMemory {
            flags |= SQLITE_OPEN_FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION
        }
        #endif
        return flags
    }

    /// Initializes DatabaseService with an in-memory database or persistent file.
    /// - Parameters:
    ///   - inMemory: When true, opens an isolated `:memory:` database (ideal for tests).
    ///   - customPath: Optional custom path. If omitted and `inMemory` is false, stores in Application Support.
    ///   - logger: Diagnostic logger for recording initialization, migration, and SQL error telemetry.
    public init(
        inMemory: Bool = false,
        customPath: String? = nil,
        logger: DiagnosticLogger = .shared
    ) throws {
        self.logger = logger

        if inMemory {
            self.databasePath = ":memory:"
            self.fileProtectionLevel = "In-Memory (Ephemeral)"
        } else if let customPath = customPath {
            self.databasePath = customPath
            let parentURL = URL(fileURLWithPath: customPath).deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)
            #if os(iOS)
            Self.applyDirectoryProtection(at: parentURL, logger: logger)
            self.fileProtectionLevel = "Apple Data Protection (After First Unlock)"
            #else
            self.fileProtectionLevel = "macOS FileVault / APFS"
            #endif
        } else {
            let fileManager = FileManager.default
            let appSupportURL = try fileManager.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            ).appendingPathComponent("openring", isDirectory: true)

            try fileManager.createDirectory(at: appSupportURL, withIntermediateDirectories: true)
            #if os(iOS)
            Self.applyDirectoryProtection(at: appSupportURL, logger: logger)
            self.fileProtectionLevel = "Apple Data Protection (After First Unlock)"
            #else
            self.fileProtectionLevel = "macOS FileVault / APFS"
            #endif
            self.databasePath = appSupportURL.appendingPathComponent("openring.sqlite").path
        }

        var connection: OpaquePointer?
        let flags = Self.sqliteOpenFlags(inMemory: inMemory)
        if sqlite3_open_v2(self.databasePath, &connection, flags, nil) != SQLITE_OK {
            let errMsg = connection != nil ? String(cString: sqlite3_errmsg(connection)) : "Unknown"
            sqlite3_close_v2(connection)
            logger.logAsync(.database, level: .error, "Failed to open SQLite database at '\(self.databasePath)': \(errMsg)")
            throw DatabaseError.connectionFailed(errMsg)
        }
        self.db = connection

        do {
            try Self.configurePragmas(db: connection, logger: logger)
            try Self.runMigrations(db: connection, logger: logger)
            #if os(iOS)
            if !inMemory {
                Self.applyDatabaseFileProtection(databasePath: self.databasePath, logger: logger)
            }
            #endif
            logger.logAsync(.database, level: .info, "Initialized SQLite database at '\(self.databasePath)' (protection=\(self.fileProtectionLevel))")
        } catch {
            sqlite3_close_v2(connection)
            self.db = nil
            logger.logAsync(.database, level: .error, "Database startup failed for '\(self.databasePath)': \(error.localizedDescription)")
            throw error
        }
    }

    #if os(iOS)
    private static func applyDirectoryProtection(at directoryURL: URL, logger: DiagnosticLogger) {
        do {
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: directoryURL.path
            )
        } catch {
            logger.logAsync(.database, level: .warning, "Failed to apply iOS Data Protection to '\(directoryURL.path)': \(error.localizedDescription)")
        }
    }

    private static func applyDatabaseFileProtection(databasePath: String, logger: DiagnosticLogger) {
        let fm = FileManager.default
        for path in [databasePath, "\(databasePath)-wal", "\(databasePath)-shm"] where fm.fileExists(atPath: path) {
            do {
                try fm.setAttributes(
                    [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                    ofItemAtPath: path
                )
            } catch {
                logger.logAsync(.database, level: .warning, "Failed to apply iOS Data Protection to '\(path)': \(error.localizedDescription)")
            }
        }
    }
    #endif

    deinit {
        if let db = db {
            sqlite3_close_v2(db)
        }
    }

    // MARK: - Configuration & Migrations

    private static func configurePragmas(db: OpaquePointer?, logger: DiagnosticLogger) throws {
        try execute(sql: "PRAGMA journal_mode = WAL;", db: db, logger: logger)
        try execute(sql: "PRAGMA synchronous = NORMAL;", db: db, logger: logger)
        try execute(sql: "PRAGMA foreign_keys = ON;", db: db, logger: logger)
        sqlite3_busy_timeout(db, 5000)
    }

    private static func execute(sql: String, db: OpaquePointer?, logger: DiagnosticLogger) throws {
        guard let db = db else {
            let msg = "Database closed"
            logger.logAsync(.database, level: .error, msg)
            throw DatabaseError.connectionFailed(msg)
        }
        var errorMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errorMsg)
        if rc != SQLITE_OK {
            let msg = errorMsg != nil ? String(cString: errorMsg!) : String(cString: sqlite3_errmsg(db))
            sqlite3_free(errorMsg)
            logger.logAsync(.database, level: .error, "SQLite exec failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
    }

    private func execute(sql: String) throws {
        try Self.execute(sql: sql, db: db, logger: logger)
    }

    private static func hasMigration(_ version: String, db: OpaquePointer?, logger: DiagnosticLogger) throws -> Bool {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let checkSql = "SELECT 1 FROM schema_migrations WHERE version = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, checkSql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "Migration check prepare failed for '\(version)': \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, (version as NSString).utf8String, -1, SQLITE_TRANSIENT)
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW {
            return true
        } else if rc == SQLITE_DONE {
            return false
        } else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "Migration check step failed for '\(version)': \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
    }

    private static func tableHasColumn(
        _ tableName: String,
        column: String,
        db: OpaquePointer?,
        logger: DiagnosticLogger
    ) throws -> Bool {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = "PRAGMA table_info(\(tableName));"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "PRAGMA table_info(\(tableName)) prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            if let colPtr = sqlite3_column_text(stmt, 1), String(cString: colPtr) == column {
                return true
            }
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "PRAGMA table_info(\(tableName)) step failed: \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return false
    }

    private static func runMigrations(db: OpaquePointer?, logger: DiagnosticLogger) throws {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }

        try execute(sql: """
            CREATE TABLE IF NOT EXISTS schema_migrations (
                version TEXT PRIMARY KEY,
                applied_at INTEGER NOT NULL
            );
        """, db: db, logger: logger)

        // Migration v1: Initial core schema
        if !(try hasMigration("v1_initial_schema", db: db, logger: logger)) {
            try execute(sql: "BEGIN TRANSACTION;", db: db, logger: logger)
            do {
                // 1. Raw Ingestion Log
                try execute(sql: """
                    CREATE TABLE IF NOT EXISTS \(RawIngestionRecord.databaseTableName) (
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        receivedTimestamp INTEGER NOT NULL,
                        packetType INTEGER NOT NULL,
                        sequenceId INTEGER NOT NULL,
                        framePayload BLOB NOT NULL
                    );
                """, db: db, logger: logger)
                try execute(
                    sql: "CREATE INDEX IF NOT EXISTS idx_raw_sequence ON \(RawIngestionRecord.databaseTableName) (sequenceId, receivedTimestamp);",
                    db: db,
                    logger: logger
                )

                // 2. Biometric Samples
                try execute(sql: """
                    CREATE TABLE IF NOT EXISTS \(BiometricSampleRecord.databaseTableName) (
                        timestamp INTEGER PRIMARY KEY,
                        heartRateBpm REAL NOT NULL,
                        rmssdMs REAL NOT NULL,
                        motionIntensity REAL NOT NULL,
                        ppgSignalQuality REAL NOT NULL
                    );
                """, db: db, logger: logger)
                try execute(
                    sql: "CREATE INDEX IF NOT EXISTS idx_samples_timestamp ON \(BiometricSampleRecord.databaseTableName) (timestamp);",
                    db: db,
                    logger: logger
                )

                // 3. Temperature Telemetry
                try execute(sql: """
                    CREATE TABLE IF NOT EXISTS \(TemperatureTelemetryRecord.databaseTableName) (
                        timestamp INTEGER PRIMARY KEY,
                        rawCelsius REAL NOT NULL,
                        baselineOffsetCelsius REAL NOT NULL
                    );
                """, db: db, logger: logger)
                try execute(
                    sql: "CREATE INDEX IF NOT EXISTS idx_temp_timestamp ON \(TemperatureTelemetryRecord.databaseTableName) (timestamp);",
                    db: db,
                    logger: logger
                )

                // 4. Sleep Episodes
                try execute(sql: """
                    CREATE TABLE IF NOT EXISTS \(SleepEpisodeRecord.databaseTableName) (
                        sessionId TEXT PRIMARY KEY,
                        startTime INTEGER NOT NULL,
                        endTime INTEGER NOT NULL,
                        durationSeconds INTEGER NOT NULL,
                        efficiencyRatio REAL NOT NULL,
                        deepSleepSeconds INTEGER NOT NULL,
                        remSleepSeconds INTEGER NOT NULL,
                        lightSleepSeconds INTEGER NOT NULL,
                        awakeSeconds INTEGER NOT NULL,
                        lowestHeartRate INTEGER NOT NULL,
                        averageHeartRate REAL NOT NULL,
                        averageRmssd REAL NOT NULL,
                        temperatureDeviation REAL NOT NULL
                    );
                """, db: db, logger: logger)
                try execute(
                    sql: "CREATE INDEX IF NOT EXISTS idx_sleep_start ON \(SleepEpisodeRecord.databaseTableName) (startTime);",
                    db: db,
                    logger: logger
                )
                try execute(
                    sql: "CREATE INDEX IF NOT EXISTS idx_sleep_end ON \(SleepEpisodeRecord.databaseTableName) (endTime);",
                    db: db,
                    logger: logger
                )

                // 5. Daily Evaluations
                try execute(sql: """
                    CREATE TABLE IF NOT EXISTS \(DailyEvaluationRecord.databaseTableName) (
                        evaluationDate TEXT PRIMARY KEY,
                        readinessScore INTEGER NOT NULL,
                        sleepScore INTEGER NOT NULL,
                        rhrBaseline REAL NOT NULL,
                        hrvBaseline REAL NOT NULL,
                        aiSynthesisMarkdown TEXT,
                        aiModelTag TEXT,
                        generatedAt INTEGER NOT NULL
                    );
                """, db: db, logger: logger)

                let now = Int64(Date().timeIntervalSince1970 * 1000)
                try execute(
                    sql: "INSERT INTO schema_migrations (version, applied_at) VALUES ('v1_initial_schema', \(now));",
                    db: db,
                    logger: logger
                )
                try execute(sql: "COMMIT;", db: db, logger: logger)
                logger.logAsync(.database, level: .info, "Applied migration v1_initial_schema")
            } catch {
                try? execute(sql: "ROLLBACK;", db: db, logger: logger)
                logger.logAsync(.database, level: .error, "Migration v1_initial_schema rolled back: \(error.localizedDescription)")
                throw DatabaseError.migrationFailed("v1_initial_schema: \(error.localizedDescription)")
            }
        }

        // Migration v2: Persist rolling temperatureBaseline & hardware sleepStagesEncoded
        if !(try hasMigration("v2_testable_columns", db: db, logger: logger)) {
            try execute(sql: "BEGIN TRANSACTION;", db: db, logger: logger)
            do {
                if !(try tableHasColumn(DailyEvaluationRecord.databaseTableName, column: "temperatureBaseline", db: db, logger: logger)) {
                    try execute(
                        sql: "ALTER TABLE \(DailyEvaluationRecord.databaseTableName) ADD COLUMN temperatureBaseline REAL;",
                        db: db,
                        logger: logger
                    )
                }

                if !(try tableHasColumn(SleepEpisodeRecord.databaseTableName, column: "sleepStagesEncoded", db: db, logger: logger)) {
                    try execute(
                        sql: "ALTER TABLE \(SleepEpisodeRecord.databaseTableName) ADD COLUMN sleepStagesEncoded TEXT;",
                        db: db,
                        logger: logger
                    )
                }

                let now = Int64(Date().timeIntervalSince1970 * 1000)
                try execute(
                    sql: "INSERT INTO schema_migrations (version, applied_at) VALUES ('v2_testable_columns', \(now));",
                    db: db,
                    logger: logger
                )
                try execute(sql: "COMMIT;", db: db, logger: logger)
                logger.logAsync(.database, level: .info, "Applied migration v2_testable_columns")
            } catch {
                try? execute(sql: "ROLLBACK;", db: db, logger: logger)
                logger.logAsync(.database, level: .error, "Migration v2_testable_columns rolled back: \(error.localizedDescription)")
                throw DatabaseError.migrationFailed("v2_testable_columns: \(error.localizedDescription)")
            }
        }

        // Migration v3: Drop redundant PK indexes, add raw tag inspector index, and enable lossless raw dedupe
        if !(try hasMigration("v3_storage_hardening", db: db, logger: logger)) {
            try execute(sql: "BEGIN TRANSACTION;", db: db, logger: logger)
            do {
                try execute(sql: "DROP INDEX IF EXISTS idx_samples_timestamp;", db: db, logger: logger)
                try execute(sql: "DROP INDEX IF EXISTS idx_temp_timestamp;", db: db, logger: logger)
                try execute(
                    sql: "CREATE INDEX IF NOT EXISTS idx_raw_tag_id ON \(RawIngestionRecord.databaseTableName) (packetType, id DESC);",
                    db: db,
                    logger: logger
                )

                if !(try tableHasColumn(RawIngestionRecord.databaseTableName, column: "ringTimestampDecisec", db: db, logger: logger)) {
                    try execute(
                        sql: "ALTER TABLE \(RawIngestionRecord.databaseTableName) ADD COLUMN ringTimestampDecisec INTEGER;",
                        db: db,
                        logger: logger
                    )
                }

                // Deduplicate any existing rows that carry ringTimestampDecisec before creating partial unique index
                try execute(
                    sql: """
                        DELETE FROM \(RawIngestionRecord.databaseTableName)
                        WHERE ringTimestampDecisec IS NOT NULL
                          AND id NOT IN (
                              SELECT MIN(id)
                              FROM \(RawIngestionRecord.databaseTableName)
                              WHERE ringTimestampDecisec IS NOT NULL
                              GROUP BY packetType, ringTimestampDecisec, framePayload
                          );
                    """,
                    db: db,
                    logger: logger
                )

                try execute(
                    sql: """
                        CREATE UNIQUE INDEX IF NOT EXISTS idx_raw_dedupe
                        ON \(RawIngestionRecord.databaseTableName) (packetType, ringTimestampDecisec, framePayload)
                        WHERE ringTimestampDecisec IS NOT NULL;
                    """,
                    db: db,
                    logger: logger
                )

                let now = Int64(Date().timeIntervalSince1970 * 1000)
                try execute(
                    sql: "INSERT INTO schema_migrations (version, applied_at) VALUES ('v3_storage_hardening', \(now));",
                    db: db,
                    logger: logger
                )
                try execute(sql: "COMMIT;", db: db, logger: logger)
                logger.logAsync(.database, level: .info, "Applied migration v3_storage_hardening")
            } catch {
                try? execute(sql: "ROLLBACK;", db: db, logger: logger)
                logger.logAsync(.database, level: .error, "Migration v3_storage_hardening rolled back: \(error.localizedDescription)")
                throw DatabaseError.migrationFailed("v3_storage_hardening: \(error.localizedDescription)")
            }
        }

        // Migration v4: DEC-024 dual-window 60d baselines, Recovery Index, and Sleep/Readiness contributor JSON
        if !(try hasMigration("v4_dec024_scoring_v2", db: db, logger: logger)) {
            try execute(sql: "BEGIN TRANSACTION;", db: db, logger: logger)
            do {
                let columnsToAdd: [(name: String, type: String)] = [
                    ("rhr_baseline_60d", "REAL"),
                    ("hrv_baseline_60d", "REAL"),
                    ("sleep_duration_baseline_14d", "REAL"),
                    ("sleep_duration_baseline_60d", "REAL"),
                    ("recovery_index_hours", "REAL"),
                    ("sleep_contributors_json", "TEXT"),
                    ("readiness_contributors_json", "TEXT")
                ]
                for col in columnsToAdd {
                    if !(try tableHasColumn(DailyEvaluationRecord.databaseTableName, column: col.name, db: db, logger: logger)) {
                        try execute(
                            sql: "ALTER TABLE \(DailyEvaluationRecord.databaseTableName) ADD COLUMN \(col.name) \(col.type);",
                            db: db,
                            logger: logger
                        )
                    }
                }

                let now = Int64(Date().timeIntervalSince1970 * 1000)
                try execute(
                    sql: "INSERT INTO schema_migrations (version, applied_at) VALUES ('v4_dec024_scoring_v2', \(now));",
                    db: db,
                    logger: logger
                )
                try execute(sql: "COMMIT;", db: db, logger: logger)
                logger.logAsync(.database, level: .info, "Applied migration v4_dec024_scoring_v2")
            } catch {
                try? execute(sql: "ROLLBACK;", db: db, logger: logger)
                logger.logAsync(.database, level: .error, "Migration v4_dec024_scoring_v2 rolled back: \(error.localizedDescription)")
                throw DatabaseError.migrationFailed("v4_dec024_scoring_v2: \(error.localizedDescription)")
            }
        }

        // Migration v5: Nocturnal respiratory rate (0x6A) on sleep_episodes and daily_evaluations
        if !(try hasMigration("v5_respiratory_rate", db: db, logger: logger)) {
            try execute(sql: "BEGIN TRANSACTION;", db: db, logger: logger)
            do {
                if !(try tableHasColumn(SleepEpisodeRecord.databaseTableName, column: "average_respiratory_rate", db: db, logger: logger)) {
                    try execute(
                        sql: "ALTER TABLE \(SleepEpisodeRecord.databaseTableName) ADD COLUMN average_respiratory_rate REAL;",
                        db: db,
                        logger: logger
                    )
                }

                let evalRespColumns: [(name: String, type: String)] = [
                    ("nocturnal_respiratory_rate", "REAL"),
                    ("respiratory_rate_baseline", "REAL")
                ]
                for col in evalRespColumns {
                    if !(try tableHasColumn(DailyEvaluationRecord.databaseTableName, column: col.name, db: db, logger: logger)) {
                        try execute(
                            sql: "ALTER TABLE \(DailyEvaluationRecord.databaseTableName) ADD COLUMN \(col.name) \(col.type);",
                            db: db,
                            logger: logger
                        )
                    }
                }

                let now = Int64(Date().timeIntervalSince1970 * 1000)
                try execute(
                    sql: "INSERT INTO schema_migrations (version, applied_at) VALUES ('v5_respiratory_rate', \(now));",
                    db: db,
                    logger: logger
                )
                try execute(sql: "COMMIT;", db: db, logger: logger)
                logger.logAsync(.database, level: .info, "Applied migration v5_respiratory_rate")
            } catch {
                try? execute(sql: "ROLLBACK;", db: db, logger: logger)
                logger.logAsync(.database, level: .error, "Migration v5_respiratory_rate rolled back: \(error.localizedDescription)")
                throw DatabaseError.migrationFailed("v5_respiratory_rate: \(error.localizedDescription)")
            }
        }

        // Migration v6: AI synthesis generation timestamp & overnight source metadata (stale coaching detection)
        if !(try hasMigration("v6_ai_synthesis_metadata", db: db, logger: logger)) {
            try execute(sql: "BEGIN TRANSACTION;", db: db, logger: logger)
            do {
                let aiMetaColumns: [(name: String, type: String)] = [
                    ("ai_synthesis_generated_at", "INTEGER"),
                    ("ai_synthesis_source", "TEXT")
                ]
                for col in aiMetaColumns {
                    if !(try tableHasColumn(DailyEvaluationRecord.databaseTableName, column: col.name, db: db, logger: logger)) {
                        try execute(
                            sql: "ALTER TABLE \(DailyEvaluationRecord.databaseTableName) ADD COLUMN \(col.name) \(col.type);",
                            db: db,
                            logger: logger
                        )
                    }
                }

                let now = Int64(Date().timeIntervalSince1970 * 1000)
                try execute(
                    sql: "INSERT INTO schema_migrations (version, applied_at) VALUES ('v6_ai_synthesis_metadata', \(now));",
                    db: db,
                    logger: logger
                )
                try execute(sql: "COMMIT;", db: db, logger: logger)
                logger.logAsync(.database, level: .info, "Applied migration v6_ai_synthesis_metadata")
            } catch {
                try? execute(sql: "ROLLBACK;", db: db, logger: logger)
                logger.logAsync(.database, level: .error, "Migration v6_ai_synthesis_metadata rolled back: \(error.localizedDescription)")
                throw DatabaseError.migrationFailed("v6_ai_synthesis_metadata: \(error.localizedDescription)")
            }
        }

        // Migration v7: Daily Steps Counter & 1-minute activity MET intervals (DEC-022, DEC-027)
        if !(try hasMigration("v7_activity_steps", db: db, logger: logger)) {
            try execute(sql: "BEGIN TRANSACTION;", db: db, logger: logger)
            do {
                try execute(sql: """
                    CREATE TABLE IF NOT EXISTS \(ActivityIntervalRecord.databaseTableName) (
                        timestampMs INTEGER PRIMARY KEY,
                        metValue REAL NOT NULL,
                        estimatedSteps INTEGER NOT NULL,
                        activeSeconds INTEGER NOT NULL,
                        activeCalories REAL NOT NULL,
                        source TEXT NOT NULL
                    );
                """, db: db, logger: logger)
                try execute(
                    sql: "CREATE INDEX IF NOT EXISTS idx_activity_ts ON \(ActivityIntervalRecord.databaseTableName) (timestampMs);",
                    db: db,
                    logger: logger
                )

                let now = Int64(Date().timeIntervalSince1970 * 1000)
                try execute(
                    sql: "INSERT INTO schema_migrations (version, applied_at) VALUES ('v7_activity_steps', \(now));",
                    db: db,
                    logger: logger
                )
                try execute(sql: "COMMIT;", db: db, logger: logger)
                logger.logAsync(.database, level: .info, "Applied migration v7_activity_steps")
            } catch {
                try? execute(sql: "ROLLBACK;", db: db, logger: logger)
                logger.logAsync(.database, level: .error, "Migration v7_activity_steps rolled back: \(error.localizedDescription)")
                throw DatabaseError.migrationFailed("v7_activity_steps: \(error.localizedDescription)")
            }
        }

        // Migration v8: Sleep Firmware Calibration (DEC-030) — biometric source isolation & raw 30s / firmware sleep metadata
        if !(try hasMigration("v8_sleep_firmware_calibration", db: db, logger: logger)) {
            try execute(sql: "BEGIN TRANSACTION;", db: db, logger: logger)
            do {
                if !(try tableHasColumn(BiometricSampleRecord.databaseTableName, column: "source", db: db, logger: logger)) {
                    try execute(
                        sql: "ALTER TABLE \(BiometricSampleRecord.databaseTableName) ADD COLUMN source TEXT;",
                        db: db,
                        logger: logger
                    )
                }

                let sleepCalibrationColumns: [(name: String, type: String)] = [
                    ("firmwareSleepScore", "INTEGER"),
                    ("firmwareContributorsJson", "TEXT"),
                    ("rawWakeTransitionsPerHour", "REAL"),
                    ("rawLatencyMinutes", "REAL"),
                    ("rawHighMotionBurstRatio", "REAL")
                ]
                for col in sleepCalibrationColumns {
                    if !(try tableHasColumn(SleepEpisodeRecord.databaseTableName, column: col.name, db: db, logger: logger)) {
                        try execute(
                            sql: "ALTER TABLE \(SleepEpisodeRecord.databaseTableName) ADD COLUMN \(col.name) \(col.type);",
                            db: db,
                            logger: logger
                        )
                    }
                }

                let now = Int64(Date().timeIntervalSince1970 * 1000)
                try execute(
                    sql: "INSERT INTO schema_migrations (version, applied_at) VALUES ('v8_sleep_firmware_calibration', \(now));",
                    db: db,
                    logger: logger
                )
                try execute(sql: "COMMIT;", db: db, logger: logger)
                logger.logAsync(.database, level: .info, "Applied migration v8_sleep_firmware_calibration")
            } catch {
                try? execute(sql: "ROLLBACK;", db: db, logger: logger)
                logger.logAsync(.database, level: .error, "Migration v8_sleep_firmware_calibration rolled back: \(error.localizedDescription)")
                throw DatabaseError.migrationFailed("v8_sleep_firmware_calibration: \(error.localizedDescription)")
            }
        }

        // Migration v9: Workout Tracking Sessions & Live HR Sample Series (v0.8)
        if !(try hasMigration("v9_workout_sessions", db: db, logger: logger)) {
            try execute(sql: "BEGIN TRANSACTION;", db: db, logger: logger)
            do {
                try execute(sql: """
                    CREATE TABLE IF NOT EXISTS \(WorkoutSessionRecord.databaseTableName) (
                        sessionId TEXT PRIMARY KEY,
                        activityType TEXT NOT NULL,
                        status TEXT NOT NULL,
                        startTime INTEGER NOT NULL,
                        endTime INTEGER,
                        activeDurationSeconds INTEGER NOT NULL DEFAULT 0,
                        pausedDurationSeconds INTEGER NOT NULL DEFAULT 0,
                        pauseIntervalsJson TEXT,
                        maxHrUsed INTEGER NOT NULL DEFAULT 190,
                        averageHeartRate REAL NOT NULL DEFAULT 0.0,
                        maxHeartRate INTEGER NOT NULL DEFAULT 0,
                        minHeartRate INTEGER NOT NULL DEFAULT 0,
                        sampleCount INTEGER NOT NULL DEFAULT 0,
                        zone1Seconds INTEGER NOT NULL DEFAULT 0,
                        zone2Seconds INTEGER NOT NULL DEFAULT 0,
                        zone3Seconds INTEGER NOT NULL DEFAULT 0,
                        zone4Seconds INTEGER NOT NULL DEFAULT 0,
                        zone5Seconds INTEGER NOT NULL DEFAULT 0,
                        estimatedCalories REAL NOT NULL DEFAULT 0.0,
                        source TEXT NOT NULL DEFAULT 'live_0x22',
                        notes TEXT,
                        lastCheckpointedAt INTEGER NOT NULL
                    );
                """, db: db, logger: logger)
                try execute(
                    sql: "CREATE INDEX IF NOT EXISTS idx_workout_sessions_start ON \(WorkoutSessionRecord.databaseTableName) (startTime DESC);",
                    db: db,
                    logger: logger
                )
                try execute(
                    sql: "CREATE INDEX IF NOT EXISTS idx_workout_sessions_status ON \(WorkoutSessionRecord.databaseTableName) (status);",
                    db: db,
                    logger: logger
                )
                try execute(sql: """
                    CREATE TABLE IF NOT EXISTS \(WorkoutHRSampleRecord.databaseTableName) (
                        sessionId TEXT NOT NULL,
                        timestampMs INTEGER NOT NULL,
                        heartRateBpm REAL NOT NULL,
                        ibiMs INTEGER,
                        signalQuality REAL NOT NULL DEFAULT 1.0,
                        hrZone INTEGER NOT NULL DEFAULT 1,
                        PRIMARY KEY (sessionId, timestampMs),
                        FOREIGN KEY (sessionId) REFERENCES \(WorkoutSessionRecord.databaseTableName)(sessionId) ON DELETE CASCADE
                    );
                """, db: db, logger: logger)

                let now = Int64(Date().timeIntervalSince1970 * 1000)
                try execute(
                    sql: "INSERT INTO schema_migrations (version, applied_at) VALUES ('v9_workout_sessions', \(now));",
                    db: db,
                    logger: logger
                )
                try execute(sql: "COMMIT;", db: db, logger: logger)
                logger.logAsync(.database, level: .info, "Applied migration v9_workout_sessions")
            } catch {
                try? execute(sql: "ROLLBACK;", db: db, logger: logger)
                logger.logAsync(.database, level: .error, "Migration v9_workout_sessions rolled back: \(error.localizedDescription)")
                throw DatabaseError.migrationFailed("v9_workout_sessions: \(error.localizedDescription)")
            }
        }

        // Migration v10: Overnight SpO2 (`0x6F`/`0x70`) & Daytime Stress Foundation (v0.9)
        if !(try hasMigration("v10_spo2_and_stress", db: db, logger: logger)) {
            try execute(sql: "BEGIN TRANSACTION;", db: db, logger: logger)
            do {
                try execute(sql: """
                    CREATE TABLE IF NOT EXISTS \(SpO2SampleRecord.databaseTableName) (
                        timestamp INTEGER PRIMARY KEY,
                        spo2Percent REAL NOT NULL,
                        qualityOrFlags INTEGER NOT NULL DEFAULT 0,
                        tag INTEGER NOT NULL
                    );
                """, db: db, logger: logger)
                try execute(
                    sql: "CREATE INDEX IF NOT EXISTS idx_spo2_ts ON \(SpO2SampleRecord.databaseTableName) (timestamp);",
                    db: db,
                    logger: logger
                )

                let sleepSpO2Columns: [(name: String, type: String)] = [
                    ("averageSpO2", "REAL"),
                    ("lowestSpO2", "REAL"),
                    ("spo2SampleCount", "INTEGER"),
                    ("breathingRegularityTier", "TEXT")
                ]
                for col in sleepSpO2Columns {
                    if !(try tableHasColumn(SleepEpisodeRecord.databaseTableName, column: col.name, db: db, logger: logger)) {
                        try execute(
                            sql: "ALTER TABLE \(SleepEpisodeRecord.databaseTableName) ADD COLUMN \(col.name) \(col.type);",
                            db: db,
                            logger: logger
                        )
                    }
                }

                let evalSpO2Columns: [(name: String, type: String)] = [
                    ("overnight_spo2_avg", "REAL"),
                    ("breathing_regularity_tier", "TEXT")
                ]
                for col in evalSpO2Columns {
                    if !(try tableHasColumn(DailyEvaluationRecord.databaseTableName, column: col.name, db: db, logger: logger)) {
                        try execute(
                            sql: "ALTER TABLE \(DailyEvaluationRecord.databaseTableName) ADD COLUMN \(col.name) \(col.type);",
                            db: db,
                            logger: logger
                        )
                    }
                }

                let now = Int64(Date().timeIntervalSince1970 * 1000)
                try execute(
                    sql: "INSERT INTO schema_migrations (version, applied_at) VALUES ('v10_spo2_and_stress', \(now));",
                    db: db,
                    logger: logger
                )
                try execute(sql: "COMMIT;", db: db, logger: logger)
                logger.logAsync(.database, level: .info, "Applied migration v10_spo2_and_stress")
            } catch {
                try? execute(sql: "ROLLBACK;", db: db, logger: logger)
                logger.logAsync(.database, level: .error, "Migration v10_spo2_and_stress rolled back: \(error.localizedDescription)")
                throw DatabaseError.migrationFailed("v10_spo2_and_stress: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Transaction Management

    /// Begins a SQLite transaction (or nested `SAVEPOINT` if a transaction is already active).
    public func beginTransaction() throws {
        if transactionDepth == 0 {
            try execute(sql: "BEGIN TRANSACTION;")
        } else {
            try execute(sql: "SAVEPOINT sp_\(transactionDepth);")
        }
        transactionDepth += 1
    }

    /// Commits the active SQLite transaction (or releases the innermost nested `SAVEPOINT`).
    public func commitTransaction() throws {
        guard transactionDepth > 0 else { return }
        let targetDepth = transactionDepth - 1
        if targetDepth == 0 {
            try execute(sql: "COMMIT;")
        } else {
            try execute(sql: "RELEASE SAVEPOINT sp_\(targetDepth);")
        }
        transactionDepth = targetDepth
    }

    /// Rolls back the active SQLite transaction (or reverts the innermost nested `SAVEPOINT`).
    public func rollbackTransaction() throws {
        guard transactionDepth > 0 else { return }
        let targetDepth = transactionDepth - 1
        transactionDepth = targetDepth
        if targetDepth == 0 {
            try execute(sql: "ROLLBACK;")
        } else {
            try execute(sql: "ROLLBACK TO SAVEPOINT sp_\(targetDepth); RELEASE SAVEPOINT sp_\(targetDepth);")
        }
    }

    /// Executes `body` inside an atomic SQLite transaction (nested-safe via `SAVEPOINT`), rolling back on throw.
    public func performTransaction(_ body: () throws -> Void) throws {
        try beginTransaction()
        do {
            try body()
            try commitTransaction()
        } catch {
            try? rollbackTransaction()
            throw error
        }
    }

    /// Backwards-compatible alias for `performTransaction(_:)`.
    public func executeInTransaction(_ block: () throws -> Void) throws {
        try performTransaction(block)
    }

    // MARK: - Persistence Operations

    /// Persists an incoming raw packet to `raw_ingestion_log`.
    public func saveRawPacket(_ record: RawIngestionRecord) throws {
        try saveRawPackets([record])
    }

    /// Batches raw packets into `raw_ingestion_log` inside an atomic transaction.
    /// Uses `INSERT OR IGNORE` with the partial unique index on `(packetType, ringTimestampDecisec, framePayload)`
    /// so overlapping BLE pagination boundaries and Full Re-Syncs do not duplicate stored raw frames.
    public func saveRawPackets(_ records: [RawIngestionRecord]) throws {
        guard !records.isEmpty else { return }
        try performTransaction {
            guard let db = self.db else { throw DatabaseError.connectionFailed("Database closed") }
            let sql = "INSERT OR IGNORE INTO \(RawIngestionRecord.databaseTableName) (receivedTimestamp, packetType, sequenceId, framePayload, ringTimestampDecisec) VALUES (?, ?, ?, ?, ?);"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                let msg = String(cString: sqlite3_errmsg(db))
                logger.logAsync(.database, level: .error, "saveRawPackets prepare failed: \(msg)")
                throw DatabaseError.prepareFailed(msg)
            }
            defer { sqlite3_finalize(stmt) }

            for record in records {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                sqlite3_bind_int64(stmt, 1, record.receivedTimestampMs)
                sqlite3_bind_int(stmt, 2, Int32(record.packetType))
                sqlite3_bind_int(stmt, 3, Int32(record.sequenceId))
                if record.framePayload.isEmpty {
                    sqlite3_bind_blob(stmt, 4, "", 0, SQLITE_TRANSIENT)
                } else {
                    _ = record.framePayload.withUnsafeBytes { ptr in
                        sqlite3_bind_blob(stmt, 4, ptr.baseAddress, Int32(record.framePayload.count), SQLITE_TRANSIENT)
                    }
                }
                if let ringTs = record.ringTimestampDecisec {
                    sqlite3_bind_int64(stmt, 5, ringTs)
                } else {
                    sqlite3_bind_null(stmt, 5)
                }

                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    let msg = String(cString: sqlite3_errmsg(db))
                    logger.logAsync(.database, level: .error, "saveRawPackets step failed: \(msg)")
                    throw DatabaseError.stepFailed(msg)
                }
            }
        }
    }

    /// Batches biometric samples into `biometric_samples` within a single atomic transaction.
    public func saveBiometricSamples(_ samples: [BiometricSampleRecord]) throws {
        guard !samples.isEmpty else { return }
        try performTransaction {
            guard let db = self.db else { throw DatabaseError.connectionFailed("Database closed") }
            let sql = """
                INSERT OR REPLACE INTO \(BiometricSampleRecord.databaseTableName)
                (timestamp, heartRateBpm, rmssdMs, motionIntensity, ppgSignalQuality, source)
                VALUES (?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                let msg = String(cString: sqlite3_errmsg(db))
                logger.logAsync(.database, level: .error, "saveBiometricSamples prepare failed: \(msg)")
                throw DatabaseError.prepareFailed(msg)
            }
            defer { sqlite3_finalize(stmt) }

            for sample in samples {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                sqlite3_bind_int64(stmt, 1, sample.timestamp)
                sqlite3_bind_double(stmt, 2, sample.heartRateBpm)
                sqlite3_bind_double(stmt, 3, sample.rmssdMs)
                sqlite3_bind_double(stmt, 4, sample.motionIntensity)
                sqlite3_bind_double(stmt, 5, sample.ppgSignalQuality)
                if let source = sample.source {
                    sqlite3_bind_text(stmt, 6, (source as NSString).utf8String, -1, SQLITE_TRANSIENT)
                } else {
                    sqlite3_bind_null(stmt, 6)
                }

                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    let msg = String(cString: sqlite3_errmsg(db))
                    logger.logAsync(.database, level: .error, "saveBiometricSamples step failed: \(msg)")
                    throw DatabaseError.stepFailed(msg)
                }
            }
        }
    }

    /// Persists a single nocturnal temperature telemetry record.
    public func saveTemperatureRecord(_ record: TemperatureTelemetryRecord) throws {
        try saveTemperatureRecords([record])
    }

    /// Batches temperature telemetry records into `temperature_telemetry` within a single atomic transaction.
    public func saveTemperatureRecords(_ records: [TemperatureTelemetryRecord]) throws {
        guard !records.isEmpty else { return }
        try performTransaction {
            guard let db = self.db else { throw DatabaseError.connectionFailed("Database closed") }
            let sql = "INSERT OR REPLACE INTO \(TemperatureTelemetryRecord.databaseTableName) (timestamp, rawCelsius, baselineOffsetCelsius) VALUES (?, ?, ?);"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                let msg = String(cString: sqlite3_errmsg(db))
                logger.logAsync(.database, level: .error, "saveTemperatureRecords prepare failed: \(msg)")
                throw DatabaseError.prepareFailed(msg)
            }
            defer { sqlite3_finalize(stmt) }

            for record in records {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                sqlite3_bind_int64(stmt, 1, record.timestamp)
                sqlite3_bind_double(stmt, 2, record.rawCelsius)
                sqlite3_bind_double(stmt, 3, record.baselineOffsetCelsius)

                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    let msg = String(cString: sqlite3_errmsg(db))
                    logger.logAsync(.database, level: .error, "saveTemperatureRecords step failed: \(msg)")
                    throw DatabaseError.stepFailed(msg)
                }
            }
        }
    }

    /// Persists a classified sleep episode record (including optional hardware sleep stages).
    public func saveSleepEpisode(_ episode: SleepEpisodeRecord) throws {
        try saveSleepEpisodes([episode])
    }

    /// Batches sleep episode records inside a single atomic transaction.
    public func saveSleepEpisodes(_ episodes: [SleepEpisodeRecord]) throws {
        guard !episodes.isEmpty else { return }
        try performTransaction {
            guard let db = self.db else { throw DatabaseError.connectionFailed("Database closed") }
            let sql = """
                INSERT OR REPLACE INTO \(SleepEpisodeRecord.databaseTableName)
                (sessionId, startTime, endTime, durationSeconds, efficiencyRatio, deepSleepSeconds, remSleepSeconds, lightSleepSeconds, awakeSeconds, lowestHeartRate, averageHeartRate, averageRmssd, temperatureDeviation, sleepStagesEncoded, average_respiratory_rate, firmwareSleepScore, firmwareContributorsJson, rawWakeTransitionsPerHour, rawLatencyMinutes, rawHighMotionBurstRatio, averageSpO2, lowestSpO2, spo2SampleCount, breathingRegularityTier)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                let msg = String(cString: sqlite3_errmsg(db))
                logger.logAsync(.database, level: .error, "saveSleepEpisodes prepare failed: \(msg)")
                throw DatabaseError.prepareFailed(msg)
            }
            defer { sqlite3_finalize(stmt) }

            for episode in episodes {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                sqlite3_bind_text(stmt, 1, (episode.sessionId as NSString).utf8String, -1, SQLITE_TRANSIENT)
                sqlite3_bind_int64(stmt, 2, episode.startTime)
                sqlite3_bind_int64(stmt, 3, episode.endTime)
                sqlite3_bind_int(stmt, 4, Int32(episode.durationSeconds))
                sqlite3_bind_double(stmt, 5, episode.efficiencyRatio)
                sqlite3_bind_int(stmt, 6, Int32(episode.deepSleepSeconds))
                sqlite3_bind_int(stmt, 7, Int32(episode.remSleepSeconds))
                sqlite3_bind_int(stmt, 8, Int32(episode.lightSleepSeconds))
                sqlite3_bind_int(stmt, 9, Int32(episode.awakeSeconds))
                sqlite3_bind_int(stmt, 10, Int32(episode.lowestHeartRate))
                sqlite3_bind_double(stmt, 11, episode.averageHeartRate)
                sqlite3_bind_double(stmt, 12, episode.averageRmssd)
                sqlite3_bind_double(stmt, 13, episode.temperatureDeviation)

                if let encodedStages = Self.encodeSleepStages(episode.sleepStages) {
                    sqlite3_bind_text(stmt, 14, (encodedStages as NSString).utf8String, -1, SQLITE_TRANSIENT)
                } else {
                    sqlite3_bind_null(stmt, 14)
                }

                if let avgRespRate = episode.averageRespiratoryRate {
                    sqlite3_bind_double(stmt, 15, avgRespRate)
                } else {
                    sqlite3_bind_null(stmt, 15)
                }

                if let fwScore = episode.firmwareSleepScore {
                    sqlite3_bind_int(stmt, 16, Int32(fwScore))
                } else {
                    sqlite3_bind_null(stmt, 16)
                }

                if let fwContribJSON = Self.encodeJSONString(episode.firmwareContributors) {
                    sqlite3_bind_text(stmt, 17, (fwContribJSON as NSString).utf8String, -1, SQLITE_TRANSIENT)
                } else {
                    sqlite3_bind_null(stmt, 17)
                }

                if let rawWakeRate = episode.rawWakeTransitionsPerHour {
                    sqlite3_bind_double(stmt, 18, rawWakeRate)
                } else {
                    sqlite3_bind_null(stmt, 18)
                }

                if let rawLatency = episode.rawLatencyMinutes {
                    sqlite3_bind_double(stmt, 19, rawLatency)
                } else {
                    sqlite3_bind_null(stmt, 19)
                }

                if let rawMotionRatio = episode.rawHighMotionBurstRatio {
                    sqlite3_bind_double(stmt, 20, rawMotionRatio)
                } else {
                    sqlite3_bind_null(stmt, 20)
                }

                if let avgSpO2 = episode.averageSpO2 {
                    sqlite3_bind_double(stmt, 21, avgSpO2)
                } else {
                    sqlite3_bind_null(stmt, 21)
                }

                if let lowSpO2 = episode.lowestSpO2 {
                    sqlite3_bind_double(stmt, 22, lowSpO2)
                } else {
                    sqlite3_bind_null(stmt, 22)
                }

                if let spo2Count = episode.spo2SampleCount {
                    sqlite3_bind_int(stmt, 23, Int32(spo2Count))
                } else {
                    sqlite3_bind_null(stmt, 23)
                }

                if let tier = episode.breathingRegularityTier {
                    sqlite3_bind_text(stmt, 24, (tier.rawValue as NSString).utf8String, -1, SQLITE_TRANSIENT)
                } else {
                    sqlite3_bind_null(stmt, 24)
                }

                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    let msg = String(cString: sqlite3_errmsg(db))
                    logger.logAsync(.database, level: .error, "saveSleepEpisodes step failed: \(msg)")
                    throw DatabaseError.stepFailed(msg)
                }
            }
        }
    }

    /// Persists 1-minute activity intervals atomically, enforcing `activity_0x50` precedence over `motion_0x47`.
    public func saveActivityIntervals(_ intervals: [ActivityIntervalRecord]) throws {
        guard !intervals.isEmpty else { return }
        try performTransaction {
            guard let db = self.db else { throw DatabaseError.connectionFailed("Database closed") }
            let sql = """
                INSERT INTO \(ActivityIntervalRecord.databaseTableName)
                (timestampMs, metValue, estimatedSteps, activeSeconds, activeCalories, source)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(timestampMs) DO UPDATE SET
                    metValue = excluded.metValue,
                    estimatedSteps = excluded.estimatedSteps,
                    activeSeconds = excluded.activeSeconds,
                    activeCalories = excluded.activeCalories,
                    source = excluded.source
                WHERE excluded.source = 'activity_0x50' OR \(ActivityIntervalRecord.databaseTableName).source != 'activity_0x50';
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                let msg = String(cString: sqlite3_errmsg(db))
                logger.logAsync(.database, level: .error, "saveActivityIntervals prepare failed: \(msg)")
                throw DatabaseError.prepareFailed(msg)
            }
            defer { sqlite3_finalize(stmt) }

            for interval in intervals {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                sqlite3_bind_int64(stmt, 1, interval.timestampMs)
                sqlite3_bind_double(stmt, 2, interval.metValue)
                sqlite3_bind_int(stmt, 3, Int32(interval.estimatedSteps))
                sqlite3_bind_int(stmt, 4, Int32(interval.activeSeconds))
                sqlite3_bind_double(stmt, 5, interval.activeCalories)
                sqlite3_bind_text(stmt, 6, (interval.source as NSString).utf8String, -1, SQLITE_TRANSIENT)

                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    let msg = String(cString: sqlite3_errmsg(db))
                    logger.logAsync(.database, level: .error, "saveActivityIntervals step failed: \(msg)")
                    throw DatabaseError.stepFailed(msg)
                }
            }
        }
    }

    /// Atomically persists an entire sync batch (raw packets, biometrics, temperatures, sleep episodes, activity intervals, and SpO2 samples)
    /// inside a single SQLite WAL transaction with zero actor suspension between statements.
    public func saveSyncBatch(
        rawPackets: [RawIngestionRecord],
        biometrics: [BiometricSampleRecord],
        temperatures: [TemperatureTelemetryRecord],
        sleepEpisodes: [SleepEpisodeRecord],
        activityIntervals: [ActivityIntervalRecord] = [],
        spo2Samples: [SpO2SampleRecord] = []
    ) throws {
        try performTransaction {
            if !rawPackets.isEmpty {
                try saveRawPackets(rawPackets)
            }
            if !biometrics.isEmpty {
                try saveBiometricSamples(biometrics)
            }
            if !temperatures.isEmpty {
                try saveTemperatureRecords(temperatures)
            }
            if !sleepEpisodes.isEmpty {
                try saveSleepEpisodes(sleepEpisodes)
            }
            if !activityIntervals.isEmpty {
                try saveActivityIntervals(activityIntervals)
            }
            if !spo2Samples.isEmpty {
                try saveSpO2Samples(spo2Samples)
            }
        }
    }

    /// Persists overnight blood oxygen (`0x6F`/`0x70`) samples atomically into `spo2_samples`.
    public func saveSpO2Samples(_ samples: [SpO2SampleRecord]) throws {
        guard !samples.isEmpty else { return }
        try performTransaction {
            guard let db = self.db else { throw DatabaseError.connectionFailed("Database closed") }
            let sql = """
                INSERT OR REPLACE INTO \(SpO2SampleRecord.databaseTableName)
                (timestamp, spo2Percent, qualityOrFlags, tag)
                VALUES (?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                let msg = String(cString: sqlite3_errmsg(db))
                logger.logAsync(.database, level: .error, "saveSpO2Samples prepare failed: \(msg)")
                throw DatabaseError.prepareFailed(msg)
            }
            defer { sqlite3_finalize(stmt) }

            for sample in samples {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                sqlite3_bind_int64(stmt, 1, sample.timestamp)
                sqlite3_bind_double(stmt, 2, sample.spo2Percent)
                sqlite3_bind_int(stmt, 3, Int32(sample.qualityOrFlags))
                sqlite3_bind_int(stmt, 4, Int32(sample.tag))

                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    let msg = String(cString: sqlite3_errmsg(db))
                    logger.logAsync(.database, level: .error, "saveSpO2Samples step failed: \(msg)")
                    throw DatabaseError.stepFailed(msg)
                }
            }
        }
    }

    /// Queries persisted SpO2 samples inside `[startMs, endMs]`, ordered chronologically ASC.
    public func fetchSpO2Samples(from startMs: Int64, to endMs: Int64) throws -> [SpO2SampleRecord] {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = """
            SELECT timestamp, spo2Percent, qualityOrFlags, tag
            FROM \(SpO2SampleRecord.databaseTableName)
            WHERE timestamp >= ? AND timestamp <= ?
            ORDER BY timestamp ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchSpO2Samples prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int64(stmt, 1, startMs)
        sqlite3_bind_int64(stmt, 2, endMs)

        var results: [SpO2SampleRecord] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            results.append(SpO2SampleRecord(
                timestamp: sqlite3_column_int64(stmt, 0),
                spo2Percent: sqlite3_column_double(stmt, 1),
                qualityOrFlags: Int(sqlite3_column_int(stmt, 2)),
                tag: Int(sqlite3_column_int(stmt, 3))
            ))
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchSpO2Samples step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return results
    }

    /// Queries all persisted SpO2 samples ordered chronologically ASC (for CSV export).
    public func fetchAllSpO2Samples() throws -> [SpO2SampleRecord] {
        try fetchSpO2Samples(from: 0, to: Int64.max)
    }

    /// Deletes all persisted SpO2 samples prior to raw reprocessing so `spo2_samples` is rebuilt cleanly from `raw_ingestion_log`.
    public func deleteAllSpO2Samples() throws {
        try execute(sql: "DELETE FROM \(SpO2SampleRecord.databaseTableName);")
    }

    /// Persists a daily readiness and sleep score evaluation (including DEC-024 dual-window baselines and contributors).
    public func saveDailyEvaluation(_ evaluation: DailyEvaluationRecord) throws {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = """
            INSERT OR REPLACE INTO \(DailyEvaluationRecord.databaseTableName)
            (evaluationDate, readinessScore, sleepScore, rhrBaseline, hrvBaseline, temperatureBaseline,
             aiSynthesisMarkdown, aiModelTag, generatedAt,
             rhr_baseline_60d, hrv_baseline_60d, sleep_duration_baseline_14d, sleep_duration_baseline_60d,
             recovery_index_hours, sleep_contributors_json, readiness_contributors_json,
             nocturnal_respiratory_rate, respiratory_rate_baseline,
             ai_synthesis_generated_at, ai_synthesis_source,
             overnight_spo2_avg, breathing_regularity_tier)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "saveDailyEvaluation prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, (evaluation.evaluationDate as NSString).utf8String, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int(stmt, 2, Int32(evaluation.readinessScore))
        sqlite3_bind_int(stmt, 3, Int32(evaluation.sleepScore))
        sqlite3_bind_double(stmt, 4, evaluation.rhrBaseline)
        sqlite3_bind_double(stmt, 5, evaluation.hrvBaseline)

        if let tempBaseline = evaluation.temperatureBaseline {
            sqlite3_bind_double(stmt, 6, tempBaseline)
        } else {
            sqlite3_bind_null(stmt, 6)
        }

        if let markdown = evaluation.aiSynthesisMarkdown {
            sqlite3_bind_text(stmt, 7, (markdown as NSString).utf8String, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 7)
        }

        if let tag = evaluation.aiModelTag {
            sqlite3_bind_text(stmt, 8, (tag as NSString).utf8String, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 8)
        }

        sqlite3_bind_int64(stmt, 9, evaluation.generatedAt)

        if let rhr60 = evaluation.rhrBaseline60d {
            sqlite3_bind_double(stmt, 10, rhr60)
        } else {
            sqlite3_bind_null(stmt, 10)
        }

        if let hrv60 = evaluation.hrvBaseline60d {
            sqlite3_bind_double(stmt, 11, hrv60)
        } else {
            sqlite3_bind_null(stmt, 11)
        }

        if let sleep14 = evaluation.sleepDurationBaseline14d {
            sqlite3_bind_double(stmt, 12, sleep14)
        } else {
            sqlite3_bind_null(stmt, 12)
        }

        if let sleep60 = evaluation.sleepDurationBaseline60d {
            sqlite3_bind_double(stmt, 13, sleep60)
        } else {
            sqlite3_bind_null(stmt, 13)
        }

        if let recoveryHours = evaluation.recoveryIndexHours {
            sqlite3_bind_double(stmt, 14, recoveryHours)
        } else {
            sqlite3_bind_null(stmt, 14)
        }

        if let sleepJSON = Self.encodeJSONString(evaluation.sleepContributors) {
            sqlite3_bind_text(stmt, 15, (sleepJSON as NSString).utf8String, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 15)
        }

        if let readinessJSON = Self.encodeJSONString(evaluation.readinessContributors) {
            sqlite3_bind_text(stmt, 16, (readinessJSON as NSString).utf8String, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 16)
        }

        if let nocturnalResp = evaluation.nocturnalRespiratoryRate {
            sqlite3_bind_double(stmt, 17, nocturnalResp)
        } else {
            sqlite3_bind_null(stmt, 17)
        }

        if let respBaseline = evaluation.respiratoryRateBaseline {
            sqlite3_bind_double(stmt, 18, respBaseline)
        } else {
            sqlite3_bind_null(stmt, 18)
        }

        if let aiGenAt = evaluation.aiSynthesisGeneratedAt {
            sqlite3_bind_int64(stmt, 19, aiGenAt)
        } else {
            sqlite3_bind_null(stmt, 19)
        }

        if let aiSource = evaluation.aiSynthesisSource {
            sqlite3_bind_text(stmt, 20, (aiSource as NSString).utf8String, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 20)
        }

        if let avgSpO2 = evaluation.overnightSpO2Average {
            sqlite3_bind_double(stmt, 21, avgSpO2)
        } else {
            sqlite3_bind_null(stmt, 21)
        }

        if let tier = evaluation.breathingRegularityTier {
            sqlite3_bind_text(stmt, 22, (tier.rawValue as NSString).utf8String, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 22)
        }

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "saveDailyEvaluation step failed: \(msg)")
            throw DatabaseError.stepFailed(msg)
        }
    }

    // MARK: - High-Performance Range Queries

    /// Queries biometric samples within a time range, ordered chronologically.
    public func fetchBiometrics(from startMs: Int64, to endMs: Int64) throws -> [BiometricSampleRecord] {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = """
            SELECT timestamp, heartRateBpm, rmssdMs, motionIntensity, ppgSignalQuality, source
            FROM \(BiometricSampleRecord.databaseTableName)
            WHERE timestamp >= ? AND timestamp <= ?
            ORDER BY timestamp ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchBiometrics prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int64(stmt, 1, startMs)
        sqlite3_bind_int64(stmt, 2, endMs)

        var results: [BiometricSampleRecord] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            let timestamp = sqlite3_column_int64(stmt, 0)
            let hr = sqlite3_column_double(stmt, 1)
            let rmssd = sqlite3_column_double(stmt, 2)
            let motion = sqlite3_column_double(stmt, 3)
            let quality = sqlite3_column_double(stmt, 4)
            let source: String? = sqlite3_column_text(stmt, 5).map { String(cString: $0) }

            results.append(BiometricSampleRecord(
                timestamp: timestamp,
                heartRateBpm: hr,
                rmssdMs: rmssd,
                motionIntensity: motion,
                ppgSignalQuality: quality,
                source: source
            ))
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchBiometrics step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return results
    }

    /// Queries temperature telemetry records within a time range.
    public func fetchTemperature(from startMs: Int64, to endMs: Int64) throws -> [TemperatureTelemetryRecord] {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = """
            SELECT timestamp, rawCelsius, baselineOffsetCelsius
            FROM \(TemperatureTelemetryRecord.databaseTableName)
            WHERE timestamp >= ? AND timestamp <= ?
            ORDER BY timestamp ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchTemperature prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int64(stmt, 1, startMs)
        sqlite3_bind_int64(stmt, 2, endMs)

        var results: [TemperatureTelemetryRecord] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            let timestamp = sqlite3_column_int64(stmt, 0)
            let raw = sqlite3_column_double(stmt, 1)
            let offset = sqlite3_column_double(stmt, 2)
            results.append(TemperatureTelemetryRecord(timestamp: timestamp, rawCelsius: raw, baselineOffsetCelsius: offset))
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchTemperature step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return results
    }

    private static let sleepEpisodeSelectColumns = """
        sessionId, startTime, endTime, durationSeconds, efficiencyRatio,
        deepSleepSeconds, remSleepSeconds, lightSleepSeconds, awakeSeconds,
        lowestHeartRate, averageHeartRate, averageRmssd, temperatureDeviation,
        sleepStagesEncoded, average_respiratory_rate,
        firmwareSleepScore, firmwareContributorsJson,
        rawWakeTransitionsPerHour, rawLatencyMinutes, rawHighMotionBurstRatio,
        averageSpO2, lowestSpO2, spo2SampleCount, breathingRegularityTier
    """

    /// Queries sleep episode records within a start time range.
    public func fetchSleepEpisodes(from startMs: Int64, to endMs: Int64) throws -> [SleepEpisodeRecord] {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = """
            SELECT \(Self.sleepEpisodeSelectColumns)
            FROM \(SleepEpisodeRecord.databaseTableName)
            WHERE startTime >= ? AND startTime <= ?
            ORDER BY startTime DESC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchSleepEpisodes prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int64(stmt, 1, startMs)
        sqlite3_bind_int64(stmt, 2, endMs)

        var results: [SleepEpisodeRecord] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            results.append(Self.decodeSleepEpisode(from: stmt))
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchSleepEpisodes step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return results
    }

    /// Queries the primary (longest-duration) sleep episode whose wake-up calendar date (`endTime` in `timeZone`)
    /// equals `evaluationDate` (`"YYYY-MM-DD"`). Prefers primary night sleep over shorter daytime naps.
    public func fetchSleepEpisode(forDate evaluationDate: String, timeZone: TimeZone = .current) throws -> SleepEpisodeRecord? {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        guard let (dayStartMs, nextDayStartMs) = Self.dayBoundsMs(for: evaluationDate, timeZone: timeZone) else {
            logger.logAsync(.database, level: .warning, "fetchSleepEpisode(forDate:) received invalid date '\(evaluationDate)'")
            return nil
        }

        let sql = """
            SELECT \(Self.sleepEpisodeSelectColumns)
            FROM \(SleepEpisodeRecord.databaseTableName)
            WHERE endTime >= ? AND endTime < ?
            ORDER BY CASE WHEN sessionId LIKE 'heuristic_sleep_%' THEN 1 ELSE 0 END ASC,
                     durationSeconds DESC,
                     endTime DESC
            LIMIT 1;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchSleepEpisode(forDate:) prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int64(stmt, 1, dayStartMs)
        sqlite3_bind_int64(stmt, 2, nextDayStartMs)

        let rc = sqlite3_step(stmt)
        if rc == SQLITE_DONE { return nil }
        guard rc == SQLITE_ROW else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchSleepEpisode(forDate:) step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return Self.decodeSleepEpisode(from: stmt)
    }

    private static let dailyEvaluationSelectColumns = """
        evaluationDate, readinessScore, sleepScore, rhrBaseline, hrvBaseline,
        temperatureBaseline, aiSynthesisMarkdown, aiModelTag, generatedAt,
        rhr_baseline_60d, hrv_baseline_60d, sleep_duration_baseline_14d,
        sleep_duration_baseline_60d, recovery_index_hours,
        sleep_contributors_json, readiness_contributors_json,
        nocturnal_respiratory_rate, respiratory_rate_baseline,
        ai_synthesis_generated_at, ai_synthesis_source,
        overnight_spo2_avg, breathing_regularity_tier
    """

    /// Queries the latest computed daily evaluation records.
    public func fetchLatestDailyEvaluations(limit: Int = 30) throws -> [DailyEvaluationRecord] {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = """
            SELECT \(Self.dailyEvaluationSelectColumns)
            FROM \(DailyEvaluationRecord.databaseTableName)
            ORDER BY evaluationDate DESC
            LIMIT ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchLatestDailyEvaluations prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int(stmt, 1, Int32(limit))

        var results: [DailyEvaluationRecord] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            results.append(Self.decodeDailyEvaluation(from: stmt))
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchLatestDailyEvaluations step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return results
    }

    /// Queries a daily evaluation record for a specific calendar date ('YYYY-MM-DD').
    public func fetchDailyEvaluation(for date: String) throws -> DailyEvaluationRecord? {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = """
            SELECT \(Self.dailyEvaluationSelectColumns)
            FROM \(DailyEvaluationRecord.databaseTableName)
            WHERE evaluationDate = ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchDailyEvaluation prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, (date as NSString).utf8String, -1, SQLITE_TRANSIENT)

        let rc = sqlite3_step(stmt)
        if rc == SQLITE_DONE { return nil }
        guard rc == SQLITE_ROW else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchDailyEvaluation step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return Self.decodeDailyEvaluation(from: stmt)
    }

    /// Queries the immediately preceding daily evaluation record strictly before `date` (`'YYYY-MM-DD'`),
    /// providing the uncontaminated pre-night rolling EMA baselines for prompt/UI delta comparison.
    public func fetchPreviousDailyEvaluation(before date: String) throws -> DailyEvaluationRecord? {
        try fetchLatestDailyEvaluation(before: date)
    }

    /// Queries the most recent daily evaluation record strictly before a given date (or latest overall if date is nil).
    public func fetchLatestDailyEvaluation(before date: String? = nil) throws -> DailyEvaluationRecord? {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql: String
        if date != nil {
            sql = """
                SELECT \(Self.dailyEvaluationSelectColumns)
                FROM \(DailyEvaluationRecord.databaseTableName)
                WHERE evaluationDate < ?
                ORDER BY evaluationDate DESC
                LIMIT 1;
            """
        } else {
            sql = """
                SELECT \(Self.dailyEvaluationSelectColumns)
                FROM \(DailyEvaluationRecord.databaseTableName)
                ORDER BY evaluationDate DESC
                LIMIT 1;
            """
        }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchLatestDailyEvaluation prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        if let date = date {
            sqlite3_bind_text(stmt, 1, (date as NSString).utf8String, -1, SQLITE_TRANSIENT)
        }

        let rc = sqlite3_step(stmt)
        if rc == SQLITE_DONE { return nil }
        guard rc == SQLITE_ROW else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchLatestDailyEvaluation step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return Self.decodeDailyEvaluation(from: stmt)
    }

    /// Queries a single sleep episode record by session ID.
    public func fetchSleepEpisode(sessionId: String) throws -> SleepEpisodeRecord? {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = """
            SELECT \(Self.sleepEpisodeSelectColumns)
            FROM \(SleepEpisodeRecord.databaseTableName)
            WHERE sessionId = ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchSleepEpisode(sessionId:) prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, SQLITE_TRANSIENT)

        let rc = sqlite3_step(stmt)
        if rc == SQLITE_DONE { return nil }
        guard rc == SQLITE_ROW else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchSleepEpisode(sessionId:) step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return Self.decodeSleepEpisode(from: stmt)
    }

    /// Queries the most recent primary sleep episode (`durationSeconds >= 10800` / 3h),
    /// preferring hardware (`sleep_`) over heuristic (`heuristic_sleep_`) on that wake date.
    /// Falls back to hardware-first longest/newest episode only when no `>= 3h` episode exists.
    public func fetchLatestSleepEpisode(timeZone: TimeZone = .current) throws -> SleepEpisodeRecord? {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }

        let primarySql = """
            SELECT \(Self.sleepEpisodeSelectColumns)
            FROM \(SleepEpisodeRecord.databaseTableName)
            WHERE durationSeconds >= 10800
            ORDER BY endTime DESC
            LIMIT 1;
        """
        var primaryStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, primarySql, -1, &primaryStmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchLatestSleepEpisode prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(primaryStmt) }

        let primaryRc = sqlite3_step(primaryStmt)
        if primaryRc == SQLITE_ROW {
            let latestPrimary = Self.decodeSleepEpisode(from: primaryStmt)
            let wakeDate = DailyEvaluationEngine.calculateWakeDate(forEndTimeMs: latestPrimary.endTime, timeZone: timeZone)
            if let bestForWakeDate = try fetchSleepEpisode(forDate: wakeDate, timeZone: timeZone),
               bestForWakeDate.durationSeconds >= 10800 {
                return bestForWakeDate
            }
            return latestPrimary
        } else if primaryRc != SQLITE_DONE {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchLatestSleepEpisode step failed (rc=\(primaryRc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }

        let fallbackSql = """
            SELECT \(Self.sleepEpisodeSelectColumns)
            FROM \(SleepEpisodeRecord.databaseTableName)
            ORDER BY CASE WHEN sessionId LIKE 'heuristic_sleep_%' THEN 1 ELSE 0 END ASC,
                     durationSeconds DESC,
                     endTime DESC
            LIMIT 1;
        """
        var fallbackStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, fallbackSql, -1, &fallbackStmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchLatestSleepEpisode fallback prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(fallbackStmt) }

        let fallbackRc = sqlite3_step(fallbackStmt)
        if fallbackRc == SQLITE_DONE { return nil }
        guard fallbackRc == SQLITE_ROW else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchLatestSleepEpisode fallback step failed (rc=\(fallbackRc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return Self.decodeSleepEpisode(from: fallbackStmt)
    }

    // MARK: - Raw Event Tag Inspector Queries

    /// Aggregates `raw_ingestion_log` by `packetType`, identifying recognized vs unrecognized `.raw` tags
    /// along with packet counts, latest received timestamps, and first-32-byte hex payload previews.
    public func fetchRawTagSummaries() throws -> [RawTagSummary] {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = """
            SELECT agg.packetType, agg.cnt, agg.latestTs, latest.framePayload
            FROM (
                SELECT packetType, COUNT(*) AS cnt, MAX(receivedTimestamp) AS latestTs, MAX(id) AS maxId
                FROM \(RawIngestionRecord.databaseTableName)
                GROUP BY packetType
            ) AS agg
            JOIN \(RawIngestionRecord.databaseTableName) AS latest ON latest.id = agg.maxId
            ORDER BY agg.cnt DESC, agg.packetType ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchRawTagSummaries prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        var results: [RawTagSummary] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            let tag = UInt8(clamping: Int(sqlite3_column_int(stmt, 0)))
            let count = Int(sqlite3_column_int(stmt, 1))
            let latestTs = sqlite3_column_int64(stmt, 2)

            var payload = Data()
            if let blobBytes = sqlite3_column_blob(stmt, 3) {
                let byteCount = sqlite3_column_bytes(stmt, 3)
                payload = Data(bytes: blobBytes, count: Int(byteCount))
            }

            let meta = RawTagSummary.tagMetadata(for: tag)
            results.append(RawTagSummary(
                tag: tag,
                tagName: meta.name,
                count: count,
                isRecognized: meta.isRecognized,
                latestHexPreview: RawIngestionRecord.formatHexPreview(payload, maxBytes: 32),
                latestReceivedMs: latestTs
            ))
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchRawTagSummaries step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return results
    }

    /// Returns the newest `raw_ingestion_log` entries with hex payload previews (for the Settings Raw Event Inspector).
    public func fetchRecentRawEvents(limit: Int = 50) throws -> [RawIngestionRecord] {
        return try fetchRawPackets(limit: limit)
    }

    /// Queries the latest raw ingestion packets.
    public func fetchRawPackets(limit: Int = 100) throws -> [RawIngestionRecord] {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = """
            SELECT id, receivedTimestamp, packetType, sequenceId, framePayload, ringTimestampDecisec
            FROM \(RawIngestionRecord.databaseTableName)
            ORDER BY id DESC
            LIMIT ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchRawPackets prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int(stmt, 1, Int32(limit))

        var results: [RawIngestionRecord] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            let id = sqlite3_column_int64(stmt, 0)
            let ts = sqlite3_column_int64(stmt, 1)
            let type = UInt8(clamping: Int(sqlite3_column_int(stmt, 2)))
            let seq = Int(sqlite3_column_int(stmt, 3))

            var payload = Data()
            if let blobBytes = sqlite3_column_blob(stmt, 4) {
                let byteCount = sqlite3_column_bytes(stmt, 4)
                payload = Data(bytes: blobBytes, count: Int(byteCount))
            }

            let ringTs: Int64? = (sqlite3_column_type(stmt, 5) == SQLITE_NULL) ? nil : sqlite3_column_int64(stmt, 5)

            results.append(RawIngestionRecord(
                id: id,
                receivedTimestampMs: ts,
                packetType: type,
                sequenceId: seq,
                hexPayload: RawIngestionRecord.formatHexPreview(payload, maxBytes: 32),
                framePayload: payload,
                ringTimestampDecisec: ringTs
            ))
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchRawPackets step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return results
    }

    /// Deletes a single sleep episode by `sessionId` (e.g., when hardware `0x4B`/`0x4E`/`0x5A` stages
    /// supersede an overlapping `"heuristic_sleep_..."` episode).
    public func deleteSleepEpisode(sessionId: String) throws {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = "DELETE FROM \(SleepEpisodeRecord.databaseTableName) WHERE sessionId = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "deleteSleepEpisode prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "deleteSleepEpisode step failed: \(msg)")
            throw DatabaseError.stepFailed(msg)
        }
    }

    /// Deletes all heuristic-synthesized sleep episodes (`sessionId LIKE 'heuristic_sleep_%'`) prior to raw reprocessing.
    public func deleteHeuristicSleepEpisodes() throws {
        try execute(sql: "DELETE FROM \(SleepEpisodeRecord.databaseTableName) WHERE sessionId LIKE 'heuristic_sleep_%';")
    }

    /// Deletes all persisted sleep episodes prior to full lossless raw reprocessing so stale or malformed
    /// hardware/heuristic sessions are cleanly rebuilt from `raw_ingestion_log`.
    public func deleteAllSleepEpisodes() throws {
        try execute(sql: "DELETE FROM \(SleepEpisodeRecord.databaseTableName);")
    }

    /// Deletes all persisted 1-minute activity intervals prior to full lossless raw reprocessing so stale
    /// or pre-calibration activity rows are cleanly rebuilt from `raw_ingestion_log`.
    public func deleteAllActivityIntervals() throws {
        try execute(sql: "DELETE FROM \(ActivityIntervalRecord.databaseTableName);")
    }

    /// Deletes all persisted biometric samples prior to raw reprocessing so pre-v8 untagged `0x80`/`0x5D` rows
    /// are cleanly rebuilt with explicit `source` tags from `raw_ingestion_log` (`DEC-030`).
    public func deleteAllBiometricSamples() throws {
        try execute(sql: "DELETE FROM \(BiometricSampleRecord.databaseTableName);")
    }

    /// Deletes stale `daily_evaluations` rows whose `evaluationDate` is not in `dates`
    /// while preserving all valid dates' rows (including their `aiSynthesisMarkdown` and `aiModelTag`).
    public func deleteDailyEvaluationsNotIn(dates: Set<String>) throws {
        if dates.isEmpty {
            try execute(sql: "DELETE FROM \(DailyEvaluationRecord.databaseTableName);")
            return
        }
        let sortedDates = dates.sorted()
        try performTransaction {
            guard let db = self.db else { throw DatabaseError.connectionFailed("Database closed") }
            let placeholders = Array(repeating: "?", count: sortedDates.count).joined(separator: ", ")
            let sql = "DELETE FROM \(DailyEvaluationRecord.databaseTableName) WHERE evaluationDate NOT IN (\(placeholders));"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                let msg = String(cString: sqlite3_errmsg(db))
                logger.logAsync(.database, level: .error, "deleteDailyEvaluationsNotIn prepare failed: \(msg)")
                throw DatabaseError.prepareFailed(msg)
            }
            defer { sqlite3_finalize(stmt) }

            for (index, date) in sortedDates.enumerated() {
                sqlite3_bind_text(stmt, Int32(index + 1), (date as NSString).utf8String, -1, SQLITE_TRANSIENT)
            }
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                let msg = String(cString: sqlite3_errmsg(db))
                logger.logAsync(.database, level: .error, "deleteDailyEvaluationsNotIn step failed: \(msg)")
                throw DatabaseError.stepFailed(msg)
            }
        }
    }

    /// Queries the most recent sleep episode whose `endTime <= endMs`.
    public func fetchLatestSleepEpisodeEnding(before endMs: Int64) throws -> SleepEpisodeRecord? {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = """
            SELECT \(Self.sleepEpisodeSelectColumns)
            FROM \(SleepEpisodeRecord.databaseTableName)
            WHERE endTime <= ?
            ORDER BY endTime DESC
            LIMIT 1;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchLatestSleepEpisodeEnding prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int64(stmt, 1, endMs)
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_DONE { return nil }
        guard rc == SQLITE_ROW else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchLatestSleepEpisodeEnding step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return Self.decodeSleepEpisode(from: stmt)
    }

    /// Resets physiologically impossible `rmssdMs` outlier values (e.g. `> 300 ms` from pre-v0.3.2 unfiltered `0x80` PPG glitches).
    public func healOutlierBiometricRmssd(maxValidRmssdMs: Double = 300.0) throws {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = "UPDATE \(BiometricSampleRecord.databaseTableName) SET rmssdMs = 0.0 WHERE rmssdMs > ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "healOutlierBiometricRmssd prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_double(stmt, 1, maxValidRmssdMs)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "healOutlierBiometricRmssd step failed: \(msg)")
            throw DatabaseError.stepFailed(msg)
        }
    }

    /// Pages through `raw_ingestion_log` in ascending `id` order for memory-bounded offline reprocessing.
    /// When `tags` is provided, filters strictly to those `packetType` values.
    public func fetchRawPacketsForReprocessing(
        tags: [UInt8]? = nil,
        afterId: Int64 = 0,
        limit: Int = 2000
    ) throws -> [RawIngestionRecord] {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        if let tags = tags, tags.isEmpty { return [] }

        let sql: String
        if let tags = tags {
            let placeholders = Array(repeating: "?", count: tags.count).joined(separator: ", ")
            sql = """
                SELECT id, receivedTimestamp, packetType, sequenceId, framePayload, ringTimestampDecisec
                FROM \(RawIngestionRecord.databaseTableName)
                WHERE id > ? AND packetType IN (\(placeholders))
                ORDER BY id ASC
                LIMIT ?;
            """
        } else {
            sql = """
                SELECT id, receivedTimestamp, packetType, sequenceId, framePayload, ringTimestampDecisec
                FROM \(RawIngestionRecord.databaseTableName)
                WHERE id > ?
                ORDER BY id ASC
                LIMIT ?;
            """
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchRawPacketsForReprocessing prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        var bindIndex: Int32 = 1
        sqlite3_bind_int64(stmt, bindIndex, afterId)
        bindIndex += 1
        if let tags = tags {
            for tag in tags {
                sqlite3_bind_int(stmt, bindIndex, Int32(tag))
                bindIndex += 1
            }
        }
        sqlite3_bind_int(stmt, bindIndex, Int32(limit))

        var results: [RawIngestionRecord] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            let id = sqlite3_column_int64(stmt, 0)
            let ts = sqlite3_column_int64(stmt, 1)
            let type = UInt8(clamping: Int(sqlite3_column_int(stmt, 2)))
            let seq = Int(sqlite3_column_int(stmt, 3))

            var payload = Data()
            if let blobBytes = sqlite3_column_blob(stmt, 4) {
                let byteCount = sqlite3_column_bytes(stmt, 4)
                payload = Data(bytes: blobBytes, count: Int(byteCount))
            }

            let ringTs: Int64? = (sqlite3_column_type(stmt, 5) == SQLITE_NULL) ? nil : sqlite3_column_int64(stmt, 5)

            results.append(RawIngestionRecord(
                id: id,
                receivedTimestampMs: ts,
                packetType: type,
                sequenceId: seq,
                hexPayload: RawIngestionRecord.formatHexPreview(payload, maxBytes: 32),
                framePayload: payload,
                ringTimestampDecisec: ringTs
            ))
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchRawPacketsForReprocessing step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return results
    }

    // MARK: - Activity & Steps Queries

    /// Queries 1-minute activity intervals within `[startMs, endMs]`, ordered chronologically ASC.
    public func fetchActivityIntervals(from startMs: Int64, to endMs: Int64) throws -> [ActivityIntervalRecord] {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = """
            SELECT timestampMs, metValue, estimatedSteps, activeSeconds, activeCalories, source
            FROM \(ActivityIntervalRecord.databaseTableName)
            WHERE timestampMs >= ? AND timestampMs <= ?
            ORDER BY timestampMs ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchActivityIntervals prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int64(stmt, 1, startMs)
        sqlite3_bind_int64(stmt, 2, endMs)

        var results: [ActivityIntervalRecord] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            results.append(Self.decodeActivityInterval(from: stmt))
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchActivityIntervals step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return results
    }

    /// Queries all persisted activity intervals ordered chronologically ASC.
    public func fetchAllActivityIntervals() throws -> [ActivityIntervalRecord] {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = """
            SELECT timestampMs, metValue, estimatedSteps, activeSeconds, activeCalories, source
            FROM \(ActivityIntervalRecord.databaseTableName)
            ORDER BY timestampMs ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchAllActivityIntervals prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        var results: [ActivityIntervalRecord] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            results.append(Self.decodeActivityInterval(from: stmt))
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchAllActivityIntervals step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return results
    }

    /// Aggregates daily steps, distance, active calories, intensity zones, and 24-hour distribution for `evaluationDate` (`'YYYY-MM-DD'`).
    /// Returns `nil` when zero activity intervals exist for that date.
    public func fetchDailyActivitySummary(
        forDate evaluationDate: String,
        stepGoal: Int = 8_000,
        timeZone: TimeZone = .current
    ) throws -> DailyActivitySummary? {
        guard let (dayStartMs, nextDayStartMs) = Self.dayBoundsMs(for: evaluationDate, timeZone: timeZone) else {
            logger.logAsync(.database, level: .warning, "fetchDailyActivitySummary(forDate:) received invalid date '\(evaluationDate)'")
            return nil
        }

        let intervals = try fetchActivityIntervals(from: dayStartMs, to: nextDayStartMs - 1)
        guard !intervals.isEmpty else { return nil }
        return Self.buildDailyActivitySummary(
            dateString: evaluationDate,
            intervals: intervals,
            stepGoal: stepGoal,
            timeZone: timeZone
        )
    }

    /// Aggregates daily activity summaries across an inclusive date range `[startDate, endDate]` (`'YYYY-MM-DD'`), sorted ascending by `dateString`.
    public func fetchDailyActivitySummaries(
        from startDate: String,
        to endDate: String,
        stepGoal: Int = 8_000,
        timeZone: TimeZone = .current
    ) throws -> [DailyActivitySummary] {
        guard let (rangeStartMs, _) = Self.dayBoundsMs(for: startDate, timeZone: timeZone),
              let (_, nextEndDayMs) = Self.dayBoundsMs(for: endDate, timeZone: timeZone),
              rangeStartMs < nextEndDayMs else {
            return []
        }

        let intervals = try fetchActivityIntervals(from: rangeStartMs, to: nextEndDayMs - 1)
        guard !intervals.isEmpty else { return [] }

        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"

        var grouped: [String: [ActivityIntervalRecord]] = [:]
        for interval in intervals {
            let dateKey = formatter.string(from: Date(timeIntervalSince1970: Double(interval.timestampMs) / 1000.0))
            grouped[dateKey, default: []].append(interval)
        }

        return grouped.keys.sorted().compactMap { dateKey in
            guard let dayIntervals = grouped[dateKey], !dayIntervals.isEmpty else { return nil }
            return Self.buildDailyActivitySummary(
                dateString: dateKey,
                intervals: dayIntervals,
                stepGoal: stepGoal,
                timeZone: timeZone
            )
        }
    }

    private static func decodeActivityInterval(from stmt: OpaquePointer?) -> ActivityIntervalRecord {
        let timestampMs = sqlite3_column_int64(stmt, 0)
        let metValue = sqlite3_column_double(stmt, 1)
        let estimatedSteps = Int(sqlite3_column_int(stmt, 2))
        let activeSeconds = Int(sqlite3_column_int(stmt, 3))
        let activeCalories = sqlite3_column_double(stmt, 4)
        let source = sqlite3_column_text(stmt, 5).map { String(cString: $0) } ?? "motion_0x47"
        return ActivityIntervalRecord(
            timestampMs: timestampMs,
            metValue: metValue,
            estimatedSteps: estimatedSteps,
            activeSeconds: activeSeconds,
            activeCalories: activeCalories,
            source: source
        )
    }

    private static func buildDailyActivitySummary(
        dateString: String,
        intervals: [ActivityIntervalRecord],
        stepGoal: Int,
        timeZone: TimeZone
    ) -> DailyActivitySummary {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        // Day-level precedence: when authoritative 0x50 MET summaries exist on this date, compute all daily
        // totals strictly from `activity_0x50` so noisy `motion_0x47` sleep/gap rows cannot contaminate totals.
        let authoritative = intervals.filter { $0.source == "activity_0x50" }
        let usesActivityMetPackets = !authoritative.isEmpty
        let effectiveIntervals = usesActivityMetPackets ? authoritative : intervals

        var totalSteps = 0
        var totalCalories = 0.0
        var lowMinutes = 0
        var mediumMinutes = 0
        var highMinutes = 0
        var peakMet = 0.0
        var hourlySteps = Array(repeating: 0, count: 24)

        for interval in effectiveIntervals {
            totalSteps += max(0, interval.estimatedSteps)
            totalCalories += max(0.0, interval.activeCalories)
            if interval.metValue > peakMet {
                peakMet = interval.metValue
            }

            switch SignalProcessor.classifyActivityZone(met: interval.metValue) {
            case .inactive:
                break
            case .low:
                lowMinutes += 1
            case .medium:
                mediumMinutes += 1
            case .high:
                highMinutes += 1
            }

            let date = Date(timeIntervalSince1970: Double(interval.timestampMs) / 1000.0)
            let hour = calendar.component(.hour, from: date)
            if (0..<24).contains(hour) {
                hourlySteps[hour] += max(0, interval.estimatedSteps)
            }
        }

        let totalActiveMinutes = lowMinutes + mediumMinutes + highMinutes
        let distanceMeters = SignalProcessor.estimateDistanceMeters(steps: totalSteps)
        let roundedCalories = round(totalCalories * 10.0) / 10.0

        return DailyActivitySummary(
            dateString: dateString,
            totalSteps: totalSteps,
            stepGoal: stepGoal,
            estimatedDistanceMeters: distanceMeters,
            activeCalories: roundedCalories,
            lowActivityMinutes: lowMinutes,
            mediumActivityMinutes: mediumMinutes,
            highActivityMinutes: highMinutes,
            totalActiveMinutes: totalActiveMinutes,
            peakMet: peakMet,
            intervalCount: effectiveIntervals.count,
            hourlySteps: hourlySteps,
            usesActivityMetPackets: usesActivityMetPackets
        )
    }

    // MARK: - Workout Tracking Persistence & Queries (v9_workout_sessions)

    private static let workoutSessionSelectColumns = """
        sessionId, activityType, status, startTime, endTime,
        activeDurationSeconds, pausedDurationSeconds, pauseIntervalsJson,
        maxHrUsed, averageHeartRate, maxHeartRate, minHeartRate, sampleCount,
        zone1Seconds, zone2Seconds, zone3Seconds, zone4Seconds, zone5Seconds,
        estimatedCalories, source, notes, lastCheckpointedAt
    """

    /// Upserts a `WorkoutSessionRecord` in place (`ON CONFLICT(sessionId) DO UPDATE`) so updating an active
    /// workout never triggers `ON DELETE CASCADE` against its `workout_hr_samples` child rows.
    public func saveWorkoutSession(_ session: WorkoutSessionRecord) throws {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = """
            INSERT INTO \(WorkoutSessionRecord.databaseTableName)
            (\(Self.workoutSessionSelectColumns))
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(sessionId) DO UPDATE SET
                activityType = excluded.activityType,
                status = excluded.status,
                startTime = excluded.startTime,
                endTime = excluded.endTime,
                activeDurationSeconds = excluded.activeDurationSeconds,
                pausedDurationSeconds = excluded.pausedDurationSeconds,
                pauseIntervalsJson = excluded.pauseIntervalsJson,
                maxHrUsed = excluded.maxHrUsed,
                averageHeartRate = excluded.averageHeartRate,
                maxHeartRate = excluded.maxHeartRate,
                minHeartRate = excluded.minHeartRate,
                sampleCount = excluded.sampleCount,
                zone1Seconds = excluded.zone1Seconds,
                zone2Seconds = excluded.zone2Seconds,
                zone3Seconds = excluded.zone3Seconds,
                zone4Seconds = excluded.zone4Seconds,
                zone5Seconds = excluded.zone5Seconds,
                estimatedCalories = excluded.estimatedCalories,
                source = excluded.source,
                notes = excluded.notes,
                lastCheckpointedAt = excluded.lastCheckpointedAt;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "saveWorkoutSession prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, (session.sessionId as NSString).utf8String, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, (session.activityType.rawValue as NSString).utf8String, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, (session.status.rawValue as NSString).utf8String, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int64(stmt, 4, session.startTime)
        if let endTime = session.endTime {
            sqlite3_bind_int64(stmt, 5, endTime)
        } else {
            sqlite3_bind_null(stmt, 5)
        }
        sqlite3_bind_int(stmt, 6, Int32(session.activeDurationSeconds))
        sqlite3_bind_int(stmt, 7, Int32(session.pausedDurationSeconds))
        if !session.pauseIntervals.isEmpty, let pauseJSON = Self.encodeJSONString(session.pauseIntervals) {
            sqlite3_bind_text(stmt, 8, (pauseJSON as NSString).utf8String, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 8)
        }
        sqlite3_bind_int(stmt, 9, Int32(session.maxHrUsed))
        sqlite3_bind_double(stmt, 10, session.averageHeartRate)
        sqlite3_bind_int(stmt, 11, Int32(session.maxHeartRate))
        sqlite3_bind_int(stmt, 12, Int32(session.minHeartRate))
        sqlite3_bind_int(stmt, 13, Int32(session.sampleCount))
        sqlite3_bind_int(stmt, 14, Int32(session.zoneBreakdown.zone1Seconds))
        sqlite3_bind_int(stmt, 15, Int32(session.zoneBreakdown.zone2Seconds))
        sqlite3_bind_int(stmt, 16, Int32(session.zoneBreakdown.zone3Seconds))
        sqlite3_bind_int(stmt, 17, Int32(session.zoneBreakdown.zone4Seconds))
        sqlite3_bind_int(stmt, 18, Int32(session.zoneBreakdown.zone5Seconds))
        sqlite3_bind_double(stmt, 19, session.estimatedCalories)
        sqlite3_bind_text(stmt, 20, (session.source as NSString).utf8String, -1, SQLITE_TRANSIENT)
        if let notes = session.notes {
            sqlite3_bind_text(stmt, 21, (notes as NSString).utf8String, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 21)
        }
        sqlite3_bind_int64(stmt, 22, session.lastCheckpointedAt)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "saveWorkoutSession step failed: \(msg)")
            throw DatabaseError.stepFailed(msg)
        }
    }

    /// Atomically checkpoints an active/paused/completed workout session and appends newly buffered live HR samples
    /// inside a single SQLite WAL transaction for crash-safe persistence.
    public func checkpointWorkoutSession(
        _ session: WorkoutSessionRecord,
        newSamples: [WorkoutHRSampleRecord]
    ) throws {
        try performTransaction {
            try saveWorkoutSession(session)
            guard !newSamples.isEmpty else { return }
            guard let db = self.db else { throw DatabaseError.connectionFailed("Database closed") }

            let sql = """
                INSERT OR REPLACE INTO \(WorkoutHRSampleRecord.databaseTableName)
                (sessionId, timestampMs, heartRateBpm, ibiMs, signalQuality, hrZone)
                VALUES (?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                let msg = String(cString: sqlite3_errmsg(db))
                logger.logAsync(.database, level: .error, "checkpointWorkoutSession samples prepare failed: \(msg)")
                throw DatabaseError.prepareFailed(msg)
            }
            defer { sqlite3_finalize(stmt) }

            for sample in newSamples {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                sqlite3_bind_text(stmt, 1, (sample.sessionId as NSString).utf8String, -1, SQLITE_TRANSIENT)
                sqlite3_bind_int64(stmt, 2, sample.timestampMs)
                sqlite3_bind_double(stmt, 3, sample.heartRateBpm)
                if let ibiMs = sample.ibiMs {
                    sqlite3_bind_int(stmt, 4, Int32(ibiMs))
                } else {
                    sqlite3_bind_null(stmt, 4)
                }
                sqlite3_bind_double(stmt, 5, sample.signalQuality)
                sqlite3_bind_int(stmt, 6, Int32(sample.hrZone))

                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    let msg = String(cString: sqlite3_errmsg(db))
                    logger.logAsync(.database, level: .error, "checkpointWorkoutSession samples step failed: \(msg)")
                    throw DatabaseError.stepFailed(msg)
                }
            }
        }
    }

    /// Queries workout sessions starting on local calendar date `evaluationDate` (`'YYYY-MM-DD'`), newest-first.
    public func fetchWorkoutSessions(
        forDate evaluationDate: String,
        timeZone: TimeZone = .current,
        includeIncomplete: Bool = false
    ) throws -> [WorkoutSessionRecord] {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        guard let (dayStartMs, nextDayStartMs) = Self.dayBoundsMs(for: evaluationDate, timeZone: timeZone) else {
            logger.logAsync(.database, level: .warning, "fetchWorkoutSessions(forDate:) received invalid date '\(evaluationDate)'")
            return []
        }

        let statusFilter = includeIncomplete ? "" : " AND status = 'completed'"
        let sql = """
            SELECT \(Self.workoutSessionSelectColumns)
            FROM \(WorkoutSessionRecord.databaseTableName)
            WHERE startTime >= ? AND startTime < ?\(statusFilter)
            ORDER BY startTime DESC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchWorkoutSessions(forDate:) prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int64(stmt, 1, dayStartMs)
        sqlite3_bind_int64(stmt, 2, nextDayStartMs)

        var results: [WorkoutSessionRecord] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            results.append(Self.decodeWorkoutSession(from: stmt))
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchWorkoutSessions(forDate:) step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return results
    }

    /// Queries all persisted workout sessions ordered newest-first (`startTime DESC`).
    public func fetchAllWorkoutSessions(includeIncomplete: Bool = false) throws -> [WorkoutSessionRecord] {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let whereClause = includeIncomplete ? "" : "WHERE status = 'completed'"
        let sql = """
            SELECT \(Self.workoutSessionSelectColumns)
            FROM \(WorkoutSessionRecord.databaseTableName)
            \(whereClause)
            ORDER BY startTime DESC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchAllWorkoutSessions prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        var results: [WorkoutSessionRecord] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            results.append(Self.decodeWorkoutSession(from: stmt))
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchAllWorkoutSessions step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return results
    }

    /// Returns the most recent unfinished (`active` or `paused`) workout session for crash recovery on relaunch.
    public func fetchActiveWorkoutSession() throws -> WorkoutSessionRecord? {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = """
            SELECT \(Self.workoutSessionSelectColumns)
            FROM \(WorkoutSessionRecord.databaseTableName)
            WHERE status IN ('active', 'paused')
            ORDER BY startTime DESC
            LIMIT 1;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchActiveWorkoutSession prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        let rc = sqlite3_step(stmt)
        if rc == SQLITE_DONE { return nil }
        guard rc == SQLITE_ROW else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchActiveWorkoutSession step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return Self.decodeWorkoutSession(from: stmt)
    }

    /// Returns deduplicated local calendar dates (`'YYYY-MM-DD'`, ascending) containing completed workouts.
    public func fetchWorkoutAvailableDates(timeZone: TimeZone = .current) throws -> [String] {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = """
            SELECT startTime
            FROM \(WorkoutSessionRecord.databaseTableName)
            WHERE status = 'completed'
            ORDER BY startTime ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchWorkoutAvailableDates prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"

        var seen: Set<String> = []
        var dates: [String] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            let startMs = sqlite3_column_int64(stmt, 0)
            let dateStr = formatter.string(from: Date(timeIntervalSince1970: Double(startMs) / 1000.0))
            if seen.insert(dateStr).inserted {
                dates.append(dateStr)
            }
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchWorkoutAvailableDates step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return dates
    }

    /// Fetches all chronological HR samples belonging to `sessionId`, ordered ascending by `timestampMs`.
    public func fetchWorkoutHRSamples(sessionId: String) throws -> [WorkoutHRSampleRecord] {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = """
            SELECT sessionId, timestampMs, heartRateBpm, ibiMs, signalQuality, hrZone
            FROM \(WorkoutHRSampleRecord.databaseTableName)
            WHERE sessionId = ?
            ORDER BY timestampMs ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchWorkoutHRSamples prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, SQLITE_TRANSIENT)

        var results: [WorkoutHRSampleRecord] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            let sid = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? sessionId
            let ts = sqlite3_column_int64(stmt, 1)
            let bpm = sqlite3_column_double(stmt, 2)
            let ibi: Int? = (sqlite3_column_type(stmt, 3) == SQLITE_NULL) ? nil : Int(sqlite3_column_int(stmt, 3))
            let quality = sqlite3_column_double(stmt, 4)
            let zone = Int(sqlite3_column_int(stmt, 5))
            results.append(WorkoutHRSampleRecord(
                sessionId: sid,
                timestampMs: ts,
                heartRateBpm: bpm,
                ibiMs: ibi,
                signalQuality: quality,
                hrZone: zone
            ))
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchWorkoutHRSamples step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return results
    }

    /// Deletes a workout session by `sessionId`, atomically cascading deletion to `workout_hr_samples`.
    public func deleteWorkoutSession(sessionId: String) throws {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = "DELETE FROM \(WorkoutSessionRecord.databaseTableName) WHERE sessionId = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "deleteWorkoutSession prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, (sessionId as NSString).utf8String, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "deleteWorkoutSession step failed: \(msg)")
            throw DatabaseError.stepFailed(msg)
        }
    }

    private static func decodeWorkoutSession(from stmt: OpaquePointer?) -> WorkoutSessionRecord {
        let sessionId = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
        let activityRaw = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? WorkoutActivityType.other.rawValue
        let statusRaw = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? WorkoutSessionStatus.completed.rawValue
        let startTime = sqlite3_column_int64(stmt, 3)
        let endTime: Int64? = (sqlite3_column_type(stmt, 4) == SQLITE_NULL) ? nil : sqlite3_column_int64(stmt, 4)
        let activeDur = Int(sqlite3_column_int(stmt, 5))
        let pausedDur = Int(sqlite3_column_int(stmt, 6))
        let pauseJSON: String? = sqlite3_column_text(stmt, 7).map { String(cString: $0) }
        let maxHrUsed = Int(sqlite3_column_int(stmt, 8))
        let avgHr = sqlite3_column_double(stmt, 9)
        let maxHr = Int(sqlite3_column_int(stmt, 10))
        let minHr = Int(sqlite3_column_int(stmt, 11))
        let sampleCount = Int(sqlite3_column_int(stmt, 12))
        let z1 = Int(sqlite3_column_int(stmt, 13))
        let z2 = Int(sqlite3_column_int(stmt, 14))
        let z3 = Int(sqlite3_column_int(stmt, 15))
        let z4 = Int(sqlite3_column_int(stmt, 16))
        let z5 = Int(sqlite3_column_int(stmt, 17))
        let kcal = sqlite3_column_double(stmt, 18)
        let source = sqlite3_column_text(stmt, 19).map { String(cString: $0) } ?? "live_0x22"
        let notes: String? = sqlite3_column_text(stmt, 20).map { String(cString: $0) }
        let lastCheckpointedAt = sqlite3_column_int64(stmt, 21)

        return WorkoutSessionRecord(
            sessionId: sessionId,
            activityType: WorkoutActivityType(rawValue: activityRaw) ?? .other,
            status: WorkoutSessionStatus(rawValue: statusRaw) ?? .completed,
            startTime: startTime,
            endTime: endTime,
            activeDurationSeconds: activeDur,
            pausedDurationSeconds: pausedDur,
            pauseIntervals: decodeJSONString([WorkoutPauseInterval].self, from: pauseJSON) ?? [],
            maxHrUsed: maxHrUsed,
            averageHeartRate: avgHr,
            maxHeartRate: maxHr,
            minHeartRate: minHr,
            sampleCount: sampleCount,
            zoneBreakdown: HRZoneBreakdown(
                zone1Seconds: z1,
                zone2Seconds: z2,
                zone3Seconds: z3,
                zone4Seconds: z4,
                zone5Seconds: z5
            ),
            estimatedCalories: kcal,
            source: source,
            notes: notes,
            lastCheckpointedAt: lastCheckpointedAt
        )
    }

    // MARK: - Database Diagnostics & Sovereignty Statistics

    public struct DatabaseStats: Sendable, Equatable {
        public let biometricCount: Int
        public let temperatureCount: Int
        public let sleepCount: Int
        public let evalCount: Int
        public let rawPacketCount: Int
        public let activityCount: Int
        public let workoutCount: Int
        public let spo2Count: Int
        public let sizeKB: Int
        public let protectionLevel: String

        public init(
            biometricCount: Int,
            temperatureCount: Int = 0,
            sleepCount: Int,
            evalCount: Int,
            rawPacketCount: Int = 0,
            activityCount: Int = 0,
            workoutCount: Int = 0,
            spo2Count: Int = 0,
            sizeKB: Int,
            protectionLevel: String = ""
        ) {
            self.biometricCount = biometricCount
            self.temperatureCount = temperatureCount
            self.sleepCount = sleepCount
            self.evalCount = evalCount
            self.rawPacketCount = rawPacketCount
            self.activityCount = activityCount
            self.workoutCount = workoutCount
            self.spo2Count = spo2Count
            self.sizeKB = sizeKB
            self.protectionLevel = protectionLevel
        }
    }

    public func fetchDatabaseStats() throws -> DatabaseStats {
        let biometrics = try countRows(table: BiometricSampleRecord.databaseTableName)
        let temperatures = try countRows(table: TemperatureTelemetryRecord.databaseTableName)
        let sleeps = try countRows(table: SleepEpisodeRecord.databaseTableName)
        let evals = try countRows(table: DailyEvaluationRecord.databaseTableName)
        let rawPackets = try countRows(table: RawIngestionRecord.databaseTableName)
        let activities = try countRows(table: ActivityIntervalRecord.databaseTableName)
        let workouts = try countRows(table: WorkoutSessionRecord.databaseTableName)
        let spo2 = try countRows(table: SpO2SampleRecord.databaseTableName)

        var sizeKB = 0
        if databasePath != ":memory:" {
            let paths = [databasePath, "\(databasePath)-wal", "\(databasePath)-shm"]
            var totalBytes: Int64 = 0
            for path in paths {
                if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                   let size = attrs[.size] as? Int64 {
                    totalBytes += size
                }
            }
            sizeKB = Int(totalBytes / 1024)
        }
        return DatabaseStats(
            biometricCount: biometrics,
            temperatureCount: temperatures,
            sleepCount: sleeps,
            evalCount: evals,
            rawPacketCount: rawPackets,
            activityCount: activities,
            workoutCount: workouts,
            spo2Count: spo2,
            sizeKB: sizeKB,
            protectionLevel: fileProtectionLevel
        )
    }

    /// Returns the highest persisted `sequenceId` in `raw_ingestion_log`, or `-1` if the table is empty.
    public func fetchMaxRawSequenceId() throws -> Int {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = "SELECT COALESCE(MAX(sequenceId), -1) FROM \(RawIngestionRecord.databaseTableName);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchMaxRawSequenceId prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_ROW else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchMaxRawSequenceId step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return Int(sqlite3_column_int(stmt, 0))
    }

    /// Executes a `PRAGMA wal_checkpoint(TRUNCATE);` to reclaim WAL file disk space.
    public func checkpointWAL() throws {
        try execute(sql: "PRAGMA wal_checkpoint(TRUNCATE);")
    }

    /// Deletes raw packet rows older than `days` days before `now` and truncates the WAL journal.
    /// Returns the number of deleted rows. Decoded biometric, temperature, sleep, and evaluation tables remain intact.
    @discardableResult
    public func pruneRawPackets(olderThanDays days: Int, now: Date = Date()) throws -> Int {
        let clampedDays = max(0, days)
        let cutoffMs = Int64(now.timeIntervalSince1970 * 1000.0) - Int64(clampedDays) * 86_400_000
        var deletedRows = 0

        try performTransaction {
            guard let db = self.db else { throw DatabaseError.connectionFailed("Database closed") }
            let sql = "DELETE FROM \(RawIngestionRecord.databaseTableName) WHERE receivedTimestamp < ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                let msg = String(cString: sqlite3_errmsg(db))
                logger.logAsync(.database, level: .error, "pruneRawPackets prepare failed: \(msg)")
                throw DatabaseError.prepareFailed(msg)
            }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_int64(stmt, 1, cutoffMs)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                let msg = String(cString: sqlite3_errmsg(db))
                logger.logAsync(.database, level: .error, "pruneRawPackets step failed: \(msg)")
                throw DatabaseError.stepFailed(msg)
            }
            deletedRows = Int(sqlite3_changes(db))
        }

        try checkpointWAL()
        logger.logAsync(.database, level: .info, "Pruned \(deletedRows) raw packets older than \(clampedDays) days")
        return deletedRows
    }

    /// Queries all daily evaluation records within an inclusive ISO date range (`'YYYY-MM-DD'`), ordered chronologically ASC.
    public func fetchDailyEvaluations(from startDate: String, to endDate: String) throws -> [DailyEvaluationRecord] {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = """
            SELECT \(Self.dailyEvaluationSelectColumns)
            FROM \(DailyEvaluationRecord.databaseTableName)
            WHERE evaluationDate >= ? AND evaluationDate <= ?
            ORDER BY evaluationDate ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchDailyEvaluations(from:to:) prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, (startDate as NSString).utf8String, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, (endDate as NSString).utf8String, -1, SQLITE_TRANSIENT)

        var results: [DailyEvaluationRecord] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            results.append(Self.decodeDailyEvaluation(from: stmt))
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchDailyEvaluations(from:to:) step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return results
    }

    /// Queries all persisted daily evaluation records (unbounded), ordered newest-first (`evaluationDate DESC`).
    public func fetchAllDailyEvaluations() throws -> [DailyEvaluationRecord] {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = """
            SELECT \(Self.dailyEvaluationSelectColumns)
            FROM \(DailyEvaluationRecord.databaseTableName)
            ORDER BY evaluationDate DESC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchAllDailyEvaluations prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        var results: [DailyEvaluationRecord] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            results.append(Self.decodeDailyEvaluation(from: stmt))
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchAllDailyEvaluations step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return results
    }

    /// Queries all persisted temperature telemetry records, ordered chronologically ASC.
    public func fetchAllTemperatureRecords() throws -> [TemperatureTelemetryRecord] {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = """
            SELECT timestamp, rawCelsius, baselineOffsetCelsius
            FROM \(TemperatureTelemetryRecord.databaseTableName)
            ORDER BY timestamp ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchAllTemperatureRecords prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        var results: [TemperatureTelemetryRecord] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            let timestamp = sqlite3_column_int64(stmt, 0)
            let raw = sqlite3_column_double(stmt, 1)
            let offset = sqlite3_column_double(stmt, 2)
            results.append(TemperatureTelemetryRecord(timestamp: timestamp, rawCelsius: raw, baselineOffsetCelsius: offset))
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchAllTemperatureRecords step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return results
    }

    /// Queries all persisted sleep episodes, ordered newest-first (`endTime DESC`).
    public func fetchAllSleepEpisodes() throws -> [SleepEpisodeRecord] {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = """
            SELECT \(Self.sleepEpisodeSelectColumns)
            FROM \(SleepEpisodeRecord.databaseTableName)
            ORDER BY endTime DESC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchAllSleepEpisodes prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        var results: [SleepEpisodeRecord] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            results.append(Self.decodeSleepEpisode(from: stmt))
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchAllSleepEpisodes step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return results
    }

    /// Queries sleep episodes whose `[startTime, endTime]` interval overlaps `[startMs, endMs]`, ordered by `startTime ASC`.
    public func fetchSleepEpisodesOverlapping(from startMs: Int64, to endMs: Int64) throws -> [SleepEpisodeRecord] {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = """
            SELECT \(Self.sleepEpisodeSelectColumns)
            FROM \(SleepEpisodeRecord.databaseTableName)
            WHERE endTime >= ? AND startTime <= ?
            ORDER BY startTime ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchSleepEpisodesOverlapping prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int64(stmt, 1, startMs)
        sqlite3_bind_int64(stmt, 2, endMs)

        var results: [SleepEpisodeRecord] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            results.append(Self.decodeSleepEpisode(from: stmt))
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchSleepEpisodesOverlapping step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return results
    }

    /// Aggregates daytime heart rate, HRV, and skin temperature samples for `dateString` (`'YYYY-MM-DD'`),
    /// excluding timestamps that fall inside any sleep episode overlapping that local calendar day.
    public func fetchDaytimeBiometricsSummary(
        forDate dateString: String,
        timeZone: TimeZone = .current
    ) throws -> DaytimeBiometricsSummary {
        guard let (dayStartMs, nextDayStartMs) = Self.dayBoundsMs(for: dateString, timeZone: timeZone) else {
            logger.logAsync(.database, level: .warning, "fetchDaytimeBiometricsSummary(forDate:) received invalid date '\(dateString)'")
            return DaytimeBiometricsSummary(
                dateString: dateString,
                sampleCount: 0,
                latestHeartRateBpm: nil,
                averageHeartRateBpm: nil,
                minHeartRateBpm: nil,
                maxHeartRateBpm: nil,
                averageRmssdMs: nil,
                latestTemperatureCelsius: nil,
                temperatureSampleCount: 0,
                latestSampleTimestampMs: nil,
                samples: []
            )
        }

        let dayEndMs = nextDayStartMs - 1
        let allBiometrics = try fetchBiometrics(from: dayStartMs, to: dayEndMs)
        let allTemps = try fetchTemperature(from: dayStartMs, to: dayEndMs)
        let overlappingSleeps = try fetchSleepEpisodesOverlapping(from: dayStartMs, to: dayEndMs)

        let isDuringSleep: (Int64) -> Bool = { ts in
            overlappingSleeps.contains { episode in
                ts >= episode.startTime && ts <= episode.endTime
            }
        }

        let daytimeSamples = allBiometrics.filter { !isDuringSleep($0.timestamp) }
        let daytimeTemps = allTemps.filter { !isDuringSleep($0.timestamp) }

        let validHrSamples = daytimeSamples.filter { $0.heartRateBpm > 0 }
        let latestHr = validHrSamples.last?.heartRateBpm
        let avgHr: Double? = validHrSamples.isEmpty
            ? nil
            : round((validHrSamples.map(\.heartRateBpm).reduce(0.0, +) / Double(validHrSamples.count)) * 10.0) / 10.0
        let minHr = validHrSamples.map(\.heartRateBpm).min()
        let maxHr = validHrSamples.map(\.heartRateBpm).max()

        let validRmssd = daytimeSamples.map(\.rmssdMs).filter { $0 > 0 }
        let avgRmssd: Double? = validRmssd.isEmpty
            ? nil
            : round((validRmssd.reduce(0.0, +) / Double(validRmssd.count)) * 10.0) / 10.0

        let validTemps = daytimeTemps.filter { $0.rawCelsius > 0 }
        let latestTemp = validTemps.last?.rawCelsius

        let latestSampleTs: Int64?
        switch (daytimeSamples.last?.timestamp, daytimeTemps.last?.timestamp) {
        case let (a?, b?): latestSampleTs = max(a, b)
        case let (a?, nil): latestSampleTs = a
        case let (nil, b?): latestSampleTs = b
        case (nil, nil): latestSampleTs = nil
        }

        return DaytimeBiometricsSummary(
            dateString: dateString,
            sampleCount: daytimeSamples.count,
            latestHeartRateBpm: latestHr,
            averageHeartRateBpm: avgHr,
            minHeartRateBpm: minHr,
            maxHeartRateBpm: maxHr,
            averageRmssdMs: avgRmssd,
            latestTemperatureCelsius: latestTemp,
            temperatureSampleCount: daytimeTemps.count,
            latestSampleTimestampMs: latestSampleTs,
            samples: daytimeSamples
        )
    }

    // MARK: - Single-Pass On-the-Fly Daytime Stress Queries (v0.9)

    /// Queries workout sessions overlapping `[startMs, endMs]` (active, paused, or completed) for daytime stress stillness gating.
    private func fetchWorkoutSessionsOverlapping(from startMs: Int64, to endMs: Int64) throws -> [WorkoutSessionRecord] {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = """
            SELECT \(Self.workoutSessionSelectColumns)
            FROM \(WorkoutSessionRecord.databaseTableName)
            WHERE startTime <= ? AND COALESCE(endTime, lastCheckpointedAt) >= ?
            ORDER BY startTime ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchWorkoutSessionsOverlapping prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int64(stmt, 1, endMs)
        sqlite3_bind_int64(stmt, 2, startMs)

        var results: [WorkoutSessionRecord] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            results.append(Self.decodeWorkoutSession(from: stmt))
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "fetchWorkoutSessionsOverlapping step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return results
    }

    /// Computes stillness-gated 15-minute Daytime Stress buckets and daily totals on the fly for `dateString` (`'YYYY-MM-DD'`),
    /// excluding sleep windows, workout sessions, active `MET >= 2.0` activity minutes, and high-motion (`> 0.25`) samples.
    public func fetchDaytimeStressSummary(
        forDate dateString: String,
        timeZone: TimeZone = .current
    ) throws -> DaytimeStressSummary {
        guard let (dayStartMs, nextDayStartMs) = Self.dayBoundsMs(for: dateString, timeZone: timeZone) else {
            logger.logAsync(.database, level: .warning, "fetchDaytimeStressSummary(forDate:) received invalid date '\(dateString)'")
            return SignalProcessor.computeDaytimeStress(
                dateString: dateString,
                samples: [],
                temperatureSamples: [],
                excludedWindowsMs: [],
                activeMetTimestampsMs: [],
                restingHeartRateBaseline: 60.0,
                hrvBaseline: 45.0,
                temperatureBaseline: nil
            )
        }

        let dayEndMs = nextDayStartMs - 1
        let biometrics = try fetchBiometrics(from: dayStartMs, to: dayEndMs)
        let temperatures = try fetchTemperature(from: dayStartMs, to: dayEndMs)
        let activityIntervals = try fetchActivityIntervals(from: dayStartMs, to: dayEndMs)
        let overlappingSleeps = try fetchSleepEpisodesOverlapping(from: dayStartMs, to: dayEndMs)
        let overlappingWorkouts = try fetchWorkoutSessionsOverlapping(from: dayStartMs, to: dayEndMs)

        let baselineEval: DailyEvaluationRecord?
        if let exact = try fetchDailyEvaluation(for: dateString) {
            baselineEval = exact
        } else if let prior = try fetchLatestDailyEvaluation(before: dateString) {
            baselineEval = prior
        } else {
            baselineEval = try fetchLatestDailyEvaluation(before: nil)
        }
        let rhrBaseline = (baselineEval?.rhrBaseline ?? 0.0) > 0 ? baselineEval!.rhrBaseline : 60.0
        let hrvBaseline = (baselineEval?.hrvBaseline ?? 0.0) > 0 ? baselineEval!.hrvBaseline : 45.0
        let tempBaseline = baselineEval?.temperatureBaseline

        var excludedWindows: [(startMs: Int64, endMs: Int64)] = overlappingSleeps.map { ($0.startTime, $0.endTime) }
        for workout in overlappingWorkouts {
            let workoutEnd = workout.endTime ?? max(
                workout.startTime + Int64(workout.activeDurationSeconds + workout.pausedDurationSeconds) * 1000,
                workout.lastCheckpointedAt
            )
            excludedWindows.append((workout.startTime, max(workout.startTime, workoutEnd)))
        }

        var activeMetMinutes: Set<Int64> = []
        for interval in activityIntervals where interval.metValue >= 2.0 {
            let minuteFloor = (interval.timestampMs / 60_000) * 60_000
            activeMetMinutes.insert(minuteFloor)
        }

        return SignalProcessor.computeDaytimeStress(
            dateString: dateString,
            samples: biometrics.map {
                (timestampMs: $0.timestamp, heartRateBpm: $0.heartRateBpm, rmssdMs: $0.rmssdMs, motionIntensity: $0.motionIntensity)
            },
            temperatureSamples: temperatures.map { (timestampMs: $0.timestamp, celsius: $0.rawCelsius) },
            excludedWindowsMs: excludedWindows,
            activeMetTimestampsMs: activeMetMinutes,
            restingHeartRateBaseline: rhrBaseline,
            hrvBaseline: hrvBaseline,
            temperatureBaseline: tempBaseline
        )
    }

    /// Computes multi-day Daytime Stress summaries across `[startDate, endDate]` (`'YYYY-MM-DD'`, ascending)
    /// in a single range-query pass per table, returning days with at least one valid calm daytime bucket.
    public func fetchDaytimeStressSummaries(
        from startDate: String,
        to endDate: String,
        timeZone: TimeZone = .current
    ) throws -> [DaytimeStressSummary] {
        guard let (rangeStartMs, _) = Self.dayBoundsMs(for: startDate, timeZone: timeZone),
              let (_, nextEndDayMs) = Self.dayBoundsMs(for: endDate, timeZone: timeZone),
              rangeStartMs < nextEndDayMs else {
            return []
        }

        let rangeEndMs = nextEndDayMs - 1
        let allBiometrics = try fetchBiometrics(from: rangeStartMs, to: rangeEndMs)
        guard !allBiometrics.isEmpty else { return [] }

        let allTemps = try fetchTemperature(from: rangeStartMs, to: rangeEndMs)
        let allActivities = try fetchActivityIntervals(from: rangeStartMs, to: rangeEndMs)
        let allSleeps = try fetchSleepEpisodesOverlapping(from: rangeStartMs, to: rangeEndMs)
        let allWorkouts = try fetchWorkoutSessionsOverlapping(from: rangeStartMs, to: rangeEndMs)
        let allEvaluations = try fetchAllDailyEvaluations().sorted { $0.evaluationDate < $1.evaluationDate }

        var excludedWindows: [(startMs: Int64, endMs: Int64)] = allSleeps.map { ($0.startTime, $0.endTime) }
        for workout in allWorkouts {
            let workoutEnd = workout.endTime ?? max(
                workout.startTime + Int64(workout.activeDurationSeconds + workout.pausedDurationSeconds) * 1000,
                workout.lastCheckpointedAt
            )
            excludedWindows.append((workout.startTime, max(workout.startTime, workoutEnd)))
        }

        var activeMetMinutes: Set<Int64> = []
        for interval in allActivities where interval.metValue >= 2.0 {
            activeMetMinutes.insert((interval.timestampMs / 60_000) * 60_000)
        }

        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"

        var bioByDate: [String: [BiometricSampleRecord]] = [:]
        for sample in allBiometrics {
            let key = formatter.string(from: Date(timeIntervalSince1970: Double(sample.timestamp) / 1000.0))
            bioByDate[key, default: []].append(sample)
        }
        var tempByDate: [String: [TemperatureTelemetryRecord]] = [:]
        for temp in allTemps {
            let key = formatter.string(from: Date(timeIntervalSince1970: Double(temp.timestamp) / 1000.0))
            tempByDate[key, default: []].append(temp)
        }

        var summaries: [DaytimeStressSummary] = []
        for dateKey in bioByDate.keys.sorted() {
            guard dateKey >= startDate && dateKey <= endDate else { continue }
            guard let dayBios = bioByDate[dateKey], !dayBios.isEmpty else { continue }
            let dayTemps = tempByDate[dateKey] ?? []

            let baselineEval = allEvaluations.last(where: { $0.evaluationDate <= dateKey }) ?? allEvaluations.last
            let rhrBaseline = (baselineEval?.rhrBaseline ?? 0.0) > 0 ? baselineEval!.rhrBaseline : 60.0
            let hrvBaseline = (baselineEval?.hrvBaseline ?? 0.0) > 0 ? baselineEval!.hrvBaseline : 45.0
            let tempBaseline = baselineEval?.temperatureBaseline

            let summary = SignalProcessor.computeDaytimeStress(
                dateString: dateKey,
                samples: dayBios.map {
                    (timestampMs: $0.timestamp, heartRateBpm: $0.heartRateBpm, rmssdMs: $0.rmssdMs, motionIntensity: $0.motionIntensity)
                },
                temperatureSamples: dayTemps.map { (timestampMs: $0.timestamp, celsius: $0.rawCelsius) },
                excludedWindowsMs: excludedWindows,
                activeMetTimestampsMs: activeMetMinutes,
                restingHeartRateBaseline: rhrBaseline,
                hrvBaseline: hrvBaseline,
                temperatureBaseline: tempBaseline
            )
            if summary.validBucketCount > 0 {
                summaries.append(summary)
            }
        }
        return summaries
    }

    private func countRows(table: String) throws -> Int {
        guard let db = db else { throw DatabaseError.connectionFailed("Database closed") }
        let sql = "SELECT COUNT(*) FROM \(table);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "countRows(\(table)) prepare failed: \(msg)")
            throw DatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_ROW else {
            let msg = String(cString: sqlite3_errmsg(db))
            logger.logAsync(.database, level: .error, "countRows(\(table)) step failed (rc=\(rc)): \(msg)")
            throw DatabaseError.queryFailed(msg)
        }
        return Int(sqlite3_column_int(stmt, 0))
    }

    // MARK: - Decoding & Encoding Helpers

    private static func decodeSleepEpisode(from stmt: OpaquePointer?) -> SleepEpisodeRecord {
        let sessionId = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
        let startTime = sqlite3_column_int64(stmt, 1)
        let endTime = sqlite3_column_int64(stmt, 2)
        let duration = Int(sqlite3_column_int(stmt, 3))
        let efficiency = sqlite3_column_double(stmt, 4)
        let deep = Int(sqlite3_column_int(stmt, 5))
        let rem = Int(sqlite3_column_int(stmt, 6))
        let light = Int(sqlite3_column_int(stmt, 7))
        let awake = Int(sqlite3_column_int(stmt, 8))
        let lowestHr = Int(sqlite3_column_int(stmt, 9))
        let avgHr = sqlite3_column_double(stmt, 10)
        let avgRmssd = sqlite3_column_double(stmt, 11)
        let tempDev = sqlite3_column_double(stmt, 12)
        let stagesEncoded: String? = sqlite3_column_text(stmt, 13).map { String(cString: $0) }
        let avgRespRate: Double? = (sqlite3_column_type(stmt, 14) == SQLITE_NULL) ? nil : sqlite3_column_double(stmt, 14)
        let firmwareSleepScore: Int? = (sqlite3_column_type(stmt, 15) == SQLITE_NULL) ? nil : Int(sqlite3_column_int(stmt, 15))
        let firmwareContribJSON: String? = sqlite3_column_text(stmt, 16).map { String(cString: $0) }
        let rawWakeRate: Double? = (sqlite3_column_type(stmt, 17) == SQLITE_NULL) ? nil : sqlite3_column_double(stmt, 17)
        let rawLatency: Double? = (sqlite3_column_type(stmt, 18) == SQLITE_NULL) ? nil : sqlite3_column_double(stmt, 18)
        let rawMotionRatio: Double? = (sqlite3_column_type(stmt, 19) == SQLITE_NULL) ? nil : sqlite3_column_double(stmt, 19)
        let avgSpO2: Double? = (sqlite3_column_type(stmt, 20) == SQLITE_NULL) ? nil : sqlite3_column_double(stmt, 20)
        let lowSpO2: Double? = (sqlite3_column_type(stmt, 21) == SQLITE_NULL) ? nil : sqlite3_column_double(stmt, 21)
        let spo2Count: Int? = (sqlite3_column_type(stmt, 22) == SQLITE_NULL) ? nil : Int(sqlite3_column_int(stmt, 22))
        let tierRaw: String? = sqlite3_column_text(stmt, 23).map { String(cString: $0) }
        let regularityTier = tierRaw.flatMap(BreathingRegularityTier.init(rawValue:))

        return SleepEpisodeRecord(
            sessionId: sessionId,
            startTime: startTime,
            endTime: endTime,
            durationSeconds: duration,
            efficiencyRatio: efficiency,
            deepSleepSeconds: deep,
            remSleepSeconds: rem,
            lightSleepSeconds: light,
            awakeSeconds: awake,
            lowestHeartRate: lowestHr,
            averageHeartRate: avgHr,
            averageRmssd: avgRmssd,
            temperatureDeviation: tempDev,
            sleepStages: decodeSleepStages(stagesEncoded),
            averageRespiratoryRate: avgRespRate,
            firmwareSleepScore: firmwareSleepScore,
            firmwareContributors: decodeJSONString(SleepContributors.self, from: firmwareContribJSON),
            rawWakeTransitionsPerHour: rawWakeRate,
            rawLatencyMinutes: rawLatency,
            rawHighMotionBurstRatio: rawMotionRatio,
            averageSpO2: avgSpO2,
            lowestSpO2: lowSpO2,
            spo2SampleCount: spo2Count,
            breathingRegularityTier: regularityTier
        )
    }

    private static func decodeDailyEvaluation(from stmt: OpaquePointer?) -> DailyEvaluationRecord {
        let evalDate = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
        let readiness = Int(sqlite3_column_int(stmt, 1))
        let sleep = Int(sqlite3_column_int(stmt, 2))
        let rhr = sqlite3_column_double(stmt, 3)
        let hrv = sqlite3_column_double(stmt, 4)
        let tempBaseline: Double? = (sqlite3_column_type(stmt, 5) == SQLITE_NULL) ? nil : sqlite3_column_double(stmt, 5)
        let markdown: String? = sqlite3_column_text(stmt, 6).map { String(cString: $0) }
        let modelTag: String? = sqlite3_column_text(stmt, 7).map { String(cString: $0) }
        let generatedAt = sqlite3_column_int64(stmt, 8)
        let rhr60d: Double? = (sqlite3_column_type(stmt, 9) == SQLITE_NULL) ? nil : sqlite3_column_double(stmt, 9)
        let hrv60d: Double? = (sqlite3_column_type(stmt, 10) == SQLITE_NULL) ? nil : sqlite3_column_double(stmt, 10)
        let sleepDur14d: Double? = (sqlite3_column_type(stmt, 11) == SQLITE_NULL) ? nil : sqlite3_column_double(stmt, 11)
        let sleepDur60d: Double? = (sqlite3_column_type(stmt, 12) == SQLITE_NULL) ? nil : sqlite3_column_double(stmt, 12)
        let recoveryHours: Double? = (sqlite3_column_type(stmt, 13) == SQLITE_NULL) ? nil : sqlite3_column_double(stmt, 13)
        let sleepContribJSON: String? = sqlite3_column_text(stmt, 14).map { String(cString: $0) }
        let readinessContribJSON: String? = sqlite3_column_text(stmt, 15).map { String(cString: $0) }
        let nocturnalResp: Double? = (sqlite3_column_type(stmt, 16) == SQLITE_NULL) ? nil : sqlite3_column_double(stmt, 16)
        let respBaseline: Double? = (sqlite3_column_type(stmt, 17) == SQLITE_NULL) ? nil : sqlite3_column_double(stmt, 17)
        let aiGenAt: Int64? = (sqlite3_column_type(stmt, 18) == SQLITE_NULL) ? nil : sqlite3_column_int64(stmt, 18)
        let aiSource: String? = sqlite3_column_text(stmt, 19).map { String(cString: $0) }
        let overnightSpO2: Double? = (sqlite3_column_type(stmt, 20) == SQLITE_NULL) ? nil : sqlite3_column_double(stmt, 20)
        let evalTierRaw: String? = sqlite3_column_text(stmt, 21).map { String(cString: $0) }
        let evalRegularityTier = evalTierRaw.flatMap(BreathingRegularityTier.init(rawValue:))

        return DailyEvaluationRecord(
            evaluationDate: evalDate,
            readinessScore: readiness,
            sleepScore: sleep,
            rhrBaseline: rhr,
            hrvBaseline: hrv,
            temperatureBaseline: tempBaseline,
            rhrBaseline60d: rhr60d,
            hrvBaseline60d: hrv60d,
            sleepDurationBaseline14d: sleepDur14d,
            sleepDurationBaseline60d: sleepDur60d,
            recoveryIndexHours: recoveryHours,
            sleepContributors: decodeJSONString(SleepContributors.self, from: sleepContribJSON),
            readinessContributors: decodeJSONString(ReadinessContributors.self, from: readinessContribJSON),
            nocturnalRespiratoryRate: nocturnalResp,
            respiratoryRateBaseline: respBaseline,
            aiSynthesisMarkdown: markdown,
            aiModelTag: modelTag,
            aiSynthesisGeneratedAt: aiGenAt,
            aiSynthesisSource: aiSource,
            overnightSpO2Average: overnightSpO2,
            breathingRegularityTier: evalRegularityTier,
            generatedAt: generatedAt
        )
    }

    private static func encodeJSONString<T: Encodable>(_ value: T?) -> String? {
        guard let value else { return nil }
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func decodeJSONString<T: Decodable>(_ type: T.Type, from json: String?) -> T? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func encodeSleepStages(_ stages: [SleepStage]?) -> String? {
        guard let stages = stages else { return nil }
        return stages.map { String($0.rawValue) }.joined(separator: ",")
    }

    private static func decodeSleepStages(_ encoded: String?) -> [SleepStage]? {
        guard let encoded = encoded else { return nil }
        let trimmed = encoded.trimmingCharacters(in: CharacterSet(charactersIn: "[] \t\n\r"))
        if trimmed.isEmpty { return [] }
        return trimmed.split(separator: ",").map { token in
            let cleaned = token.trimmingCharacters(in: .whitespacesAndNewlines)
            if let raw = UInt8(cleaned), let stage = SleepStage(rawValue: raw) {
                return stage
            }
            return .unknown
        }
    }

    private static func dayBoundsMs(for evaluationDate: String, timeZone: TimeZone) -> (startMs: Int64, nextDayStartMs: Int64)? {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        guard let dayStart = formatter.date(from: evaluationDate) else { return nil }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let nextDayStart = calendar.date(byAdding: .day, value: 1, to: dayStart) else { return nil }

        let startMs = Int64(dayStart.timeIntervalSince1970 * 1000.0)
        let nextDayStartMs = Int64(nextDayStart.timeIntervalSince1970 * 1000.0)
        return (startMs, nextDayStartMs)
    }
}
