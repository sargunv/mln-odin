#+test
#+private file
package mln_style

import "base:runtime"
import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"

// An image of `width` by `height` pixels, with no `sdf` or text fit. Takes
// ownership of the stretches; the error text lives in temp memory.
image :: proc(
	width, height: u32,
	pixel_ratio: f32,
	stretch_x: Image_Stretches,
	stretch_y: Image_Stretches,
	content: Maybe(Image_Content),
) -> (
	style_image: Style_Image,
	err: Maybe(string),
) {
	pixels := bitmap_image_make(Premultiplied, {width, height})
	made, made_err := style_image_make(
		strings.clone("test"),
		pixels,
		pixel_ratio,
		false,
		stretch_x,
		stretch_y,
		content,
		nil,
		nil,
	)
	if made_err != nil {
		return {}, made_err.message
	}
	return made, nil
}

content :: proc(left, top, right, bottom: f32) -> Image_Content {
	return Image_Content{left = left, top = top, right = right, bottom = bottom}
}

// `vec![..]` of stretches, from `context.allocator`.
stretches :: proc(parts: ..Image_Stretch) -> Image_Stretches {
	return slice.clone_to_dynamic(parts)
}

@(test)
image__tests__an_invalid_image_is_refused_with_a_reason :: proc(t: ^testing.T) {
	testkit.begin(t)
	stretch_x := "stretchX is out of bounds or overlapping"
	stretch_y := "stretchY is out of bounds or overlapping"
	Case :: struct {
		name:   string,
		result: Style_Image,
		err:    Maybe(string),
		error:  string,
	}
	cases: [10]Case
	{
		result, err := image(0, 16, 2.0, stretches(), stretches(), nil)
		cases[0] = {"no width", result, err, "dimensions may not be zero"}
	}
	{
		result, err := image(16, 0, 2.0, stretches(), stretches(), nil)
		cases[1] = {"no height", result, err, "dimensions may not be zero"}
	}
	{
		result, err := image(16, 16, 0.0, stretches(), stretches(), nil)
		cases[2] = {"no pixel ratio", result, err, "pixelRatio may not be <= 0"}
	}
	{
		result, err := image(16, 16, 1.0, stretches({-1.0, 3.0}), stretches(), nil)
		cases[3] = {"a stretch before the left", result, err, stretch_x}
	}
	{
		result, err := image(16, 16, 1.0, stretches({0.0, 3.0}, {2.0, 4.0}), stretches(), nil)
		cases[4] = {"overlapping stretches", result, err, stretch_x}
	}
	{
		result, err := image(16, 16, 1.0, stretches(), stretches({14.0, 20.0}), nil)
		cases[5] = {"a stretch past the bottom", result, err, stretch_y}
	}
	{
		result, err := image(16, 16, 1.0, stretches(), stretches({4.0, 8.0}, {2.0, 3.0}), nil)
		cases[6] = {"unsorted stretches", result, err, stretch_y}
	}
	{
		result, err := image(16, 16, 1.0, stretches(), stretches(), content(0.0, 0.0, 24.0, 28.0))
		cases[7] = {"content past the corner", result, err, "content area is invalid"}
	}
	{
		result, err := image(16, 16, 1.0, stretches(), stretches(), content(14.0, 14.0, 12.0, 10.0))
		cases[8] = {"inverted content", result, err, "content area is invalid"}
	}
	{
		result, err := image(16, 16, 1.0, stretches(), stretches(), content(-2.0, -8.0, 12.0, 10.0))
		cases[9] = {"content before the corner", result, err, "content area is invalid"}
	}
	for &c in cases {
		message, refused := c.err.?
		testing.expectf(t, refused && message == c.error, "%v", c.name)
		style_image_destroy(&c.result)
	}
}

@(test)
image__tests__pixels_that_do_not_fill_the_image_are_refused :: proc(t: ^testing.T) {
	testkit.begin(t)
	for bytes_ in ([]int{0, 4, 15}) {
		pixels := Premultiplied_Image{{2, 2}, make([dynamic]u8, bytes_)}
		made, err := style_image_make(strings.clone("test"), pixels, 1.0, false, {}, {}, nil, nil, nil)
		defer style_image_destroy(&made)
		if testing.expectf(t, err != nil, "%d bytes are too few", bytes_) {
			testing.expectf(
				t,
				err.message == "the pixels do not fill the image's dimensions",
				"%d bytes: %s",
				bytes_,
				err.message,
			)
		}
	}
}

@(test)
image__tests__a_valid_image_keeps_its_stretches_and_content :: proc(t: ^testing.T) {
	testkit.begin(t)
	style_image, err := image(
		20,
		12,
		1.5,
		stretches({2.0, 14.0}),
		stretches({0.0, 4.0}, {8.0, 12.0}),
		content(2.0, 2.0, 14.0, 10.0),
	)
	defer style_image_destroy(&style_image)
	if !testing.expect(t, err == nil) {
		return
	}
	testing.expect(t, Size{20, 12} == style_image_size(&style_image) && 1.5 == style_image.pixel_ratio)
	testing.expect(t, slice.equal([]Image_Stretch{{2.0, 14.0}}, style_image.stretch_x[:]))
	testing.expect(t, slice.equal([]Image_Stretch{{0.0, 4.0}, {8.0, 12.0}}, style_image.stretch_y[:]))
	testing.expect_value(t, Maybe(Image_Content)(content(2.0, 2.0, 14.0, 10.0)), style_image.content)
}

