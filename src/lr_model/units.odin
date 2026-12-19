package lr_model

import "core:fmt"
import "core:strings"
import "core:sys/posix"

format_size_human :: proc(
	bytes: u64,
	allocator := context.allocator,
) -> string {
	if bytes < 1024 {
		return fmt.aprintf("%d B", bytes, allocator = allocator)
	}
	units := [?]string{"KiB", "MiB", "GiB", "TiB", "PiB"}
	val := f64(bytes) / 1024.0
	idx := 0
	for val >= 1024.0 && idx < len(units) - 1 {
		val /= 1024.0
		idx += 1
	}
	return fmt.aprintf("%.2f %s", val, units[idx], allocator = allocator)
}

format_hash :: proc(h: string, full_hash: bool) -> string {
	if full_hash || h == EMPTY_HASH || len(h) <= 12 {
		return h
	}
	return h[:12]
}

format_entry_type :: proc(is_dir: bool, short_form: bool = false) -> string {
	if short_form {
		return "D" if is_dir else "F"
	}
	return "DIR" if is_dir else "FILE"
}

@(private)
format_unix_time_sep :: proc(
	unix_ts: i64,
	sep: u8,
	allocator := context.allocator,
) -> string {
	t := posix.time_t(unix_ts)
	tm: posix.tm
	if posix.localtime_r(&t, &tm) == nil {
		return fmt.aprintf("1970-01-01%c00:00:00", sep, allocator = allocator)
	}
	return fmt.aprintf(
		"%04d-%02d-%02d%c%02d:%02d:%02d",
		int(tm.tm_year) + 1900,
		int(tm.tm_mon) + 1,
		int(tm.tm_mday),
		sep,
		int(tm.tm_hour),
		int(tm.tm_min),
		int(tm.tm_sec),
		allocator = allocator,
	)
}

format_unix_time :: proc(
	unix_ts: i64,
	allocator := context.allocator,
) -> string {
	return format_unix_time_sep(unix_ts, ' ', allocator)
}

format_last_sync :: proc(
	unix_ts: i64,
	has_last_sync: bool,
	allocator := context.allocator,
) -> string {
	if !has_last_sync {
		return strings.clone("never", allocator)
	}
	return format_unix_time(unix_ts, allocator)
}

format_iso8601 :: proc(
	unix_ts: i64,
	allocator := context.allocator,
) -> string {
	if unix_ts <= 0 {
		return strings.clone("", allocator)
	}
	return format_unix_time_sep(unix_ts, 'T', allocator)
}

format_free_space :: proc(
	bytes: u64,
	has_free_space: bool,
	allocator := context.allocator,
) -> string {
	if !has_free_space {
		return strings.clone("-", allocator)
	}
	return format_size_human(bytes, allocator)
}

format_duration :: proc(
	ms: i64,
	allocator := context.allocator,
) -> string {
	if ms < 1000 {
		return fmt.aprintf("%d ms", ms, allocator = allocator)
	}
	total_secs := f64(ms) / 1000.0
	if total_secs < 60.0 {
		return fmt.aprintf("%.2f s", total_secs, allocator = allocator)
	}
	whole_secs := ms / 1000
	mins := whole_secs / 60
	secs := whole_secs % 60
	if mins < 60 {
		return fmt.aprintf("%dm %02ds", mins, secs, allocator = allocator)
	}
	hours := mins / 60
	rem_mins := mins % 60
	return fmt.aprintf(
		"%dh %02dm %02ds",
		hours,
		rem_mins,
		secs,
		allocator = allocator,
	)
}
