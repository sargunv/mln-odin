package mln_ffi_c

@(require) import "base:intrinsics" // feature: metal
import "core:slice"
@(require) import mln_d3d12 "mln:backends/d3d12" // feature: d3d12
@(require) import mln_gl "mln:backends/gl" // feature: gl
@(require) import mln_mtl "mln:backends/metal" // feature: metal
@(require) import mln_vulkan "mln:backends/vulkan" // feature: vulkan
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
@(require) import vk "vendor:vulkan" // feature: vulkan

// `texture.h`: reading back the pixels that a map rendered, and
// engine-allocated dynamic GPU textures (`mln_gpu_texture`).

// Readback

// The pixels of a readback, which its result lends.
@(private = "file")
Readback :: distinct mln_style.Premultiplied_Image // Owned.

@(private = "file")
readback_destroy :: proc(self: ^Readback) {
	mln_style.bitmap_image_destroy((^mln_style.Premultiplied_Image)(self))
}

// `value` is one `mln_texture_readback_result`. `data` is a `^Readback`.
@(private = "file")
readback_lend :: proc(data: rawptr) -> Strided {
	image := (^Readback)(data)
	channels := mln_style.alpha_mode_channels(mln_style.Premultiplied)
	return strided_temp(
		mln_texture_readback_result {
			data = {data = raw_data(image.data), size = uint(len(image.data))},
			info = {
				width = image.size.width,
				height = image.size.height,
				stride = image.size.width * u32(channels),
				byte_length = uint(len(image.data)),
			},
		},
	)
}

@(private = "file", rodata)
readback_vtable := Completion_Value_VTable {
	lend = readback_lend,
	destroy = proc(data: rawptr) {readback_destroy((^Readback)(data))},
}

@(private)
mln_map_read_texture :: proc(map_: mln_map, completion: ^mln_completion) -> Error {
	object, reply := query_begin(
		mln_style.Premultiplied_Image,
		map_,
		completion,
		proc(result: mln_style.Premultiplied_Image) -> Completion_Value {
			return completion_value_make(Readback(result), &readback_vtable)
		},
	) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_read_texture(&object.map_, reply))
}

// Dynamic GPU textures

when BACKEND_METAL {
	// An `IOSurfaceRef`. Crosses threads: it is thread-safe to retain, share
	// and release.
	//
	// The type is spelled as the field of `mln_mtl.Io_Surface_Image` that holds
	// one, since only `_darwin.odin` files import `mln:sys/darwin`.
	@(private)
	Io_Surface :: intrinsics.type_field_type(mln_mtl.Io_Surface_Image, "surface")
}

// An engine-allocated writable RGBA8 2D GPU texture (`mln_gpu_texture`).
//
// Always behind a reference, which `support.arc_create` makes with
// `gpu_texture_object_destroy`. Crosses threads.
@(private)
Gpu_Texture_Object :: struct {
	using arc:      support.Arc,
	image:          Gpu_Texture_Image, // Owned.
	// Only Vulkan dmabuf exports populate planes.
	dma_buf_planes: [dynamic]mln_dma_buf_plane, // Owned.
}

@(private)
gpu_texture_object_destroy :: proc(self: ^Gpu_Texture_Object) {
	gpu_texture_image_destroy(&self.image)
	delete(self.dma_buf_planes)
}

@(private)
Gpu_Texture_Image :: union #no_nil {
	Gpu_Texture_Image_Metal, // Owned.
	Gpu_Texture_Image_Vulkan, // Owned.
	Gpu_Texture_Image_D3d12, // Owned.
	Gpu_Texture_Image_Gl, // Owned.
}

