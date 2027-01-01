#+test
#+private file
package mln_engine

import "core:slice"
import "core:testing"

import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// `count` bytes of `value`.
filled :: proc(value: u8, count: int) -> [dynamic]u8 {
	bytes_ := make([dynamic]u8, count)
	slice.fill(bytes_[:], value)
	return bytes_
}

an_atlas_page_retries_its_pixels_after_a_gpu_failure :: proc(t: ^testing.T, creation: bool) {
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	context_ := draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
	defer draw_context_destroy(&context_)
	page := dynamic_texture_make({64, 64}, .Alpha)
	defer dynamic_texture_destroy(&page)
	testing.expect(t, testkit.maybe(dynamic_texture_add_image(&page, filled(42, 64), {8, 8}, 0)) != nil)
	testing.expect(t, testkit.maybe(dynamic_texture_add_image(&page, filled(24, 64), {8, 8}, 0)) != nil)

	error := mln_gfx.Gpu_Error_Out_Of_Memory("atlas")
	if creation {
		gpu.next_texture_creation_error = error
	} else {
		gpu.next_texture_write_error = error
	}
	dynamic_texture_upload(&page, &gpu.gpu, &context_)
	testing.expect(t, resources_device_take_failure(&context_.device) != nil)
	// One upload writes both adjacent bins, so its failure keeps both for the
	// next frame.
	testing.expect_value(t, len(dynamic_texture_queued_uploads(&page)), 2)

	dynamic_texture_upload(&page, &gpu.gpu, &context_)
	testing.expect(t, !resources_device_failed(&context_.device))
	testing.expect_value(t, len(dynamic_texture_queued_uploads(&page)), 0)
	testing.expect_value(t, context_.device.stats.texture_update_bytes, 128)
}

@(test)
draw__dynamic_texture__tests__an_atlas_page_retries_its_pixels_after_a_gpu_failure__case_1_creation :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	an_atlas_page_retries_its_pixels_after_a_gpu_failure(t, true)
}

@(test)
draw__dynamic_texture__tests__an_atlas_page_retries_its_pixels_after_a_gpu_failure__case_2_upload :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	an_atlas_page_retries_its_pixels_after_a_gpu_failure(t, false)
}

@(test)
draw__dynamic_texture__tests__bin_ids_are_nonzero_and_do_not_wrap :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, Dynamic_Texture_Bin_Id(0), 0)
	last := Dynamic_Texture_Bin_Id(max(u32))
	testing.expect(t, last != 0)
	testing.expect_value(t, dynamic_texture_bin_id_next(last), 0)
}

@(test)
draw__dynamic_texture__tests__reserve_size_allocates_fresh_ids_and_reuses_explicit_ids :: proc(t: ^testing.T) {
	testkit.begin(t)
	texture := dynamic_texture_make({64, 64}, .Alpha)
	defer dynamic_texture_destroy(&texture)
	size := mln_style.Size{8, 8}
	first, has_first := dynamic_texture_reserve_size(&texture, size, 0)
	testing.expect(t, has_first, "first bin")
	second, has_second := dynamic_texture_reserve_size(&texture, size, 0)
	testing.expect(t, has_second, "second bin")
	reused, has_reused := dynamic_texture_reserve_size(&texture, size, first.id)
	testing.expect(t, has_reused, "existing bin")

	testing.expect_value(t, first.id, Dynamic_Texture_Bin_Id(1))
	testing.expect_value(t, second.id, Dynamic_Texture_Bin_Id(2))
	testing.expect_value(t, reused.id, first.id)
	testing.expect(t, !reused.needs_upload)
	testing.expect_value(t, reused.rectangle, first.rectangle)
}

@(test)
draw__dynamic_texture__tests__an_atlas_page_retries_gpu_copies_after_a_transient_failure :: proc(t: ^testing.T) {
	testkit.begin(t)
	Stub_Image :: struct {}

	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	context_ := draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
	defer draw_context_destroy(&context_)
	page := dynamic_texture_make({64, 64}, .Rgba)
	defer dynamic_texture_destroy(&page)
	bin, has_bin := dynamic_texture_reserve_size(&page, {12, 12}, 0)
	testing.expect(t, has_bin)
	frame := shared_image_frame_create(
		Image_Frame_Texture{source = mln_gfx.gpu_image_create(Stub_Image{}), region = {x = 0, y = 0, size = {8, 8}}},
	)
	defer support.arc_release(frame)
	dynamic_texture_queue_frame(&page, bin.id, bin.rectangle, frame, 2, false)

	gpu.next_texture_write_error = mln_gfx.Gpu_Error_Out_Of_Memory("copy")
	dynamic_texture_upload(&page, &gpu.gpu, &context_)
	testing.expect(t, resources_device_take_failure(&context_.device) != nil)
	testing.expect(t, dynamic_texture_queued_copies(&page, bin.id) != nil)

	dynamic_texture_upload(&page, &gpu.gpu, &context_)
	testing.expect(t, !resources_device_failed(&context_.device))
	testing.expect(t, dynamic_texture_queued_copies(&page, bin.id) == nil)
}

