#+test
#+private file
package mln_style

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

@(test)
bitmap__tests__new_images_are_zeroed_and_sized_by_their_channels :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := bitmap_image_make(Premultiplied, {2, 3})
	defer bitmap_image_destroy(&image)
	testing.expect_value(t, [2]int{bitmap_image_bytes(&image), bitmap_image_stride(&image)}, [2]int{24, 8})
	testing.expect(t, bitmap_image_valid(&image) && slice.all_of(image.data[:], 0))
	alpha := bitmap_image_make(Exclusive, {2, 3})
	defer bitmap_image_destroy(&alpha)
	testing.expect_value(t, bitmap_image_bytes(&alpha), 6)
	default_ := bitmap_image_default(Premultiplied)
	defer bitmap_image_destroy(&default_)
	testing.expect(t, !bitmap_image_valid(&default_))
	no_width := bitmap_image_make(Premultiplied, {0, 3})
	defer bitmap_image_destroy(&no_width)
	testing.expect(t, !bitmap_image_valid(&no_width))
}

@(test)
bitmap__tests__from_slice_takes_only_a_buffer_that_fills_the_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	short, short_err := bitmap_image_from_slice(Premultiplied, {1, 1}, []u8{1, 2, 3})
	defer bitmap_image_destroy(&short)
	testing.expect_value(t, short_err, Image_Error.Wrong_Length)
	full, full_err := bitmap_image_from_slice(Premultiplied, {1, 1}, []u8{1, 2, 3, 4})
	defer bitmap_image_destroy(&full)
	if !testing.expect_value(t, full_err, Image_Error.None) {
		return
	}
	testing.expect(t, slice.equal(full.data[:], []u8{1, 2, 3, 4}))
	// A size whose bytes are past `usize` is no slice's.
	huge := Size{1 << 31, 1 << 31}
	huge_image, huge_err := bitmap_image_from_slice(Premultiplied, huge, []u8{})
	defer bitmap_image_destroy(&huge_image)
	testing.expect_value(t, huge_err, Image_Error.Wrong_Length)
	max_image, max_err := bitmap_image_from_slice(Exclusive, {max(u32), max(u32)}, []u8{})
	defer bitmap_image_destroy(&max_image)
	testing.expect_value(t, max_err, Image_Error.Wrong_Length)
}

@(test)
bitmap__tests__resize_keeps_the_overlap_and_zeroes_the_rest :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := bitmap_image_make(Exclusive, {0, 0})
	defer bitmap_image_destroy(&image)
	bitmap_image_resize(&image, {1, 1})
	bitmap_image_fill(&image, 100)
	bitmap_image_resize(&image, {2, 1})
	testing.expect(t, image.size == {2, 1} && slice.equal(image.data[:], []u8{100, 0}))
	bitmap_image_resize(&image, {0, 0})
	testing.expect(t, image.size == {0, 0} && len(image.data) == 0)
}

@(test)
bitmap__tests__copy_writes_the_rectangle_at_the_destination_point :: proc(t: ^testing.T) {
	testkit.begin(t)
	src := bitmap_image_make(Unassociated, {4, 4})
	defer bitmap_image_destroy(&src)
	dst := bitmap_image_make(Unassociated, {4, 4})
	defer bitmap_image_destroy(&dst)
	bitmap_image_fill(&src, 0xFF)
	err := bitmap_image_copy(&src, &dst, [2]u32{0, 0}, [2]u32{1, 1}, {2, 2})
	if !testing.expect_value(t, err, Image_Error.None) {
		return
	}
	for y in 0 ..< 4 {
		for x in 0 ..< 4 {
			inside := (1 <= x && x < 3) && (1 <= y && y < 3)
			px := dst.data[(y * 4 + x) * 4:(y * 4 + x) * 4 + 4]
			expected := [4]u8{0xFF, 0xFF, 0xFF, 0xFF} if inside else [4]u8{0, 0, 0, 0}
			testing.expectf(t, slice.equal(px, expected[:]), "(%v, %v)", x, y)
		}
	}
}

