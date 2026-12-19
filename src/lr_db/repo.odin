package lr_db

import "core:fmt"
import "core:strings"
import "core:time"
import "../lr_model"
import "../lr_sqlite3"

Sync_Save_Params :: struct {
	root_id:        i64,
	timestamp:      i64,
	free_space:     u64,
	has_free_space: bool,
}

Cached_File_Entry :: struct {
	size:   u64,
	mtime:  i64,
	sha256: string,
}

List_Entries_Filter :: struct {
	type_filter:  lr_model.Entry_Type,
	subpath:      string,
	has_subpath:  bool,
	use_glob:     bool,
	hash_pattern: string,
	has_hash:     bool,
	sort_by:      lr_model.Sort_Field,
}

Hash_Query_Filter :: struct {
	targets:     []lr_model.Target_Spec,
	type_filter: lr_model.Entry_Type,
	skip_empty:  bool,
	use_glob:    bool,
}

Entry_Batch_Callback :: #type proc(batch: []lr_model.Entry, userdata: rawptr) -> bool

// ---------------------------------------------------------------------------
// Root Repository
// ---------------------------------------------------------------------------

@(private)
has_free_space_col :: proc(db: ^lr_sqlite3.DB) -> bool {
	ok, err := column_exists(db, "roots", "free_space")
	return lr_sqlite3.ok(err) && ok
}

@(private)
read_root_row :: proc(
	stmt: ^lr_sqlite3.Stmt,
	with_free_space: bool,
	allocator := context.allocator,
) -> lr_model.Root {
	r := lr_model.Root{
		id         = lr_sqlite3.column_i64(stmt, 0),
		name       = lr_sqlite3.column_text(stmt, 1, allocator),
		path       = lr_sqlite3.column_text(stmt, 2, allocator),
		created_at = lr_sqlite3.column_i64(stmt, 3),
	}
	if !lr_sqlite3.column_is_null(stmt, 4) {
		r.last_sync = lr_sqlite3.column_i64(stmt, 4)
		r.has_last_sync = true
	}
	if with_free_space && !lr_sqlite3.column_is_null(stmt, 5) {
		r.free_space = u64(lr_sqlite3.column_i64(stmt, 5))
		r.has_free_space = true
	}
	return r
}

root_add :: proc(
	db: ^lr_sqlite3.DB,
	name: string,
	path: string,
) -> (
	id: i64,
	err: lr_sqlite3.Error,
) {
	if msg := lr_model.check_root_name_error(name); len(msg) > 0 {
		return 0, lr_sqlite3.make_error(lr_sqlite3.SQLITE_ERROR, msg)
	}
	if msg := lr_model.check_root_path_error(path); len(msg) > 0 {
		return 0, lr_sqlite3.make_error(lr_sqlite3.SQLITE_ERROR, msg)
	}
	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(
		db,
		"INSERT INTO roots (name, path, created_at) VALUES (?, ?, ?);",
	)
	if !lr_sqlite3.ok(err) {
		return 0, err
	}
	defer lr_sqlite3.finalize(&stmt)

	now := time.to_unix_seconds(time.now())
	_ = lr_sqlite3.bind_text(&stmt, 1, name)
	_ = lr_sqlite3.bind_text(&stmt, 2, path)
	_ = lr_sqlite3.bind_i64(&stmt, 3, now)

	_, err = lr_sqlite3.step(&stmt)
	if !lr_sqlite3.ok(err) {
		return 0, err
	}
	return lr_sqlite3.last_insert_rowid(db), {}
}

root_insert_imported :: proc(
	db: ^lr_sqlite3.DB,
	src: lr_model.Root,
) -> (
	id: i64,
	err: lr_sqlite3.Error,
) {
	if msg := lr_model.check_root_name_error(src.name); len(msg) > 0 {
		return 0, lr_sqlite3.make_error(lr_sqlite3.SQLITE_ERROR, msg)
	}
	if msg := lr_model.check_root_path_error(src.path); len(msg) > 0 {
		return 0, lr_sqlite3.make_error(lr_sqlite3.SQLITE_ERROR, msg)
	}
	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(
		db,
		"INSERT INTO roots (name, path, created_at, last_sync, free_space) VALUES (?, ?, ?, ?, ?);",
	)
	if !lr_sqlite3.ok(err) {
		return 0, err
	}
	defer lr_sqlite3.finalize(&stmt)

	_ = lr_sqlite3.bind_text(&stmt, 1, src.name)
	_ = lr_sqlite3.bind_text(&stmt, 2, src.path)
	_ = lr_sqlite3.bind_i64(&stmt, 3, src.created_at)
	if src.has_last_sync {
		_ = lr_sqlite3.bind_i64(&stmt, 4, src.last_sync)
	} else {
		_ = lr_sqlite3.bind_null(&stmt, 4)
	}
	if src.has_free_space {
		_ = lr_sqlite3.bind_i64(&stmt, 5, i64(src.free_space))
	} else {
		_ = lr_sqlite3.bind_null(&stmt, 5)
	}

	_, err = lr_sqlite3.step(&stmt)
	if !lr_sqlite3.ok(err) {
		return 0, err
	}
	return lr_sqlite3.last_insert_rowid(db), {}
}

