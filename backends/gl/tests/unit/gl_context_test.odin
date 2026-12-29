#+test
#+private
package mln_backends_gl_tests_unit

// A device and an OpenGL context of the EGL library that the system has.

import "core:log"
import "core:os"
import "core:strings"
import "core:testing"

import mln_gl "mln:backends/gl"
import mln_gfx "mln:gfx"
import gl "vendor:OpenGL"

// The API that `MLN_RENDER_BACKEND` asks for: desktop OpenGL for `gl-desktop`, and otherwise
// OpenGL ES.
render_api :: proc() -> mln_gl.Api {
	return .Gl if strings.equal_fold(render_backend(), "gl-desktop") else .Gles
}

// `MLN_RENDER_BACKEND`, in temp memory.
render_backend :: proc() -> string {
	return os.get_env("MLN_RENDER_BACKEND", context.temp_allocator)
}

// A device of `render_api`, or not `ok` where a test ends early: where there is no EGL to make
// one with, as on macOS, the test is skipped, unless `MLN_RENDER_BACKEND` asks for this backend
// (`gl` or `gl-desktop`). Free it with `mln_gl.device_destroy`.
gl_device :: proc(
	t: ^testing.T,
	single_context := false,
	loc := #caller_location,
) -> (
	device: mln_gl.Device,
	ok: bool,
) {
	made, err := mln_gl.device_make({api = render_api(), single_context = single_context})
	if err == nil {
		return made, true
	}
	backend := render_backend()
	if strings.equal_fold(backend, "gl") || strings.equal_fold(backend, "gl-desktop") {
		testing.expect(t, false, err.message, loc = loc)
	} else {
		log.infof("skipped: %s", err.message, location = loc)
	}
	return {}, false
}

// Fails the test when `err` isn't nil.
expect_made :: proc(t: ^testing.T, err: mln_gfx.Error, loc := #caller_location) -> bool {
	return err == nil || testing.expect(t, false, err.message, loc = loc)
}

// A context, which `mln_gl.shared_context_gl` makes current.
Gl_Context :: struct {
	using gl:                ^mln_gl.Gl,
	api:                     mln_gl.Api,
	// GL's `UNIFORM_BUFFER_OFFSET_ALIGNMENT`.
	buffer_offset_alignment: int,
	shared:                  mln_gl.Shared_Context, // Owned.
}

// A context of `api`, or not `ok` where a test ends early: where there is no EGL to make one
// with, as on macOS, the test is skipped, unless `MLN_RENDER_BACKEND` asks for this backend
// with this API (`gl` for OpenGL ES, `gl-desktop` for desktop OpenGL). Free it with
// `headless_context_destroy`.
headless_context :: proc(
	t: ^testing.T,
	api: mln_gl.Api,
	loc := #caller_location,
) -> (
	gl_context: Gl_Context,
	ok: bool,
) {
	gl_context.api = api
	device, err := mln_gl.device_make({api = api})
	if err == nil {
		defer mln_gl.device_destroy(&device)
		gl_context.shared, err = mln_gl.shared_context_make(&device)
	}
	if err != nil {
		if strings.equal_fold(render_backend(), "gl" if api == .Gles else "gl-desktop") {
			testing.expect(t, false, err.message, loc = loc)
		} else {
			log.infof("skipped: %s", err.message, location = loc)
		}
		return {}, false
	}
	current := mln_gl.shared_context_gl(&gl_context.shared)
	log.infof(
		"GL_RENDERER: %s, GL_VERSION: %s",
		current.GetString(gl.RENDERER),
		current.GetString(gl.VERSION),
		location = loc,
	)
	alignment: i32
	current.GetIntegerv(gl.UNIFORM_BUFFER_OFFSET_ALIGNMENT, &alignment)
	gl_context.buffer_offset_alignment = int(alignment)
	return gl_context, true
}

headless_context_destroy :: proc(self: ^Gl_Context) {
	mln_gl.shared_context_destroy(&self.shared)
	self^ = {}
}

// Links a program of the texts of its stages, or gives the log of the stage that doesn't
// compile or of the link, in temp memory. Free it with `DeleteProgram`.
gl_context_link :: proc(self: ^Gl_Context, vertex, fragment: string) -> (program: u32, failure: string) {
	info_log :: proc(object: u32, get: proc "c" (object: u32, size: i32, length: ^i32, text: [^]u8)) -> string {
		text := make([]u8, 16 * 1024, context.temp_allocator)
		length: i32
		get(object, i32(len(text)), &length, raw_data(text))
		return string(text[:length])
	}
	program = self.CreateProgram()
	for text, i in ([2]string{vertex, fragment}) {
		shader := self.CreateShader(gl.VERTEX_SHADER if i == 0 else gl.FRAGMENT_SHADER)
		defer self.DeleteShader(shader)
		data, length := cstring(raw_data(text)), i32(len(text))
		self.ShaderSource(shader, 1, &data, &length)
		self.CompileShader(shader)
		compiled: i32
		self.GetShaderiv(shader, gl.COMPILE_STATUS, &compiled)
		if compiled == 0 {
			self.DeleteProgram(program)
			return 0, info_log(shader, self.GetShaderInfoLog)
		}
		self.AttachShader(program, shader)
	}
	self.LinkProgram(program)
	linked: i32
	self.GetProgramiv(program, gl.LINK_STATUS, &linked)
	if linked == 0 {
		failure = info_log(program, self.GetProgramInfoLog)
		self.DeleteProgram(program)
		return 0, failure
	}
	return program, ""
}
