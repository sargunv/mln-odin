package mln_backends_gl// lint: os-token (WebGL2 is a browser's)

// The WebGL2 contexts of a browser, each of a canvas, which a `Gl_Context` calls through
// webgl2.js. A context is always current in the browser: making it current here has
// webgl2.js call it.
//
// The backends on one canvas, one for each session that presents to it, take turns in its
// context, so one that finds that another had the context since has lost the GL state that
// it cached.

import "base:runtime"

import mln_gfx "mln:gfx"
import web "mln:sys/web"

foreign import mln_webgl2 "mln_webgl2"

// What webgl2.js gives the module besides the GL functions. A `webgl2` is a
// `WebGL2RenderingContext`, and a `context_` webgl2.js's own `Context` of one. An `Object`
// that a function returns is the caller's.
@(private, default_calling_convention = "contextless")
foreign mln_webgl2 {
	// Copies the text that the last call left, whose size it returned.
	text_take :: proc(output: [^]u8) ---

	// A new `OffscreenCanvas` of one pixel.
	canvas_create :: proc() -> web.Object ---
	canvas_is :: proc(value: web.Object) -> b32 ---
	canvas_resize :: proc(canvas: web.Object, width, height: u32) ---
	// Has `mln_js_webgl2_restored` called with `waiting` once the browser restores the
	// context that `webgl2_open` made on the canvas. False where that context isn't lost, or
	// there is none.
	canvas_restored_wait :: proc(canvas: web.Object, waiting: rawptr) -> b32 ---

	// The WebGL2 context of the canvas, made for a `Power_Preference` with depth and stencil
	// and without antialiasing unless the canvas has one. The zero value where the browser makes none:
	// with a text left of the size in `error` where it says why.
	webgl2_open :: proc(canvas: web.Object, preference: i32, error: ^i32) -> web.Object ---
	webgl2_is :: proc(value: web.Object) -> b32 ---
	webgl2_is_lost :: proc(webgl2: web.Object) -> b32 ---
	webgl2_has_canvas :: proc(webgl2, canvas: web.Object) -> b32 ---
	webgl2_drawing_info :: proc(webgl2: web.Object, info: ^Drawing_Info) ---
	webgl2_drawing_buffer_size :: proc(webgl2: web.Object, size: ^[2]u32) ---
	// Has each backend find that something else had the context.
	webgl2_forget_user :: proc(webgl2: web.Object) ---
	// A `WebGLTexture` with storage for RGBA8 texels. The zero value past the greatest size,
	// or with `error` the GL error where the browser makes none.
	webgl2_texture_create :: proc(webgl2: web.Object, width, height: u32, error: ^u32) -> web.Object ---
	// Deletes the texture and lets go of its number.
	webgl2_texture_delete :: proc(webgl2, texture: web.Object) ---

	context_create :: proc(webgl2: web.Object, is_hosts: b32) -> web.Object ---
	// Lets go of the context, and with `lose` has the browser free it.
	context_destroy :: proc(context_: web.Object, lose: b32) ---
	context_is_lost :: proc(context_: web.Object) -> b32 ---
	// Has the GL functions call the context. True where something else had it since.
	context_make_current :: proc(context_: web.Object) -> b32 ---

	// The rest are of the context made current.

	// Whether the canvas's drawing buffer has alpha.
	context_has_alpha :: proc() -> b32 ---
	// A number of the context's for a host's `WebGLTexture`, which `glDeleteTextures`
	// forgets.
	texture_import :: proc(texture: web.Object) -> u32 ---
	// The WebGL object of a number, such as a `WebGLFramebuffer`.
	object_of :: proc(name: u32) -> web.Object ---
	// `bufferData` of a `Uint8Array`, which isn't empty.
	buffer_fill :: proc(target: u32, array: web.Object, usage: u32) ---
	// `bufferSubData` of a `Uint8Array`.
	buffer_write :: proc(target: u32, offset: i32, array: web.Object) ---
	bitmap_size :: proc(bitmap: web.Object, size: ^[2]u32) ---
	// `texSubImage2D` of an `ImageBitmap` into the texture bound, its texels as they are.
	texture_write_bitmap :: proc(x, y, format, type: u32, bitmap: web.Object) ---
}

// What webgl2.js's `webgl2_drawing_info` says of a context, in its order.
@(private)
Drawing_Info :: struct {
	// The largest drawing buffer, within the largest texture and viewport.
	max_width, max_height: u32,
	// Whether the browser keeps the drawing buffer, with its depth and stencil, from one
	// frame to the next.
	preserves:             b32,
}

// The text of `size` that the last call left, in temp memory.
@(private)
take_text :: proc(size: i32) -> string {
	text := make([]u8, int(size), context.temp_allocator)
	text_take(raw_data(text))
	return string(text)
}