// Ids order as numbers, handles compare by id alone, a cloned entry equals its
// original, a glyph's shares the glyph, and destroying it gives the glyph back.
@(test)
port__draw__dynamic_texture__queued_pixels_and_handles_compare_as_rust_derives :: proc(t: ^testing.T) {
	testkit.begin(t)
	first := DYNAMIC_TEXTURE_BIN_ID_FIRST
	testing.expect_value(t, slice.cmp(first, dynamic_texture_bin_id_next(first)), slice.Ordering.Less)
	testing.expect_value(t, slice.cmp(first, first), slice.Ordering.Equal)

	one := Texture_Handle {
		id = 1,
		rectangle = {w = 8, h = 8},
		needs_upload = true,
	}
	other := Texture_Handle {
		id = 1,
	}
	testing.expect(t, texture_handle_equal(&one, &other))
	other.id = 2
	testing.expect(t, !texture_handle_equal(&one, &other))

	glyph := support.arc_create(
		Glyph{bitmap = mln_style.bitmap_image_make(mln_style.Exclusive, {8, 8})},
		glyph_destroy,
	)
	defer support.arc_release(glyph)
	pixels := [3]Queued_Pixels {
		Queued_Pixels_Transparent{padding = 2},
		filled(7, 4),
		Queued_Pixels_Glyph{glyph = support.arc_clone(glyph), padding = 2},
	}
	for &queued, i in pixels {
		clone := queued_pixels_clone(&queued)
		for &candidate, j in pixels {
			testing.expectf(t, queued_pixels_equal(&clone, &candidate) == (i == j), "%v against %v", i, j)
		}
		queued_pixels_destroy(&clone)
		queued_pixels_destroy(&clone)
	}
	testing.expect_value(t, support.arc_strong_count(glyph), 2)
	support.destroy_all(pixels[:], queued_pixels_destroy)
	testing.expect_value(t, support.arc_strong_count(glyph), 1)
}

// A fake Gpu that keeps the texels written to its textures, in rows of
// `width` texels of `stride` bytes, and the copies made from other textures.
Recorder :: struct {
	fake:   Fake_Gpu, // Owned.
	base:   ^mln_gfx.Gpu_VTable, // The fake's own.
	vtable: mln_gfx.Gpu_VTable,
	width:  int,
	stride: int,
	texels: [dynamic]u8, // Owned.
	// The regions of the writes that succeeded.
	writes: [dynamic]mln_gfx.Texture_Region, // Owned.
	copies: [dynamic]Recorder_Copy, // Owned.
}

Recorder_Copy :: struct {
	source:  rawptr, // The source's identity.
	regions: [dynamic]mln_gfx.Texture_Copy, // Owned.
}

UNWRITTEN :: u8(0xee)

// Sets `self`, which must not move after.
recorder_init :: proc(self: ^Recorder, width, height, stride: int) {
	self.fake = fake_gpu_default()
	self.base = self.fake.gpu.vtable
	self.vtable = self.base^
	self.width = width
	self.stride = stride
	self.texels = filled(UNWRITTEN, width * height * stride)
	self.writes = make([dynamic]mln_gfx.Texture_Region)
	self.copies = make([dynamic]Recorder_Copy)
	self.vtable.write_texture = proc(
		gpu: ^mln_gfx.Gpu,
		texture: mln_gfx.Texture_Id,
		region: mln_gfx.Texture_Region,
		data: []u8,
	) -> mln_gfx.Gpu_Error {
		self := container_of(container_of(gpu, Fake_Gpu, "gpu"), Recorder, "fake")
		self.base.write_texture(gpu, texture, region, data) or_return
		append(&self.writes, region)
		row := int(region.size.width) * self.stride
		for y in 0 ..< int(region.size.height) {
			at := ((int(region.y) + y) * self.width + int(region.x)) * self.stride
			copy(self.texels[at:][:row], data[y * row:][:row])
		}
		return nil
	}
	self.vtable.copy_texture = proc(
		gpu: ^mln_gfx.Gpu,
		texture: mln_gfx.Texture_Id,
		source: mln_gfx.Copy_Source,
		regions: []mln_gfx.Texture_Copy,
	) -> mln_gfx.Gpu_Error {
		self := container_of(container_of(gpu, Fake_Gpu, "gpu"), Recorder, "fake")
		append(&self.copies, Recorder_Copy{source.(^mln_gfx.Gpu_Image), slice.clone_to_dynamic(regions)})
		return self.base.copy_texture(gpu, texture, source, regions)
	}
	self.fake.gpu.vtable = &self.vtable
}

