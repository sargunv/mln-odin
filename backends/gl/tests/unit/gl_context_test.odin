#+test
#+private
package mln_backends_gl_tests_unit

// An OpenGL context without a window, of the EGL library that the system has.

import "core:dynlib"
import "core:fmt"
import "core:log"
import "core:os"
import "core:reflect"
import "core:strings"
import "core:testing"
import gl "vendor:OpenGL"

// The API of a context.
Api :: enum {
	// OpenGL ES 3.0 or later.
	Gles,
	// Desktop OpenGL 3.3 or later, of its core profile.
	Gl,
}

// EGL's functions, `egl<field>` of its library.
@(private = "file")
Egl :: struct {
	GetProcAddress: proc "c" (name: cstring) -> rawptr,
	GetDisplay:     proc "c" (native: rawptr) -> rawptr,
	Initialize:     proc "c" (display: rawptr, major, minor: ^i32) -> b32,
	BindAPI:        proc "c" (api: u32) -> b32,
	ChooseConfig:   proc "c" (display: rawptr, attributes: [^]i32, configs: ^rawptr, size: i32, count: ^i32) -> b32,
	CreateContext:  proc "c" (display, config, share: rawptr, attributes: [^]i32) -> rawptr,
	MakeCurrent:    proc "c" (display, draw, read, handle: rawptr) -> b32,
	DestroyContext: proc "c" (display, handle: rawptr) -> b32,
	GetError:       proc "c" () -> i32,
	QueryString:    proc "c" (display: rawptr, name: i32) -> cstring,
}

@(private = "file")
Get_Platform_Display_Proc :: #type proc "c" (platform: u32, native: rawptr, attributes: [^]int) -> rawptr

@(private = "file")
EGL_NONE :: 0x3038
@(private = "file")
EGL_EXTENSIONS :: 0x3055
@(private = "file")
EGL_PLATFORM_SURFACELESS_MESA :: 0x31DD

// GL's functions that the tests call, `gl<field>`.
Gl_Functions :: struct {
	AttachShader:              proc "c" (program, shader: u32),
	CompileShader:             proc "c" (shader: u32),
	CreateProgram:             proc "c" () -> u32,
	CreateShader:              proc "c" (stage: u32) -> u32,
	DeleteProgram:             proc "c" (program: u32),
	DeleteShader:              proc "c" (shader: u32),
	GetActiveUniformBlockName: proc "c" (program, index: u32, size: i32, length: ^i32, name: [^]u8),
	GetActiveUniformBlockiv:   proc "c" (program, index, parameter: u32, value: ^i32),
	GetAttribLocation:         proc "c" (program: u32, name: cstring) -> i32,
	GetError:                  proc "c" () -> u32,
	GetIntegerv:               proc "c" (parameter: u32, value: ^i32),
	GetProgramInfoLog:         proc "c" (program: u32, size: i32, length: ^i32, text: [^]u8),
	GetProgramiv:              proc "c" (program, parameter: u32, value: ^i32),
	GetShaderInfoLog:          proc "c" (shader: u32, size: i32, length: ^i32, text: [^]u8),
	GetShaderiv:               proc "c" (shader, parameter: u32, value: ^i32),
	GetString:                 proc "c" (name: u32) -> cstring,
	GetUniformLocation:        proc "c" (program: u32, name: cstring) -> i32,
	LinkProgram:               proc "c" (program: u32),
	ShaderSource:              proc "c" (shader: u32, count: i32, texts: [^]cstring, lengths: [^]i32),
}

// A context, current on the thread that made it.
Gl_Context :: struct {
	using functions:         Gl_Functions,
	api:                     Api,
	// GL's `UNIFORM_BUFFER_OFFSET_ALIGNMENT`.
	buffer_offset_alignment: int,
	egl:                     Egl,
	display:                 rawptr,
	handle:                  rawptr,
}

// A context of `api`, or not `ok` where a test ends early: where there is no EGL to
// make one with, as on macOS, the test is skipped, unless `MLN_RENDER_BACKEND` asks
// for this backend with this API (`gl` for OpenGL ES, `gl-desktop` for desktop
// OpenGL). Free it with `headless_context_destroy`.
headless_context :: proc(t: ^testing.T, api: Api, loc := #caller_location) -> (gl_context: Gl_Context, ok: bool) {
	failure: string
	gl_context, failure = context_make(api)
	if failure == "" {
		renderer, version := gl_context.GetString(gl.RENDERER), gl_context.GetString(gl.VERSION)
		log.infof("GL_RENDERER: %s, GL_VERSION: %s", renderer, version, location = loc)
		return gl_context, true
	}
	knob := "gl" if api == .Gles else "gl-desktop"
	if strings.equal_fold(os.get_env("MLN_RENDER_BACKEND", context.temp_allocator), knob) {
		testing.expect(t, false, failure, loc = loc)
	} else {
		log.infof("skipped: %s", failure, location = loc)
	}
	return {}, false
}

