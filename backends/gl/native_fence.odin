#+build !js
package mln_backends_gl

import "core:c"
import mln_gfx "mln:gfx"
import "mln:sys/platform"

// A display's native fences (`EGL_ANDROID_native_fence_sync`): sync files that hand an
// exported frame over to the host, and the host's reads back to the context.

@(private)
EGL_SYNC_NATIVE_FENCE_ANDROID :: 0x3144
@(private)
EGL_SYNC_NATIVE_FENCE_FD_ANDROID :: 0x3145

@(private)
Egl_Sync :: distinct rawptr

// The extensions' functions: a field is `egl<field>`.
@(private)
Native_Fence_Functions :: struct {
	// It takes the descriptor that `attributes` names, if it succeeds.
	CreateSyncKHR:           proc "c" (display: Egl_Display, type: u32, attributes: [^]i32) -> Egl_Sync,
	DestroySyncKHR:          proc "c" (display: Egl_Display, sync: Egl_Sync) -> b32,
	WaitSyncKHR:             proc "c" (display: Egl_Display, sync: Egl_Sync, flags: i32) -> i32,
	DupNativeFenceFDANDROID: proc "c" (display: Egl_Display, sync: Egl_Sync) -> i32,
}

// Call its procs with a context of the display current.
@(private)
Native_Fences :: struct {
	display:         Egl_Display, // Borrowed: the device's, which outlives the ring.
	using functions: Native_Fence_Functions,
}

// The native fences of `display`, or nil where it has none or can't have a context wait for
// one. Only Android's hosts take them of OpenGL.
@(private)
@(require_results)
native_fences_load :: proc(egl: ^Egl, display: Egl_Display) -> Maybe(Native_Fences) {
	when ODIN_PLATFORM_SUBTARGET == .Android {
		extensions := egl_string(egl, display, EGL_EXTENSIONS)
		if !has_name(extensions, "EGL_ANDROID_native_fence_sync") || !has_name(extensions, "EGL_KHR_wait_sync") {
			return nil
		}
		fences := Native_Fences {
			display = display,
		}
		find :: proc(egl: rawptr, name: cstring) -> rawptr {
			return (^Egl)(egl).GetProcAddress(name)
		}
		if functions_fill(&fences.functions, type_info_of(Native_Fence_Functions), "egl", egl, find) != "" {
			return nil
		}
		return fences
	} else {
		return nil
	}
}

// A sync file that signals once the GPU finishes the current context's commands so far,
// which a flush of `gl` sends it.
@(private)
@(require_results)
native_fences_signal :: proc(self: ^Native_Fences, gl: ^Gl) -> (file: platform.FD, err: mln_gfx.Error) {
	attributes := [?]i32{EGL_NONE}
	sync := self.CreateSyncKHR(self.display, EGL_SYNC_NATIVE_FENCE_ANDROID, raw_data(attributes[:]))
	if sync == nil {
		return platform.FD(-1), mln_gfx.error_failed("EGL makes no native fence")
	}
	defer self.DestroySyncKHR(self.display, sync)
	// The fence has a sync file once a flush sends it to the GPU.
	gl.Flush()
	file = platform.FD(self.DupNativeFenceFDANDROID(self.display, sync))
	if file < 0 {
		return file, mln_gfx.error_failed("EGL has no sync file of the native fence")
	}
	return file, nil
}

// An EGL sync over a host's sync file. The zero value is none. Free it with
// `native_sync_destroy`, on any thread.
@(private)
Native_Sync :: struct {
	display: Egl_Display, // Borrowed: valid as its `Native_Fences`'s.
	sync:    Egl_Sync, // Owned.
	destroy: proc "c" (display: Egl_Display, sync: Egl_Sync) -> b32,
}

@(private)
native_sync_destroy :: proc(self: ^Native_Sync) {
	if self.sync != nil {
		self.destroy(self.display, self.sync)
	}
	self^ = {}
}

// Makes an EGL sync of `file`, which holds up nothing before `native_fences_wait`. It takes
// ownership of `file` if it succeeds.
@(private)
@(require_results)
native_fences_import :: proc(self: ^Native_Fences, file: platform.FD) -> (sync_: Native_Sync, err: mln_gfx.Error) {
	attributes := [?]i32{EGL_SYNC_NATIVE_FENCE_FD_ANDROID, c.int(file), EGL_NONE}
	made := self.CreateSyncKHR(self.display, EGL_SYNC_NATIVE_FENCE_ANDROID, raw_data(attributes[:]))
	if made == nil {
		return {}, mln_gfx.error_failed("EGL makes no native fence of the host's sync file")
	}
	return {display = self.display, sync = made, destroy = self.DestroySyncKHR}, nil
}

// Has the current context's later commands wait for `sync_` to signal.
@(private)
@(require_results)
native_fences_wait :: proc(self: ^Native_Fences, sync_: ^Native_Sync) -> mln_gfx.Error {
	if self.WaitSyncKHR(self.display, sync_.sync, 0) == 0 {
		return mln_gfx.error_failed("the context can't wait for the host's sync file")
	}
	return nil
}
