#+build darwin
#+test
#+private file
package mln_ffi_runtime_tests_integration

// Frames in IOSurface-backed `CVPixelBuffer`s, which the Metal backend imports
// and the others refuse.

@(require) import "core:fmt" // feature: video, metal
@(require) import CF "core:sys/darwin/CoreFoundation" // feature: video, metal
@(require) import "core:testing" // feature: video, metal
@(require) import mln_engine "mln:engine" // feature: video, metal
import mln_runtime "mln:ffi/runtime"
@(require) import mln_gfx "mln:gfx" // feature: video, metal
@(require) import mln_style "mln:style" // feature: video, metal
@(require) import "mln:support" // feature: video, metal
@(require) import "mln:support/testkit" // feature: video, metal
@(require) import "mln:sys/darwin" // feature: video, metal

when mln_runtime.FEATURE_VIDEO && mln_runtime.FEATURE_METAL {
	// Writes one plane of a buffer of `size`: its index, bytes and stride.
	Fill :: #type proc(size: mln_gfx.Size, plane: int, data: []u8, stride: int)

	// A retained IOSurface-backed, Metal-compatible pixel buffer of
	// `format` and `size`, whose planes `fill` writes. Release it with
	// `CF.Release`, or give it to a frame.
	pixel_buffer :: proc(size: mln_gfx.Size, format: darwin.OSType, fill: Fill) -> darwin.CVPixelBufferRef {
		surface := CF.DictionaryCreate(
			nil,
			nil,
			nil,
			0,
			&CF.kTypeDictionaryKeyCallBacks,
			&CF.kTypeDictionaryValueCallBacks,
		)
		defer CF.Release(CF.TypeRef(surface))
		// The attributes map strings to CF objects, as CoreVideo reads them.
		keys := [2]rawptr{darwin.kCVPixelBufferIOSurfacePropertiesKey, darwin.kCVPixelBufferMetalCompatibilityKey}
		values := [2]rawptr{surface, CF.kBooleanTrue}
		attributes := CF.DictionaryCreate(
			nil,
			&keys[0],
			&values[0],
			len(keys),
			&CF.kTypeDictionaryKeyCallBacks,
			&CF.kTypeDictionaryValueCallBacks,
		)
		defer CF.Release(CF.TypeRef(attributes))
		buffer: darwin.CVPixelBufferRef
		status := darwin.CVPixelBufferCreate(nil, uint(size.width), uint(size.height), format, attributes, &buffer)
		fmt.assertf(status == darwin.kCVReturnSuccess, "CVPixelBufferCreate: %d", status)
		fmt.assertf(buffer != nil, "a pixel buffer")
		locked := darwin.CVPixelBufferLockBaseAddress(buffer, {})
		fmt.assertf(locked == darwin.kCVReturnSuccess, "CVPixelBufferLockBaseAddress: %d", locked)
		if format == darwin.kCVPixelFormatType_32BGRA {
			stride := int(darwin.CVPixelBufferGetBytesPerRow(buffer))
			rows := int(size.height)
			base := ([^]u8)(darwin.CVPixelBufferGetBaseAddress(buffer))
			fmt.assertf(base != nil, "buffer has no base address")
			// The locked buffer has `rows` rows of `stride` bytes.
			fill(size, 0, base[:stride * rows], stride)
		} else {
			for plane in 0 ..< 2 {
				stride := int(darwin.CVPixelBufferGetBytesPerRowOfPlane(buffer, uint(plane)))
				rows := int(size.height if plane == 0 else (size.height + 1) / 2)
				base := ([^]u8)(darwin.CVPixelBufferGetBaseAddressOfPlane(buffer, uint(plane)))
				fmt.assertf(base != nil, "plane %d has no address", plane)
				// The locked plane has `rows` rows of `stride` bytes.
				fill(size, plane, base[:stride * rows], stride)
			}
		}
		unlocked := darwin.CVPixelBufferUnlockBaseAddress(buffer, {})
		fmt.assertf(unlocked == darwin.kCVReturnSuccess, "CVPixelBufferUnlockBaseAddress: %d", unlocked)
		return buffer
	}

	// Full-range NV12 quarters, whose attachment names BT.601.
	nv12_buffer :: proc(size: mln_gfx.Size) -> darwin.CVPixelBufferRef {
		buffer := pixel_buffer(
			size,
			darwin.kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
			proc(size: mln_gfx.Size, plane: int, data: []u8, stride: int) {
				for y in 0 ..< len(data) / stride {
					row := data[y * stride:][:stride]
					if plane == 0 {
						for x in 0 ..< size.width {
							row[x] = yuv(quarter(size, x, u32(y)))[0]
						}
					} else {
						for x in 0 ..< (size.width + 1) / 2 {
							color := yuv(quarter(size, x * 2, u32(y) * 2))
							row[x * 2] = color[1]
							row[x * 2 + 1] = color[2]
						}
					}
				}
			},
		)
		// CoreVideo's constant strings, on a valid buffer.
		darwin.CVBufferSetAttachment(
			buffer,
			darwin.kCVImageBufferYCbCrMatrixKey,
			CF.TypeRef(darwin.kCVImageBufferYCbCrMatrix_ITU_R_601_4),
			.ShouldPropagate,
		)
		return buffer
	}

	// Premultiplied BGRA quarters, with the bottom-right quarter at half alpha
	// to verify that packed-color import preserves sampled alpha.
	bgra_buffer :: proc(size: mln_gfx.Size) -> darwin.CVPixelBufferRef {
		return pixel_buffer(
			size,
			darwin.kCVPixelFormatType_32BGRA,
			proc(size: mln_gfx.Size, _: int, data: []u8, stride: int) {
				premul :: proc(channel: u8) -> u8 {
					return u8((u32(channel) * 128 + 127) / 255)
				}
				for y in 0 ..< len(data) / stride {
					row := data[y * stride:][:stride]
					for x in 0 ..< size.width {
						color := quarter(size, x, u32(y))
						pixel_ := [4]u8{color[2], color[1], color[0], 255}
						if x >= size.width / 2 && u32(y) >= size.height / 2 {
							pixel_ = {premul(color[2]), premul(color[1]), premul(color[0]), 128}
						}
						copy(row[x * 4:][:4], pixel_[:])
					}
				}
			},
		)
	}

	// Takes ownership of `buffer`, a reference that the frame releases.
	pixel_buffer_frame :: proc(size: mln_gfx.Size, buffer: darwin.CVPixelBufferRef) -> mln_engine.Video_Frame {
		frame := mln_gfx.Gpu_Frame(
		mln_gfx.Gpu_Frame_Cv_Pixel_Buffer {
			buffer = mln_gfx.Native_Buffer(buffer),
			// The import reads the range from the pixel format and the
			// matrix from the buffer's attachment.
			color  = mln_gfx.YUV_COLOR_DEFAULT,
		},
		)
		image := mln_gfx.gpu_image_create(frame, mln_gfx.gpu_frame_destroy, support.process_allocator())
		return {size = size, pixels = image}
	}

	@(test)
	video_sources__pixel_buffers__a_pixel_buffer_of_each_format_draws_in_place :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		if !backend_selected(.Metal) {
			return
		}
		if !testkit.require_metal(t, has_metal_device()) do return
		size := mln_gfx.Size{16, 16}
		nv12 := video_map(&players_of(pixel_buffer_frame(size, nv12_buffer(size))).video_players)
		defer still_map_destroy(&nv12)
		assert_quarters(t, still_map_render(&nv12), "NV12 CVPixelBuffer")

		// Render the translucent BGRA buffer over an opaque white background to
		// pin that packed-color import preserves sampled alpha.
		bgra := still_map_make(&players_of(pixel_buffer_frame(size, bgra_buffer(size))).video_players)
		defer still_map_destroy(&bgra)
		still_map_load_json(
			&bgra,
			`{
              "version": 8,
              "center": [0, 0],
              "zoom": 0,
              "sources": {
                "video": {
                  "type": "video",
                  "urls": ["fixture://video.mp4"],
                  "coordinates": [[-180, 85], [180, 85], [180, -85], [-180, -85]]
                }
              },
              "layers": [
                {"id": "bg", "type": "background", "paint": {"background-color": "white"}},
                {"id": "video", "type": "raster", "source": "video", "paint": {"raster-fade-duration": 0}}
              ]
            }`,
		)
		image := still_map_render(&bgra)
		defer mln_style.bitmap_image_destroy(&image)
		colors := quarter_colors(&image)
		expected := [4][4]u8 {
			{255, 0, 0, 255},
			{0, 255, 0, 255},
			{0, 0, 255, 255},
			// Bottom-right [64, 128, 192] at alpha 128 premultiplied
			// ([32, 64, 96, 128]) blended over white ([255, 255, 255, 255]).
			{159, 191, 223, 255},
		}
		matches := true
		for actual, i in colors {
			for channel, k in actual {
				matches &&= abs(int(channel) - int(expected[i][k])) <= 3
			}
		}
		testing.expectf(t, matches, "BGRA CVPixelBuffer: %v, expected %v", colors, expected)
	}
}
