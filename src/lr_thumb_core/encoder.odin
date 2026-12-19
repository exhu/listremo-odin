package lr_thumb_core

import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sync"
import "../lr_platform"

@(private)
g_temp_seq: u64 = 0

Encode_Result :: struct {
	data:   []u8,
	width:  u32,
	height: u32,
}

clamp_quality :: proc(q: u32) -> u32 {
	if q < 1 {
		return 1
	}
	if q > 100 {
		return 100
	}
	return q
}

compute_video_seek_seconds :: proc(duration_secs: f64) -> f64 {
	if math.is_nan(duration_secs) ||
	   math.is_inf(duration_secs, 0) ||
	   duration_secs < 1.0 {
		return 0.0
	}
	return duration_secs * 0.10
}

probe_video_duration :: proc(src_path: string) -> f64 {
	args := []string{
		"ffprobe",
		"-v", "error",
		"-show_entries", "format=duration",
		"-of", "default=noprint_wrappers=1:nokey=1",
		src_path,
	}
	state, stdout, stderr, err := os.process_exec(
		os.Process_Desc{command = args},
		context.allocator,
	)
	defer delete(stdout)
	defer delete(stderr)
	if err != nil || state.exit_code != 0 {
		return 0.0
	}
	trimmed := strings.trim_space(string(stdout))
	val, ok := strconv.parse_f64(trimmed)
	if !ok || math.is_nan(val) || math.is_inf(val, 0) || val <= 0.0 {
		return 0.0
	}
	return val
}

append_ffmpeg_codec_args :: proc(
	args: ^[dynamic]string,
	format: Thumb_Format,
	quality: u32,
	allocator := context.allocator,
) {
	q := clamp_quality(quality)
	switch format {
	case .Webp:
		append(args, strings.clone("-c:v", allocator))
		append(args, strings.clone("libwebp", allocator))
		append(args, strings.clone("-quality", allocator))
		append(args, fmt.aprintf("%d", q, allocator = allocator))
		append(args, strings.clone("-f", allocator))
		append(args, strings.clone("webp", allocator))
	case .Jpeg:
		qscale := 2 + ((100 - q) * 29) / 99
		append(args, strings.clone("-c:v", allocator))
		append(args, strings.clone("mjpeg", allocator))
		append(args, strings.clone("-q:v", allocator))
		append(args, fmt.aprintf("%d", qscale, allocator = allocator))
		append(args, strings.clone("-f", allocator))
		append(args, strings.clone("image2", allocator))
	case .Png:
		append(args, strings.clone("-c:v", allocator))
		append(args, strings.clone("png", allocator))
		append(args, strings.clone("-compression_level", allocator))
		append(args, strings.clone("6", allocator))
		append(args, strings.clone("-f", allocator))
		append(args, strings.clone("image2", allocator))
	case .Jxl:
		dist: f64
		if q >= 100 {
			dist = 0.0
		} else if q >= 30 {
			dist = 0.1 + f64(100 - q) * 0.09
		} else {
			dist = 6.4 + f64(30 - q) * 0.25
		}
		if dist < 0.0 {
			dist = 0.0
		}
		if dist > 15.0 {
			dist = 15.0
		}
		append(args, strings.clone("-c:v", allocator))
		append(args, strings.clone("libjxl", allocator))
		append(args, strings.clone("-distance", allocator))
		append(args, fmt.aprintf("%.2f", dist, allocator = allocator))
		append(args, strings.clone("-f", allocator))
		append(args, strings.clone("image2", allocator))
	}
}

