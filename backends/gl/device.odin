#+build !js
package mln_backends_gl

// The share group that GL renderers render in: an EGL display and a root context that
// each renderer's context shares its objects with. GL contexts are current on one
// thread at a time, so each renderer has a context of its own in the group, on its own
// thread. The root is the library's, which is never current, or the host's.
//
// A library device can instead have one context, which its renderers take turns in:
// each renderer waits for the turn, makes the context current on its own thread for one
// stretch of work, and hands it back released. GL objects that a context doesn't share
// (vertex arrays, framebuffers) are then in the one context too, each renderer's own, so
// they stay valid between its turns. What the context last had bound is the previous
// renderer's, so a renderer forgets its cached GL state when another one had the context
// since its last turn (`platform_context_take_state_lost`).
//
// Every context, and every turn in a single one, gives the thread back the context it had
// current when it is done: a host's thread that services a caller-driven session may have
// its own context current.
//
// The library's display is Mesa's surfaceless platform where the library has it, so that
// no window system is needed; elsewhere it is the default display. A host's group is on
// the host's display and config.
//
// EGL binds a client API to each thread, and makes and releases the current context of the
// bound one, so a context binds its API around its use and puts back the thread's after.

import "base:runtime"
import "core:fmt"
import "core:sync"
import mln_gfx "mln:gfx"
import "mln:support"

// The OpenGL API that a device's contexts render with.
Api :: enum {
	// OpenGL ES 3.0 or later.
	Gles,
	// Desktop OpenGL 3.3 or later, of the core profile where the library makes the
	// context.
	Gl,
}

// How the library makes a device.
Device_Options :: struct {
	// The API that the device's contexts render with. Only Linux's and FreeBSD's EGL
	// renders desktop OpenGL.
	api:            Api,
	// Whether the device's renderers take turns in one context instead of having one
	// each.
	single_context: bool,
}

// Whether this platform's EGL may render desktop OpenGL: Android's renders OpenGL ES
// only.
@(private = "file")
DESKTOP_GL_PLATFORM :: (ODIN_OS == .Linux || ODIN_OS == .FreeBSD) && ODIN_PLATFORM_SUBTARGET != .Android

@(private = "file", rodata)
egl_apis := [Api]u32 {
	.Gles = EGL_OPENGL_ES_API,
	.Gl   = EGL_OPENGL_API,
}

@(private = "file", rodata)
renderable_bits := [Api]i32 {
	.Gles = EGL_OPENGL_ES3_BIT,
	.Gl   = EGL_OPENGL_BIT,
}

// The names of the APIs in `EGL_CLIENT_APIS`.
@(private = "file", rodata)
client_api_names := [Api]string {
	.Gles = "OpenGL_ES",
	.Gl   = "OpenGL",
}

@(private = "file", rodata)
api_names := [Api]string {
	.Gles = "OpenGL ES 3",
	.Gl   = "desktop OpenGL",
}

// The attributes of the library's contexts: OpenGL ES 3.0, or the core profile of OpenGL
// 3.3, which EGL makes the latest compatible version of.
@(private = "file", rodata)
context_attributes := [Api][7]i32 {
	.Gles = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE, EGL_NONE, EGL_NONE, EGL_NONE, EGL_NONE},
	.Gl   = {
		EGL_CONTEXT_MAJOR_VERSION,
		3,
		EGL_CONTEXT_MINOR_VERSION,
		3,
		EGL_CONTEXT_OPENGL_PROFILE_MASK,
		EGL_CONTEXT_OPENGL_CORE_PROFILE_BIT,
		EGL_NONE,
	},
}

@(private = "file")
log_error :: proc(message, error: string) {
	support.log_event(.Error, LOG_TARGET_GRAPHICS_BACKEND, message, {"error", error})
}

// Binds `api` on the thread, and returns the one that was bound, for `api_restore`.
@(private = "file")
api_bind :: proc(egl: ^Egl, api: Api) -> (previous: u32, ok: bool) {
	previous = egl.QueryAPI()
	return previous, previous == egl_apis[api] || bool(egl.BindAPI(egl_apis[api]))
}

