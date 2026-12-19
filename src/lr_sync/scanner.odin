package lr_sync

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:time"
import "../lr_db"
import "../lr_model"
import "../lr_platform"
import "../lr_sqlite3"

DEFAULT_SYNC_BATCH_SIZE :: 1000

Sync_Options :: struct {
	dry_run:        bool,
	force:          bool,
	force_hash:     bool,
	batch_size:     int,
	on_progress:    Progress_Callback,
	on_issue:       Issue_Callback,
	callback_data:  rawptr,
}

Sync_Stats :: struct {
	file_count:          u64,
	dir_count:           u64,
	total_bytes:         u64,
	reused_hashes:       u64,
	added_paths:         [dynamic]string,
	modified_paths:      [dynamic]string,
	hash_mismatch_paths: [dynamic]string,
	metadata_paths:      [dynamic]string,
	removed_paths:       [dynamic]string,
	synced_paths:        [dynamic]string,
	ignored_paths:       [dynamic]string,
	errors:              [dynamic]Sync_Issue,
}

destroy_string_list :: proc(list: ^[dynamic]string) {
	for s in list {
		delete(s)
	}
	delete(list^)
}

destroy_sync_stats :: proc(stats: ^Sync_Stats) {
	destroy_string_list(&stats.added_paths)
	destroy_string_list(&stats.modified_paths)
	destroy_string_list(&stats.hash_mismatch_paths)
	destroy_string_list(&stats.metadata_paths)
	destroy_string_list(&stats.removed_paths)
	destroy_string_list(&stats.synced_paths)
	destroy_string_list(&stats.ignored_paths)
	for &e in stats.errors {
		destroy_sync_issue(&e)
	}
	delete(stats.errors)
}

is_disk_dir_empty :: proc(path: string) -> (empty: bool, err: os.Error) {
	f, oerr := os.open(path)
	if oerr != nil {
		return false, oerr
	}
	defer os.close(f)

	it := os.read_directory_iterator_create(f)
	defer os.read_directory_iterator_destroy(&it)

	for _ in os.read_directory_iterator(&it) {
		return false, nil
	}
	_, it_err := os.read_directory_iterator_error(&it)
	if it_err != nil {
		return false, it_err
	}
	return true, nil
}

validate_sync_preconditions :: proc(
	db: ^lr_sqlite3.DB,
	root: lr_model.Root,
	force: bool,
	allocator := context.allocator,
) -> (
	err_msg: string,
	ok: bool,
) {
	if !os.exists(root.path) {
		return fmt.aprintf(
			"Root directory '%s' does not exist.",
			root.path,
			allocator = allocator,
		), false
	}
	if !os.is_dir(root.path) {
		return fmt.aprintf(
			"Root path '%s' is not a directory.",
			root.path,
			allocator = allocator,
		), false
	}
	if !force {
		empty, eerr := is_disk_dir_empty(root.path)
		if eerr != nil {
			return fmt.aprintf(
				"Failed to inspect root directory '%s': %v",
				root.path,
				eerr,
				allocator = allocator,
			), false
		}
		if empty {
			has_entries, derr := lr_db.entry_has_cataloged(db, root.id)
			if !lr_sqlite3.ok(derr) {
				return fmt.aprintf(
					"Database error checking root entries: %s",
					lr_sqlite3.error_message(&derr),
					allocator = allocator,
				), false
			}
			if has_entries {
				return fmt.aprintf(
					"Root directory '%s' is empty on disk, but catalog has existing entries. Use --force to sync anyway.",
					root.path,
					allocator = allocator,
				), false
			}
		}
	}
	return "", true
}

@(private)
Scan_State :: struct {
	db:                ^lr_sqlite3.DB,
	root:              lr_model.Root,
	opts:              Sync_Options,
	hasher:            File_Hasher,
	cached_files:      map[string]lr_db.Cached_File_Entry,
	cached_dir_mtimes: map[string]i64,
	ignore_patterns:   []string,
	pending_batch:     [dynamic]lr_model.Entry,
	batch_size:        int,
	stats:             ^Sync_Stats,
	fatal_err:         string,
	has_fatal_err:     bool,
}

@(private)
Chunk_Userdata :: struct {
	state:    ^Scan_State,
	rel_path: string,
}

