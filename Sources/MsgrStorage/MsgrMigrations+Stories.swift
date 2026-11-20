import GRDB

extension MsgrMigrations {
    /// MSGR-23.3-IOS: pointer-only story content and separate local encrypted-file associations.
    static func registerStories(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v21_stories") { db in
            try db.execute(sql: """
            ALTER TABLE preferences ADD COLUMN stories INTEGER NOT NULL DEFAULT 1 CHECK (stories IN (0, 1));
            CREATE TABLE stories (
                authorAci TEXT NOT NULL,
                timestamp INTEGER NOT NULL,
                groupId TEXT,
                body TEXT,
                background TEXT,
                font TEXT,
                attachmentJSON TEXT,
                caption TEXT,
                linkURL TEXT,
                receivedAt INTEGER NOT NULL,
                expiresAt INTEGER NOT NULL,
                viewed INTEGER NOT NULL DEFAULT 0 CHECK (viewed IN (0, 1)),
                PRIMARY KEY (authorAci, timestamp),
                CHECK ((body IS NOT NULL AND background IS NOT NULL AND font IS NOT NULL AND attachmentJSON IS NULL)
                    OR (body IS NULL AND background IS NULL AND font IS NULL AND attachmentJSON IS NOT NULL))
            );
            CREATE INDEX stories_expiry ON stories(expiresAt);
            CREATE TABLE story_files (
                authorAci TEXT NOT NULL,
                timestamp INTEGER NOT NULL,
                fileId TEXT NOT NULL UNIQUE,
                PRIMARY KEY (authorAci, timestamp, fileId),
                FOREIGN KEY (authorAci, timestamp) REFERENCES stories(authorAci, timestamp) ON DELETE CASCADE
            );
            """)
        }
    }
}