// Binds the thread's API of before `api_bind` again.
@(private = "file")
api_restore :: proc(egl: ^Egl, api: Api, previous: u32) {
	if previous != egl_apis[api] && !egl.BindAPI(previous) {
		log_error("Error setting the EGL rendering API back", egl_error_text(egl.GetError()))
	}
}

// A context of `api` on `config` with `attributes`, sharing objects with `share` unless
// it is nil. The error is in temp memory.
@(private = "file")
context_create :: proc(
	egl: ^Egl,
	display: Egl_Display,
	config: Egl_Config,
	share: Egl_Handle,
	api: Api,
	attributes: [^]i32,
) -> (
	handle: Egl_Handle,
	err: Maybe(string),
) {
	previous, bound := api_bind(egl, api)
	if !bound {
		return nil, egl_error(egl, "Error setting the EGL rendering API")
	}
	defer api_restore(egl, api, previous)
	handle = egl.CreateContext(display, config, share, attributes)
	if handle == nil {
		return nil, egl_error(egl, "Error creating the EGL context object")
	}
	return handle, nil
}

// A 1x1 pbuffer of `config`, for a context to be current on. The error is in temp memory.
@(private = "file")
pbuffer_create :: proc(
	egl: ^Egl,
	display: Egl_Display,
	config: Egl_Config,
) -> (
	surface: Egl_Surface,
	err: Maybe(string),
) {
	attributes := [?]i32{EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE}
	surface = egl.CreatePbufferSurface(display, config, raw_data(attributes[:]))
	if surface == nil {
		return nil, egl_error(egl, "Could not create surface")
	}
	return surface, nil
}

@(private = "file")
context_free :: proc(egl: ^Egl, display: Egl_Display, handle: Egl_Handle) {
	if !egl.DestroyContext(display, handle) {
		log_error("Failed to destroy EGL context", egl_error_text(egl.GetError()))
	}
}

@(private = "file")
surface_free :: proc(egl: ^Egl, display: Egl_Display, surface: Egl_Surface) {
	if surface != nil && !egl.DestroySurface(display, surface) {
		log_error("Failed to destroy EGL surface", egl_error_text(egl.GetError()))
	}
}

// The EGL library and its display, which every library device of the process shares. The
// display stays initialized.
@(private = "file")
Library_Display :: struct {
	egl:      ^Egl, // Borrowed: valid for the life of the process.
	display:  Egl_Display,
	// The EGL platform it is on, as a device's log record gives it.
	platform: string,
}

@(private = "file")
library_display: struct {
	mutex:   sync.Mutex,
	display: Maybe(Library_Display), // guarded by mutex; once set, it stays
}

@(private = "file")
library_display_get :: proc() -> (display: Library_Display, err: Maybe(string)) {
	sync.mutex_guard(&library_display.mutex)
	if opened, is_open := library_display.display.?; is_open {
		return opened, nil
	}
	display.egl = egl_library() or_return
	egl := display.egl
	if egl.GetPlatformDisplay != nil &&
	   has_name(egl_string(egl, nil, EGL_EXTENSIONS), "EGL_MESA_platform_surfaceless") {
		attributes := [?]int{EGL_NONE}
		display.display = egl.GetPlatformDisplay(EGL_PLATFORM_SURFACELESS_MESA, nil, raw_data(attributes[:]))
		display.platform = "surfaceless"
	}
	if display.display == nil {
		display.display, display.platform = egl.GetDisplay(nil), "default"
	}
	if display.display == nil {
		return {}, "Failed to obtain a valid EGL display."
	}
	major, minor: i32
	if !egl.Initialize(display.display, &major, &minor) {
		return {}, egl_error(egl, "eglInitialize() failed")
	}
	library_display.display = display
	return display, nil
}