@(private)
on_hash_chunk :: proc(bytes_hashed: u64, file_size: u64, userdata: rawptr) {
	cu := (^Chunk_Userdata)(userdata)
	if cu.state.opts.on_progress != nil {
		cu.state.opts.on_progress(
			Sync_Progress{
				phase             = .Hashing,
				current_path      = cu.rel_path,
				file_count        = cu.state.stats.file_count,
				dir_count         = cu.state.stats.dir_count,
				total_bytes       = cu.state.stats.total_bytes,
				file_bytes_hashed = bytes_hashed,
				file_bytes_total  = file_size,
			},
			cu.state.opts.callback_data,
		)
	}
}

@(private)
flush_pending_batch :: proc(st: ^Scan_State) -> bool {
	if st.opts.dry_run || len(st.pending_batch) == 0 {
		return true
	}
	err := lr_db.entry_stage_batch(st.db, st.root.id, st.pending_batch[:])
	for &e in st.pending_batch {
		lr_model.destroy_entry(&e)
	}
	clear(&st.pending_batch)
	if !lr_sqlite3.ok(err) {
		st.fatal_err = strings.clone(lr_sqlite3.error_message(&err))
		st.has_fatal_err = true
		return false
	}
	return true
}

@(private)
stage_entry :: proc(st: ^Scan_State, e: lr_model.Entry) -> bool {
	if st.opts.dry_run {
		e_copy := e
		lr_model.destroy_entry(&e_copy)
		return true
	}
	append(&st.pending_batch, e)
	if len(st.pending_batch) >= st.batch_size {
		return flush_pending_batch(st)
	}
	return true
}

@(private)
record_issue :: proc(
	st: ^Scan_State,
	rel_path: string,
	message: string,
	is_dir: bool,
) {
	issue := clone_sync_issue(rel_path, message, is_dir)
	append(&st.stats.errors, issue)
	if st.opts.on_issue != nil {
		st.opts.on_issue(issue, st.opts.callback_data)
	}
}

@(private)
emit_scan_progress :: proc(st: ^Scan_State, rel_path: string) {
	if st.opts.on_progress != nil {
		st.opts.on_progress(
			Sync_Progress{
				phase        = .Scanning,
				current_path = rel_path,
				file_count   = st.stats.file_count,
				dir_count    = st.stats.dir_count,
				total_bytes  = st.stats.total_bytes,
			},
			st.opts.callback_data,
		)
	}
}

@(private)
make_owned_entry :: proc(
	root_id: i64,
	rel_path: string,
	is_dir: bool,
	size: u64,
	mtime: i64,
	sha256: string,
) -> lr_model.Entry {
	parent, has_parent, name := lr_model.derive_entry_path(rel_path)
	return lr_model.Entry{
		root_id     = root_id,
		rel_path    = strings.clone(rel_path),
		parent_path = strings.clone(parent) if has_parent else "",
		has_parent  = has_parent,
		name        = strings.clone(name),
		is_dir      = is_dir,
		size        = size,
		mtime       = mtime,
		sha256      = strings.clone(sha256),
	}
}

