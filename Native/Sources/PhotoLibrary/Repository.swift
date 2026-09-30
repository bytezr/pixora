import Foundation
import SQLite3

/// All SQLite access is serialized here. UI and scanner depend on this boundary, not SQL.
public actor PhotoRepository {
    private var db: OpaquePointer?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { sqlite3_close(db); throw LibraryError.database("无法打开照片索引") }
        var version: OpaquePointer?
        sqlite3_prepare_v2(db,"PRAGMA user_version",-1,&version,nil)
        let schemaVersion = sqlite3_step(version) == SQLITE_ROW ? sqlite3_column_int(version,0) : -1
        sqlite3_finalize(version)
        guard (0...2).contains(schemaVersion) else { sqlite3_close(db); throw LibraryError.database("索引版本不受支持，请使用更新版本的 Pixora") }
        let schema = """
        PRAGMA journal_mode=WAL;
        PRAGMA foreign_keys=ON;
        PRAGMA busy_timeout=5000;
        CREATE TABLE IF NOT EXISTS roots(id TEXT PRIMARY KEY, path TEXT NOT NULL UNIQUE, bookmark BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS assets(id TEXT PRIMARY KEY, root_id TEXT NOT NULL REFERENCES roots(id) ON DELETE CASCADE,
          identity TEXT NOT NULL UNIQUE, path TEXT NOT NULL, filename TEXT NOT NULL, modified REAL NOT NULL,
          capture_time TEXT NOT NULL, metadata BLOB NOT NULL, rating INTEGER NOT NULL DEFAULT 0 CHECK(rating BETWEEN 0 AND 5),
          flag INTEGER NOT NULL DEFAULT 0 CHECK(flag BETWEEN -1 AND 1), label INTEGER NOT NULL DEFAULT 0 CHECK(label BETWEEN 0 AND 5),
          favorite INTEGER NOT NULL DEFAULT 0, missing INTEGER NOT NULL DEFAULT 0, scan_token TEXT NOT NULL);
        CREATE INDEX IF NOT EXISTS asset_root_name ON assets(root_id,filename,id);
        CREATE INDEX IF NOT EXISTS asset_workflow ON assets(rating,flag,label);
        CREATE INDEX IF NOT EXISTS asset_capture ON assets(capture_time,id);
        CREATE TABLE IF NOT EXISTS tags(id TEXT PRIMARY KEY,name TEXT NOT NULL,parent_id TEXT REFERENCES tags(id));
        CREATE TABLE IF NOT EXISTS asset_tags(asset_id TEXT REFERENCES assets(id) ON DELETE CASCADE,tag_id TEXT REFERENCES tags(id) ON DELETE CASCADE,PRIMARY KEY(asset_id,tag_id));
        """
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, schema, nil, nil, &error) == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? "数据库初始化失败"
            sqlite3_free(error); sqlite3_close(db); throw LibraryError.database(message)
        }
        if schemaVersion < 2 {
            let migration = """
            BEGIN IMMEDIATE;
            ALTER TABLE assets ADD COLUMN parent_path TEXT NOT NULL DEFAULT '';
            UPDATE assets SET parent_path=CASE WHEN length(path)=length(filename)+1 THEN '/' ELSE substr(path,1,length(path)-length(filename)-1) END;
            CREATE INDEX asset_directory ON assets(root_id,parent_path,filename,id);
            PRAGMA user_version=2;
            COMMIT;
            """
            guard sqlite3_exec(db,migration,nil,nil,&error) == SQLITE_OK else {
                let message = error.map { String(cString:$0) } ?? "索引升级失败"
                sqlite3_free(error); sqlite3_exec(db,"ROLLBACK",nil,nil,nil); sqlite3_close(db)
                throw LibraryError.database(message)
            }
        }
    }
    deinit { sqlite3_close(db) }
    private func statement(_ sql: String, _ values: [Any] = []) throws -> OpaquePointer {
        var result: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &result, nil) == SQLITE_OK, let result else { throw failure() }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            let i = Int32(index + 1)
            if let data = value as? Data { _ = data.withUnsafeBytes { sqlite3_bind_blob(result, i, $0.baseAddress, Int32(data.count), transient) } }
            else if let n = value as? Int { sqlite3_bind_int64(result, i, Int64(n)) }
            else if let n = value as? Double { sqlite3_bind_double(result, i, n) }
            else { sqlite3_bind_text(result, i, String(describing: value), -1, transient) }
        }
        return result
    }
    private func failure() -> LibraryError { .database(db.map { String(cString: sqlite3_errmsg($0)) } ?? "索引已关闭") }
    private func execute(_ sql: String, _ values: [Any] = []) throws {
        let s = try statement(sql, values); defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_DONE else { throw failure() }
    }
    private func string(_ s: OpaquePointer, _ i: Int32) -> String { sqlite3_column_text(s,i).map { String(cString: $0) } ?? "" }
    private func data(_ s: OpaquePointer, _ i: Int32) -> Data { Data(bytes: sqlite3_column_blob(s,i)!, count: Int(sqlite3_column_bytes(s,i))) }
    public func roots() throws -> [FolderRoot] {
        let s = try statement("SELECT id,path,bookmark FROM roots ORDER BY path"); defer { sqlite3_finalize(s) }
        var rows: [FolderRoot] = []
        while sqlite3_step(s) == SQLITE_ROW { rows.append(FolderRoot(id: string(s,0), path: string(s,1), bookmark: data(s,2))) }
        return rows
    }
    public func addRoot(_ input: URL) throws -> FolderRoot {
        let url = input.resolvingSymlinksInPath().standardizedFileURL
        if let existing = try roots().first(where: { $0.path == url.path }) { return existing }
        // Overlapping roots would make ownership and missing detection ambiguous.
        guard try !roots().contains(where: { url.path.hasPrefix($0.path + "/") || $0.path.hasPrefix(url.path + "/") }) else {
            throw LibraryError.inaccessible("该目录与已有目录重叠，请选择一个独立目录")
        }
        let root = FolderRoot(id: UUID().uuidString, path: url.path, bookmark: try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil))
        try execute("INSERT INTO roots VALUES(?,?,?)", [root.id,root.path,root.bookmark]); return root
    }
    public func updateRoot(_ root: FolderRoot) throws { try execute("UPDATE roots SET path=?,bookmark=? WHERE id=?", [root.path,root.bookmark,root.id]) }
    public func removeRoot(_ id: String) throws { try execute("DELETE FROM roots WHERE id=?", [id]) }
    public func ingest(_ assets: [Asset], token: String) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            for asset in assets {
                try execute("""
                INSERT INTO assets(id,root_id,identity,path,filename,modified,capture_time,metadata,scan_token,parent_path) VALUES(?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(identity) DO UPDATE SET root_id=excluded.root_id,path=excluded.path,filename=excluded.filename,
                modified=excluded.modified,capture_time=excluded.capture_time,metadata=excluded.metadata,missing=0,scan_token=excluded.scan_token,parent_path=excluded.parent_path
                """, [asset.id,asset.rootID,asset.identity,asset.path,asset.name,asset.modified,asset.metadata.captureTime,try encoder.encode(asset),token,asset.url.deletingLastPathComponent().path])
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    public func relocate(id: String, to asset: Asset) throws {
        try execute("UPDATE assets SET root_id=?,identity=?,path=?,filename=?,modified=?,capture_time=?,metadata=?,parent_path=?,missing=0 WHERE id=?", [asset.rootID,asset.identity,asset.path,asset.name,asset.modified,asset.metadata.captureTime,try encoder.encode(asset),asset.url.deletingLastPathComponent().path,id])
    }
    /// A file sent to the Trash has left the library; it is not a missing file
    /// waiting to come back, so its row goes, and its tags with it (cascade).
    public func removeAssets(ids: [String]) throws {
        guard !ids.isEmpty else { return }
        try execute("BEGIN IMMEDIATE")
        do {
            for id in ids { try execute("DELETE FROM assets WHERE id=?", [id]) }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    public func finishScan(rootID: String, token: String) throws { try execute("UPDATE assets SET missing=1 WHERE root_id=? AND scan_token<>?", [rootID,token]) }
    public func mark(ids: Set<String>, rating: Int? = nil, flag: Int? = nil, label: Int? = nil) throws {
        var assignments: [String] = []; var values: [Any] = []
        if let rating { assignments.append("rating=?"); values.append(rating) }
        if let flag { assignments.append("flag=?"); values.append(flag) }
        if let label { assignments.append("label=?"); values.append(label) }
        guard !assignments.isEmpty else { return }
        try execute("BEGIN IMMEDIATE")
        do {
            for id in ids { try execute("UPDATE assets SET \(assignments.joined(separator: ",")) WHERE id=?", values + [id]) }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    /// The scope and filters as one predicate, shared by the page query and the
    /// category counts. The counts leave the category filter out, so choosing one
    /// category does not zero the others.
    private func predicate(_ query: PhotoQuery,includingTag: Bool = true) -> (String,[Any]) {
        var whereSQL = ["rating>=?"]; var values: [Any] = [query.minimumRating]
        if let root = query.rootID { whereSQL.append("root_id=?"); values.append(root) }
        if let directory = query.directory, query.scope != .library {
            if query.scope == .folder { whereSQL.append("parent_path=?"); values.append(directory) }
            else {
                // Descendants as a prefix range over the indexed `parent_path`: '/' is
                // 0x2F, so everything below `dir/` sorts under `dir0`. A LIKE would
                // scan the table instead of seeking the index.
                whereSQL.append("(parent_path=? OR (parent_path>=? AND parent_path<?))")
                values.append(directory); values.append(directory + "/"); values.append(directory + "0")
            }
        }
        if !query.search.isEmpty { whereSQL.append("instr(lower(filename),lower(?))>0"); values.append(query.search) }
        if let flag = query.flag { whereSQL.append("flag=?"); values.append(flag) }
        if let label = query.label { whereSQL.append("label=?"); values.append(label) }
        if includingTag, let tag = query.tag {
            whereSQL.append("id IN (SELECT asset_id FROM asset_tags WHERE tag_id=?)"); values.append(tag)
        }
        return (whereSQL.joined(separator: " AND "),values)
    }
    public func query(_ query: PhotoQuery, offset: Int = 0, limit: Int = 300) throws -> PhotoPage {
        let (predicate,values) = self.predicate(query)
        let count = try statement("SELECT count(*) FROM assets WHERE \(predicate)",values)
        guard sqlite3_step(count) == SQLITE_ROW else { sqlite3_finalize(count); throw failure() }
        let total = Int(sqlite3_column_int64(count,0)); sqlite3_finalize(count)
        let sort: String
        switch query.sort { case .filename: sort = "filename COLLATE NOCASE"; case .captureTime: sort = "capture_time DESC"; case .modified: sort = "modified DESC"; case .rating: sort = "rating DESC" }
        let s = try statement("SELECT id,metadata,rating,flag,label,favorite,missing FROM assets WHERE \(predicate) ORDER BY \(sort),id LIMIT ? OFFSET ?", values + [max(1,min(limit,1000)),max(0,offset)])
        defer { sqlite3_finalize(s) }; var assets: [Asset] = []
        while sqlite3_step(s) == SQLITE_ROW {
            var asset = try decoder.decode(Asset.self, from: data(s,1))
            asset.id = string(s,0); asset.rating = Int(sqlite3_column_int(s,2)); asset.flag = Int(sqlite3_column_int(s,3)); asset.label = Int(sqlite3_column_int(s,4)); asset.favorite = sqlite3_column_int(s,5) != 0; asset.missing = sqlite3_column_int(s,6) != 0
            assets.append(asset)
        }
        return PhotoPage(assets: assets,total: total)
    }
    public func tagCounts(_ query: PhotoQuery) throws -> [TagCount] {
        let (predicate,values) = self.predicate(query,includingTag: false)
        let s = try statement("""
        SELECT tags.name,count(*) FROM asset_tags JOIN tags ON tags.id=asset_tags.tag_id
        WHERE asset_tags.asset_id IN (SELECT id FROM assets WHERE \(predicate))
        GROUP BY tags.name ORDER BY count(*) DESC,tags.name
        """,values)
        defer { sqlite3_finalize(s) }
        var counts: [TagCount] = []
        while sqlite3_step(s) == SQLITE_ROW { counts.append(TagCount(name:string(s,0),count:Int(sqlite3_column_int64(s,1)))) }
        return counts
    }
    /// Replaces each asset's categories outright: classifying again must correct a
    /// previous answer rather than pile a second one on top of it. One transaction
    /// for the whole batch — a per-photo transaction made a library take minutes.
    public func setTags(_ categories: [String:Set<String>]) throws {
        guard !categories.isEmpty else { return }
        try execute("BEGIN IMMEDIATE")
        do {
            for (assetID,names) in categories {
                try execute("DELETE FROM asset_tags WHERE asset_id=?",[assetID])
                for name in names {
                    try execute("INSERT OR IGNORE INTO tags(id,name) VALUES(?,?)",[name,name])
                    try execute("INSERT OR IGNORE INTO asset_tags(asset_id,tag_id) VALUES(?,?)",[assetID,name])
                }
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
}
