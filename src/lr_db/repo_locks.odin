package lr_db

import "../lr_sqlite3"

Sync_Lock_Info :: struct {
	root_id:    i64,
	pid:        i32,
	hostname:   string,
	started_at: i64,
}

Lock_Request :: struct {
	root_id:    i64,
	pid:        i32,
	hostname:   string,
	started_at: i64,
}

destroy_sync_lock_info :: proc(
	info: ^Sync_Lock_Info,
	allocator := context.allocator,
) {
	delete(info.hostname, allocator)
	info.hostname = ""
}

get_sync_lock :: proc(
	db: ^lr_sqlite3.DB,
	root_id: i64,
	allocator := context.allocator,
) -> (
	info: Sync_Lock_Info,
	found: bool,
	err: lr_sqlite3.Error,
) {
	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(
		db,
		"SELECT root_id, pid, hostname, started_at FROM sync_locks WHERE root_id = ? LIMIT 1;",
	)
	if !lr_sqlite3.ok(err) {
		return {}, false, err
	}
	defer lr_sqlite3.finalize(&stmt)

	if err = lr_sqlite3.bind_i64(&stmt, 1, root_id); !lr_sqlite3.ok(err) {
		return {}, false, err
	}
	res: lr_sqlite3.Step_Result
	res, err = lr_sqlite3.step(&stmt)
	if res == .Row {
		return Sync_Lock_Info{
			root_id    = lr_sqlite3.column_i64(&stmt, 0),
			pid        = i32(lr_sqlite3.column_int(&stmt, 1)),
			hostname   = lr_sqlite3.column_text(&stmt, 2, allocator),
			started_at = lr_sqlite3.column_i64(&stmt, 3),
		}, true, {}
	}
	return {}, false, err
}

acquire_sync_lock :: proc(
	db: ^lr_sqlite3.DB,
	req: Lock_Request,
	allocator := context.allocator,
) -> (
	acquired: bool,
	existing: Sync_Lock_Info,
	err: lr_sqlite3.Error,
) {
	started: bool
	started, err = lr_sqlite3.begin_immediate(db)
	if !lr_sqlite3.ok(err) {
		return false, {}, err
	}

	found: bool
	existing, found, err = get_sync_lock(db, req.root_id, allocator)
	if !lr_sqlite3.ok(err) {
		if started {
			lr_sqlite3.rollback(db)
		}
		return false, {}, err
	}
	if found {
		if started {
			lr_sqlite3.rollback(db)
		}
		return false, existing, {}
	}

	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(
		db,
		"INSERT INTO sync_locks (root_id, pid, hostname, started_at) VALUES (?, ?, ?, ?);",
	)
	if !lr_sqlite3.ok(err) {
		if started {
			lr_sqlite3.rollback(db)
		}
		return false, {}, err
	}
	defer lr_sqlite3.finalize(&stmt)

	if err = lr_sqlite3.bind_i64(&stmt, 1, req.root_id); !lr_sqlite3.ok(err) {
		if started {
			lr_sqlite3.rollback(db)
		}
		return false, {}, err
	}
	if err = lr_sqlite3.bind_int(&stmt, 2, int(req.pid)); !lr_sqlite3.ok(err) {
		if started {
			lr_sqlite3.rollback(db)
		}
		return false, {}, err
	}
	if err = lr_sqlite3.bind_text(&stmt, 3, req.hostname); !lr_sqlite3.ok(err) {
		if started {
			lr_sqlite3.rollback(db)
		}
		return false, {}, err
	}
	if err = lr_sqlite3.bind_i64(&stmt, 4, req.started_at); !lr_sqlite3.ok(err) {
		if started {
			lr_sqlite3.rollback(db)
		}
		return false, {}, err
	}

	_, err = lr_sqlite3.step(&stmt)
	if !lr_sqlite3.ok(err) {
		if started {
			lr_sqlite3.rollback(db)
		}
		return false, {}, err
	}

	if started {
		if cm_err := lr_sqlite3.commit(db); !lr_sqlite3.ok(cm_err) {
			lr_sqlite3.rollback(db)
			return false, {}, cm_err
		}
	}
	return true, {}, {}
}

release_sync_lock :: proc(
	db: ^lr_sqlite3.DB,
	root_id: i64,
	pid: i32,
	hostname: string,
) -> (
	released: bool,
	err: lr_sqlite3.Error,
) {
	started: bool
	started, err = lr_sqlite3.begin_immediate(db)
	if !lr_sqlite3.ok(err) {
		return false, err
	}

	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(
		db,
		"DELETE FROM sync_locks WHERE root_id = ? AND pid = ? AND hostname = ?;",
	)
	if !lr_sqlite3.ok(err) {
		if started {
			lr_sqlite3.rollback(db)
		}
		return false, err
	}
	defer lr_sqlite3.finalize(&stmt)

	_ = lr_sqlite3.bind_i64(&stmt, 1, root_id)
	_ = lr_sqlite3.bind_int(&stmt, 2, int(pid))
	_ = lr_sqlite3.bind_text(&stmt, 3, hostname)

	_, err = lr_sqlite3.step(&stmt)
	if !lr_sqlite3.ok(err) {
		if started {
			lr_sqlite3.rollback(db)
		}
		return false, err
	}
	changed := lr_sqlite3.changes(db) > 0
	if started {
		if cm_err := lr_sqlite3.commit(db); !lr_sqlite3.ok(cm_err) {
			lr_sqlite3.rollback(db)
			return false, cm_err
		}
	}
	return changed, {}
}

break_sync_lock :: proc(
	db: ^lr_sqlite3.DB,
	root_id: i64,
) -> (
	broken: bool,
	err: lr_sqlite3.Error,
) {
	started: bool
	started, err = lr_sqlite3.begin_immediate(db)
	if !lr_sqlite3.ok(err) {
		return false, err
	}

	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(
		db,
		"DELETE FROM sync_locks WHERE root_id = ?;",
	)
	if !lr_sqlite3.ok(err) {
		if started {
			lr_sqlite3.rollback(db)
		}
		return false, err
	}
	defer lr_sqlite3.finalize(&stmt)

	_ = lr_sqlite3.bind_i64(&stmt, 1, root_id)
	_, err = lr_sqlite3.step(&stmt)
	if !lr_sqlite3.ok(err) {
		if started {
			lr_sqlite3.rollback(db)
		}
		return false, err
	}
	changed := lr_sqlite3.changes(db) > 0
	if started {
		if cm_err := lr_sqlite3.commit(db); !lr_sqlite3.ok(cm_err) {
			lr_sqlite3.rollback(db)
			return false, cm_err
		}
	}
	return changed, {}
}
