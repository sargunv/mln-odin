package mln_gfx

// What a renderer draws with on a device: the backend's `Gpu`, which the
// backend owns and lends. What it draws into is a `Frame_Target` built on
// it, which takes the same `Gpu` for each call.
//
// `renderer_backend_gpu` lends the `Gpu` until the end of the caller's scope.
Renderer_Backend :: struct {
	vtable: ^Renderer_Backend_VTable,
}

// The methods of `Renderer_Backend`.
Renderer_Backend_VTable :: struct {
	// The backend's `Gpu`, which owns the renderer's resources and runs its
	// frames, made ready for the calls until `end_gpu`.
	gpu:     proc(backend: ^Renderer_Backend) -> ^Gpu,
	// Releases what `gpu` made ready, such as OpenGL's current context. nil
	// where the backend makes nothing ready, as on Metal.
	end_gpu: proc(backend: ^Renderer_Backend, gpu: ^Gpu),
}

// Lends the backend's `Gpu` until the end of the caller's scope, which ends
// the lend. A caller takes one scope around many calls rather than one for
// each, since a backend may make its device ready for each scope. The
// result is Borrowed: valid until the caller's scope ends.
@(deferred_in_out = renderer_backend_gpu_end)
renderer_backend_gpu :: proc(backend: ^Renderer_Backend) -> ^Gpu {
	return backend.vtable.gpu(backend)
}

// Ends the lend of `renderer_backend_gpu`, or of a caller's own that is made of the
// table's `gpu`.
renderer_backend_gpu_end :: proc(backend: ^Renderer_Backend, gpu: ^Gpu) {
	if backend.vtable.end_gpu != nil {
		backend.vtable.end_gpu(backend, gpu)
	}
}
