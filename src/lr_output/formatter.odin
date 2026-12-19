package lr_output

import "core:fmt"
import "core:io"
import "core:os"
import "core:path/filepath"
import "../lr_model"

@(private)
open_output_stream :: proc(
	opts: Output_Options,
) -> (
	f: ^os.File,
	owned: bool,
	ok: bool,
) {
	if len(opts.output_path) == 0 {
		return os.stdout, false, true
	}
	parent := filepath.dir(opts.output_path)
	if len(parent) > 0 && parent != "." && !os.exists(parent) {
		if err := os.make_directory_all(parent); err != nil {
			fmt.eprintf(
				"Error: Failed to create output directory '%s': %v\n",
				parent,
				err,
			)
			return nil, false, false
		}
	}
	file, err := os.create(opts.output_path)
	if err != nil {
		fmt.eprintf(
			"Error: Failed to open output file '%s': %v\n",
			opts.output_path,
			err,
		)
		return nil, false, false
	}
	return file, true, true
}

@(private)
open_optional_thumb_exporter :: proc(
	opts: Output_Options,
	supports_thumbs: bool,
) -> (
	exp: Html_Thumb_Exporter,
	active: bool,
	ok: bool,
) {
	if !supports_thumbs || opts.format != .Html ||
	   len(opts.thumbs.thumbs_db_path) == 0 {
		return {}, false, true
	}
	e, emsg, eok := html_thumb_exporter_open(opts.thumbs, opts.output_path)
	if !eok {
		fmt.eprintf("Error: %s\n", emsg)
		delete(emsg)
		return {}, false, false
	}
	return e, true, true
}

output_roots :: proc(
	summaries: []lr_model.Root_Summary,
	opts: Output_Options,
) -> bool {
	f, owned, ok := open_output_stream(opts)
	if !ok {
		return false
	}
	defer if owned {
		os.close(f)
	}
	w := os.to_writer(f)
	switch opts.format {
	case .Csv:
		print_csv_roots(w, summaries)
	case .Html:
		print_html_roots(w, summaries)
	case .Console:
		print_console_roots(w, summaries, opts)
	}
	return true
}

output_entries :: proc(
	entries: []lr_model.Entry,
	opts: Output_Options,
) -> bool {
	exp, has_exp, tok := open_optional_thumb_exporter(opts, true)
	if !tok {
		return false
	}
	defer if has_exp {
		html_thumb_exporter_close(&exp)
	}
	exp_ptr: ^Html_Thumb_Exporter = &exp if has_exp else nil

	f, owned, ok := open_output_stream(opts)
	if !ok {
		return false
	}
	defer if owned {
		os.close(f)
	}
	w := os.to_writer(f)
	switch opts.format {
	case .Csv:
		print_csv_entries(w, entries)
	case .Html:
		print_html_entries(w, entries, opts, exp_ptr)
	case .Console:
		print_console_entries(w, entries, opts)
	}
	return true
}

output_duplicates :: proc(
	groups: []lr_model.Duplicate_Group,
	opts: Output_Options,
) -> bool {
	exp, has_exp, tok := open_optional_thumb_exporter(opts, true)
	if !tok {
		return false
	}
	defer if has_exp {
		html_thumb_exporter_close(&exp)
	}
	exp_ptr: ^Html_Thumb_Exporter = &exp if has_exp else nil

	f, owned, ok := open_output_stream(opts)
	if !ok {
		return false
	}
	defer if owned {
		os.close(f)
	}
	w := os.to_writer(f)
	switch opts.format {
	case .Csv:
		print_csv_duplicates(w, groups)
	case .Html:
		print_html_duplicates(w, groups, opts, exp_ptr)
	case .Console:
		print_console_duplicates(w, groups, opts)
	}
	return true
}

output_unique :: proc(
	entries: []lr_model.Entry,
	opts: Output_Options,
) -> bool {
	exp, has_exp, tok := open_optional_thumb_exporter(opts, true)
	if !tok {
		return false
	}
	defer if has_exp {
		html_thumb_exporter_close(&exp)
	}
	exp_ptr: ^Html_Thumb_Exporter = &exp if has_exp else nil

	f, owned, ok := open_output_stream(opts)
	if !ok {
		return false
	}
	defer if owned {
		os.close(f)
	}
	w := os.to_writer(f)
	switch opts.format {
	case .Csv:
		print_csv_unique(w, entries)
	case .Html:
		print_html_unique(w, entries, opts, exp_ptr)
	case .Console:
		print_console_unique(w, entries, opts)
	}
	return true
}
