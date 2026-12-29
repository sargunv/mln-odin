#+test
#+private file
#+build linux:android
package mln_ffi_c

// Tests of render_target.odin's Android window target.

@(require) import "core:c" // feature: vulkan, gl
@(require) import "core:fmt" // feature: vulkan, gl
@(require) import "core:sync" // feature: vulkan, gl
@(require) import "core:testing" // feature: vulkan, gl

@(require) import "mln:support" // feature: vulkan, gl
@(require) import "mln:support/testkit" // feature: vulkan, gl

when FEATURE_VULKAN || FEATURE_GL {
	foreign import media "system:mediandk"

	Image_Reader :: struct {}
	Image :: struct {}
	Image_Listener :: struct {
		data:         rawptr,
		on_available: proc "c" (data: rawptr, reader: ^Image_Reader),
	}
	IMAGE_FORMAT_RGBA_8888 :: 1
	HARDWARE_BUFFER_USAGE_CPU_READ_OFTEN :: 3

	@(default_calling_convention = "c")
	foreign media {
		AImageReader_newWithUsage :: proc(width, height, format: i32, usage: u64, max_images: i32, reader: ^^Image_Reader) -> c.int ---
		AImageReader_delete :: proc(reader: ^Image_Reader) ---
		AImageReader_getWindow :: proc(reader: ^Image_Reader, window: ^rawptr) -> c.int ---
		AImageReader_setImageListener :: proc(reader: ^Image_Reader, listener: ^Image_Listener) -> c.int ---
		AImageReader_acquireNextImage :: proc(reader: ^Image_Reader, image: ^^Image) -> c.int ---
		AImage_delete :: proc(image: ^Image) ---
		AImage_getWidth :: proc(image: ^Image, width: ^i32) -> c.int ---
		AImage_getHeight :: proc(image: ^Image, height: ^i32) -> c.int ---
		AImage_getPlaneRowStride :: proc(image: ^Image, plane: c.int, stride: ^i32) -> c.int ---
		AImage_getPlaneData :: proc(image: ^Image, plane: c.int, data: ^[^]u8, length: ^c.int) -> c.int ---
	}

	// A map presents its frames to an Android window, here the one of an image reader, which
	// a test without an activity can make and read.
	when FEATURE_VULKAN {
		@(test)
		port__render_target__a_map_presents_its_frames_to_an_android_window :: proc(t: ^testing.T) {
			testkit.begin(t)
			present_to_window(t, .VULKAN)
		}
	}

	when FEATURE_GL {
		@(test)
		port__render_target__a_map_presents_its_frames_to_an_android_window_with_opengl :: proc(t: ^testing.T) {
			testkit.begin(t)
			present_to_window(t, .OPEN_GL)
		}
	}

	present_to_window :: proc(t: ^testing.T, backend: mln_render_backend) {
		context.allocator = support.process_allocator()
		device_options := sized(mln_gpu_device_options)
		device_options.fields = {.BACKEND}
		device_options.backend = backend
		device: mln_gpu_device
		made_device := _export_mln_gpu_device_create(&device_options, &device, nil)
		if !testkit.require_device(t, made_device == .OK) do return
		defer tests_dispose(device)
		reader: ^Image_Reader
		made := AImageReader_newWithUsage(
			32,
			16,
			IMAGE_FORMAT_RGBA_8888,
			HARDWARE_BUFFER_USAGE_CPU_READ_OFTEN,
			3,
			&reader,
		)
		fmt.assertf(made == 0, "AImageReader_newWithUsage(): %d", made)
		defer AImageReader_delete(reader)
		presented: sync.Sema
		listener := Image_Listener{&presented, proc "c" (data: rawptr, _: ^Image_Reader) {
				sync.sema_post((^sync.Sema)(data))
			}}
		testing.expect_value(t, AImageReader_setImageListener(reader, &listener), 0)
		window: rawptr
		testing.expect_value(t, AImageReader_getWindow(reader, &window), 0)

		runtime_ := create()
		map_options_ := tests_options(2.0)
		map_ := create_map(runtime_, &map_options_)
		styled := waiter_make()
		style := style_text(
			`{"version":8,"sources":{},"layers":[{"id":"bg","type":"background","paint":{"background-color":"#ff8000"}}]}`,
		)
		status_ := _export_mln_map_set_style(map_, &style, &styled.descriptor, nil)
		fmt.assertf(status_ == .OK, "mln_map_set_style(): %v", status_)
		testing.expect_value(t, waiter_status(styled), mln_status.OK)
		target := sized(mln_render_target)
		target.kind = .ANDROID_WINDOW
		target.data.android_window = {
			logical_size = {width = 16, height = 8},
			window = window,
		}
		options := tests_attach_options()
		attached := waiter_make()
		status_ = _export_mln_map_attach_target(map_, &target, device, &options, &attached.descriptor, nil)
		fmt.assertf(status_ == .OK, "mln_map_attach_target(): %v", status_)
		testing.expect_value(t, waiter_status(attached), mln_status.OK)

		expected := [4]u8{255, 128, 0, 255} when FEATURE_LAYER_BACKGROUND else [4]u8{0, 0, 0, 0}
		for token in u64(1) ..= 3 {
			testing.expect_value(t, demand(map_, {.FORCE}, token), mln_status.OK)
			result := wait_for_result(map_)
			testing.expect_value(t, result.token, token)
			testing.expect_value(t, result.disposition, mln_render_result.RENDERED)
			sync.sema_wait(&presented)

			image: ^Image
			acquired := AImageReader_acquireNextImage(reader, &image)
			fmt.assertf(acquired == 0, "AImageReader_acquireNextImage(): %d", acquired)
			defer AImage_delete(image)
			width, height, stride: i32
			data: [^]u8
			length: c.int
			AImage_getWidth(image, &width)
			AImage_getHeight(image, &height)
			AImage_getPlaneRowStride(image, 0, &stride)
			read := AImage_getPlaneData(image, 0, &data, &length)
			fmt.assertf(read == 0, "AImage_getPlaneData(): %d", read)
			testing.expect_value(t, [2]i32{width, height}, [2]i32{32, 16})
			rows: for y in 0 ..< int(height) {
				for x in 0 ..< int(width) {
					pixel := (^[4]u8)(&data[y * int(stride) + x * 4])^
					testing.expectf(t, pixel == expected, "%v at %d, %d", pixel, x, y) or_break rows
				}
			}
		}
		release_map(map_)
		release(runtime_)
	}
}
