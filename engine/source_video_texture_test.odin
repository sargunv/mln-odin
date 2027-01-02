#+test
#+private file
package mln_engine

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"

import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

@(test)
source__video_texture__tests__tight_rows_drop_the_padding_between_rows :: proc(t: ^testing.T) {
	testkit.begin(t)
	plane := mln_gfx.Cpu_Plane {
		data   = slice.clone_to_dynamic([]u8{1, 2, 0, 3, 4, 0}),
		stride = 3,
	}
	defer mln_gfx.cpu_plane_destroy(&plane)
	data, err := tight_rows(&plane, 2, 2)
	testing.expectf(t, err == nil, "%v", err)
	testing.expectf(t, slice.equal([]u8{1, 2, 3, 4}, data), "%v", data)
	tight := mln_gfx.Cpu_Plane {
		data   = slice.clone_to_dynamic([]u8{1, 2, 3, 4}),
		stride = 2,
	}
	defer mln_gfx.cpu_plane_destroy(&tight)
	tight_data, tight_err := tight_rows(&tight, 2, 2)
	testing.expectf(t, tight_err == nil, "%v", tight_err)
	// The rows are the plane's own.
	testing.expect(t, raw_data(tight_data) == raw_data(tight.data))
}

@(test)
source__video_texture__tests__a_plane_too_short_for_its_rows_is_invalid :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := [?]mln_gfx.Cpu_Plane{{data = make([dynamic]u8, 4), stride = 3}, {data = make([dynamic]u8, 8), stride = 1}}
	defer for &plane in cases {
		mln_gfx.cpu_plane_destroy(&plane)
	}
	for &plane in cases {
		_, err := tight_rows(&plane, 2, 2)
		_, is_invalid := err.(mln_gfx.Gpu_Error_Invalid)
		testing.expectf(t, is_invalid, "%v", plane)
	}
}

@(test)
source__video_texture__tests__chroma_planes_round_up_odd_sizes :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, chroma_size({5, 4}), {3, 2})
}

// The ids, slots and location that source_video_texture.odin restates are those
// of the program.
@(test)
port__source__video_texture__const_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	program := &programs_video_frame
	props_id, props_ok := mln_gfx.program_block_binding(program, "props")
	testing.expect(t, props_ok)
	testing.expect_value(t, VIDEO_TEXTURE_PROPS_ID, props_id)
	plane_slots := PLANE_SLOTS
	for name, i in ([3]string{"plane0", "plane1", "plane2"}) {
		slot, ok := mln_gfx.program_texture_slot(program, name)
		testing.expectf(t, ok, "%s", name)
		testing.expectf(t, plane_slots[i] == slot, "%s: %v is not %v", name, plane_slots[i], slot)
	}
	location, location_ok := mln_gfx.program_location(program, "pos")
	testing.expect(t, location_ok)
	testing.expect_value(t, VIDEO_TEXTURE_POS_LOCATION, u32(location))
}

// No program samples too many textures. The test stands here because
// shaders.odin has no test file of its own.
@(test)
port__shaders__const_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, len(programs[:]), 9)
	testing.expect(t, mln_gfx.program_assert_textures_fit(programs[:]))
}

// Writes down what a video's upload gives the `Fake_Gpu` whose table it takes
// the place of, and imports GPU frames.
Recorder :: struct {
	vtable:   mln_gfx.Gpu_VTable, // The fake's points here.
	inner:    ^mln_gfx.Gpu_VTable, // Borrowed: static.
	writes:   [dynamic]Recorder_Write, // Owned.
	entries:  [dynamic]mln_gfx.Bind_Group_Entry, // Owned: those of the last bindings.
	draws:    [dynamic]mln_gfx.Draw, // Owned.
	// What the next draw fails with; nil for none. Borrowed.
	failing:  mln_gfx.Gpu_Error,
	color:    mln_gfx.Color_Attachment, // The last pass's.
	// The planes that an import gives: their layout, and how many; fails if 0.
	layout:   mln_gfx.Plane_Layout,
	planes:   int,
	external: bool,
}

Recorder_Write :: struct {
	size: mln_gfx.Size,
	data: string, // Owned.
}

recorder_init :: proc(self: ^Recorder, gpu: ^mln_gfx.Gpu) {
	self.inner = gpu.vtable
	self.vtable = gpu.vtable^
	self.vtable.write_texture = proc(
		gpu: ^mln_gfx.Gpu,
		texture: mln_gfx.Texture_Id,
		region: mln_gfx.Texture_Region,
		data: []u8,
	) -> mln_gfx.Gpu_Error {
		self := container_of(gpu.vtable, Recorder, "vtable")
		self.inner.write_texture(gpu, texture, region, data) or_return
		append(&self.writes, Recorder_Write{region.size, strings.clone(string(data))})
		return nil
	}
	self.vtable.create_bindings = proc(
		gpu: ^mln_gfx.Gpu,
		desc: ^mln_gfx.Bindings_Desc,
	) -> (
		mln_gfx.Bindings_Id,
		mln_gfx.Gpu_Error,
	) {
		self := container_of(gpu.vtable, Recorder, "vtable")
		clear(&self.entries)
		append(&self.entries, ..desc.entries)
		return self.inner.create_bindings(gpu, desc)
	}
	self.vtable.begin_pass = proc(gpu: ^mln_gfx.Gpu, desc: ^mln_gfx.Pass_Desc) -> mln_gfx.Gpu_Error {
		self := container_of(gpu.vtable, Recorder, "vtable")
		self.color, _ = desc.color.?
		return self.inner.begin_pass(gpu, desc)
	}
	self.vtable.draw = proc(gpu: ^mln_gfx.Gpu, draw: ^mln_gfx.Draw) -> mln_gfx.Gpu_Error {
		self := container_of(gpu.vtable, Recorder, "vtable")
		append(&self.draws, draw^)
		if error := self.failing; error != nil {
			self.failing = nil
			return error
		}
		return self.inner.draw(gpu, draw)
	}
	self.vtable.import_sampled_planes = proc(
		gpu: ^mln_gfx.Gpu,
		source: ^mln_gfx.Gpu_Image,
		allocator: runtime.Allocator,
	) -> (
		planes: mln_gfx.Imported_Planes,
		err: mln_gfx.Gpu_Error,
	) {
		self := container_of(gpu.vtable, Recorder, "vtable")
		if self.planes == 0 {
			return {}, mln_gfx.Gpu_Error_Unsupported("these planes")
		}
		planes = {
			layout = self.layout,
			planes = make([dynamic]mln_gfx.Texture_Id, allocator),
			color = {matrix_ = .Bt601, range = .Full},
			external = self.external,
		}
		for _ in 0 ..< self.planes {
			desc := mln_gfx.Texture_Desc {
				label = "imported",
				size = {2, 2},
				format = .R8_Unorm,
				usage = {sampled = true},
				sample_count = 1,
			}
			append(&planes.planes, mln_gfx.gpu_create_texture(gpu, &desc) or_return)
		}
		return planes, nil
	}
	gpu.vtable = &self.vtable
}

recorder_destroy :: proc(self: ^Recorder, gpu: ^mln_gfx.Gpu) {
	gpu.vtable = self.inner
	recorder_forget(self)
	delete(self.writes)
	delete(self.entries)
	delete(self.draws)
}

// Forgets the writes and draws so far.
recorder_forget :: proc(self: ^Recorder) {
	for write in self.writes {
		delete(write.data)
	}
	clear(&self.writes)
	clear(&self.draws)
}

