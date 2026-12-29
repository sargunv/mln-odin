#+build !windows
package mln_backends_vulkan

import mln_gfx "mln:gfx"
import vk "vendor:vulkan"

// The system has no D3D11 textures to share.

@(private)
Dxgi_Device :: struct {}

@(private)
dxgi_device_destroy :: proc(self: ^Dxgi_Device, allocator := context.allocator) {}

@(private)
Shared_Texture :: struct {}

@(private)
shared_texture_destroy :: proc(self: ^Shared_Texture) {}

@(private)
@(require_results)
exported_memory_import_dxgi :: proc(
	self: ^Exported_Memory,
	device: ^Device,
	extent: vk.Extent2D,
	requirements: vk.MemoryRequirements,
) -> mln_gfx.Error {
	return mln_gfx.error_unsupported("this platform has no D3D11 textures")
}