recorder_destroy :: proc(self: ^Recorder) {
	recorder_clear_copies(self)
	delete(self.copies)
	delete(self.writes)
	delete(self.texels)
	fake_gpu_destroy(&self.fake)
}

recorder_clear_copies :: proc(self: ^Recorder) {
	for call in self.copies {
		delete(call.regions)
	}
	clear(&self.copies)
}

// Expects each byte of the texel (x, y) of `rect` to be `expected(x, y)`, and
// fills them with `UNWRITTEN` again.
expect_bin :: proc(
	t: ^testing.T,
	recorder: ^Recorder,
	rect: Rect_U16,
	expected: proc(x, y: int) -> u8,
	loc := #caller_location,
) {
	for y in 0 ..< int(rect.h) {
		for x in 0 ..< int(rect.w) {
			at := ((int(rect.y) + y) * recorder.width + int(rect.x) + x) * recorder.stride
			for &byte_ in recorder.texels[at:][:recorder.stride] {
				testing.expectf(
					t,
					byte_ == expected(x, y),
					"(%v, %v): %v, not %v",
					x,
					y,
					byte_,
					expected(x, y),
					loc = loc,
				)
				byte_ = UNWRITTEN
			}
		}
	}
}

expect_unwritten :: proc(t: ^testing.T, recorder: ^Recorder, loc := #caller_location) {
	for byte_, i in recorder.texels {
		testing.expectf(t, byte_ == UNWRITTEN, "byte %v was written outside the bins", i, loc = loc)
	}
}

// A new bin of `width` × `height`.
reserve :: proc(t: ^testing.T, page: ^Dynamic_Texture, width, height: u32, loc := #caller_location) -> Texture_Handle {
	handle, ok := dynamic_texture_reserve_size(page, {width, height}, 0)
	testing.expect(t, ok, "a bin", loc = loc)
	return handle
}

// A glyph goes `padding` pixels in from its bin's corner, the rest of the bin
// clear, whatever the glyph before it left in the scratch; rows and columns the
// bin has no room for are left out.
@(test)
port__draw__dynamic_texture__a_glyph_is_padded_into_its_bin :: proc(t: ^testing.T) {
	testkit.begin(t)
	recorder: Recorder
	recorder_init(&recorder, 64, 64, 1)
	defer recorder_destroy(&recorder)
	context_ := draw_context_make(mln_gfx.gpu_caps(&recorder.fake.gpu)^)
	defer draw_context_destroy(&context_)
	page := dynamic_texture_make({64, 64}, .Alpha)
	defer dynamic_texture_destroy(&page)
	// A 3×2 bitmap whose pixel (x, y) is 1 + 3y + x.
	bitmap := mln_style.bitmap_image_make(mln_style.Exclusive, {3, 2})
	for &pixel, i in bitmap.data {
		pixel = u8(i + 1)
	}
	glyph := support.arc_create(Glyph{bitmap = bitmap}, glyph_destroy)
	defer support.arc_release(glyph)
	upload :: proc(
		t: ^testing.T,
		recorder: ^Recorder,
		context_: ^Draw_Context,
		page: ^Dynamic_Texture,
		glyph: ^Glyph,
		width, height: u32,
		expected: proc(x, y: int) -> u8,
		loc := #caller_location,
	) {
		handle := reserve(t, page, width, height)
		dynamic_texture_upload_glyph(page, support.arc_clone(glyph), 2, &handle)
		testing.expect(t, !handle.needs_upload)
		dynamic_texture_upload(page, &recorder.fake.gpu, context_)
		expect_bin(t, recorder, handle.rectangle, expected, loc)
		expect_unwritten(t, recorder, loc)
	}
	padded :: proc(x, y: int) -> u8 {
		inside := x >= 2 && x < 5 && y >= 2 && y < 4
		return u8(1 + 3 * (y - 2) + (x - 2)) if inside else 0
	}
	upload(t, &recorder, &context_, &page, glyph, 9, 8, padded)
	texture := draw_context_texture(&context_, dynamic_texture_texture(&page))
	sampler := texture.sampler
	testing.expect(t, sampler.filter == .Linear && sampler.wrap_u == .Clamp && sampler.wrap_v == .Clamp)
	testing.expect_value(t, texture.size, {64, 64})
	testing.expect_value(t, texture.format, mln_gfx.texture_format(.Alpha, .Unsigned_Byte))
	upload(t, &recorder, &context_, &page, glyph, 7, 6, padded)
	// A bin with room for the first row only, then for the first two columns, and
	// for none of the rows.
	upload(t, &recorder, &context_, &page, glyph, 7, 3, padded)
	upload(t, &recorder, &context_, &page, glyph, 4, 6, padded)
	upload(t, &recorder, &context_, &page, glyph, 7, 1, proc(x, y: int) -> u8 {return 0})
	testing.expect_value(t, support.arc_strong_count(glyph), 1)
}

