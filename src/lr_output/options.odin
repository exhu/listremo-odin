package lr_output

import "core:fmt"
import "core:os"
import "core:strings"
import "../lr_db"
import "../lr_platform"
import "../lr_thumb_core"

Output_Format :: enum {
	Console,
	Csv,
	Html,
}

Color_Mode :: enum {
	Auto,
	Always,
	Never,
}

ANSI_BOLD :: "1"
ANSI_HEADER :: "1;36"
ANSI_ROOT :: "1;35"
ANSI_DIR :: "1;34"
ANSI_SIZE :: "33"
ANSI_HASH :: "2;37"
ANSI_DATE :: "32"

Styler :: struct {
	enabled: bool,
}

Output_Thumb_Options :: struct {
	thumbs_db_path:  string,
	data_dir:        string,
	size:            u32,
	has_size:        bool,
	format:          lr_thumb_core.Thumb_Format,
	has_format:      bool,
	busy_timeout_ms: u32,
}

Output_Options :: struct {
	format:      Output_Format,
	styler:      Styler,
	full_hash:   bool,
	output_path: string,
	thumbs:      Output_Thumb_Options,
}

default_output_options :: proc() -> Output_Options {
	return Output_Options{
		format = .Console,
		thumbs = Output_Thumb_Options{
			size            = lr_thumb_core.DEFAULT_THUMB_SIZE,
			format          = .Webp,
			busy_timeout_ms = lr_db.DEFAULT_BUSY_TIMEOUT_MS,
		},
	}
}

parse_output_format :: proc(raw: string) -> (Output_Format, bool) {
	lower := strings.to_lower(strings.trim_space(raw), context.temp_allocator)
	switch lower {
	case "console":
		return .Console, true
	case "csv":
		return .Csv, true
	case "html":
		return .Html, true
	}
	return .Console, false
}

parse_color_mode :: proc(raw: string) -> (Color_Mode, bool) {
	lower := strings.to_lower(strings.trim_space(raw), context.temp_allocator)
	switch lower {
	case "auto":
		return .Auto, true
	case "always":
		return .Always, true
	case "never":
		return .Never, true
	}
	return .Auto, false
}

should_colorize :: proc(mode: Color_Mode) -> bool {
	switch mode {
	case .Always:
		return true
	case .Never:
		return false
	case .Auto:
		if _, has_no_color := os.lookup_env("NO_COLOR", context.temp_allocator);
		   has_no_color {
			return false
		}
		return lr_platform.is_stdout_tty()
	}
	return false
}

style_text :: proc(
	styler: Styler,
	code: string,
	text: string,
	allocator := context.allocator,
) -> string {
	if !styler.enabled {
		return strings.clone(text, allocator)
	}
	return fmt.aprintf("\x1b[%sm%s\x1b[0m", code, text, allocator = allocator)
}

info :: proc(opts: Output_Options, msg: string) {
	if opts.format == .Console {
		fmt.println(msg)
	}
}