@(private)
scan_dir :: proc(
	st: ^Scan_State,
	disk_path: string,
	rel_path: string,
	dir_mtime: i64,
) -> (
	dir_hash: string,
	dir_size: u64,
	ok: bool,
) {
	emit_scan_progress(st, rel_path)

	infos, rerr := os.read_all_directory_by_path(disk_path, context.allocator)
	if rerr != nil {
		msg := fmt.tprintf("%v", rerr)
		if rel_path == "." {
			st.fatal_err = fmt.aprintf(
				"Failed to read root directory '%s': %s",
				disk_path,
				msg,
			)
			st.has_fatal_err = true
			return "", 0, false
		}
		record_issue(st, rel_path, msg, true)
		return "", 0, false
	}
	defer os.file_info_slice_delete(infos, context.allocator)

	children := make([dynamic]Child_Record, 0, len(infos))
	defer {
		for c in children {
			delete(c.name)
			delete(c.sha256)
		}
		delete(children)
	}

	for info in infos {
		if st.has_fatal_err {
			return "", 0, false
		}
		if info.type == .Symlink {
			continue
		}
		if info.type != .Directory && info.type != .Regular {
			continue
		}

		is_dir := info.type == .Directory
		child_rel :=
			strings.clone(info.name) if rel_path == "." else
			strings.concatenate({rel_path, "/", info.name})
		defer delete(child_rel)

		if lr_model.matches_ignore_list(child_rel, is_dir, st.ignore_patterns) {
			if is_dir {
				append(&st.stats.ignored_paths, strings.concatenate({child_rel, "/"}))
			} else {
				append(&st.stats.ignored_paths, strings.clone(child_rel))
			}
			continue
		}

		child_disk, jerr := filepath.join({disk_path, info.name})
		if jerr != nil {
			record_issue(st, child_rel, fmt.tprintf("%v", jerr), is_dir)
			continue
		}
		defer delete(child_disk)

		child_mtime := time.to_unix_seconds(info.modification_time)

		if is_dir {
			sub_hash, sub_size, sub_ok := scan_dir(
				st,
				child_disk,
				child_rel,
				child_mtime,
			)
			if !sub_ok {
				continue
			}
			st.stats.dir_count += 1
			if st.opts.dry_run {
				cached_mt, has_cached_dir := st.cached_dir_mtimes[child_rel]
				if st.opts.force_hash || !has_cached_dir || cached_mt != child_mtime {
					append(
						&st.stats.synced_paths,
						strings.concatenate({child_rel, "/"}),
					)
				}
			}
			append(
				&children,
				Child_Record{
					name   = strings.clone(info.name),
					is_dir = true,
					size   = sub_size,
					sha256 = sub_hash, // takes ownership
				},
			)
		} else {
			file_size := u64(info.size) if info.size > 0 else 0
			cached, had_cached := st.cached_files[child_rel]
			meta_match := had_cached &&
				cached.size == file_size &&
				cached.mtime == child_mtime

			file_hash: string
			if st.opts.dry_run {
				if !st.opts.force_hash && meta_match {
					st.stats.reused_hashes += 1
				} else {
					append(&st.stats.synced_paths, strings.clone(child_rel))
				}
				if !had_cached {
					append(&st.stats.added_paths, strings.clone(child_rel))
				} else if !meta_match {
					append(&st.stats.modified_paths, strings.clone(child_rel))
				}
				file_hash = strings.clone(lr_model.EMPTY_HASH)
			} else if !st.opts.force_hash && meta_match {
				file_hash = strings.clone(cached.sha256)
				st.stats.reused_hashes += 1
			} else {
				cu := Chunk_Userdata{state = st, rel_path = child_rel}
				if st.opts.on_progress != nil {
					st.opts.on_progress(
						Sync_Progress{
							phase             = .Hashing,
							current_path      = child_rel,
							file_count        = st.stats.file_count,
							dir_count         = st.stats.dir_count,
							total_bytes       = st.stats.total_bytes,
							file_bytes_hashed = 0,
							file_bytes_total  = file_size,
						},
						st.opts.callback_data,
					)
				}
				h_str, herr := hash_file(
					&st.hasher,
					child_disk,
					file_size,
					on_hash_chunk,
					&cu,
				)
				if herr != nil {
					record_issue(st, child_rel, fmt.tprintf("%v", herr), false)
					// Remove from cached_files if present? Keep in cached_files?
					// Do not delete cached entry from map so it won't falsely look removed?
					// Wait: keep behavior simple - skip failed file.
					continue
				}
				file_hash = h_str

				if !had_cached {
					append(&st.stats.added_paths, strings.clone(child_rel))
				} else if meta_match {
					if file_hash != cached.sha256 {
						append(
							&st.stats.hash_mismatch_paths,
							strings.clone(child_rel),
						)
					}
				} else {
					if file_hash == cached.sha256 {
						append(
							&st.stats.metadata_paths,
							strings.clone(child_rel),
						)
					} else {
						append(
							&st.stats.modified_paths,
							strings.clone(child_rel),
						)
					}
				}
			}

			if had_cached {
				key, val := delete_key(&st.cached_files, child_rel)
				delete(key)
				delete(val.sha256)
			}

			st.stats.file_count += 1
			st.stats.total_bytes += file_size

			entry := make_owned_entry(
				st.root.id,
				child_rel,
				false,
				file_size,
				child_mtime,
				file_hash,
			)
			if !stage_entry(st, entry) {
				delete(file_hash)
				return "", 0, false
			}

			append(
				&children,
				Child_Record{
					name   = strings.clone(info.name),
					is_dir = false,
					size   = file_size,
					sha256 = file_hash, // takes ownership
				},
			)
		}
	}

	dir_res := hash_directory(children[:])
	entry := make_owned_entry(
		st.root.id,
		rel_path,
		true,
		dir_res.total_size,
		dir_mtime,
		dir_res.sha256,
	)
	if !stage_entry(st, entry) {
		delete(dir_res.sha256)
		return "", 0, false
	}

	return dir_res.sha256, dir_res.total_size, true
}

@(private)
sort_string_slice :: proc(s: []string) {
	slice.sort_by(s, proc(a, b: string) -> bool {
		return a < b
	})
}