// A plane of the rows `rows`, each with `padding` more bytes after it.
plane_of :: proc(rows: []string, padding: int) -> mln_gfx.Cpu_Plane {
	plane := mln_gfx.Cpu_Plane {
		data   = make([dynamic]u8),
		stride = len(rows[0]) + padding,
	}
	for row in rows {
		append(&plane.data, row)
		for _ in 0 ..< padding {
			append(&plane.data, '#')
		}
	}
	// The last row ends the plane.
	resize(&plane.data, len(plane.data) - padding)
	return plane
}

COLOR :: mln_gfx.Yuv_Color {
	matrix_ = .Bt2020,
	range   = .Limited,
}

nv12 :: proc() -> Video_Frame {
	return {
		size = {3, 3},
		pixels = Video_Pixels_Nv12 {
			y = plane_of({"abc", "def", "ghi"}, 1),
			uv = plane_of({"UVuv", "WXwx"}, 0),
			color = COLOR,
		},
	}
}

i420 :: proc() -> Video_Frame {
	return {
		size = {3, 3},
		pixels = Video_Pixels_I420 {
			y = plane_of({"abc", "def", "ghi"}, 0),
			u = plane_of({"Uu", "Ww"}, 2),
			v = plane_of({"Vv", "Xx"}, 0),
			color = COLOR,
		},
	}
}

rgba :: proc(texels: string) -> Video_Frame {
	data := make([dynamic]u8)
	append(&data, texels)
	size := mln_gfx.Size{u32(len(texels)) / 4, 1}
	return {size = size, pixels = video_pixels_rgba(size, data)}
}

gpu_frame :: proc() -> Video_Frame {
	Decoded :: struct {}
	return {size = {4, 2}, pixels = mln_gfx.gpu_image_create(Decoded{})}
}

// The parts of a test of a video's uploads.
Uploads :: struct {
	recorder: Recorder,
	gpu:      ^mln_gfx.Gpu,
	fake:     ^Fake_Gpu,
	context_: ^Draw_Context,
	slot:     ^Frame_Slot, // Strong.
	sink:     Frame_Sink, // Owned.
	video:    Video_Texture, // Owned.
	target:   Maybe(Texture), // Owned.
}

// The fake's table points into the result; free it with `uploads_destroy`.
@(require_results)
uploads_create :: proc(gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) -> ^Uploads {
	self := new(Uploads)
	recorder_init(&self.recorder, gpu)
	self.gpu, self.context_ = gpu, context_
	self.fake = container_of(gpu, Fake_Gpu, "gpu")
	self.slot = frame_slot_create()
	self.sink = Frame_Sink {
		slot = support.arc_clone(self.slot),
	}
	self.video = video_texture_make(support.arc_clone(self.slot))
	return self
}

uploads_destroy :: proc(self: ^Uploads) {
	if texture, ok := &self.target.?; ok {
		store_shared_destroy(texture)
	}
	video_texture_destroy(&self.video)
	frame_sink_destroy(&self.sink)
	support.arc_release(self.slot)
	recorder_destroy(&self.recorder, self.gpu)
	free(self)
}

// Uploads the slot's frame, and expects `expected` of it.
expect_upload :: proc(t: ^testing.T, self: ^Uploads, expected: Upload_Status, loc := #caller_location) {
	recorder_forget(&self.recorder)
	status := video_texture_upload(&self.video, self.gpu, self.context_, &self.target)
	defer upload_status_destroy(&status)
	testing.expectf(t, status == expected, "%v is not %v", status, expected, loc = loc)
}

expect_writes :: proc(t: ^testing.T, self: ^Uploads, expected: []Recorder_Write, loc := #caller_location) {
	testing.expectf(t, slice.equal(self.recorder.writes[:], expected), "%v", self.recorder.writes, loc = loc)
}

// What the last pass drew: the frame of `size` into the target, from as many
// `planes`, by the shader made last, of the defines `defines`.
expect_drawn :: proc(
	t: ^testing.T,
	self: ^Uploads,
	size: mln_gfx.Size,
	planes: int,
	defines: u8,
	color: mln_gfx.Yuv_Color,
	loc := #caller_location,
) {
	recorder := &self.recorder
	texture, _ := &self.target.?
	held := draw_context_texture(self.context_, texture)
	testing.expect_value(t, held.size, size, loc)
	testing.expect(t, recorder.color.texture == draw_context_gpu_texture(self.context_, texture).id, loc = loc)
	testing.expect(t, recorder.color.load == mln_gfx.Load_Op(mln_gfx.Rgba)(mln_gfx.Rgba{0, 0, 0, 1}), loc = loc)
	testing.expect_value(t, self.fake.passes[len(self.fake.passes) - 1].label, "video frame", loc)
	if testing.expect_value(t, len(recorder.draws), 1, loc) {
		draw := recorder.draws[0]
		testing.expect_value(t, draw.index_count, 6, loc)
		testing.expect_value(t, draw.instance_count, 1, loc)
		testing.expect_value(t, draw.dynamic_.scissor, mln_gfx.Scissor{0, 0, size.width, size.height}, loc)
		range := draw.dynamic_.depth_range
		testing.expect(t, range.near == 0 && range.far == 1, loc = loc)
		testing.expect_value(t, draw.dynamic_.line_width, 1, loc)
	}
	if !testing.expect_value(t, len(recorder.entries), 1 + planes, loc) {
		return
	}
	props, is_buffer := recorder.entries[0].(mln_gfx.Bind_Group_Entry_Buffer)
	testing.expect(t, is_buffer && props.offset == 0 && props.size == size_of(Video_Frame_Props_UBO), loc = loc)
	written := self.fake.buffer_bytes[props.buffer]
	rows := mln_gfx.yuv_color_to_rgb_rows(color)
	frame_size := [2]f32{f32(size.width), f32(size.height)}
	testing.expect(t, slice.equal(written[:size_of(rows)], slice.reinterpret([]u8, rows[:])), loc = loc)
	testing.expect(t, slice.equal(written[size_of(rows):][:8], slice.reinterpret([]u8, frame_size[:])), loc = loc)
	for entry, i in recorder.entries[1:] {
		plane, is_texture := entry.(mln_gfx.Bind_Group_Entry_Texture)
		testing.expect(t, is_texture && plane.slot == mln_gfx.Texture_Slot(i), loc = loc)
	}
	made: u8
	for &call in self.fake.shader_calls {
		if key, created := call.(Shader_Call_Create); created {
			made = key.defines
		}
	}
	testing.expect_value(t, made, defines, loc)
}