// A cleared bin is cleared whole, or only its border where a copy fills the
// rest.
@(test)
port__draw__dynamic_texture__a_clear_covers_the_bin_or_the_border_of_a_copy :: proc(t: ^testing.T) {
	testkit.begin(t)
	Stub_Image :: struct {}
	recorder: Recorder
	recorder_init(&recorder, 160, 160, 4)
	defer recorder_destroy(&recorder)
	context_ := draw_context_make(mln_gfx.gpu_caps(&recorder.fake.gpu)^)
	defer draw_context_destroy(&context_)
	page := dynamic_texture_make({160, 160}, .Rgba)
	defer dynamic_texture_destroy(&page)
	// Taller than two of the steps of 64 rows that a clear takes.
	tall := reserve(t, &page, 10, 131)
	dynamic_texture_upload_clear(&page, 2, &tall)
	dynamic_texture_upload(&page, &recorder.fake.gpu, &context_)
	expect_bin(t, &recorder, tall.rectangle, proc(x, y: int) -> u8 {return 0})
	expect_unwritten(t, &recorder)

	bin := reserve(t, &page, 12, 11)
	rect := bin.rectangle
	dynamic_texture_upload_clear(&page, 2, &bin)
	frame := shared_image_frame_create(
		Image_Frame_Texture{source = mln_gfx.gpu_image_create(Stub_Image{}), region = {x = 5, y = 6, size = {8, 7}}},
	)
	defer support.arc_release(frame)
	dynamic_texture_queue_frame(&page, bin.id, rect, frame, 2, false)

	// A clear that fails keeps the copy, too, for the next upload.
	recorder.fake.next_texture_write_error = mln_gfx.Gpu_Error_Out_Of_Memory("clear")
	dynamic_texture_upload(&page, &recorder.fake.gpu, &context_)
	testing.expect_value(
		t,
		resources_device_take_failure(&context_.device),
		"Clearing an atlas bin failed: out of memory: clear",
	)
	testing.expect_value(t, len(recorder.copies), 0)
	testing.expect(t, dynamic_texture_queued_copies(&page, bin.id) != nil)
	slice.fill(recorder.texels[:], UNWRITTEN)

	dynamic_texture_upload(&page, &recorder.fake.gpu, &context_)
	testing.expect(t, !resources_device_failed(&context_.device))
	expect_bin(t, &recorder, rect, proc(x, y: int) -> u8 {
		inside := x >= 2 && x < 10 && y >= 2 && y < 9
		return UNWRITTEN if inside else 0
	})
	expect_unwritten(t, &recorder)
	if testing.expect_value(t, len(recorder.copies), 1) {
		copy_ := mln_gfx.Texture_Copy {
			source = {x = 5, y = 6, size = {8, 7}},
			x = u32(rect.x) + 2,
			y = u32(rect.y) + 2,
		}
		testing.expect(t, slice.equal(recorder.copies[0].regions[:], []mln_gfx.Texture_Copy{copy_}))
	}
	testing.expect(t, dynamic_texture_queued_copies(&page, bin.id) == nil)
	testing.expect_value(t, support.arc_strong_count(frame), 1)
}

