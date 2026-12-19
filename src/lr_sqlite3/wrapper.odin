package lr_sqlite3

import "core:c"
import "core:slice"
import "core:strings"

DB :: struct {
	handle: ^Sqlite3,
}

Stmt :: struct {
	handle: ^Sqlite3_Stmt,
	db:     ^DB,
}

Error :: struct {
	code: i32,
	len:  int,
	buf:  [512]u8,
}

Step_Result :: enum {
	Row,
	Done,
	Error,
}

ok :: proc(err: Error) -> bool {
	return err.code == SQLITE_OK
}

error_message :: proc(err: ^Error) -> string {
	return string(err.buf[:err.len])
}

make_error :: proc(code: i32, msg: string) -> Error {
	e := Error{code = code}
	n := min(len(msg), len(e.buf))
	copy(e.buf[:n], msg[:n])
	e.len = n
	return e
}

db_error :: proc(db: ^DB, code: c.int) -> Error {
	if db == nil || db.handle == nil {
		return make_error(i32(code), "SQLite error (no connection)")
	}
	cmsg := sqlite3_errmsg(db.handle)
	if cmsg == nil {
		return make_error(i32(code), "SQLite error")
	}
	return make_error(i32(code), string(cmsg))
}

open :: proc(
	path: string,
	flags: c.int = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,
) -> (
	db: DB,
	err: Error,
) {
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	rc := sqlite3_open_v2(cpath, &db.handle, flags, nil)
	if rc != SQLITE_OK {
		err = db_error(&db, rc)
		if db.handle != nil {
			sqlite3_close_v2(db.handle)
			db.handle = nil
		}
		return db, err
	}
	return db, {}
}

close :: proc(db: ^DB) {
	if db != nil && db.handle != nil {
		sqlite3_close_v2(db.handle)
		db.handle = nil
	}
}

exec :: proc(db: ^DB, sql: string) -> Error {
	csql := strings.clone_to_cstring(sql, context.temp_allocator)
	errmsg: cstring
	rc := sqlite3_exec(db.handle, csql, nil, nil, &errmsg)
	if rc != SQLITE_OK {
		e: Error
		if errmsg != nil {
			e = make_error(i32(rc), string(errmsg))
			sqlite3_free(rawptr(errmsg))
		} else {
			e = db_error(db, rc)
		}
		return e
	}
	return {}
}

prepare :: proc(db: ^DB, sql: string) -> (stmt: Stmt, err: Error) {
	stmt.db = db
	rc := sqlite3_prepare_v2(
		db.handle,
		raw_data(sql),
		c.int(len(sql)),
		&stmt.handle,
		nil,
	)
	if rc != SQLITE_OK {
		return {}, db_error(db, rc)
	}
	return stmt, {}
}

finalize :: proc(stmt: ^Stmt) {
	if stmt != nil && stmt.handle != nil {
		sqlite3_finalize(stmt.handle)
		stmt.handle = nil
	}
}

reset :: proc(stmt: ^Stmt) -> Error {
	rc := sqlite3_reset(stmt.handle)
	if rc != SQLITE_OK {
		return db_error(stmt.db, rc)
	}
	return {}
}

clear_bindings :: proc(stmt: ^Stmt) -> Error {
	rc := sqlite3_clear_bindings(stmt.handle)
	if rc != SQLITE_OK {
		return db_error(stmt.db, rc)
	}
	return {}
}

step :: proc(stmt: ^Stmt) -> (Step_Result, Error) {
	rc := sqlite3_step(stmt.handle)
	switch rc {
	case SQLITE_ROW:
		return .Row, {}
	case SQLITE_DONE:
		return .Done, {}
	case:
		return .Error, db_error(stmt.db, rc)
	}
}

bind_null :: proc(stmt: ^Stmt, idx: int) -> Error {
	rc := sqlite3_bind_null(stmt.handle, c.int(idx))
	if rc != SQLITE_OK {
		return db_error(stmt.db, rc)
	}
	return {}
}

bind_int :: proc(stmt: ^Stmt, idx: int, val: int) -> Error {
	rc := sqlite3_bind_int(stmt.handle, c.int(idx), c.int(val))
	if rc != SQLITE_OK {
		return db_error(stmt.db, rc)
	}
	return {}
}

bind_i64 :: proc(stmt: ^Stmt, idx: int, val: i64) -> Error {
	rc := sqlite3_bind_int64(stmt.handle, c.int(idx), val)
	if rc != SQLITE_OK {
		return db_error(stmt.db, rc)
	}
	return {}
}

bind_f64 :: proc(stmt: ^Stmt, idx: int, val: f64) -> Error {
	rc := sqlite3_bind_double(stmt.handle, c.int(idx), val)
	if rc != SQLITE_OK {
		return db_error(stmt.db, rc)
	}
	return {}
}