// Frames in memory go into the target's texture: RGBA as it is, YUV drawn from
// its planes without their padding. A frame of the size before it keeps the
// texture, and one with the planes before it their bindings.
@(test)
port__source__video_texture__frames_in_memory_go_into_the_target :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			self := uploads_create(gpu, context_)
			defer uploads_destroy(self)
			testing.expect(t, video_texture_is_same_stream(&self.video, self.slot))
			testing.expect(t, !video_texture_is_same_stream(&self.video, nil))
			expect_upload(t, self, Upload_Status_Pending{})
			testing.expect(t, self.target == nil)

			frame_sink_push(&self.sink, rgba("rgbaRGBA"))
			expect_upload(t, self, Upload_Status_Updated{rebound = true})
			expect_writes(t, self, {{{2, 1}, "rgbaRGBA"}})
			expect_upload(t, self, Upload_Status_Unchanged{})
			expect_writes(t, self, {})
			frame_sink_push(&self.sink, rgba("RGBArgba"))
			expect_upload(t, self, Upload_Status_Updated{rebound = false})
			expect_writes(t, self, {{{2, 1}, "RGBArgba"}})
			testing.expect_value(t, len(self.fake.passes), 0)

			frame_sink_push(&self.sink, nv12())
			expect_upload(t, self, Upload_Status_Updated{rebound = true})
			luma, chroma := Recorder_Write{{3, 3}, "abcdefghi"}, Recorder_Write{{2, 2}, "UVuvWXwx"}
			expect_writes(t, self, {luma, chroma})
			expect_drawn(t, self, {3, 3}, 2, 1, COLOR)
			testing.expect_value(t, len(self.fake.bound), 1)
			frame_sink_push(&self.sink, nv12())
			expect_upload(t, self, Upload_Status_Updated{rebound = false})
			expect_drawn(t, self, {3, 3}, 2, 1, COLOR)
			testing.expect_value(t, len(self.fake.bound), 1)
			testing.expect_value(t, self.fake.shaders_made, 1)

			frame_sink_push(&self.sink, i420())
			expect_upload(t, self, Upload_Status_Updated{rebound = false})
			expect_writes(t, self, {luma, {{2, 2}, "UuWw"}, {{2, 2}, "VvXx"}})
			expect_drawn(t, self, {3, 3}, 3, 3, COLOR)
			testing.expect_value(t, len(self.fake.bound), 2)
			testing.expect_value(t, self.fake.shaders_made, 2)
			// The layout before it draws with the program it had.
			frame_sink_push(&self.sink, nv12())
			expect_upload(t, self, Upload_Status_Updated{rebound = false})
			testing.expect_value(t, len(self.fake.bound), 3)
			testing.expect_value(t, self.fake.shaders_made, 2)
			stats := &context_.device.stats
			testing.expect_value(t, stats.num_draw_calls, 4)
			testing.expect_value(t, stats.total_draw_calls, 4)

			// As after a context loss.
			video_texture_reset(&self.video)
			expect_upload(t, self, Upload_Status_Updated{rebound = false})
			expect_writes(t, self, {luma, chroma})
			testing.expect(t, resources_device_take_failure(&context_.device) == nil)
		},
	)
}

// A frame in GPU memory draws from the textures it is imported as, which go
// after the draw, with their bindings.
@(test)
port__source__video_texture__gpu_frames_draw_from_their_import :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		self := uploads_create(gpu, context_)
		defer uploads_destroy(self)
		color := mln_gfx.Yuv_Color {
			matrix_ = .Bt601,
			range   = .Full,
		}
		self.recorder.layout, self.recorder.planes = .Rgba, 1
		for frame in 1 ..= 2 {
			frame_sink_push(&self.sink, gpu_frame())
			expect_upload(t, self, Upload_Status_Updated{rebound = frame == 1})
			expect_writes(t, self, {})
			expect_drawn(t, self, {4, 2}, 1, 0, color)
			testing.expect_value(t, len(self.fake.bound), frame)
		}
		testing.expect_value(t, self.fake.shaders_made, 1)
		self.recorder.external = true
		frame_sink_push(&self.sink, gpu_frame())
		expect_upload(t, self, Upload_Status_Updated{rebound = false})
		expect_drawn(t, self, {4, 2}, 1, 4, color)

		self.recorder.layout, self.recorder.external = .Nv12, false
		frame_sink_push(&self.sink, gpu_frame())
		expect_upload(t, self, Upload_Status_Unchanged{})
		testing.expect_value(
			t,
			resources_device_take_failure(&context_.device),
			Maybe(string)("Drawing a video frame failed: expected 2 video planes for Nv12, got 1"),
		)
	})
}

// Why a frame doesn't draw: a rejected one is reported once, and stays rejected;
// one that memory ran out for is tried again; a GPU frame that isn't imported
// has the player send frames in memory, if it can.
@(test)
port__source__video_texture__a_frame_that_does_not_draw_says_why :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		self := uploads_create(gpu, context_)
		defer uploads_destroy(self)
		failure :: proc(self: ^Uploads) -> Maybe(string) {
			return resources_device_take_failure(&self.context_.device)
		}
		oversized := gpu_frame()
		oversized.size.width = context_.caps.max_texture_size + 1
		empty := gpu_frame()
		empty.size.height = 0
		short := nv12()
		if pixels, ok := &short.pixels.(Video_Pixels_Nv12); ok {
			pop(&pixels.uv.data)
		}
		wide := rgba("rgba")
		wide.size.width = 2
		Case :: struct {
			frame:  Video_Frame,
			reason: string,
		}
		cases := [?]Case {
			{oversized, "invalid video frame dimensions"},
			{empty, "invalid video frame dimensions"},
			{short, "a video plane of 7 bytes for 2 rows of 4"},
			{wide, "invalid video image"},
			{gpu_frame(), "unsupported: these planes"},
		}
		for &c_ in cases {
			frame_sink_push(&self.sink, c_.frame)
			reason := fmt.tprintf("Drawing a video frame failed: %s", c_.reason)
			expect_upload(t, self, Upload_Status_Unchanged{})
			testing.expect_value(t, failure(self), Maybe(string)(reason))
			expect_upload(t, self, reason)
			testing.expect(t, failure(self) == nil && self.target == nil)
		}

		frame_sink_push(&self.sink, nv12())
		self.recorder.failing = mln_gfx.Gpu_Error_Invalid("a draw")
		expect_upload(t, self, Upload_Status_Unchanged{})
		testing.expect_value(t, failure(self), Maybe(string)("Drawing a video frame failed: a draw"))
		testing.expect(t, !self.fake.in_pass)

		frame_sink_push(&self.sink, rgba("rgba"))
		self.fake.next_texture_write_error = mln_gfx.Gpu_Error_Out_Of_Memory("write")
		expect_upload(t, self, Upload_Status_Unchanged{})
		testing.expect_value(t, failure(self), Maybe(string)("Drawing a video frame failed: out of memory: write"))
		expect_upload(t, self, Upload_Status_Updated{rebound = true})

		frame_sink_on_gpu_frames_refused(&self.sink, support.task_make(0, proc(_: ^int, sink: Frame_Sink) {
				sink := sink
				frame_sink_destroy(&sink)
			}))
		logs := log_capture_make()
		defer log_capture_destroy(&logs)
		context.logger = logs.logger
		LINE :: "Video frames go through memory unsupported=these planes"
		frame_sink_push(&self.sink, gpu_frame())
		expect_upload(t, self, Upload_Status_Pending{})
		testing.expect_value(t, log_capture_count(&logs, .Info, LOG_TARGET_RENDER, LINE), 1)
		testing.expect(t, frame_slot_gpu_frames_refused(self.slot) && failure(self) == nil)
		expect_upload(t, self, Upload_Status_Pending{})

		frame_sink_fail(&self.sink, "no codec")
		expect_upload(t, self, "no codec")
	})
}

// Tests of source_render_image_source.odin.

