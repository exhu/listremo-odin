package lr_output

import "core:fmt"
import "core:io"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import "../lr_model"
import "../lr_platform"
import "../lr_sync"

@(private)
write_styled :: proc(w: io.Writer, styler: Styler, code: string, text: string) {
	if styler.enabled {
		io.write_string(w, "\x1b[")
		io.write_string(w, code)
		io.write_byte(w, 'm')
		io.write_string(w, text)
		io.write_string(w, "\x1b[0m")
	} else {
		io.write_string(w, text)
	}
}

@(private)
write_padded_left :: proc(
	w: io.Writer,
	styler: Styler,
	code: string,
	text: string,
	width: int,
) {
	padded := fmt.tprintf("%-*s", width, text)
	if len(code) > 0 {
		write_styled(w, styler, code, padded)
	} else {
		io.write_string(w, padded)
	}
}

@(private)
write_padded_right :: proc(
	w: io.Writer,
	styler: Styler,
	code: string,
	text: string,
	width: int,
) {
	padded := fmt.tprintf("%*s", width, text)
	if len(code) > 0 {
		write_styled(w, styler, code, padded)
	} else {
		io.write_string(w, padded)
	}
}

write_console_entry_path :: proc(
	w: io.Writer,
	e: lr_model.Entry,
	styler: Styler,
) {
	is_root_dot := e.rel_path == "." || len(e.rel_path) == 0
	if len(e.root_name) > 0 {
		write_styled(w, styler, ANSI_ROOT, e.root_name)
		if e.is_dir {
			if is_root_dot {
				write_styled(w, styler, ANSI_DIR, ":/")
			} else {
				io.write_string(w, ":/")
				dir_str := fmt.tprintf("%s/", e.rel_path)
				write_styled(w, styler, ANSI_DIR, dir_str)
			}
		} else {
			io.write_string(w, ":/")
			io.write_string(w, e.rel_path)
		}
	} else {
		if e.is_dir {
			if is_root_dot {
				write_styled(w, styler, ANSI_DIR, "/")
			} else {
				dir_str := fmt.tprintf("%s/", e.rel_path)
				write_styled(w, styler, ANSI_DIR, dir_str)
			}
		} else {
			io.write_string(w, e.rel_path)
		}
	}
}

print_console_roots :: proc(
	w: io.Writer,
	summaries: []lr_model.Root_Summary,
	opts: Output_Options,
) {
	if len(summaries) == 0 {
		io.write_string(w, "No storage roots registered.\n")
		return
	}
	st := opts.styler
	write_padded_left(w, st, ANSI_HEADER, "NAME", 18)
	io.write_byte(w, ' ')
	write_padded_left(w, st, ANSI_HEADER, "PATH", 25)
	io.write_byte(w, ' ')
	write_padded_left(w, st, ANSI_HEADER, "LAST SYNC", 19)
	io.write_byte(w, ' ')
	write_padded_right(w, st, ANSI_HEADER, "FILES", 8)
	io.write_byte(w, ' ')
	write_padded_right(w, st, ANSI_HEADER, "DIRS", 8)
	io.write_byte(w, ' ')
	write_padded_right(w, st, ANSI_HEADER, "SIZE", 12)
	io.write_byte(w, ' ')
	write_padded_right(w, st, ANSI_HEADER, "FREE SPACE", 12)
	io.write_byte(w, '\n')

	for s in summaries {
		last_sync := lr_model.format_last_sync(
			s.root.last_sync,
			s.root.has_last_sync,
			context.temp_allocator,
		)
		sz := lr_model.format_size_human(s.total_size, context.temp_allocator)
		fs := lr_model.format_free_space(
			s.root.free_space,
			s.root.has_free_space,
			context.temp_allocator,
		)
		files_str := fmt.tprintf("%d", s.file_count)
		dirs_str := fmt.tprintf("%d", s.dir_count)

		write_padded_left(w, st, ANSI_ROOT, s.root.name, 18)
		io.write_byte(w, ' ')
		write_padded_left(w, st, "", s.root.path, 25)
		io.write_byte(w, ' ')
		write_padded_left(w, st, ANSI_DATE, last_sync, 19)
		io.write_byte(w, ' ')
		write_padded_right(w, st, "", files_str, 8)
		io.write_byte(w, ' ')
		write_padded_right(w, st, "", dirs_str, 8)
		io.write_byte(w, ' ')
		write_padded_right(w, st, ANSI_SIZE, sz, 12)
		io.write_byte(w, ' ')
		write_padded_right(w, st, ANSI_SIZE, fs, 12)
		io.write_byte(w, '\n')
	}
}

