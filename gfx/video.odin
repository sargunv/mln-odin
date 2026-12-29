package mln_gfx

import "core:fmt"
import "mln:support"
import "mln:sys/platform"

// Video frames: color spaces, plane layouts, and imported GPU planes for
// `gpu_import_sampled_planes`.

// The matrix that turns a YUV frame's samples into RGB.
Yuv_Matrix :: enum {
	// ITU-R BT.601, of standard-definition video.
	Bt601,
	// ITU-R BT.709, of high-definition video.
	Bt709,
	// ITU-R BT.2020, of ultra-high-definition video.
	Bt2020,
}

// The range of a YUV frame's 8-bit samples.
Yuv_Range :: enum {
	// Luma from 16 to 235, chroma from 16 to 240: most video.
	Limited,
	// Every sample from 0 to 255, as JPEG has them.
	Full,
}

// How a YUV frame's samples are RGB colors.
Yuv_Color :: struct {
	matrix_: Yuv_Matrix `debug:"matrix"`,
	range:   Yuv_Range,
}

// BT.709, limited range.
YUV_COLOR_DEFAULT :: Yuv_Color {
	matrix_ = .Bt709,
	range   = .Limited,
}

// The standard color space for a frame of `height` pixels when the
// container omits color metadata (SD BT.601, HD BT.709, UHD BT.2020;
// limited range).
@(require_results)
yuv_color_default_for_height :: proc(height: u32) -> Yuv_Color {
	if height >= 2160 {
		return {matrix_ = .Bt2020, range = .Limited}
	}
	return {matrix_ = .Bt709 if height > 576 else .Bt601, range = .Limited}
}

// The rows of the matrix that turns `(y, u, v, 1)`, each sample from 0
// to 1, into straight RGB: each row is the weights of the three samples
// and the offset.
@(require_results)
yuv_color_to_rgb_rows :: proc(color: Yuv_Color) -> [3][4]f32 {
	kr, kb: f64
	switch color.matrix_ {
	case .Bt601:
		kr, kb = 0.299, 0.114
	case .Bt709:
		kr, kb = 0.2126, 0.0722
	case .Bt2020:
		kr, kb = 0.2627, 0.0593
	}
	kg := 1.0 - kr - kb
	// The samples' scales and offsets, from the range into 0..1 for luma
	// and -0.5..0.5 for chroma.
	y_scale, y_offset, c_scale: f64
	switch color.range {
	case .Limited:
		y_scale, y_offset, c_scale = 255.0 / 219.0, -16.0 / 255.0, 255.0 / 224.0
	case .Full:
		y_scale, y_offset, c_scale = 1.0, 0.0, 1.0
	}
	c_offset := -128.0 / 255.0
	// R = Y' + 2(1 - kr) Cr; B = Y' + 2(1 - kb) Cb; G from the two.
	r_v := 2.0 * (1.0 - kr)
	b_u := 2.0 * (1.0 - kb)
	g_u := -b_u * kb / kg
	g_v := -r_v * kr / kg
	row :: proc(u_weight, v_weight, y_scale, y_offset, c_scale, c_offset: f64) -> [4]f32 {
		y, u, v := y_scale, u_weight * c_scale, v_weight * c_scale
		offset := y * y_offset + (u + v) * c_offset
		return {f32(y), f32(u), f32(v), f32(offset)}
	}
	return {
		row(0.0, r_v, y_scale, y_offset, c_scale, c_offset),
		row(g_u, g_v, y_scale, y_offset, c_scale, c_offset),
		row(b_u, 0.0, y_scale, y_offset, c_scale, c_offset),
	}
}

// One plane of a frame in memory: rows from the top, `stride` bytes apart.
Cpu_Plane :: struct {
	data:   [dynamic]u8, // Owned.
	// The bytes from the start of one row to the start of the next, at
	// least the plane's width in bytes.
	stride: int,
}

