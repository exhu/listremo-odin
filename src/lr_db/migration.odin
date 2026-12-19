package lr_db

import "core:fmt"
import "core:time"
import "../lr_model"
import "../lr_sqlite3"

create_core_tables_v1 :: proc(db: ^lr_sqlite3.DB) -> lr_sqlite3.Error {
	sql :: `
CREATE TABLE IF NOT EXISTS version (
	id                INTEGER PRIMARY KEY AUTOINCREMENT,
	schema_version    INTEGER NOT NULL,
	app_version       TEXT NOT NULL,
	creation_date     INTEGER NOT NULL,
	modification_date INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS roots (
	id         INTEGER PRIMARY KEY AUTOINCREMENT,
	name       TEXT NOT NULL UNIQUE,
	path       TEXT NOT NULL,
	created_at INTEGER NOT NULL,
	last_sync  INTEGER
);

CREATE TABLE IF NOT EXISTS entries (
	id          INTEGER PRIMARY KEY AUTOINCREMENT,
	root_id     INTEGER NOT NULL REFERENCES roots(id) ON DELETE CASCADE,
	rel_path    TEXT NOT NULL,
	parent_path TEXT,
	name        TEXT NOT NULL,
	is_dir      INTEGER NOT NULL,
	size        INTEGER NOT NULL,
	mtime       INTEGER NOT NULL,
	sha256      TEXT NOT NULL,
	UNIQUE(root_id, rel_path)
);

CREATE INDEX IF NOT EXISTS idx_entries_root_id
	ON entries(root_id);
CREATE INDEX IF NOT EXISTS idx_entries_sha256
	ON entries(sha256);
CREATE INDEX IF NOT EXISTS idx_entries_root_sha256
	ON entries(root_id, sha256);
CREATE INDEX IF NOT EXISTS idx_entries_is_dir_sha256
	ON entries(is_dir, sha256);
`
	return lr_sqlite3.exec(db, sql)
}

create_sync_locks_table :: proc(db: ^lr_sqlite3.DB) -> lr_sqlite3.Error {
	sql :: `
CREATE TABLE IF NOT EXISTS sync_locks (
	root_id    INTEGER PRIMARY KEY REFERENCES roots(id) ON DELETE CASCADE,
	pid        INTEGER NOT NULL,
	started_at INTEGER NOT NULL,
	hostname   TEXT NOT NULL
);
`
	return lr_sqlite3.exec(db, sql)
}

create_root_ignores_table :: proc(db: ^lr_sqlite3.DB) -> lr_sqlite3.Error {
	sql :: `
CREATE TABLE IF NOT EXISTS root_ignores (
	id      INTEGER PRIMARY KEY AUTOINCREMENT,
	root_id INTEGER NOT NULL REFERENCES roots(id) ON DELETE CASCADE,
	pattern TEXT NOT NULL,
	UNIQUE(root_id, pattern)
);

CREATE INDEX IF NOT EXISTS idx_root_ignores_root_id
	ON root_ignores(root_id);
`
	return lr_sqlite3.exec(db, sql)
}

create_all_tables_v4 :: proc(db: ^lr_sqlite3.DB) -> lr_sqlite3.Error {
	sql :: `
CREATE TABLE IF NOT EXISTS version (
	id                INTEGER PRIMARY KEY AUTOINCREMENT,
	schema_version    INTEGER NOT NULL,
	app_version       TEXT NOT NULL,
	creation_date     INTEGER NOT NULL,
	modification_date INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS roots (
	id         INTEGER PRIMARY KEY AUTOINCREMENT,
	name       TEXT NOT NULL UNIQUE,
	path       TEXT NOT NULL,
	created_at INTEGER NOT NULL,
	last_sync  INTEGER,
	free_space INTEGER
);

CREATE TABLE IF NOT EXISTS entries (
	id          INTEGER PRIMARY KEY AUTOINCREMENT,
	root_id     INTEGER NOT NULL REFERENCES roots(id) ON DELETE CASCADE,
	rel_path    TEXT NOT NULL,
	parent_path TEXT,
	name        TEXT NOT NULL,
	is_dir      INTEGER NOT NULL,
	size        INTEGER NOT NULL,
	mtime       INTEGER NOT NULL,
	sha256      TEXT NOT NULL,
	UNIQUE(root_id, rel_path)
);

CREATE INDEX IF NOT EXISTS idx_entries_root_id
	ON entries(root_id);
CREATE INDEX IF NOT EXISTS idx_entries_sha256
	ON entries(sha256);
CREATE INDEX IF NOT EXISTS idx_entries_root_sha256
	ON entries(root_id, sha256);
CREATE INDEX IF NOT EXISTS idx_entries_is_dir_sha256
	ON entries(is_dir, sha256);

CREATE TABLE IF NOT EXISTS sync_locks (
	root_id    INTEGER PRIMARY KEY REFERENCES roots(id) ON DELETE CASCADE,
	pid        INTEGER NOT NULL,
	started_at INTEGER NOT NULL,
	hostname   TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS root_ignores (
	id      INTEGER PRIMARY KEY AUTOINCREMENT,
	root_id INTEGER NOT NULL REFERENCES roots(id) ON DELETE CASCADE,
	pattern TEXT NOT NULL,
	UNIQUE(root_id, pattern)
);

CREATE INDEX IF NOT EXISTS idx_root_ignores_root_id
	ON root_ignores(root_id);
`
	return lr_sqlite3.exec(db, sql)
}