// Whose the WebGL2 context of a `Web_Context` is.
@(private)
Web_Context_Kind :: enum {
	// A canvas's, which has it for as long as it lasts, after the backends on it are gone
	// too.
	Canvas,
	// That of a canvas of the backend's own, which nothing shows. The browser keeps only so
	// many contexts, so it frees this one with the backend.
	Offscreen,
	// A host's, which draws on it between the backend's uses.
	Host,
}

@(private)
Web_Context :: struct {
	platform_context: Platform_Context,
	kind:             Web_Context_Kind,
	// The `WebGL2RenderingContext`.
	webgl2:           web.Object, // Owned.
	// webgl2.js's `Context`.
	context_:         web.Object, // Owned.
	// Whether something else had the context since the last `take_state_lost`.
	state_lost:       bool,
	allocator:        runtime.Allocator,
}

@(private = "file", rodata)
web_context_vtable := Platform_Context_VTable {
	make_current    = web_context_make_current,
	done_current    = web_context_done_current,
	take_state_lost = web_context_take_state_lost,
	destroy         = web_context_destroy,
}

@(private = "file", rodata)
host_web_context_vtable := Platform_Context_VTable {
	make_current     = web_context_make_current,
	done_current     = web_context_done_current,
	take_state_lost  = web_context_take_state_lost,
	shared_with_host = true,
	destroy          = web_context_destroy,
}

// The functions of `webgl2`, and the context for a `Gl_Context` to call them on. Takes
// ownership of `webgl2`. Returns memory from `allocator`; free it with
// `platform_context_destroy`.
//
// Fails with `Error_Kind.Failed` for a lost context, whose parameters a backend can't read.
@(private)
@(require_results)
web_context_create :: proc(
	webgl2: web.Object,
	kind: Web_Context_Kind,
	allocator := context.allocator,
) -> (
	gl: Gl,
	platform_: ^Platform_Context,
	err: mln_gfx.Error,
) {
	if webgl2_is_lost(webgl2) {
		webgl2 := webgl2
		web.object_destroy(&webgl2)
		return {}, nil, mln_gfx.error_failed("the WebGL2 context is lost")
	}
	commands_open()
	self := new(Web_Context, allocator)
	self^ = {
		platform_context = {vtable = &host_web_context_vtable if kind == .Host else &web_context_vtable},
		kind = kind,
		webgl2 = webgl2,
		context_ = context_create(webgl2, kind == .Host),
		allocator = allocator,
	}
	return webgl2_functions, &self.platform_context, nil
}

// The WebGL2 context of `canvas`, which the canvas makes unless it has one, on the GPU that
// `preference` asks the browser for: its colors premultiplied by their alpha, as the map
// draws them, with a depth and a stencil buffer and no antialiasing. Free it with
// `web.object_destroy`.
//
// Fails with `Error_Kind.Unsupported` where the browser makes none, and with
// `Error_Kind.Failed` where it throws.
@(private)
@(require_results)
webgl2_of_canvas :: proc(
	canvas: web.Object,
	preference: mln_gfx.Power_Preference,
) -> (
	webgl2: web.Object,
	err: mln_gfx.Error,
) {
	error: i32
	webgl2 = webgl2_open(canvas, i32(preference), &error)
	if error != 0 {
		return {}, mln_gfx.error_failedf("making a WebGL2 context: %s", take_text(error))
	}
	if webgl2 == {} {
		return {}, mln_gfx.error_unsupported("the canvas has no WebGL2 context")
	}
	return webgl2, nil
}

// Whether the browser lost the context since `web_context_create`: its GL objects are gone,
// even once the browser restores the context.
@(private)
@(require_results)
web_context_is_lost :: proc(platform_: ^Platform_Context) -> bool {
	return bool(context_is_lost(container_of(platform_, Web_Context, "platform_context").context_))
}

// The `WebGL2RenderingContext`, after the calls so far. Borrowed: valid while the context
// lives.
@(private)
@(require_results)
web_context_webgl2 :: proc(platform_: ^Platform_Context) -> web.Object {
	run_commands()
	return container_of(platform_, Web_Context, "platform_context").webgl2
}

@(private = "file")
web_context_make_current :: proc(platform_: ^Platform_Context) {
	self := container_of(platform_, Web_Context, "platform_context")
	self.state_lost ||= bool(context_make_current(self.context_))
}

@(private = "file")
web_context_done_current :: proc(platform_: ^Platform_Context) {
	run_commands()
}

@(private = "file")
web_context_take_state_lost :: proc(platform_: ^Platform_Context) -> bool {
	self := container_of(platform_, Web_Context, "platform_context")
	lost := self.state_lost
	self.state_lost = false
	return lost
}

@(private = "file")
web_context_destroy :: proc(platform_: ^Platform_Context) {
	self := container_of(platform_, Web_Context, "platform_context")
	context_destroy(self.context_, self.kind == .Offscreen)
	web.object_destroy(&self.webgl2)
	free(self, self.allocator)
}
