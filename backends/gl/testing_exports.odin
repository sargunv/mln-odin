package mln_backends_gl

// The private items that the tests in tests/unit reach.

// feature: testing
@(require) import mln_gfx "mln:gfx"
@(require) import web "mln:sys/web"

when FEATURE_TESTING {
	TESTING_Uniform_Block_Info :: Uniform_Block_Info

	// `compose`.
	testing_compose :: proc(
		source: ^mln_gfx.Glsl_Es_Source,
		key: ^mln_gfx.Shader_Key,
		stage: mln_gfx.Stage,
		header: string,
		alignment: int,
		packed: bool,
		allocator := context.allocator,
	) -> (
		text: string,
		err: Maybe(string),
	) {
		return compose(source, key, stage, header, alignment, packed, allocator)
	}

	// `uniform_block`.
	testing_uniform_block :: proc(
		program: ^mln_gfx.Program,
		name: string,
		alignment: int,
		packed: bool,
	) -> (
		info: TESTING_Uniform_Block_Info,
		ok: bool,
	) {
		return uniform_block(program, name, alignment, packed)
	}

	// `element_array_is_window`.
	testing_is_window :: proc(info: TESTING_Uniform_Block_Info) -> bool {
		return element_array_is_window(info.elements)
	}

	// An import of the GL texture of `texture`, which `self` made; false for another.
	testing_gl_gpu_import_again :: proc(
		self: ^Gl_Gpu,
		texture: mln_gfx.Texture_Id,
	) -> (
		imported: mln_gfx.Texture_Id,
		ok: bool,
	) {
		entry := mln_gfx.slot_map_get(&self.textures, texture)
		if entry == nil || texture_object_name(entry.object) == 0 {
			return {}, false
		}
		desc := mln_gfx.Texture_Desc{"imported", entry.size, entry.format, entry.usage, entry.mipmapped, 1}
		when ODIN_OS == .JS {
			object := object_of(texture_object_name(entry.object))
			defer web.object_destroy(&object)
			return gl_gpu_import_web_texture(self, object, &desc), true
		} else {
			return gl_gpu_import_texture(self, texture_object_name(entry.object), &desc), true
		}
	}

	when ODIN_OS != .JS {
		TESTING_Discards :: Discards
		TESTING_Framebuffer_Textures :: Framebuffer_Textures

		// `gl_generate`.
		testing_generate :: proc(generate: proc "c" (count: i32, objects: [^]u32)) -> u32 {
			return gl_generate(generate)
		}

		// `gl_delete`.
		testing_delete :: proc(destroy: proc "c" (count: i32, objects: [^]u32), object: u32) {
			gl_delete(destroy, object)
		}

		// `mesa_version`.
		testing_mesa_version :: proc(text: string) -> (version: [2]int, ok: bool) {
			return mesa_version(text)
		}

		// `discarded_attachments`.
		testing_discarded_attachments :: proc(
			framebuffer: u32,
			attachment: mln_gfx.Depth_Stencil_Attachment,
			has_stencil: bool,
			keeps_loaded: bool,
		) -> TESTING_Discards {
			return discarded_attachments(framebuffer, attachment, has_stencil, keeps_loaded)
		}

		// `texture_error`.
		testing_texture_error :: proc(errors: []u32) -> mln_gfx.Gpu_Error {
			return texture_error(errors)
		}

		// Has the shaders made from now on read windows of packed elements, as WebGL2's do.
		testing_gl_gpu_set_packed_storage_windows :: proc(self: ^Gl_Gpu, packed: bool) {
			self.packed_storage_windows = packed
		}

		// Has the context current until the end of the caller's scope, and forgets the GL state
		// after. The functions are Borrowed: valid until then.
		@(deferred_in = testing_gl_gpu_gl_end)
		testing_gl_gpu_gl :: proc(self: ^Gl_Gpu) -> ^Gl {
			gl_context_make_current(&self.gl_context)
			return &self.gl_context.gl
		}

		@(private = "file")
		testing_gl_gpu_gl_end :: proc(self: ^Gl_Gpu) {
			self.gl_context.state = {}
			if pass, is_open := &self.pass.?; is_open {
				mln_gfx.pass_state_forget(&pass.state)
			}
			gl_context_done_current(&self.gl_context)
		}

		// `gl_gpu_import_framebuffer`.
		testing_gl_gpu_import_framebuffer :: proc(
			self: ^Gl_Gpu,
			framebuffer: u32,
			size: mln_gfx.Size,
			color, depth_stencil: Maybe(mln_gfx.Texture_Format),
		) -> TESTING_Framebuffer_Textures {
			return gl_gpu_import_framebuffer(self, framebuffer, size, color, depth_stencil)
		}

		// `gl_gpu_fence_sync`.
		testing_gl_gpu_fence_sync :: proc(self: ^Gl_Gpu) -> (fence: Gl_Sync, err: mln_gfx.Gpu_Error) {
			return gl_gpu_fence_sync(self)
		}

		// `gl_gpu_wait_sync`.
		testing_gl_gpu_wait_sync :: proc(self: ^Gl_Gpu, fence: Gl_Sync) {
			gl_gpu_wait_sync(self, fence)
		}

		// `gl_gpu_delete_sync`.
		testing_gl_gpu_delete_sync :: proc(self: ^Gl_Gpu, fence: Gl_Sync) {
			gl_gpu_delete_sync(self, fence)
		}

		// `gl_gpu_end_frame`.
		testing_gl_gpu_end_frame :: proc(self: ^Gl_Gpu) {
			gl_gpu_end_frame(self)
		}

		// The EGL library's `eglGetProcAddress` and the display, config and root context of
		// `device`, as a host would give its own to `device_from_raw`.
		testing_device_raw :: proc(
			device: ^Device,
		) -> (
			display: Egl_Display,
			config: Egl_Config,
			handle: Egl_Handle,
			get_proc_address: rawptr,
		) {
			group := &device.shared.group
			return group.display, group.config, group.root, rawptr(group.egl.GetProcAddress)
		}

		TESTING_Egl :: Egl

		// `egl_library`.
		testing_egl_library :: proc() -> (egl: ^TESTING_Egl, err: Maybe(string)) {
			return egl_library()
		}

		// The functions of the context that is current through `egl`, for a test's host. Returns
		// the first name that it finds none for, or "", in temp memory.
		testing_gl_load :: proc(egl: ^TESTING_Egl) -> (gl: Gl, missing: string) {
			return gl_load(egl, proc(egl: ^Egl, name: cstring) -> rawptr {return egl.GetProcAddress(name)})
		}
	}
}
