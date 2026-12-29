package mln_backends_vulkan

import "core:fmt"
import "core:sync"
import win32 "core:sys/windows"
import "core:thread"
import mln_gfx "mln:gfx"
import "mln:sys/platform"
import "vendor:directx/d3d11"
import "vendor:directx/dxgi"
import vk "vendor:vulkan"

// The D3D11 textures that an exported ring shares through NT handles. Vulkan drivers
// import D3D11 textures (`VK_KHR_external_memory_win32`), but export no memory that D3D11
// opens as a texture. So a D3D11 device on the DXGI adapter of the Vulkan GPU makes the
// textures, and each image imports one.
//
// d3d11.dll and dxgi.dll load at run time, as Vulkan's loader does, so that the library
// loads on a Windows without them.

// The format of the textures, that of `Export_Layout_Dxgi`'s images.
@(private = "file")
TEXTURE_FORMAT :: dxgi.FORMAT.B8G8R8A8_UNORM

@(private = "file")
Dxgi_Api :: struct {
	CreateDXGIFactory1: proc "system" (riid: ^dxgi.IID, factory: ^rawptr) -> win32.HRESULT,
}

@(private = "file")
D3d11_Api :: struct {
	D3D11CreateDevice: d3d11.PFN_CREATE_DEVICE,
}

// The DLLs' functions, which stay loaded for the process as linked ones would.
@(private = "file")
Dll_Functions :: struct {
	once:        sync.Once,
	loaded:      bool,
	using dxgi:  Dxgi_Api,
	using d3d11: D3d11_Api,
}

@(private = "file")
dlls: Dll_Functions // written once, under its `once`

@(private = "file", require_results)
dll_functions :: proc() -> (functions: ^Dll_Functions, err: mln_gfx.Error) {
	sync.once_do(&dlls.once, proc() {
		dxgi_library, _ := platform.library_open_system("dxgi.dll")
		d3d11_library, _ := platform.library_open_system("d3d11.dll")
		dlls.loaded =
			dxgi_library != nil &&
			d3d11_library != nil &&
			platform.library_table(dxgi_library, &dlls.dxgi, "") == "" &&
			platform.library_table(d3d11_library, &dlls.d3d11, "") == ""
	})
	if !dlls.loaded {
		return nil, mln_gfx.error_unsupported("This Windows has no D3D11")
	}
	return &dlls, nil
}

// Releases a reference to a COM object and leaves nil. Nil is allowed.
@(private = "file")
com_release :: proc(object: ^^$T) {
	if object^ != nil {
		(^win32.IUnknown)(object^)->Release()
		object^ = nil
	}
}

// Nil for a call that succeeded, or that `what` failed with its code.
@(private = "file", require_results)
native_error :: proc(kind: mln_gfx.Error_Kind, what: string, code: win32.HRESULT) -> mln_gfx.Error {
	if code >= 0 {
		return nil
	}
	return mln_gfx.error_make(kind, fmt.tprintf("%s: 0x%08X", what, u32(code)))
}

// A device's D3D11 device on the DXGI adapter of its GPU, which makes the textures of the
// GPU's exported rings. It is made when first asked for (`dxgi_device_ready`). Crosses
// threads. Free it with `dxgi_device_destroy`.
@(private)
Dxgi_Device :: struct {
	once:          sync.Once,
	device:        ^d3d11.IDevice, // Owned: one reference; written once, under `once`
	failure:       mln_gfx.Error, // Owned: why there is no device; written once, under `once`
	// The immediate context, which one thread uses at once. Owned: one reference.
	context_:      ^d3d11.IDeviceContext, // guarded by context_mutex
	context_mutex: sync.Mutex,
}

@(private)
dxgi_device_destroy :: proc(self: ^Dxgi_Device, allocator := context.allocator) {
	com_release(&self.context_)
	com_release(&self.device)
	mln_gfx.error_destroy(&self.failure, allocator)
}

