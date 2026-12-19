package lr_cli

import "core:fmt"
import "core:strings"
import "../lr_cliutil"
import "../lr_db"
import "../lr_model"
import "../lr_output"
import "../lr_sqlite3"

@(private)
parse_entry_type :: proc(raw: string) -> (lr_model.Entry_Type, bool) {
	switch strings.to_lower(strings.trim_space(raw), context.temp_allocator) {
	case "all":
		return .All, true
	case "file":
		return .File, true
	case "dir":
		return .Dir, true
	}
	return .All, false
}

@(private)
parse_sort_field :: proc(raw: string) -> (lr_model.Sort_Field, bool) {
	switch strings.to_lower(strings.trim_space(raw), context.temp_allocator) {
	case "path":
		return .Path, true
	case "size":
		return .Size, true
	case "mtime":
		return .Mtime, true
	}
	return .Path, false
}

handle_list_command :: proc(
	ctx: ^lr_cliutil.Db_Context,
	args: []string,
	opts: lr_output.Output_Options,
) -> int {
	type_filter := lr_model.Entry_Type.All
	sort_by := lr_model.Sort_Field.Path
	use_glob := false
	hash_pattern := ""
	has_hash := false
	targets := make([dynamic]string, 0, 4)
	defer delete(targets)

	cur := lr_cliutil.make_arg_cursor(args, 1)
	for lr_cliutil.cursor_has_more(&cur) {
		a := lr_cliutil.cursor_next(&cur)
		switch a {
		case "--glob":
			use_glob = true
		case "--type":
			val, ok := lr_cliutil.cursor_next_value(&cur, "--type")
			if !ok {
				return 1
			}
			parsed, pok := parse_entry_type(val)
			if !pok {
				fmt.eprintf(
					"Error: Invalid --type '%s' (expected all, file, dir).\n",
					val,
				)
				return 1
			}
			type_filter = parsed
		case "--sort":
			val, ok := lr_cliutil.cursor_next_value(&cur, "--sort")
			if !ok {
				return 1
			}
			parsed, pok := parse_sort_field(val)
			if !pok {
				fmt.eprintf(
					"Error: Invalid --sort '%s' (expected path, size, mtime).\n",
					val,
				)
				return 1
			}
			sort_by = parsed
		case "--hash":
			val, ok := lr_cliutil.cursor_next_value(&cur, "--hash")
			if !ok {
				return 1
			}
			hash_pattern = val
			has_hash = true
		case:
			if strings.has_prefix(a, "-") {
				fmt.eprintf("Error: Unknown option '%s' for list.\n", a)
				return 1
			}
			if has_hash {
				fmt.eprintf(
					"Error: Unexpected argument '%s'. Target path must be passed before --hash.\n",
					a,
				)
				return 1
			}
			append(&targets, a)
		}
	}

	if len(targets) == 0 && !has_hash {
		fmt.eprintln(
			"Error: Usage: listremo list [<target>...] [--hash <pattern>] [--glob] [--type all|file|dir] [--sort path|size|mtime]",
		)
		return 1
	}
	if len(targets) == 0 {
		append(&targets, "")
	}

	specs, sok := resolve_target_specs(&ctx.db, targets[:], use_glob)
	if !sok {
		return 1
	}
	defer {
		for &s in specs {
			lr_model.destroy_target_spec(&s)
		}
		delete(specs)
	}

	if len(specs) == 1 {
		entries, err := lr_db.entry_list_by_pattern(
			&ctx.db,
			specs[0].root_name,
			lr_db.List_Entries_Filter{
				type_filter  = type_filter,
				subpath      = specs[0].subpath,
				has_subpath  = specs[0].has_subpath,
				use_glob     = use_glob,
				hash_pattern = hash_pattern,
				has_hash     = has_hash,
				sort_by      = sort_by,
			},
		)
		if !lr_sqlite3.ok(err) {
			fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&err))
			return 1
		}
		defer lr_model.destroy_entries(entries)
		return 0 if lr_output.output_entries(entries, opts) else 1
	}

	// Multiple targets: query each, deduplicate by entry.id, sort in memory.
	all_entries := make([dynamic]lr_model.Entry, 0, 64)
	seen_ids := make(map[i64]struct{}, 64, context.temp_allocator)
	defer lr_model.destroy_entries(all_entries[:])

	for spec in specs {
		batch, err := lr_db.entry_list_by_pattern(
			&ctx.db,
			spec.root_name,
			lr_db.List_Entries_Filter{
				type_filter  = type_filter,
				subpath      = spec.subpath,
				has_subpath  = spec.has_subpath,
				use_glob     = use_glob,
				hash_pattern = hash_pattern,
				has_hash     = has_hash,
				sort_by      = sort_by,
			},
		)
		if !lr_sqlite3.ok(err) {
			fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&err))
			return 1
		}
		for &e in batch {
			if e.id in seen_ids {
				lr_model.destroy_entry(&e)
				continue
			}
			seen_ids[e.id] = {}
			append(&all_entries, e)
		}
		delete(batch)
	}

	lr_model.sort_entries_in_place(all_entries[:], sort_by)
	return 0 if lr_output.output_entries(all_entries[:], opts) else 1
}

