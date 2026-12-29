#+build darwin
#+test
#+private file
package mln_builtins

@(require) import "core:slice" // feature: video
@(require) import "core:strings" // feature: video
@(require) import CF "core:sys/darwin/CoreFoundation" // feature: video
@(require) import "core:testing" // feature: video
@(require) import "core:time" // feature: video
@(require) import mln_engine "mln:engine" // feature: video
@(require) import mln_gfx "mln:gfx" // feature: video
@(require) import "mln:support" // feature: video
@(require) import "mln:support/testkit" // feature: video
@(require) import "mln:sys/darwin" // feature: video
@(require) import CM "vendor:darwin/CoreMedia" // feature: video

when FEATURE_VIDEO {
	// The caller releases the buffer (+1), or hands it on.
	create_pixel_buffer :: proc(
		t: ^testing.T,
		width: int,
		height: int,
		format: darwin.OSType,
	) -> darwin.CVPixelBufferRef {
		raw: darwin.CVPixelBufferRef
		// Nil allocator and attributes use CoreVideo's defaults.
		status := darwin.CVPixelBufferCreate(nil, uint(width), uint(height), format, nil, &raw)
		testing.expect_value(t, status, darwin.kCVReturnSuccess)
		// CVPixelBufferCreate returns an owned +1 reference.
		testing.expect(t, raw != nil, "non-null pixel buffer")
		return raw
	}

	@(test)
	sources__video__apple__tests__planar_nv12_cpu_fallback_reads_luma_and_chroma_planes :: proc(t: ^testing.T) {
		testkit.begin(t)
		buffer := create_pixel_buffer(t, 4, 2, darwin.kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
		if buffer == nil {
			return
		}
		testing.expect(t, bool(darwin.CVPixelBufferIsPlanar(buffer)))
		testing.expect_value(t, darwin.CVPixelBufferGetPlaneCount(buffer), 2)

		// Unlocked below.
		testing.expect_value(t, darwin.CVPixelBufferLockBaseAddress(buffer, {}), darwin.kCVReturnSuccess)
		y_stride := int(darwin.CVPixelBufferGetBytesPerRowOfPlane(buffer, 0))
		y_base := ([^]u8)(darwin.CVPixelBufferGetBaseAddressOfPlane(buffer, 0))
		for row in 0 ..< 2 {
			// Within the locked Y plane's bounds.
			dst := y_base[row * y_stride:][:4]
			copy(dst, []u8{10 + u8(row), 20, 30, 40})
		}
		uv_stride := int(darwin.CVPixelBufferGetBytesPerRowOfPlane(buffer, 1))
		testing.expect(t, uv_stride >= 4)
		uv_base := ([^]u8)(darwin.CVPixelBufferGetBaseAddressOfPlane(buffer, 1))
		// Within the locked UV plane's bounds (1 row of 4 bytes).
		uv_dst := uv_base[:4]
		copy(uv_dst, []u8{100, 150, 200, 250})
		// Locked above with matching flags.
		darwin.CVPixelBufferUnlockBaseAddress(buffer, {})

		decoded, err := frame(buffer, 0.5, false)
		defer mln_engine.video_frame_destroy(&decoded)
		testing.expectf(t, err == nil, "planar NV12 CPU frame: %v", err)
		testing.expect_value(t, decoded.size, {4, 2})
		nv12, ok := &decoded.pixels.(mln_engine.Video_Pixels_Nv12)
		if !testing.expectf(t, ok, "expected CPU NV12 frame, got %v", decoded.pixels) {
			return
		}
		testing.expect_value(t, nv12.color.range, mln_gfx.Yuv_Range.Full)
		testing.expect_value(t, nv12.y.stride, 4)
		testing.expect_value(t, nv12.uv.stride, 4)
		testing.expect(t, slice.equal(nv12.y.data[:], []u8{10, 20, 30, 40, 11, 20, 30, 40}))
		testing.expect(t, slice.equal(nv12.uv.data[:], []u8{100, 150, 200, 250}))
	}

	@(test)
	sources__video__apple__tests__copy_plane_rejects_null_or_short_planes_without_panicking :: proc(t: ^testing.T) {
		testkit.begin(t)
		is_err :: proc(base: [^]u8, stride, rows, row_bytes, height: int) -> bool {
			plane, err := copy_plane(base, stride, rows, row_bytes, height)
			mln_gfx.cpu_plane_destroy(&plane)
			return err != nil
		}
		pixel := u8(0)
		testing.expect(t, is_err(nil, 16, 2, 16, 2))
		testing.expect(t, is_err(&pixel, 0, 2, 4, 2))
		testing.expect(t, is_err(&pixel, 2, 2, 4, 2))
		testing.expect(t, is_err(&pixel, 4, 1, 4, 2))
	}

	// A file source that answers nothing.
	Silent_File_Source :: struct {
		using arc:   support.Arc,
		file_source: mln_engine.File_Source,
	}

	@(rodata)
	silent_file_source_vtable := mln_engine.File_Source_VTable {
		load = proc(self: ^mln_engine.File_Source, resource: ^mln_engine.Resource, responder: mln_engine.Responder) {
			owned := responder
			mln_engine.responder_destroy(&owned)
		},
		can_request = proc(self: ^mln_engine.File_Source, resource: ^mln_engine.Resource) -> bool {
			return true
		},
	}

	silent_file_source_create :: proc() -> ^Silent_File_Source {
		self := support.arc_create(Silent_File_Source{})
		self.file_source = {
			owner  = &self.arc,
			vtable = &silent_file_source_vtable,
		}
		return self
	}

	// A request to play `urls`, whose frames go to `slot`. Takes ownership of
	// `file_source`, which may be nil; takes its own reference to `slot`.
	open_request :: proc(
		urls: []string,
		file_source: ^mln_engine.File_Source,
		slot: ^mln_engine.Frame_Slot,
	) -> mln_engine.Open_Request {
		list := make([dynamic]string, 0, len(urls))
		for url in urls {
			append(&list, strings.clone(url))
		}
		return {urls = list, file_source = file_source, frames = mln_engine.Frame_Sink{slot = support.arc_clone(slot)}}
	}

	// A request that the player refuses is let go of on every path: nothing holds
	// the slot or the file source any more.
	@(test)
	port__sources__video__apple__a_refused_request_is_freed :: proc(t: ^testing.T) {
		testkit.begin(t)
		players := platform_players()
		defer mln_engine.video_players_release(players)
		slot := mln_engine.frame_slot_create()
		defer support.arc_release(slot)
		source := silent_file_source_create()
		defer support.arc_release(source)

		player, err := mln_engine.video_players_open(
			players,
			open_request({}, &support.arc_clone(source).file_source, slot),
		)
		testing.expect(t, player == nil)
		testing.expect_value(t, err, "a video source without URLs")
		testing.expect_value(t, support.arc_strong_count(source), 1)
		testing.expect_value(t, support.arc_strong_count(slot), 1)

		player, err = mln_engine.video_players_open(players, open_request({"https://example.com/a.mp4"}, nil, slot))
		testing.expect(t, player == nil)
		testing.expect_value(t, err, "AVFoundation video playback requires a file source")
		testing.expect_value(t, support.arc_strong_count(slot), 1)
	}

	// Destroying a player joins its frame thread although the main queue, which
	// no test runs, never opens the video: the player reports no failure, and a
	// renderer that refuses its GPU frames afterwards wakes nothing.
	@(test)
	port__sources__video__apple__destroying_a_player_ends_its_frame_thread :: proc(t: ^testing.T) {
		testkit.begin(t)
		// The work left on the main queue keeps what the player shares, and with
		// it the slot and the file source, for the rest of the process.
		context.allocator = support.process_allocator()
		players := platform_players()
		defer mln_engine.video_players_release(players)
		slot := mln_engine.frame_slot_create()
		defer support.arc_release(slot)

		player, err := mln_engine.video_players_open(
			players,
			open_request({"https://example.com/a.mp4"}, &silent_file_source_create().file_source, slot),
		)
		testing.expect_value(t, err, nil)
		if !testing.expect(t, player != nil) {
			return
		}
		player.vtable.play(player)
		player.vtable.seek(player, time.Second)
		player.vtable.pause(player)
		player.vtable.destroy(player)
		testing.expect_value(t, mln_engine.frame_slot_failure(slot), nil)
		testing.expect(t, testkit.maybe(mln_engine.frame_slot_newest(slot)) == nil)
		mln_engine.frame_slot_refuse_gpu_frames(slot)
		testing.expect(t, mln_engine.frame_slot_gpu_frames_refused(slot))
	}

	// The type that the resource loader names comes from the last segment of a
	// URL's path.
	@(test)
	port__sources__video__apple__a_url_names_the_type_of_its_video :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			url:       string,
			extension: string,
			type:      string,
		}
		cases := []Case {
			{"https://example.com/a.mp4", "mp4", "public.mpeg-4"},
			{"https://example.com/a.b.MOV", "MOV", "com.apple.quicktime-movie"},
			{"https://example.com/a.qt?b=c.webm", "qt", "com.apple.quicktime-movie"},
			{"https://example.com/a.m4v#b.webm", "m4v", "com.apple.m4v-video"},
			{"https://example.com/a.webm?x/y.mov#z", "webm", "org.webmproject.webm"},
			{"https://example.com/a.webm#z?x/y.mov", "webm", "org.webmproject.webm"},
			{"https://example.com/a.3gp", "3gp", "public.3gpp"},
			{"a.3gpp", "3gpp", "public.3gpp"},
			{"a.3g2", "3g2", "public.3gpp2"},
			{"a.ts", "ts", "public.mpeg-2-transport-stream"},
			{"a.mts", "mts", "public.mpeg-2-transport-stream"},
			{"a.M2ts", "M2ts", "public.mpeg-2-transport-stream"},
			{"https://example.com", "com", "public.mpeg-4"},
			{"https://example.com/a", "", "public.mpeg-4"},
			{"https://example.com/a.webm/b", "", "public.mpeg-4"},
			{"https://example.com/.webm", "", "public.mpeg-4"},
			{"https://example.com/a.", "", "public.mpeg-4"},
			{"https://example.com/a.we-bm", "", "public.mpeg-4"},
			{"https://example.com/a.wébm", "", "public.mpeg-4"},
			{"", "", "public.mpeg-4"},
		}
		for c_ in cases {
			extension := video_url_extension(c_.url)
			testing.expectf(t, extension == c_.extension, "%s: %q", c_.url, extension)
			type := video_content_type(extension)
			testing.expectf(t, type == c_.type, "%s: %s", c_.url, type)
		}
	}

	@(test)
	port__sources__video__apple__a_time_has_seconds_only_when_its_a_number :: proc(t: ^testing.T) {
		testkit.begin(t)
		testing.expect_value(t, testkit.maybe(video_time_seconds(CM.TimeMake(1500, 600))), 2.5)
		testing.expect_value(t, testkit.maybe(video_time_seconds(CM.TimeMake(-1, 4))), -0.25)
		testing.expect_value(t, testkit.maybe(video_time_seconds(CM.kTimeZero)), 0.0)
		testing.expect_value(t, testkit.maybe(video_time_seconds(CM.kTimeInvalid)), nil)
		testing.expect_value(t, testkit.maybe(video_time_seconds(CM.kTimeIndefinite)), nil)
		testing.expect_value(t, testkit.maybe(video_time_seconds(CM.kTimePositiveInfinity)), nil)
		testing.expect_value(t, testkit.maybe(video_time_seconds(CM.kTimeNegativeInfinity)), nil)
		for timescale in ([]i32{0, -600}) {
			time_ := CM.TimeMake(1500, 600)
			time_.timescale = timescale
			testing.expect_value(t, testkit.maybe(video_time_seconds(time_)), nil)
		}
	}

	// A frame's matrix is the one its buffer names, BT.709 for a name that isn't
	// known, and else that of its height; its range is the pixel format's.
	@(test)
	port__sources__video__apple__a_frame_has_its_buffers_colors :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			name:    CF.StringRef, // nil: no attachment.
			height:  int,
			matrix_: mln_gfx.Yuv_Matrix,
		}
		cases := []Case {
			{nil, 576, .Bt601},
			{nil, 578, .Bt709},
			{nil, 2160, .Bt2020},
			{darwin.kCVImageBufferYCbCrMatrix_ITU_R_601_4, 2160, .Bt601},
			{darwin.kCVImageBufferYCbCrMatrix_ITU_R_709_2, 2, .Bt709},
			{darwin.kCVImageBufferYCbCrMatrix_ITU_R_2020, 2, .Bt2020},
			{darwin.kCVPixelBufferIOSurfacePropertiesKey, 2, .Bt709},
		}
		for c_ in cases {
			for full in ([]bool{false, true}) {
				format := darwin.kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
				range := mln_gfx.Yuv_Range.Limited
				if full {
					format = darwin.kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
					range = .Full
				}
				buffer := create_pixel_buffer(t, 2, c_.height, format)
				if buffer == nil {
					return
				}
				if c_.name != nil {
					darwin.CVBufferSetAttachment(
						buffer,
						darwin.kCVImageBufferYCbCrMatrixKey,
						CF.TypeRef(c_.name),
						.ShouldPropagate,
					)
				}
				decoded, err := frame(buffer, nil, false)
				defer mln_engine.video_frame_destroy(&decoded)
				testing.expect_value(t, err, nil)
				testing.expect_value(t, decoded.time, nil)
				nv12, ok := &decoded.pixels.(mln_engine.Video_Pixels_Nv12)
				if testing.expect(t, ok, "an NV12 frame") {
					testing.expect_value(t, nv12.color, mln_gfx.Yuv_Color{matrix_ = c_.matrix_, range = range})
				}
			}
		}
	}

	// A frame for the GPU is the buffer itself, which it retains until it drops.
	@(test)
	port__sources__video__apple__a_gpu_frame_owns_its_buffer :: proc(t: ^testing.T) {
		testkit.begin(t)
		buffer := create_pixel_buffer(t, 4, 2, darwin.kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
		if buffer == nil {
			return
		}
		CF.Retain(CF.TypeRef(buffer))
		defer CF.Release(CF.TypeRef(buffer))
		held := CF.GetRetainCount(CF.TypeRef(buffer))
		decoded, err := frame(buffer, 1.5, true)
		testing.expect_value(t, err, nil)
		testing.expect_value(t, decoded.time, 1.5)
		testing.expect_value(t, decoded.size, {4, 2})
		image, ok := decoded.pixels.(^mln_gfx.Gpu_Image)
		if testing.expect(t, ok, "a frame in GPU memory") {
			gpu_frame := mln_gfx.gpu_image_downcast(image, mln_gfx.Gpu_Frame)
			if testing.expect(t, gpu_frame != nil, "a decoder's frame") {
				pixels, is_buffer := &gpu_frame.(mln_gfx.Gpu_Frame_Cv_Pixel_Buffer)
				if testing.expect(t, is_buffer, "a CVPixelBuffer") {
					testing.expect(t, rawptr(pixels.buffer) == rawptr(buffer))
					testing.expect_value(t, pixels.color, mln_gfx.Yuv_Color{matrix_ = .Bt601, range = .Limited})
				}
			}
		}
		testing.expect_value(t, CF.GetRetainCount(CF.TypeRef(buffer)), held)
		mln_engine.video_frame_destroy(&decoded)
		testing.expect_value(t, CF.GetRetainCount(CF.TypeRef(buffer)), held - 1)
	}

	// An odd width and height round the chroma plane's up, and a refused buffer is
	// released.
	@(test)
	port__sources__video__apple__a_frame_has_whole_chroma_samples_or_an_error :: proc(t: ^testing.T) {
		testkit.begin(t)
		odd := create_pixel_buffer(t, 5, 3, darwin.kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
		if odd == nil {
			return
		}
		decoded, err := frame(odd, nil, false)
		defer mln_engine.video_frame_destroy(&decoded)
		testing.expect_value(t, err, nil)
		testing.expect_value(t, decoded.size, {5, 3})
		if nv12, ok := &decoded.pixels.(mln_engine.Video_Pixels_Nv12); testing.expect(t, ok, "an NV12 frame") {
			testing.expect_value(t, nv12.y.stride, 5)
			testing.expect_value(t, len(nv12.y.data), 15)
			testing.expect_value(t, nv12.uv.stride, 6)
			testing.expect_value(t, len(nv12.uv.data), 12)
		}

		for gpu in ([]bool{false, true}) {
			bgra := create_pixel_buffer(t, 4, 2, darwin.kCVPixelFormatType_32BGRA)
			if bgra == nil {
				return
			}
			CF.Retain(CF.TypeRef(bgra))
			held := CF.GetRetainCount(CF.TypeRef(bgra))
			_, bgra_err := frame(bgra, nil, gpu)
			testing.expect_value(t, bgra_err, `frames of pixel format "BGRA"`)
			testing.expect_value(t, CF.GetRetainCount(CF.TypeRef(bgra)), held - 1)
			CF.Release(CF.TypeRef(bgra))
		}
	}

	@(test)
	port__sources__video__apple__copy_plane_packs_rows_or_says_what_is_wrong :: proc(t: ^testing.T) {
		testkit.begin(t)
		pixels := [12]u8{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12}
		expect_plane :: proc(
			t: ^testing.T,
			base: [^]u8,
			stride, rows, row_bytes, height: int,
			expected: []u8,
			loc := #caller_location,
		) {
			plane, err := copy_plane(base, stride, rows, row_bytes, height)
			defer mln_gfx.cpu_plane_destroy(&plane)
			testing.expect_value(t, err, nil, loc)
			testing.expect_value(t, plane.stride, row_bytes, loc)
			testing.expectf(t, slice.equal(plane.data[:], expected), "%v", plane.data, loc = loc)
		}
		expect_plane(t, &pixels[0], 4, 3, 4, 3, pixels[:])
		expect_plane(t, &pixels[0], 4, 3, 4, 2, pixels[:8])
		expect_plane(t, &pixels[0], 4, 3, 3, 2, {1, 2, 3, 5, 6, 7})

		expect_error :: proc(
			t: ^testing.T,
			base: [^]u8,
			stride, rows, row_bytes, height: int,
			expected: string,
			loc := #caller_location,
		) {
			plane, err := copy_plane(base, stride, rows, row_bytes, height)
			mln_gfx.cpu_plane_destroy(&plane)
			testing.expect_value(t, err, expected, loc)
		}
		expect_error(t, nil, 4, 3, 4, 3, "pixel buffer has a null base address")
		expect_error(t, &pixels[0], 4, 1, 5, 2, "pixel buffer plane too small (4x1, need at least 5x2)")
		expect_error(t, &pixels[0], max(int), 3, 4, 3, "pixel buffer plane byte size overflow")
	}
}
