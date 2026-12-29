#+build linux
#+test
package mln_ffi_runtime_tests_integration

// The host's side of an OpenGL device, in the tests of rings and surfaces on it: a context
// of its own, whose share group the device renders in, and the textures that it makes and
// reads there.

@(require) import "core:fmt" // feature: gl
@(require) import "core:log" // feature: gl
@(require) import mln_gl "mln:backends/gl" // feature: gl
@(require) import mln_engine "mln:engine" // feature: gl
@(require) import mln_runtime "mln:ffi/runtime" // feature: gl
@(require) import mln_gfx "mln:gfx" // feature: gl
@(require) import "mln:support" // feature: gl
@(require) import gl "vendor:OpenGL" // feature: gl

when mln_runtime.HAS_NATIVE_GL {
	@(private = "file")
	EGL_ALPHA_SIZE :: 0x3021
	@(private = "file")
	EGL_BLUE_SIZE :: 0x3022
	@(private = "file")
	EGL_CONTEXT_CLIENT_VERSION :: 0x3098
	@(private = "file")
	EGL_DEPTH_SIZE :: 0x3025
	@(private = "file")
	EGL_GREEN_SIZE :: 0x3023
	@(private = "file")
	EGL_HEIGHT :: 0x3056
	@(private = "file")
	EGL_NONE :: 0x3038
	@(private = "file")
	EGL_OPENGL_API :: 0x30A2
	@(private = "file")
	EGL_OPENGL_BIT :: 0x0008
	@(private = "file")
	EGL_OPENGL_ES3_BIT :: 0x0040
	@(private = "file")
	EGL_OPENGL_ES_API :: 0x30A0
	@(private = "file")
	EGL_PBUFFER_BIT :: 0x0001
	@(private = "file")
	EGL_PLATFORM_SURFACELESS_MESA :: 0x31DD
	@(private = "file")
	EGL_RED_SIZE :: 0x3024
	@(private = "file")
	EGL_RENDERABLE_TYPE :: 0x3040
	@(private = "file")
	EGL_STENCIL_SIZE :: 0x3026
	@(private = "file")
	EGL_SURFACE_TYPE :: 0x3033
	@(private = "file")
	EGL_WIDTH :: 0x3057

	// The functions that a host of OpenGL ES 3 or of desktop OpenGL calls: the renderers' and
	// a few of its own.
	@(private)
	Gl_Host_Functions :: struct {
		using renderers: mln_gl.Gl,
		DrawArrays:      proc "c" (mode: u32, first, count: i32),
		IsSync:          proc "c" (fence: mln_gl.Gl_Sync) -> bool,
		TexStorage2D:    proc "c" (target: u32, levels: i32, format: u32, width, height: i32),
	}

	// The host's context, of OpenGL ES 3 or of desktop OpenGL's compatibility profile, which
	// it has current on a pbuffer of the rings' size, a surface that a session can present to
	// as well. No session uses the objects once `gl_host_destroy` runs.
	@(private)
	Gl_Host :: struct {
		using table: Gl_Host_Functions,
		egl:         ^mln_gl.TESTING_Egl, // Borrowed: valid for the life of the process.
		display:     mln_gl.Egl_Display,
		config:      mln_gl.Egl_Config,
		handle:      mln_gl.Egl_Handle, // Owned.
		pbuffer:     mln_gl.Egl_Surface, // Owned.
		size:        mln_gfx.Size,
	}

	// A host with a context of `api` and a pbuffer of `size`. Not `ok` where there is none.
	// Free it with `gl_host_destroy`.
	@(private)
	gl_host_make :: proc(api: mln_gl.Api, size: mln_gfx.Size, loc := #caller_location) -> (host_: Gl_Host, ok: bool) {
		if !backend_selected(.Open_GL) {
			return {}, false
		}
		if host_, ok = gl_host_open(api, size); !ok {
			log.infof("skipped: no EGL context of %v with pbuffers", api, location = loc)
			return {}, false
		}
		gl_host_current(&host_, loc)
		defer gl_host_done(&host_, loc)
		missing: string
		host_.renderers, missing = mln_gl.testing_gl_load(host_.egl)
		fmt.assertf(missing == "", "the host's context has no %s", missing, loc = loc)
		host_.DrawArrays = auto_cast host_.egl.GetProcAddress("glDrawArrays")
		host_.IsSync = auto_cast host_.egl.GetProcAddress("glIsSync")
		host_.TexStorage2D = auto_cast host_.egl.GetProcAddress("glTexStorage2D")
		return host_, true
	}

	// The context and its pbuffer, without its functions.
	@(private = "file")
	gl_host_open :: proc(api: mln_gl.Api, size: mln_gfx.Size) -> (host_: Gl_Host, ok: bool) {
		egl, no_egl := mln_gl.testing_egl_library()
		if no_egl != nil {
			return {}, false
		}
		host_.egl, host_.size = egl, size
		// Mesa's surfaceless platform, or else the default display.
		none := [?]int{EGL_NONE}
		if egl.GetPlatformDisplay != nil {
			host_.display = egl.GetPlatformDisplay(EGL_PLATFORM_SURFACELESS_MESA, nil, &none[0])
		}
		if host_.display == nil {
			host_.display = egl.GetDisplay(nil)
		}
		if host_.display == nil {
			return {}, false
		}
		major, minor: i32
		egl.Initialize(host_.display, &major, &minor) or_return
		egl.BindAPI(EGL_OPENGL_API if api == .Gl else EGL_OPENGL_ES_API) or_return
		// EGL starts each thread on OpenGL ES.
		defer egl.BindAPI(EGL_OPENGL_ES_API)
		config_attributes := [?]i32 {
			EGL_RENDERABLE_TYPE,
			EGL_OPENGL_BIT if api == .Gl else EGL_OPENGL_ES3_BIT,
			EGL_SURFACE_TYPE,
			EGL_PBUFFER_BIT,
			EGL_RED_SIZE,
			8,
			EGL_GREEN_SIZE,
			8,
			EGL_BLUE_SIZE,
			8,
			EGL_ALPHA_SIZE,
			8,
			EGL_DEPTH_SIZE,
			24,
			EGL_STENCIL_SIZE,
			8,
			EGL_NONE,
		}
		count: i32
		egl.ChooseConfig(host_.display, &config_attributes[0], &host_.config, 1, &count) or_return
		if count == 0 {
			return {}, false
		}
		context_attributes := [?]i32{EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE}
		first := 2 if api == .Gl else 0
		host_.handle = egl.CreateContext(host_.display, host_.config, nil, &context_attributes[first])
		if host_.handle == nil {
			return {}, false
		}
		pbuffer_attributes := [?]i32{EGL_WIDTH, i32(size.width), EGL_HEIGHT, i32(size.height), EGL_NONE}
		host_.pbuffer = egl.CreatePbufferSurface(host_.display, host_.config, &pbuffer_attributes[0])
		if host_.pbuffer == nil {
			egl.DestroyContext(host_.display, host_.handle)
			return {}, false
		}
		return host_, true
	}

	@(private)
	gl_host_destroy :: proc(self: ^Gl_Host) {
		self.egl.DestroySurface(self.display, self.pbuffer)
		self.egl.DestroyContext(self.display, self.handle)
		self^ = {}
	}

	// Has the host's context current on the thread, until `gl_host_done`.
	@(private)
	gl_host_current :: proc(self: ^Gl_Host, loc := #caller_location) {
		current := self.egl.MakeCurrent(self.display, self.pbuffer, self.pbuffer, self.handle)
		fmt.assertf(bool(current), "eglMakeCurrent: %#x", self.egl.GetError(), loc = loc)
	}

	@(private)
	gl_host_done :: proc(self: ^Gl_Host, loc := #caller_location) {
		done := self.egl.MakeCurrent(self.display, nil, nil, nil)
		fmt.assertf(bool(done), "eglMakeCurrent: %#x", self.egl.GetError(), loc = loc)
	}

	// A device whose share group is the host's, which outlives it. Free it with
	// `mln_engine.target_device_destroy`.
	@(private)
	gl_host_device :: proc(self: ^Gl_Host, loc := #caller_location) -> mln_engine.Target_Device {
		device, err := mln_gl.device_from_raw(
			self.display,
			self.config,
			self.handle,
			allocator = support.process_allocator(),
		)
		fmt.assertf(err == nil, "%v", err, loc = loc)
		return mln_engine.Target_Device_Gl(device)
	}

	// A new texture of the host's size and `format`. The host's until its context goes.
	@(private)
	gl_host_texture :: proc(self: ^Gl_Host, format: u32 = gl.RGBA8, loc := #caller_location) -> (texture: u32) {
		gl_host_current(self, loc)
		defer gl_host_done(self, loc)
		self.GenTextures(1, &texture)
		self.BindTexture(gl.TEXTURE_2D, texture)
		self.TexStorage2D(gl.TEXTURE_2D, 1, format, i32(self.size.width), i32(self.size.height))
		self.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST)
		self.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST)
		self.BindTexture(gl.TEXTURE_2D, 0)
		self.Finish()
		return texture
	}

	// `textures`, of the host's size, as a ring, with a depth texture for each or none.
	@(private)
	gl_host_ring :: proc(self: ^Gl_Host, textures: []u32, depths: []u32 = nil) -> mln_engine.Borrowed_Ring {
		allocator := support.process_allocator()
		ring_ := mln_gl.Borrowed_Textures {
			textures       = make([dynamic]u32, 0, len(textures), allocator),
			size           = self.size,
			depth_textures = make([dynamic]u32, 0, len(depths), allocator),
		}
		append(&ring_.textures, ..textures)
		append(&ring_.depth_textures, ..depths)
		return mln_engine.borrowed_ring_gl(ring_)
	}

	// The center pixel of `texture`, or of the pbuffer for 0.
	@(private)
	gl_host_read :: proc(self: ^Gl_Host, texture: u32, loc := #caller_location) -> (pixel_: [4]u8) {
		gl_host_current(self, loc)
		defer gl_host_done(self, loc)
		framebuffer: u32
		if texture != 0 {
			self.GenFramebuffers(1, &framebuffer)
			self.BindFramebuffer(gl.FRAMEBUFFER, framebuffer)
			self.FramebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, texture, 0)
		}
		x, y := i32(self.size.width / 2), i32(self.size.height / 2)
		self.ReadPixels(x, y, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, &pixel_)
		if texture != 0 {
			self.BindFramebuffer(gl.FRAMEBUFFER, 0)
			self.DeleteFramebuffers(1, &framebuffer)
		}
		return pixel_
	}

	// A program of the stages, which must compile, on the context that is current.
	@(private)
	gl_program :: proc(functions: ^mln_gl.Gl, vertex, fragment: string, loc := #caller_location) -> (program: u32) {
		log_text: [4096]u8
		length: i32
		program = functions.CreateProgram()
		for text, i in ([2]string{vertex, fragment}) {
			shader := functions.CreateShader(gl.VERTEX_SHADER if i == 0 else gl.FRAGMENT_SHADER)
			data, size := cstring(raw_data(text)), i32(len(text))
			functions.ShaderSource(shader, 1, &data, &size)
			functions.CompileShader(shader)
			compiled: i32
			functions.GetShaderiv(shader, gl.COMPILE_STATUS, &compiled)
			if compiled == 0 {
				functions.GetShaderInfoLog(shader, len(log_text), &length, &log_text[0])
				fmt.panicf("%s", log_text[:length], loc = loc)
			}
			functions.AttachShader(program, shader)
			functions.DeleteShader(shader)
		}
		functions.LinkProgram(program)
		linked: i32
		functions.GetProgramiv(program, gl.LINK_STATUS, &linked)
		if linked == 0 {
			functions.GetProgramInfoLog(program, len(log_text), &length, &log_text[0])
			fmt.panicf("%s", log_text[:length], loc = loc)
		}
		return program
	}
}
