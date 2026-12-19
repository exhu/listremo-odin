package lr_db

import "core:fmt"
import "core:os"
import "core:strings"
import "../lr_model"
import "../lr_sqlite3"

propose_backup_path :: proc(
	db_path: string,
	allocator := context.allocator,
) -> string {
	prefix := db_path
	if strings.has_suffix(prefix, ".db") {
		prefix = prefix[:len(prefix) - 3]
	}
	for idx := 1; ; idx += 1 {
		candidate := fmt.tprintf("%s-backup-%d.db", prefix, idx)
		if !os.exists(candidate) {
			return strings.clone(candidate, allocator)
		}
	}
}

write_database_backup :: proc(
	db: ^lr_sqlite3.DB,
	backup_path: string,
) -> lr_sqlite3.Error {
	if derr := lr_model.ensure_db_directory(backup_path); derr != nil {
		return lr_sqlite3.make_error(
			lr_sqlite3.SQLITE_ERROR,
			fmt.tprintf("Failed to create backup directory: %v", derr),
		)
	}
	if os.exists(backup_path) {
		_ = os.remove(backup_path)
	}

	was_qo, qerr := lr_sqlite3.disable_query_only(db)
	if !lr_sqlite3.ok(qerr) {
		return qerr
	}
	defer lr_sqlite3.restore_query_only(db, was_qo)

	stmt, err := lr_sqlite3.prepare(db, "VACUUM INTO ?;")
	if !lr_sqlite3.ok(err) {
		return err
	}
	defer lr_sqlite3.finalize(&stmt)

	if berr := lr_sqlite3.bind_text(&stmt, 1, backup_path);
	   !lr_sqlite3.ok(berr) {
		return berr
	}
	_, serr := lr_sqlite3.step(&stmt)
	return serr
}