// The D3D11 device of `device`, once it has shared a texture through an NT handle.
// Borrowed: valid while a clone of `device` lives.
//
// Fails with `mln_gfx.Error_Kind.Unsupported` for a GPU without a LUID, and without D3D11,
// an adapter of that LUID or textures that it shares, and with
// `mln_gfx.Error_Kind.Failed` when D3D11 can't make the device.
@(private = "file", require_results)
dxgi_device_ready :: proc(device: ^Device) -> (dxgi_device: ^Dxgi_Device, err: mln_gfx.Error) {
	self := &device.shared.dxgi
	sync.once_do_with_data(&self.once, proc(data: rawptr) {
			shared := (^Device_Shared)(data)
			if err := dxgi_device_open(&shared.dxgi, shared); err != nil {
				shared.dxgi.failure = mln_gfx.error_clone(err, shared.allocator)
			}
		}, device.shared)
	return self, self.failure
}

@(private = "file", require_results)
dxgi_device_open :: proc(self: ^Dxgi_Device, shared: ^Device_Shared) -> (err: mln_gfx.Error) {
	ids := vk.PhysicalDeviceIDProperties {
		sType = .PHYSICAL_DEVICE_ID_PROPERTIES,
	}
	properties := vk.PhysicalDeviceProperties2 {
		sType = .PHYSICAL_DEVICE_PROPERTIES_2,
		pNext = &ids,
	}
	shared.instance.GetPhysicalDeviceProperties2(shared.physical_device, &properties)
	if !ids.deviceLUIDValid {
		return mln_gfx.error_unsupported("The Vulkan GPU has no LUID to find its DXGI adapter by")
	}
	functions := dll_functions() or_return
	factory: ^dxgi.IFactory4
	native_error(
		.Unsupported,
		"DXGI has no factory",
		functions.CreateDXGIFactory1(dxgi.IFactory4_UUID, (^rawptr)(&factory)),
	) or_return
	defer com_release(&factory)
	adapter: ^dxgi.IAdapter
	native_error(
		.Unsupported,
		"DXGI has no adapter of the Vulkan GPU's LUID",
		factory->EnumAdapterByLuid(transmute(dxgi.LUID)ids.deviceLUID, dxgi.IAdapter_UUID, (^rawptr)(&adapter)),
	) or_return
	defer com_release(&adapter)
	native_error(
		.Failed,
		"D3D11 can't make a device on the Vulkan GPU's adapter",
		functions.D3D11CreateDevice(
			adapter,
			.UNKNOWN,
			nil,
			0,
			nil,
			0,
			d3d11.SDK_VERSION,
			&self.device,
			nil,
			&self.context_,
		),
	) or_return
	// A driver may make shared textures but no NT handles to them.
	texture, texture_err := shared_texture_make(self, 1, 1)
	if texture_err != nil {
		return mln_gfx.error_unsupportedf("D3D11 shares no textures through NT handles: %s", texture_err.message)
	}
	shared_texture_destroy(&texture)
	return nil
}

// A texture of a device's D3D11 device, and the NT handle that shares it. The zero value
// is none. Free it with `shared_texture_destroy`.
@(private)
Shared_Texture :: struct {
	texture: ^d3d11.ITexture2D, // Owned: one reference.
	handle:  win32.HANDLE, // Owned.
}

@(private)
shared_texture_destroy :: proc(self: ^Shared_Texture) {
	if self.handle != nil {
		win32.CloseHandle(self.handle)
	}
	com_release(&self.texture)
	self^ = {}
}

// A texture of `width` by `height` pixels of `TEXTURE_FORMAT`, which binds as a shader
// resource and a render target, once the work that made it has finished.
//
// Fails with `mln_gfx.Error_Kind.Failed` when D3D11 can't make or share the texture.
@(private = "file", require_results)
shared_texture_make :: proc(self: ^Dxgi_Device, width, height: u32) -> (shared: Shared_Texture, err: mln_gfx.Error) {
	defer if err != nil {
		shared_texture_destroy(&shared)
	}
	description := d3d11.TEXTURE2D_DESC {
		Width = width,
		Height = height,
		MipLevels = 1,
		ArraySize = 1,
		Format = TEXTURE_FORMAT,
		SampleDesc = {Count = 1},
		Usage = .DEFAULT,
		BindFlags = {.RENDER_TARGET, .SHADER_RESOURCE},
		MiscFlags = {.SHARED, .SHARED_NTHANDLE},
	}
	native_error(
		.Failed,
		"D3D11 can't make a shared texture",
		self.device->CreateTexture2D(&description, nil, &shared.texture),
	) or_return
	resource: ^dxgi.IResource1
	native_error(
		.Failed,
		"The texture is no DXGI resource",
		shared.texture->QueryInterface(dxgi.IResource1_UUID, (^rawptr)(&resource)),
	) or_return
	defer com_release(&resource)
	native_error(
		.Failed,
		"D3D11 can't share the texture",
		resource->CreateSharedHandle(nil, {.READ, .WRITE}, nil, &shared.handle),
	) or_return
	// A driver may clear the texture with work on the immediate context, as DXVK does,
	// which must not land after Vulkan renders into it.
	query: ^d3d11.IQuery
	native_error(.Failed, "D3D11 can't make a query", self.device->CreateQuery(&{Query = .EVENT}, &query)) or_return
	defer com_release(&query)
	sync.guard(&self.context_mutex)
	self.context_->End(query)
	self.context_->Flush()
	finished: win32.BOOL
	for !finished {
		code := self.context_->GetData(query, &finished, size_of(finished), 0)
		native_error(.Failed, "Waiting for D3D11 failed", code) or_return
		thread.yield()
	}
	return shared, nil
}

