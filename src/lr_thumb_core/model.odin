package lr_thumb_core

import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"

DEFAULT_THUMB_SIZE :: u32(256)
DEFAULT_THUMB_QUALITY :: u32(80)
DEFAULT_INLINE_THRESHOLD :: u64(102400)
MAX_THUMB_SIZE :: u32(16384)

Thumb_Format :: enum {
	Webp,
	Jpeg,
	Png,
	Jxl,
}

Storage_Mode :: enum {
	Db,
	Dir,
	Mixed,
}

Storage_Kind :: enum {
	Db,
	Dir,
}

Media_Filter :: enum {
	All,
	Image,
	Video,
}

Image_Dimensions :: struct {
	width:  u32,
	height: u32,
}

Thumb_Key :: struct {
	sha256:   string,
	max_size: u32,
	format:   Thumb_Format,
}

Thumb_Record :: struct {
	sha256:       string,
	max_size:     u32,
	format:       Thumb_Format,
	width:        u32,
	height:       u32,
	byte_size:    u64,
	quality:      u32,
	storage_kind: Storage_Kind,
	rel_path:     string,
	data:         []u8,
	created_at:   i64,
}

Thumb_Query :: struct {
	sha256:     string,
	max_size:   u32,
	has_size:   bool,
	format:     Thumb_Format,
	has_format: bool,
}

destroy_thumb_record :: proc(
	r: ^Thumb_Record,
	allocator := context.allocator,
) {
	delete(r.sha256, allocator)
	delete(r.rel_path, allocator)
	delete(r.data, allocator)
	r.sha256 = ""
	r.rel_path = ""
	r.data = nil
}

destroy_thumb_records :: proc(
	recs: []Thumb_Record,
	allocator := context.allocator,
) {
	for &r in recs {
		destroy_thumb_record(&r, allocator)
	}
	delete(recs, allocator)
}

format_to_string :: proc(f: Thumb_Format) -> string {
	switch f {
	case .Webp:
		return "webp"
	case .Jpeg:
		return "jpeg"
	case .Png:
		return "png"
	case .Jxl:
		return "jxl"
	}
	return "webp"
}

format_extension :: proc(f: Thumb_Format) -> string {
	switch f {
	case .Webp:
		return "webp"
	case .Jpeg:
		return "jpg"
	case .Png:
		return "png"
	case .Jxl:
		return "jxl"
	}
	return "webp"
}

format_rank :: proc(f: Thumb_Format) -> int {
	switch f {
	case .Webp:
		return 0
	case .Jpeg:
		return 1
	case .Png:
		return 2
	case .Jxl:
		return 3
	}
	return 99
}

parse_thumb_format :: proc(raw: string) -> (Thumb_Format, bool) {
	lower := strings.to_lower(strings.trim_space(raw), context.temp_allocator)
	switch lower {
	case "webp":
		return .Webp, true
	case "jpeg", "jpg":
		return .Jpeg, true
	case "png":
		return .Png, true
	case "jxl", "jpeg-xl", "jpegxl":
		return .Jxl, true
	}
	return .Webp, false
}

storage_kind_to_string :: proc(k: Storage_Kind) -> string {
	switch k {
	case .Db:
		return "db"
	case .Dir:
		return "dir"
	}
	return "db"
}

parse_storage_kind :: proc(raw: string) -> (Storage_Kind, bool) {
	lower := strings.to_lower(strings.trim_space(raw), context.temp_allocator)
	switch lower {
	case "db":
		return .Db, true
	case "dir":
		return .Dir, true
	}
	return .Db, false
}

parse_storage_mode :: proc(raw: string) -> (Storage_Mode, bool) {
	lower := strings.to_lower(strings.trim_space(raw), context.temp_allocator)
	switch lower {
	case "db":
		return .Db, true
	case "dir":
		return .Dir, true
	case "mixed":
		return .Mixed, true
	}
	return .Mixed, false
}