// The display's config of `api`, or why it has none, in temp memory.
@(private = "file")
library_display_config :: proc(self: Library_Display, api: Api) -> (config: Egl_Config, err: Maybe(string)) {
	egl, display := self.egl, self.display
	if api == .Gl && !DESKTOP_GL_PLATFORM {
		return nil, "this platform's EGL renders OpenGL ES only, not desktop OpenGL"
	}
	if !has_name(egl_string(egl, display, EGL_CLIENT_APIS), client_api_names[api]) {
		return nil, fmt.tprintf("the EGL display renders no %s", api_names[api])
	}
	// EGL 1.5, or its extension, has the context attributes of a version and a profile.
	if api == .Gl &&
	   egl.GetPlatformDisplay == nil &&
	   !has_name(egl_string(egl, display, EGL_EXTENSIONS), "EGL_KHR_create_context") {
		return nil, "the EGL display makes no core profile context: it lacks EGL_KHR_create_context"
	}
	// Any pixel format serves: all rendering is to framebuffer objects.
	attributes := [?]i32 {
		EGL_RENDERABLE_TYPE,
		renderable_bits[api],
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
		EGL_NONE,
	}
	count: i32
	if !egl.ChooseConfig(display, raw_data(attributes[:]), &config, 1, &count) {
		return nil, egl_error(egl, "Failed to choose an EGL config")
	}
	if count == 0 {
		return nil, fmt.tprintf("Failed to choose an EGL config of %s.", api_names[api])
	}
	return config, nil
}

// The context that was current on a thread before a renderer's; the zero value for none.
@(private = "file")
Previous :: struct {
	display:    Egl_Display,
	draw, read: Egl_Surface,
	handle:     Egl_Handle,
	// The thread's client API.
	api:        u32,
}

// Makes `handle` current on the thread, with its API bound. Returns what the thread had
// before, for `context_release`.
@(private = "file")
context_acquire :: proc(
	egl: ^Egl,
	display: Egl_Display,
	surface: Egl_Surface,
	handle: Egl_Handle,
	api: Api,
) -> (
	previous: Previous,
) {
	// Asked before the API changes, since EGL answers for the bound one.
	if current := egl.GetCurrentContext(); current != nil && current != handle {
		previous = {
			display = egl.GetCurrentDisplay(),
			draw    = egl.GetCurrentSurface(EGL_DRAW),
			read    = egl.GetCurrentSurface(EGL_READ),
			handle  = current,
		}
	}
	bound: bool
	previous.api, bound = api_bind(egl, api)
	if !bound {
		log_error("Error setting the EGL rendering API", egl_error_text(egl.GetError()))
	}
	if !egl.MakeCurrent(display, surface, surface, handle) {
		log_error("Switching OpenGL context failed", egl_error_text(egl.GetError()))
	}
	return previous
}

// Makes `previous` current on the thread again, or without one releases the context
// current on `display`.
@(private = "file")
context_release :: proc(egl: ^Egl, display: Egl_Display, api: Api, previous: Previous) {
	on := previous.display if previous.handle != nil else display
	if !egl.MakeCurrent(on, previous.draw, previous.read, previous.handle) {
		log_error("Removing OpenGL context failed", egl_error_text(egl.GetError()))
	}
	api_restore(egl, api, previous.api)
}

// The share group of a device: a display and config, and the root context that each
// renderer's shares its objects with, the library's or the host's. It is never made
// current.
@(private = "file")
Share_Group :: struct {
	egl:              ^Egl, // Borrowed: valid for the life of the process.
	display:          Egl_Display,
	config:           Egl_Config,
	api:              Api,
	root:             Egl_Handle, // Owned by the library's device; Borrowed from a host.
	host:             bool,
	// Whether a context is made current without a surface, where a host's config has no
	// pbuffers.
	surfaceless:      bool,
	// The host's `eglGetProcAddress`; nil for the library's.
	get_proc_address: proc "c" (name: cstring) -> rawptr,
}

