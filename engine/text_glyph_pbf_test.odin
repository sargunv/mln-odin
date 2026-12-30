#+test
#+private file
package mln_engine

import "core:slice"
import "core:strings"
import "core:testing"

import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// The bytes of `path` in the crate's testdata/, which the caller deletes; one
// that can't be read fails the test with its path.
fixture :: proc(t: ^testing.T, path: string) -> (data: []u8, ok: bool) {
	relative := [?]string{"testdata", path}
	return testkit.read_crate_file(t, "crates/core/engine", strings.join(relative[:], "/", context.temp_allocator))
}

@(test)
text__glyph_pbf__tests__parsing_skips_invalid_glyphs :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The fixture holds one valid glyph among invalid ones.
	data, read := fixture(t, "test/fixtures/resources/fake_glyphs-0-255.pbf")
	if !read {
		return
	}
	defer delete(data)
	sdfs, err := parse_glyph_pbf(Glyph_Range{first = 0, second = 255, font = Glyph_Font_Font_PBF}, data)
	defer {
		support.destroy_list(&sdfs, glyph_destroy)
	}
	testing.expect_value(t, err, nil)
	if !testing.expect_value(t, len(sdfs), 1) {
		return
	}

	sdf := &sdfs[0]
	testing.expect_value(t, sdf.id.code, 69)
	pixels := mln_style.bitmap_image_make(mln_style.Exclusive, {7, 7})
	mln_style.bitmap_image_fill(&pixels, 'x')
	expected := Glyph_Bitmap(pixels)
	defer glyph_bitmap_destroy(&expected)
	testing.expect(t, glyph_bitmap_equal(&expected, &sdf.bitmap))
	testing.expect_value(t, sdf.metrics.width, 1)
	testing.expect_value(t, sdf.metrics.height, 1)
	testing.expect_value(t, sdf.metrics.left, 20.0)
	testing.expect_value(t, sdf.metrics.top, 2.0)
	testing.expect_value(t, sdf.metrics.advance, 8)
}

// A `glyph` message: nil leaves a field out.
Message :: struct {
	id, width, height, advance: Maybe(u32),
	left, top:                  Maybe(i32),
	bitmap:                     int, // The bytes of its bitmap.
}

// A glyph of 'E' that the parser keeps.
VALID :: Message {
	id      = 69,
	width   = 1,
	height  = 1,
	left    = 0,
	top     = 0,
	advance = 8,
	bitmap  = 7 * 7,
}

put_varint :: proc(out: ^[dynamic]u8, value: u32) {
	value := value
	for value >= 0x80 {
		append(out, u8(value) | 0x80)
		value >>= 7
	}
	append(out, u8(value))
}

// Appends the length-delimited field `number`.
put_bytes :: proc(out: ^[dynamic]u8, number: u32, bytes_: []u8) {
	put_varint(out, number << 3 | 2)
	put_varint(out, u32(len(bytes_)))
	append(out, ..bytes_)
}

// A `glyphs` message of one font stack, whose name and range the parser skips,
// of `messages`. In temp memory.
glyphs_pbf :: proc(messages: ..Message) -> []u8 {
	put_uint :: proc(out: ^[dynamic]u8, number: u32, value: Maybe(u32)) {
		if number_, ok := value.?; ok {
			put_varint(out, number << 3)
			put_varint(out, number_)
		}
	}
	zigzag :: proc(value: Maybe(i32)) -> Maybe(u32) {
		number, ok := value.?
		return u32(number << 1 ~ number >> 31) if ok else nil
	}
	stack := make([dynamic]u8, context.temp_allocator)
	put_bytes(&stack, 1, transmute([]u8)string("Noto Sans Regular"))
	put_bytes(&stack, 2, transmute([]u8)string("0-255"))
	for message in messages {
		glyph := make([dynamic]u8, context.temp_allocator)
		put_uint(&glyph, 9, 300)
		put_uint(&glyph, 1, message.id)
		bitmap := make([]u8, message.bitmap, context.temp_allocator)
		slice.fill(bitmap, 'x')
		put_bytes(&glyph, 2, bitmap)
		put_uint(&glyph, 3, message.width)
		put_uint(&glyph, 4, message.height)
		put_uint(&glyph, 5, zigzag(message.left))
		put_uint(&glyph, 6, zigzag(message.top))
		put_uint(&glyph, 7, message.advance)
		put_bytes(&stack, 3, glyph[:])
	}
	out := make([dynamic]u8, context.temp_allocator)
	put_bytes(&out, 1, stack[:])
	return out[:]
}

glyphs_destroy :: proc(glyphs: ^[dynamic]Glyph) {
	support.destroy_all(glyphs[:], glyph_destroy)
	delete(glyphs^)
}