// What the image is warped by on 20,000 random quads, from a unit across to
// past a tile's units, is the oracle's to the bit: the hash is of its values.
@(test)
port__source__render_image_source__quads_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	below :: proc(r: ^u64, n: u64) -> u64 {
		r^ ~= r^ << 13
		r^ ~= r^ >> 7
		r^ ~= r^ << 17
		return (r^ >> 20) % n
	}
	// FNV-1a.
	eat :: proc(h: ^u64, value: u64) {
		for i in uint(0) ..< 8 {
			h^ = (h^ ~ (value >> (8 * i) & 0xff)) * 0x100000001b3
		}
	}
	r := u64(0x1234_5678_9abc_def1)
	h := u64(0xcbf2_9ce4_8422_2325)
	blended := 0
	for n in 0 ..< 20_000 {
		side := i64(1) << uint(below(&r, 14) + 1)
		spread := side * 4
		switch n % 4 {
		case 0:
			spread = 1
		case 1:
			spread = side / 4 + 1
		case 2:
			spread = side
		}
		corners := [4][2]i16{}
		for place, i in ([4][2]i64{{0, 0}, {side, 0}, {side, side}, {0, side}}) {
			dx := i64(below(&r, u64(2 * spread + 1))) - spread
			dy := i64(below(&r, u64(2 * spread + 1))) - spread
			corners[i] = {i16(clamp(place.x + dx, -32768, 32767)), i16(clamp(place.y + dy, -32768, 32767))}
		}
		warp := image_warp(&corners)
		quad := image_quad_make(&corners, &warp)
		eat(&h, transmute(u64)warp.perspective_x)
		eat(&h, transmute(u64)warp.perspective_y)
		eat(&h, transmute(u64)warp.blend)
		eat(&h, u64(concave_corner(&corners).? or_else 9))
		eat(&h, u64(is_parallelogram(&corners)))
		for part in ([3][4]f32{quad.coords_top, quad.coords_bottom, quad.warp}) {
			for v in part {
				eat(&h, u64(transmute(u32)v))
			}
		}
		if warp.blend > 0.0 && warp.blend < 1.0 {
			blended += 1
		}
	}
	testing.expect_value(t, blended, 1892)
	testing.expectf(t, testkit.golden_hash(h, 0x025b3043bfa98464), "got %#16x", h)
}

// The corners `corners`, places in the identity's world square from the top left
// clockwise, as locations.
@(require_results)
locations_of :: proc(corners: [4][2]f64) -> (locations: [4]mln_style.Lat_Lng) {
	for corner, i in corners {
		lat_lng, err := mln_style.lat_lng_make(90.0 - corner.y * 180.0, corner.x * 180.0 - 90.0)
		fmt.assertf(err == nil, "%v is no location", corner)
		locations[i] = lat_lng
	}
	return locations
}

// An image source of the identity's map, and what a test does with it.
Drawn :: struct {
	test:     Source_Test, // Owned.
	source:   mln_style.Source, // Owned.
	image:    Render_Image_Source, // Owned.
	gpu:      Fake_Gpu, // Owned.
	context_: Draw_Context, // Owned.
}

// Sets up `self`, which stays where it is until `drawn_destroy`, with `pixels`,
// nil for none, which it takes, on `corners`.
drawn_init :: proc(self: ^Drawn, corners: [4][2]f64, pixels: Maybe(Source_Pixels)) {
	self.test = source_test_make()
	transform_set_projection(&self.test.transform, view_projection_planar(identity()))
	source_test_look_at(&self.test, mln_style.Lat_Lng{}, 0.0)
	self.source = mln_style.image_source("image", locations_of(corners))
	self.image = render_image_source_make(mln_style.source_clone(&self.source), image_of(&self.source))
	drawn_show(self, corners, pixels)
	self.gpu = fake_gpu_default()
	self.context_ = draw_context_make(mln_gfx.gpu_caps(&self.gpu.gpu)^)
}

drawn_destroy :: proc(self: ^Drawn) {
	render_image_source_destroy(&self.image)
	mln_style.source_destroy(&self.source)
	source_test_destroy(&self.test)
	draw_context_tear_down(&self.context_, &self.gpu.gpu)
	draw_context_destroy(&self.context_)
	fake_gpu_destroy(&self.gpu)
}

// Has the source show `pixels`, which it takes, on `corners`, as a new version
// of its style source would.
drawn_show :: proc(self: ^Drawn, corners: [4][2]f64, pixels: Maybe(Source_Pixels)) {
	if previous, ok := &self.image.source_image.?; ok {
		source_image_destroy(previous)
	}
	self.image.source_image = Source_Image {
		image       = pixels,
		coordinates = locations_of(corners),
	}
}

drawn_update :: proc(self: ^Drawn) {
	parameters := source_test_parameters(&self.test, .Continuous, nil)
	defer tile_parameters_destroy(&parameters)
	render_image_source_update(&self.image, mln_style.source_clone(&self.source), true, &parameters)
}

// Uploads the source, and expects `expected` of it.
expect_image_upload :: proc(t: ^testing.T, self: ^Drawn, expected: Upload_Status, loc := #caller_location) {
	status := render_image_source_upload(&self.image, &self.gpu.gpu, &self.context_)
	defer upload_status_destroy(&status)
	testing.expectf(t, status == expected, "%v is not %v", status, expected, loc = loc)
}

@(require_results)
drawn_failure :: proc(self: ^Drawn) -> Maybe(string) {
	return resources_device_take_failure(&self.context_.device)
}

@(require_results)
still :: proc() -> Source_Pixels {
	return mln_style.shared_premultiplied_image_create(mln_style.bitmap_image_make(mln_style.Premultiplied, {1, 1}))
}

SQUARE :: [4][2]f64{{0.125, 0.125}, {0.875, 0.125}, {0.875, 0.875}, {0.125, 0.875}}

