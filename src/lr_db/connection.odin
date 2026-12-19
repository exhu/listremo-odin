package lr_db

import "core:fmt"
import "core:time"
import "../lr_model"
import "../lr_sqlite3"

DEFAULT_BUSY_TIMEOUT_MS :: u32(60_000)

Open_Checked_Result :: struct {
	db:                lr_sqlite3.DB,
	db_schema_version: int,
	is_read_only:      bool,
}

open_raw_connection :: proc(
	db_path: string,
	busy_timeout_ms: u32 = DEFAULT_BUSY_TIMEOUT_MS,
) -> (
	db: lr_sqlite3.DB,
	err: lr_sqlite3.Error,
) {
	db, err = lr_sqlite3.open(db_path)
	if !lr_sqlite3.ok(err) {
		return {}, err
	}
	if perr := lr_sqlite3.exec(&db, "PRAGMA foreign_keys = ON;");
	   !lr_sqlite3.ok(perr) {
		lr_sqlite3.close(&db)
		return {}, perr
	}
	bt := fmt.tprintf("PRAGMA busy_timeout = %d;", busy_timeout_ms)
	if perr := lr_sqlite3.exec(&db, bt); !lr_sqlite3.ok(perr) {
		lr_sqlite3.close(&db)
		return {}, perr
	}
	return db, {}
}

apply_write_pragmas :: proc(db: ^lr_sqlite3.DB) -> lr_sqlite3.Error {
	if err := lr_sqlite3.exec(db, "PRAGMA journal_mode = WAL;");
	   !lr_sqlite3.ok(err) {
		return err
	}
	return lr_sqlite3.exec(db, "PRAGMA synchronous = NORMAL;")
}

open_database_checked :: proc(
	db_path: string,
	busy_timeout_ms: u32 = DEFAULT_BUSY_TIMEOUT_MS,
) -> (
	res: Open_Checked_Result,
	err: lr_sqlite3.Error,
) {
	if derr := lr_model.ensure_db_directory(db_path); derr != nil {
		return {}, lr_sqlite3.make_error(
			lr_sqlite3.SQLITE_ERROR,
			fmt.tprintf("Failed to create DB directory: %v", derr),
		)
	}
	db, oerr := open_raw_connection(db_path, busy_timeout_ms)
	if !lr_sqlite3.ok(oerr) {
		return {}, oerr
	}

	has_tables, terr := has_user_tables(&db)
	if !lr_sqlite3.ok(terr) {
		lr_sqlite3.close(&db)
		return {}, terr
	}

	if !has_tables {
		if perr := apply_write_pragmas(&db); !lr_sqlite3.ok(perr) {
			lr_sqlite3.close(&db)
			return {}, perr
		}
		if cerr := create_all_tables_v4(&db); !lr_sqlite3.ok(cerr) {
			lr_sqlite3.close(&db)
			return {}, cerr
		}
		now := time.to_unix_seconds(time.now())
		if verr := insert_version_row(&db, SCHEMA_VERSION, now, now);
		   !lr_sqlite3.ok(verr) {
			lr_sqlite3.close(&db)
			return {}, verr
		}
		return Open_Checked_Result{
			db                = db,
			db_schema_version = SCHEMA_VERSION,
			is_read_only      = false,
		}, {}
	}

	ver, verr := read_db_schema_version(&db)
	if !lr_sqlite3.ok(verr) {
		lr_sqlite3.close(&db)
		return {}, verr
	}
	if ver != SCHEMA_VERSION {
		if qerr := lr_sqlite3.exec(&db, "PRAGMA query_only = ON;");
		   !lr_sqlite3.ok(qerr) {
			lr_sqlite3.close(&db)
			return {}, qerr
		}
		return Open_Checked_Result{
			db                = db,
			db_schema_version = ver,
			is_read_only      = true,
		}, {}
	}

	if perr := apply_write_pragmas(&db); !lr_sqlite3.ok(perr) {
		lr_sqlite3.close(&db)
		return {}, perr
	}
	return Open_Checked_Result{
		db                = db,
		db_schema_version = ver,
		is_read_only      = false,
	}, {}
}

open_worker_database :: proc(
	db_path: string,
	busy_timeout_ms: u32 = DEFAULT_BUSY_TIMEOUT_MS,
) -> (
	db: lr_sqlite3.DB,
	err: lr_sqlite3.Error,
) {
	db, err = open_raw_connection(db_path, busy_timeout_ms)
	if !lr_sqlite3.ok(err) {
		return {}, err
	}
	if perr := lr_sqlite3.exec(&db, "PRAGMA synchronous = NORMAL;");
	   !lr_sqlite3.ok(perr) {
		lr_sqlite3.close(&db)
		return {}, perr
	}
	return db, {}
}

open_read_only_database :: proc(
	db_path: string,
	busy_timeout_ms: u32 = DEFAULT_BUSY_TIMEOUT_MS,
) -> (
	db: lr_sqlite3.DB,
	err: lr_sqlite3.Error,
) {
	db, err = open_raw_connection(db_path, busy_timeout_ms)
	if !lr_sqlite3.ok(err) {
		return {}, err
	}
	if perr := lr_sqlite3.exec(&db, "PRAGMA query_only = ON;");
	   !lr_sqlite3.ok(perr) {
		lr_sqlite3.close(&db)
		return {}, perr
	}
	return db, {}
}