// Frees its data.
cpu_plane_destroy :: proc(plane: ^Cpu_Plane) {
	delete(plane.data)
	plane^ = {}
}

// How a frame's planes hold its pixels.
// derive(Debug)
Plane_Layout :: enum {
	// One plane of premultiplied RGBA (or premultiplied BGRA, which the
	// texture's format swizzles).
	Rgba,
	// A luma plane and a plane of interleaved Cb and Cr at half size.
	Nv12,
	// Luma, Cb and Cr planes, the chroma at half size.
	I420,
}

// The number of plane textures this layout requires.
@(require_results)
plane_layout_plane_count :: proc(layout: Plane_Layout) -> int {
	switch layout {
	case .Rgba:
		return 1
	case .Nv12:
		return 2
	case .I420:
		return 3
	}
	return 0
}

// A frame's planes as textures of a backend, from
// `gpu_import_sampled_planes`.
Imported_Planes :: struct {
	layout:   Plane_Layout,
	// One sampled texture per plane of `layout`, which the caller
	// destroys. Owned.
	planes:   [dynamic]Texture_Id,
	color:    Yuv_Color,
	// Whether the plane textures are GL `TEXTURE_EXTERNAL_OES` textures,
	// which only `samplerExternalOES` samples.
	external: bool,
}

// Frees the plane list, not the textures.
imported_planes_destroy :: proc(planes: ^Imported_Planes) {
	delete(planes.planes)
	planes^ = {}
}

// A frame in GPU memory, by the platform's handle on it, wrapped in a
// `Gpu_Image` for `gpu_import_sampled_planes`.
//
// Producers that need to hold a decoder buffer or ring lease until the GPU
// finishes reading attach it with `gpu_image_with_owner`. Backends find the
// frame in a `Gpu_Image` with `as_gpu_frame`.
Gpu_Frame :: union #no_nil {
	// A `CVPixelBufferRef` backed by an IOSurface, which the frame
	// retains: premultiplied BGRA, or biplanar 4:2:0 YUV.
	Gpu_Frame_Cv_Pixel_Buffer,
	// A D3D11 or D3D12 texture's shared NT handle: BGRA or RGBA
	// (`Plane_Layout.Rgba`), or NV12. The producer's writes to the texture
	// have finished when it hands the frame over, and it doesn't write the
	// texture again: the importer waits for no keyed mutex or fence. D3D12
	// producers must hand off the texture in `RESOURCE_STATE_COMMON`.
	Gpu_Frame_Dxgi_Shared_Handle,
	// A Linux dmabuf of `fourcc` (a `DRM_FORMAT_*`) with `modifier`
	// (`DRM_FORMAT_MOD_INVALID` for a layout only the driver knows), of
	// `size` pixels, its planes in order. The descriptors stay open, and
	// the producer doesn't write the memory again, while the frame lives.
	Gpu_Frame_Dma_Buf,
}

Gpu_Frame_Cv_Pixel_Buffer :: struct {
	buffer: Native_Buffer, // Owned.
	color:  Yuv_Color,
}

Gpu_Frame_Dxgi_Shared_Handle :: struct {
	handle: Shared_Handle, // Owned: the frame closes it, of Windows alone.
	layout: Plane_Layout,
	color:  Yuv_Color,
}

Gpu_Frame_Dma_Buf :: struct {
	fourcc:   u32,
	modifier: u64,
	size:     Size,
	planes:   [dynamic]Video_Dma_Buf_Plane, // Owned.
	color:    Yuv_Color,
}

// Releases a pixel buffer, closes a shared handle, or closes a dmabuf's
// descriptors and frees its plane list.
gpu_frame_destroy :: proc(frame: ^Gpu_Frame) {
	switch &f in frame^ {
	case Gpu_Frame_Cv_Pixel_Buffer:
		native_buffer_destroy(&f.buffer)
	case Gpu_Frame_Dxgi_Shared_Handle:
		close_shared_handle(f.handle)
	case Gpu_Frame_Dma_Buf:
		support.destroy_list(&f.planes, video_dma_buf_plane_destroy)
	}
	frame^ = {}
}

