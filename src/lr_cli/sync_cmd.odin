package lr_cli

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "core:time"
import "../lr_cliutil"
import "../lr_db"
import "../lr_model"
import "../lr_output"
import "../lr_platform"
import "../lr_sqlite3"
import "../lr_sync"

@(private)
Sync_Cmd_Flags :: struct {
	all_flag:          bool,
	dry_run:           bool,
	no_backup:         bool,
	force:             bool,
	force_hash:        bool,
	no_progress:       bool,
	break_lock:        bool,
	jobs:              u32,
	has_jobs:          bool,
	progress_interval: u32,
	target_pattern:    string,
}

@(private)
Progress_Bridge :: struct {
	reporter: ^lr_output.Console_Progress_Reporter,
	out_mu:   ^sync.Mutex,
}

@(private)
on_sync_progress :: proc(p: lr_sync.Sync_Progress, userdata: rawptr) {
	br := (^Progress_Bridge)(userdata)
	if br != nil && br.reporter != nil {
		lr_output.progress_reporter_update(br.reporter, p)
	}
}

@(private)
on_sync_issue :: proc(issue: lr_sync.Sync_Issue, userdata: rawptr) {
	br := (^Progress_Bridge)(userdata)
	if br != nil && br.out_mu != nil {
		sync.mutex_lock(br.out_mu)
		defer sync.mutex_unlock(br.out_mu)
		if br.reporter != nil {
			lr_output.progress_reporter_clear(br.reporter)
		}
		desc := lr_sync.describe_sync_issue(issue, context.temp_allocator)
		fmt.eprintf("Warning: %s\n", desc)
		return
	}
	if br != nil && br.reporter != nil {
		lr_output.progress_reporter_clear(br.reporter)
	}
	desc := lr_sync.describe_sync_issue(issue, context.temp_allocator)
	fmt.eprintf("Warning: %s\n", desc)
}

@(private)
print_path_section :: proc(
	opts: lr_output.Output_Options,
	label: string,
	paths: []string,
	always_show: bool = false,
) {
	if !always_show && len(paths) == 0 {
		return
	}
	lr_output.info(opts, fmt.tprintf("  %s (%d):", label, len(paths)))
	for p in paths {
		lr_output.info(opts, fmt.tprintf("    %s", p))
	}
}

@(private)
acquire_root_lock_with_policy :: proc(
	db: ^lr_sqlite3.DB,
	root: lr_model.Root,
	break_lock: bool,
	local_host: string,
	pid: i32,
	out_mu: ^sync.Mutex,
) -> bool {
	req := lr_db.Lock_Request{
		root_id    = root.id,
		pid        = pid,
		hostname   = local_host,
		started_at = time.to_unix_seconds(time.now()),
	}

	if break_lock {
		_, _ = lr_db.break_sync_lock(db, root.id)
	}

	acq, existing, err := lr_db.acquire_sync_lock(db, req)
	if !lr_sqlite3.ok(err) {
		if out_mu != nil {
			sync.mutex_lock(out_mu)
			defer sync.mutex_unlock(out_mu)
		}
		fmt.eprintf(
			"Error: Failed to acquire sync lock for '%s': %s\n",
			root.name,
			lr_sqlite3.error_message(&err),
		)
		return false
	}
	if acq {
		return true
	}
	defer lr_db.destroy_sync_lock_info(&existing)

	if existing.hostname == local_host && !lr_platform.is_pid_alive(existing.pid) {
		if out_mu != nil {
			sync.mutex_lock(out_mu)
		}
		fmt.eprintf(
			"Warning: Breaking stale sync lock for '%s' (dead PID %d on %s).\n",
			root.name,
			existing.pid,
			existing.hostname,
		)
		if out_mu != nil {
			sync.mutex_unlock(out_mu)
		}
		_, _ = lr_db.break_sync_lock(db, root.id)
		acq2, ex2, err2 := lr_db.acquire_sync_lock(db, req)
		lr_db.destroy_sync_lock_info(&ex2)
		if lr_sqlite3.ok(err2) && acq2 {
			return true
		}
	}

	if out_mu != nil {
		sync.mutex_lock(out_mu)
		defer sync.mutex_unlock(out_mu)
	}
	ts := lr_model.format_unix_time(existing.started_at, context.temp_allocator)
	fmt.eprintf(
		"Error: Root '%s' is locked by PID %d on host '%s' (since %s). Use --break-lock to override.\n",
		root.name,
		existing.pid,
		existing.hostname,
		ts,
	)
	return false
}