root_update_imported :: proc(
	db: ^lr_sqlite3.DB,
	target_root_id: i64,
	src: lr_model.Root,
) -> lr_sqlite3.Error {
	if msg := lr_model.check_root_path_error(src.path); len(msg) > 0 {
		return lr_sqlite3.make_error(lr_sqlite3.SQLITE_ERROR, msg)
	}
	stmt, err := lr_sqlite3.prepare(
		db,
		"UPDATE roots SET path = ?, last_sync = ?, free_space = ? WHERE id = ?;",
	)
	if !lr_sqlite3.ok(err) {
		return err
	}
	defer lr_sqlite3.finalize(&stmt)

	_ = lr_sqlite3.bind_text(&stmt, 1, src.path)
	if src.has_last_sync {
		_ = lr_sqlite3.bind_i64(&stmt, 2, src.last_sync)
	} else {
		_ = lr_sqlite3.bind_null(&stmt, 2)
	}
	if src.has_free_space {
		_ = lr_sqlite3.bind_i64(&stmt, 3, i64(src.free_space))
	} else {
		_ = lr_sqlite3.bind_null(&stmt, 3)
	}
	_ = lr_sqlite3.bind_i64(&stmt, 4, target_root_id)

	_, err = lr_sqlite3.step(&stmt)
	return err
}

root_remove :: proc(
	db: ^lr_sqlite3.DB,
	name: string,
) -> (
	removed: bool,
	err: lr_sqlite3.Error,
) {
	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(db, "DELETE FROM roots WHERE name = ?;")
	if !lr_sqlite3.ok(err) {
		return false, err
	}
	defer lr_sqlite3.finalize(&stmt)

	_ = lr_sqlite3.bind_text(&stmt, 1, name)
	_, err = lr_sqlite3.step(&stmt)
	if !lr_sqlite3.ok(err) {
		return false, err
	}
	return lr_sqlite3.changes(db) > 0, {}
}

root_set_path :: proc(
	db: ^lr_sqlite3.DB,
	name: string,
	new_path: string,
) -> (
	updated: bool,
	err: lr_sqlite3.Error,
) {
	if msg := lr_model.check_root_name_error(name); len(msg) > 0 {
		return false, lr_sqlite3.make_error(lr_sqlite3.SQLITE_ERROR, msg)
	}
	if msg := lr_model.check_root_path_error(new_path); len(msg) > 0 {
		return false, lr_sqlite3.make_error(lr_sqlite3.SQLITE_ERROR, msg)
	}
	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(
		db,
		"UPDATE roots SET path = ? WHERE name = ?;",
	)
	if !lr_sqlite3.ok(err) {
		return false, err
	}
	defer lr_sqlite3.finalize(&stmt)

	_ = lr_sqlite3.bind_text(&stmt, 1, new_path)
	_ = lr_sqlite3.bind_text(&stmt, 2, name)
	_, err = lr_sqlite3.step(&stmt)
	if !lr_sqlite3.ok(err) {
		return false, err
	}
	return lr_sqlite3.changes(db) > 0, {}
}

root_find_by_name :: proc(
	db: ^lr_sqlite3.DB,
	name: string,
	allocator := context.allocator,
) -> (
	root: lr_model.Root,
	found: bool,
	err: lr_sqlite3.Error,
) {
	has_fs := has_free_space_col(db)
	sql :=
		"SELECT id, name, path, created_at, last_sync, free_space FROM roots WHERE name = ? LIMIT 1;" if has_fs else
		"SELECT id, name, path, created_at, last_sync FROM roots WHERE name = ? LIMIT 1;"
	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(db, sql)
	if !lr_sqlite3.ok(err) {
		return {}, false, err
	}
	defer lr_sqlite3.finalize(&stmt)

	_ = lr_sqlite3.bind_text(&stmt, 1, name)
	res: lr_sqlite3.Step_Result
	res, err = lr_sqlite3.step(&stmt)
	if res == .Row {
		return read_root_row(&stmt, has_fs, allocator), true, {}
	}
	return {}, false, err
}

root_find_by_id :: proc(
	db: ^lr_sqlite3.DB,
	id: i64,
	allocator := context.allocator,
) -> (
	root: lr_model.Root,
	found: bool,
	err: lr_sqlite3.Error,
) {
	has_fs := has_free_space_col(db)
	sql :=
		"SELECT id, name, path, created_at, last_sync, free_space FROM roots WHERE id = ? LIMIT 1;" if has_fs else
		"SELECT id, name, path, created_at, last_sync FROM roots WHERE id = ? LIMIT 1;"
	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(db, sql)
	if !lr_sqlite3.ok(err) {
		return {}, false, err
	}
	defer lr_sqlite3.finalize(&stmt)

	_ = lr_sqlite3.bind_i64(&stmt, 1, id)
	res: lr_sqlite3.Step_Result
	res, err = lr_sqlite3.step(&stmt)
	if res == .Row {
		return read_root_row(&stmt, has_fs, allocator), true, {}
	}
	return {}, false, err
}

