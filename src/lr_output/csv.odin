package lr_output

import "core:fmt"
import "core:io"
import "core:strings"
import "../lr_model"

needs_csv_quoting :: proc(val: string) -> bool {
	for i := 0; i < len(val); i += 1 {
		switch val[i] {
		case ',', '"', '\n', '\r':
			return true
		}
	}
	return false
}

write_csv_field :: proc(w: io.Writer, val: string) {
	if !needs_csv_quoting(val) {
		io.write_string(w, val)
		return
	}
	io.write_byte(w, '"')
	for i := 0; i < len(val); i += 1 {
		if val[i] == '"' {
			io.write_string(w, `""`)
		} else {
			io.write_byte(w, val[i])
		}
	}
	io.write_byte(w, '"')
}

write_csv_full_path :: proc(w: io.Writer, e: lr_model.Entry) {
	fp := lr_model.entry_full_path(e, context.temp_allocator)
	write_csv_field(w, fp)
}

print_csv_roots :: proc(w: io.Writer, summaries: []lr_model.Root_Summary) {
	io.write_string(
		w,
		"name,path,last_sync,file_count,dir_count,total_size,free_space\n",
	)
	for s in summaries {
		write_csv_field(w, s.root.name)
		io.write_byte(w, ',')
		write_csv_field(w, s.root.path)
		io.write_byte(w, ',')
		if s.root.has_last_sync {
			ts := lr_model.format_iso8601(
				s.root.last_sync,
				context.temp_allocator,
			)
			io.write_string(w, ts)
		}
		fmt.wprintf(
			w,
			",%d,%d,%d,",
			s.file_count,
			s.dir_count,
			s.total_size,
		)
		if s.root.has_free_space {
			fmt.wprintf(w, "%d", s.root.free_space)
		}
		io.write_byte(w, '\n')
	}
}

print_csv_entries :: proc(w: io.Writer, entries: []lr_model.Entry) {
	io.write_string(w, "root,full_path,rel_path,type,size,mtime,sha256\n")
	for e in entries {
		write_csv_field(w, e.root_name)
		io.write_byte(w, ',')
		write_csv_full_path(w, e)
		io.write_byte(w, ',')
		write_csv_field(w, e.rel_path)
		io.write_byte(w, ',')
		io.write_string(w, lr_model.format_entry_type(e.is_dir, true))
		fmt.wprintf(w, ",%d,", e.size)
		io.write_string(
			w,
			lr_model.format_iso8601(e.mtime, context.temp_allocator),
		)
		io.write_byte(w, ',')
		io.write_string(w, e.sha256)
		io.write_byte(w, '\n')
	}
}

@(private)
write_csv_hash_entry_row :: proc(w: io.Writer, e: lr_model.Entry) {
	io.write_string(w, e.sha256)
	fmt.wprintf(w, ",%d,", e.size)
	io.write_string(w, lr_model.format_entry_type(e.is_dir, true))
	io.write_byte(w, ',')
	write_csv_field(w, e.root_name)
	io.write_byte(w, ',')
	write_csv_full_path(w, e)
	io.write_byte(w, ',')
	write_csv_field(w, e.rel_path)
	io.write_byte(w, ',')
	io.write_string(
		w,
		lr_model.format_iso8601(e.mtime, context.temp_allocator),
	)
	io.write_byte(w, '\n')
}

print_csv_duplicates :: proc(
	w: io.Writer,
	groups: []lr_model.Duplicate_Group,
) {
	io.write_string(w, "sha256,size,type,root,full_path,rel_path,mtime\n")
	for g in groups {
		for e in g.entries {
			write_csv_hash_entry_row(w, e)
		}
	}
}

print_csv_unique :: proc(w: io.Writer, entries: []lr_model.Entry) {
	io.write_string(w, "sha256,size,type,root,full_path,rel_path,mtime\n")
	for e in entries {
		write_csv_hash_entry_row(w, e)
	}
}