sync_root :: proc(
	db: ^lr_sqlite3.DB,
	root: lr_model.Root,
	opts: Sync_Options,
) -> (
	stats: Sync_Stats,
	err_msg: string,
	ok: bool,
) {
	if pre_err, pre_ok := validate_sync_preconditions(db, root, opts.force);
	   !pre_ok {
		return {}, pre_err, false
	}

	root_fi, serr := os.stat(root.path, context.allocator)
	if serr != nil {
		return {}, fmt.aprintf(
			"Failed to stat root directory '%s': %v",
			root.path,
			serr,
		), false
	}
	root_mtime := time.to_unix_seconds(root_fi.modification_time)
	os.file_info_delete(root_fi, context.allocator)

	cached_files, ferr := lr_db.entry_get_file_map(db, root.id)
	if !lr_sqlite3.ok(ferr) {
		return {}, strings.clone(lr_sqlite3.error_message(&ferr)), false
	}
	defer lr_db.destroy_cached_file_entries_map(&cached_files)

	cached_dirs, derr := lr_db.entry_get_dir_mtimes_map(db, root.id)
	if !lr_sqlite3.ok(derr) {
		return {}, strings.clone(lr_sqlite3.error_message(&derr)), false
	}
	defer {
		for k in cached_dirs {
			delete(k)
		}
		delete(cached_dirs)
	}

	ignore_pats, ierr := lr_db.root_list_ignore_patterns(db, root.id)
	if !lr_sqlite3.ok(ierr) {
		return {}, strings.clone(lr_sqlite3.error_message(&ierr)), false
	}
	defer {
		for p in ignore_pats {
			delete(p)
		}
		delete(ignore_pats)
	}

	st := Scan_State{
		db                = db,
		root              = root,
		opts              = opts,
		cached_files      = cached_files,
		cached_dir_mtimes = cached_dirs,
		ignore_patterns   = ignore_pats,
		batch_size        = opts.batch_size if opts.batch_size > 0 else DEFAULT_SYNC_BATCH_SIZE,
		stats             = &stats,
	}
	file_hasher_init(&st.hasher)
	defer file_hasher_destroy(&st.hasher)
	defer {
		for &e in st.pending_batch {
			lr_model.destroy_entry(&e)
		}
		delete(st.pending_batch)
	}

	if !opts.dry_run {
		if st_err := lr_db.entry_ensure_staging_table(db);
		   !lr_sqlite3.ok(st_err) {
			return stats, strings.clone(lr_sqlite3.error_message(&st_err)), false
		}
		lr_db.entry_clear_staged(db, root.id)
	}

	root_hash, _, scan_ok := scan_dir(&st, root.path, ".", root_mtime)
	delete(root_hash)
	// Write back mutated map so defer cleans up remaining entries properly.
	cached_files = st.cached_files

	if !scan_ok || st.has_fatal_err {
		if !opts.dry_run {
			lr_db.entry_clear_staged(db, root.id)
		}
		msg := st.fatal_err if len(st.fatal_err) > 0 else strings.clone("Sync failed.")
		return stats, msg, false
	}

	// Remaining keys in cached_files were removed on disk.
	for k in st.cached_files {
		append(&stats.removed_paths, strings.clone(k))
	}

	sort_string_slice(stats.added_paths[:])
	sort_string_slice(stats.modified_paths[:])
	sort_string_slice(stats.hash_mismatch_paths[:])
	sort_string_slice(stats.metadata_paths[:])
	sort_string_slice(stats.removed_paths[:])
	sort_string_slice(stats.synced_paths[:])
	sort_string_slice(stats.ignored_paths[:])

	if !opts.dry_run {
		if !flush_pending_batch(&st) {
			lr_db.entry_clear_staged(db, root.id)
			return stats, st.fatal_err, false
		}
		if opts.on_progress != nil {
			opts.on_progress(
				Sync_Progress{
					phase       = .Saving,
					file_count  = stats.file_count,
					dir_count   = stats.dir_count,
					total_bytes = stats.total_bytes,
				},
				opts.callback_data,
			)
		}
		free_bytes, has_fs := lr_platform.get_device_free_space(root.path)
		now := time.to_unix_seconds(time.now())
		cm_err := lr_db.entry_commit_staged_sync(
			db,
			lr_db.Sync_Save_Params{
				root_id        = root.id,
				timestamp      = now,
				free_space     = free_bytes,
				has_free_space = has_fs,
			},
		)
		if !lr_sqlite3.ok(cm_err) {
			lr_db.entry_clear_staged(db, root.id)
			return stats, strings.clone(lr_sqlite3.error_message(&cm_err)), false
		}
	}

	return stats, "", true
}