// The one context of a device whose renderers take turns in it, and the pbuffer that it
// is current on.
@(private = "file")
Single_Context :: struct {
	handle:   Egl_Handle, // Owned; nil for a device whose renderers have a context each.
	surface:  Egl_Surface, // Owned.
	mutex:    sync.Mutex,
	free:     sync.Cond,
	// The thread that has the context current, where `depth` isn't 0.
	holder:   int, // guarded by mutex
	// How many stretches of work on the holder's thread have it, nested.
	depth:    int, // guarded by mutex
	// The renderer that last had the turn, or 0 for none known.
	last:     u64, // guarded by mutex
	// What the holder's thread had before the turn.
	previous: Previous, // guarded by mutex
	// The last renderer's number. They are numbered, not known by address, since a new one
	// can take a dropped one's.
	users:    u64, // atomic
}

// What the clones of a device share. Crosses threads.
@(private)
Device_Shared :: struct {
	using arc: support.Arc,
	group:     Share_Group,
	single:    Single_Context,
	// Textures that nothing refers to any more, to be deleted on any context of the
	// share group.
	retired:   struct {
		mutex:    sync.Mutex,
		textures: [dynamic]u32, // Owned. guarded by mutex
	},
	// What renders into the display's shared images, found once, when first asked.
	exports:   struct {
		mutex:    sync.Mutex,
		probed:   bool, // guarded by mutex
		// nil where nothing does.
		exporter: Maybe(Exporter), // Owned. guarded by mutex; once probed, it stays
	},
}

// A GL share group that renderers on any thread render in: the library's, or the host's,
// or the one context that the library's renderers take turns in. `device_clone` makes
// another reference to it; free each with `device_destroy`. Crosses threads.
Device :: struct {
	shared: ^Device_Shared, // Strong.
}

@(private = "file")
device_of :: proc(
	group: Share_Group,
	handle: Egl_Handle,
	surface: Egl_Surface,
	allocator: runtime.Allocator,
) -> Device {
	shared := Device_Shared {
		group = group,
		single = {handle = handle, surface = surface},
	}
	// Any thread may retire a texture.
	shared.retired.textures = make([dynamic]u32, support.process_allocator())
	return {shared = support.arc_create(shared, device_shared_destroy, allocator)}
}

@(private = "file")
device_shared_destroy :: proc(self: ^Device_Shared) {
	group := &self.group
	if exporter, exports := &self.exports.exporter.?; exports {
		exporter_destroy(exporter)
	}
	// Each renderer holds the device, so none has a context or a turn any more.
	surface_free(group.egl, group.display, self.single.surface)
	if self.single.handle != nil {
		context_free(group.egl, group.display, self.single.handle)
	}
	if !group.host && group.root != nil {
		context_free(group.egl, group.display, group.root)
	}
	delete(self.retired.textures)
}

// The library's device on EGL's display: a share group of contexts of `options.api`, or
// one such context. It logs the platform it is on.
//
// Fails with `Error_Kind.Unsupported` when there is no EGL, or no display or config of the
// API for it, and with `Error_Kind.Failed` when EGL makes no context. Returns memory from
// `allocator`; free it with `device_destroy`.
@(require_results)
device_make :: proc(options: Device_Options, allocator := context.allocator) -> (device: Device, err: mln_gfx.Error) {
	display, no_display := library_display_get()
	if message, failed := no_display.?; failed {
		return {}, mln_gfx.error_unsupported(message)
	}
	config, no_config := library_display_config(display, options.api)
	if message, failed := no_config.?; failed {
		return {}, mln_gfx.error_unsupported(message)
	}
	group := Share_Group {
		egl     = display.egl,
		display = display.display,
		config  = config,
		api     = options.api,
	}
	attributes := raw_data(context_attributes[options.api][:])
	handle, failure := context_create(group.egl, group.display, config, nil, options.api, attributes)
	if message, failed := failure.?; failed {
		return {}, mln_gfx.error_failed(message)
	}
	if options.single_context {
		surface: Egl_Surface
		surface, failure = pbuffer_create(group.egl, group.display, config)
		if message, failed := failure.?; failed {
			context_free(group.egl, group.display, handle)
			return {}, mln_gfx.error_failed(message)
		}
		device = device_of(group, handle, surface, allocator)
	} else {
		group.root = handle
		device = device_of(group, nil, nil, allocator)
	}
	support.log_event(.Info, LOG_TARGET_RENDER, "graphics device uses an EGL platform", {"platform", display.platform})
	return device, nil
}