when BACKEND_METAL {
	@(private)
	Gpu_Texture_Image_Metal :: struct {
		image:   mln_mtl.Metal_Image, // Owned.
		surface: Io_Surface, // Strong (+1). nil: not exported as one.
	}
} else {
	@(private)
	Gpu_Texture_Image_Metal :: struct {} // placeholder: backend_metal
}
when BACKEND_VULKAN {
	@(private)
	Gpu_Texture_Image_Vulkan :: mln_vulkan.Allocated_Image
} else {
	@(private)
	Gpu_Texture_Image_Vulkan :: struct {} // placeholder: backend_vulkan
}
when BACKEND_D3D12 {
	@(private)
	Gpu_Texture_Image_D3d12 :: mln_d3d12.Allocated_Image
} else {
	@(private)
	Gpu_Texture_Image_D3d12 :: struct {} // placeholder: backend_d3d12
}
when BACKEND_GL {
	@(private)
	Gpu_Texture_Image_Gl :: mln_gl.Allocated_Texture
} else {
	@(private)
	Gpu_Texture_Image_Gl :: struct {} // placeholder: backend_gl
}

@(private)
gpu_texture_image_destroy :: proc(self: ^Gpu_Texture_Image) {
	switch &held in self {
	case Gpu_Texture_Image_Metal:
		when BACKEND_METAL {
			mln_mtl.metal_image_destroy(&held.image)
			if held.surface != nil {
				mln_mtl.io_surface_image_destroy(&mln_mtl.Io_Surface_Image{surface = held.surface})
			}
		}
	case Gpu_Texture_Image_Vulkan:
		when BACKEND_VULKAN {
			mln_vulkan.allocated_image_destroy(&held)
		}
	case Gpu_Texture_Image_D3d12:
		when BACKEND_D3D12 {
			mln_d3d12.allocated_image_destroy(&held)
		}
	case Gpu_Texture_Image_Gl:
		when BACKEND_GL {
			mln_gl.allocated_texture_destroy(&held)
		}
	}
	self^ = {}
}

@(private = "file")
gpu_textures := Handle_Table(Gpu_Texture_Object) {
	kind = .Gpu_Texture,
}

// The texture that `texture` names: a new strong reference, which the caller
// releases with `support.arc_release`.
@(private, require_results)
texture_resolve :: proc(texture: mln_gpu_texture) -> (object: ^Gpu_Texture_Object, err: Error) {
	return handle_table_get(&gpu_textures, u64(texture))
}

// Disposes of `texture`, as `mln_handle_dispose()` does.
@(private, require_results)
texture_dispose :: proc(texture: mln_gpu_texture) -> Error {
	object := handle_table_retire(&gpu_textures, u64(texture)) or_return
	support.arc_release(object)
	return nil
}

// Free it with `texture_export_destroy`.
@(private = "file")
Texture_Export :: union #no_nil {
	Texture_Export_None,
	Texture_Export_Io_Surface,
	Texture_Export_Android_Hardware_Buffer,
	Texture_Export_Dma_Buf,
	Texture_Export_Opaque_Fd,
	Texture_Export_Dxgi_Shared_Handle,
}

@(private = "file")
Texture_Export_None :: struct {}
@(private = "file")
Texture_Export_Io_Surface :: struct {}
@(private = "file")
Texture_Export_Android_Hardware_Buffer :: struct {
	usage: u64, // Only Vulkan allocates such exports.
}
@(private = "file")
Texture_Export_Dma_Buf :: struct {
	formats: [dynamic]mln_gfx.Dma_Buf_Format, // Owned. Only Vulkan allocates such exports.
}
@(private = "file")
Texture_Export_Opaque_Fd :: struct {}
@(private = "file")
Texture_Export_Dxgi_Shared_Handle :: struct {}

@(private = "file")
texture_export_destroy :: proc(self: ^Texture_Export) {
	#partial switch &export in self {
	case Texture_Export_Dma_Buf:
		delete(export.formats)
	}
	self^ = {}
}