// (source, destination, source point, destination point, size)
Copy_Case :: struct {
	src:    ^Premultiplied_Image,
	dst:    ^Premultiplied_Image,
	src_pt: [2]u32,
	dst_pt: [2]u32,
	size:   [2]u32,
}

@(test)
bitmap__tests__copy_rejects_a_rectangle_outside_either_image :: proc(t: ^testing.T) {
	testkit.begin(t)
	small := bitmap_image_make(Premultiplied, {5, 5})
	defer bitmap_image_destroy(&small)
	large := bitmap_image_make(Premultiplied, {10, 10})
	defer bitmap_image_destroy(&large)
	max_ := max(u32)
	// (source, destination, source point, destination point, size)
	cases := [?]Copy_Case {
		{&small, &large, {0, 0}, {0, 0}, {6, 1}},
		{&small, &large, {0, 0}, {0, 0}, {1, 6}},
		{&small, &large, {1, 1}, {0, 0}, {5, 1}},
		{&small, &large, {1, 1}, {0, 0}, {1, 5}},
		{&large, &small, {0, 0}, {0, 0}, {6, 1}},
		{&large, &small, {0, 0}, {0, 0}, {1, 6}},
		{&large, &small, {0, 0}, {1, 1}, {5, 1}},
		{&large, &small, {0, 0}, {1, 1}, {1, 5}},
		// Points and sizes whose sums overflow.
		{&large, &large, {max_, 0}, {0, 0}, {1, 1}},
		{&large, &large, {0, max_}, {0, 0}, {1, 1}},
		{&large, &large, {0, 0}, {max_, 0}, {1, 1}},
		{&large, &large, {0, 0}, {0, max_}, {1, 1}},
		{&large, &large, {1, 0}, {0, 0}, {max_, 1}},
		{&large, &large, {0, 1}, {0, 0}, {1, max_}},
		{&large, &large, {0, 0}, {1, 0}, {max_, 1}},
		{&large, &large, {0, 0}, {0, 1}, {1, max_}},
	}
	for c in cases {
		dst := bitmap_image_clone(c.dst)
		defer bitmap_image_destroy(&dst)
		result := bitmap_image_copy(c.src, &dst, c.src_pt, c.dst_pt, {c.size.x, c.size.y})
		testing.expectf(t, result == .Outside_Image, "%v %v %v into %v", c.src_pt, c.dst_pt, c.size, dst.size)
	}
}

@(test)
bitmap__tests__clear_zeroes_the_rectangle_inside_the_image :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := bitmap_image_make(Premultiplied, {3, 3})
	defer bitmap_image_destroy(&image)
	bitmap_image_fill(&image, 7)
	err := bitmap_image_clear(&image, [2]u32{1, 1}, {2, 2})
	if !testing.expect_value(t, err, Image_Error.None) {
		return
	}
	sevens_16 := [16]u8 {
		0 ..< 16 = 7,
	}
	zeros_8 := [8]u8{}
	sevens_4 := [4]u8 {
		0 ..< 4 = 7,
	}
	testing.expect(t, slice.equal(image.data[0:16], sevens_16[:]))
	testing.expect(t, slice.equal(image.data[16:24], zeros_8[:]))
	testing.expect(t, slice.equal(image.data[24:28], sevens_4[:]))
	testing.expect(t, slice.equal(image.data[28:36], zeros_8[:]))
	testing.expect_value(t, bitmap_image_clear(&image, [2]u32{2, 2}, {2, 2}), Image_Error.Outside_Image)

	empty := bitmap_image_default(Premultiplied)
	defer bitmap_image_destroy(&empty)
	testing.expect_value(t, bitmap_image_clear(&empty, [2]u32{0, 0}, {1, 1}), Image_Error.No_Pixels)
	testing.expect_value(t, bitmap_image_clear(&empty, [2]u32{0, 0}, {0, 1}), Image_Error.None)
}