// The mesh spans the tile: in two triangles, split along the diagonal inside a
// concave quad, or in a grid for a warp between the projective and the bilinear
// one.
@(test)
port__source__render_image_source__the_mesh_fits_the_warp :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		corners: [4][2]f64,
		cells:   int,
		// A part of the indices, from the first.
		indices: []u16,
		// Whether the warp is projective, bilinear, or between them.
		blend:   [2]bool,
		bounds:  [4]i32,
	}
	SPLIT :: []u16{0, 1, 2, 1, 2, 3}
	cases := [?]Case {
		{SQUARE, 1, SPLIT, {false, true}, {1024, 1024, 7168, 7168}},
		{
			{{0.375, 0.125}, {0.625, 0.125}, {0.875, 0.875}, {0.125, 0.875}},
			1,
			SPLIT,
			{true, false},
			{1024, 1024, 7168, 7168},
		},
		{
			{{0.4375, 0.125}, {0.5625, 0.125}, {0.9375, 0.875}, {0.0625, 0.875}},
			16,
			{0, 1, 17, 1, 17, 18, 1, 2, 18, 2, 18, 19},
			{false, false},
			{512, 1024, 7680, 7168},
		},
		// Concave at the top left, the bottom right and the top right.
		{
			{{0.625, 0.625}, {0.875, 0.125}, {0.875, 0.875}, {0.125, 0.875}},
			1,
			{0, 1, 3, 0, 3, 2},
			{false, true},
			{1024, 1024, 7168, 7168},
		},
		{
			{{0.125, 0.125}, {0.875, 0.125}, {0.375, 0.375}, {0.125, 0.875}},
			1,
			{0, 1, 3, 0, 3, 2},
			{false, true},
			{1024, 1024, 7168, 7168},
		},
		{
			{{0.125, 0.125}, {0.375, 0.625}, {0.875, 0.875}, {0.125, 0.875}},
			1,
			SPLIT,
			{false, true},
			{1024, 1024, 7168, 7168},
		},
	}
	self: Drawn
	drawn_init(&self, SQUARE, still())
	defer drawn_destroy(&self)
	last: Made_From
	for c_, n in cases {
		drawn_show(&self, c_.corners, still())
		drawn_update(&self)
		tile := self.image.tile
		if !testing.expect(t, tile != nil) {
			return
		}
		testing.expect(t, image_tile_stamp(tile) != last)
		last = image_tile_stamp(tile)
		// The same corners keep the mesh.
		drawn_update(&self)
		testing.expect_value(t, image_tile_stamp(self.image.tile), last)
		testing.expectf(t, (tile.quad.warp[2] == 0) == c_.blend[0], "%d: %v", n, tile.quad.warp)
		testing.expectf(t, (tile.quad.warp[2] == 1) == c_.blend[1], "%d: %v", n, tile.quad.warp)
		testing.expect_value(t, tile.bounds, c_.bounds)
		testing.expect_value(t, tile.quad.coords_top[0], f32(c_.corners[0].x * 8192))
		testing.expect_value(t, tile.quad.coords_top[3], f32(c_.corners[1].y * 8192))
		testing.expect_value(t, tile.quad.coords_bottom[0], f32(c_.corners[3].x * 8192))
		testing.expect_value(t, tile.quad.coords_bottom[2], f32(c_.corners[2].x * 8192))

		expect_image_upload(t, &self, Upload_Status_Unchanged{})
		mesh := image_tile_mesh(tile)
		if !testing.expect(t, mesh != nil) {
			return
		}
		testing.expect_value(t, image_tile_stamp(tile), last)
		index_count := c_.cells * c_.cells * 6
		rows := c_.cells + 1
		testing.expect_value(t, mesh.range, draw_range_indexes(index_count))
		testing.expect_value(t, mesh.vertices.count, rows * rows)
		buffer, _, err := draw_context_upload_vertices(&self.context_, &self.gpu.gpu, &mesh.vertices)
		testing.expect(t, err == nil)
		vertices := slice.reinterpret([]Raster_Layout_Vertex, self.gpu.buffer_bytes[buffer][:])
		for vertex, i in vertices {
			x, y := i % rows * 8192 / c_.cells, i / rows * 8192 / c_.cells
			testing.expect(t, vertex == {{i16(x), i16(y)}, {u16(x), u16(y)}})
		}
		// The indices' buffer is the one that this makes.
		before := make(map[mln_gfx.Buffer_Id]struct{}, context.temp_allocator)
		for id in self.gpu.buffer_bytes {
			before[id] = {}
		}
		testing.expect(t, draw_context_upload_indexes(&self.context_, &self.gpu.gpu, &mesh.indexes) == nil)
		for id, bytes_ in self.gpu.buffer_bytes {
			if id in before {
				continue
			}
			indices := slice.reinterpret([]u16, bytes_[:])
			testing.expect_value(t, len(indices), index_count)
			testing.expectf(t, slice.equal(indices[:len(c_.indices)], c_.indices), "%d: %v", n, indices)
			most := slice.max(indices)
			testing.expect_value(t, most, u16(rows * rows - 1))
		}
		testing.expect_value(t, len(self.gpu.buffer_bytes), len(before) + 1)
	}

	// The globe bends the mesh over the sphere, where the image draws once
	// though its two tiles are in two copies of the world.
	corners := [4][2]f64{{1.375, 0.25}, {1.625, 0.25}, {1.625, 0.5}, {1.375, 0.5}}
	last_cells := 0
	for globe in ([?]bool{true, false}) {
		projection := view_projection_vertical_perspective() if globe else view_projection_mercator()
		transform_set_projection(&self.test.transform, projection)
		if globe {
			drawn_show(&self, corners, still())
		}
		drawn_update(&self)
		if !testing.expect(t, len(self.image.tile_ids) > 0) {
			return
		}
		if globe {
			testing.expect_value(t, len(self.image.tile_ids), 1)
		}
		expect_image_upload(t, &self, Upload_Status_Unchanged{})
		cells := 1
		if globe {
			cells = int(
				mln_style.subdivision_granularity_expression_granularity_for_zoom_level(
					mln_style.SUBDIVISION_GRANULARITY_SETTING_GLOBE.tile,
					self.image.tile_ids[0].canonical.z,
				),
			)
		}
		testing.expect(t, cells != last_cells && (cells > 1) == globe)
		last_cells = cells
		testing.expect_value(t, image_tile_mesh(self.image.tile).range, draw_range_indexes(cells * cells * 6))
	}
}

// Where an image draws: at the same place in its tile in every copy of the
// world, in tiles of the terrain finer than the image's, and nowhere past the
// latitudes of a Mercator map.
@(test)
port__source__render_image_source__an_image_draws_where_its_tiles_are :: proc(t: ^testing.T) {
	testkit.begin(t)
	self: Drawn
	drawn_init(&self, SQUARE, still())
	defer drawn_destroy(&self)
	transform_set_projection(&self.test.transform, view_projection_mercator())
	quads: [2]Image_Quad
	for &quad, copy_ in quads {
		// 180 degrees of the identity's map are half a world of Mercator's.
		x := f64(copy_) * 2.0
		drawn_show(&self, {{0.625 + x, 0.25}, {0.75 + x, 0.25}, {0.75 + x, 0.375}, {0.625 + x, 0.375}}, still())
		drawn_update(&self)
		if !testing.expect(t, self.image.tile != nil && self.image.base.enabled) {
			return
		}
		quad = self.image.tile.quad
	}
	testing.expectf(t, quads[0] == quads[1], "%v is not %v", quads[0], quads[1])

	anchor := self.image.tile_ids[0].canonical
	tiles := make([dynamic]Terrain_Tile)
	defer delete(tiles)
	terrain := Terrain_Cover {
		source_id = "dem",
	}
	finer := mln_style.canonical_tile_id_children(anchor)[1]
	elsewhere := mln_style.canonical_tile_id_children(anchor)[1]
	elsewhere.x ~= 4
	for id, i in ([2]mln_style.Canonical_Tile_ID{finer, elsewhere}) {
		clear(&tiles)
		append(&tiles, Terrain_Tile{id = unwrapped_tile_id_overscale_to(Unwrapped_Tile_ID{3, id}, id.z)})
		terrain.tiles = tiles
		parameters := source_test_parameters(&self.test, .Continuous, nil)
		defer tile_parameters_destroy(&parameters)
		parameters.terrain = &terrain
		render_image_source_update(&self.image, mln_style.source_clone(&self.source), true, &parameters)
		if i == 0 {
			testing.expect(t, slice.equal(self.image.tile_ids[:], []Unwrapped_Tile_ID{Unwrapped_Tile_ID{3, anchor}}))
		}
		testing.expect_value(t, self.image.base.enabled, i == 0)
	}

	// Latitudes 86 to 89.
	drawn_show(&self, {{0.5, 1.0 / 180}, {0.75, 1.0 / 180}, {0.75, 4.0 / 180}, {0.5, 4.0 / 180}}, still())
	drawn_update(&self)
	testing.expect(t, !self.image.base.enabled)
	drawn_show(&self, {{0.5, 1.0 / 180}, {0.75, 1.0 / 180}, {0.75, 0.25}, {0.5, 0.25}}, still())
	drawn_update(&self)
	testing.expect(t, self.image.base.enabled)

	// A hidden source draws in no tile, whatever its last update found; one with
	// an image without texels has none.
	transform := transform_parameters_make(&self.test.transform.state.view)
	defer transform_parameters_destroy(&transform)
	tile_parameters := Render_Tile_Parameters {
		transform = &transform,
	}
	render_image_source_update_render_tiles(&self.image, &tile_parameters)
	testing.expect_value(t, len(self.image.render_tiles), len(self.image.tile_ids))
	parameters := source_test_parameters(&self.test, .Continuous, nil)
	defer tile_parameters_destroy(&parameters)
	render_image_source_update(&self.image, mln_style.source_clone(&self.source), false, &parameters)
	render_image_source_update_render_tiles(&self.image, &tile_parameters)
	testing.expect_value(t, len(self.image.render_tiles), 0)
	drawn_update(&self)
	testing.expect(t, self.image.base.enabled)
	without_texels := mln_style.shared_premultiplied_image_create(
		mln_style.bitmap_image_make(mln_style.Premultiplied, {0, 0}),
	)
	drawn_show(&self, SQUARE, without_texels)
	drawn_update(&self)
	testing.expect(t, !self.image.base.enabled && self.image.tile == nil)
}

