package lr_thumb_db

import "core:fmt"
import "core:strings"
import "../lr_sqlite3"
import "../lr_thumb_core"

Thumb_Delete_Filter :: struct {
	sizes:        []u32,
	formats:      []lr_thumb_core.Thumb_Format,
	storage_kind: lr_thumb_core.Storage_Kind,
	has_storage:  bool,
}

Thumb_Delete_Plan :: struct {
	db_count:  u64,
	db_bytes:  u64,
	dir_count: u64,
	dir_bytes: u64,
}

Thumb_Delete_Result :: struct {
	deleted_rows:   u64,
	external_paths: []string,
}

Thumb_Existing_Row :: struct {
	sha256:       string,
	max_size:     u32,
	format:       lr_thumb_core.Thumb_Format,
	storage_kind: lr_thumb_core.Storage_Kind,
	rel_path:     string,
}

Thumb_Stats_Row :: struct {
	max_size:     u32,
	format:       lr_thumb_core.Thumb_Format,
	storage_kind: lr_thumb_core.Storage_Kind,
	count:        u64,
	total_bytes:  u64,
}

plan_total_count :: proc(p: Thumb_Delete_Plan) -> u64 {
	return p.db_count + p.dir_count
}

destroy_existing_rows :: proc(
	rows: []Thumb_Existing_Row,
	allocator := context.allocator,
) {
	for r in rows {
		delete(r.sha256, allocator)
		delete(r.rel_path, allocator)
	}
	delete(rows, allocator)
}

@(private)
read_thumb_record_row :: proc(
	stmt: ^lr_sqlite3.Stmt,
	allocator := context.allocator,
) -> lr_thumb_core.Thumb_Record {
	fmt_str := lr_sqlite3.column_text_view(stmt, 2)
	t_fmt, _ := lr_thumb_core.parse_thumb_format(fmt_str)
	sk_str := lr_sqlite3.column_text_view(stmt, 7)
	sk, _ := lr_thumb_core.parse_storage_kind(sk_str)

	rec := lr_thumb_core.Thumb_Record{
		sha256       = lr_sqlite3.column_text(stmt, 0, allocator),
		max_size     = u32(lr_sqlite3.column_i64(stmt, 1)),
		format       = t_fmt,
		width        = u32(lr_sqlite3.column_i64(stmt, 3)),
		height       = u32(lr_sqlite3.column_i64(stmt, 4)),
		byte_size    = u64(lr_sqlite3.column_i64(stmt, 5)),
		quality      = u32(lr_sqlite3.column_i64(stmt, 6)),
		storage_kind = sk,
		created_at   = lr_sqlite3.column_i64(stmt, 10),
	}
	if !lr_sqlite3.column_is_null(stmt, 8) {
		rec.rel_path = lr_sqlite3.column_text(stmt, 8, allocator)
	}
	if !lr_sqlite3.column_is_null(stmt, 9) {
		rec.data = lr_sqlite3.column_blob(stmt, 9, allocator)
	}
	return rec
}

thumb_get :: proc(
	db: ^lr_sqlite3.DB,
	key: lr_thumb_core.Thumb_Key,
	allocator := context.allocator,
) -> (
	rec: lr_thumb_core.Thumb_Record,
	found: bool,
	err: lr_sqlite3.Error,
) {
	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(
		db,
		`SELECT sha256, max_size, format, width, height, byte_size, quality,
			storage_kind, rel_path, data, created_at
		FROM thumbnails
		WHERE sha256 = ? AND max_size = ? AND format = ?
		LIMIT 1;`,
	)
	if !lr_sqlite3.ok(err) {
		return {}, false, err
	}
	defer lr_sqlite3.finalize(&stmt)

	_ = lr_sqlite3.bind_text(&stmt, 1, key.sha256)
	_ = lr_sqlite3.bind_i64(&stmt, 2, i64(key.max_size))
	_ = lr_sqlite3.bind_text(&stmt, 3, lr_thumb_core.format_to_string(key.format))

	res: lr_sqlite3.Step_Result
	res, err = lr_sqlite3.step(&stmt)
	if res == .Row {
		return read_thumb_record_row(&stmt, allocator), true, {}
	}
	return {}, false, err
}

