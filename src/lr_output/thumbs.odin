package lr_output

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "../lr_model"
import "../lr_platform"
import "../lr_sqlite3"
import "../lr_thumb_core"
import "../lr_thumb_db"

Exported_Thumb :: struct {
	href:   string,
	width:  u32,
	height: u32,
	found:  bool,
}

Html_Thumb_Exporter :: struct {
	db:               lr_sqlite3.DB,
	opts:             Output_Thumb_Options,
	export_dir:       string,
	export_dir_href:  string,
	available_hashes: map[string]struct{},
	cache:            map[string]Exported_Thumb,
	warned_missing:   map[string]struct{},
	is_open:          bool,
}

resolve_html_thumb_dir :: proc(
	html_output_path: string,
	allocator := context.allocator,
) -> string {
	ext := filepath.ext(html_output_path)
	stem := html_output_path[:len(html_output_path) - len(ext)]
	return strings.concatenate({stem, "_img"}, allocator)
}

url_encode_component :: proc(
	s: string,
	allocator := context.allocator,
) -> string {
	b := strings.builder_make(0, len(s) + 8, allocator)
	hex_chars := "0123456789ABCDEF"
	for i := 0; i < len(s); i += 1 {
		c := s[i]
		unreserved := (c >= 'A' && c <= 'Z') ||
			(c >= 'a' && c <= 'z') ||
			(c >= '0' && c <= '9') ||
			c == '-' || c == '_' || c == '.' || c == '~'
		if unreserved {
			strings.write_byte(&b, c)
		} else {
			strings.write_byte(&b, '%')
			strings.write_byte(&b, hex_chars[(c >> 4) & 0xF])
			strings.write_byte(&b, hex_chars[c & 0xF])
		}
	}
	return strings.to_string(b)
}

html_thumb_exporter_open :: proc(
	opts: Output_Thumb_Options,
	html_output_path: string,
) -> (
	exp: Html_Thumb_Exporter,
	err_msg: string,
	ok: bool,
) {
	open_res, err := lr_thumb_db.open_thumbs_database_read_only(
		opts.thumbs_db_path,
		opts.busy_timeout_ms,
	)
	if !lr_sqlite3.ok(err) {
		return {}, strings.clone(lr_sqlite3.error_message(&err)), false
	}
	if open_res.db_schema_version != lr_thumb_db.THUMB_SCHEMA_VERSION {
		fmt.eprintf(
			"Warning: Thumbnails DB schema version (%d) differs from expected (%d).\n",
			open_res.db_schema_version,
			lr_thumb_db.THUMB_SCHEMA_VERSION,
		)
	}

	avail, aerr := lr_thumb_db.thumb_load_matching_hashes(
		&open_res.db,
		opts.has_size,
		opts.size,
		opts.has_format,
		opts.format,
	)
	if !lr_sqlite3.ok(aerr) {
		lr_sqlite3.close(&open_res.db)
		return {}, strings.clone(lr_sqlite3.error_message(&aerr)), false
	}

	exp_dir := resolve_html_thumb_dir(html_output_path)
	dir_href := url_encode_component(filepath.base(exp_dir))

	return Html_Thumb_Exporter{
		db               = open_res.db,
		opts             = opts,
		export_dir       = exp_dir,
		export_dir_href  = dir_href,
		available_hashes = avail,
		cache            = make(map[string]Exported_Thumb, 64),
		warned_missing   = make(map[string]struct{}, 8),
		is_open          = true,
	}, "", true
}

html_thumb_exporter_close :: proc(exp: ^Html_Thumb_Exporter) {
	if !exp.is_open {
		return
	}
	lr_sqlite3.close(&exp.db)
	delete(exp.export_dir)
	delete(exp.export_dir_href)
	for k in exp.available_hashes {
		delete(k)
	}
	delete(exp.available_hashes)
	for k, v in exp.cache {
		delete(k)
		delete(v.href)
	}
	delete(exp.cache)
	for k in exp.warned_missing {
		delete(k)
	}
	delete(exp.warned_missing)
	exp.is_open = false
}

html_thumb_try_export :: proc(
	exp: ^Html_Thumb_Exporter,
	sha256: string,
) -> (
	res: Exported_Thumb,
	ok: bool,
) {
	if exp == nil || !exp.is_open || len(sha256) == 0 ||
	   sha256 == lr_model.EMPTY_HASH {
		return {}, false
	}
	if cached, hit := exp.cache[sha256]; hit {
		return cached, cached.found
	}
	if !(sha256 in exp.available_hashes) {
		exp.cache[strings.clone(sha256)] = Exported_Thumb{found = false}
		return {}, false
	}

	rec, found, err := lr_thumb_db.thumb_find_best(
		&exp.db,
		lr_thumb_core.Thumb_Query{
			sha256     = sha256,
			max_size   = exp.opts.size,
			has_size   = exp.opts.has_size,
			format     = exp.opts.format,
			has_format = exp.opts.has_format,
		},
	)
	if !lr_sqlite3.ok(err) || !found {
		exp.cache[strings.clone(sha256)] = Exported_Thumb{found = false}
		return {}, false
	}
	defer lr_thumb_core.destroy_thumb_record(&rec)

	raw_bytes: []u8
	owned_ext := false
	defer if owned_ext {
		delete(raw_bytes)
	}

	if rec.storage_kind == .Db {
		raw_bytes = rec.data
	} else {
		ext_path := lr_thumb_core.resolve_external_path(
			exp.opts.data_dir,
			rec.rel_path,
			context.temp_allocator,
		)
		loaded, rerr := os.read_entire_file(ext_path, context.allocator)
		if rerr != nil || len(loaded) == 0 {
			delete(loaded)
			if !(sha256 in exp.warned_missing) {
				exp.warned_missing[strings.clone(sha256)] = {}
				fmt.eprintf(
					"Warning: External thumbnail file missing for '%s': %s\n",
					sha256,
					ext_path,
				)
			}
			exp.cache[strings.clone(sha256)] = Exported_Thumb{found = false}
			return {}, false
		}
		raw_bytes = loaded
		owned_ext = true
	}

	fname := fmt.tprintf(
		"%s.%s",
		sha256,
		lr_thumb_core.format_extension(rec.format),
	)
	dest_path, jerr := filepath.join({exp.export_dir, fname}, context.temp_allocator)
	if jerr != nil {
		exp.cache[strings.clone(sha256)] = Exported_Thumb{found = false}
		return {}, false
	}
	if werr := lr_platform.write_file_atomic(dest_path, raw_bytes); werr != nil {
		fmt.eprintf(
			"Warning: Failed to export thumbnail '%s': %v\n",
			dest_path,
			werr,
		)
		exp.cache[strings.clone(sha256)] = Exported_Thumb{found = false}
		return {}, false
	}

	exported := Exported_Thumb{
		href   = fmt.aprintf("%s/%s", exp.export_dir_href, fname),
		width  = rec.width,
		height = rec.height,
		found  = true,
	}
	exp.cache[strings.clone(sha256)] = exported
	return exported, true
}