root_find_matching :: proc(
	db: ^lr_sqlite3.DB,
	pattern: string,
	use_glob: bool,
	allocator := context.allocator,
) -> (
	roots: []lr_model.Root,
	err: lr_sqlite3.Error,
) {
	has_fs := has_free_space_col(db)
	cols := "id, name, path, created_at, last_sync, free_space" if has_fs else
		"id, name, path, created_at, last_sync"
	match_clause := build_pattern_match_sql(
		"name",
		use_glob,
		context.temp_allocator,
	)
	sql := fmt.tprintf(
		"SELECT %s FROM roots WHERE %s ORDER BY name ASC;",
		cols,
		match_clause,
	)
	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(db, sql)
	if !lr_sqlite3.ok(err) {
		return nil, err
	}
	defer lr_sqlite3.finalize(&stmt)

	sql_pat := lr_model.to_sql_pattern(
		pattern,
		use_glob,
		context.temp_allocator,
	)
	_ = lr_sqlite3.bind_text(&stmt, 1, sql_pat)

	out := make([dynamic]lr_model.Root, 0, allocator)
	for {
		res: lr_sqlite3.Step_Result
		res, err = lr_sqlite3.step(&stmt)
		if res == .Error {
			lr_model.destroy_roots(out[:], allocator)
			return nil, err
		}
		if res == .Done {
			break
		}
		append(&out, read_root_row(&stmt, has_fs, allocator))
	}
	return out[:], {}
}

root_find_by_pattern :: proc(
	db: ^lr_sqlite3.DB,
	pattern: string,
	allocator := context.allocator,
) -> (
	[]lr_model.Root,
	lr_sqlite3.Error,
) {
	return root_find_matching(db, pattern, false, allocator)
}

root_find_by_glob :: proc(
	db: ^lr_sqlite3.DB,
	pattern: string,
	allocator := context.allocator,
) -> (
	[]lr_model.Root,
	lr_sqlite3.Error,
) {
	return root_find_matching(db, pattern, true, allocator)
}

root_update_last_sync :: proc(
	db: ^lr_sqlite3.DB,
	params: Sync_Save_Params,
) -> lr_sqlite3.Error {
	if params.has_free_space && has_free_space_col(db) {
		stmt, err := lr_sqlite3.prepare(
			db,
			"UPDATE roots SET last_sync = ?, free_space = ? WHERE id = ?;",
		)
		if !lr_sqlite3.ok(err) {
			return err
		}
		defer lr_sqlite3.finalize(&stmt)
		_ = lr_sqlite3.bind_i64(&stmt, 1, params.timestamp)
		_ = lr_sqlite3.bind_i64(&stmt, 2, i64(params.free_space))
		_ = lr_sqlite3.bind_i64(&stmt, 3, params.root_id)
		_, err = lr_sqlite3.step(&stmt)
		return err
	}
	stmt, err := lr_sqlite3.prepare(
		db,
		"UPDATE roots SET last_sync = ? WHERE id = ?;",
	)
	if !lr_sqlite3.ok(err) {
		return err
	}
	defer lr_sqlite3.finalize(&stmt)
	_ = lr_sqlite3.bind_i64(&stmt, 1, params.timestamp)
	_ = lr_sqlite3.bind_i64(&stmt, 2, params.root_id)
	_, err = lr_sqlite3.step(&stmt)
	return err
}

root_list :: proc(
	db: ^lr_sqlite3.DB,
	pattern: string = "",
	allocator := context.allocator,
) -> (
	summaries: []lr_model.Root_Summary,
	err: lr_sqlite3.Error,
) {
	has_fs := has_free_space_col(db)
	fs_expr := "r.free_space" if has_fs else "NULL"
	where_clause := `WHERE r.name LIKE ? ESCAPE '\'` if len(pattern) > 0 else ""

	sql := fmt.tprintf(
		`SELECT r.id, r.name, r.path, r.created_at, r.last_sync, %s,
			COALESCE(SUM(CASE WHEN e.is_dir = 0 THEN 1 ELSE 0 END), 0),
			COALESCE(SUM(CASE WHEN e.is_dir = 1 AND e.rel_path != '.' THEN 1 ELSE 0 END), 0),
			COALESCE(SUM(CASE WHEN e.is_dir = 0 THEN e.size ELSE 0 END), 0)
		FROM roots r
		LEFT JOIN entries e ON e.root_id = r.id
		%s
		GROUP BY r.id
		ORDER BY r.name ASC;`,
		fs_expr,
		where_clause,
	)

	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(db, sql)
	if !lr_sqlite3.ok(err) {
		return nil, err
	}
	defer lr_sqlite3.finalize(&stmt)

	if len(pattern) > 0 {
		sql_pat := lr_model.user_pattern_to_like(
			pattern,
			context.temp_allocator,
		)
		_ = lr_sqlite3.bind_text(&stmt, 1, sql_pat)
	}

	out := make([dynamic]lr_model.Root_Summary, 0, allocator)
	for {
		res: lr_sqlite3.Step_Result
		res, err = lr_sqlite3.step(&stmt)
		if res == .Error {
			lr_model.destroy_root_summaries(out[:], allocator)
			return nil, err
		}
		if res == .Done {
			break
		}
		r := read_root_row(&stmt, true, allocator)
		append(
			&out,
			lr_model.Root_Summary{
				root       = r,
				file_count = u64(lr_sqlite3.column_i64(&stmt, 6)),
				dir_count  = u64(lr_sqlite3.column_i64(&stmt, 7)),
				total_size = u64(lr_sqlite3.column_i64(&stmt, 8)),
			},
		)
	}
	return out[:], {}
}

