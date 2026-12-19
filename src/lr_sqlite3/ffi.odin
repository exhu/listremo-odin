package lr_sqlite3

import "core:c"

foreign import lib "system:sqlite3"

Sqlite3 :: struct {}
Sqlite3_Stmt :: struct {}

SQLITE_OK :: 0
SQLITE_ERROR :: 1
SQLITE_BUSY :: 5
SQLITE_LOCKED :: 6
SQLITE_CONSTRAINT :: 19
SQLITE_ROW :: 100
SQLITE_DONE :: 101

SQLITE_OPEN_READONLY :: 0x00000001
SQLITE_OPEN_READWRITE :: 0x00000002
SQLITE_OPEN_CREATE :: 0x00000004
SQLITE_OPEN_FULLMUTEX :: 0x00010000

SQLITE_INTEGER :: 1
SQLITE_FLOAT :: 2
SQLITE_TEXT :: 3
SQLITE_BLOB :: 4
SQLITE_NULL :: 5

Destructor_Proc :: #type proc "c" (rawptr)

SQLITE_STATIC :: rawptr(uintptr(0))
SQLITE_TRANSIENT :: rawptr(max(uintptr))

Exec_Callback :: #type proc "c" (
	userdata: rawptr,
	col_count: c.int,
	values: [^]cstring,
	names: [^]cstring,
) -> c.int

@(default_calling_convention = "c")
foreign lib {
	sqlite3_open_v2 :: proc(
		filename: cstring,
		ppDb: ^^Sqlite3,
		flags: c.int,
		zVfs: cstring,
	) -> c.int ---

	sqlite3_close_v2 :: proc(db: ^Sqlite3) -> c.int ---

	sqlite3_exec :: proc(
		db: ^Sqlite3,
		sql: cstring,
		callback: Exec_Callback,
		userdata: rawptr,
		errmsg: ^cstring,
	) -> c.int ---

	sqlite3_prepare_v2 :: proc(
		db: ^Sqlite3,
		zSql: [^]u8,
		nByte: c.int,
		ppStmt: ^^Sqlite3_Stmt,
		pzTail: ^[^]u8,
	) -> c.int ---

	sqlite3_step :: proc(stmt: ^Sqlite3_Stmt) -> c.int ---
	sqlite3_reset :: proc(stmt: ^Sqlite3_Stmt) -> c.int ---
	sqlite3_finalize :: proc(stmt: ^Sqlite3_Stmt) -> c.int ---
	sqlite3_clear_bindings :: proc(stmt: ^Sqlite3_Stmt) -> c.int ---

	sqlite3_bind_null :: proc(stmt: ^Sqlite3_Stmt, idx: c.int) -> c.int ---
	sqlite3_bind_int :: proc(
		stmt: ^Sqlite3_Stmt,
		idx: c.int,
		val: c.int,
	) -> c.int ---
	sqlite3_bind_int64 :: proc(
		stmt: ^Sqlite3_Stmt,
		idx: c.int,
		val: i64,
	) -> c.int ---
	sqlite3_bind_double :: proc(
		stmt: ^Sqlite3_Stmt,
		idx: c.int,
		val: f64,
	) -> c.int ---
	sqlite3_bind_text :: proc(
		stmt: ^Sqlite3_Stmt,
		idx: c.int,
		val: rawptr,
		nBytes: c.int,
		destructor: rawptr,
	) -> c.int ---
	sqlite3_bind_blob :: proc(
		stmt: ^Sqlite3_Stmt,
		idx: c.int,
		val: rawptr,
		nBytes: c.int,
		destructor: rawptr,
	) -> c.int ---

	sqlite3_column_type :: proc(stmt: ^Sqlite3_Stmt, col: c.int) -> c.int ---
	sqlite3_column_int :: proc(stmt: ^Sqlite3_Stmt, col: c.int) -> c.int ---
	sqlite3_column_int64 :: proc(stmt: ^Sqlite3_Stmt, col: c.int) -> i64 ---
	sqlite3_column_double :: proc(stmt: ^Sqlite3_Stmt, col: c.int) -> f64 ---
	sqlite3_column_text :: proc(
		stmt: ^Sqlite3_Stmt,
		col: c.int,
	) -> [^]u8 ---
	sqlite3_column_blob :: proc(
		stmt: ^Sqlite3_Stmt,
		col: c.int,
	) -> rawptr ---
	sqlite3_column_bytes :: proc(stmt: ^Sqlite3_Stmt, col: c.int) -> c.int ---
	sqlite3_column_count :: proc(stmt: ^Sqlite3_Stmt) -> c.int ---

	sqlite3_changes :: proc(db: ^Sqlite3) -> c.int ---
	sqlite3_last_insert_rowid :: proc(db: ^Sqlite3) -> i64 ---
	sqlite3_get_autocommit :: proc(db: ^Sqlite3) -> c.int ---
	sqlite3_errmsg :: proc(db: ^Sqlite3) -> cstring ---
	sqlite3_free :: proc(ptr: rawptr) ---
}