// The copies from one texture go in one call, and those that fail for good are
// dropped.
@(test)
port__draw__dynamic_texture__copies_batch_by_source_and_permanent_failures_go :: proc(t: ^testing.T) {
	testkit.begin(t)
	Stub_Image :: struct {}
	recorder: Recorder
	recorder_init(&recorder, 64, 64, 4)
	defer recorder_destroy(&recorder)
	context_ := draw_context_make(mln_gfx.gpu_caps(&recorder.fake.gpu)^)
	defer draw_context_destroy(&context_)
	page := dynamic_texture_make({64, 64}, .Rgba)
	defer dynamic_texture_destroy(&page)
	shared := mln_gfx.gpu_image_create(Stub_Image{})
	other := mln_gfx.gpu_image_create(Stub_Image{})
	frames: [4]^Shared_Image_Frame
	for &frame, i in frames {
		source := support.arc_clone(other if i == 2 else shared)
		frame = shared_image_frame_create(
			Image_Frame_Texture{source = source, region = {x = u32(i), y = 0, size = {8, 8}}},
		)
	}
	defer for frame in frames {
		support.arc_release(frame)
	}
	shared_id, other_id := rawptr(shared), rawptr(other)
	support.arc_release(shared)
	support.arc_release(other)
	bins: [4]Texture_Handle
	for &bin, i in bins {
		bin = reserve(t, &page, 12, 12)
		dynamic_texture_queue_frame(&page, bin.id, bin.rectangle, frames[i], 2, false)
	}
	dynamic_texture_upload(&page, &recorder.fake.gpu, &context_)
	testing.expect(t, !resources_device_failed(&context_.device))
	testing.expect_value(t, len(recorder.copies), 2)
	for call in recorder.copies {
		testing.expect_value(t, len(call.regions), 3 if call.source == shared_id else 1)
		for region in call.regions {
			i := int(region.source.x)
			testing.expect_value(t, call.source, other_id if i == 2 else shared_id)
			testing.expect_value(t, region.x, u32(bins[i].rectangle.x) + 2)
			testing.expect_value(t, region.y, u32(bins[i].rectangle.y) + 2)
		}
	}
	for frame in frames {
		testing.expect_value(t, support.arc_strong_count(frame), 1)
	}

	errors := [2]mln_gfx.Gpu_Error{mln_gfx.Gpu_Error_Invalid("copy"), mln_gfx.Gpu_Error_Unsupported("copy")}
	for error in errors {
		dynamic_texture_queue_frame(&page, bins[0].id, bins[0].rectangle, frames[0], 2, false)
		recorder.fake.next_texture_write_error = error
		dynamic_texture_upload(&page, &recorder.fake.gpu, &context_)
		testing.expect(t, resources_device_take_failure(&context_.device) != nil)
		testing.expect(t, dynamic_texture_queued_copies(&page, bins[0].id) == nil)
		testing.expect_value(t, support.arc_strong_count(frames[0]), 1)
	}
}

// Expects the texels of `rect` within `padding` of its edges to be zero, and the
// others to be `pixel`.
expect_padded :: proc(
	t: ^testing.T,
	recorder: ^Recorder,
	rect: Rect_U16,
	padding: int,
	pixel: []u8,
	loc := #caller_location,
) {
	for y in 0 ..< int(rect.h) {
		for x in 0 ..< int(rect.w) {
			at := ((int(rect.y) + y) * recorder.width + int(rect.x) + x) * recorder.stride
			inside := x >= padding && x < int(rect.w) - padding && y >= padding && y < int(rect.h) - padding
			for byte_, i in recorder.texels[at:][:recorder.stride] {
				expected := pixel[i] if inside else 0
				testing.expectf(t, byte_ == expected, "(%v, %v): %v, not %v", x, y, byte_, expected, loc = loc)
			}
		}
	}
}

// A bin of `size` with an image of `pixel`s.
add_filled :: proc(
	t: ^testing.T,
	page: ^Dynamic_Texture,
	size: u32,
	pixel: []u8,
	loc := #caller_location,
) -> Texture_Handle {
	pixels := make([dynamic]u8, 0, int(size * size) * len(pixel))
	for _ in 0 ..< size * size {
		append(&pixels, ..pixel)
	}
	handle, ok := dynamic_texture_add_image(page, pixels, {size, size}, 0)
	testing.expect(t, ok, "a bin", loc = loc)
	return handle
}

@(test)
draw__dynamic_texture__tests__coalesces_shelf_packed_glyphs_into_one_upload_with_exact_padded_pixels :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	recorder: Recorder
	recorder_init(&recorder, 128, 128, 1)
	defer recorder_destroy(&recorder)
	context_ := draw_context_make(mln_gfx.gpu_caps(&recorder.fake.gpu)^)
	defer draw_context_destroy(&context_)
	page := dynamic_texture_make({128, 128}, .Alpha)
	defer dynamic_texture_destroy(&page)
	handles: [24]Texture_Handle
	for &handle, i in handles {
		handle = reserve(t, &page, 20, 20)
		bitmap := mln_style.bitmap_image_make(mln_style.Exclusive, {16, 16})
		slice.fill(bitmap.data[:], u8(i + 1))
		glyph := support.arc_create(Glyph{bitmap = bitmap}, glyph_destroy)
		dynamic_texture_upload_glyph(&page, glyph, 2, &handle)
	}

	dynamic_texture_upload(&page, &recorder.fake.gpu, &context_)
	testing.expect(t, !resources_device_failed(&context_.device))
	testing.expect_value(t, len(dynamic_texture_queued_uploads(&page)), 0)
	testing.expect_value(t, len(recorder.writes), 1)
	for handle, i in handles {
		expect_padded(t, &recorder, handle.rectangle, 2, {u8(i + 1)})
	}
}

