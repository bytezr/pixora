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
        guard (0...3).contains(schemaVersion) else { sqlite3_close(db); throw LibraryError.database("索引版本不受支持，请使用更新版本的 Pixora") }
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
        do { try Self.migrateTrashState(db) }
        catch { sqlite3_close(db); throw error }
    }
    deinit { sqlite3_close(db) }
    private static func migrateTrashState(_ connection: OpaquePointer?) throws {
        var statement: OpaquePointer?
        sqlite3_prepare_v2(connection,"PRAGMA user_version",-1,&statement,nil)
        let version = sqlite3_step(statement) == SQLITE_ROW ? sqlite3_column_int(statement,0) : -1
        sqlite3_finalize(statement)
        guard version == 2 || version == 3 else { throw LibraryError.database("索引版本不兼容") }
        guard version == 2 else { return }
        let migration = """
        BEGIN IMMEDIATE;
        ALTER TABLE assets ADD COLUMN trashed INTEGER NOT NULL DEFAULT 0 CHECK(trashed IN (0,1));
        PRAGMA user_version=3;
        COMMIT;
        """
        guard sqlite3_exec(connection,migration,nil,nil,nil) == SQLITE_OK else {
            sqlite3_exec(connection,"ROLLBACK",nil,nil,nil)
            throw LibraryError.database("删除记录保护升级失败，原索引已保留")
        }
    }
    /// SQLite's online backup includes committed WAL pages without copying a live file.
    public func backup(to url: URL) throws {
        guard !FileManager.default.fileExists(atPath:url.path) else { throw LibraryError.database("备份目标已存在") }
        var target: OpaquePointer?
        guard sqlite3_open(url.path,&target) == SQLITE_OK else { sqlite3_close(target); throw failure() }
        defer { sqlite3_close(target) }
        try Self.copyDatabase(from:db,to:target)
        // The backup can copy a WAL header into a connection initially opened in
        // DELETE mode. Reopen to read the copied journal mode before changing it.
        guard sqlite3_close(target) == SQLITE_OK else { throw LibraryError.database("无法关闭备份索引") }
        target = nil
        guard sqlite3_open(url.path,&target) == SQLITE_OK else { throw LibraryError.database("无法完成独立备份文件") }
        var mode: OpaquePointer?
        guard sqlite3_prepare_v2(target,"PRAGMA journal_mode=DELETE",-1,&mode,nil) == SQLITE_OK else { throw LibraryError.database("无法完成独立备份文件") }
        let standalone = sqlite3_step(mode) == SQLITE_ROW && sqlite3_column_text(mode,0).map({ String(cString:$0) }) == "delete"
        sqlite3_finalize(mode)
        guard standalone else { throw LibraryError.database("无法完成独立备份文件") }
        guard sqlite3_close(target) == SQLITE_OK else { throw LibraryError.database("无法关闭备份索引") }
        target = nil
        // Some system SQLite builds retain the shared-memory file after the
        // verified DELETE transition. No connection or WAL transaction remains.
        for suffix in ["-wal","-shm"] {
            let auxiliary = URL(fileURLWithPath:url.path + suffix)
            if FileManager.default.fileExists(atPath:auxiliary.path) { try FileManager.default.removeItem(at:auxiliary) }
        }
    }
    private static func openImmutableBackup(_ url: URL, connection: inout OpaquePointer?) -> Int32 {
        var uri = URLComponents()
        uri.scheme = "file"; uri.path = url.path
        uri.queryItems = [URLQueryItem(name:"immutable",value:"1")]
        guard let name = uri.string else { return SQLITE_CANTOPEN }
        // Inspection and restore must never create WAL/SHM files in a saved backup.
        return sqlite3_open_v2(name,&connection,SQLITE_OPEN_READONLY | SQLITE_OPEN_URI,nil)
    }
    public static func validateBackup(_ url: URL) throws {
        var source: OpaquePointer?
        guard openImmutableBackup(url,connection:&source) == SQLITE_OK else {
            sqlite3_close(source); throw LibraryError.database("无法读取备份索引")
        }
        defer { sqlite3_close(source) }
        for (sql,expected) in [("SELECT user_version IN (2,3) FROM pragma_user_version","1"),("PRAGMA quick_check","ok"),
                               ("SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('roots','assets','tags','asset_tags')","4")] {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(source,sql,-1,&statement,nil) == SQLITE_OK else { throw LibraryError.database("备份索引无效") }
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW,
                  sqlite3_column_text(statement,0).map({ String(cString:$0) }) == expected else {
                throw LibraryError.database("备份索引损坏或版本不兼容")
            }
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(source,"PRAGMA foreign_key_check",-1,&statement,nil) == SQLITE_OK else { throw LibraryError.database("备份关联无效") }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw LibraryError.database("备份关联损坏") }
    }
    /// Caller quiesces library workflows. Existing connections and asset IDs survive.
    public func restore(from url: URL) throws {
        try Self.validateBackup(url)
        var source: OpaquePointer?
        guard Self.openImmutableBackup(url,connection:&source) == SQLITE_OK else {
            sqlite3_close(source); throw failure()
        }
        defer { sqlite3_close(source) }
        try Self.copyDatabase(from:source,to:db)
        try Self.migrateTrashState(db)
    }
    private static func copyDatabase(from source: OpaquePointer?,to target: OpaquePointer?) throws {
        guard let backup = sqlite3_backup_init(target,"main",source,"main") else { throw LibraryError.database("无法锁定索引，请稍后重试") }
        let step = sqlite3_backup_step(backup,-1)
        let finish = sqlite3_backup_finish(backup)
        guard step == SQLITE_DONE, finish == SQLITE_OK else { throw LibraryError.database("索引复制未完成，原索引未被替换") }
    }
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
                modified=excluded.modified,capture_time=excluded.capture_time,metadata=excluded.metadata,missing=0,trashed=0,scan_token=excluded.scan_token,parent_path=excluded.parent_path
                """, [asset.id,asset.rootID,asset.identity,asset.path,asset.name,asset.modified,asset.metadata.captureTime,try encoder.encode(asset),token,asset.url.deletingLastPathComponent().path])
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    public func relocate(id: String, to asset: Asset) throws {
        try execute("UPDATE assets SET root_id=?,identity=?,path=?,filename=?,modified=?,capture_time=?,metadata=?,parent_path=?,missing=0 WHERE id=?", [asset.rootID,asset.identity,asset.path,asset.name,asset.modified,asset.metadata.captureTime,try encoder.encode(asset),asset.url.deletingLastPathComponent().path,id])
        guard sqlite3_changes(db) == 1 else { throw LibraryError.database("照片已不在资料库中，文件移动已取消") }
    }
    /// Hidden tombstones retain the stable ID, marks and categories for a same-file restore.
    public func archiveTrashedAsset(id: String) throws {
        try execute("UPDATE assets SET trashed=1,missing=1 WHERE id=? AND trashed=0",[id])
        guard sqlite3_changes(db) == 1 else { throw LibraryError.database("照片已不在资料库中，删除操作已取消") }
    }
    public func asset(identity: String) throws -> Asset? {
        let s = try statement("SELECT id FROM assets WHERE identity=? AND trashed=0",[identity])
        defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW else { return nil }
        return try asset(id:string(s,0))
    }
    /// Reconnect explicitly selected missing records. An unmarked discovered duplicate
    /// can be merged, but an independently annotated photo must never be discarded.
    public func reconnectMissing(id: String, to relocated: Asset, replacingUnmarkedID: String? = nil) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            let old = try asset(id:id)
            guard old.missing else { throw LibraryError.inaccessible("照片尚未标记为丢失，请重新扫描后再定位") }
            if let duplicate = replacingUnmarkedID {
                let candidate = try asset(id:duplicate)
                guard duplicate != id, candidate.identity == relocated.identity,
                      candidate.rating == 0, candidate.flag == 0, candidate.label == 0, !candidate.favorite else {
                    throw LibraryError.inaccessible("目标照片已有标记，无法合并；原关联已保留")
                }
                let tags = try statement("SELECT count(*) FROM asset_tags WHERE asset_id=?",[duplicate])
                defer { sqlite3_finalize(tags) }
                guard sqlite3_step(tags) == SQLITE_ROW, sqlite3_column_int64(tags,0) == 0 else {
                    throw LibraryError.inaccessible("目标照片已有分类，无法合并；原关联已保留")
                }
                try execute("DELETE FROM assets WHERE id=?",[duplicate])
            }
            try relocate(id:id,to:relocated)
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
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
    public func finishScan(rootID: String, token: String) throws { try execute("UPDATE assets SET missing=1 WHERE root_id=? AND scan_token<>? AND trashed=0", [rootID,token]) }
    public func mark(ids: Set<String>, rating: Int? = nil, flag: Int? = nil, label: Int? = nil) throws {
        var assignments: [String] = []; var values: [Any] = []
        if let rating { assignments.append("rating=?"); values.append(rating) }
        if let flag { assignments.append("flag=?"); values.append(flag) }
        if let label { assignments.append("label=?"); values.append(label) }
        guard !assignments.isEmpty else { return }
        try execute("BEGIN IMMEDIATE")
        do {
            for id in ids {
                try execute("UPDATE assets SET \(assignments.joined(separator: ",")) WHERE id=? AND trashed=0", values + [id])
                guard sqlite3_changes(db) == 1 else { throw LibraryError.database("部分照片已不在资料库中，请刷新后重试") }
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    /// The scope and filters as one predicate, shared by the page query and the
    /// category counts. The counts leave the category filter out, so choosing one
    /// category does not zero the others.
    private func predicate(_ query: PhotoQuery,includingTag: Bool = true) -> (String,[Any]) {
        var whereSQL = ["trashed=0","rating>=?"]; var values: [Any] = [query.minimumRating]
        if query.availability == .available { whereSQL.append("missing=0") }
        if query.availability == .missing { whereSQL.append("missing=1") }
        if !query.camera.isEmpty { whereSQL.append("instr(lower(coalesce(json_extract(CAST(metadata AS TEXT),'$.metadata.camera'),'')),lower(?))>0"); values.append(query.camera) }
        if !query.lens.isEmpty { whereSQL.append("instr(lower(coalesce(json_extract(CAST(metadata AS TEXT),'$.metadata.lens'),'')),lower(?))>0"); values.append(query.lens) }
        if let format = query.format {
            whereSQL.append("(" + format.extensions.map { _ in "lower(filename) LIKE ?" }.joined(separator:" OR ") + ")")
            values += format.extensions.map { "%.\($0)" }
        }
        if let from = query.captureDateFrom { whereSQL.append("replace(substr(capture_time,1,10),':','-')>=?"); values.append(from) }
        if let through = query.captureDateThrough {
            whereSQL.append("capture_time<>'' AND replace(substr(capture_time,1,10),':','-')<=?"); values.append(through)
        }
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
        guard query.validDateRange else { throw LibraryError.inaccessible("拍摄日期范围无效，请使用 YYYY-MM-DD 并检查起止顺序") }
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
    public func matchingAssetIDs(_ query: PhotoQuery) throws -> Set<String> {
        guard query.validDateRange else { throw LibraryError.inaccessible("拍摄日期范围无效") }
        let (predicate,values) = self.predicate(query)
        let s = try statement("SELECT id FROM assets WHERE \(predicate)",values)
        defer { sqlite3_finalize(s) }
        var ids: Set<String> = []
        while sqlite3_step(s) == SQLITE_ROW { ids.insert(string(s,0)) }
        return ids
    }
    /// Resolve the entire selection against live marks in bounded SQL parameter batches.
    public func selectionAssets(ids: Set<String>, matching query: PhotoQuery = PhotoQuery()) throws -> [Asset] {
        guard query.validDateRange else { throw LibraryError.inaccessible("拍摄日期范围无效") }
        let ordered = ids.sorted(), (predicate,values) = self.predicate(query)
        var result: [Asset] = []
        for offset in stride(from:0,to:ordered.count,by:500) {
            let batch = Array(ordered[offset..<min(offset + 500,ordered.count)])
            let placeholders = Array(repeating:"?",count:batch.count).joined(separator:",")
            let s = try statement("SELECT id,metadata,rating,flag,label,favorite,missing FROM assets WHERE \(predicate) AND id IN (\(placeholders))",values + batch.map { $0 as Any })
            defer { sqlite3_finalize(s) }
            while sqlite3_step(s) == SQLITE_ROW {
                var asset = try decoder.decode(Asset.self,from:data(s,1))
                asset.id = string(s,0); asset.rating = Int(sqlite3_column_int(s,2)); asset.flag = Int(sqlite3_column_int(s,3))
                asset.label = Int(sqlite3_column_int(s,4)); asset.favorite = sqlite3_column_int(s,5) != 0; asset.missing = sqlite3_column_int(s,6) != 0
                result.append(asset)
            }
        }
        return result.sorted { ($0.name,$0.id) < ($1.name,$1.id) }
    }
    /// Resolve an ID through the index; automation never supplies a forged file path.
    public func asset(id: String) throws -> Asset {
        let s = try statement("SELECT id,metadata,rating,flag,label,favorite,missing FROM assets WHERE id=? AND trashed=0",[id])
        defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW else { throw LibraryError.database("照片已不在资料库中，请刷新后重试") }
        var asset = try decoder.decode(Asset.self,from:data(s,1))
        asset.id = string(s,0); asset.rating = Int(sqlite3_column_int(s,2)); asset.flag = Int(sqlite3_column_int(s,3))
        asset.label = Int(sqlite3_column_int(s,4)); asset.favorite = sqlite3_column_int(s,5) != 0
        asset.missing = sqlite3_column_int(s,6) != 0
        return asset
    }
    public func tagCounts(_ query: PhotoQuery) throws -> [TagCount] {
        guard query.validDateRange else { throw LibraryError.inaccessible("拍摄日期范围无效") }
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
