#+test
#+private file
package mln_engine

import "core:slice"
import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// What `decode_source` answers before it returns. Free the image with
// `mln_style.bitmap_image_destroy`.
decode_now :: proc(t: ^testing.T, data: []u8) -> Decode_Result {
	result: Maybe(Decode_Result)
	decode_source(data, support.task_make(&result, proc(slot: ^^Maybe(Decode_Result), r: Decode_Result) {
			slot^^ = r
		}))
	answer, answered := result.?
	if !answered {
		testing.fail_now(t, "the default decoder answers before returning")
	}
	return answer
}

@(test)
image__decoder__tests__native_decoder_answers_at_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	unsupported := decode_now(t, transmute([]u8)string("GIF89a"))
	if testing.expect(t, unsupported.err != nil) {
		testing.expect_value(t, unsupported.err.message, UNSUPPORTED)
	}
	pixel := mln_style.Bitmap_Image(mln_style.Premultiplied) {
		size = {1, 1},
		data = slice.clone_to_dynamic([]u8{64, 0, 0, 128}),
	}
	defer mln_style.bitmap_image_destroy(&pixel)
	png_ := encode_png(&pixel)
	defer delete(png_)
	image := decode_now(t, png_[:])
	defer mln_style.bitmap_image_destroy(&image.value)
	testing.expect(t, image.err == nil)
	testing.expect(t, slice.equal(image.value.data[:], []u8{64, 0, 0, 128}))
}

// The PNG of one pixel, `{64, 0, 0, 128}` premultiplied. Free it with `delete`.
half_red_png :: proc() -> [dynamic]u8 {
	pixel := mln_style.Bitmap_Image(mln_style.Premultiplied) {
		size = {1, 1},
		data = slice.clone_to_dynamic([]u8{64, 0, 0, 128}),
	}
	defer mln_style.bitmap_image_destroy(&pixel)
	return encode_png(&pixel)
}

@(test)
port__image__decoder__payloads_of_either_kind_decode :: proc(t: ^testing.T) {
	testkit.begin(t)
	decode :: proc(
		t: ^testing.T,
		payload: mln_wire.Payload,
		/* own */
	) -> Decode_Result {
		payload := payload
		defer mln_wire.payload_destroy(&payload)
		result: Maybe(Decode_Result)
		decode_payload(&payload, support.task_make(&result, proc(slot: ^^Maybe(Decode_Result), r: Decode_Result) {
				slot^^ = r
			}))
		answer, answered := result.?
		testing.expect(t, answered)
		return answer
	}
	for payload in ([]mln_wire.Payload{half_red_png(), mln_wire.shared_bytes_create(half_red_png())}) {
		image := decode(t, payload)
		defer mln_style.bitmap_image_destroy(&image.value)
		testing.expect(t, image.err == nil)
		testing.expect(t, slice.equal(image.value.data[:], []u8{64, 0, 0, 128}))
	}
	unsupported := decode(t, slice.clone_to_dynamic([]u8{'G', 'I', 'F'}))
	testing.expect(t, mln_style.error_equal(unsupported.err, mln_style.error_unsupported(UNSUPPORTED)))
}

@(test)
port__image__decoder__rgba_is_premultiplied_or_straight :: proc(t: ^testing.T) {
	testkit.begin(t)
	decode :: proc(t: ^testing.T, data: []u8, premultiplied: bool) -> Decode_Rgba_Done_Result {
		result: Maybe(Decode_Rgba_Done_Result)
		decode_rgba(
			data,
			premultiplied,
			support.task_make(&result, proc(slot: ^^Maybe(Decode_Rgba_Done_Result), r: Decode_Rgba_Done_Result) {
					slot^^ = r
				}),
		)
		answer, answered := result.?
		testing.expect(t, answered)
		return answer
	}
	png_ := half_red_png()
	defer delete(png_)
	Case :: struct {
		premultiplied: bool,
		red:           u8,
	}
	for c in ([]Case{{true, 64}, {false, 128}}) {
		image := decode(t, png_[:], c.premultiplied)
		defer delete(image.value.pixels)
		testing.expect(t, image.err == nil)
		testing.expect_value(t, image.value.size, {1, 1})
		testing.expect(t, slice.equal(image.value.pixels[:], []u8{c.red, 0, 0, 128}))
	}
	unsupported := decode(t, transmute([]u8)string("GIF89a"), true)
	testing.expect(t, mln_style.error_equal(unsupported.err, mln_style.error_unsupported(UNSUPPORTED)))
	corrupt := decode(t, png_[:20], true)
	testing.expect(t, corrupt.err != nil && corrupt.value.pixels == nil)
}

