package lr_thumb_cli

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "../lr_cliutil"
import "../lr_model"
import "../lr_platform"
import "../lr_sqlite3"
import "../lr_thumb_core"
import "../lr_thumb_db"

@(private)
GEN_FLUSH_BATCH_SIZE :: 16

@(private)
Gen_Task :: struct {
	candidate:    lr_thumb_db.Thumb_Candidate,
	needed_sizes: [dynamic]u32,
}

@(private)
Pending_Write :: struct {
	rec:           lr_thumb_core.Thumb_Record,
	old_ext_path:  string,
}

@(private)
Gen_Shared_State :: struct {
	db:               ^lr_sqlite3.DB,
	data_dir:         string,
	format:           lr_thumb_core.Thumb_Format,
	quality:          u32,
	storage_mode:     lr_thumb_core.Storage_Mode,
	inline_threshold: u64,
	has_ffprobe:      bool,
	no_progress:      bool,
	total_tasks:      int,
	existing_ext_map: map[string]string,

	mu:               sync.Mutex,
	pending:          [dynamic]Pending_Write,
	done_tasks:       int,
	generated:        u64,
	skipped_offline:  u64,
	skipped_stale:    u64,
	failed:           u64,
	failed_files:     [dynamic]string,
	db_err_occurred:  bool,
}

@(private)
make_key_str :: proc(
	sha256: string,
	max_size: u32,
	format: lr_thumb_core.Thumb_Format,
	allocator := context.allocator,
) -> string {
	return fmt.aprintf(
		"%s:%d:%s",
		sha256,
		max_size,
		lr_thumb_core.format_to_string(format),
		allocator = allocator,
	)
}

@(private)
flush_pending_locked :: proc(st: ^Gen_Shared_State) {
	if len(st.pending) == 0 {
		return
	}
	recs := make([]lr_thumb_core.Thumb_Record, len(st.pending))
	defer delete(recs)
	for pw, i in st.pending {
		recs[i] = pw.rec
	}

	err := lr_thumb_db.thumb_upsert_batch(st.db, recs)
	if !lr_sqlite3.ok(err) {
		fmt.eprintf(
			"Error writing thumbnail batch to DB: %s\n",
			lr_sqlite3.error_message(&err),
		)
		st.db_err_occurred = true
	} else {
		old_paths := make([dynamic]string, 0, len(st.pending), context.temp_allocator)
		for pw in st.pending {
			if len(pw.old_ext_path) > 0 && pw.old_ext_path != pw.rec.rel_path {
				append(&old_paths, pw.old_ext_path)
			}
		}
		if len(old_paths) > 0 {
			_ = lr_thumb_core.remove_external_rel_paths(
				st.data_dir,
				old_paths[:],
			)
		}
	}

	for &pw in st.pending {
		lr_thumb_core.destroy_thumb_record(&pw.rec)
		delete(pw.old_ext_path)
	}
	clear(&st.pending)
}

@(private)
Source_Status :: enum {
	Valid,
	Offline,
	Stale,
}

@(private)
find_valid_source :: proc(
	sources: []lr_thumb_db.Thumb_Source,
) -> (
	src: lr_thumb_db.Thumb_Source,
	status: Source_Status,
) {
	saw_existing := false
	for s in sources {
		fi, err := os.stat(s.disk_path, context.allocator)
		if err != nil {
			continue
		}
		is_reg := fi.type == .Regular
		sz := u64(fi.size) if fi.size > 0 else 0
		mt := time.to_unix_seconds(fi.modification_time)
		os.file_info_delete(fi, context.allocator)

		if !is_reg {
			continue
		}
		saw_existing = true
		if sz == s.size && mt == s.mtime {
			return s, .Valid
		}
	}
	if saw_existing {
		return {}, .Stale
	}
	return {}, .Offline
}

@(private)
Worker_Payload :: struct {
	st:   ^Gen_Shared_State,
	task: ^Gen_Task,
}

