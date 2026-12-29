package mln_backends_webgpu

// The private items that tools/webgpu_test reaches.

@(require) import mln_gfx "mln:gfx" // feature: testing
@(require) import web "mln:sys/web" // feature: testing

when FEATURE_TESTING {
	// The `GPUTexture` of `texture`, imported as another texture of the backend. A
	// host's always has memory, so one without gets it first.
	testing_web_gpu_import_again :: proc(
		self: ^Web_Gpu,
		texture: mln_gfx.Texture_Id,
	) -> (
		id: mln_gfx.Texture_Id,
		err: mln_gfx.Gpu_Error,
	) {
		entry := mln_gfx.slot_map_require(&self.textures, texture) or_return
		if entry.transient {
			web_gpu_give_memory(self, entry)
		}
		format := entry.format.? or_else .Rgba8_Unorm
		return web_gpu_import_texture(self, web.object_clone(entry.texture), entry.size, format, entry.usage), nil
	}
}