// Copying and destroying the frames and snapshots of image_frame.odin.

// A frame of one pixel. Free it with `image_frame_destroy`.
pixel_frame :: proc() -> Image_Frame {
	return Image_Frame(
		mln_style.Bitmap_Image(mln_style.Premultiplied) {
			size = {1, 1},
			data = slice.clone_to_dynamic([]u8{1, 2, 3, 4}),
		},
	)
}

@(test)
port__image__frame__copies_share_a_texture_and_own_their_pixels :: proc(t: ^testing.T) {
	testkit.begin(t)
	pixels := pixel_frame()
	copied := image_frame_clone(&pixels)
	image_frame_destroy(&pixels)
	image_frame_destroy(&pixels)
	testing.expect(t, !image_frame_is_gpu(&copied))
	testing.expect_value(t, image_frame_size(&copied), {1, 1})
	copied_pixels, ok := copied.(mln_style.Premultiplied_Image)
	testing.expect(t, ok && slice.equal(copied_pixels.data[:], []u8{1, 2, 3, 4}))
	image_frame_destroy(&copied)

	image := mln_gfx.gpu_image_create(int(7))
	weak := support.arc_downgrade(image)
	defer support.weak_release(&weak)
	alive :: proc(weak: ^mln_gfx.Weak_Gpu_Image) -> bool {
		upgraded := support.weak_upgrade(weak^)
		support.arc_release(upgraded)
		return upgraded != nil
	}
	region: mln_gfx.Texture_Region
	region.size.width, region.size.height = 3, 2
	texture := Image_Frame(Image_Frame_Texture{source = image, region = region})
	shared := image_frame_clone(&texture)
	testing.expect(t, image_frame_is_gpu(&texture))
	testing.expect_value(t, image_frame_size(&shared), {3, 2})
	image_frame_destroy(&texture)
	testing.expect(t, alive(&weak))
	image_frame_destroy(&shared)
	testing.expect(t, !alive(&weak))
}

@(test)
port__image__frame__a_shared_snapshot_is_copied_on_write :: proc(t: ^testing.T) {
	testkit.begin(t)
	frames := make(Image_Frames)
	frames[owned_string("a")] = shared_image_frame_create(pixel_frame())
	snapshot := shared_image_frames_create(frames)
	other := support.arc_clone(snapshot)
	changed := support.arc_make_unique(&other, shared_image_frames_clone)
	testing.expect(t, changed != snapshot)
	testing.expect(t, changed.image_frames["a"] == snapshot.image_frames["a"])
	changed.image_frames[owned_string("b")] = shared_image_frame_create(pixel_frame())
	testing.expect_value(t, len(snapshot.image_frames), 1)
	support.arc_release(snapshot)
	testing.expect_value(t, len(other.image_frames), 2)
	support.arc_release(other)
}

// An owned copy of `s`, as the keys of a snapshot are.
owned_string :: proc(s: string) -> string {
	return string(slice.clone(transmute([]u8)s))
}

@(test)
port__image__frame__targets_are_compared_by_kind_and_id :: proc(t: ^testing.T) {
	testkit.begin(t)
	hash_of :: proc(target: ^Dynamic_Image_Target) -> u64 {
		h: support.Hasher
		dynamic_image_target_hash(target, &h)
		return support.hasher_finish(&h)
	}
	style_image := Dynamic_Image_Target(Dynamic_Image_Target_Style_Image("a"))
	image_source := Dynamic_Image_Target(Dynamic_Image_Target_Image_Source("a"))
	copied := dynamic_image_target_clone(&style_image)
	defer dynamic_image_target_destroy(&copied)
	testing.expect(t, dynamic_image_target_equal(&copied, &style_image))
	testing.expect_value(t, hash_of(&copied), hash_of(&style_image))
	testing.expect(t, !dynamic_image_target_equal(&copied, &image_source))
	testing.expect(t, hash_of(&copied) != hash_of(&image_source))
}