@(test)
bitmap__tests__an_image_with_too_few_bytes_is_invalid_and_never_read_past_its_end :: proc(t: ^testing.T) {
	testkit.begin(t)
	area := Size{2, 2}
	full := bitmap_image_make(Premultiplied, area)
	defer bitmap_image_destroy(&full)
	// The bytes of the second size are past `int`.
	for size in ([]Size{area, {1 << 31, 1 << 31}}) {
		short := Premultiplied_Image{size, slice.clone_to_dynamic([]u8{7, 7, 7, 7})}
		defer bitmap_image_destroy(&short)
		testing.expect(t, !bitmap_image_valid(&short))
		testing.expect_value(t, bitmap_image_copy(&short, &full, {}, {}, area), Image_Error.Wrong_Length)
		testing.expect_value(t, bitmap_image_copy(&full, &short, {}, {}, area), Image_Error.Wrong_Length)
		testing.expect_value(t, bitmap_image_clear(&short, {}, area), Image_Error.Wrong_Length)
		bitmap_image_fill(&short, 1)
		testing.expect(t, slice.equal(short.data[:], []u8{7, 7, 7, 7}))
		bitmap_image_resize(&short, {1, 1})
		testing.expect(t, slice.equal(short.data[:], []u8{0, 0, 0, 0}))
	}
}

@(test)
bitmap__tests__equality_ignores_bytes_past_the_pixels :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := Bitmap_Image(Premultiplied) {
		size = {1, 1},
		data = slice.clone_to_dynamic([]u8{1, 2, 3, 4}),
	}
	defer bitmap_image_destroy(&a)
	longer := Bitmap_Image(Premultiplied) {
		size = {1, 1},
		data = slice.clone_to_dynamic([]u8{1, 2, 3, 4, 9}),
	}
	defer bitmap_image_destroy(&longer)
	testing.expect(t, bitmap_image_equal(&a, &longer))
	other := Bitmap_Image(Premultiplied) {
		size = {1, 1},
		data = slice.clone_to_dynamic([]u8{1, 2, 3, 5}),
	}
	defer bitmap_image_destroy(&other)
	testing.expect(t, !bitmap_image_equal(&a, &other))
}

// `mln_wire.to_bytes` through this package's `wire_write` group; mln_wire's
// own knows only mln_wire's types.
to_bytes :: proc(value: ^$T) -> (bytes_: [dynamic]u8, err: Maybe(string)) {
	w := mln_wire.writer_make()
	wire_write(value, &w)
	return mln_wire.writer_finish(w)
}

// `mln_wire.from_slice` through this package's `wire_read` group.
from_slice :: proc($T: typeid, bytes_: []u8) -> (value: T, err: mln_wire.Error) {
	r := mln_wire.Reader {
		bytes = bytes_,
	}
	read, read_ok := wire_read(T, &r)
	switch {
	case read_ok && len(r.bytes) != 0:
		return read, mln_wire.Error("bytes after the end")
	case read_ok:
		return read, ""
	}
	return {}, mln_wire.reader_error(&r)
}

@(test)
bitmap__tests__only_pixels_that_fill_their_image_cross_the_wire :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := Bitmap_Image(Premultiplied) {
		size = {1, 1},
		data = slice.clone_to_dynamic([]u8{1, 2, 3, 4}),
	}
	defer bitmap_image_destroy(&image)
	bytes_, err := to_bytes(&image)
	defer delete(bytes_)
	if !testing.expect(t, err == nil) {
		return
	}
	read, read_err := from_slice(Premultiplied_Image, bytes_[:])
	defer bitmap_image_destroy(&read)
	if !testing.expect_value(t, read_err, mln_wire.Error("")) {
		return
	}
	testing.expect(t, bitmap_image_equal(&read, &image))

	short := Bitmap_Image(Premultiplied) {
		size = {2, 1},
		data = slice.clone_to_dynamic([]u8{1, 2, 3, 4}),
	}
	defer bitmap_image_destroy(&short)
	short_bytes, short_err := to_bytes(&short)
	defer delete(short_bytes)
	if !testing.expect(t, short_err == nil) {
		return
	}
	short_read, short_read_err := from_slice(Premultiplied_Image, short_bytes[:])
	defer bitmap_image_destroy(&short_read)
	testing.expect(t, short_read_err != "")
}

