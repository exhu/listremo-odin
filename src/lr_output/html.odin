package lr_output

import "core:fmt"
import "core:io"
import "core:slice"
import "core:strings"
import "../lr_model"

escape_html :: proc(s: string, allocator := context.allocator) -> string {
	needs := false
	for i := 0; i < len(s); i += 1 {
		switch s[i] {
		case '&', '<', '>', '"', '\'':
			needs = true
		}
		if needs {
			break
		}
	}
	if !needs {
		return strings.clone(s, allocator)
	}
	b := strings.builder_make(0, len(s) + 16, allocator)
	for i := 0; i < len(s); i += 1 {
		switch s[i] {
		case '&':
			strings.write_string(&b, "&amp;")
		case '<':
			strings.write_string(&b, "&lt;")
		case '>':
			strings.write_string(&b, "&gt;")
		case '"':
			strings.write_string(&b, "&quot;")
		case '\'':
			strings.write_string(&b, "&#39;")
		case:
			strings.write_byte(&b, s[i])
		}
	}
	return strings.to_string(b)
}

@(private)
write_html_start :: proc(w: io.Writer, title: string) {
	esc_title := escape_html(title, context.temp_allocator)
	io.write_string(w, "<!DOCTYPE html>\n<html lang=\"en\">\n<head>\n")
	io.write_string(w, "<meta charset=\"UTF-8\">\n")
	io.write_string(
		w,
		"<meta name=\"viewport\" content=\"width=device-width, initial-scale=1.0\">\n",
	)
	fmt.wprintf(w, "<title>%s</title>\n<style>\n", esc_title)
	io.write_string(w, REPORT_CSS)
	io.write_string(w, "\n</style>\n</head>\n<body>\n<div class=\"container\">\n")
}

@(private)
write_html_end :: proc(w: io.Writer) {
	io.write_string(w, "</div>\n<script>\n")
	io.write_string(w, REPORT_JS)
	io.write_string(w, "\n</script>\n</body>\n</html>\n")
}

@(private)
write_page_header :: proc(
	w: io.Writer,
	heading: string,
	badge: string,
	with_tree_controls: bool,
) {
	esc_h := escape_html(heading, context.temp_allocator)
	esc_b := escape_html(badge, context.temp_allocator)
	fmt.wprintf(w, "<div class=\"header\">\n<h1 class=\"title\">%s</h1>\n", esc_h)
	if with_tree_controls {
		io.write_string(w, "<div class=\"toolbar\">\n")
		fmt.wprintf(w, "<span class=\"badge\">%s</span>\n", esc_b)
		io.write_string(
			w,
			"<button class=\"btn\" onclick=\"toggleAll(true)\">Expand All</button>\n",
		)
		io.write_string(
			w,
			"<button class=\"btn\" onclick=\"toggleAll(false)\">Collapse All</button>\n",
		)
		io.write_string(w, "</div>\n")
	} else {
		fmt.wprintf(w, "<span class=\"badge\">%s</span>\n", esc_b)
	}
	io.write_string(w, "</div>\n")
}

@(private)
write_thumb_html :: proc(
	w: io.Writer,
	t: Exported_Thumb,
	alt: string,
) {
	esc_href := escape_html(t.href, context.temp_allocator)
	esc_alt := escape_html(alt, context.temp_allocator)
	fmt.wprintf(
		w,
		`<a class="thumb-link" href="%s" target="_blank" rel="noopener"><img class="thumb-img" src="%s" alt="%s" loading="lazy"`,
		esc_href,
		esc_href,
		esc_alt,
	)
	if t.width > 0 && t.height > 0 {
		fmt.wprintf(w, ` width="%d" height="%d"`, t.width, t.height)
	}
	io.write_string(w, "></a>")
}