// The host's share group, whose root is `handle`, of `config` on `display`: each
// renderer's context shares its objects with it, and renders with its API.
// `get_proc_address`, the host's `eglGetProcAddress` or nil, says which EGL library the
// handles are of and gives the functions of OpenGL.
//
// The three are an initialized `EGLDisplay`, an `EGLConfig` of it and an `EGLContext` of it
// on that config. They, and `get_proc_address`, outlive the device and its renderers.
//
// Fails with `Error_Kind.Unsupported` without EGL, or for a context of an API that the
// renderers don't draw with: OpenGL ES 3 or later, or desktop OpenGL where the platform's
// EGL renders it. Fails with `Error_Kind.Failed` when EGL can't answer for the context.
// Returns memory from `allocator`; free it with `device_destroy`.
@(require_results)
device_from_raw :: proc(
	display: Egl_Display,
	config: Egl_Config,
	handle: Egl_Handle,
	get_proc_address: rawptr = nil,
	allocator := context.allocator,
) -> (
	device: Device,
	err: mln_gfx.Error,
) {
	egl, no_egl := egl_from_proc_address(get_proc_address)
	if message, failed := no_egl.?; failed {
		return {}, mln_gfx.error_unsupported(message)
	}
	client_type, client_version, surface_types: i32
	if !egl.QueryContext(display, handle, EGL_CONTEXT_CLIENT_TYPE, &client_type) {
		return {}, mln_gfx.error_failed(egl_error(egl, "The host's EGL context can't be queried"))
	}
	if !egl.QueryContext(display, handle, EGL_CONTEXT_CLIENT_VERSION, &client_version) {
		client_version = 0
	}
	api: Api
	switch {
	case client_type == EGL_OPENGL_API && DESKTOP_GL_PLATFORM:
		// EGL tells no desktop context's version: a renderer's context checks for 3.3 once
		// it is current.
		api = .Gl
	case client_type == EGL_OPENGL_ES_API && client_version >= 3:
		api = .Gles
	case:
		desktop := " or desktop OpenGL" if DESKTOP_GL_PLATFORM else ""
		return {}, mln_gfx.error_unsupportedf("the library's OpenGL renderers share objects with OpenGL ES 3%s contexts only", desktop)
	}
	pbuffers :=
		egl.GetConfigAttrib(display, config, EGL_SURFACE_TYPE, &surface_types) && surface_types & EGL_PBUFFER_BIT != 0
	extensions := egl_string(egl, display, EGL_EXTENSIONS)
	group := Share_Group {
		egl              = egl,
		display          = display,
		config           = config,
		api              = api,
		root             = handle,
		host             = true,
		surfaceless      = !pbuffers && has_name(extensions, "EGL_KHR_surfaceless_context"),
		get_proc_address = auto_cast get_proc_address,
	}
	return device_of(group, nil, nil, allocator), nil
}

// Another reference to the same device. Free it with `device_destroy`.
@(require_results)
device_clone :: proc(self: ^Device) -> Device {
	return {shared = support.arc_clone(self.shared)}
}

device_destroy :: proc(self: ^Device) {
	support.arc_release(self.shared)
	self^ = {}
}

// Whether the group's root is the host's context.
@(require_results)
device_is_host :: proc(self: ^Device) -> bool {
	return self.shared.group.host
}

// The EGL library and the display of the group. Borrowed: valid while the device lives.
@(private)
@(require_results)
device_display :: proc(self: ^Device) -> (egl: ^Egl, display: Egl_Display) {
	return self.shared.group.egl, self.shared.group.display
}

// What renders into the display's shared images, or nil where nothing does. Borrowed: valid
// while the device lives.
@(private)
@(require_results)
device_exporter :: proc(self: ^Device) -> ^Exporter {
	exports := &self.shared.exports
	sync.mutex_guard(&exports.mutex)
	if !exports.probed {
		exports.probed = true
		if exporter, probed := exporter_probe(device_display(self)); probed {
			exports.exporter = exporter
		}
	}
	exporter, _ := &exports.exporter.?
	return exporter
}

