package lr_thumb_db

import "core:fmt"
import "core:time"
import "../lr_db"
import "../lr_model"
import "../lr_sqlite3"

create_thumb_tables_v1 :: proc(db: ^lr_sqlite3.DB) -> lr_sqlite3.Error {
	sql :: `
CREATE TABLE IF NOT EXISTS version (
	id                INTEGER PRIMARY KEY AUTOINCREMENT,
	schema_version    INTEGER NOT NULL,
	app_version       TEXT NOT NULL,
	creation_date     INTEGER NOT NULL,
	modification_date INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS thumbnails (
	sha256       TEXT NOT NULL,
	max_size     INTEGER NOT NULL,
	format       TEXT NOT NULL,
	width        INTEGER NOT NULL,
	height       INTEGER NOT NULL,
	byte_size    INTEGER NOT NULL,
	quality      INTEGER NOT NULL,
	storage_kind TEXT NOT NULL CHECK (storage_kind IN ('db', 'dir')),
	rel_path     TEXT,
	data         BLOB,
	created_at   INTEGER NOT NULL,
	PRIMARY KEY (sha256, max_size, format),
	CHECK (
		(storage_kind = 'db'  AND data IS NOT NULL AND rel_path IS NULL) OR
		(storage_kind = 'dir' AND rel_path IS NOT NULL AND data IS NULL)
	)
);

CREATE INDEX IF NOT EXISTS idx_thumbnails_sha256
	ON thumbnails(sha256);
CREATE INDEX IF NOT EXISTS idx_thumbnails_storage_kind
	ON thumbnails(storage_kind);
`
	return lr_sqlite3.exec(db, sql)
}

insert_thumb_version_row :: proc(
	db: ^lr_sqlite3.DB,
	target_version: int,
	creation_date: i64,
	modification_date: i64,
) -> lr_sqlite3.Error {
	return lr_db.insert_version_row(
		db,
		target_version,
		creation_date,
		modification_date,
	)
}

migrate_thumbs_database :: proc(
	db: ^lr_sqlite3.DB,
	from_version: int,
) -> lr_sqlite3.Error {
	if from_version < 0 || from_version >= THUMB_SCHEMA_VERSION {
		return lr_sqlite3.make_error(
			lr_sqlite3.SQLITE_ERROR,
			fmt.tprintf(
				"Cannot migrate thumbnails DB from version %d to %d.",
				from_version,
				THUMB_SCHEMA_VERSION,
			),
		)
	}

	was_qo, qerr := lr_sqlite3.disable_query_only(db)
	if !lr_sqlite3.ok(qerr) {
		return qerr
	}

	started, berr := lr_sqlite3.begin_immediate(db)
	if !lr_sqlite3.ok(berr) {
		lr_sqlite3.restore_query_only(db, was_qo)
		return berr
	}

	now := time.to_unix_seconds(time.now())
	creation_date := now
	if has_ver, err := lr_db.table_exists(db, "version");
	   lr_sqlite3.ok(err) && has_ver {
		if v, found, qerr2 := lr_sqlite3.query_i64_opt(
			db,
			"SELECT creation_date FROM version ORDER BY id ASC LIMIT 1;",
		); lr_sqlite3.ok(qerr2) && found {
			creation_date = v
		}
	}

	for v := from_version; v < THUMB_SCHEMA_VERSION; v += 1 {
		step_err: lr_sqlite3.Error
		switch v {
		case 0:
			step_err = create_thumb_tables_v1(db)
		}
		if lr_sqlite3.ok(step_err) {
			step_err = insert_thumb_version_row(db, v + 1, creation_date, now)
		}
		if !lr_sqlite3.ok(step_err) {
			if started {
				lr_sqlite3.rollback(db)
			}
			lr_sqlite3.restore_query_only(db, was_qo)
			return step_err
		}
	}

	if started {
		if cm_err := lr_sqlite3.commit(db); !lr_sqlite3.ok(cm_err) {
			lr_sqlite3.rollback(db)
			lr_sqlite3.restore_query_only(db, was_qo)
			return cm_err
		}
	}

	_ = lr_model.APP_VERSION
	return lr_db.apply_write_pragmas(db)
}