build_ffmpeg_image_args :: proc(
	src_path: string,
	dst_path: string,
	max_size: u32,
	format: Thumb_Format,
	quality: u32,
	allocator := context.allocator,
) -> []string {
	args := make([dynamic]string, 0, 24, allocator)
	append(&args, strings.clone("ffmpeg", allocator))
	append(&args, strings.clone("-y", allocator))
	append(&args, strings.clone("-nostdin", allocator))
	append(&args, strings.clone("-v", allocator))
	append(&args, strings.clone("error", allocator))
	append(&args, strings.clone("-threads", allocator))
	append(&args, strings.clone("1", allocator))
	append(&args, strings.clone("-i", allocator))
	append(&args, strings.clone(src_path, allocator))
	append(&args, strings.clone("-frames:v", allocator))
	append(&args, strings.clone("1", allocator))
	append(&args, strings.clone("-map_metadata", allocator))
	append(&args, strings.clone("-1", allocator))
	append(&args, strings.clone("-filter_threads", allocator))
	append(&args, strings.clone("1", allocator))
	append(&args, strings.clone("-vf", allocator))
	append(
		&args,
		fmt.aprintf(
			"scale='min(%d,iw)':'min(%d,ih)':force_original_aspect_ratio=decrease",
			max_size,
			max_size,
			allocator = allocator,
		),
	)
	append_ffmpeg_codec_args(&args, format, quality, allocator)
	append(&args, strings.clone(dst_path, allocator))
	return args[:]
}

build_ffmpeg_video_args :: proc(
	src_path: string,
	dst_path: string,
	max_size: u32,
	format: Thumb_Format,
	quality: u32,
	seek_seconds: f64,
	allocator := context.allocator,
) -> []string {
	args := make([dynamic]string, 0, 32, allocator)
	append(&args, strings.clone("ffmpeg", allocator))
	append(&args, strings.clone("-y", allocator))
	append(&args, strings.clone("-nostdin", allocator))
	append(&args, strings.clone("-v", allocator))
	append(&args, strings.clone("error", allocator))
	append(&args, strings.clone("-threads", allocator))
	append(&args, strings.clone("1", allocator))
	if seek_seconds > 0.0 {
		append(&args, strings.clone("-ss", allocator))
		append(&args, fmt.aprintf("%.3f", seek_seconds, allocator = allocator))
	}
	append(&args, strings.clone("-i", allocator))
	append(&args, strings.clone(src_path, allocator))
	append(&args, strings.clone("-map", allocator))
	append(&args, strings.clone("0:V:0", allocator))
	append(&args, strings.clone("-an", allocator))
	append(&args, strings.clone("-sn", allocator))
	append(&args, strings.clone("-dn", allocator))
	append(&args, strings.clone("-frames:v", allocator))
	append(&args, strings.clone("1", allocator))
	append(&args, strings.clone("-map_metadata", allocator))
	append(&args, strings.clone("-1", allocator))
	append(&args, strings.clone("-filter_threads", allocator))
	append(&args, strings.clone("1", allocator))
	append(&args, strings.clone("-vf", allocator))
	append(
		&args,
		fmt.aprintf(
			"scale='min(%d,iw*sar)':'min(%d,ih)':force_original_aspect_ratio=decrease,setsar=1,thumbnail=30",
			max_size,
			max_size,
			allocator = allocator,
		),
	)
	append_ffmpeg_codec_args(&args, format, quality, allocator)
	append(&args, strings.clone(dst_path, allocator))
	return args[:]
}

build_ffmpeg_video_fallback_args :: proc(
	src_path: string,
	dst_path: string,
	max_size: u32,
	format: Thumb_Format,
	quality: u32,
	allocator := context.allocator,
) -> []string {
	args := make([dynamic]string, 0, 28, allocator)
	append(&args, strings.clone("ffmpeg", allocator))
	append(&args, strings.clone("-y", allocator))
	append(&args, strings.clone("-nostdin", allocator))
	append(&args, strings.clone("-v", allocator))
	append(&args, strings.clone("error", allocator))
	append(&args, strings.clone("-threads", allocator))
	append(&args, strings.clone("1", allocator))
	append(&args, strings.clone("-i", allocator))
	append(&args, strings.clone(src_path, allocator))
	append(&args, strings.clone("-an", allocator))
	append(&args, strings.clone("-sn", allocator))
	append(&args, strings.clone("-dn", allocator))
	append(&args, strings.clone("-frames:v", allocator))
	append(&args, strings.clone("1", allocator))
	append(&args, strings.clone("-map_metadata", allocator))
	append(&args, strings.clone("-1", allocator))
	append(&args, strings.clone("-filter_threads", allocator))
	append(&args, strings.clone("1", allocator))
	append(&args, strings.clone("-vf", allocator))
	append(
		&args,
		fmt.aprintf(
			"scale='min(%d,iw*sar)':'min(%d,ih)':force_original_aspect_ratio=decrease,setsar=1",
			max_size,
			max_size,
			allocator = allocator,
		),
	)
	append_ffmpeg_codec_args(&args, format, quality, allocator)
	append(&args, strings.clone(dst_path, allocator))
	return args[:]
}