print_html_roots :: proc(w: io.Writer, summaries: []lr_model.Root_Summary) {
	write_html_start(w, "listremo - Roots")
	badge := fmt.tprintf("%d root(s)", len(summaries))
	write_page_header(w, "Storage Roots", badge, false)

	if len(summaries) == 0 {
		io.write_string(w, "<p class=\"empty\">No storage roots registered.</p>\n")
		write_html_end(w)
		return
	}

	io.write_string(w, "<table class=\"roots-table\">\n<thead><tr>\n")
	io.write_string(w, "<th>NAME</th><th>PATH</th><th>LAST SYNC</th>")
	io.write_string(
		w,
		"<th class=\"num\">FILES</th><th class=\"num\">DIRS</th><th class=\"num\">TOTAL SIZE</th><th class=\"num\">FREE SPACE</th>\n",
	)
	io.write_string(w, "</tr></thead>\n<tbody>\n")

	for s in summaries {
		name := escape_html(s.root.name, context.temp_allocator)
		path := escape_html(s.root.path, context.temp_allocator)
		ls := lr_model.format_last_sync(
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
		fmt.wprintf(
			w,
			"<tr><td><strong>%s</strong></td><td>%s</td><td>%s</td><td class=\"num\">%d</td><td class=\"num\">%d</td><td class=\"num\">%s</td><td class=\"num\">%s</td></tr>\n",
			name,
			path,
			ls,
			s.file_count,
			s.dir_count,
			sz,
			fs,
		)
	}
	io.write_string(w, "</tbody>\n</table>\n")
	write_html_end(w)
}

// ---------------------------------------------------------------------------
// Per-root HTML Tree Builder
// ---------------------------------------------------------------------------

@(private)
Html_Tree_Node :: struct {
	name:      string,
	has_entry: bool,
	entry:     lr_model.Entry,
	dirs:      map[string]^Html_Tree_Node,
	files:     [dynamic]lr_model.Entry,
}

@(private)
destroy_html_tree_node :: proc(node: ^Html_Tree_Node) {
	if node == nil {
		return
	}
	for _, child in node.dirs {
		destroy_html_tree_node(child)
	}
	delete(node.dirs)
	delete(node.files)
	free(node)
}

@(private)
get_or_create_dir_node :: proc(
	parent: ^Html_Tree_Node,
	name: string,
) -> ^Html_Tree_Node {
	if child, ok := parent.dirs[name]; ok {
		return child
	}
	child := new(Html_Tree_Node)
	child.name = name
	parent.dirs[name] = child
	return child
}

@(private)
render_meta_span :: proc(
	w: io.Writer,
	has_entry: bool,
	e: lr_model.Entry,
	full_hash: bool,
) {
	io.write_string(w, "<span class=\"meta\">")
	if has_entry {
		sz := lr_model.format_size_human(e.size, context.temp_allocator)
		mt := lr_model.format_unix_time(e.mtime, context.temp_allocator)
		h := lr_model.format_hash(e.sha256, full_hash)
		esc_h := escape_html(h, context.temp_allocator)
		esc_full := escape_html(e.sha256, context.temp_allocator)
		fmt.wprintf(
			w,
			"<span class=\"meta-size\">%s</span><span class=\"meta-mtime\">%s</span><span class=\"meta-hash\" title=\"%s\">%s</span>",
			sz,
			mt,
			esc_full,
			esc_h,
		)
	} else {
		io.write_string(
			w,
			"<span class=\"meta-size\">-</span><span class=\"meta-mtime\">-</span><span class=\"meta-hash\">-</span>",
		)
	}
	io.write_string(w, "</span>")
}

@(private)
render_tree_children :: proc(
	w: io.Writer,
	node: ^Html_Tree_Node,
	full_hash: bool,
	thumb_exp: ^Html_Thumb_Exporter,
) {
	if len(node.dirs) == 0 && len(node.files) == 0 {
		return
	}
	io.write_string(w, "<ul class=\"tree-list\">\n")

	// Sort child dirs lexicographically by name.
	if len(node.dirs) > 0 {
		dir_nodes := make([dynamic]^Html_Tree_Node, 0, len(node.dirs))
		defer delete(dir_nodes)
		for _, child in node.dirs {
			append(&dir_nodes, child)
		}
		slice.sort_by(dir_nodes[:], proc(a, b: ^Html_Tree_Node) -> bool {
			return a.name < b.name
		})
		for child in dir_nodes {
			esc_name := escape_html(child.name, context.temp_allocator)
			io.write_string(w, "<li class=\"tree-node\">\n")
			io.write_string(w, "<details class=\"tree-dir\" open>\n")
			io.write_string(w, "<summary class=\"dir-summary\">")
			io.write_string(
				w,
				"<span class=\"chevron\">&#9654;</span><span class=\"icon\">&#128193;</span>",
			)
			fmt.wprintf(w, "<span class=\"name\">%s/</span>", esc_name)
			render_meta_span(w, child.has_entry, child.entry, full_hash)
			io.write_string(w, "</summary>\n")
			render_tree_children(w, child, full_hash, thumb_exp)
			io.write_string(w, "</details>\n</li>\n")
		}
	}

	// Sort files lexicographically by name.
	if len(node.files) > 0 {
		slice.sort_by(node.files[:], proc(a, b: lr_model.Entry) -> bool {
			return a.name < b.name
		})
		for f in node.files {
			esc_name := escape_html(f.name, context.temp_allocator)
			io.write_string(w, "<li class=\"tree-leaf\"><div class=\"tree-file\">")
			io.write_string(w, "<span class=\"spacer\"></span>")
			if exported, ok := html_thumb_try_export(thumb_exp, f.sha256); ok {
				write_thumb_html(w, exported, f.name)
			} else {
				io.write_string(w, "<span class=\"icon\">&#128196;</span>")
			}
			fmt.wprintf(w, "<span class=\"name\">%s</span>", esc_name)
			render_meta_span(w, true, f, full_hash)
			io.write_string(w, "</div></li>\n")
		}
	}

	io.write_string(w, "</ul>\n")
}

@(private)
render_entry_trees :: proc(
	w: io.Writer,
	entries: []lr_model.Entry,
	full_hash: bool,
	thumb_exp: ^Html_Thumb_Exporter,
) {
	Root_Bucket :: struct {
		name: string,
		node: ^Html_Tree_Node,
	}
	roots := make([dynamic]Root_Bucket, 0, 8)
	root_map := make(map[string]^Html_Tree_Node, 8)
	defer {
		for rb in roots {
			destroy_html_tree_node(rb.node)
		}
		delete(roots)
		delete(root_map)
	}

	for e in entries {
		rnode, ok := root_map[e.root_name]
		if !ok {
			rnode = new(Html_Tree_Node)
			rnode.name = e.root_name
			root_map[e.root_name] = rnode
			append(&roots, Root_Bucket{name = e.root_name, node = rnode})
		}

		if e.rel_path == "." || len(e.rel_path) == 0 {
			rnode.has_entry = true
			rnode.entry = e
			continue
		}

		cur := rnode
		it := e.rel_path
		parts := make([dynamic]string, 0, 8, context.temp_allocator)
		for seg in strings.split_iterator(&it, "/") {
			if len(seg) > 0 {
				append(&parts, seg)
			}
		}
		if len(parts) == 0 {
			continue
		}
		for i := 0; i < len(parts) - 1; i += 1 {
			cur = get_or_create_dir_node(cur, parts[i])
		}
		last := parts[len(parts) - 1]
		if e.is_dir {
			dnode := get_or_create_dir_node(cur, last)
			dnode.has_entry = true
			dnode.entry = e
		} else {
			append(&cur.files, e)
		}
	}

	for rb in roots {
		esc_r := escape_html(rb.name, context.temp_allocator)
		io.write_string(w, "<div class=\"root-tree\">\n")
		io.write_string(w, "<details class=\"tree-dir\" open>\n")
		io.write_string(w, "<summary class=\"dir-summary\">")
		io.write_string(
			w,
			"<span class=\"chevron\">&#9654;</span><span class=\"icon\">&#128193;</span>",
		)
		fmt.wprintf(w, "<span class=\"name\"><strong>%s:/</strong></span>", esc_r)
		render_meta_span(w, rb.node.has_entry, rb.node.entry, full_hash)
		io.write_string(w, "</summary>\n")
		render_tree_children(w, rb.node, full_hash, thumb_exp)
		io.write_string(w, "</details>\n</div>\n")
	}
}

print_html_entries :: proc(
	w: io.Writer,
	entries: []lr_model.Entry,
	opts: Output_Options,
	thumb_exp: ^Html_Thumb_Exporter,
) {
	write_html_start(w, "listremo - Entries")
	stats := lr_model.count_entries(entries)
	sz := lr_model.format_size_human(stats.total_size, context.temp_allocator)
	badge := fmt.tprintf(
		"%d files, %d dirs (%s)",
		stats.file_count,
		stats.dir_count,
		sz,
	)
	write_page_header(w, "Catalog Entries", badge, true)

	if len(entries) == 0 {
		io.write_string(w, "<p class=\"empty\">No entries found.</p>\n")
		write_html_end(w)
		return
	}
	render_entry_trees(w, entries, opts.full_hash, thumb_exp)
	write_html_end(w)
}

print_html_unique :: proc(
	w: io.Writer,
	entries: []lr_model.Entry,
	opts: Output_Options,
	thumb_exp: ^Html_Thumb_Exporter,
) {
	write_html_start(w, "listremo - Unique Entries")
	stats := lr_model.count_entries(entries)
	sz := lr_model.format_size_human(stats.total_size, context.temp_allocator)
	badge := fmt.tprintf(
		"%d unique (%d files, %d dirs, %s)",
		len(entries),
		stats.file_count,
		stats.dir_count,
		sz,
	)
	write_page_header(w, "Unique Entries", badge, true)

	if len(entries) == 0 {
		io.write_string(w, "<p class=\"empty\">No unique entries found.</p>\n")
		write_html_end(w)
		return
	}
	render_entry_trees(w, entries, opts.full_hash, thumb_exp)
	write_html_end(w)
}

print_html_duplicates :: proc(
	w: io.Writer,
	groups: []lr_model.Duplicate_Group,
	opts: Output_Options,
	thumb_exp: ^Html_Thumb_Exporter,
) {
	write_html_start(w, "listremo - Duplicates")
	dstats := lr_model.summarize_duplicates(groups)
	sz := lr_model.format_size_human(
		dstats.duplicate_bytes,
		context.temp_allocator,
	)
	badge := fmt.tprintf(
		"%d groups, %d duplicate copies (%s)",
		dstats.group_count,
		dstats.duplicate_copies,
		sz,
	)
	write_page_header(w, "Duplicate Entries", badge, true)

	if len(groups) == 0 {
		io.write_string(w, "<p class=\"empty\">No duplicate entries found.</p>\n")
		write_html_end(w)
		return
	}

	for g, idx in groups {
		type_str := lr_model.format_entry_type(g.is_dir, false)
		h := lr_model.format_hash(g.sha256, opts.full_hash)
		esc_h := escape_html(h, context.temp_allocator)
		esc_full := escape_html(g.sha256, context.temp_allocator)
		gsz := lr_model.format_size_human(g.size, context.temp_allocator)

		io.write_string(w, "<details class=\"tree-dir dup-group\" open>\n")
		io.write_string(w, "<summary class=\"dir-summary\">")
		io.write_string(w, "<span class=\"chevron\">&#9654;</span>")
		if !g.is_dir {
			if exported, ok := html_thumb_try_export(thumb_exp, g.sha256); ok {
				alt := fmt.tprintf("Group %d", idx + 1)
				write_thumb_html(w, exported, alt)
			}
		}
		fmt.wprintf(
			w,
			"<span class=\"name\">[%s] Group %d: <span class=\"meta-hash\" title=\"%s\">%s</span></span>",
			type_str,
			idx + 1,
			esc_full,
			esc_h,
		)
		fmt.wprintf(
			w,
			"<span class=\"meta\"><span class=\"meta-size\">%s</span><span class=\"meta-copies\">%d copies</span></span>",
			gsz,
			len(g.entries),
		)
		io.write_string(w, "</summary>\n<div class=\"dup-content\">\n")
		render_entry_trees(w, g.entries, opts.full_hash, thumb_exp)
		io.write_string(w, "</div>\n</details>\n")
	}

	write_html_end(w)
}