// Parses `mln_gpu_texture_options`.
//
// `options` is null or points to a readable struct of the size it declares,
// whose array pointers follow the header's contract.
//
// Returns memory from `allocator`; free it with `texture_export_destroy`.
@(private = "file", require_results)
parse_options :: proc(
	options: ^mln_gpu_texture_options,
	allocator := context.allocator,
) -> (
	export: Texture_Export,
	err: Error,
) {
	if options == nil {
		return Texture_Export_None{}, nil
	}
	raw := read_sized(options) or_return
	fields := check_fields(raw.fields, KNOWN_GPU_TEXTURE_OPTION_FIELDS, "mln_gpu_texture_options.fields") or_return
	if .EXPORT not_in fields {
		return Texture_Export_None{}, nil
	}
	export_mode := raw.export_mode
	#partial switch export_mode.kind {
	case .NONE:
		return Texture_Export_None{}, nil
	case .IO_SURFACE:
		return Texture_Export_Io_Surface{}, nil
	case .ANDROID_HARDWARE_BUFFER:
		return Texture_Export_Android_Hardware_Buffer{usage = export_mode.data.android_hardware_buffer.usage}, nil
	case .DMA_BUF:
		dma := export_mode.data.dma_buf
		if dma.format_count != 0 && dma.formats == nil {
			return {}, error_invalid_argument("mln_gpu_texture_dma_buf_export.formats must not be null when format_count is nonzero")
		}
		formats := make([dynamic]mln_gfx.Dma_Buf_Format, 0, int(dma.format_count), allocator)
		for f in slice.from_ptr(dma.formats, int(dma.format_count)) {
			append(&formats, mln_gfx.Dma_Buf_Format{fourcc = f.fourcc, modifier = f.modifier})
		}
		return Texture_Export_Dma_Buf{formats = formats}, nil
	case .OPAQUE_FD:
		return Texture_Export_Opaque_Fd{}, nil
	case .DXGI_SHARED_HANDLE:
		return Texture_Export_Dxgi_Shared_Handle{}, nil
	}
	return {}, error_invalid_argument("mln_gpu_texture_options.export_mode.kind is invalid")
}