root_list_ignore_patterns :: proc(
	db: ^lr_sqlite3.DB,
	root_id: i64,
	allocator := context.allocator,
) -> (
	patterns: []string,
	err: lr_sqlite3.Error,
) {
	exists: bool
	exists, err = table_exists(db, "root_ignores")
	if !lr_sqlite3.ok(err) || !exists {
		return nil, err
	}
	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(
		db,
		"SELECT pattern FROM root_ignores WHERE root_id = ? ORDER BY id ASC;",
	)
	if !lr_sqlite3.ok(err) {
		return nil, err
	}
	defer lr_sqlite3.finalize(&stmt)

	_ = lr_sqlite3.bind_i64(&stmt, 1, root_id)
	out := make([dynamic]string, 0, allocator)
	for {
		res: lr_sqlite3.Step_Result
		res, err = lr_sqlite3.step(&stmt)
		if res == .Error {
			for p in out {
				delete(p, allocator)
			}
			delete(out)
			return nil, err
		}
		if res == .Done {
			break
		}
		append(&out, lr_sqlite3.column_text(&stmt, 0, allocator))
	}
	return out[:], {}
}

root_add_ignore_patterns :: proc(
	db: ^lr_sqlite3.DB,
	root_id: i64,
	patterns: []string,
	allocator := context.allocator,
) -> (
	added: []string,
	err: lr_sqlite3.Error,
) {
	if len(patterns) == 0 {
		return nil, {}
	}
	started: bool
	started, err = lr_sqlite3.begin_immediate(db)
	if !lr_sqlite3.ok(err) {
		return nil, err
	}

	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(
		db,
		"INSERT OR IGNORE INTO root_ignores (root_id, pattern) VALUES (?, ?);",
	)
	if !lr_sqlite3.ok(err) {
		if started {
			lr_sqlite3.rollback(db)
		}
		return nil, err
	}
	defer lr_sqlite3.finalize(&stmt)

	out := make([dynamic]string, 0, allocator)
	for pat in patterns {
		_ = lr_sqlite3.reset(&stmt)
		_ = lr_sqlite3.clear_bindings(&stmt)
		_ = lr_sqlite3.bind_i64(&stmt, 1, root_id)
		_ = lr_sqlite3.bind_text(&stmt, 2, pat)
		_, err = lr_sqlite3.step(&stmt)
		if !lr_sqlite3.ok(err) {
			for p in out {
				delete(p, allocator)
			}
			delete(out)
			if started {
				lr_sqlite3.rollback(db)
			}
			return nil, err
		}
		if lr_sqlite3.changes(db) > 0 {
			append(&out, strings.clone(pat, allocator))
		}
	}

	if started {
		if cm_err := lr_sqlite3.commit(db); !lr_sqlite3.ok(cm_err) {
			lr_sqlite3.rollback(db)
			for p in out {
				delete(p, allocator)
			}
			delete(out)
			return nil, cm_err
		}
	}
	return out[:], {}
}

root_clear_ignore_patterns :: proc(
	db: ^lr_sqlite3.DB,
	root_id: i64,
	allocator := context.allocator,
) -> (
	removed: []string,
	err: lr_sqlite3.Error,
) {
	started: bool
	started, err = lr_sqlite3.begin_immediate(db)
	if !lr_sqlite3.ok(err) {
		return nil, err
	}

	removed, err = root_list_ignore_patterns(db, root_id, allocator)
	if !lr_sqlite3.ok(err) {
		if started {
			lr_sqlite3.rollback(db)
		}
		return nil, err
	}

	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(
		db,
		"DELETE FROM root_ignores WHERE root_id = ?;",
	)
	if !lr_sqlite3.ok(err) {
		for p in removed {
			delete(p, allocator)
		}
		delete(removed, allocator)
		if started {
			lr_sqlite3.rollback(db)
		}
		return nil, err
	}
	defer lr_sqlite3.finalize(&stmt)

	_ = lr_sqlite3.bind_i64(&stmt, 1, root_id)
	_, err = lr_sqlite3.step(&stmt)
	if !lr_sqlite3.ok(err) {
		for p in removed {
			delete(p, allocator)
		}
		delete(removed, allocator)
		if started {
			lr_sqlite3.rollback(db)
		}
		return nil, err
	}

	if started {
		if cm_err := lr_sqlite3.commit(db); !lr_sqlite3.ok(cm_err) {
			lr_sqlite3.rollback(db)
			for p in removed {
				delete(p, allocator)
			}
			delete(removed, allocator)
			return nil, cm_err
		}
	}
	return removed, {}
}

// ---------------------------------------------------------------------------
// Entry Repository
// ---------------------------------------------------------------------------

destroy_cached_file_entries_map :: proc(
	m: ^map[string]Cached_File_Entry,
	allocator := context.allocator,
) {
	for k, v in m {
		delete(k, allocator)
		delete(v.sha256, allocator)
	}
	delete(m^)
}