insert_version_row :: proc(
	db: ^lr_sqlite3.DB,
	target_version: int,
	creation_date: i64,
	modification_date: i64,
) -> lr_sqlite3.Error {
	stmt, err := lr_sqlite3.prepare(
		db,
		"INSERT INTO version (schema_version, app_version, creation_date, modification_date) VALUES (?, ?, ?, ?);",
	)
	if !lr_sqlite3.ok(err) {
		return err
	}
	defer lr_sqlite3.finalize(&stmt)

	if e := lr_sqlite3.bind_int(&stmt, 1, target_version); !lr_sqlite3.ok(e) {
		return e
	}
	if e := lr_sqlite3.bind_text(&stmt, 2, lr_model.APP_VERSION);
	   !lr_sqlite3.ok(e) {
		return e
	}
	if e := lr_sqlite3.bind_i64(&stmt, 3, creation_date); !lr_sqlite3.ok(e) {
		return e
	}
	if e := lr_sqlite3.bind_i64(&stmt, 4, modification_date); !lr_sqlite3.ok(e) {
		return e
	}
	_, serr := lr_sqlite3.step(&stmt)
	return serr
}

@(private)
resolve_creation_date :: proc(
	db: ^lr_sqlite3.DB,
	fallback: i64,
) -> (
	i64,
	lr_sqlite3.Error,
) {
	if has_ver, err := table_exists(db, "version");
	   lr_sqlite3.ok(err) && has_ver {
		v, found, qerr := lr_sqlite3.query_i64_opt(
			db,
			"SELECT creation_date FROM version ORDER BY id ASC LIMIT 1;",
		)
		if !lr_sqlite3.ok(qerr) {
			return fallback, qerr
		}
		if found {
			return v, {}
		}
	}
	if has_roots, err := table_exists(db, "roots");
	   lr_sqlite3.ok(err) && has_roots {
		v, found, qerr := lr_sqlite3.query_i64_opt(
			db,
			"SELECT MIN(created_at) FROM roots;",
		)
		if !lr_sqlite3.ok(qerr) {
			return fallback, qerr
		}
		if found {
			return v, {}
		}
	}
	return fallback, {}
}

migrate_database :: proc(
	db: ^lr_sqlite3.DB,
	from_version: int,
) -> lr_sqlite3.Error {
	if from_version < 0 || from_version >= SCHEMA_VERSION {
		return lr_sqlite3.make_error(
			lr_sqlite3.SQLITE_ERROR,
			fmt.tprintf(
				"Cannot migrate from schema version %d to %d.",
				from_version,
				SCHEMA_VERSION,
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
	creation_date, cerr := resolve_creation_date(db, now)
	if !lr_sqlite3.ok(cerr) {
		if started {
			lr_sqlite3.rollback(db)
		}
		lr_sqlite3.restore_query_only(db, was_qo)
		return cerr
	}

	for v := from_version; v < SCHEMA_VERSION; v += 1 {
		step_err: lr_sqlite3.Error
		switch v {
		case 0:
			step_err = create_core_tables_v1(db)
		case 1:
			step_err = create_sync_locks_table(db)
		case 2:
			has_col, hc_err := column_exists(db, "roots", "free_space")
			if !lr_sqlite3.ok(hc_err) {
				step_err = hc_err
			} else if !has_col {
				step_err = lr_sqlite3.exec(
					db,
					"ALTER TABLE roots ADD COLUMN free_space INTEGER;",
				)
			}
		case 3:
			step_err = create_root_ignores_table(db)
		}
		if lr_sqlite3.ok(step_err) {
			step_err = insert_version_row(db, v + 1, creation_date, now)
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

	return apply_write_pragmas(db)
}