destroy_args :: proc(args: []string, allocator := context.allocator) {
	for a in args {
		delete(a, allocator)
	}
	delete(args, allocator)
}

@(private)
run_ffmpeg_to_file :: proc(
	args: []string,
	dst_path: string,
	allocator := context.allocator,
) -> (
	data: []u8,
	err_msg: string,
	ok: bool,
) {
	state, stdout, stderr, err := os.process_exec(
		os.Process_Desc{command = args},
		context.allocator,
	)
	defer delete(stdout)
	defer delete(stderr)
	if err != nil {
		return nil, fmt.aprintf(
			"Failed to run ffmpeg: %v",
			err,
			allocator = allocator,
		), false
	}
	if state.exit_code != 0 {
		msg := strings.trim_space(string(stderr))
		if len(msg) == 0 {
			msg = strings.trim_space(string(stdout))
		}
		if len(msg) == 0 {
			msg = "ffmpeg exited with non-zero status"
		}
		return nil, strings.clone(msg, allocator), false
	}
	raw, rerr := os.read_entire_file(dst_path, allocator)
	if rerr != nil || len(raw) == 0 {
		delete(raw, allocator)
		return nil, strings.clone("ffmpeg produced no output frame", allocator), false
	}
	return raw, "", true
}

encode_thumbnail :: proc(
	src_path: string,
	is_video: bool,
	max_size: u32,
	format: Thumb_Format,
	quality: u32,
	seek_seconds: f64 = 0.0,
	allocator := context.allocator,
) -> (
	res: Encode_Result,
	err_msg: string,
	ok: bool,
) {
	tmp_base := lr_platform.get_temp_dir(context.temp_allocator)
	pid := lr_platform.get_pid()
	tid := lr_platform.get_tid()
	seq := sync.atomic_add(&g_temp_seq, 1)

	work_dir, jerr1 := filepath.join(
		{tmp_base, fmt.tprintf("listremo_thumb_%d", pid)},
		context.temp_allocator,
	)
	if jerr1 != nil {
		return {}, strings.clone("Failed to build temp dir path", allocator), false
	}
	_ = os.make_directory_all(work_dir)

	dst_name := fmt.tprintf(
		"thumb_%d_%d_%d.%s",
		pid,
		tid,
		seq,
		format_extension(format),
	)
	dst_path, jerr2 := filepath.join({work_dir, dst_name}, context.temp_allocator)
	if jerr2 != nil {
		return {}, strings.clone("Failed to build temp file path", allocator), false
	}
	defer _ = os.remove(dst_path)

	data: []u8
	if !is_video {
		args := build_ffmpeg_image_args(
			src_path,
			dst_path,
			max_size,
			format,
			quality,
		)
		defer destroy_args(args)
		data, err_msg, ok = run_ffmpeg_to_file(args, dst_path, allocator)
		if !ok {
			return {}, err_msg, false
		}
	} else {
		args := build_ffmpeg_video_args(
			src_path,
			dst_path,
			max_size,
			format,
			quality,
			seek_seconds,
		)
		data, err_msg, ok = run_ffmpeg_to_file(args, dst_path, allocator)
		destroy_args(args)
		if !ok {
			delete(err_msg, allocator)
			_ = os.remove(dst_path)
			fb_args := build_ffmpeg_video_fallback_args(
				src_path,
				dst_path,
				max_size,
				format,
				quality,
			)
			defer destroy_args(fb_args)
			data, err_msg, ok = run_ffmpeg_to_file(fb_args, dst_path, allocator)
			if !ok {
				return {}, err_msg, false
			}
		}
	}

	dims := parse_image_dimensions(format, data)
	return Encode_Result{
		data   = data,
		width  = dims.width,
		height = dims.height,
	}, "", true
}
