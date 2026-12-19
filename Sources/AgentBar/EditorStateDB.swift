import Foundation
import SQLite3

/// One value out of an editor's `state.vscdb` — the key/value SQLite store that
/// Cursor and Antigravity keep their own sign-in in.
///
/// **Opened immutable.** `immutable=1` tells SQLite the file cannot change while
/// it is open, so it takes no lock, reads no WAL, writes no journal and never
/// checkpoints: there is no code path from here that can alter the editor's
/// database, even one the editor is writing at the same moment. The worst a
/// concurrent write can do to us is a read that fails or comes back stale, and
/// both of those are "no reading".
enum EditorStateDB {
    /// The value under `key` in `ItemTable`, as text, or nil for anything else:
    /// no file, no table, no row, not text.
    static func value(at db: URL, key: String) -> String? {
        guard FileManager.default.isReadableFile(atPath: db.path) else { return nil }
        // A percent-encoded file: URI, because the path has spaces in it
        // ("Application Support") and the query string is what carries the promise.
        guard var parts = URLComponents(url: db, resolvingAgainstBaseURL: false) else { return nil }
        parts.queryItems = [URLQueryItem(name: "immutable", value: "1")]
        guard let uri = parts.url?.absoluteString else { return nil }
        var handle: OpaquePointer?
        guard sqlite3_open_v2(uri, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK
        else { sqlite3_close(handle); return nil }
        defer { sqlite3_close(handle) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT value FROM ItemTable WHERE key = ? LIMIT 1",
                                 -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, key, -1, transient)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        // Stored as TEXT by one editor and as a BLOB by another; both are UTF-8.
        let count = Int(sqlite3_column_bytes(stmt, 0))
        guard count > 0, count < 4 << 20, let bytes = sqlite3_column_blob(stmt, 0) else { return nil }
        return String(decoding: Data(bytes: bytes, count: count), as: UTF8.self)
    }

    /// `~/Library/Application Support/<app>/User/globalStorage/state.vscdb`.
    static func url(app: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Library/Application Support")
            .appendingPathComponent(app)
            .appendingPathComponent("User/globalStorage/state.vscdb")
    }
}

/// Just enough of the protobuf wire format to walk a message whose schema is not
/// compiled in: field numbers, varints, and length-delimited bytes. Anything it
/// does not understand ends the walk with nil — a half-read message is not a
/// message.
enum ProtoWire {
    enum Value: Equatable {
        case varint(UInt64)
        case bytes(Data)
        case fixed64(UInt64)
        case fixed32(UInt32)
    }

    static func fields(_ data: Data) -> [(field: Int, value: Value)]? {
        let b = [UInt8](data)
        var i = 0
        var out: [(Int, Value)] = []
        func varint() -> UInt64? {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while i < b.count, shift < 64 {
                let byte = b[i]; i += 1
                result |= UInt64(byte & 0x7f) << shift
                if byte & 0x80 == 0 { return result }
                shift += 7
            }
            return nil
        }
        while i < b.count {
            guard let key = varint() else { return nil }
            let field = Int(key >> 3)
            guard field > 0 else { return nil }
            switch key & 7 {
            case 0:
                guard let v = varint() else { return nil }
                out.append((field, .varint(v)))
            case 1:
                guard i + 8 <= b.count else { return nil }
                var v: UInt64 = 0
                for k in 0..<8 { v |= UInt64(b[i + k]) << (8 * UInt64(k)) }
                i += 8
                out.append((field, .fixed64(v)))
            case 2:
                guard let len = varint(), len <= UInt64(b.count - i) else { return nil }
                let end = i + Int(len)
                out.append((field, .bytes(Data(b[i..<end]))))
                i = end
            case 5:
                guard i + 4 <= b.count else { return nil }
                var v: UInt32 = 0
                for k in 0..<4 { v |= UInt32(b[i + k]) << (8 * UInt32(k)) }
                i += 4
                out.append((field, .fixed32(v)))
            default:
                return nil
            }
        }
        return out
    }

    /// Every length-delimited value under `field`.
    static func bytes(_ fields: [(field: Int, value: Value)], _ field: Int) -> [Data] {
        fields.compactMap { f in
            if f.field == field, case .bytes(let d) = f.value { return d }
            return nil
        }
    }

    static func string(_ fields: [(field: Int, value: Value)], _ field: Int) -> String? {
        bytes(fields, field).first.flatMap { String(data: $0, encoding: .utf8) }
    }

    static func varint(_ fields: [(field: Int, value: Value)], _ field: Int) -> UInt64? {
        for f in fields where f.field == field { if case .varint(let v) = f.value { return v } }
        return nil
    }
}