entry_get_file_map :: proc(
	db: ^lr_sqlite3.DB,
	root_id: i64,
	allocator := context.allocator,
) -> (
	res_map: map[string]Cached_File_Entry,
	err: lr_sqlite3.Error,
) {
	res_map = make(map[string]Cached_File_Entry, 64, allocator)
	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(
		db,
		"SELECT rel_path, size, mtime, sha256 FROM entries WHERE root_id = ? AND is_dir = 0;",
	)
	if !lr_sqlite3.ok(err) {
		delete(res_map)
		return nil, err
	}
	defer lr_sqlite3.finalize(&stmt)

	_ = lr_sqlite3.bind_i64(&stmt, 1, root_id)
	for {
		res: lr_sqlite3.Step_Result
		res, err = lr_sqlite3.step(&stmt)
		if res == .Error {
			destroy_cached_file_entries_map(&res_map, allocator)
			return nil, err
		}
		if res == .Done {
			break
		}
		rp := lr_sqlite3.column_text(&stmt, 0, allocator)
		res_map[rp] = Cached_File_Entry{
			size   = u64(lr_sqlite3.column_i64(&stmt, 1)),
			mtime  = lr_sqlite3.column_i64(&stmt, 2),
			sha256 = lr_sqlite3.column_text(&stmt, 3, allocator),
		}
	}
	return res_map, {}
}

entry_get_dir_mtimes_map :: proc(
	db: ^lr_sqlite3.DB,
	root_id: i64,
	allocator := context.allocator,
) -> (
	res_map: map[string]i64,
	err: lr_sqlite3.Error,
) {
	res_map = make(map[string]i64, 32, allocator)
	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(
		db,
		"SELECT rel_path, mtime FROM entries WHERE root_id = ? AND is_dir = 1 AND rel_path != '.';",
	)
	if !lr_sqlite3.ok(err) {
		delete(res_map)
		return nil, err
	}
	defer lr_sqlite3.finalize(&stmt)

	_ = lr_sqlite3.bind_i64(&stmt, 1, root_id)
	for {
		res: lr_sqlite3.Step_Result
		res, err = lr_sqlite3.step(&stmt)
		if res == .Error {
			for k in res_map {
				delete(k, allocator)
			}
			delete(res_map)
			return nil, err
		}
		if res == .Done {
			break
		}
		rp := lr_sqlite3.column_text(&stmt, 0, allocator)
		res_map[rp] = lr_sqlite3.column_i64(&stmt, 1)
	}
	return res_map, {}
}

entry_has_cataloged :: proc(
	db: ^lr_sqlite3.DB,
	root_id: i64,
) -> (
	bool,
	lr_sqlite3.Error,
) {
	stmt, err := lr_sqlite3.prepare(
		db,
		"SELECT 1 FROM entries WHERE root_id = ? AND rel_path != '.' LIMIT 1;",
	)
	if !lr_sqlite3.ok(err) {
		return false, err
	}
	defer lr_sqlite3.finalize(&stmt)

	_ = lr_sqlite3.bind_i64(&stmt, 1, root_id)
	res, serr := lr_sqlite3.step(&stmt)
	if res == .Error {
		return false, serr
	}
	return res == .Row, {}
}

entry_clear_root :: proc(
	db: ^lr_sqlite3.DB,
	root_id: i64,
) -> (
	removed: int,
	err: lr_sqlite3.Error,
) {
	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(
		db,
		"DELETE FROM entries WHERE root_id = ?;",
	)
	if !lr_sqlite3.ok(err) {
		return 0, err
	}
	defer lr_sqlite3.finalize(&stmt)

	_ = lr_sqlite3.bind_i64(&stmt, 1, root_id)
	_, err = lr_sqlite3.step(&stmt)
	if !lr_sqlite3.ok(err) {
		return 0, err
	}
	return lr_sqlite3.changes(db), {}
}

@(private)
bind_entry_upsert :: proc(
	stmt: ^lr_sqlite3.Stmt,
	root_id: i64,
	e: lr_model.Entry,
) {
	_ = lr_sqlite3.bind_i64(stmt, 1, root_id)
	_ = lr_sqlite3.bind_text(stmt, 2, e.rel_path)
	if e.has_parent {
		_ = lr_sqlite3.bind_text(stmt, 3, e.parent_path)
	} else {
		_ = lr_sqlite3.bind_null(stmt, 3)
	}
	_ = lr_sqlite3.bind_text(stmt, 4, e.name)
	_ = lr_sqlite3.bind_int(stmt, 5, 1 if e.is_dir else 0)
	_ = lr_sqlite3.bind_i64(stmt, 6, i64(e.size))
	_ = lr_sqlite3.bind_i64(stmt, 7, e.mtime)
	_ = lr_sqlite3.bind_text(stmt, 8, e.sha256)
}

entry_upsert_batch :: proc(
	db: ^lr_sqlite3.DB,
	root_id: i64,
	batch: []lr_model.Entry,
) -> lr_sqlite3.Error {
	if len(batch) == 0 {
		return {}
	}
	started, err := lr_sqlite3.begin_immediate(db)
	if !lr_sqlite3.ok(err) {
		return err
	}

	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(
		db,
		`INSERT INTO entries
			(root_id, rel_path, parent_path, name, is_dir, size, mtime, sha256)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT(root_id, rel_path) DO UPDATE SET
			parent_path = excluded.parent_path,
			name = excluded.name,
			is_dir = excluded.is_dir,
			size = excluded.size,
			mtime = excluded.mtime,
			sha256 = excluded.sha256;`,
	)
	if !lr_sqlite3.ok(err) {
		if started {
			lr_sqlite3.rollback(db)
		}
		return err
	}
	defer lr_sqlite3.finalize(&stmt)

	for e in batch {
		_ = lr_sqlite3.reset(&stmt)
		_ = lr_sqlite3.clear_bindings(&stmt)
		bind_entry_upsert(&stmt, root_id, e)
		_, err = lr_sqlite3.step(&stmt)
		if !lr_sqlite3.ok(err) {
			if started {
				lr_sqlite3.rollback(db)
			}
			return err
		}
	}

	if started {
		if cm_err := lr_sqlite3.commit(db); !lr_sqlite3.ok(cm_err) {
			lr_sqlite3.rollback(db)
			return cm_err
		}
	}
	return {}
}