// An image, its copy and the last reference to one are freed.
@(test)
port__image__a_clone_owns_its_contents :: proc(t: ^testing.T) {
	testkit.begin(t)
	style_image, err := image(
		20,
		12,
		1.5,
		stretches({2.0, 14.0}),
		stretches({0.0, 4.0}, {8.0, 12.0}),
		content(2.0, 2.0, 14.0, 10.0),
	)
	if !testing.expect(t, err == nil) {
		return
	}
	shared := support.arc_create(style_image, style_image_destroy)
	clone := style_image_clone(shared)
	defer style_image_destroy(&clone)
	support.arc_release(shared)
	testing.expect_value(t, clone.arc, support.Arc{})
	testing.expect(t, clone.id == "test" && len(clone.stretch_x) == 1 && len(clone.stretch_y) == 2)
	pixels := style_image_pixels(&clone)
	testing.expect(t, pixels != nil && bitmap_image_bytes(pixels) == 20 * 12 * 4 && !style_image_is_dynamic(&clone))

	dynamic_, dynamic_err := style_image_make(strings.clone("d"), {3, 4}, 1.0, true, {}, {}, nil, nil, nil)
	defer style_image_destroy(&dynamic_)
	testing.expect(t, dynamic_err == nil && style_image_is_dynamic(&dynamic_) && style_image_pixels(&dynamic_) == nil)
	testing.expect_value(t, style_image_size(&dynamic_), {3, 4})
	empty, empty_err := style_image_make(strings.clone("e"), {3, 0}, 1.0, true, {}, {}, nil, nil, nil)
	defer style_image_destroy(&empty)
	testing.expect(t, empty_err != nil && empty_err.kind == .Invalid_Argument)
}

// The hashes of the tests below come from the oracle.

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

rng_stretches :: proc(state: ^u64) -> Image_Stretches {
	out := make(Image_Stretches)
	count := rng_next(state) % 3
	for _ in 0 ..< count {
		start := f32(rng_next(state) % 10) / 2.0 - 0.5
		append(&out, Image_Stretch{start, start + f32(rng_next(state) % 5) / 2.0 - 0.5})
	}
	return out
}

// What random sizes, ratios, stretches and content areas, on and around each
// limit, are refused for.
@(test)
port__image__random_images_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	ratios := [11]f32{1.0, 1.0, 1.0, 2.0, 0.5, 1.0, 1.0, 0.0, -1.0, math.nan_f32(), math.inf_f32(1)}
	state := SEED
	hash_ := FNV_OFFSET
	made_count := 0
	for _ in 0 ..< 200_000 {
		width := u32(rng_next(&state) % 32 + 1) / 8
		size := Size{width, u32(rng_next(&state) % 32 + 4) / 8}
		source: Style_Image_Source = size
		if rng_next(&state) % 2 == 0 {
			source = bitmap_image_make(Premultiplied, size)
		}
		ratio := ratios[rng_next(&state) % 11]
		sides: [4]f32
		for &side in sides {
			side = f32(rng_next(&state) % 12) / 2.0 - 0.5
		}
		stretch_x := rng_stretches(&state)
		stretch_y := rng_stretches(&state)
		area: Maybe(Image_Content)
		if rng_next(&state) % 2 == 0 {
			area = content(sides[0], sides[1], sides[2], sides[3])
		}
		made, err := style_image_make(strings.clone("id"), source, ratio, false, stretch_x, stretch_y, area, nil, nil)
		if err == nil {
			made_count += 1
			fnv_u64(&hash_, u64(style_image_size(&made).width))
			style_image_destroy(&made)
		} else {
			for i in 0 ..< len(err.message) {
				fnv_u64(&hash_, u64(err.message[i]))
			}
		}
		if made_count % 256 == 0 {
			runtime.free_all(context.temp_allocator)
		}
	}
	testing.expect_value(t, made_count, 8903)
	testing.expect_value(t, hash_, 0x82973dc2c89b0566)
}

// A clone frees its contents with its own allocator, not the original's.
@(test)
port__image__a_clone_keeps_its_own_allocator :: proc(t: ^testing.T) {
	testkit.begin(t)
	style_image, err := image(2, 2, 1.0, stretches({0.0, 1.0}), stretches(), nil)
	defer style_image_destroy(&style_image)
	testing.expect(t, err == nil)
	clone := style_image_clone(&style_image, support.process_allocator())
	testing.expect_value(t, clone.contents_allocator, support.process_allocator())
	style_image_destroy(&clone)
}