// The texts of an `Image_Error` and of an image.
@(test)
port__bitmap__texts_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := bitmap_image_make(Premultiplied, {2, 1})
	defer bitmap_image_destroy(&image)
	b := strings.builder_make(context.temp_allocator)
	bitmap_image_debug_format(&b, &image)
	testing.expect_value(
		t,
		strings.to_string(b),
		"Image { mode: Premultiplied, size: Size { width: 2, height: 1 }, data.len(): 8 }",
	)
	texts := [Image_Error]string {
		.None          = "",
		.Wrong_Length  = "the pixels don't match the image's size",
		.No_Pixels     = "the image has no pixels",
		.Outside_Image = "the rectangle is outside the image",
	}
	for text, err in texts {
		strings.builder_reset(&b)
		image_error_format(&b, err)
		testing.expect_value(t, strings.to_string(b), text)
	}
}

// Tests of random input, whose results are compared by hash with those of the
// oracle.

FNV_OFFSET :: u64(0xcbf29ce484222325)

fnv_u64 :: proc(hash_: ^u64, value: u64) {
	bytes_ := transmute([8]u8)u64le(value)
	for b in bytes_ {
		hash_^ = (hash_^ ~ u64(b)) * 0x100000001b3
	}
}

SEED :: u64(0x9e3779b97f4a7c15)

// The oracle's xorshift64.
rng_next :: proc(state: ^u64) -> u64 {
	state^ ~= state^ << 13
	state^ ~= state^ >> 7
	state^ ~= state^ << 17
	return state^
}

rng_size :: proc(state: ^u64) -> Size {
	width := u32(rng_next(state) % 6)
	return {width, u32(rng_next(state) % 6)}
}

rng_point :: proc(state: ^u64) -> [2]u32 {
	x := u32(rng_next(state) % 4)
	return {x, u32(rng_next(state) % 4)}
}

// An image of random bytes.
rng_image :: proc(state: ^u64, size: Size) -> Unassociated_Image {
	image := bitmap_image_make(Unassociated, size)
	for &b in image.data {
		b = u8(rng_next(state) & 0xff)
	}
	return image
}

// Copies, clears and resizes of random rectangles of random small images,
// byte for byte.
@(test)
port__bitmap__random_edits_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := SEED
	hash_, lengths := FNV_OFFSET, FNV_OFFSET
	for _ in 0 ..< 50_000 {
		a := rng_size(&state)
		b := rng_size(&state)
		src := rng_image(&state, a)
		defer bitmap_image_destroy(&src)
		dst := rng_image(&state, b)
		defer bitmap_image_destroy(&dst)
		from := rng_point(&state)
		to := rng_point(&state)
		pt := rng_point(&state)
		fnv_u64(&hash_, u64(bitmap_image_copy(&src, &dst, from, to, rng_size(&state))))
		fnv_u64(&hash_, u64(bitmap_image_clear(&dst, pt, rng_size(&state))))
		for byte_ in dst.data {
			fnv_u64(&hash_, u64(byte_))
		}
		bitmap_image_resize(&dst, rng_size(&state))
		for byte_ in dst.data {
			fnv_u64(&hash_, u64(byte_))
		}
		fnv_u64(&lengths, u64(len(dst.data)))
	}
	testing.expect_value(t, hash_, 0xb2e4ec3118f3f92a)
	testing.expect_value(t, lengths, 0x6bc5bce3e15d6ee1)
}

