package mln_engine

@(require) import mln_gfx "mln:gfx"
@(require) import mln_style "mln:style"

// Per-backend glue for target_device.odin and target_local.odin: each
// target_backends_<backend>.odin declares its procs only when its backend is
// enabled for the target.

when HAS_NATIVE_WEBGPU || HAS_METAL || HAS_GL_DEVICE {
	// The adapter index from `adapter`, `ok` false for nil, failing with
	// `.Unsupported` for backends that name no GPU by UUID or LUID.
	@(private)
	adapter_index :: proc(
		backend: mln_gfx.Type,
		adapter: Maybe(Adapter),
	) -> (
		index: int,
		ok: bool,
		err: mln_style.Error,
	) {
		named, given := adapter.?
		if !given {
			return 0, false, nil
		}
		index, ok = named.(int)
		if !ok {
			return 0, false, mln_style.error_unsupportedf(
				"%s names no GPU by UUID or LUID",
				mln_gfx.type_debug_names[backend],
			)
		}
		return index, true, nil
	}
}