@(test)
draw__dynamic_texture__tests__incremental_shelf_uploads_never_overwrite_existing_live_bins :: proc(t: ^testing.T) {
	testkit.begin(t)
	recorder: Recorder
	recorder_init(&recorder, 128, 128, 1)
	defer recorder_destroy(&recorder)
	context_ := draw_context_make(mln_gfx.gpu_caps(&recorder.fake.gpu)^)
	defer draw_context_destroy(&context_)
	page := dynamic_texture_make({128, 128}, .Alpha)
	defer dynamic_texture_destroy(&page)

	// One frame fills a part of a shelf, and the next its rest and two others.
	live: [3]Texture_Handle
	for &handle, i in live {
		handle = add_filled(t, &page, 24, {100 + u8(i)})
	}
	dynamic_texture_upload(&page, &recorder.fake.gpu, &context_)
	testing.expect_value(t, len(recorder.writes), 1)
	clear(&recorder.writes)
	added: [12]Texture_Handle
	for &handle, i in added {
		handle = add_filled(t, &page, 24, {200 + u8(i)})
	}
	dynamic_texture_upload(&page, &recorder.fake.gpu, &context_)
	testing.expectf(t, len(recorder.writes) <= 2, "%v uploads", len(recorder.writes))

	for region in recorder.writes {
		written := Texel_Bounds{region.x, region.y, region.x + region.size.width, region.y + region.size.height}
		for handle in live {
			testing.expect(t, !texel_bounds_intersects(written, texel_bounds_from_rect(handle.rectangle)))
		}
	}
	for handle, i in live {
		expect_padded(t, &recorder, handle.rectangle, 0, {100 + u8(i)})
	}
	for handle, i in added {
		expect_padded(t, &recorder, handle.rectangle, 0, {200 + u8(i)})
	}
}

pending_bin :: proc(id: Dynamic_Texture_Bin_Id, rect: Rect_U16) -> Pending_Bin {
	return {id, rect, texel_bounds_from_rect(rect)}
}

@(test)
draw__dynamic_texture__tests__sparse_opposite_corner_bins_stay_separate_instead_of_uploading_empty_atlas :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	pending := [2]Pending_Bin {
		pending_bin(1, {x = 0, y = 0, w = 16, h = 16}),
		pending_bin(2, {x = 1008, y = 1008, w = 16, h = 16}),
	}
	batches := plan_upload_batches(pending[:], nil, 4)
	defer delete(batches)
	expected := [2]Upload_Batch{{{0, 0, 16, 16}, {0, 1}}, {{1008, 1008, 1024, 1024}, {1, 2}}}
	testing.expectf(t, slice.equal(batches, expected[:]), "%v", batches)
}

// More than half of the union is filled, so only the limit of what a merge adds
// keeps the small bin from a tall empty span.
@(test)
draw__dynamic_texture__tests__distant_small_bin_does_not_hitchhike_onto_large_dense_batch :: proc(t: ^testing.T) {
	testkit.begin(t)
	pending := [2]Pending_Bin {
		pending_bin(1, {x = 0, y = 0, w = 512, h = 256}),
		pending_bin(2, {x = 0, y = 400, w = 16, h = 16}),
	}
	batches := plan_upload_batches(pending[:], nil, 4)
	defer delete(batches)
	testing.expect_value(t, len(batches), 2)
}