// A video source draws the frames of its stream into one tile's texture, which
// another stream, or the loss of the GPU, replaces.
@(test)
port__source__render_image_source__a_video_source_keeps_its_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	push :: proc(slot: ^Frame_Slot) {
		sink := Frame_Sink {
			slot = support.arc_clone(slot),
		}
		defer frame_sink_destroy(&sink)
		size := mln_gfx.Size{1, 1}
		frame_sink_push(&sink, {size = size, pixels = video_pixels_rgba(size, make([dynamic]u8, 4))})
	}
	slot, other := frame_slot_create(), frame_slot_create()
	defer support.arc_release(slot)
	defer support.arc_release(other)
	self: Drawn
	drawn_init(&self, SQUARE, support.arc_clone(slot))
	defer drawn_destroy(&self)
	drawn_update(&self)
	testing.expect(t, self.image.base.enabled && !render_image_source_is_loaded(&self.image))
	expect_image_upload(t, &self, Upload_Status_Pending{})
	push(slot)
	testing.expect(t, render_image_source_is_loaded(&self.image))
	id, stamp := self.image.tile.id, image_tile_stamp(self.image.tile)
	expect_image_upload(t, &self, Upload_Status_Updated{rebound = true})
	testing.expect(t, image_tile_dynamic_texture(self.image.tile) != nil)
	testing.expect_value(t, image_tile_stamp(self.image.tile), Made_From{id, {stamp.generations[0] + 1, 0}})

	push(slot)
	drawn_update(&self)
	expect_image_upload(t, &self, Upload_Status_Updated{rebound = false})
	testing.expect_value(t, image_tile_stamp(self.image.tile), Made_From{id, {stamp.generations[0] + 1, 0}})
	expect_image_upload(t, &self, Upload_Status_Unchanged{})
	// A dynamic frame that comes and goes leaves the video's tile.
	frame := shared_image_frame_create(Image_Frame(mln_style.bitmap_image_make(mln_style.Premultiplied, {1, 1})))
	testing.expect(t, render_image_source_set_frame(&self.image, frame))
	support.arc_release(frame)
	testing.expect(t, render_image_source_set_frame(&self.image, nil))
	testing.expect(t, self.image.tile != nil && self.image.tile.id == id)

	render_image_source_clear_gpu_frames(&self.image)
	testing.expect(t, self.image.tile == nil && self.image.video != nil)
	expect_image_upload(t, &self, Upload_Status_Unchanged{})
	drawn_update(&self)
	testing.expect(t, self.image.tile.id != id)
	id = self.image.tile.id
	expect_image_upload(t, &self, Upload_Status_Updated{rebound = true})

	drawn_show(&self, SQUARE, support.arc_clone(other))
	drawn_update(&self)
	testing.expect(t, self.image.tile.id != id)
	expect_image_upload(t, &self, Upload_Status_Pending{})

	// A still image takes the video's place, and nothing that of the image.
	drawn_show(&self, SQUARE, still())
	drawn_update(&self)
	testing.expect(t, self.image.video == nil && self.image.tile.static_image != nil)
	testing.expect(t, render_image_source_is_loaded(&self.image))
	render_image_source_clear_gpu_frames(&self.image)
	testing.expect(t, self.image.tile != nil)
	id = self.image.tile.id
	drawn_update(&self)
	testing.expect_value(t, self.image.tile.id, id)
	drawn_show(&self, SQUARE, nil)
	drawn_update(&self)
	testing.expect(t, self.image.tile == nil && !self.image.base.enabled)
}

// A dynamic frame that memory ran out for is uploaded again on the next frame,
// one the GPU rejects is not.
@(test)
port__source__render_image_source__a_frame_is_tried_again_after_memory_ran_out :: proc(t: ^testing.T) {
	testkit.begin(t)
	self: Drawn
	drawn_init(&self, SQUARE, nil)
	defer drawn_destroy(&self)
	Decoded :: struct {}
	pixels :: proc() -> ^Shared_Image_Frame {
		image := mln_style.bitmap_image_make(mln_style.Premultiplied, {1, 1})
		return shared_image_frame_create(Image_Frame(image))
	}
	frame := pixels()
	testing.expect(t, render_image_source_set_frame(&self.image, frame))
	support.arc_release(frame)
	// The frame shows for an image without a tile yet.
	drawn_show(&self, SQUARE, still())
	logs := log_capture_make()
	defer log_capture_destroy(&logs)
	context.logger = logs.logger
	render_image_source_dump_debug_logs(&self.image)
	LINE :: "image source debug state source_id=image loaded=true"
	testing.expect_value(t, log_capture_count(&logs, .Info, LOG_TARGET_GENERAL, LINE), 1)
	drawn_update(&self)
	testing.expect(t, render_image_source_is_loaded(&self.image) && image_tile_is_dynamic(self.image.tile))
	self.gpu.next_texture_write_error = mln_gfx.Gpu_Error_Out_Of_Memory("write")
	expect_image_upload(t, &self, Upload_Status_Unchanged{})
	testing.expect_value(
		t,
		drawn_failure(&self),
		Maybe(string)("Updating a dynamic image source failed: out of memory: write"),
	)
	testing.expect(t, self.image.frame_dirty)
	expect_image_upload(t, &self, Upload_Status_Unchanged{})
	testing.expect(t, drawn_failure(&self) == nil && !self.image.frame_dirty)

	frame = pixels()
	testing.expect(t, render_image_source_set_frame(&self.image, frame))
	support.arc_release(frame)
	self.gpu.next_texture_write_error = mln_gfx.Gpu_Error_Invalid("write")
	expect_image_upload(t, &self, Upload_Status_Unchanged{})
	testing.expect_value(t, drawn_failure(&self), Maybe(string)("Updating a dynamic image source failed: write"))
	testing.expect(t, !self.image.frame_dirty)

	tall := mln_gfx.Size{1, self.context_.caps.max_texture_size + 1}
	frame = shared_image_frame_create(
		Image_Frame_Texture{source = mln_gfx.gpu_image_create(Decoded{}), region = {size = tall}},
	)
	testing.expect(t, render_image_source_set_frame(&self.image, frame))
	support.arc_release(frame)
	expect_image_upload(t, &self, Upload_Status_Unchanged{})
	testing.expect_value(t, drawn_failure(&self), Maybe(string)("Dynamic image source frame exceeds max texture size"))
	frame = pixels()
	testing.expect(t, render_image_source_set_frame(&self.image, frame))
	support.arc_release(frame)

	// A frame in memory stays when the GPU is lost, one on the GPU goes.
	tile := self.image.tile
	render_image_source_clear_gpu_frames(&self.image)
	testing.expect(t, self.image.frame != nil && self.image.tile == tile)
	region := mln_gfx.Texture_Region {
		size = {1, 1},
	}
	frame = shared_image_frame_create(
		Image_Frame_Texture{source = mln_gfx.gpu_image_create(Decoded{}), region = region},
	)
	testing.expect(t, render_image_source_set_frame(&self.image, frame))
	support.arc_release(frame)
	render_image_source_clear_gpu_frames(&self.image)
	testing.expect(t, self.image.frame == nil && self.image.tile == nil && !self.image.frame_dirty)
}