print_console_entries :: proc(
	w: io.Writer,
	entries: []lr_model.Entry,
	opts: Output_Options,
) {
	if len(entries) == 0 {
		io.write_string(w, "No entries found.\n")
		return
	}
	st := opts.styler
	hash_col_w := 64 if opts.full_hash else 14

	write_padded_left(w, st, ANSI_HEADER, "TYPE", 4)
	io.write_byte(w, ' ')
	write_padded_left(w, st, ANSI_HEADER, "SIZE", 12)
	io.write_byte(w, ' ')
	write_padded_left(w, st, ANSI_HEADER, "MODIFIED", 19)
	io.write_byte(w, ' ')
	write_padded_left(w, st, ANSI_HEADER, "SHA256", hash_col_w)
	io.write_byte(w, ' ')
	write_styled(w, st, ANSI_HEADER, "PATH")
	io.write_byte(w, '\n')

	for e in entries {
		type_str := lr_model.format_entry_type(e.is_dir, false)
		type_code := ANSI_DIR if e.is_dir else ""
		sz := lr_model.format_size_human(e.size, context.temp_allocator)
		mt := lr_model.format_unix_time(e.mtime, context.temp_allocator)
		h := lr_model.format_hash(e.sha256, opts.full_hash)

		write_padded_left(w, st, type_code, type_str, 4)
		io.write_byte(w, ' ')
		write_padded_left(w, st, ANSI_SIZE, sz, 12)
		io.write_byte(w, ' ')
		write_padded_left(w, st, ANSI_DATE, mt, 19)
		io.write_byte(w, ' ')
		write_padded_left(w, st, ANSI_HASH, h, hash_col_w)
		io.write_byte(w, ' ')
		write_console_entry_path(w, e, st)
		io.write_byte(w, '\n')
	}
}

print_console_unique :: proc(
	w: io.Writer,
	entries: []lr_model.Entry,
	opts: Output_Options,
) {
	if len(entries) == 0 {
		io.write_string(w, "No unique entries found.\n")
		return
	}
	print_console_entries(w, entries, opts)
	fmt.wprintf(w, "\nTotal unique entries: %d\n", len(entries))
}

print_console_duplicates :: proc(
	w: io.Writer,
	groups: []lr_model.Duplicate_Group,
	opts: Output_Options,
) {
	if len(groups) == 0 {
		io.write_string(w, "No duplicate entries found.\n")
		return
	}
	st := opts.styler
	for g in groups {
		type_str := lr_model.format_entry_type(g.is_dir, false)
		h := lr_model.format_hash(g.sha256, opts.full_hash)
		sz := lr_model.format_size_human(g.size, context.temp_allocator)

		io.write_byte(w, '[')
		if g.is_dir {
			write_styled(w, st, ANSI_DIR, type_str)
		} else {
			io.write_string(w, type_str)
		}
		io.write_string(w, "] SHA256: ")
		write_styled(w, st, ANSI_HASH, h)
		io.write_string(w, " | Size: ")
		write_styled(w, st, ANSI_SIZE, sz)
		fmt.wprintf(w, " (%d copies)\n", len(g.entries))

		for e in g.entries {
			io.write_string(w, "  -> ")
			write_console_entry_path(w, e, st)
			io.write_byte(w, '\n')
		}
	}

	stats := lr_model.summarize_duplicates(groups)
	rec := lr_model.format_size_human(
		stats.duplicate_bytes,
		context.temp_allocator,
	)
	fmt.wprintf(
		w,
		"\nSummary: %d duplicate group(s), %d wasted copies (",
		stats.group_count,
		stats.duplicate_copies,
	)
	write_styled(w, st, ANSI_SIZE, rec)
	io.write_string(w, " recoverable)\n")
}

// ---------------------------------------------------------------------------
// Console Progress Reporter
// ---------------------------------------------------------------------------

Console_Progress_Reporter :: struct {
	w:             io.Writer,
	styler:        Styler,
	interval_ms:   u32,
	active:        bool,
	has_printed:   bool,
	last_phase:    lr_sync.Sync_Phase,
	last_tick:     time.Tick,
	last_line_len: int,
	fd:            i32,
}