@(test)
draw__dynamic_texture__tests__failed_batch_retries_while_succeeding_batch_completes :: proc(t: ^testing.T) {
	testkit.begin(t)
	recorder: Recorder
	recorder_init(&recorder, 1024, 1024, 4)
	defer recorder_destroy(&recorder)
	context_ := draw_context_make(mln_gfx.gpu_caps(&recorder.fake.gpu)^)
	defer draw_context_destroy(&context_)
	page := dynamic_texture_make({1024, 1024}, .Rgba)
	defer dynamic_texture_destroy(&page)

	// A live bin between two queued ones keeps them apart.
	left := add_filled(t, &page, 16, {1, 1, 1, 1})
	_ = add_filled(t, &page, 16, {2, 2, 2, 2})
	right := add_filled(t, &page, 16, {3, 3, 3, 3})
	dynamic_texture_upload(&page, &recorder.fake.gpu, &context_)
	clear(&recorder.writes)
	dynamic_texture_queue_upload(&page, left.id, left.rectangle, filled(7, 16 * 16 * 4))
	dynamic_texture_queue_upload(&page, right.id, right.rectangle, filled(9, 16 * 16 * 4))

	recorder.fake.next_texture_write_error = mln_gfx.Gpu_Error_Out_Of_Memory("first batch")
	dynamic_texture_upload(&page, &recorder.fake.gpu, &context_)
	testing.expect(t, resources_device_take_failure(&context_.device) != nil)
	testing.expect_value(t, len(dynamic_texture_queued_uploads(&page)), 1)
	testing.expect_value(t, len(recorder.writes), 1)

	dynamic_texture_upload(&page, &recorder.fake.gpu, &context_)
	testing.expect(t, !resources_device_failed(&context_.device))
	testing.expect_value(t, len(dynamic_texture_queued_uploads(&page)), 0)
	testing.expect_value(t, len(recorder.writes), 2)
	expect_padded(t, &recorder, left.rectangle, 0, {7, 7, 7, 7})
	expect_padded(t, &recorder, right.rectangle, 0, {9, 9, 9, 9})
}

@(test)
draw__dynamic_texture__tests__coalesces_rgba_images_and_color_glyphs_while_respecting_transparent_clear_bins :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	recorder: Recorder
	recorder_init(&recorder, 128, 128, 4)
	defer recorder_destroy(&recorder)
	context_ := draw_context_make(mln_gfx.gpu_caps(&recorder.fake.gpu)^)
	defer draw_context_destroy(&context_)
	page := dynamic_texture_make({128, 128}, .Rgba)
	defer dynamic_texture_destroy(&page)

	image := add_filled(t, &page, 16, {10, 20, 30, 255})
	cleared := reserve(t, &page, 16, 16)
	dynamic_texture_upload_clear(&page, 2, &cleared)
	color := reserve(t, &page, 16, 16)
	bitmap := mln_style.bitmap_image_make(mln_style.Premultiplied, {12, 12})
	pixel := [4]u8{200, 100, 50, 255}
	for &channel, i in bitmap.data {
		channel = pixel[i % 4]
	}
	dynamic_texture_upload_glyph(&page, support.arc_create(Glyph{bitmap = bitmap}, glyph_destroy), 2, &color)
	other := add_filled(t, &page, 16, {40, 50, 60, 255})

	dynamic_texture_upload(&page, &recorder.fake.gpu, &context_)
	testing.expect(t, !resources_device_failed(&context_.device))
	testing.expect_value(t, len(dynamic_texture_queued_uploads(&page)), 0)
	// The clear, the image before it, and the glyph with the image after it.
	testing.expect_value(t, len(recorder.writes), 3)
	expect_padded(t, &recorder, image.rectangle, 0, {10, 20, 30, 255})
	expect_padded(t, &recorder, cleared.rectangle, 0, {0, 0, 0, 0})
	expect_padded(t, &recorder, color.rectangle, 2, pixel[:])
	expect_padded(t, &recorder, other.rectangle, 0, {40, 50, 60, 255})
}

@(test)
draw__dynamic_texture__tests__border_only_transparent_clear_for_gpu_copy_is_not_overwritten_by_coalesced_uploads :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	Stub_Image :: struct {}
	recorder: Recorder
	recorder_init(&recorder, 128, 128, 4)
	defer recorder_destroy(&recorder)
	context_ := draw_context_make(mln_gfx.gpu_caps(&recorder.fake.gpu)^)
	defer draw_context_destroy(&context_)
	page := dynamic_texture_make({128, 128}, .Rgba)
	defer dynamic_texture_destroy(&page)

	left := add_filled(t, &page, 16, {10, 20, 30, 255})
	copied := reserve(t, &page, 16, 16)
	dynamic_texture_upload_clear(&page, 2, &copied)
	frame := shared_image_frame_create(
		Image_Frame_Texture{source = mln_gfx.gpu_image_create(Stub_Image{}), region = {x = 0, y = 0, size = {12, 12}}},
	)
	defer support.arc_release(frame)
	dynamic_texture_queue_frame(&page, copied.id, copied.rectangle, frame, 2, false)
	first := add_filled(t, &page, 16, {40, 50, 60, 255})
	second := add_filled(t, &page, 16, {70, 80, 90, 255})

	dynamic_texture_upload(&page, &recorder.fake.gpu, &context_)
	testing.expect(t, !resources_device_failed(&context_.device))
	testing.expect_value(t, len(dynamic_texture_queued_uploads(&page)), 0)
	testing.expect(t, dynamic_texture_queued_copies(&page, copied.id) == nil)
	// The four sides of the border, the image before it, and the two after it.
	testing.expect_value(t, len(recorder.writes), 6)
	expect_padded(t, &recorder, copied.rectangle, 2, {UNWRITTEN, UNWRITTEN, UNWRITTEN, UNWRITTEN})
	expect_padded(t, &recorder, left.rectangle, 0, {10, 20, 30, 255})
	expect_padded(t, &recorder, first.rectangle, 0, {40, 50, 60, 255})
	expect_padded(t, &recorder, second.rectangle, 0, {70, 80, 90, 255})
}