// Makes a context and makes it current on this thread, or says why it can't. In
// temp memory.
@(private = "file")
context_make :: proc(api: Api) -> (made: Gl_Context, failure: string) {
	when ODIN_OS == .Darwin {
		NAME :: "libEGL.dylib"
	} else when ODIN_OS == .Windows {
		NAME :: "libEGL.dll"
	} else {
		NAME :: "libEGL.so.1"
	}
	library, loaded := dynlib.load_library(NAME)
	if !loaded {
		return {}, fmt.tprintf("no EGL library: %s", dynlib.last_error())
	}
	made.api = api
	egl := &made.egl
	missing := functions_fill(egl, "egl", library, proc(library: rawptr, name: cstring) -> rawptr {
		address, _ := dynlib.symbol_address(dynlib.Library(library), string(name))
		return address
	})
	if missing != "" {
		return {}, fmt.tprintf("EGL has no %s", missing)
	}
	get_platform_display := Get_Platform_Display_Proc(egl.GetProcAddress("eglGetPlatformDisplay"))
	extensions := string(egl.QueryString(nil, EGL_EXTENSIONS))
	if get_platform_display != nil && strings.contains(extensions, "EGL_MESA_platform_surfaceless") {
		made.display = get_platform_display(EGL_PLATFORM_SURFACELESS_MESA, nil, nil)
	} else {
		made.display = egl.GetDisplay(nil)
	}
	major, minor: i32
	if made.display == nil || !egl.Initialize(made.display, &major, &minor) {
		return {}, fmt.tprintf("no EGL display: %x", egl.GetError())
	}
	OPENGL_ES_API, OPENGL_API :: 0x30A0, 0x30A2
	SURFACE_TYPE, PBUFFER_BIT :: 0x3033, 0x0001
	RENDERABLE_TYPE, OPENGL_ES3_BIT, OPENGL_BIT :: 0x3040, 0x0040, 0x0008
	MAJOR_VERSION, MINOR_VERSION, PROFILE_MASK, CORE_PROFILE_BIT :: 0x3098, 0x30FB, 0x30FD, 0x0001
	renderable: i32 = OPENGL_ES3_BIT if api == .Gles else OPENGL_BIT
	config_attributes := [?]i32{SURFACE_TYPE, PBUFFER_BIT, RENDERABLE_TYPE, renderable, EGL_NONE}
	context_attributes := [?]i32{MAJOR_VERSION, 3, MINOR_VERSION, 0, EGL_NONE, 0, 0}
	if api == .Gl {
		context_attributes = {MAJOR_VERSION, 3, MINOR_VERSION, 3, PROFILE_MASK, CORE_PROFILE_BIT, EGL_NONE}
	}
	config: rawptr
	count: i32
	if !egl.BindAPI(OPENGL_ES_API if api == .Gles else OPENGL_API) ||
	   !egl.ChooseConfig(made.display, raw_data(config_attributes[:]), &config, 1, &count) ||
	   count == 0 {
		return {}, fmt.tprintf("no EGL config: %x", egl.GetError())
	}
	made.handle = egl.CreateContext(made.display, config, nil, raw_data(context_attributes[:]))
	if made.handle == nil {
		return {}, fmt.tprintf("no context: %x", egl.GetError())
	}
	if !egl.MakeCurrent(made.display, nil, nil, made.handle) {
		failure = fmt.tprintf("the context isn't current: %x", egl.GetError())
		egl.DestroyContext(made.display, made.handle)
		return {}, failure
	}
	get_proc_address := rawptr(egl.GetProcAddress)
	missing = functions_fill(&made.functions, "gl", get_proc_address, proc(get: rawptr, name: cstring) -> rawptr {
		return (proc "c" (name: cstring) -> rawptr)(get)(name)
	})
	if missing != "" {
		headless_context_destroy(&made)
		return {}, fmt.tprintf("GL has no %s", missing)
	}
	alignment: i32
	made.GetIntegerv(gl.UNIFORM_BUFFER_OFFSET_ALIGNMENT, &alignment)
	made.buffer_offset_alignment = int(alignment)
	return made, ""
}

// Fills each field of `table`, a struct of procedures, with what `find` gives for
// its name after `prefix`. Returns the first name that it finds none for, or "", in
// temp memory.
@(private = "file")
functions_fill :: proc(
	table: ^$T,
	prefix: string,
	source: $S,
	find: proc(source: rawptr, name: cstring) -> rawptr,
) -> string {
	for field in reflect.struct_fields_zipped(T) {
		name := fmt.ctprintf("%s%s", prefix, field.name)
		address := find(rawptr(source), name)
		if address == nil {
			return string(name)
		}
		(^rawptr)(uintptr(table) + field.offset)^ = address
	}
	return ""
}

// Links a program of the texts of its stages, or gives the log of the stage that
// doesn't compile or of the link, in temp memory. Free it with `DeleteProgram`.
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

// Unbinds and destroys the context. The display and the library stay for the
// process: other tests' contexts are of them too.
headless_context_destroy :: proc(self: ^Gl_Context) {
	self.egl.MakeCurrent(self.display, nil, nil, nil)
	self.egl.DestroyContext(self.display, self.handle)
	self^ = {}
}