entry_ensure_staging_table :: proc(db: ^lr_sqlite3.DB) -> lr_sqlite3.Error {
	sql :: `
CREATE TEMP TABLE IF NOT EXISTS sync_staged_entries (
	root_id     INTEGER NOT NULL,
	rel_path    TEXT NOT NULL,
	parent_path TEXT,
	name        TEXT NOT NULL,
	is_dir      INTEGER NOT NULL,
	size        INTEGER NOT NULL,
	mtime       INTEGER NOT NULL,
	sha256      TEXT NOT NULL,
	PRIMARY KEY(root_id, rel_path)
);
`
	return lr_sqlite3.exec(db, sql)
}

entry_stage_batch :: proc(
	db: ^lr_sqlite3.DB,
	root_id: i64,
	batch: []lr_model.Entry,
) -> lr_sqlite3.Error {
	if len(batch) == 0 {
		return {}
	}
	if err := entry_ensure_staging_table(db); !lr_sqlite3.ok(err) {
		return err
	}
	started, err := lr_sqlite3.begin_immediate(db)
	if !lr_sqlite3.ok(err) {
		return err
	}

	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(
		db,
		`INSERT INTO temp.sync_staged_entries
			(root_id, rel_path, parent_path, name, is_dir, size, mtime, sha256)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT(root_id, rel_path) DO UPDATE SET
			parent_path = excluded.parent_path,
			name = excluded.name,
			is_dir = excluded.is_dir,
			size = excluded.size,
			mtime = excluded.mtime,
			sha256 = excluded.sha256;`,
	)
	if !lr_sqlite3.ok(err) {
		if started {
			lr_sqlite3.rollback(db)
		}
		return err
	}
	defer lr_sqlite3.finalize(&stmt)

	for e in batch {
		_ = lr_sqlite3.reset(&stmt)
		_ = lr_sqlite3.clear_bindings(&stmt)
		bind_entry_upsert(&stmt, root_id, e)
		_, err = lr_sqlite3.step(&stmt)
		if !lr_sqlite3.ok(err) {
			if started {
				lr_sqlite3.rollback(db)
			}
			return err
		}
	}

	if started {
		if cm_err := lr_sqlite3.commit(db); !lr_sqlite3.ok(cm_err) {
			lr_sqlite3.rollback(db)
			return cm_err
		}
	}
	return {}
}

entry_clear_staged :: proc(db: ^lr_sqlite3.DB, root_id: i64) {
	stmt, err := lr_sqlite3.prepare(
		db,
		"DELETE FROM temp.sync_staged_entries WHERE root_id = ?;",
	)
	if !lr_sqlite3.ok(err) {
		return
	}
	defer lr_sqlite3.finalize(&stmt)
	_ = lr_sqlite3.bind_i64(&stmt, 1, root_id)
	_, _ = lr_sqlite3.step(&stmt)
}

entry_commit_staged_sync :: proc(
	db: ^lr_sqlite3.DB,
	params: Sync_Save_Params,
) -> lr_sqlite3.Error {
	if err := entry_ensure_staging_table(db); !lr_sqlite3.ok(err) {
		return err
	}
	started, err := lr_sqlite3.begin_immediate(db)
	if !lr_sqlite3.ok(err) {
		return err
	}

	// 1. Delete stale entries.
	del_stmt: lr_sqlite3.Stmt
	del_stmt, err = lr_sqlite3.prepare(
		db,
		`DELETE FROM entries
		WHERE root_id = ?
		AND NOT EXISTS (
			SELECT 1 FROM temp.sync_staged_entries s
			WHERE s.root_id = entries.root_id AND s.rel_path = entries.rel_path
		);`,
	)
	if !lr_sqlite3.ok(err) {
		if started {
			lr_sqlite3.rollback(db)
		}
		return err
	}
	_ = lr_sqlite3.bind_i64(&del_stmt, 1, params.root_id)
	_, err = lr_sqlite3.step(&del_stmt)
	lr_sqlite3.finalize(&del_stmt)
	if !lr_sqlite3.ok(err) {
		if started {
			lr_sqlite3.rollback(db)
		}
		return err
	}

	// 2. Upsert staged entries into live table.
	up_stmt: lr_sqlite3.Stmt
	up_stmt, err = lr_sqlite3.prepare(
		db,
		`INSERT INTO entries
			(root_id, rel_path, parent_path, name, is_dir, size, mtime, sha256)
		SELECT root_id, rel_path, parent_path, name, is_dir, size, mtime, sha256
		FROM temp.sync_staged_entries
		WHERE root_id = ?
		ON CONFLICT(root_id, rel_path) DO UPDATE SET
			parent_path = excluded.parent_path,
			name = excluded.name,
			is_dir = excluded.is_dir,
			size = excluded.size,
			mtime = excluded.mtime,
			sha256 = excluded.sha256;`,
	)
	if !lr_sqlite3.ok(err) {
		if started {
			lr_sqlite3.rollback(db)
		}
		return err
	}
	_ = lr_sqlite3.bind_i64(&up_stmt, 1, params.root_id)
	_, err = lr_sqlite3.step(&up_stmt)
	lr_sqlite3.finalize(&up_stmt)
	if !lr_sqlite3.ok(err) {
		if started {
			lr_sqlite3.rollback(db)
		}
		return err
	}

	// 3. Update root last_sync / free_space.
	if err = root_update_last_sync(db, params); !lr_sqlite3.ok(err) {
		if started {
			lr_sqlite3.rollback(db)
		}
		return err
	}

	if started {
		if cm_err := lr_sqlite3.commit(db); !lr_sqlite3.ok(cm_err) {
			lr_sqlite3.rollback(db)
			return cm_err
		}
	}

	entry_clear_staged(db, params.root_id)
	return {}
}