parse_media_filter :: proc(raw: string) -> (Media_Filter, bool) {
	lower := strings.to_lower(strings.trim_space(raw), context.temp_allocator)
	switch lower {
	case "all":
		return .All, true
	case "image", "images":
		return .Image, true
	case "video", "videos":
		return .Video, true
	}
	return .All, false
}

parse_size_token :: proc(raw: string) -> (u32, bool) {
	lower := strings.to_lower(strings.trim_space(raw), context.temp_allocator)
	switch lower {
	case "tiny":
		return 64, true
	case "normal":
		return 128, true
	case "large":
		return 256, true
	case "xlarge":
		return 512, true
	case "xxlarge":
		return 1024, true
	}
	val, ok := strconv.parse_u64_of_base(lower, 10)
	if !ok || val < 1 || val > u64(MAX_THUMB_SIZE) {
		return 0, false
	}
	return u32(val), true
}

parse_size_list :: proc(
	raw: string,
	allocator := context.allocator,
) -> (
	sizes: []u32,
	err_msg: string,
	ok: bool,
) {
	out := make([dynamic]u32, 0, allocator)
	seen := make(map[u32]struct{}, 8, context.temp_allocator)
	it := raw
	for tok in strings.split_iterator(&it, ",") {
		trimmed := strings.trim_space(tok)
		if len(trimmed) == 0 {
			continue
		}
		sz, pok := parse_size_token(trimmed)
		if !pok {
			delete(out)
			return nil, fmt.aprintf(
				"Invalid thumbnail size '%s'.",
				trimmed,
				allocator = allocator,
			), false
		}
		if !(sz in seen) {
			seen[sz] = {}
			append(&out, sz)
		}
	}
	if len(out) == 0 {
		delete(out)
		return nil, strings.clone("Empty thumbnail size list.", allocator), false
	}
	slice.sort(out[:])
	return out[:], "", true
}

@(private)
extract_lower_ext :: proc(name: string) -> string {
	dot := strings.last_index_byte(name, '.')
	if dot < 0 || dot + 1 >= len(name) {
		return ""
	}
	return strings.to_lower(name[dot + 1:], context.temp_allocator)
}

is_supported_image_name :: proc(name: string) -> bool {
	switch extract_lower_ext(name) {
	case "jpg", "jpeg", "jpe", "png", "webp", "jxl":
		return true
	}
	return false
}

is_supported_video_name :: proc(name: string) -> bool {
	switch extract_lower_ext(name) {
	case "mp4", "m4v", "mov", "webm", "mkv", "avi",
		"mpg", "mpeg", "wmv", "flv", "ts", "m2ts", "mts",
		"3gp", "ogv", "vob", "gif":
		return true
	}
	return false
}

is_supported_media_name :: proc(
	name: string,
	filter: Media_Filter = .All,
) -> bool {
	switch filter {
	case .Image:
		return is_supported_image_name(name)
	case .Video:
		return is_supported_video_name(name)
	case .All:
		return is_supported_image_name(name) || is_supported_video_name(name)
	}
	return false
}

pick_best_thumb_variant :: proc(
	candidates: []Thumb_Record,
	target_size: u32 = DEFAULT_THUMB_SIZE,
) -> (
	best_idx: int,
	ok: bool,
) {
	if len(candidates) == 0 {
		return -1, false
	}
	best_idx = 0
	for i := 1; i < len(candidates); i += 1 {
		cur := candidates[i]
		best := candidates[best_idx]

		cur_dist := abs(i64(cur.max_size) - i64(target_size))
		best_dist := abs(i64(best.max_size) - i64(target_size))

		better := false
		if cur_dist != best_dist {
			better = cur_dist < best_dist
		} else if cur.max_size != best.max_size {
			better = cur.max_size > best.max_size
		} else {
			better = format_rank(cur.format) < format_rank(best.format)
		}
		if better {
			best_idx = i
		}
	}
	return best_idx, true
}