// Has the next context of the share group that is current delete `texture`.
@(private)
device_retire_texture :: proc(self: ^Device, texture: u32) {
	retired := &self.shared.retired
	sync.mutex_guard(&retired.mutex)
	append(&retired.textures, texture)
}

// Deletes the retired textures. `gl`'s context is current, and of the share group. A zero
// device has none.
@(private)
device_drain_retired_textures :: proc(self: ^Device, gl: ^Gl) {
	if self.shared == nil {
		return
	}
	retired := &self.shared.retired
	sync.mutex_guard(&retired.mutex)
	if len(retired.textures) > 0 {
		gl.DeleteTextures(i32(len(retired.textures)), raw_data(retired.textures))
		clear(&retired.textures)
	}
}

// Allocates a renderable, single-sample `RGBA8` `GL_TEXTURE_2D` in the share group, for a
// host's writes and the images of a style that it publishes.
//
// Fails with `Error_Kind.Invalid_Argument` for a size that GL has no texture of, and with
// `Error_Kind.Failed` when GL doesn't make it. Returns memory from `allocator`; free it with
// `allocated_texture_destroy`.
@(require_results)
device_allocate_texture :: proc(
	self: ^Device,
	size: mln_gfx.Size,
	allocator := context.allocator,
) -> (
	allocated: Allocated_Texture,
	err: mln_gfx.Error,
) {
	if mln_gfx.size_is_empty(size) {
		return {}, mln_gfx.error_invalid_argument("OpenGL image dimensions must be positive")
	}
	gl, platform_ := device_create_context(self, allocator) or_return
	defer platform_context_destroy(platform_)
	platform_context_make_current(platform_)
	defer platform_context_done_current(platform_)
	if limit := gl_integer(&gl, GL_MAX_TEXTURE_SIZE); max(size.width, size.height) > u32(max(limit, 0)) {
		return {}, mln_gfx.error_invalid_argument("OpenGL image dimensions exceed MAX_TEXTURE_SIZE")
	}
	texture := gl_generate(gl.GenTextures)
	if texture == 0 {
		return {}, mln_gfx.error_failed("OpenGL could not allocate a texture")
	}
	gl.BindTexture(GL_TEXTURE_2D, texture)
	gl.TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR)
	gl.TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR)
	gl.TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE)
	gl.TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE)
	_ = take_errors(&gl)
	width, height := i32(size.width), i32(size.height)
	gl.TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, width, height, 0, GL_RGBA, GL_UNSIGNED_BYTE, nil)
	error := gl.GetError()
	gl.BindTexture(GL_TEXTURE_2D, 0)
	if error != GL_NO_ERROR {
		gl_delete(gl.DeleteTextures, texture)
		return {}, mln_gfx.error_failedf("OpenGL could not allocate texture storage (GL error %#x)", error)
	}
	gl.Flush()
	return {texture = texture, size = size, storage = texture_storage_create(self, texture, allocator)}, nil
}

// A context in the share group, current on a 1x1 pbuffer around a backend's frames, or a
// turn in the device's one context, and the GL functions it calls. Free the context with
// `platform_context_destroy`.
//
// Fails with `Error_Kind.Failed` when EGL makes no context, and with
// `Error_Kind.Unsupported` for a desktop context older than OpenGL 3.3.
@(private)
device_create_context :: proc(
	self: ^Device,
	allocator := context.allocator,
) -> (
	gl: Gl,
	platform_: ^Platform_Context,
	err: mln_gfx.Error,
) {
	if single := &self.shared.single; single.handle != nil {
		turns := new(Context_Turns, allocator)
		turns^ = {
			platform_context = {vtable = &context_turns_vtable},
			device = device_clone(self),
			user = sync.atomic_add_explicit(&single.users, 1, .Relaxed) + 1,
			allocator = allocator,
		}
		platform_ = &turns.platform_context
	} else {
		failure: Maybe(string)
		platform_, failure = egl_context_create(self, nil, allocator)
		if message, failed := failure.?; failed {
			return {}, nil, mln_gfx.error_failed(message)
		}
	}
	gl, err = context_functions(&self.shared.group, platform_)
	if err != nil {
		platform_context_destroy(platform_)
		return {}, nil, err
	}
	return gl, platform_, nil
}