// Each bound of `parse_glyph`, from both of its sides.
@(test)
port__text__glyph_pbf__glyphs_out_of_bounds_are_left_out :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		message: Message,
		kept:    bool,
	}
	cases := make([dynamic]Case, context.temp_allocator)
	add :: proc(cases: ^[dynamic]Case, kept: bool, change: proc(m: ^Message)) {
		message := VALID
		change(&message)
		append(cases, Case{message, kept})
	}
	add(&cases, true, proc(m: ^Message) {})
	add(&cases, true, proc(m: ^Message) {m.id = 32})
	add(&cases, true, proc(m: ^Message) {m.id = 126})
	add(&cases, true, proc(m: ^Message) {m.width, m.bitmap = 255, 261 * 7})
	add(&cases, true, proc(m: ^Message) {m.height, m.bitmap = 255, 261 * 7})
	add(&cases, true, proc(m: ^Message) {m.left = -128})
	add(&cases, true, proc(m: ^Message) {m.left = 127})
	add(&cases, true, proc(m: ^Message) {m.top = -128})
	add(&cases, true, proc(m: ^Message) {m.top = 127})
	add(&cases, true, proc(m: ^Message) {m.advance = 255})
	// A glyph without an area has no bitmap, whatever its message holds.
	add(&cases, true, proc(m: ^Message) {m.width, m.bitmap = 0, 3})
	add(&cases, true, proc(m: ^Message) {m.height, m.bitmap = 0, 0})

	add(&cases, false, proc(m: ^Message) {m.id = nil})
	add(&cases, false, proc(m: ^Message) {m.width = nil})
	add(&cases, false, proc(m: ^Message) {m.height = nil})
	add(&cases, false, proc(m: ^Message) {m.left = nil})
	add(&cases, false, proc(m: ^Message) {m.top = nil})
	add(&cases, false, proc(m: ^Message) {m.advance = nil})
	add(&cases, false, proc(m: ^Message) {m.id = 31})
	add(&cases, false, proc(m: ^Message) {m.id = 127})
	add(&cases, false, proc(m: ^Message) {m.id = 0x1_0000 + 69})
	add(&cases, false, proc(m: ^Message) {m.width, m.bitmap = 256, 262 * 7})
	add(&cases, false, proc(m: ^Message) {m.height, m.bitmap = 256, 262 * 7})
	add(&cases, false, proc(m: ^Message) {m.left = -129})
	add(&cases, false, proc(m: ^Message) {m.left = 128})
	add(&cases, false, proc(m: ^Message) {m.top = -129})
	add(&cases, false, proc(m: ^Message) {m.top = 128})
	add(&cases, false, proc(m: ^Message) {m.advance = 256})
	add(&cases, false, proc(m: ^Message) {m.bitmap = 48})
	add(&cases, false, proc(m: ^Message) {m.bitmap = 50})

	for case_ in cases {
		message := case_.message
		glyphs, err := parse_glyph_pbf(
			Glyph_Range{first = 32, second = 126, font = Glyph_Font(3)},
			glyphs_pbf(message),
		)
		defer glyphs_destroy(&glyphs)
		testing.expect_value(t, err, nil)
		if !testing.expectf(t, len(glyphs) == int(case_.kept), "%v: %d glyphs", message, len(glyphs)) || !case_.kept {
			continue
		}
		glyph := &glyphs[0]
		width, height := message.width.?, message.height.?
		testing.expect_value(t, glyph.id, Glyph_ID{code = u16(message.id.?)})
		testing.expect_value(
			t,
			glyph.metrics,
			Glyph_Metrics {
				width = width,
				height = height,
				left = f32(message.left.?),
				top = f32(message.top.?),
				advance = message.advance.?,
			},
		)
		size := mln_style.Size{width + 6, height + 6} if width != 0 && height != 0 else mln_style.Size{}
		testing.expect_value(t, glyph_bitmap_size(&glyph.bitmap), size)
		testing.expect_value(t, len(glyph_bitmap_data(&glyph.bitmap)), message.bitmap if size.width != 0 else 0)
	}
}

// Data that ends early is an error, and what it held by then is freed (the run
// fails on a leak).
@(test)
port__text__glyph_pbf__truncated_data_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	first, second := glyphs_pbf(VALID), glyphs_pbf(VALID, VALID)
	data := slice.concatenate([][]u8{first, second}, context.temp_allocator)
	for end in 0 ..= len(data) {
		glyphs, err := parse_glyph_pbf(Glyph_Range{first = 0, second = 255, font = Glyph_Font_Font_PBF}, data[:end])
		defer glyphs_destroy(&glyphs)
		count := 0 if end == 0 else 1 if end == len(first) else 3 if end == len(data) else -1
		testing.expectf(t, (err == nil) == (count >= 0), "%d of %d bytes: %v", end, len(data), err)
		testing.expectf(t, len(glyphs) == max(count, 0), "%d of %d bytes: %d glyphs", end, len(data), len(glyphs))
	}
}
