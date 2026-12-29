package mln_engine

import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:sys/platform"

// GPU devices, surfaces, rings, frame demands, and thread-local render targets.

// Parses `MLN_RENDER_BACKEND` (`metal`, `vulkan`, `d3d12`, `gl`, `gl-desktop`,
// or `webgpu`), returning no value (`ok` false) when it is unset or isn't
// UTF-8.
//
// Not part of the documented API.
backend_from_env :: proc() -> (backend: mln_gfx.Type, options: Device_Options, ok: bool, err: mln_style.Error) {
	name: string
	name, ok = platform.environment_lookup("MLN_RENDER_BACKEND", context.temp_allocator)
	if !ok {
		return {}, {}, false, nil
	}
	if _, valid := support.utf8_validate(transmute([]u8)name); !valid {
		return {}, {}, false, nil
	}
	options = DEVICE_OPTIONS_DEFAULT
	other := support.to_ascii_lowercase(name, context.temp_allocator)
	switch other {
	case "metal":
		return .Metal, options, true, nil
	case "vulkan":
		return .Vulkan, options, true, nil
	case "d3d12":
		return .D3_D12, options, true, nil
	case "gl":
		return .Open_GL, options, true, nil
	case "gl-desktop":
		options.gl_api = .Gl
		return .Open_GL, options, true, nil
	case "webgpu":
		return .Web_GPU, options, true, nil
	}
	return {}, {}, false, mln_style.error_invalid_argumentf("MLN_RENDER_BACKEND names no backend: %s", other)
}

// A graphics backend's `error` as the engine's; nil stays nil.
@(private, require_results)
gfx_error :: proc(error: mln_gfx.Error) -> mln_style.Error {
	if error == nil {
		return nil
	}
	@(static, rodata)
	kinds := [mln_gfx.Error_Kind]mln_style.Error_Kind {
		.Invalid_Argument = .Invalid_Argument,
		.Invalid_State    = .Invalid_State,
		.Unsupported      = .Unsupported,
		.Failed           = .Failed,
		.Not_Found        = .Not_Found,
	}
	return mln_style.error_make(kinds[error.kind], error.message)
}

// `size` as the graphics backends take it.
@(private, require_results)
gfx_size :: proc(size: mln_style.Size) -> mln_gfx.Size {
	return {size.width, size.height}
}