// The frame that `image` wraps, Borrowed: valid while `image` lives; false
// when it wraps another source.
@(require_results)
as_gpu_frame :: proc(image: ^Gpu_Image) -> (frame: ^Gpu_Frame, ok: bool) {
	frame = gpu_image_downcast(image, Gpu_Frame)
	return frame, frame != nil
}

// One plane of an imported `Gpu_Frame_Dma_Buf`.
//
// Unlike `Export_Dma_Buf_Plane`, which shares an exported ring slot's
// descriptor across clones through `Shared_Fd`, an imported video frame
// owns its plane descriptors for the lifetime of the enclosing `Gpu_Image`.
Video_Dma_Buf_Plane :: struct {
	fd:     platform.FD, // Owned.
	offset: u32,
	stride: u32,
}

// Closes its descriptor. It leaves `fd` -1, not the zero value, because 0 is
// a valid descriptor that a second call would close.
video_dma_buf_plane_destroy :: proc(self: ^Video_Dma_Buf_Plane) {
	if self.fd < 0 {
		return
	}
	platform.fd_close(self.fd)
	self^ = {
		fd = -1,
	}
}

// One independently sampleable plane of a DRM video format.
Dma_Buf_Plane_Format :: struct {
	fourcc:       u32,
	format:       Texture_Format,
	opaque_alpha: bool,
}

// NV12's interleaved chroma plane has half the frame's resolution.
@(require_results)
dma_buf_plane_format_size :: proc(format: Dma_Buf_Plane_Format, frame: Size) -> Size {
	if format.format == .Rg8_Unorm {
		// Rounded up without a sum that could overflow.
		return {frame.width / 2 + frame.width % 2, frame.height / 2 + frame.height % 2}
	}
	return frame
}

// The independently sampleable planes of a supported DRM video format;
// false for another. The formats are Borrowed: static.
@(require_results)
dma_buf_plane_formats :: proc(fourcc: u32) -> (layout: Plane_Layout, formats: []Dma_Buf_Plane_Format, ok: bool) {
	// DRM formats name channels from the most significant byte: AR24 stores
	// blue first.
	switch fourcc {
	case FOURCC_NV12:
		return .Nv12, nv12_planes[:], true
	case FOURCC_AR24:
		return .Rgba, ar24_planes[:], true
	case FOURCC_XR24:
		return .Rgba, xr24_planes[:], true
	case FOURCC_AB24:
		return .Rgba, ab24_planes[:], true
	case FOURCC_XB24:
		return .Rgba, xb24_planes[:], true
	}
	return
}

// `dma_buf_plane_formats`'s fourccs: each code's bytes, little-endian.
@(private = "file")
FOURCC_NV12 :: u32('N') | u32('V') << 8 | u32('1') << 16 | u32('2') << 24
@(private = "file")
FOURCC_R8 :: u32('R') | u32('8') << 8 | u32(' ') << 16 | u32(' ') << 24
@(private = "file")
FOURCC_GR88 :: u32('G') | u32('R') << 8 | u32('8') << 16 | u32('8') << 24
@(private = "file")
FOURCC_AR24 :: u32('A') | u32('R') << 8 | u32('2') << 16 | u32('4') << 24
@(private = "file")
FOURCC_XR24 :: u32('X') | u32('R') << 8 | u32('2') << 16 | u32('4') << 24
@(private = "file")
FOURCC_AB24 :: u32('A') | u32('B') << 8 | u32('2') << 16 | u32('4') << 24
@(private = "file")
FOURCC_XB24 :: u32('X') | u32('B') << 8 | u32('2') << 16 | u32('4') << 24