@(private)
sync_single_root :: proc(
	db: ^lr_sqlite3.DB,
	root: lr_model.Root,
	flags: Sync_Cmd_Flags,
	opts: lr_output.Output_Options,
	enable_progress: bool,
	out_mu: ^sync.Mutex,
) -> bool {
	local_host := lr_platform.get_local_hostname()
	defer delete(local_host)
	pid := lr_platform.get_pid()

	locked := false
	if !flags.dry_run {
		if !acquire_root_lock_with_policy(
			db,
			root,
			flags.break_lock,
			local_host,
			pid,
			out_mu,
		) {
			return false
		}
		locked = true
	}
	defer if locked {
		_, _ = lr_db.release_sync_lock(db, root.id, pid, local_host)
	}

	verb := "Dry-run syncing" if flags.dry_run else "Syncing"
	if out_mu != nil {
		sync.mutex_lock(out_mu)
		lr_output.info(opts, fmt.tprintf("%s root '%s' (%s)...", verb, root.name, root.path))
		sync.mutex_unlock(out_mu)
	} else {
		lr_output.info(opts, fmt.tprintf("%s root '%s' (%s)...", verb, root.name, root.path))
	}

	reporter: lr_output.Console_Progress_Reporter
	rep_ptr: ^lr_output.Console_Progress_Reporter = nil
	if enable_progress && !flags.no_progress && opts.format == .Console {
		lr_output.progress_reporter_init(
			&reporter,
			os.to_writer(os.stdout),
			i32(posix.STDOUT_FILENO),
			opts.styler,
			flags.progress_interval,
			true,
		)
		rep_ptr = &reporter
	}
	bridge := Progress_Bridge{reporter = rep_ptr, out_mu = out_mu}

	stats, emsg, ok := lr_sync.sync_root(
		db,
		root,
		lr_sync.Sync_Options{
			dry_run       = flags.dry_run,
			force         = flags.force,
			force_hash    = flags.force_hash,
			on_progress   = on_sync_progress if rep_ptr != nil else nil,
			on_issue      = on_sync_issue,
			callback_data = &bridge,
		},
	)
	defer lr_sync.destroy_sync_stats(&stats)
	defer delete(emsg)

	if rep_ptr != nil {
		lr_output.progress_reporter_clear(rep_ptr)
	}

	if out_mu != nil {
		sync.mutex_lock(out_mu)
		defer sync.mutex_unlock(out_mu)
	}

	if !ok {
		fmt.eprintf("Error syncing root '%s': %s\n", root.name, emsg)
		return false
	}

	lr_output.info(
		opts,
		fmt.tprintf(
			"  Done: %d files, %d dirs, %d reused hashes.",
			stats.file_count,
			stats.dir_count,
			stats.reused_hashes,
		),
	)
	print_path_section(opts, "Added", stats.added_paths[:])
	print_path_section(opts, "Modified", stats.modified_paths[:])
	print_path_section(
		opts,
		"Hash mismatch (same size/mtime)",
		stats.hash_mismatch_paths[:],
	)
	print_path_section(
		opts,
		"Metadata only (hash unchanged)",
		stats.metadata_paths[:],
	)
	print_path_section(opts, "Removed", stats.removed_paths[:])
	if flags.dry_run {
		print_path_section(opts, "Paths to sync", stats.synced_paths[:], true)
	}
	print_path_section(opts, "Ignored", stats.ignored_paths[:])

	if len(stats.errors) > 0 {
		fmt.eprintf("  Completed with %d error(s):\n", len(stats.errors))
		for issue in stats.errors {
			desc := lr_sync.describe_sync_issue(issue, context.temp_allocator)
			fmt.eprintf("    - %s\n", desc)
		}
		return false
	}
	return true
}

@(private)
Parallel_Sync_Task :: struct {
	db_path:         string,
	busy_timeout_ms: u32,
	root:            lr_model.Root,
	flags:           Sync_Cmd_Flags,
	opts:            lr_output.Output_Options,
	out_mu:          ^sync.Mutex,
	had_failure:     ^i32,
}

@(private)
parallel_sync_worker :: proc(t: thread.Task) {
	task := (^Parallel_Sync_Task)(t.data)
	defer free_all(context.temp_allocator)

	wdb, err := lr_db.open_worker_database(task.db_path, task.busy_timeout_ms)
	if !lr_sqlite3.ok(err) {
		sync.mutex_lock(task.out_mu)
		fmt.eprintf(
			"Error opening worker DB for '%s': %s\n",
			task.root.name,
			lr_sqlite3.error_message(&err),
		)
		sync.mutex_unlock(task.out_mu)
		sync.atomic_store(task.had_failure, 1)
		return
	}
	defer lr_sqlite3.close(&wdb)

	if !sync_single_root(&wdb, task.root, task.flags, task.opts, false, task.out_mu) {
		sync.atomic_store(task.had_failure, 1)
	}
}