progress_reporter_init :: proc(
	r: ^Console_Progress_Reporter,
	w: io.Writer,
	fd: i32,
	styler: Styler,
	interval_ms: u32 = 1000,
	enabled: bool = true,
) {
	r^ = Console_Progress_Reporter{
		w           = w,
		styler      = styler,
		interval_ms = interval_ms if interval_ms > 0 else 1000,
		active      = enabled && lr_platform.is_tty(fd),
		fd          = fd,
	}
}

truncate_path_left :: proc(
	raw_path: string,
	max_chars: int,
	allocator := context.allocator,
) -> string {
	if max_chars <= 0 {
		return strings.clone("", allocator)
	}
	rune_cnt := utf8.rune_count_in_string(raw_path)
	if rune_cnt <= max_chars {
		return strings.clone(raw_path, allocator)
	}
	keep := max_chars - 3 if max_chars > 3 else max_chars
	skip := rune_cnt - keep
	byte_start := 0
	seen := 0
	for _, byte_idx in raw_path {
		if seen == skip {
			byte_start = byte_idx
			break
		}
		seen += 1
	}
	if max_chars > 3 {
		return strings.concatenate({"...", raw_path[byte_start:]}, allocator)
	}
	return strings.clone(raw_path[byte_start:], allocator)
}

progress_reporter_update :: proc(
	r: ^Console_Progress_Reporter,
	p: lr_sync.Sync_Progress,
) {
	if !r.active {
		return
	}
	now := time.tick_now()
	phase_changed := !r.has_printed || p.phase != r.last_phase
	if !phase_changed {
		elapsed_ms := i64(time.duration_milliseconds(time.tick_diff(r.last_tick, now)))
		if elapsed_ms < i64(r.interval_ms) {
			return
		}
	}
	r.last_tick = now
	r.last_phase = p.phase
	r.has_printed = true

	visible_len := 0
	io.write_byte(r.w, '\r')

	if p.phase == .Saving {
		msg := "  Saving database entries..."
		write_styled(r.w, r.styler, ANSI_HEADER, msg)
		visible_len = len(msg)
	} else {
		tag := "[scan]" if p.phase == .Scanning else "[hash]"
		tag_code := ANSI_HEADER if p.phase == .Scanning else ANSI_SIZE
		sz := lr_model.format_size_human(p.total_bytes, context.temp_allocator)
		mid := fmt.tprintf(
			" %d files, %d dirs (%s) | ",
			p.file_count,
			p.dir_count,
			sz,
		)
		prefix_len := 2 + len(tag) + len(mid)
		term_w := lr_platform.get_terminal_width(r.fd)
		avail := term_w - prefix_len - 1
		if avail < 0 {
			avail = 0
		}

		path_str := p.current_path
		if p.phase == .Hashing && p.file_bytes_total > 0 {
			pct := (p.file_bytes_hashed * 100) / p.file_bytes_total
			if pct > 100 {
				pct = 100
			}
			path_str = fmt.tprintf("%s (%d%%)", p.current_path, pct)
		}
		trunc := truncate_path_left(path_str, avail, context.temp_allocator)

		io.write_string(r.w, "  ")
		write_styled(r.w, r.styler, tag_code, tag)
		io.write_string(r.w, mid)
		io.write_string(r.w, trunc)
		visible_len = prefix_len + utf8.rune_count_in_string(trunc)
	}

	if r.styler.enabled {
		io.write_string(r.w, "\x1b[K")
	} else if r.last_line_len > visible_len {
		for i := 0; i < r.last_line_len - visible_len; i += 1 {
			io.write_byte(r.w, ' ')
		}
	}
	r.last_line_len = visible_len
}

progress_reporter_clear :: proc(r: ^Console_Progress_Reporter) {
	if !r.active || !r.has_printed {
		return
	}
	if r.styler.enabled {
		io.write_string(r.w, "\r\x1b[K")
	} else {
		io.write_byte(r.w, '\r')
		for i := 0; i < r.last_line_len; i += 1 {
			io.write_byte(r.w, ' ')
		}
		io.write_byte(r.w, '\r')
	}
	r.has_printed = false
	r.last_line_len = 0
}