// Takes ownership of `export`. Returns memory from `allocator`; free it with
// `gpu_texture_object_destroy`.
@(private = "file", require_results)
allocate_on_device :: proc(
	device: ^mln_engine.Target_Device,
	size: mln_gfx.Size,
	export: Texture_Export,
	allocator := context.allocator,
) -> (
	object: Gpu_Texture_Object,
	err: Error,
) {
	export := export
	defer texture_export_destroy(&export)
	#partial switch &made_on in device {
	case mln_engine.Target_Device_Metal:
		when BACKEND_METAL {
			metal_image: Gpu_Texture_Image_Metal
			allocate_err: mln_gfx.Error
			#partial switch _ in export {
			case Texture_Export_None:
				metal_image.image, allocate_err = mln_mtl.metal_image_allocate(made_on.device, size)
				error_from_error(allocate_err) or_return
			case Texture_Export_Io_Surface:
				metal_image.image, metal_image.surface, allocate_err = mln_mtl.metal_image_allocate_iosurface(
					made_on.device,
					size,
				)
				error_from_error(allocate_err) or_return
			case:
				return {}, error_make(.Unsupported, "Metal dynamic textures only support MLN_GPU_TEXTURE_EXPORT_KIND_IO_SURFACE")
			}
			object.image = metal_image
			object.dma_buf_planes = make([dynamic]mln_dma_buf_plane, allocator)
			return object, nil
		}
	case mln_engine.Target_Device_Vulkan:
		when BACKEND_VULKAN {
			how: Maybe(mln_vulkan.Vulkan_Export)
			#partial switch &kind in export {
			case Texture_Export_None:
			case Texture_Export_Opaque_Fd:
				how = mln_vulkan.Vulkan_Export(mln_vulkan.Vulkan_Export_Opaque_Fd{})
			case Texture_Export_Dma_Buf:
				how = mln_vulkan.Vulkan_Export(mln_vulkan.Vulkan_Export_Dma_Buf(kind.formats[:]))
			case Texture_Export_Android_Hardware_Buffer:
				how = mln_vulkan.Vulkan_Export(mln_vulkan.Vulkan_Export_Android_Hardware_Buffer{usage = kind.usage})
			case:
				return {}, error_make(.Unsupported, "Vulkan dynamic textures do not support this export kind")
			}
			allocated, allocate_err := mln_vulkan.allocated_image_make(&made_on, size, how, allocator)
			error_from_error(allocate_err) or_return
			object.dma_buf_planes = make([dynamic]mln_dma_buf_plane, allocator)
			if exported := mln_vulkan.allocated_image_export(&allocated); exported != nil {
				if dma_buf, ok := &exported.(mln_gfx.Exported_Image_Dma_Buf); ok {
					for plane in dma_buf.planes {
						append(
							&object.dma_buf_planes,
							mln_dma_buf_plane{fd = i32(plane.fd.raw), offset = plane.offset, stride = plane.stride},
						)
					}
				}
			}
			object.image = allocated
			return object, nil
		}
	case mln_engine.Target_Device_D3d12:
		when BACKEND_D3D12 {
			how: Maybe(mln_gfx.Export_Kind)
			#partial switch _ in export {
			case Texture_Export_None:
			case Texture_Export_Dxgi_Shared_Handle:
				how = .Dxgi_Shared_Handle
			case:
				return {}, error_make(.Unsupported, "D3D12 dynamic textures only support MLN_GPU_TEXTURE_EXPORT_KIND_DXGI_SHARED_HANDLE")
			}
			allocated, allocate_err := mln_d3d12.allocated_image_make(&made_on, size, how, allocator)
			error_from_error(allocate_err) or_return
			object.image = allocated
			object.dma_buf_planes = make([dynamic]mln_dma_buf_plane, allocator)
			return object, nil
		}
	case mln_engine.Target_Device_Gl:
		when BACKEND_GL {
			if _, no_export := export.(Texture_Export_None); !no_export {
				return {}, error_make(.Unsupported, "OpenGL dynamic textures do not support export")
			}
			allocated, allocate_err := mln_gl.device_allocate_texture(&made_on, size, allocator)
			error_from_error(allocate_err) or_return
			object.image = allocated
			object.dma_buf_planes = make([dynamic]mln_dma_buf_plane, allocator)
			return object, nil
		}
	}
	return {}, error_make(.Unsupported, "this GPU device does not support dynamic texture allocation")
}

@(private)
mln_gpu_texture_create :: proc(
	device: mln_gpu_device,
	width, height: u32,
	options: ^mln_gpu_texture_options,
	out_texture: ^mln_gpu_texture,
) -> Error {
	export := parse_options(options) or_return
	// Destroyed on the paths that don't hand it on.
	defer texture_export_destroy(&export)
	out_handle(out_texture, "out_texture") or_return
	device_ := get(device) or_return
	defer mln_engine.target_device_destroy(&device_)
	if width == 0 || height == 0 {
		return error_invalid_argument("texture dimensions must be positive")
	}
	moved := export
	export = {}
	object := allocate_on_device(&device_, {width, height}, moved) or_return
	handle := handle_table_insert(&gpu_textures, support.arc_create(object, gpu_texture_object_destroy)) or_return
	out_texture^ = mln_gpu_texture(handle)
	return nil
}