@(private)
empty_buf: [1]u8

bind_text :: proc(stmt: ^Stmt, idx: int, val: string) -> Error {
	ptr: rawptr = raw_data(val) if len(val) > 0 else rawptr(&empty_buf[0])
	rc := sqlite3_bind_text(
		stmt.handle,
		c.int(idx),
		ptr,
		c.int(len(val)),
		SQLITE_TRANSIENT,
	)
	if rc != SQLITE_OK {
		return db_error(stmt.db, rc)
	}
	return {}
}

bind_blob :: proc(stmt: ^Stmt, idx: int, val: []u8) -> Error {
	ptr: rawptr = raw_data(val) if len(val) > 0 else rawptr(&empty_buf[0])
	rc := sqlite3_bind_blob(
		stmt.handle,
		c.int(idx),
		ptr,
		c.int(len(val)),
		SQLITE_TRANSIENT,
	)
	if rc != SQLITE_OK {
		return db_error(stmt.db, rc)
	}
	return {}
}

column_is_null :: proc(stmt: ^Stmt, col: int) -> bool {
	return sqlite3_column_type(stmt.handle, c.int(col)) == SQLITE_NULL
}

column_int :: proc(stmt: ^Stmt, col: int) -> int {
	return int(sqlite3_column_int(stmt.handle, c.int(col)))
}

column_i64 :: proc(stmt: ^Stmt, col: int) -> i64 {
	return sqlite3_column_int64(stmt.handle, c.int(col))
}

column_f64 :: proc(stmt: ^Stmt, col: int) -> f64 {
	return sqlite3_column_double(stmt.handle, c.int(col))
}

column_text_view :: proc(stmt: ^Stmt, col: int) -> string {
	n := int(sqlite3_column_bytes(stmt.handle, c.int(col)))
	if n <= 0 {
		return ""
	}
	ptr := sqlite3_column_text(stmt.handle, c.int(col))
	if ptr == nil {
		return ""
	}
	return string(ptr[:n])
}

column_text :: proc(
	stmt: ^Stmt,
	col: int,
	allocator := context.allocator,
) -> string {
	view := column_text_view(stmt, col)
	if len(view) == 0 {
		return ""
	}
	return strings.clone(view, allocator)
}

column_blob :: proc(
	stmt: ^Stmt,
	col: int,
	allocator := context.allocator,
) -> []u8 {
	n := int(sqlite3_column_bytes(stmt.handle, c.int(col)))
	if n <= 0 {
		return nil
	}
	ptr := sqlite3_column_blob(stmt.handle, c.int(col))
	if ptr == nil {
		return nil
	}
	src := ([^]u8)(ptr)[:n]
	return slice.clone(src, allocator)
}

changes :: proc(db: ^DB) -> int {
	return int(sqlite3_changes(db.handle))
}

last_insert_rowid :: proc(db: ^DB) -> i64 {
	return sqlite3_last_insert_rowid(db.handle)
}

in_transaction :: proc(db: ^DB) -> bool {
	return sqlite3_get_autocommit(db.handle) == 0
}

begin_immediate :: proc(db: ^DB) -> (started: bool, err: Error) {
	if in_transaction(db) {
		return false, {}
	}
	err = exec(db, "BEGIN IMMEDIATE;")
	if !ok(err) {
		return false, err
	}
	return true, {}
}

commit :: proc(db: ^DB) -> Error {
	return exec(db, "COMMIT;")
}

rollback :: proc(db: ^DB) {
	if in_transaction(db) {
		_ = exec(db, "ROLLBACK;")
	}
}

query_i64_opt :: proc(db: ^DB, sql: string) -> (val: i64, found: bool, err: Error) {
	stmt: Stmt
	stmt, err = prepare(db, sql)
	if !ok(err) {
		return 0, false, err
	}
	defer finalize(&stmt)

	res: Step_Result
	res, err = step(&stmt)
	if res == .Row {
		if column_is_null(&stmt, 0) {
			return 0, false, {}
		}
		return column_i64(&stmt, 0), true, {}
	}
	if res == .Done {
		return 0, false, {}
	}
	return 0, false, err
}

is_query_only :: proc(db: ^DB) -> (bool, Error) {
	val, found, err := query_i64_opt(db, "PRAGMA query_only;")
	if !ok(err) {
		return false, err
	}
	return found && val != 0, {}
}

disable_query_only :: proc(db: ^DB) -> (was_query_only: bool, err: Error) {
	was_query_only, err = is_query_only(db)
	if !ok(err) || !was_query_only {
		return was_query_only, err
	}
	err = exec(db, "PRAGMA query_only = OFF;")
	return was_query_only, err
}

restore_query_only :: proc(db: ^DB, was_query_only: bool) {
	if was_query_only {
		_ = exec(db, "PRAGMA query_only = ON;")
	}
}