@(private)
parse_hash_query_args :: proc(
	args: []string,
	cmd_name: string,
) -> (
	type_filter: lr_model.Entry_Type,
	use_glob: bool,
	skip_empty: bool,
	targets: [dynamic]string,
	ok: bool,
) {
	type_filter = .File
	cur := lr_cliutil.make_arg_cursor(args, 1)
	for lr_cliutil.cursor_has_more(&cur) {
		a := lr_cliutil.cursor_next(&cur)
		switch a {
		case "--glob":
			use_glob = true
		case "--skip-empty":
			skip_empty = true
		case "--type":
			val, vok := lr_cliutil.cursor_next_value(&cur, "--type")
			if !vok {
				delete(targets)
				return .File, false, false, nil, false
			}
			parsed, pok := parse_entry_type(val)
			if !pok {
				fmt.eprintf(
					"Error: Invalid --type '%s' (expected all, file, dir).\n",
					val,
				)
				delete(targets)
				return .File, false, false, nil, false
			}
			type_filter = parsed
		case:
			if strings.has_prefix(a, "-") {
				fmt.eprintf("Error: Unknown option '%s' for %s.\n", a, cmd_name)
				delete(targets)
				return .File, false, false, nil, false
			}
			append(&targets, a)
		}
	}
	return type_filter, use_glob, skip_empty, targets, true
}

handle_duplicates_command :: proc(
	ctx: ^lr_cliutil.Db_Context,
	args: []string,
	opts: lr_output.Output_Options,
) -> int {
	type_filter, use_glob, skip_empty, targets, ok := parse_hash_query_args(
		args,
		"duplicates",
	)
	if !ok {
		return 1
	}
	defer delete(targets)

	specs: []lr_model.Target_Spec
	if len(targets) > 0 {
		sok: bool
		specs, sok = resolve_target_specs(&ctx.db, targets[:], use_glob)
		if !sok {
			return 1
		}
	}
	defer {
		for &s in specs {
			lr_model.destroy_target_spec(&s)
		}
		delete(specs)
	}

	raw, err := lr_db.entry_list_duplicates(
		&ctx.db,
		lr_db.Hash_Query_Filter{
			targets     = specs,
			type_filter = type_filter,
			skip_empty  = skip_empty,
			use_glob    = use_glob,
		},
	)
	if !lr_sqlite3.ok(err) {
		fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&err))
		return 1
	}
	defer lr_model.destroy_entries(raw)

	groups := lr_model.group_duplicates(raw)
	defer delete(groups)
	return 0 if lr_output.output_duplicates(groups, opts) else 1
}

handle_unique_command :: proc(
	ctx: ^lr_cliutil.Db_Context,
	args: []string,
	opts: lr_output.Output_Options,
) -> int {
	type_filter, use_glob, skip_empty, targets, ok := parse_hash_query_args(
		args,
		"unique",
	)
	if !ok {
		return 1
	}
	defer delete(targets)

	specs: []lr_model.Target_Spec
	if len(targets) > 0 {
		sok: bool
		specs, sok = resolve_target_specs(&ctx.db, targets[:], use_glob)
		if !sok {
			return 1
		}
	}
	defer {
		for &s in specs {
			lr_model.destroy_target_spec(&s)
		}
		delete(specs)
	}

	entries, err := lr_db.entry_list_unique(
		&ctx.db,
		lr_db.Hash_Query_Filter{
			targets     = specs,
			type_filter = type_filter,
			skip_empty  = skip_empty,
			use_glob    = use_glob,
		},
	)
	if !lr_sqlite3.ok(err) {
		fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&err))
		return 1
	}
	defer lr_model.destroy_entries(entries)
	return 0 if lr_output.output_unique(entries, opts) else 1
}
