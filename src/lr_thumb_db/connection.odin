package lr_thumb_db

import "core:fmt"
import "core:os"
import "core:time"
import "../lr_db"
import "../lr_model"
import "../lr_sqlite3"

Open_Thumbs_Result :: struct {
	db:                lr_sqlite3.DB,
	db_schema_version: int,
	is_read_only:      bool,
}

open_thumbs_database_checked :: proc(
	db_path: string,
	busy_timeout_ms: u32 = lr_db.DEFAULT_BUSY_TIMEOUT_MS,
) -> (
	res: Open_Thumbs_Result,
	err: lr_sqlite3.Error,
) {
	if derr := lr_model.ensure_db_directory(db_path); derr != nil {
		return {}, lr_sqlite3.make_error(
			lr_sqlite3.SQLITE_ERROR,
			fmt.tprintf("Failed to create thumbs DB directory: %v", derr),
		)
	}
	db, oerr := lr_db.open_raw_connection(db_path, busy_timeout_ms)
	if !lr_sqlite3.ok(oerr) {
		return {}, oerr
	}

	has_tables, terr := lr_db.has_user_tables(&db)
	if !lr_sqlite3.ok(terr) {
		lr_sqlite3.close(&db)
		return {}, terr
	}

	if !has_tables {
		if perr := lr_db.apply_write_pragmas(&db); !lr_sqlite3.ok(perr) {
			lr_sqlite3.close(&db)
			return {}, perr
		}
		if cerr := create_thumb_tables_v1(&db); !lr_sqlite3.ok(cerr) {
			lr_sqlite3.close(&db)
			return {}, cerr
		}
		now := time.to_unix_seconds(time.now())
		if verr := insert_thumb_version_row(
			&db,
			THUMB_SCHEMA_VERSION,
			now,
			now,
		); !lr_sqlite3.ok(verr) {
			lr_sqlite3.close(&db)
			return {}, verr
		}
		return Open_Thumbs_Result{
			db                = db,
			db_schema_version = THUMB_SCHEMA_VERSION,
			is_read_only      = false,
		}, {}
	}

	ver, verr := lr_db.read_db_schema_version(&db)
	if !lr_sqlite3.ok(verr) {
		lr_sqlite3.close(&db)
		return {}, verr
	}
	if ver != THUMB_SCHEMA_VERSION {
		if qerr := lr_sqlite3.exec(&db, "PRAGMA query_only = ON;");
		   !lr_sqlite3.ok(qerr) {
			lr_sqlite3.close(&db)
			return {}, qerr
		}
		return Open_Thumbs_Result{
			db                = db,
			db_schema_version = ver,
			is_read_only      = true,
		}, {}
	}

	if perr := lr_db.apply_write_pragmas(&db); !lr_sqlite3.ok(perr) {
		lr_sqlite3.close(&db)
		return {}, perr
	}
	return Open_Thumbs_Result{
		db                = db,
		db_schema_version = ver,
		is_read_only      = false,
	}, {}
}

open_thumbs_database_read_only :: proc(
	db_path: string,
	busy_timeout_ms: u32 = lr_db.DEFAULT_BUSY_TIMEOUT_MS,
) -> (
	res: Open_Thumbs_Result,
	err: lr_sqlite3.Error,
) {
	if db_path != ":memory:" && !os.exists(db_path) {
		return {}, lr_sqlite3.make_error(
			lr_sqlite3.SQLITE_ERROR,
			fmt.tprintf("Thumbnails database '%s' does not exist.", db_path),
		)
	}
	db, oerr := lr_db.open_read_only_database(db_path, busy_timeout_ms)
	if !lr_sqlite3.ok(oerr) {
		return {}, oerr
	}
	has_thumbs, terr := lr_db.table_exists(&db, "thumbnails")
	if !lr_sqlite3.ok(terr) {
		lr_sqlite3.close(&db)
		return {}, terr
	}
	if !has_thumbs {
		lr_sqlite3.close(&db)
		return {}, lr_sqlite3.make_error(
			lr_sqlite3.SQLITE_ERROR,
			fmt.tprintf(
				"Database '%s' does not contain a 'thumbnails' table.",
				db_path,
			),
		)
	}
	ver, verr := lr_db.read_db_schema_version(&db)
	if !lr_sqlite3.ok(verr) {
		lr_sqlite3.close(&db)
		return {}, verr
	}
	return Open_Thumbs_Result{
		db                = db,
		db_schema_version = ver,
		is_read_only      = true,
	}, {}
}