// Whose bytes an image owns, and which images are equal.
@(test)
port__bitmap__a_shared_image_and_short_buffers :: proc(t: ^testing.T) {
	testkit.begin(t)
	shared := shared_premultiplied_image_create(bitmap_image_make(Premultiplied, {1, 1}))
	copy_: ^Shared_Premultiplied_Image
	{
		// The copy comes from the block's allocator.
		context.allocator = runtime.panic_allocator()
		copy_ = shared_premultiplied_image_clone(shared)
	}
	copy_.premultiplied_image.data[0] = 9
	testing.expect(t, !bitmap_image_equal(&shared.premultiplied_image, &copy_.premultiplied_image))
	support.arc_release(copy_)
	support.arc_release(shared)

	// A buffer shorter than its size counts whole, and a size alone tells two
	// images apart.
	short := Bitmap_Image(Premultiplied) {
		size = {2, 1},
		data = slice.clone_to_dynamic([]u8{1, 2}),
	}
	defer bitmap_image_destroy(&short)
	other := Bitmap_Image(Premultiplied) {
		size = {2, 1},
		data = slice.clone_to_dynamic([]u8{1, 3}),
	}
	defer bitmap_image_destroy(&other)
	testing.expect(t, !bitmap_image_equal(&short, &other))
	wide := bitmap_image_make(Exclusive, {2, 1})
	defer bitmap_image_destroy(&wide)
	tall := bitmap_image_make(Exclusive, {1, 2})
	defer bitmap_image_destroy(&tall)
	testing.expect(t, !bitmap_image_equal(&wide, &tall))

	// Without pixels there is nothing to fill, copy or clear, whatever the
	// size says, and a resize to the same size leaves the buffer alone.
	hollow := Bitmap_Image(Exclusive) {
		size = {1, 1},
		data = make([dynamic]u8),
	}
	defer bitmap_image_destroy(&hollow)
	bitmap_image_fill(&hollow, 1)
	unit := Size{1, 1}
	testing.expect_value(t, bitmap_image_copy(&hollow, &wide, {0, 0}, {0, 0}, unit), Image_Error.No_Pixels)
	testing.expect_value(t, bitmap_image_copy(&wide, &hollow, {0, 0}, {0, 0}, unit), Image_Error.No_Pixels)
	bitmap_image_resize(&hollow, unit)
	testing.expect_value(t, len(hollow.data), 0)

	// The zero value, which has no allocator, grows from the caller's.
	zero: Alpha_Image
	defer bitmap_image_destroy(&zero)
	bitmap_image_fill(&zero, 1)
	bitmap_image_resize(&zero, {2, 2})
	testing.expect(t, len(zero.data) == 4 && slice.all_of(zero.data[:], 0))
}

@(test)
port__bitmap__a_read_says_why_it_failed :: proc(t: ^testing.T) {
	testkit.begin(t)
	short := Bitmap_Image(Premultiplied) {
		size = {2, 1},
		data = slice.clone_to_dynamic([]u8{1, 2, 3, 4}),
	}
	defer bitmap_image_destroy(&short)
	bytes_, _ := to_bytes(&short)
	defer delete(bytes_)
	_, err := from_slice(Premultiplied_Image, bytes_[:])
	testing.expect_value(t, err, mln_wire.Error("pixels that don't fill their image"))
}

// The text of an image names its alpha mode.
@(test)
port__bitmap__a_text_names_the_alpha_mode :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_text :: proc(t: ^testing.T, $M: typeid, text: string, loc := #caller_location) {
		image := bitmap_image_make(M, {2, 1})
		defer bitmap_image_destroy(&image)
		b := strings.builder_make(context.temp_allocator)
		bitmap_image_debug_format(&b, &image)
		testing.expect_value(t, strings.to_string(b), text, loc = loc)
	}
	expect_text(t, Unassociated, "Image { mode: Unassociated, size: Size { width: 2, height: 1 }, data.len(): 8 }")
	expect_text(t, Exclusive, "Image { mode: Exclusive, size: Size { width: 2, height: 1 }, data.len(): 2 }")
}
