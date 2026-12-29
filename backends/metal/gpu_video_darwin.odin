package mln_backends_metal

// Video frames in IOSurface-backed `CVPixelBuffer`s, as textures over their
// planes.

import "core:c"
import "core:fmt"
import "core:strings"
import CF "core:sys/darwin/CoreFoundation"
import NS "core:sys/darwin/Foundation"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:sys/darwin"
import MTL "vendor:darwin/Metal"

// Textures over the planes of `buffer`, a retained `CVPixelBufferRef`,
// which hold `keep_alive` until destroyed and done with: premultiplied
// BGRA as one plane, biplanar 4:2:0 YUV as luma and chroma. The range of
// YUV comes from the pixel format, and its matrix from the buffer's
// attachment where it names one, `color`'s otherwise. Fails with
// `mln_gfx.Gpu_Error_Unsupported` for a buffer without an IOSurface or of
// another pixel format.
//
// Returns memory from `allocator`; free with
// `mln_gfx.imported_planes_destroy`.
@(private)
metal_gpu_import_pixel_buffer :: proc(
	self: ^Metal_Gpu,
	buffer: ^mln_gfx.Native_Buffer,
	color: mln_gfx.Yuv_Color,
	keep_alive: ^mln_gfx.Gpu_Image,
	allocator := context.allocator,
) -> (
	planes: mln_gfx.Imported_Planes,
	err: mln_gfx.Gpu_Error,
) {
	support.autorelease_scope()
	// `Native_Buffer` holds a non-null, retained, immutable
	// `CVPixelBufferRef` that outlives this call.
	pixel_buffer := darwin.CVPixelBufferRef(rawptr(buffer^))
	surface := darwin.CVPixelBufferGetIOSurface(pixel_buffer)
	if surface == nil {
		return {}, mln_gfx.Gpu_Error_Unsupported("importing a CVPixelBuffer without an IOSurface")
	}
	format := darwin.CVPixelBufferGetPixelFormatType(pixel_buffer)
	layout: mln_gfx.Plane_Layout
	color := color
	plane_storage: [2]mln_gfx.Texture_Format
	plane_formats: []mln_gfx.Texture_Format // over `plane_storage`
	switch format {
	case darwin.kCVPixelFormatType_32BGRA:
		layout = .Rgba
		plane_storage[0] = .Bgra8_Unorm
		plane_formats = plane_storage[:1]
	case darwin.kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, darwin.kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
		range: mln_gfx.Yuv_Range =
			.Full if format == darwin.kCVPixelFormatType_420YpCbCr8BiPlanarFullRange else .Limited
		color = mln_gfx.Yuv_Color {
			matrix_ = yuv_matrix(pixel_buffer) or_else color.matrix_,
			range   = range,
		}
		layout = .Nv12
		plane_storage = {.R8_Unorm, .Rg8_Unorm}
		plane_formats = plane_storage[:]
	case:
		code := [4]u8{u8(format >> 24), u8(format >> 16), u8(format >> 8), u8(format)}
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "importing CVPixelBuffers of pixel format ")
		support.write_rust_debug_str(&b, support.string_from_utf8_lossy(code[:]))
		return {}, mln_gfx.Gpu_Error_Unsupported(strings.to_string(b))
	}
	ids := make([dynamic]mln_gfx.Texture_Id, 0, len(plane_formats), allocator)
	for texture_format_, plane in plane_formats {
		size: mln_gfx.Size
		if len(plane_formats) == 1 {
			size = {u32(darwin.CVPixelBufferGetWidth(pixel_buffer)), u32(darwin.CVPixelBufferGetHeight(pixel_buffer))}
		} else {
			size = {
				u32(darwin.CVPixelBufferGetWidthOfPlane(pixel_buffer, c.size_t(plane))),
				u32(darwin.CVPixelBufferGetHeightOfPlane(pixel_buffer, c.size_t(plane))),
			}
		}
		texture: ^MTL.Texture
		if !mln_gfx.size_is_empty(size) {
			descriptor := texture_descriptor(pixel_format(texture_format_), size)
			defer descriptor->release()
			descriptor->setUsage({.ShaderRead})
			texture = self.device.device->newTextureWithDescriptor(descriptor, surface, NS.UInteger(plane))
		}
		if texture == nil {
			for id in ids {
				if removed, ok := mln_gfx.slot_map_remove(&self.textures, id); ok {
					texture_destroy(&removed)
				}
			}
			delete(ids)
			return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("Metal made no texture over plane %d of a CVPixelBuffer", plane))
		}
		label := NS.to_ns_string("video frame plane")
		defer label->release()
		texture->setLabel(label)
		imported := Texture {
			texture    = texture,
			format     = texture_format_,
			copy_src   = false,
			keep_alive = support.arc_clone(keep_alive),
		}
		imported.waits = make(type_of(imported.waits), self.allocator)
		append(&ids, mln_gfx.slot_map_insert(&self.textures, imported))
	}
	return mln_gfx.Imported_Planes{layout = layout, planes = ids, color = color}, nil
}

// The matrix that `buffer`'s attachment names, if it names one.
@(private = "file")
yuv_matrix :: proc(buffer: darwin.CVPixelBufferRef) -> (matrix_: mln_gfx.Yuv_Matrix, ok: bool) {
	// `buffer` is immutable under `Native_Buffer`'s contract, the key is
	// CoreVideo's constant string, and a nil mode pointer asks for no mode.
	value := darwin.CVBufferGetAttachment(buffer, darwin.kCVImageBufferYCbCrMatrixKey, nil)
	if value == nil || CF.GetTypeID(value) != CF.StringGetTypeID() {
		return {}, false
	}
	switch {
	case CF.Equal(value, CF.TypeRef(darwin.kCVImageBufferYCbCrMatrix_ITU_R_601_4)):
		return .Bt601, true
	case CF.Equal(value, CF.TypeRef(darwin.kCVImageBufferYCbCrMatrix_ITU_R_709_2)):
		return .Bt709, true
	case CF.Equal(value, CF.TypeRef(darwin.kCVImageBufferYCbCrMatrix_ITU_R_2020)):
		return .Bt2020, true
	}
	return {}, false
}