// A context in the host's share group, current on the host's `surface` around a backend's
// frames, which it presents to, and the GL functions it calls. Free the context with
// `platform_context_destroy`.
//
// Fails as `device_create_context` does, and with `Error_Kind.Unsupported` on a device of the
// library's.
@(private)
device_create_surface_context :: proc(
	self: ^Device,
	surface: Egl_Surface,
	allocator := context.allocator,
) -> (
	gl: Gl,
	platform_: ^Platform_Context,
	err: mln_gfx.Error,
) {
	if !self.shared.group.host {
		return {}, nil, mln_gfx.error_unsupported("only a device of the host's context presents to the host's surfaces")
	}
	failure: Maybe(string)
	platform_, failure = egl_context_create(self, surface, allocator)
	if message, failed := failure.?; failed {
		return {}, nil, mln_gfx.error_failed(message)
	}
	gl, err = context_functions(&self.shared.group, platform_)
	if err != nil {
		platform_context_destroy(platform_)
		return {}, nil, err
	}
	return gl, platform_, nil
}

// The functions of `platform`'s context, of the group `group`.
@(private = "file")
context_functions :: proc(group: ^Share_Group, platform_: ^Platform_Context) -> (gl: Gl, err: mln_gfx.Error) {
	platform_context_make_current(platform_)
	defer platform_context_done_current(platform_)
	missing: string
	gl, missing = gl_load(group, proc(group: ^Share_Group, name: cstring) -> rawptr {
		if group.get_proc_address != nil {
			if function := group.get_proc_address(name); function != nil {
				return function
			}
		}
		return group.egl.GetProcAddress(name)
	})
	if missing != "" {
		return {}, mln_gfx.error_unsupportedf("OpenGL has no %s", missing)
	}
	if version := gl.version; !version.embedded && !gl_version_at_least(version, 3, 3) {
		return {}, mln_gfx.error_unsupportedf("the library renders with OpenGL 3.3 or later, and the context is of %d.%d", version.major, version.minor)
	}
	return gl, nil
}

// A renderer's turns in the one context of a single-context device.
@(private = "file")
Context_Turns :: struct {
	platform_context: Platform_Context,
	device:           Device, // Owned.
	// The renderer's number among the context's.
	user:             u64,
	// Whether another renderer had the context since this one's last turn.
	lost:             bool,
	allocator:        runtime.Allocator,
}

@(private = "file", rodata)
context_turns_vtable := Platform_Context_VTable {
	make_current    = context_turns_make_current,
	done_current    = context_turns_done_current,
	take_state_lost = context_turns_take_state_lost,
	destroy         = context_turns_destroy,
}

// Waits for the turn and makes the context current on this thread. A stretch of work
// nested in one on the same thread shares its turn, rather than waiting for itself.
@(private = "file")
context_turns_make_current :: proc(platform_: ^Platform_Context) {
	self := container_of(platform_, Context_Turns, "platform_context")
	group, single := &self.device.shared.group, &self.device.shared.single
	thread := sync.current_thread_id()
	sync.mutex_guard(&single.mutex)
	for single.depth > 0 && single.holder != thread {
		sync.cond_wait(&single.free, &single.mutex)
	}
	if single.last != self.user {
		single.last = self.user
		self.lost = true
	}
	if single.depth == 0 {
		single.previous = context_acquire(group.egl, group.display, single.surface, single.handle, group.api)
		single.holder = thread
	}
	single.depth += 1
}

// Ends a stretch of work: the last one on the thread releases the context, which flushes
// it, and hands the turn on. After a stretch nested in another, no renderer is known to
// have had the context last, so every renderer's next turn finds its state lost. The outer
// stretch goes on with the state that the nested one left.
@(private = "file")
context_turns_done_current :: proc(platform_: ^Platform_Context) {
	self := container_of(platform_, Context_Turns, "platform_context")
	group, single := &self.device.shared.group, &self.device.shared.single
	sync.mutex_guard(&single.mutex)
	if single.depth == 0 {
		return
	}
	single.depth -= 1
	if single.depth > 0 {
		if single.last == self.user {
			single.last = 0
		}
		return
	}
	context_release(group.egl, group.display, group.api, single.previous)
	single.previous = {}
	sync.cond_signal(&single.free)
}

