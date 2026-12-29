package mln_ffi_c


// `base.h`: what the library reports about itself, and the disposal of
// handles of every kind.

// The API epoch of the headers this library implements.
@(private)
mln_c_version :: proc() -> u32 {
	return MLN_C_VERSION
}

@(private)
mln_library_get_capabilities :: proc(out_capabilities: ^mln_library_capabilities) -> Error {
	require_non_null(out_capabilities, "out_capabilities") or_return
	check_out_size(out_capabilities) or_return
	capabilities := mln_library_capabilities {
		size                      = size_of(mln_library_capabilities),
		render_backends           = supported_backend_mask(),
		// No build has an OpenGL backend.
		open_gl_context_providers = {},
	}
	return write_sized(out_capabilities, &capabilities)
}

@(private)
mln_handle_dispose :: proc(handle: u64) -> Error {
	return base_dispose(handle, false)
}

// Disposes of the object that `handle` names, of whichever kind, as
// `mln_handle_dispose()` does. With `keep_graphics`, a map keeps its attached
// target's graphics objects until process exit, for a host's finalizers,
// which can run after the host's graphics objects are gone.
@(private, require_results)
base_dispose :: proc(handle: u64, keep_graphics: bool) -> Error {
	if handle == NULL {
		return nil
	}
	kind, known := handle_kind_of(handle)
	if !known {
		return error_invalid_argumentf("0x%x is not a handle", handle)
	}
	switch kind {
	case .Runtime:
		return runtime_dispose(mln_runtime_(handle))
	case .Map:
		return map_dispose(mln_map(handle), keep_graphics)
	case .Resource_Request:
		return resources_dispose(mln_resource_request(handle))
	case .Resource_Transform_Request:
		return transforms_dispose(mln_resource_transform_request(handle))
	case .Acquired_Frame:
		return acquired_frame_dispose(mln_acquired_frame(handle))
	case .Render_Frame_Batch:
		return dispose_batch(mln_render_frame_batch(handle))
	case .Delivery_Queue:
		return delivery_dispose(mln_delivery_queue(handle))
	case .Style_Expression:
		return style_expression_dispose(mln_style_expression(handle))
	case .Gpu_Device:
		return gpu_device_dispose(mln_gpu_device(handle))
	case .Gesture_Recognizer:
		return gesture_dispose(mln_gesture_recognizer(handle))
	case .Registry_Builder:
		return dispose_builder(mln_registry_builder(handle))
	case .Registry:
		return registry_dispose(mln_registry(handle))
	case .Tile_Request:
		return dispose_request(mln_tile_request(handle))
	case .Gpu_Texture:
		return texture_dispose(mln_gpu_texture(handle))
	}
	return nil
}