// Tests of source_render_source.odin.

@(require_results)
tile_in :: proc(wrap: i16, z: u8, x, y: u32) -> Unwrapped_Tile_ID {
	return Unwrapped_Tile_ID{wrap, mln_style.canonical_tile_id_make(z, x, y)}
}

// Makes the render tiles of the frame that `frames` last updated.
make_render_tiles :: proc(frames: ^Frames, sort_by_y: bool) {
	transform := transform_parameters_make(&frames.test.transform.state.view)
	defer transform_parameters_destroy(&transform)
	render_source_update_render_tiles(
		&frames.render_source,
		&frames.store,
		&Render_Tile_Parameters{transform = &transform, sort_by_y = sort_by_y},
	)
}

// The order by y goes down the turned view's screen, and along its rows from the
// left.
@(test)
port__source__render_source__tiles_order_down_the_screen :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_make("mercator", {1024, 1024}, 0)
	defer frames_destroy(&frames)
	frames_load(&frames, 179.0, 6.0) // Below 5.5, the bearing locks to north.
	for degrees in ([?]f64{0.0, 30.0, -100.0}) {
		transform_jump_to(&frames.test.transform, &Camera_Options{bearing = degrees})
		bearing := view_bearing_rad(&frames.test.transform.state.view)
		testkit.expect_abs_diff_eq(t, bearing, math.to_radians(degrees), epsilon = 1e-9)
		frames_update_rendering(&frames, true)
		make_render_tiles(&frames, true)
		tiles := render_source_render_tiles(&frames.render_source)
		order := render_source_tile_order(&frames.render_source, .By_Y, false)
		testing.expect(t, len(tiles) >= 9 && len(order) == len(tiles))
		by_id := render_source_tile_order(&frames.render_source, .By_Id, false)
		testing.expect(t, len(by_id) == len(tiles))
		for index, i in by_id {
			testing.expect_value(t, index, i)
		}
		seen: bit_set[0 ..< 128]
		last := [2]f64{math.NEG_INF_F64, math.NEG_INF_F64}
		wraps: bit_set[-1 ..= 1]
		for index in order {
			id := tiles[index].id
			wraps += {int(id.wrap)}
			seen += {index}
			x := f64(id.canonical.x) + f64(id.wrap) * f64(u32(1) << id.canonical.z)
			y := f64(id.canonical.y)
			sin, cos := math.sin(math.to_radians(degrees)), math.cos(math.to_radians(degrees))
			// How far right and down the tile is on the screen.
			at := [2]f64{x * cos + y * sin, y * cos - x * sin}
			testing.expectf(
				t,
				at.y > last.y + 1e-9 || abs(at.y - last.y) < 1e-9 && at.x > last.x,
				"%v at %v after %v",
				id,
				at,
				last,
			)
			last = at
		}
		testing.expect(t, card(seen) == len(tiles) && card(wraps) == 2)
	}
	make_render_tiles(&frames, false)
	testing.expect_value(t, len(render_source_tile_order(&frames.render_source, .By_Y, false)), 0)
	render_source_release_render_data(&frames.render_source)
	testing.expect_value(t, len(render_source_render_tiles(&frames.render_source)), 0)
	testing.expect_value(t, len(render_source_tile_order(&frames.render_source, .By_Id, false)), 0)
}

// Raster tiles that fade in from parents the frame doesn't render have those
// parents after them, each once, in no order.
@(test)
port__source__render_source__fading_tiles_find_their_parents :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_of(.Raster, "mercator", {1024, 1024}, 0)
	defer frames_destroy(&frames)
	start := time.Tick {
		_nsec = i64(time.Second),
	}
	frames.time = start
	frames_load(&frames, 30.0, 2.0)
	frames.time = time.tick_add(start, time.Second)
	frames_update(&frames, 30.0, 2.0)
	make_render_tiles(&frames, true)
	for &tile in render_source_render_tiles(&frames.render_source) {
		testing.expect(t, tile.fade == nil)
	}

	frames.time = time.tick_add(start, 2 * time.Second)
	frames_load(&frames, 30.0, 3.0)
	frames.time = time.tick_add(start, 2 * time.Second + 100 * time.Millisecond)
	frames_update(&frames, 30.0, 3.0)
	make_render_tiles(&frames, true)
	tiles := render_source_render_tiles(&frames.render_source)
	order := render_source_tile_order(&frames.render_source, .By_Id, false)
	parents := make(map[Unwrapped_Tile_ID]struct{}, context.temp_allocator)
	for &tile, i in tiles {
		id := tile.id
		if i >= len(order) {
			testing.expectf(t, tile.fade_parent_only && tile.fade == nil && id.canonical.z == 2, "%v", id)
			testing.expectf(t, id not_in parents, "%v twice", id)
			parents[id] = {}
			continue
		}
		testing.expect(t, order[i] == i && !tile.fade_parent_only && id.canonical.z == 3)
		fade, fades := tile.fade.?
		if !testing.expectf(t, fades, "%v", id) {
			continue
		}
		testing.expect(t, fade.fade_in && fade.elapsed == 100 * time.Millisecond)
		parent, ok := fade.parent.?
		if testing.expect(t, ok && parent >= len(order) && parent < len(tiles)) {
			testing.expectf(t, unwrapped_tile_id_is_child_of(id, tiles[parent].id), "%v: %v", id, tiles[parent].id)
		}
	}
	// Two of them of two tiles.
	testing.expect_value(t, len(parents), 4)
	testing.expect_value(t, len(order), 6)
	testing.expect_value(t, len(render_source_tile_order(&frames.render_source, .By_Y, false)), len(order))
	contents := make([dynamic]Maybe(Tile_Content), context.temp_allocator)
	render_source_tile_contents(&frames.render_source, &frames.store.sources, &contents)
	testing.expect_value(t, len(contents), len(tiles))
	for content, i in contents {
		_, shows := content.?
		testing.expectf(t, shows, "%v", tiles[i].id)
	}
}