// What a bin has queued: the first pixels asked for of a new bin stay, an update
// replaces pixels and copies, and a copy replaces pixels but keeps a clear.
@(test)
port__draw__dynamic_texture__what_replaces_what_is_queued :: proc(t: ^testing.T) {
	testkit.begin(t)
	Stub_Image :: struct {}
	page := dynamic_texture_make({64, 64}, .Alpha)
	defer dynamic_texture_destroy(&page)
	expect_queued :: proc(
		t: ^testing.T,
		page: ^Dynamic_Texture,
		id: Dynamic_Texture_Bin_Id,
		expected: Queued_Pixels,
		loc := #caller_location,
	) {
		expected := expected
		queued, ok := &dynamic_texture_queued_uploads(page)[id]
		testing.expect(t, ok && queued_pixels_equal(&queued.pixels, &expected), loc = loc)
		queued_pixels_destroy(&expected)
	}
	frame := shared_image_frame_create(
		Image_Frame_Texture{source = mln_gfx.gpu_image_create(Stub_Image{}), region = {x = 0, y = 0, size = {1, 1}}},
	)
	defer support.arc_release(frame)
	bin := reserve(t, &page, 4, 4)
	rect := bin.rectangle
	dynamic_texture_upload_image(&page, filled(1, 16), &bin)
	dynamic_texture_upload_image(&page, filled(2, 16), &bin)
	expect_queued(t, &page, bin.id, filled(1, 16))

	dynamic_texture_queue_frame(&page, bin.id, rect, frame, 1, false)
	testing.expect_value(t, len(dynamic_texture_queued_uploads(&page)), 0)
	testing.expect_value(t, len(dynamic_texture_queued_copies(&page, bin.id)), 1)
	dynamic_texture_queue_frame(&page, bin.id, rect, frame, 1, true)
	testing.expect_value(t, len(dynamic_texture_queued_copies(&page, bin.id)), 5)
	testing.expect_value(t, support.arc_strong_count(frame), 2)

	dynamic_texture_queue_upload(&page, bin.id, rect, filled(3, 16))
	expect_queued(t, &page, bin.id, filled(3, 16))
	testing.expect(t, dynamic_texture_queued_copies(&page, bin.id) == nil)

	dynamic_texture_queue_frame(&page, bin.id, rect, frame, 1, false)
	dynamic_texture_clear_image(&page, bin.id, rect, 1)
	expect_queued(t, &page, bin.id, Queued_Pixels_Transparent{padding = 1})
	testing.expect(t, dynamic_texture_queued_copies(&page, bin.id) == nil)

	dynamic_texture_queue_frame(&page, bin.id, rect, frame, 1, false)
	expect_queued(t, &page, bin.id, Queued_Pixels_Transparent{padding = 1})
	testing.expect_value(t, len(dynamic_texture_queued_copies(&page, bin.id)), 1)
	dynamic_texture_clear_copies(&page)
	testing.expect(t, dynamic_texture_queued_copies(&page, bin.id) == nil)
	testing.expect_value(t, support.arc_strong_count(frame), 1)

	// The bin's last reference takes what it has queued with it.
	dynamic_texture_queue_frame(&page, bin.id, rect, frame, 1, false)
	again, reserved := dynamic_texture_reserve_size(&page, {4, 4}, bin.id)
	testing.expect(t, reserved)
	testing.expect(t, !dynamic_texture_remove_texture(&page, &again))
	testing.expect_value(t, len(dynamic_texture_queued_uploads(&page)), 1)
	testing.expect(t, dynamic_texture_remove_texture(&page, &bin))
	testing.expect(t, dynamic_texture_is_empty(&page))
	testing.expect_value(t, len(dynamic_texture_queued_uploads(&page)), 0)
	testing.expect_value(t, support.arc_strong_count(frame), 1)
	testing.expect(t, !dynamic_texture_remove_texture(&page, &bin))
	// Its id isn't given out again.
	next := reserve(t, &page, 4, 4)
	testing.expect_value(t, next.id, 2)
}

// Handles compare by id.
@(require_results)
texture_handle_equal :: proc(self, other: ^Texture_Handle) -> bool {
	return self.id == other.id
}
