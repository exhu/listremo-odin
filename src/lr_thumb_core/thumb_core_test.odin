package lr_thumb_core

import "core:testing"

@(test)
test_parsers_and_media_detection :: proc(t: ^testing.T) {
	sz, ok := parse_size_token("large")
	testing.expect(t, ok && sz == 256)
	sz2, ok2 := parse_size_token("320")
	testing.expect(t, ok2 && sz2 == 320)
	_, bad := parse_size_token("0")
	testing.expect(t, !bad)

	fmt1, fok1 := parse_thumb_format("jpg")
	testing.expect(t, fok1 && fmt1 == .Jpeg)
	fmt2, fok2 := parse_thumb_format("jpeg-xl")
	testing.expect(t, fok2 && fmt2 == .Jxl)

	testing.expect(t, is_supported_image_name("photo.JPG"))
	testing.expect(t, !is_supported_image_name("video.mp4"))
	testing.expect(t, is_supported_video_name("clip.MKV"))
	testing.expect(t, is_supported_media_name("anim.gif", .Video))
	testing.expect(t, !is_supported_media_name("notes.txt", .All))

	rel, rok := build_thumb_rel_path("abcdef0123456789", 256, .Jpeg)
	testing.expect(t, rok)
	defer delete(rel)
	testing.expect_value(t, rel, "256/jpeg/ab/cd/abcdef0123456789.jpg")
}

@(test)
test_dimension_parsers :: proc(t: ^testing.T) {
	// Minimal PNG IHDR (width=320, height=240)
	png := [24]u8{
		0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A,
		0, 0, 0, 13, 'I', 'H', 'D', 'R',
		0, 0, 0x01, 0x40,
		0, 0, 0x00, 0xF0,
	}
	pd := parse_image_dimensions(.Png, png[:])
	testing.expect_value(t, pd.width, u32(320))
	testing.expect_value(t, pd.height, u32(240))

	// Minimal JPEG SOF0 (height=120, width=160)
	jpg := [13]u8{
		0xFF, 0xD8,
		0xFF, 0xC0, 0x00, 0x09, 0x08,
		0x00, 0x78,
		0x00, 0xA0,
		0xFF, 0xD9,
	}
	jd := parse_image_dimensions(.Jpeg, jpg[:])
	testing.expect_value(t, jd.width, u32(160))
	testing.expect_value(t, jd.height, u32(120))

	// Minimal WebP VP8X (width=200, height=100 -> stored as -1)
	webp := [30]u8{
		'R', 'I', 'F', 'F', 0, 0, 0, 0, 'W', 'E', 'B', 'P',
		'V', 'P', '8', 'X', 10, 0, 0, 0,
		0, 0, 0, 0,
		199, 0, 0,
		99, 0, 0,
	}
	wd := parse_image_dimensions(.Webp, webp[:])
	testing.expect_value(t, wd.width, u32(200))
	testing.expect_value(t, wd.height, u32(100))
}

@(test)
test_pick_best_variant :: proc(t: ^testing.T) {
	recs := []Thumb_Record{
		{max_size = 128, format = .Png},
		{max_size = 512, format = .Jpeg},
		{max_size = 256, format = .Jpeg},
		{max_size = 256, format = .Webp},
	}
	idx, ok := pick_best_thumb_variant(recs, 256)
	testing.expect(t, ok && idx == 3)
}