// The origin runs once for a version of its source, before the sources update
// or as they do, and again for one that needs relayout. A relayout that finds
// no cover waits for one.
@(test)
port__source__render_source__an_origin_runs_once_a_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_make("mercator", {512, 512}, 0)
	defer frames_destroy(&frames)
	render_source := &frames.render_source
	tiles, is_tiles := &render_source.(Tile_Source)
	if !testing.expect(t, is_tiles) {
		return
	}
	update_origin :: proc(frames: ^Frames) {
		parameters := Update_Parameters {
			mode        = .Continuous,
			pixel_ratio = 1.0,
			view        = view_clone(&frames.test.transform.state.view),
			max_zoom    = 22.0,
		}
		defer view_destroy(&parameters.view)
		render_source_update_origin(&frames.render_source, &frames.store, &frames.source, &parameters)
	}
	update :: proc(frames: ^Frames, source: ^mln_style.Source, needs_relayout: bool) {
		file_source := file_source_retain(&frames.file_source.file_source)
		parameters := source_test_parameters(&frames.test, .Continuous, file_source)
		defer tile_parameters_destroy(&parameters)
		render_source_update(
			&frames.render_source,
			&frames.store,
			mln_style.source_clone(source),
			frames.layers[:],
			true,
			needs_relayout,
			&parameters,
		)
	}
	source_test_look_at(&frames.test, mln_style.Lat_Lng{}, 1.0)

	_, covered := render_source_cover(render_source, &frames.store)
	testing.expect(t, !covered)
	testing.expect(t, render_source_max_zoom(render_source) == nil)
	Kind :: enum {
		Prepared,
		Relayout,
		Other_Version,
	}
	common := frames.source.common
	common.max_overscale_factor = 4
	other := mln_style.source_with_common(&frames.source, common)
	defer mln_style.source_destroy(&other)
	for kind in Kind {
		update_origin(&frames)
		testing.expect_value(t, render_source_max_zoom(render_source), 14)
		// A mark on the cover, by which the update shows whether it took it.
		prepared, ok := &tiles.prepared_origin.?
		cover, has_cover := &prepared.cover.?
		if !testing.expect(t, ok && has_cover) {
			return
		}
		cover.zoom_range.max = 5
		marked, _ := render_source_cover(render_source, &frames.store)
		testing.expect_value(t, marked.zoom_range.max, 5)
		update(&frames, &other if kind == .Other_Version else &frames.source, kind == .Relayout)
		testing.expect(t, tiles.prepared_origin == nil)
		testing.expect_value(t, render_source_max_zoom(render_source), 5 if kind == .Prepared else 14)
	}

	// A source whose tileset hasn't loaded has no cover.
	empty := mln_style.tileset_vector_source("source", strings.clone("http://tiles"), mln_style.Partial_Tileset{})
	defer mln_style.source_destroy(&empty)
	render_source_destroy(render_source)
	frames.render_source = create_render_source(&empty, &frames.store)
	tiles, _ = &render_source.(Tile_Source)
	update(&frames, &empty, false)
	testing.expect(t, !tiles.relayout_pending && tiles.max_zoom == nil)
	update(&frames, &empty, true)
	testing.expect(t, tiles.relayout_pending)
	update(&frames, &empty, false)
	testing.expect(t, tiles.relayout_pending)
	update(&frames, &frames.source, false)
	testing.expect(t, !tiles.relayout_pending)
	testing.expect_value(t, render_source_max_zoom(render_source), 14)
}

// Tiles order by y with the finest first, across the world's copies, and without
// those that only a fading child needs.
@(test)
port__source__render_source__tiles_of_finer_zooms_order_first :: proc(t: ^testing.T) {
	testkit.begin(t)
	ids := [?]Unwrapped_Tile_ID {
		tile_in(0, 1, 0, 1),
		tile_in(1, 2, 0, 0),
		tile_in(0, 2, 3, 3),
		tile_in(-1, 2, 3, 0),
		tile_in(0, 0, 0, 0),
		tile_in(0, 2, 0, 0),
		tile_in(0, 1, 0, 0),
	}
	source := Tile_Source {
		render_tiles = make([dynamic]Render_Tile),
		order_by_y   = make([dynamic]int),
	}
	defer tile_source_destroy(&source)
	for id in ids {
		append(
			&source.render_tiles,
			render_tile_of_tile_id(id, unwrapped_tile_id_overscale_to(id, id.canonical.z), false),
		)
	}
	source.render_tiles[2].fade_parent_only = true
	tile_source_sort_by_y(&source, 0.0)
	testing.expectf(t, slice.equal(source.order_by_y[:], []int{3, 5, 1, 6, 0, 4}), "%v", source.order_by_y)
}

// The symbols' tiles that the view left are held for their fade, by which only
// the order by y has them.
@(test)
port__source__render_source__held_tiles_are_not_in_the_order_by_id :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_make("mercator", {512, 512}, 0)
	defer frames_destroy(&frames)
	layers_destroy(&frames.layers)
	frames.layers = symbol_layers()
	frames_load(&frames, 0.0, 3.0)
	frames_update(&frames, 120.0, 3.0)
	make_render_tiles(&frames, true)
	tiles := render_source_render_tiles(&frames.render_source)
	order := render_source_tile_order(&frames.render_source, .By_Id, false)
	held := 0
	for &tile, i in tiles {
		if tile.tile_hold_for_fade {
			held += 1
		}
		testing.expect_value(t, slice.contains(order, i), !tile.tile_hold_for_fade)
	}
	testing.expect(t, held > 0)
	testing.expect_value(t, len(order), len(tiles) - held)
	testing.expect_value(t, len(render_source_tile_order(&frames.render_source, .By_Y, false)), len(tiles))
}

// A render tile has its rendered tile's mask; a source clips its occluders while
// it is enabled.
@(test)
port__source__render_source__masks_and_occluders_come_from_the_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_make("mercator", {512, 512}, 0)
	defer frames_destroy(&frames)
	frames_load(&frames, 0.0, 1.0)
	pyramid := frames_pyramid(&frames)
	it := source_tiles_rendered(pyramid)
	first, ok := source_tiles_rendered_next(&it)
	if !testing.expect(t, ok) {
		return
	}
	first.mask^ = tile_mask_from_iter({{1, 1, 0}, {1, 0, 1}})
	make_render_tiles(&frames, false)
	mask := &render_source_render_tiles(&frames.render_source)[0].mask
	testing.expect(t, mask != first.mask && tile_mask_equal(mask, first.mask))

	sources := &frames.store.sources
	occluder := tile_in(0, 1, 0, 0)
	clear(&pyramid.clip_occluders)
	append(&pyramid.clip_occluders, occluder)
	occluders := render_source_clip_occluders(&frames.render_source, sources)
	testing.expect(t, slice.equal(occluders, []Unwrapped_Tile_ID{occluder}))
	render_source_base(&frames.render_source).enabled = false
	testing.expect_value(t, len(render_source_clip_occluders(&frames.render_source, sources)), 0)
}

// A source keeps the tiles that terrain reads of it, and only of it.
@(test)
port__source__render_source__terrain_reads_are_its_sources :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	for id in ([?]string{"source", "other"}) {
		frames := frames_of(.Raster_Dem, "mercator", {512, 512}, 0)
		defer frames_destroy(&frames)
		source_test_look_at(&frames.test, mln_style.Lat_Lng{}, 3.0)
		read := data_tile_id_from_zxy(3, 7, 7)
		dem_tiles := make([dynamic]Data_Tile_ID)
		defer delete(dem_tiles)
		append(&dem_tiles, read)
		terrain := Terrain_Cover {
			source_id = id,
			dem_tiles = dem_tiles,
		}
		file_source := file_source_retain(&frames.file_source.file_source)
		parameters := source_test_parameters(&frames.test, .Continuous, file_source)
		defer tile_parameters_destroy(&parameters)
		parameters.terrain = &terrain
		render_source_update(
			&frames.render_source,
			&frames.store,
			mln_style.source_clone(&frames.source),
			frames.layers[:],
			true,
			false,
			&parameters,
		)
		asked := stub_file_source_held(frames.file_source)
		defer stub_file_source_resources_destroy(&asked)
		tiles := requested_tiles(asked[:])
		defer delete(tiles, context.allocator)
		testing.expectf(
			t,
			slice.contains(tiles, Requested_Tiles_Result{3, 7, 7}) == (id == "source"),
			"%s: %v",
			id,
			tiles,
		)
	}
}
