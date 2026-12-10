import GRDB

/// A sanitized video kept for playback in My story. The key is stored only in the encrypted database.
public struct OwnStoryVideo: Equatable, Sendable {
    public let file: AttachmentLocalFile
    public let fileName: String

    public init(file: AttachmentLocalFile, fileName: String) {
        self.file = file
        self.fileName = fileName
    }
}

public extension StoryStore {
    /// The encrypted copy of an active own story video, read only when the viewer reaches it.
    func ownVideo(id: String) throws(MsgrStorageError) -> OwnStoryVideo? {
        try read { db in
            guard let row = try Row.fetchOne(db, sql: """
            SELECT v.file_id, v.file_key, v.nonce, v.file_name
            FROM own_story_videos v JOIN own_stories s ON s.id = v.story_id
            WHERE s.id = ? AND s.expires_at > ? AND (SELECT stories FROM preferences WHERE id = 1) = 1
            """, arguments: [id, now()]) else { return nil }
            return OwnStoryVideo(
                file: AttachmentLocalFile(fileID: row["file_id"], key: row["file_key"], nonce: row["nonce"]),
                fileName: row["file_name"]
            )
        }
    }
}

extension MsgrMigrations {
    /// Own videos share the lifetime of their story without changing the received story schema.
    static func registerOwnStoryVideos(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v34_own_story_videos") { db in
            try db.execute(sql: """
            CREATE TABLE own_story_videos (
                story_id TEXT PRIMARY KEY NOT NULL REFERENCES own_stories(id) ON DELETE CASCADE,
                file_id TEXT UNIQUE NOT NULL,
                file_key BLOB NOT NULL,
                nonce BLOB NOT NULL,
                file_name TEXT NOT NULL
            );
            """)
        }
    }
}