// The native objects of `object` as `kind` names them, borrowed from it.
@(private = "file", require_results)
texture_info_data :: proc(
	object: ^Gpu_Texture_Object,
	kind: mln_gpu_texture_kind,
) -> (
	data: mln_gpu_texture_data,
	err: Error,
) {
	switch &held in object.image {
	case Gpu_Texture_Image_Metal:
		when BACKEND_METAL {
			#partial switch kind {
			case .METAL:
				data.metal = {
					texture = rawptr(held.image.texture),
				}
				return data, nil
			case .IO_SURFACE:
				if held.surface != nil {
					data.io_surface = {
						surface = rawptr(held.surface),
					}
					return data, nil
				}
			}
		}
	case Gpu_Texture_Image_Vulkan:
		when BACKEND_VULKAN {
			if kind == .VULKAN {
				data.vulkan = {
					image          = mln_vulkan_non_dispatchable_handle(mln_vulkan.allocated_image_image(&held)),
					image_view     = mln_vulkan_non_dispatchable_handle(mln_vulkan.allocated_image_view(&held)),
					format         = u32(vk.Format.R8G8B8A8_UNORM),
					initial_layout = u32(mln_vulkan.ALLOCATED_IMAGE_INITIAL_LAYOUT),
				}
				return data, nil
			}
			if exported := mln_vulkan.allocated_image_export(&held); exported != nil {
				#partial switch &export in exported {
				case mln_gfx.Exported_Image_Dma_Buf:
					if kind == .DMA_BUF {
						data.dma_buf = {
							fourcc      = export.fourcc,
							modifier    = export.modifier,
							planes      = raw_data(object.dma_buf_planes),
							plane_count = len(object.dma_buf_planes),
						}
						return data, nil
					}
				case mln_gfx.Exported_Image_Android_Hardware_Buffer:
					if kind == .ANDROID_HARDWARE_BUFFER {
						data.android_hardware_buffer = {
							buffer = rawptr(uintptr(export.buffer)),
						}
						return data, nil
					}
				case mln_gfx.Exported_Image_Opaque_Fd:
					if kind == .OPAQUE_FD {
						data.opaque_fd = {
							fd              = i32(export.fd.raw),
							allocation_size = export.allocation_size,
							dedicated       = export.dedicated,
							format          = export.format,
						}
						return data, nil
					}
				}
			}
		}
	case Gpu_Texture_Image_D3d12:
		when BACKEND_D3D12 {
			if d3d12, ok := d3d12_texture_info_data(&held, kind); ok {
				return d3d12, nil
			}
		}
	case Gpu_Texture_Image_Gl:
		when BACKEND_GL {
			if kind == .OPEN_GL {
				data.open_gl = {
					texture = held.texture,
				}
				return data, nil
			}
		}
	}
	return {}, error_make(.Unsupported, "the texture has no backing of this kind")
}

@(private)
mln_gpu_texture_get_info :: proc(
	texture: mln_gpu_texture,
	kind: mln_gpu_texture_kind,
	out_info: ^mln_gpu_texture_info,
) -> Error {
	require_non_null(out_info, "out_info") or_return
	check_out_size(out_info) or_return
	if kind < .METAL || kind > .DXGI_SHARED_TEXTURE {
		return error_invalid_argument("kind is invalid")
	}
	object := handle_table_get(&gpu_textures, u64(texture)) or_return
	defer support.arc_release(object)
	data := texture_info_data(object, kind) or_return
	result := mln_gpu_texture_info {
		size = size_of(mln_gpu_texture_info),
		kind = kind,
		data = data,
	}
	return write_sized(out_info, &result)
}

@(private)
mln_gpu_texture_view_begin :: proc(texture: mln_gpu_texture, out_scope: ^rawptr) -> Error {
	require_non_null(out_scope, "out_scope") or_return
	// The scope holds the texture, and with it its native objects, after a
	// dispose retires the handle.
	scope := handle_table_get(&gpu_textures, u64(texture)) or_return
	out_scope^ = scope
	return nil
}

// `scope` is null or a scope that `mln_gpu_texture_view_begin` gave and
// no call ended yet.
@(private)
mln_gpu_texture_view_end :: proc(scope: rawptr) {
	if scope == nil {
		return
	}
	install_logger()
	support.arc_release((^Gpu_Texture_Object)(scope))
}