@(private)
read_entry_row :: proc(
	stmt: ^lr_sqlite3.Stmt,
	has_root_name_col: bool,
	allocator := context.allocator,
) -> lr_model.Entry {
	offset := 1 if has_root_name_col else 0
	e := lr_model.Entry{
		id       = lr_sqlite3.column_i64(stmt, 0),
		root_id  = lr_sqlite3.column_i64(stmt, 1),
		rel_path = lr_sqlite3.column_text(stmt, 2 + offset, allocator),
		name     = lr_sqlite3.column_text(stmt, 4 + offset, allocator),
		is_dir   = lr_sqlite3.column_int(stmt, 5 + offset) != 0,
		size     = u64(lr_sqlite3.column_i64(stmt, 6 + offset)),
		mtime    = lr_sqlite3.column_i64(stmt, 7 + offset),
		sha256   = lr_sqlite3.column_text(stmt, 8 + offset, allocator),
	}
	if has_root_name_col {
		e.root_name = lr_sqlite3.column_text(stmt, 2, allocator)
	}
	if !lr_sqlite3.column_is_null(stmt, 3 + offset) {
		e.parent_path = lr_sqlite3.column_text(stmt, 3 + offset, allocator)
		e.has_parent = true
	}
	return e
}

entry_for_each_batch_by_root_id :: proc(
	db: ^lr_sqlite3.DB,
	root_id: i64,
	batch_size: int,
	cb: Entry_Batch_Callback,
	userdata: rawptr,
) -> lr_sqlite3.Error {
	stmt, err := lr_sqlite3.prepare(
		db,
		`SELECT id, root_id, rel_path, parent_path, name, is_dir, size, mtime, sha256
		FROM entries WHERE root_id = ? ORDER BY id ASC;`,
	)
	if !lr_sqlite3.ok(err) {
		return err
	}
	defer lr_sqlite3.finalize(&stmt)

	_ = lr_sqlite3.bind_i64(&stmt, 1, root_id)
	cap_n := batch_size if batch_size > 0 else 1000
	batch := make([dynamic]lr_model.Entry, 0, cap_n)
	defer {
		lr_model.destroy_entries(batch[:])
	}

	for {
		res, serr := lr_sqlite3.step(&stmt)
		if res == .Error {
			return serr
		}
		if res == .Done {
			break
		}
		append(&batch, read_entry_row(&stmt, false))
		if len(batch) >= cap_n {
			cont := cb(batch[:], userdata)
			for &e in batch {
				lr_model.destroy_entry(&e)
			}
			clear(&batch)
			if !cont {
				return {}
			}
		}
	}
	if len(batch) > 0 {
		_ = cb(batch[:], userdata)
	}
	return {}
}

entry_list_by_pattern :: proc(
	db: ^lr_sqlite3.DB,
	root_pattern: string,
	filter: List_Entries_Filter,
	allocator := context.allocator,
) -> (
	entries: []lr_model.Entry,
	err: lr_sqlite3.Error,
) {
	b := strings.builder_make(0, 256, context.temp_allocator)
	binds := make([dynamic]string, 0, 8, context.temp_allocator)

	strings.write_string(
		&b,
		`SELECT e.id, e.root_id, r.name, e.rel_path, e.parent_path, e.name,
			e.is_dir, e.size, e.mtime, e.sha256
		FROM entries e
		JOIN roots r ON r.id = e.root_id
		WHERE `,
	)
	strings.write_string(
		&b,
		build_pattern_match_sql("r.name", filter.use_glob, context.temp_allocator),
	)
	append(
		&binds,
		lr_model.to_sql_pattern(
			root_pattern,
			filter.use_glob,
			context.temp_allocator,
		),
	)

	switch filter.type_filter {
	case .File:
		strings.write_string(&b, " AND e.is_dir = 0")
	case .Dir:
		strings.write_string(&b, " AND e.is_dir = 1")
	case .All:
	}

	if filter.has_subpath && len(filter.subpath) > 0 {
		sub := build_subpath_sql(
			filter.subpath,
			filter.use_glob,
			"e.",
			context.temp_allocator,
		)
		strings.write_string(&b, " AND ")
		strings.write_string(&b, sub.clause)
		append(&binds, sub.bind_1)
		if sub.has_second {
			append(&binds, sub.bind_2)
		}
	}

	if filter.has_hash && len(filter.hash_pattern) > 0 {
		strings.write_string(&b, ` AND e.sha256 LIKE ? ESCAPE '\'`)
		append(
			&binds,
			lr_model.user_pattern_to_like(
				filter.hash_pattern,
				context.temp_allocator,
			),
		)
	}

	strings.write_byte(&b, ' ')
	strings.write_string(&b, build_entry_sort_sql(filter.sort_by, true))
	strings.write_byte(&b, ';')

	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(db, strings.to_string(b))
	if !lr_sqlite3.ok(err) {
		return nil, err
	}
	defer lr_sqlite3.finalize(&stmt)

	for val, i in binds {
		_ = lr_sqlite3.bind_text(&stmt, i + 1, val)
	}

	out := make([dynamic]lr_model.Entry, 0, allocator)
	for {
		res: lr_sqlite3.Step_Result
		res, err = lr_sqlite3.step(&stmt)
		if res == .Error {
			lr_model.destroy_entries(out[:], allocator)
			return nil, err
		}
		if res == .Done {
			break
		}
		append(&out, read_entry_row(&stmt, true, allocator))
	}
	return out[:], {}
}