@(private)
process_generate_task_impl :: proc(p: ^Worker_Payload) {
	st := p.st
	task := p.task

	src, status := find_valid_source(task.candidate.sources[:])
	if status == .Offline {
		sync.mutex_lock(&st.mu)
		st.skipped_offline += u64(len(task.needed_sizes))
		st.done_tasks += 1
		if !st.no_progress &&
		   (st.done_tasks % 10 == 0 || st.done_tasks == st.total_tasks) {
			fmt.printf("Progress: %d/%d file(s)\n", st.done_tasks, st.total_tasks)
		}
		sync.mutex_unlock(&st.mu)
		return
	}
	if status == .Stale {
		sync.mutex_lock(&st.mu)
		st.skipped_stale += u64(len(task.needed_sizes))
		if len(task.candidate.sources) > 0 {
			s0 := task.candidate.sources[0]
			fmt.eprintf(
				"Warning: File '%s:/%s' changed on disk since last sync; skipping. Run 'listremo sync'.\n",
				s0.root_name,
				s0.rel_path,
			)
		}
		st.done_tasks += 1
		if !st.no_progress &&
		   (st.done_tasks % 10 == 0 || st.done_tasks == st.total_tasks) {
			fmt.printf("Progress: %d/%d file(s)\n", st.done_tasks, st.total_tasks)
		}
		sync.mutex_unlock(&st.mu)
		return
	}

	seek_secs: f64 = 0.0
	if src.is_video && st.has_ffprobe {
		dur := lr_thumb_core.probe_video_duration(src.disk_path)
		seek_secs = lr_thumb_core.compute_video_seek_seconds(dur)
	}

	for sz in task.needed_sizes {
		enc, emsg, ok := lr_thumb_core.encode_thumbnail(
			src.disk_path,
			src.is_video,
			sz,
			st.format,
			st.quality,
			seek_secs,
		)
		if !ok {
			sync.mutex_lock(&st.mu)
			st.failed += 1
			append(
				&st.failed_files,
				fmt.aprintf("%s:/%s (%s)", src.root_name, src.rel_path, emsg),
			)
			sync.mutex_unlock(&st.mu)
			delete(emsg)
			continue
		}

		use_dir := false
		switch st.storage_mode {
		case .Db:
			use_dir = false
		case .Dir:
			use_dir = true
		case .Mixed:
			use_dir = u64(len(enc.data)) > st.inline_threshold
		}

		rec := lr_thumb_core.Thumb_Record{
			sha256     = strings.clone(task.candidate.sha256),
			max_size   = sz,
			format     = st.format,
			width      = enc.width,
			height     = enc.height,
			byte_size  = u64(len(enc.data)),
			quality    = st.quality,
			created_at = time.to_unix_seconds(time.now()),
		}

		if use_dir {
			rel, rok := lr_thumb_core.build_thumb_rel_path(
				task.candidate.sha256,
				sz,
				st.format,
			)
			if !rok {
				delete(enc.data)
				lr_thumb_core.destroy_thumb_record(&rec)
				sync.mutex_lock(&st.mu)
				st.failed += 1
				append(
					&st.failed_files,
					fmt.aprintf("%s:/%s (invalid sha256)", src.root_name, src.rel_path),
				)
				sync.mutex_unlock(&st.mu)
				continue
			}
			full := lr_thumb_core.resolve_external_path(
				st.data_dir,
				rel,
				context.temp_allocator,
			)
			werr := lr_platform.write_file_atomic(full, enc.data)
			delete(enc.data)
			if werr != nil {
				delete(rel)
				lr_thumb_core.destroy_thumb_record(&rec)
				sync.mutex_lock(&st.mu)
				st.failed += 1
				append(
					&st.failed_files,
					fmt.aprintf("%s:/%s (%v)", src.root_name, src.rel_path, werr),
				)
				sync.mutex_unlock(&st.mu)
				continue
			}
			rec.storage_kind = .Dir
			rec.rel_path = rel
		} else {
			rec.storage_kind = .Db
			rec.data = enc.data
		}

		kstr := make_key_str(
			task.candidate.sha256,
			sz,
			st.format,
			context.temp_allocator,
		)

		sync.mutex_lock(&st.mu)
		old_ext := ""
		if prev_rel, had_prev := st.existing_ext_map[kstr]; had_prev {
			old_ext = strings.clone(prev_rel)
		}
		append(&st.pending, Pending_Write{rec = rec, old_ext_path = old_ext})
		st.generated += 1
		if len(st.pending) >= GEN_FLUSH_BATCH_SIZE {
			flush_pending_locked(st)
		}
		sync.mutex_unlock(&st.mu)
	}

	sync.mutex_lock(&st.mu)
	st.done_tasks += 1
	if !st.no_progress &&
	   (st.done_tasks % 10 == 0 || st.done_tasks == st.total_tasks) {
		fmt.printf("Progress: %d/%d file(s)\n", st.done_tasks, st.total_tasks)
	}
	sync.mutex_unlock(&st.mu)
}

