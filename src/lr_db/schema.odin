package lr_db

import "core:fmt"
import "../lr_sqlite3"

table_exists :: proc(
	db: ^lr_sqlite3.DB,
	table_name: string,
) -> (
	bool,
	lr_sqlite3.Error,
) {
	stmt, err := lr_sqlite3.prepare(
		db,
		"SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ? LIMIT 1;",
	)
	if !lr_sqlite3.ok(err) {
		return false, err
	}
	defer lr_sqlite3.finalize(&stmt)

	if berr := lr_sqlite3.bind_text(&stmt, 1, table_name); !lr_sqlite3.ok(berr) {
		return false, berr
	}
	res, serr := lr_sqlite3.step(&stmt)
	if res == .Error {
		return false, serr
	}
	return res == .Row, {}
}

is_safe_sql_ident :: proc(name: string) -> bool {
	if len(name) == 0 {
		return false
	}
	for i := 0; i < len(name); i += 1 {
		c := name[i]
		ok := (c >= 'a' && c <= 'z') ||
			(c >= 'A' && c <= 'Z') ||
			(c >= '0' && c <= '9') ||
			c == '_'
		if !ok {
			return false
		}
	}
	return true
}

column_exists :: proc(
	db: ^lr_sqlite3.DB,
	table_name: string,
	column_name: string,
) -> (
	bool,
	lr_sqlite3.Error,
) {
	if !is_safe_sql_ident(table_name) {
		return false, lr_sqlite3.make_error(
			lr_sqlite3.SQLITE_ERROR,
			"Invalid table identifier",
		)
	}
	sql := fmt.tprintf(`PRAGMA table_info("%s");`, table_name)
	stmt, err := lr_sqlite3.prepare(db, sql)
	if !lr_sqlite3.ok(err) {
		return false, err
	}
	defer lr_sqlite3.finalize(&stmt)

	for {
		res, serr := lr_sqlite3.step(&stmt)
		if res == .Error {
			return false, serr
		}
		if res == .Done {
			break
		}
		if lr_sqlite3.column_text_view(&stmt, 1) == column_name {
			return true, {}
		}
	}
	return false, {}
}

has_user_tables :: proc(db: ^lr_sqlite3.DB) -> (bool, lr_sqlite3.Error) {
	cnt, found, err := lr_sqlite3.query_i64_opt(
		db,
		"SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%';",
	)
	if !lr_sqlite3.ok(err) {
		return false, err
	}
	return found && cnt > 0, {}
}

read_db_schema_version :: proc(db: ^lr_sqlite3.DB) -> (int, lr_sqlite3.Error) {
	exists, err := table_exists(db, "version")
	if !lr_sqlite3.ok(err) {
		return 0, err
	}
	if !exists {
		return 0, {}
	}
	val, found, qerr := lr_sqlite3.query_i64_opt(
		db,
		"SELECT schema_version FROM version ORDER BY id DESC LIMIT 1;",
	)
	if !lr_sqlite3.ok(qerr) {
		return 0, qerr
	}
	if !found {
		return 0, {}
	}
	return int(val), {}
}