@(private)
list_by_hash_multiplicity :: proc(
	db: ^lr_sqlite3.DB,
	filter: Hash_Query_Filter,
	having_clause: string,
	allocator := context.allocator,
) -> (
	entries: []lr_model.Entry,
	err: lr_sqlite3.Error,
) {
	b := strings.builder_make(0, 512, context.temp_allocator)
	binds := make([dynamic]string, 0, 16, context.temp_allocator)

	strings.write_string(
		&b,
		`WITH scoped_entries AS (
			SELECT e.id, e.root_id, r.name AS root_name, e.rel_path,
				e.parent_path, e.name, e.is_dir, e.size, e.mtime, e.sha256
			FROM entries e
			JOIN roots r ON r.id = e.root_id
			WHERE e.rel_path != '.'`,
	)

	switch filter.type_filter {
	case .File:
		strings.write_string(&b, " AND e.is_dir = 0")
	case .Dir:
		strings.write_string(&b, " AND e.is_dir = 1")
	case .All:
	}

	if filter.skip_empty {
		strings.write_string(&b, " AND e.size > 0 AND e.sha256 != '0'")
	}

	if len(filter.targets) > 0 {
		strings.write_string(&b, " AND (")
		for tgt, idx in filter.targets {
			if idx > 0 {
				strings.write_string(&b, " OR ")
			}
			strings.write_byte(&b, '(')
			strings.write_string(
				&b,
				build_pattern_match_sql(
					"r.name",
					filter.use_glob,
					context.temp_allocator,
				),
			)
			append(
				&binds,
				lr_model.to_sql_pattern(
					tgt.root_name,
					filter.use_glob,
					context.temp_allocator,
				),
			)
			if tgt.has_subpath && len(tgt.subpath) > 0 {
				sub := build_subpath_sql(
					tgt.subpath,
					filter.use_glob,
					"e.",
					context.temp_allocator,
				)
				strings.write_string(&b, " AND ")
				strings.write_string(&b, sub.clause)
				append(&binds, sub.bind_1)
				if sub.has_second {
					append(&binds, sub.bind_2)
				}
			}
			strings.write_byte(&b, ')')
		}
		strings.write_byte(&b, ')')
	}

	strings.write_string(&b, ")\n")
	strings.write_string(
		&b,
		`SELECT s.id, s.root_id, s.root_name, s.rel_path, s.parent_path,
			s.name, s.is_dir, s.size, s.mtime, s.sha256
		FROM scoped_entries s
		JOIN (
			SELECT is_dir, size, sha256
			FROM scoped_entries
			GROUP BY is_dir, size, sha256
			HAVING `,
	)
	strings.write_string(&b, having_clause)
	strings.write_string(
		&b,
		`
		) g ON s.is_dir = g.is_dir AND s.size = g.size AND s.sha256 = g.sha256
		ORDER BY s.size DESC, s.is_dir ASC, s.sha256 ASC, s.root_name ASC, s.rel_path ASC;`,
	)

	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(db, strings.to_string(b))
	if !lr_sqlite3.ok(err) {
		return nil, err
	}
	defer lr_sqlite3.finalize(&stmt)

	for val, i in binds {
		_ = lr_sqlite3.bind_text(&stmt, i + 1, val)
	}

	out := make([dynamic]lr_model.Entry, 0, allocator)
	for {
		res: lr_sqlite3.Step_Result
		res, err = lr_sqlite3.step(&stmt)
		if res == .Error {
			lr_model.destroy_entries(out[:], allocator)
			return nil, err
		}
		if res == .Done {
			break
		}
		append(&out, read_entry_row(&stmt, true, allocator))
	}
	return out[:], {}
}

entry_list_duplicates :: proc(
	db: ^lr_sqlite3.DB,
	filter: Hash_Query_Filter,
	allocator := context.allocator,
) -> (
	[]lr_model.Entry,
	lr_sqlite3.Error,
) {
	return list_by_hash_multiplicity(db, filter, "COUNT(*) > 1", allocator)
}

entry_list_unique :: proc(
	db: ^lr_sqlite3.DB,
	filter: Hash_Query_Filter,
	allocator := context.allocator,
) -> (
	[]lr_model.Entry,
	lr_sqlite3.Error,
) {
	return list_by_hash_multiplicity(db, filter, "COUNT(*) = 1", allocator)
}