@(private = "file")
context_turns_take_state_lost :: proc(platform_: ^Platform_Context) -> bool {
	self := container_of(platform_, Context_Turns, "platform_context")
	lost := self.lost
	self.lost = false
	return lost
}

@(private = "file")
context_turns_destroy :: proc(platform_: ^Platform_Context) {
	self := container_of(platform_, Context_Turns, "platform_context")
	device_destroy(&self.device)
	free(self, self.allocator)
}

// A context of a device's share group, and the 1x1 pbuffer it is current on, or the host's
// surface that it presents to, or none.
@(private = "file")
Egl_Context :: struct {
	platform_context: Platform_Context,
	device:           Device, // Owned.
	handle:           Egl_Handle, // Owned.
	surface:          Egl_Surface, // Owned when `owns_surface`, else the host's.
	owns_surface:     bool,
	// What the thread had current, which it gets back when the context is done.
	previous:         Previous,
	allocator:        runtime.Allocator,
}

@(private = "file", rodata)
egl_context_vtable := Platform_Context_VTable {
	make_current = egl_context_make_current,
	done_current = egl_context_done_current,
	destroy      = egl_context_destroy,
}

// A context that is current on `presents_to`, the host's, or where that is nil on a pbuffer
// of its own or none. The error is in temp memory.
@(private = "file")
egl_context_create :: proc(
	device: ^Device,
	presents_to: Egl_Surface,
	allocator: runtime.Allocator,
) -> (
	platform_: ^Platform_Context,
	err: Maybe(string),
) {
	group := &device.shared.group
	egl, display, config, api := group.egl, group.display, group.config, group.api
	attributes := raw_data(context_attributes[api][:])
	handle, failure := context_create(egl, display, config, group.root, api, attributes)
	if failure != nil && group.host && api == .Gl {
		// A context shares with one of the same profile: the host's may be of the
		// compatibility profile, whose version EGL picks.
		none := [?]i32{EGL_NONE}
		handle, failure = context_create(egl, display, config, group.root, api, raw_data(none[:]))
	}
	if message, failed := failure.?; failed {
		if group.host {
			message = fmt.tprintf("Error creating an EGL context that shares the host's: %s", message)
		}
		return nil, message
	}
	surface := presents_to
	owns_surface := presents_to == nil && !group.surfaceless
	if owns_surface {
		surface, failure = pbuffer_create(egl, display, config)
		if failure != nil {
			context_free(egl, display, handle)
			return nil, failure
		}
	}
	made := new(Egl_Context, allocator)
	made^ = {
		platform_context = {vtable = &egl_context_vtable},
		device = device_clone(device),
		handle = handle,
		surface = surface,
		owns_surface = owns_surface,
		allocator = allocator,
	}
	return &made.platform_context, nil
}

@(private = "file")
egl_context_make_current :: proc(platform_: ^Platform_Context) {
	self := container_of(platform_, Egl_Context, "platform_context")
	group := &self.device.shared.group
	self.previous = context_acquire(group.egl, group.display, self.surface, self.handle, group.api)
}

@(private = "file")
egl_context_done_current :: proc(platform_: ^Platform_Context) {
	self := container_of(platform_, Egl_Context, "platform_context")
	group := &self.device.shared.group
	context_release(group.egl, group.display, group.api, self.previous)
	self.previous = {}
}

@(private = "file")
egl_context_destroy :: proc(platform_: ^Platform_Context) {
	self := container_of(platform_, Egl_Context, "platform_context")
	group := &self.device.shared.group
	context_free(group.egl, group.display, self.handle)
	if self.owns_surface {
		surface_free(group.egl, group.display, self.surface)
	}
	device_destroy(&self.device)
	free(self, self.allocator)
}