// Binds the image of `self` to the memory of a D3D11 texture of `extent`, which it keeps,
// and names the texture's NT handle in `export`. `requirements` are the image's.
//
// Fails with `mln_gfx.Error_Kind.Unsupported` where the GPU's D3D11 shares no textures, and
// with `mln_gfx.Error_Kind.Failed` when the texture can't be made or imported.
@(private)
@(require_results)
exported_memory_import_dxgi :: proc(
	self: ^Exported_Memory,
	device: ^Device,
	extent: vk.Extent2D,
	requirements: vk.MemoryRequirements,
) -> mln_gfx.Error {
	HANDLE_TYPE :: vk.ExternalMemoryHandleTypeFlags{.D3D11_TEXTURE}
	loader, imports := &device.shared.memory_win32.?
	if !imports {
		return mln_gfx.error_unsupported("the Vulkan device imports no D3D11 textures")
	}
	dxgi_device := dxgi_device_ready(device) or_return
	self.texture = shared_texture_make(dxgi_device, extent.width, extent.height) or_return
	vulkan := self.device
	properties := vk.MemoryWin32HandlePropertiesKHR {
		sType = .MEMORY_WIN32_HANDLE_PROPERTIES_KHR,
	}
	result := loader.GetMemoryWin32HandlePropertiesKHR(vulkan.handle, HANDLE_TYPE, self.texture.handle, &properties)
	if result != .SUCCESS {
		return mln_gfx.error_failedf("Reading the D3D11 texture's memory types failed: %s", result_string(result))
	}
	allowed := requirements.memoryTypeBits & properties.memoryTypeBits
	type_index, found := memory_type(allowed, device_memory_properties(device), false)
	if !found {
		return mln_gfx.error_failed("No memory type imports the D3D11 texture")
	}
	// Vulkan imports a D3D11 texture only into memory of the image's own. The import of an
	// NT handle leaves the handle to the texture.
	dedicated := vk.MemoryDedicatedAllocateInfo {
		sType = .MEMORY_DEDICATED_ALLOCATE_INFO,
		image = self.image,
	}
	import_ := vk.ImportMemoryWin32HandleInfoKHR {
		sType      = .IMPORT_MEMORY_WIN32_HANDLE_INFO_KHR,
		pNext      = &dedicated,
		handleType = HANDLE_TYPE,
		handle     = self.texture.handle,
	}
	info := vk.MemoryAllocateInfo {
		sType           = .MEMORY_ALLOCATE_INFO,
		pNext           = &import_,
		allocationSize  = requirements.size,
		memoryTypeIndex = type_index,
	}
	result = vulkan.AllocateMemory(vulkan.handle, &info, nil, &self.memory)
	if result != .SUCCESS {
		return mln_gfx.error_failedf("Importing the D3D11 texture's memory failed: %s", result_string(result))
	}
	result = vulkan.BindImageMemory(vulkan.handle, self.image, self.memory, 0)
	if result != .SUCCESS {
		return mln_gfx.error_failedf("Binding the D3D11 texture's memory failed: %s", result_string(result))
	}
	self.export = mln_gfx.Exported_Image_Dxgi_Shared_Texture {
		handle = mln_gfx.Shared_Handle(uintptr(self.texture.handle)),
		format = u32(TEXTURE_FORMAT),
	}
	return nil
}
