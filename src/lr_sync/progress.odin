package lr_sync

import "core:fmt"
import "core:strings"

Sync_Phase :: enum {
	Scanning,
	Hashing,
	Saving,
}

Sync_Progress :: struct {
	phase:             Sync_Phase,
	current_path:      string,
	file_count:        u64,
	dir_count:         u64,
	total_bytes:       u64,
	file_bytes_hashed: u64,
	file_bytes_total:  u64,
}

Sync_Issue :: struct {
	path:    string,
	message: string,
	is_dir:  bool,
}

Progress_Callback :: #type proc(p: Sync_Progress, userdata: rawptr)
Issue_Callback :: #type proc(issue: Sync_Issue, userdata: rawptr)

describe_sync_issue :: proc(
	issue: Sync_Issue,
	allocator := context.allocator,
) -> string {
	kind := "directory" if issue.is_dir else "file"
	if len(issue.path) == 0 {
		return fmt.aprintf(
			"Failed to read %s: %s",
			kind,
			issue.message,
			allocator = allocator,
		)
	}
	return fmt.aprintf(
		"Failed to read %s '%s': %s",
		kind,
		issue.path,
		issue.message,
		allocator = allocator,
	)
}

destroy_sync_issue :: proc(
	issue: ^Sync_Issue,
	allocator := context.allocator,
) {
	delete(issue.path, allocator)
	delete(issue.message, allocator)
	issue.path = ""
	issue.message = ""
}

clone_sync_issue :: proc(
	path: string,
	message: string,
	is_dir: bool,
	allocator := context.allocator,
) -> Sync_Issue {
	return Sync_Issue{
		path    = strings.clone(path, allocator),
		message = strings.clone(message, allocator),
		is_dir  = is_dir,
	}
}
