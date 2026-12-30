package mln_backends_d3d12

import "base:runtime"
import "core:fmt"
import win32 "core:sys/windows"
import mln_gfx "mln:gfx"
import "vendor:directx/d3d12"

// Video frames in GPU memory, imported through their DXGI shared handles.

// One plane of a frame's resource: the format its view reads, its slice of the resource
// and its size.
@(private)
Plane :: struct {
	format: mln_gfx.Texture_Format,
	slice:  u32,
	size:   mln_gfx.Size,
}

// The planes of a frame of `layout` in a shared resource; false for a pair the backend
// doesn't import.
@(private)
@(require_results)
frame_planes :: proc(
	layout: mln_gfx.Plane_Layout,
	desc: ^d3d12.RESOURCE_DESC,
	size: mln_gfx.Size,
) -> (
	planes: [dynamic; 2]Plane,
	ok: bool,
) {
	if desc.Dimension != .TEXTURE2D ||
	   desc.DepthOrArraySize != 1 ||
	   desc.SampleDesc.Count != 1 ||
	   .DENY_SHADER_RESOURCE in desc.Flags {
		return {}, false
	}
	#partial switch desc.Format {
	case .B8G8R8A8_UNORM:
		if layout == .Rgba {
			append(&planes, Plane{.Bgra8_Unorm, 0, size})
		}
	case .R8G8B8A8_UNORM:
		if layout == .Rgba {
			append(&planes, Plane{.Rgba8_Unorm, 0, size})
		}
	case .NV12:
		if layout == .Nv12 {
			chroma := mln_gfx.Size{(size.width + 1) / 2, (size.height + 1) / 2}
			append(&planes, Plane{.R8_Unorm, 0, size})
			append(&planes, Plane{.Rg8_Unorm, 1, chroma})
		}
	}
	return planes, len(planes) > 0
}

@(private)
d3d12_gpu_import_sampled_planes :: proc(
	gpu: ^mln_gfx.Gpu,
	source: ^mln_gfx.Gpu_Image,
	allocator: runtime.Allocator,
) -> (
	planes: mln_gfx.Imported_Planes,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, D3d12_Gpu, "gpu")
	frame, is_frame := mln_gfx.as_gpu_frame(source)
	if !is_frame {
		return {}, mln_gfx.Gpu_Error_Unsupported("importing external planes on D3D12")
	}
	shared, is_shared := &frame.(mln_gfx.Gpu_Frame_Dxgi_Shared_Handle)
	if !is_shared {
		return {}, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("importing %s video frames", mln_gfx.gpu_frame_kind(frame)))
	}
	return d3d12_gpu_import_frame(self, shared, source, allocator)
}

// Opens `frame`'s shared texture and makes a texture of each of its planes, which hold the
// resource and `keep_alive` until they are freed, once the work that reads them has
// finished.
//
// The planes rest in the common state, as a texture that another device shares must between
// uses: draws that sample them promote them to a shader resource implicitly, and they decay
// back once the work ends. The frame's producer finished writing it before handing it over
// (`mln_gfx.Gpu_Frame_Dxgi_Shared_Handle`), so the queue waits for nothing.
@(private = "file")
d3d12_gpu_import_frame :: proc(
	self: ^D3d12_Gpu,
	frame: ^mln_gfx.Gpu_Frame_Dxgi_Shared_Handle,
	keep_alive: ^mln_gfx.Gpu_Image,
	allocator: runtime.Allocator,
) -> (
	imported: mln_gfx.Imported_Planes,
	err: mln_gfx.Gpu_Error,
) {
	resource: ^d3d12.IResource
	handle := d3d12.HANDLE(uintptr(frame.handle))
	code := device_device(&self.device)->OpenSharedHandle(handle, d3d12.IResource_UUID, (^rawptr)(&resource))
	if code < 0 {
		// A texture of another adapter, or one D3D12 can't open: the player sends frames in
		// memory instead.
		text := fmt.tprintf("opening the video frame's shared texture: %s", hresult_text(code))
		if u32(code) == win32.E_OUTOFMEMORY {
			return {}, mln_gfx.Gpu_Error_Out_Of_Memory(text)
		}
		return {}, mln_gfx.Gpu_Error_Unsupported(text)
	}
	if resource == nil {
		return {}, mln_gfx.Gpu_Error_Invalid("the video frame's handle names no resource")
	}
	defer com_release(&resource)
	desc: d3d12.RESOURCE_DESC
	resource->GetDesc(&desc)
	if desc.Width > u64(max(u32)) {
		return {}, mln_gfx.Gpu_Error_Invalid("the video frame's texture is too wide")
	}
	size := mln_gfx.Size{u32(desc.Width), desc.Height}
	if mln_gfx.size_is_empty(size) {
		return {}, mln_gfx.Gpu_Error_Invalid("the video frame's texture is empty")
	}
	planes, ok := frame_planes(frame.layout, &desc, size)
	if !ok {
		return {}, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("cannot sample a %v video frame from %v", frame.layout, desc))
	}
	imported = {
		layout = frame.layout,
		planes = make([dynamic]mln_gfx.Texture_Id, 0, len(planes), allocator),
		color  = frame.color,
	}
	defer if err != nil {
		// No work reads these planes.
		for id in imported.planes {
			if removed, live := mln_gfx.slot_map_remove(&self.textures, id); live {
				garbage := Garbage(removed)
				d3d12_gpu_free(self, &garbage)
			}
		}
		mln_gfx.imported_planes_destroy(&imported)
	}
	for plane in planes {
		append(&imported.planes, d3d12_gpu_insert_plane(self, resource, keep_alive, plane) or_return)
	}
	return imported, nil
}

// A sampled texture of `plane` of `resource`, which holds `keep_alive`.
@(private = "file")
d3d12_gpu_insert_plane :: proc(
	self: ^D3d12_Gpu,
	resource: ^d3d12.IResource,
	keep_alive: ^mln_gfx.Gpu_Image,
	plane: Plane,
) -> (
	id: mln_gfx.Texture_Id,
	err: mln_gfx.Gpu_Error,
) {
	device := device_device(&self.device)
	format := TEXTURE_FORMATS[plane.format]
	slot := cpu_descriptors_allocate(&self.srv_heap, device) or_return
	view := level_view(format, 0, plane.slice)
	device->CreateShaderResourceView(resource, &view, slot.handle)
	texture := Texture {
		memory = texture_memory_of_frame(resource, keep_alive),
		info = {format = plane.format, size = plane.size, usage = {sampled = true}, sample_count = 1},
		format = format,
		rest = d3d12.RESOURCE_STATE_COMMON,
		srv = slot,
		mips = make([dynamic]Mip_Views, self.allocator),
	}
	return mln_gfx.slot_map_insert(&self.textures, texture), nil
}