// The planes of each format. Alpha is opaque where a code starts with `X`.
@(private = "file", rodata)
nv12_planes := [2]Dma_Buf_Plane_Format {
	{fourcc = FOURCC_R8, format = .R8_Unorm, opaque_alpha = false},
	{fourcc = FOURCC_GR88, format = .Rg8_Unorm, opaque_alpha = false},
}
@(private = "file", rodata)
ar24_planes := [1]Dma_Buf_Plane_Format{{fourcc = FOURCC_AR24, format = .Bgra8_Unorm, opaque_alpha = false}}
@(private = "file", rodata)
xr24_planes := [1]Dma_Buf_Plane_Format{{fourcc = FOURCC_XR24, format = .Bgra8_Unorm, opaque_alpha = true}}
@(private = "file", rodata)
ab24_planes := [1]Dma_Buf_Plane_Format{{fourcc = FOURCC_AB24, format = .Rgba8_Unorm, opaque_alpha = false}}
@(private = "file", rodata)
xb24_planes := [1]Dma_Buf_Plane_Format{{fourcc = FOURCC_XB24, format = .Rgba8_Unorm, opaque_alpha = true}}

// Validates a dmabuf video frame for per-plane import.
//
// Fails with `Gpu_Error_Invalid` for an empty frame or a wrong number of
// planes, and with `Gpu_Error_Unsupported` for an unknown format or a
// modifier with auxiliary planes, which need a different import path.
validate_dma_buf :: proc(
	fourcc: u32,
	modifier: u64,
	size: Size,
	plane_count: int,
) -> (
	layout: Plane_Layout,
	formats: []Dma_Buf_Plane_Format,
	err: Gpu_Error,
) {
	if size_is_empty(size) {
		return {}, nil, Gpu_Error_Invalid("an empty dmabuf video frame")
	}
	ok: bool
	layout, formats, ok = dma_buf_plane_formats(fourcc)
	if !ok {
		return {}, nil, Gpu_Error_Unsupported(fmt.tprintf("dmabufs of the fourcc %#x", fourcc))
	}
	if plane_count > len(formats) && modifier != DRM_FORMAT_MOD_LINEAR {
		return {}, nil, Gpu_Error_Unsupported(fmt.tprintf("auxiliary dmabuf planes for modifier %#x", modifier))
	}
	if plane_count != len(formats) {
		text := fmt.tprintf("a dmabuf of %d planes for %#x (expected %d)", plane_count, fourcc, len(formats))
		return {}, nil, Gpu_Error_Invalid(text)
	}
	return layout, formats, nil
}

// The kind of frame, for messages.
@(require_results)
gpu_frame_kind :: proc(frame: ^Gpu_Frame) -> string {
	switch _ in frame^ {
	case Gpu_Frame_Cv_Pixel_Buffer:
		return "CVPixelBuffer"
	case Gpu_Frame_Dxgi_Shared_Handle:
		return "DXGI shared handle"
	case Gpu_Frame_Dma_Buf:
		return "dmabuf"
	}
	return ""
}

// One retained decoder buffer, released after the last GPU read: on Apple
// platforms a `CVPixelBufferRef`. Crosses threads.
//
// The pointer is Strong (+1). It must allow reads and release on any thread
// and stay immutable until the last consumer releases the frame.
Native_Buffer :: distinct rawptr

// Gives back the one retain that the buffer holds.
native_buffer_destroy :: proc(buffer: ^Native_Buffer) {
	if buffer^ == nil {
		return
	}
	when ODIN_OS == .Darwin {
		apple_CFRelease(rawptr(buffer^))
	}
	buffer^ = nil
}

when ODIN_OS == .Darwin {
	foreign import core_foundation "system:CoreFoundation.framework"

	@(private = "file", default_calling_convention = "c")
	foreign core_foundation {
		CFRelease :: proc(cf: rawptr) ---
	}

	// CoreFoundation's `CFRelease`, for the rest of the package. It forwards,
	// since a constant alias takes no `@(private)`.
	@(private)
	apple_CFRelease :: proc "contextless" (cf: rawptr) {
		CFRelease(cf)
	}
}