@(private)
process_generate_task_worker :: proc(t: thread.Task) {
	defer free_all(context.temp_allocator)
	process_generate_task_impl((^Worker_Payload)(t.data))
}

handle_generate_command :: proc(
	ctx: ^Thumb_Cli_Context,
	args: []string,
) -> int {
	all_flag := false
	use_glob := false
	sizes := make([dynamic]u32)
	defer delete(sizes)
	has_sizes := false
	format := lr_thumb_core.Thumb_Format.Webp
	quality := lr_thumb_core.DEFAULT_THUMB_QUALITY
	storage_mode := lr_thumb_core.Storage_Mode.Mixed
	inline_threshold := lr_thumb_core.DEFAULT_INLINE_THRESHOLD
	backend := "auto"
	media_filter := lr_thumb_core.Media_Filter.All
	jobs: u32 = 1
	force := false
	dry_run := false
	no_progress := false
	targets := make([dynamic]string)
	defer delete(targets)

	cur := lr_cliutil.make_arg_cursor(args, 1)
	for lr_cliutil.cursor_has_more(&cur) {
		a := lr_cliutil.cursor_next(&cur)
		switch a {
		case "--all":
			all_flag = true
		case "--glob":
			use_glob = true
		case "--sizes":
			v, ok := lr_cliutil.cursor_next_value(&cur, a)
			if !ok {
				return 1
			}
			parsed, emsg, pok := lr_thumb_core.parse_size_list(v)
			if !pok {
				fmt.eprintf("Error: %s\n", emsg)
				delete(emsg)
				return 1
			}
			clear(&sizes)
			for sz in parsed {
				append(&sizes, sz)
			}
			delete(parsed)
			has_sizes = true
		case "--format":
			v, ok := lr_cliutil.cursor_next_value(&cur, a)
			if !ok {
				return 1
			}
			f, fok := lr_thumb_core.parse_thumb_format(v)
			if !fok {
				fmt.eprintf("Error: Invalid --format '%s'.\n", v)
				return 1
			}
			format = f
		case "--quality":
			v, ok := lr_cliutil.cursor_next_u32(&cur, a)
			if !ok {
				return 1
			}
			if v < 1 || v > 100 {
				fmt.eprintln("Error: --quality must be between 1 and 100.")
				return 1
			}
			quality = v
		case "--storage":
			v, ok := lr_cliutil.cursor_next_value(&cur, a)
			if !ok {
				return 1
			}
			m, mok := lr_thumb_core.parse_storage_mode(v)
			if !mok {
				fmt.eprintf(
					"Error: Invalid --storage '%s' (expected db, dir, mixed).\n",
					v,
				)
				return 1
			}
			storage_mode = m
		case "--inline-threshold":
			v, ok := lr_cliutil.cursor_next_u64(&cur, a)
			if !ok {
				return 1
			}
			inline_threshold = v
		case "--backend":
			v, ok := lr_cliutil.cursor_next_value(&cur, a)
			if !ok {
				return 1
			}
			lower := strings.to_lower(strings.trim_space(v), context.temp_allocator)
			if lower != "auto" && lower != "ffmpeg" {
				fmt.eprintf(
					"Error: Unsupported --backend '%s' (expected auto, ffmpeg).\n",
					v,
				)
				return 1
			}
			backend = lower
		case "--media":
			v, ok := lr_cliutil.cursor_next_value(&cur, a)
			if !ok {
				return 1
			}
			mf, mok := lr_thumb_core.parse_media_filter(v)
			if !mok {
				fmt.eprintf(
					"Error: Invalid --media '%s' (expected all, image, video).\n",
					v,
				)
				return 1
			}
			media_filter = mf
		case "-j", "--jobs":
			v, ok := lr_cliutil.cursor_next_u32(&cur, a)
			if !ok {
				return 1
			}
			if v > 1024 {
				fmt.eprintln("Error: --jobs must be between 0 and 1024.")
				return 1
			}
			jobs = v
		case "--force":
			force = true
		case "--dry-run":
			dry_run = true
		case "--no-progress":
			no_progress = true
		case:
			if strings.has_prefix(a, "-") {
				fmt.eprintf("Error: Unknown option '%s' for generate.\n", a)
				return 1
			}
			append(&targets, a)
		}
	}

	if !has_sizes {
		append(&sizes, lr_thumb_core.DEFAULT_THUMB_SIZE)
	}
	if len(targets) == 0 && !all_flag {
		fmt.eprintln(
			"Error: Specify at least one target or --all for generate.",
		)
		return 1
	}

	if !dry_run {
		if !lr_cliutil.require_writable(&ctx.db_ctx) {
			return 1
		}
		_ = backend
		if !lr_platform.is_executable_available("ffmpeg") {
			fmt.eprintln("Error: Required encoder 'ffmpeg' was not found on PATH.")
			return 1
		}
	}

	cat_db, cerr := lr_thumb_db.open_catalog_read_only(
		ctx.catalog_db_path,
		ctx.busy_timeout_ms,
	)
	if !lr_sqlite3.ok(cerr) {
		fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&cerr))
		return 1
	}
	defer lr_sqlite3.close(&cat_db)

	loaded, lerr := lr_thumb_db.load_media_candidates(
		&cat_db,
		targets[:],
		all_flag,
		use_glob,
		media_filter,
	)
	if !lr_sqlite3.ok(lerr) {
		fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&lerr))
		return 1
	}
	defer lr_thumb_db.destroy_load_candidates_result(&loaded)

	for w in loaded.offline_warnings {
		fmt.eprintln(w)
	}

	existing_rows, eerr := lr_thumb_db.thumb_load_all_existing(&ctx.db_ctx.db)
	if !lr_sqlite3.ok(eerr) {
		fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&eerr))
		return 1
	}
	defer lr_thumb_db.destroy_existing_rows(existing_rows)

	existing_valid := make(map[string]struct{}, len(existing_rows))
	defer {
		for k in existing_valid {
			delete(k)
		}
		delete(existing_valid)
	}
	existing_ext_map := make(map[string]string, len(existing_rows))
	defer {
		for k, v in existing_ext_map {
			delete(k)
			delete(v)
		}
		delete(existing_ext_map)
	}

	for r in existing_rows {
		k := make_key_str(r.sha256, r.max_size, r.format)
		if r.storage_kind == .Dir && len(r.rel_path) > 0 {
			existing_ext_map[strings.clone(k)] = strings.clone(r.rel_path)
			full := lr_thumb_core.resolve_external_path(
				ctx.data_dir,
				r.rel_path,
				context.temp_allocator,
			)
			if os.exists(full) {
				existing_valid[k] = {}
			} else {
				delete(k)
			}
		} else {
			existing_valid[k] = {}
		}
	}

	tasks := make([dynamic]Gen_Task, 0, len(loaded.candidates))
	defer {
		for &tk in tasks {
			delete(tk.needed_sizes)
		}
		delete(tasks)
	}

	skipped_existing: u64 = 0
	total_planned_thumbs: u64 = 0
	any_video := false

	for c in loaded.candidates {
		needed := make([dynamic]u32, 0, len(sizes))
		for sz in sizes {
			k := make_key_str(c.sha256, sz, format, context.temp_allocator)
			if !force && (k in existing_valid) {
				skipped_existing += 1
			} else {
				append(&needed, sz)
			}
		}
		if len(needed) == 0 {
			delete(needed)
			continue
		}
		total_planned_thumbs += u64(len(needed))
		for s in c.sources {
			if s.is_video {
				any_video = true
				break
			}
		}
		append(&tasks, Gen_Task{candidate = c, needed_sizes = needed})
	}

	if dry_run {
		paths := make([dynamic]string, 0, len(tasks))
		defer {
			for p in paths {
				delete(p)
			}
			delete(paths)
		}
		seen_p := make(map[string]struct{}, len(tasks), context.temp_allocator)
		for tk in tasks {
			if len(tk.candidate.sources) > 0 {
				s := tk.candidate.sources[0]
				label := fmt.aprintf("%s:/%s", s.root_name, s.rel_path)
				if !(label in seen_p) {
					seen_p[label] = {}
					append(&paths, label)
				} else {
					delete(label)
				}
			}
		}
		slice.sort_by(paths[:], proc(a, b: string) -> bool {
			return a < b
		})
		fmt.printf("Files to generate (%d):\n", len(paths))
		for p in paths {
			fmt.printf("  %s\n", p)
		}
		fmt.printf(
			"Dry-run summary: %d thumbnail(s) planned across %d file(s), %d skipped (existing).\n",
			total_planned_thumbs,
			len(tasks),
			skipped_existing,
		)
		return 1 if loaded.had_missing_target else 0
	}

	if len(tasks) == 0 {
		fmt.printf(
			"Generate summary: 0 generated, %d skipped (existing), 0 offline, 0 stale, 0 failed.\n",
			skipped_existing,
		)
		return 1 if loaded.had_missing_target else 0
	}

	has_ffprobe := false
	if any_video {
		has_ffprobe = lr_platform.is_executable_available("ffprobe")
		if !has_ffprobe {
			fmt.eprintln(
				"Warning: 'ffprobe' not found on PATH; video thumbnails will extract from 0.0s.",
			)
		}
	}

	start_tick := time.tick_now()
	st := Gen_Shared_State{
		db               = &ctx.db_ctx.db,
		data_dir         = ctx.data_dir,
		format           = format,
		quality          = quality,
		storage_mode     = storage_mode,
		inline_threshold = inline_threshold,
		has_ffprobe      = has_ffprobe,
		no_progress      = no_progress,
		total_tasks      = len(tasks),
		existing_ext_map = existing_ext_map,
	}
	defer {
		for &pw in st.pending {
			lr_thumb_core.destroy_thumb_record(&pw.rec)
			delete(pw.old_ext_path)
		}
		delete(st.pending)
		for f in st.failed_files {
			delete(f)
		}
		delete(st.failed_files)
	}

	cpu_cnt := os.get_processor_core_count()
	if cpu_cnt < 1 {
		cpu_cnt = 1
	}
	req_jobs := cpu_cnt if jobs == 0 else int(jobs)
	num_workers := max(1, min(req_jobs, len(tasks)))

	payloads := make([]Worker_Payload, len(tasks))
	defer delete(payloads)

	if num_workers == 1 {
		for &tk, idx in tasks {
			payloads[idx] = Worker_Payload{st = &st, task = &tk}
			process_generate_task_impl(&payloads[idx])
		}
	} else {
		pool: thread.Pool
		thread.pool_init(&pool, context.allocator, num_workers)
		defer thread.pool_destroy(&pool)
		for &tk, idx in tasks {
			payloads[idx] = Worker_Payload{st = &st, task = &tk}
			thread.pool_add_task(
				&pool,
				context.allocator,
				process_generate_task_worker,
				&payloads[idx],
			)
		}
		thread.pool_start(&pool)
		thread.pool_finish(&pool)
	}

	sync.mutex_lock(&st.mu)
	flush_pending_locked(&st)
	sync.mutex_unlock(&st.mu)

	elapsed_ms := i64(time.duration_milliseconds(time.tick_since(start_tick)))
	fmt.printf(
		"Generate summary: %d generated, %d skipped (existing), %d offline, %d stale, %d failed (%s).\n",
		st.generated,
		skipped_existing,
		st.skipped_offline,
		st.skipped_stale,
		st.failed,
		lr_model.format_duration(elapsed_ms, context.temp_allocator),
	)

	if len(st.failed_files) > 0 {
		slice.sort_by(st.failed_files[:], proc(a, b: string) -> bool {
			return a < b
		})
		fmt.eprintf("Failed files (%d):\n", len(st.failed_files))
		for f in st.failed_files {
			fmt.eprintf("  - %s\n", f)
		}
	}

	if st.failed > 0 || st.db_err_occurred || loaded.had_missing_target {
		return 1
	}
	return 0
}