handle_sync_command :: proc(
	ctx: ^lr_cliutil.Db_Context,
	args: []string,
	opts: lr_output.Output_Options,
) -> int {
	flags := Sync_Cmd_Flags{
		jobs              = 1,
		progress_interval = 1000,
	}

	cur := lr_cliutil.make_arg_cursor(args, 1)
	for lr_cliutil.cursor_has_more(&cur) {
		a := lr_cliutil.cursor_next(&cur)
		switch a {
		case "--all":
			flags.all_flag = true
		case "--dry-run":
			flags.dry_run = true
		case "--no-backup":
			flags.no_backup = true
		case "--force":
			flags.force = true
		case "--force-hash":
			flags.force_hash = true
		case "--no-progress":
			flags.no_progress = true
		case "--break-lock":
			flags.break_lock = true
		case "-j", "--jobs":
			v, ok := lr_cliutil.cursor_next_u32(&cur, a)
			if !ok {
				return 1
			}
			flags.jobs = v
			flags.has_jobs = true
		case "--progress-interval":
			v, ok := lr_cliutil.cursor_next_u32(&cur, a)
			if !ok {
				return 1
			}
			if v == 0 {
				fmt.eprintln("Error: --progress-interval must be greater than 0.")
				return 1
			}
			flags.progress_interval = v
		case:
			if strings.has_prefix(a, "-") {
				fmt.eprintf("Error: Unknown option '%s' for sync.\n", a)
				return 1
			}
			if len(flags.target_pattern) > 0 {
				fmt.eprintf(
					"Error: Unexpected extra argument '%s' for sync.\n",
					a,
				)
				return 1
			}
			flags.target_pattern = a
		}
	}

	if !flags.dry_run {
		if !lr_cliutil.require_writable(ctx) {
			return 1
		}
	}

	if flags.has_jobs && !flags.all_flag {
		fmt.eprintln("Warning: -j/--jobs has no effect without --all.")
	}

	if !flags.all_flag && len(flags.target_pattern) == 0 {
		fmt.eprintln(
			"Error: Usage: listremo sync <name|pattern> [options] OR listremo sync --all [pattern] [options]",
		)
		return 1
	}

	to_sync: []lr_model.Root
	if !flags.all_flag {
		matched, rok := resolve_roots(&ctx.db, flags.target_pattern, false)
		if !rok {
			return 1
		}
		if len(matched) > 1 {
			names := make([dynamic]string, 0, len(matched), context.temp_allocator)
			for r in matched {
				append(&names, r.name)
			}
			fmt.eprintf(
				"Error: Pattern '%s' matched multiple roots (%s). Use --all to sync multiple roots.\n",
				flags.target_pattern,
				strings.join(names[:], ", ", context.temp_allocator),
			)
			lr_model.destroy_roots(matched)
			return 1
		}
		to_sync = matched
	} else if len(flags.target_pattern) == 0 {
		matched, err := lr_db.root_find_by_pattern(&ctx.db, "%")
		if !lr_sqlite3.ok(err) {
			fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&err))
			return 1
		}
		if len(matched) == 0 {
			lr_model.destroy_roots(matched)
			return 0
		}
		to_sync = matched
	} else {
		matched, rok := resolve_roots(&ctx.db, flags.target_pattern, false)
		if !rok {
			return 1
		}
		to_sync = matched
	}
	defer lr_model.destroy_roots(to_sync)

	if !flags.dry_run {
		if !lr_cliutil.backup_if_requested(
			ctx,
			flags.no_backup,
			"Sync",
			opts.format == .Console,
		) {
			return 1
		}
	}

	start_tick := time.tick_now()
	had_failure: i32 = 0

	use_parallel := flags.all_flag &&
		flags.jobs != 1 &&
		len(to_sync) > 1 &&
		ctx.db_path != ":memory:"

	if use_parallel {
		cpu_cnt := os.get_processor_core_count()
		if cpu_cnt < 1 {
			cpu_cnt = 1
		}
		req_workers := cpu_cnt if flags.jobs == 0 else int(flags.jobs)
		num_workers := min(req_workers, len(to_sync))
		if num_workers < 1 {
			num_workers = 1
		}

		out_mu: sync.Mutex
		pool: thread.Pool
		thread.pool_init(&pool, context.allocator, num_workers)
		defer thread.pool_destroy(&pool)

		tasks := make([]Parallel_Sync_Task, len(to_sync))
		defer delete(tasks)

		for r, idx in to_sync {
			tasks[idx] = Parallel_Sync_Task{
				db_path         = ctx.db_path,
				busy_timeout_ms = ctx.busy_timeout_ms,
				root            = r,
				flags           = flags,
				opts            = opts,
				out_mu          = &out_mu,
				had_failure     = &had_failure,
			}
			thread.pool_add_task(
				&pool,
				context.allocator,
				parallel_sync_worker,
				&tasks[idx],
			)
		}
		thread.pool_start(&pool)
		thread.pool_finish(&pool)
	} else {
		for r in to_sync {
			if !sync_single_root(&ctx.db, r, flags, opts, true, nil) {
				had_failure = 1
			}
		}
	}

	if len(to_sync) > 0 {
		elapsed_ms := i64(time.duration_milliseconds(time.tick_since(start_tick)))
		dur := lr_model.format_duration(elapsed_ms, context.temp_allocator)
		lr_output.info(opts, fmt.tprintf("Total time: %s", dur))
	}

	return 1 if had_failure != 0 else 0
}