thumb_upsert_batch :: proc(
	db: ^lr_sqlite3.DB,
	records: []lr_thumb_core.Thumb_Record,
) -> lr_sqlite3.Error {
	if len(records) == 0 {
		return {}
	}
	started, err := lr_sqlite3.begin_immediate(db)
	if !lr_sqlite3.ok(err) {
		return err
	}

	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(
		db,
		`INSERT INTO thumbnails
			(sha256, max_size, format, width, height, byte_size, quality,
			 storage_kind, rel_path, data, created_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT(sha256, max_size, format) DO UPDATE SET
			width        = excluded.width,
			height       = excluded.height,
			byte_size    = excluded.byte_size,
			quality      = excluded.quality,
			storage_kind = excluded.storage_kind,
			rel_path     = excluded.rel_path,
			data         = excluded.data,
			created_at   = excluded.created_at;`,
	)
	if !lr_sqlite3.ok(err) {
		if started {
			lr_sqlite3.rollback(db)
		}
		return err
	}
	defer lr_sqlite3.finalize(&stmt)

	for r in records {
		_ = lr_sqlite3.reset(&stmt)
		_ = lr_sqlite3.clear_bindings(&stmt)
		_ = lr_sqlite3.bind_text(&stmt, 1, r.sha256)
		_ = lr_sqlite3.bind_i64(&stmt, 2, i64(r.max_size))
		_ = lr_sqlite3.bind_text(&stmt, 3, lr_thumb_core.format_to_string(r.format))
		_ = lr_sqlite3.bind_i64(&stmt, 4, i64(r.width))
		_ = lr_sqlite3.bind_i64(&stmt, 5, i64(r.height))
		_ = lr_sqlite3.bind_i64(&stmt, 6, i64(r.byte_size))
		_ = lr_sqlite3.bind_i64(&stmt, 7, i64(r.quality))
		_ = lr_sqlite3.bind_text(
			&stmt,
			8,
			lr_thumb_core.storage_kind_to_string(r.storage_kind),
		)
		if r.storage_kind == .Db {
			_ = lr_sqlite3.bind_null(&stmt, 9)
			_ = lr_sqlite3.bind_blob(&stmt, 10, r.data)
		} else {
			_ = lr_sqlite3.bind_text(&stmt, 9, r.rel_path)
			_ = lr_sqlite3.bind_null(&stmt, 10)
		}
		_ = lr_sqlite3.bind_i64(&stmt, 11, r.created_at)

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

thumb_delete_by_keys :: proc(
	db: ^lr_sqlite3.DB,
	keys: []lr_thumb_core.Thumb_Key,
) -> (
	deleted: u64,
	err: lr_sqlite3.Error,
) {
	if len(keys) == 0 {
		return 0, {}
	}
	started: bool
	started, err = lr_sqlite3.begin_immediate(db)
	if !lr_sqlite3.ok(err) {
		return 0, err
	}

	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(
		db,
		"DELETE FROM thumbnails WHERE sha256 = ? AND max_size = ? AND format = ?;",
	)
	if !lr_sqlite3.ok(err) {
		if started {
			lr_sqlite3.rollback(db)
		}
		return 0, err
	}
	defer lr_sqlite3.finalize(&stmt)

	for k in keys {
		_ = lr_sqlite3.reset(&stmt)
		_ = lr_sqlite3.clear_bindings(&stmt)
		_ = lr_sqlite3.bind_text(&stmt, 1, k.sha256)
		_ = lr_sqlite3.bind_i64(&stmt, 2, i64(k.max_size))
		_ = lr_sqlite3.bind_text(&stmt, 3, lr_thumb_core.format_to_string(k.format))
		_, err = lr_sqlite3.step(&stmt)
		if !lr_sqlite3.ok(err) {
			if started {
				lr_sqlite3.rollback(db)
			}
			return 0, err
		}
		deleted += u64(lr_sqlite3.changes(db))
	}

	if started {
		if cm_err := lr_sqlite3.commit(db); !lr_sqlite3.ok(cm_err) {
			lr_sqlite3.rollback(db)
			return 0, cm_err
		}
	}
	return deleted, {}
}

@(private)
build_delete_where_clause :: proc(
	filter: Thumb_Delete_Filter,
	allocator := context.allocator,
) -> string {
	b := strings.builder_make(0, 128, allocator)
	first := true
	if len(filter.sizes) > 0 {
		strings.write_string(&b, " WHERE max_size IN (")
		for i := 0; i < len(filter.sizes); i += 1 {
			if i > 0 {
				strings.write_string(&b, ", ")
			}
			strings.write_byte(&b, '?')
		}
		strings.write_byte(&b, ')')
		first = false
	}
	if len(filter.formats) > 0 {
		strings.write_string(&b, " WHERE format IN (" if first else " AND format IN (")
		for i := 0; i < len(filter.formats); i += 1 {
			if i > 0 {
				strings.write_string(&b, ", ")
			}
			strings.write_byte(&b, '?')
		}
		strings.write_byte(&b, ')')
		first = false
	}
	if filter.has_storage {
		strings.write_string(
			&b,
			" WHERE storage_kind = ?" if first else " AND storage_kind = ?",
		)
	}
	return strings.to_string(b)
}

@(private)
bind_delete_filter :: proc(
	stmt: ^lr_sqlite3.Stmt,
	filter: Thumb_Delete_Filter,
) {
	idx := 1
	for sz in filter.sizes {
		_ = lr_sqlite3.bind_i64(stmt, idx, i64(sz))
		idx += 1
	}
	for f in filter.formats {
		_ = lr_sqlite3.bind_text(stmt, idx, lr_thumb_core.format_to_string(f))
		idx += 1
	}
	if filter.has_storage {
		_ = lr_sqlite3.bind_text(
			stmt,
			idx,
			lr_thumb_core.storage_kind_to_string(filter.storage_kind),
		)
	}
}

thumb_plan_delete :: proc(
	db: ^lr_sqlite3.DB,
	filter: Thumb_Delete_Filter,
) -> (
	plan: Thumb_Delete_Plan,
	err: lr_sqlite3.Error,
) {
	where_sql := build_delete_where_clause(filter, context.temp_allocator)
	sql := fmt.tprintf(
		"SELECT storage_kind, COUNT(*), COALESCE(SUM(byte_size), 0) FROM thumbnails%s GROUP BY storage_kind;",
		where_sql,
	)
	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(db, sql)
	if !lr_sqlite3.ok(err) {
		return {}, err
	}
	defer lr_sqlite3.finalize(&stmt)

	bind_delete_filter(&stmt, filter)
	for {
		res: lr_sqlite3.Step_Result
		res, err = lr_sqlite3.step(&stmt)
		if res == .Error {
			return {}, err
		}
		if res == .Done {
			break
		}
		kind := lr_sqlite3.column_text_view(&stmt, 0)
		cnt := u64(lr_sqlite3.column_i64(&stmt, 1))
		bytes := u64(lr_sqlite3.column_i64(&stmt, 2))
		if kind == "dir" {
			plan.dir_count += cnt
			plan.dir_bytes += bytes
		} else {
			plan.db_count += cnt
			plan.db_bytes += bytes
		}
	}
	return plan, {}
}

thumb_delete_by_filter :: proc(
	db: ^lr_sqlite3.DB,
	filter: Thumb_Delete_Filter,
	allocator := context.allocator,
) -> (
	res: Thumb_Delete_Result,
	err: lr_sqlite3.Error,
) {
	started: bool
	started, err = lr_sqlite3.begin_immediate(db)
	if !lr_sqlite3.ok(err) {
		return {}, err
	}

	where_sql := build_delete_where_clause(filter, context.temp_allocator)
	ext_where: string
	if len(where_sql) == 0 {
		ext_where = " WHERE storage_kind = 'dir' AND rel_path IS NOT NULL"
	} else {
		ext_where = fmt.tprintf(
			"%s AND storage_kind = 'dir' AND rel_path IS NOT NULL",
			where_sql,
		)
	}

	sel_sql := fmt.tprintf("SELECT rel_path FROM thumbnails%s;", ext_where)
	sel_stmt: lr_sqlite3.Stmt
	sel_stmt, err = lr_sqlite3.prepare(db, sel_sql)
	if !lr_sqlite3.ok(err) {
		if started {
			lr_sqlite3.rollback(db)
		}
		return {}, err
	}
	bind_delete_filter(&sel_stmt, filter)

	paths := make([dynamic]string, 0, allocator)
	for {
		sres: lr_sqlite3.Step_Result
		sres, err = lr_sqlite3.step(&sel_stmt)
		if sres == .Error {
			lr_sqlite3.finalize(&sel_stmt)
			for p in paths {
				delete(p, allocator)
			}
			delete(paths)
			if started {
				lr_sqlite3.rollback(db)
			}
			return {}, err
		}
		if sres == .Done {
			break
		}
		append(&paths, lr_sqlite3.column_text(&sel_stmt, 0, allocator))
	}
	lr_sqlite3.finalize(&sel_stmt)

	del_sql := fmt.tprintf("DELETE FROM thumbnails%s;", where_sql)
	del_stmt: lr_sqlite3.Stmt
	del_stmt, err = lr_sqlite3.prepare(db, del_sql)
	if !lr_sqlite3.ok(err) {
		for p in paths {
			delete(p, allocator)
		}
		delete(paths)
		if started {
			lr_sqlite3.rollback(db)
		}
		return {}, err
	}
	bind_delete_filter(&del_stmt, filter)
	_, err = lr_sqlite3.step(&del_stmt)
	lr_sqlite3.finalize(&del_stmt)
	if !lr_sqlite3.ok(err) {
		for p in paths {
			delete(p, allocator)
		}
		delete(paths)
		if started {
			lr_sqlite3.rollback(db)
		}
		return {}, err
	}

	deleted := u64(lr_sqlite3.changes(db))
	if started {
		if cm_err := lr_sqlite3.commit(db); !lr_sqlite3.ok(cm_err) {
			lr_sqlite3.rollback(db)
			for p in paths {
				delete(p, allocator)
			}
			delete(paths)
			return {}, cm_err
		}
	}
	return Thumb_Delete_Result{
		deleted_rows   = deleted,
		external_paths = paths[:],
	}, {}
}

thumb_load_all_existing :: proc(
	db: ^lr_sqlite3.DB,
	allocator := context.allocator,
) -> (
	rows: []Thumb_Existing_Row,
	err: lr_sqlite3.Error,
) {
	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(
		db,
		"SELECT sha256, max_size, format, storage_kind, rel_path FROM thumbnails;",
	)
	if !lr_sqlite3.ok(err) {
		return nil, err
	}
	defer lr_sqlite3.finalize(&stmt)

	out := make([dynamic]Thumb_Existing_Row, 0, allocator)
	for {
		res: lr_sqlite3.Step_Result
		res, err = lr_sqlite3.step(&stmt)
		if res == .Error {
			destroy_existing_rows(out[:], allocator)
			return nil, err
		}
		if res == .Done {
			break
		}
		f, _ := lr_thumb_core.parse_thumb_format(
			lr_sqlite3.column_text_view(&stmt, 2),
		)
		sk, _ := lr_thumb_core.parse_storage_kind(
			lr_sqlite3.column_text_view(&stmt, 3),
		)
		rp := ""
		if !lr_sqlite3.column_is_null(&stmt, 4) {
			rp = lr_sqlite3.column_text(&stmt, 4, allocator)
		}
		append(
			&out,
			Thumb_Existing_Row{
				sha256       = lr_sqlite3.column_text(&stmt, 0, allocator),
				max_size     = u32(lr_sqlite3.column_i64(&stmt, 1)),
				format       = f,
				storage_kind = sk,
				rel_path     = rp,
			},
		)
	}
	return out[:], {}
}

thumb_list_all_external_paths :: proc(
	db: ^lr_sqlite3.DB,
	allocator := context.allocator,
) -> (
	paths: []string,
	err: lr_sqlite3.Error,
) {
	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(
		db,
		"SELECT rel_path FROM thumbnails WHERE storage_kind = 'dir' AND rel_path IS NOT NULL;",
	)
	if !lr_sqlite3.ok(err) {
		return nil, err
	}
	defer lr_sqlite3.finalize(&stmt)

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

thumb_collect_stats :: proc(
	db: ^lr_sqlite3.DB,
	allocator := context.allocator,
) -> (
	rows: []Thumb_Stats_Row,
	err: lr_sqlite3.Error,
) {
	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(
		db,
		`SELECT max_size, format, storage_kind, COUNT(*), COALESCE(SUM(byte_size), 0)
		FROM thumbnails
		GROUP BY max_size, format, storage_kind
		ORDER BY max_size ASC, format ASC, storage_kind ASC;`,
	)
	if !lr_sqlite3.ok(err) {
		return nil, err
	}
	defer lr_sqlite3.finalize(&stmt)

	out := make([dynamic]Thumb_Stats_Row, 0, allocator)
	for {
		res: lr_sqlite3.Step_Result
		res, err = lr_sqlite3.step(&stmt)
		if res == .Error {
			delete(out)
			return nil, err
		}
		if res == .Done {
			break
		}
		f, _ := lr_thumb_core.parse_thumb_format(
			lr_sqlite3.column_text_view(&stmt, 1),
		)
		sk, _ := lr_thumb_core.parse_storage_kind(
			lr_sqlite3.column_text_view(&stmt, 2),
		)
		append(
			&out,
			Thumb_Stats_Row{
				max_size     = u32(lr_sqlite3.column_i64(&stmt, 0)),
				format       = f,
				storage_kind = sk,
				count        = u64(lr_sqlite3.column_i64(&stmt, 3)),
				total_bytes  = u64(lr_sqlite3.column_i64(&stmt, 4)),
			},
		)
	}
	return out[:], {}
}

thumb_vacuum :: proc(db: ^lr_sqlite3.DB) -> lr_sqlite3.Error {
	return lr_sqlite3.exec(db, "VACUUM;")
}

thumb_find_best :: proc(
	db: ^lr_sqlite3.DB,
	query: lr_thumb_core.Thumb_Query,
	allocator := context.allocator,
) -> (
	rec: lr_thumb_core.Thumb_Record,
	found: bool,
	err: lr_sqlite3.Error,
) {
	if query.has_size && query.has_format {
		return thumb_get(
			db,
			lr_thumb_core.Thumb_Key{
				sha256   = query.sha256,
				max_size = query.max_size,
				format   = query.format,
			},
			allocator,
		)
	}

	b := strings.builder_make(0, 256, context.temp_allocator)
	strings.write_string(
		&b,
		`SELECT sha256, max_size, format, width, height, byte_size, quality,
			storage_kind, rel_path, data, created_at
		FROM thumbnails WHERE sha256 = ?`,
	)
	if query.has_size {
		strings.write_string(&b, " AND max_size = ?")
	}
	if query.has_format {
		strings.write_string(&b, " AND format = ?")
	}
	strings.write_byte(&b, ';')

	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(db, strings.to_string(b))
	if !lr_sqlite3.ok(err) {
		return {}, false, err
	}
	defer lr_sqlite3.finalize(&stmt)

	idx := 1
	_ = lr_sqlite3.bind_text(&stmt, idx, query.sha256)
	idx += 1
	if query.has_size {
		_ = lr_sqlite3.bind_i64(&stmt, idx, i64(query.max_size))
		idx += 1
	}
	if query.has_format {
		_ = lr_sqlite3.bind_text(
			&stmt,
			idx,
			lr_thumb_core.format_to_string(query.format),
		)
	}

	cands := make([dynamic]lr_thumb_core.Thumb_Record, 0, 4)
	defer {
		lr_thumb_core.destroy_thumb_records(cands[:])
	}

	for {
		res: lr_sqlite3.Step_Result
		res, err = lr_sqlite3.step(&stmt)
		if res == .Error {
			return {}, false, err
		}
		if res == .Done {
			break
		}
		append(&cands, read_thumb_record_row(&stmt))
	}

	if len(cands) == 0 {
		return {}, false, {}
	}
	target := query.max_size if query.has_size else lr_thumb_core.DEFAULT_THUMB_SIZE
	best_idx, ok := lr_thumb_core.pick_best_thumb_variant(cands[:], target)
	if !ok {
		return {}, false, {}
	}
	// Move best out so defer doesn't free it.
	best := cands[best_idx]
	cands[best_idx] = {}
	return best, true, {}
}

thumb_load_matching_hashes :: proc(
	db: ^lr_sqlite3.DB,
	has_size: bool,
	max_size: u32,
	has_format: bool,
	format: lr_thumb_core.Thumb_Format,
	allocator := context.allocator,
) -> (
	hashes: map[string]struct{},
	err: lr_sqlite3.Error,
) {
	b := strings.builder_make(0, 128, context.temp_allocator)
	strings.write_string(&b, "SELECT DISTINCT sha256 FROM thumbnails")
	first := true
	if has_size {
		strings.write_string(&b, " WHERE max_size = ?")
		first = false
	}
	if has_format {
		strings.write_string(&b, " WHERE format = ?" if first else " AND format = ?")
	}
	strings.write_byte(&b, ';')

	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(db, strings.to_string(b))
	if !lr_sqlite3.ok(err) {
		return nil, err
	}
	defer lr_sqlite3.finalize(&stmt)

	idx := 1
	if has_size {
		_ = lr_sqlite3.bind_i64(&stmt, idx, i64(max_size))
		idx += 1
	}
	if has_format {
		_ = lr_sqlite3.bind_text(
			&stmt,
			idx,
			lr_thumb_core.format_to_string(format),
		)
	}

	hashes = make(map[string]struct{}, 64, allocator)
	for {
		res: lr_sqlite3.Step_Result
		res, err = lr_sqlite3.step(&stmt)
		if res == .Error {
			for k in hashes {
				delete(k, allocator)
			}
			delete(hashes)
			return nil, err
		}
		if res == .Done {
			break
		}
		hashes[lr_sqlite3.column_text(&stmt, 0, allocator)] = {}
	}
	return hashes, {}
}
