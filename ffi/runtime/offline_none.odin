package mln_ffi_runtime

// feature: no sqlite-cache
@(require) import mln_engine "mln:engine"
// feature: no sqlite-cache
@(require) import mln_style "mln:style"
// feature: no sqlite-cache
@(require) import "mln:support"

// The offline regions of a runtime without a cache database, which has none: a
// build without the `sqlite-cache` feature. Each call fails with
// `mln_style.Error_Kind.Unsupported`.

when !HAS_CACHE_DATABASE {
	// The offline regions in a runtime's cache database, from `runtime_offline`:
	// none without a cache database.
	//
	// As the calls of a build with one do, each takes ownership of its `reply`,
	// `definition`, `metadata` and `update`.
	Offline :: struct {
		runtime: ^Runtime, // Borrowed: valid while the caller's handle lives.
	}

	// Borrows `runtime_`.
	@(private, require_results)
	offline_make :: proc(runtime_: ^Runtime) -> Offline {
		return {runtime = runtime_}
	}

	offline_create_region :: proc(
		self: ^Offline,
		definition: mln_engine.Offline_Region_Definition,
		metadata: mln_engine.Offline_Region_Metadata,
		reply: Reply(mln_engine.Offline_Region),
	) -> mln_style.Error {
		definition, metadata := definition, metadata
		mln_engine.offline_region_definition_destroy(&definition)
		delete(metadata)
		return reply_refuse(reply, runtime_no_database())
	}

	offline_region :: proc(
		self: ^Offline,
		region_id: i64,
		reply: Reply(Maybe(mln_engine.Offline_Region)),
	) -> mln_style.Error {
		return reply_refuse(reply, runtime_no_database())
	}

	offline_regions :: proc(self: ^Offline, reply: Reply([dynamic]mln_engine.Offline_Region)) -> mln_style.Error {
		return reply_refuse(reply, runtime_no_database())
	}

	offline_merge_regions :: proc(
		self: ^Offline,
		side_database_path: string,
		reply: Reply([dynamic]mln_engine.Offline_Region),
	) -> mln_style.Error {
		return reply_refuse(reply, runtime_no_database())
	}

	offline_update_region :: proc(
		self: ^Offline,
		region_id: i64,
		update: Offline_Region_Update,
		reply: Reply(mln_engine.Offline_Region),
	) -> mln_style.Error {
		update := update
		offline_region_update_destroy(&update)
		return reply_refuse(reply, runtime_no_database())
	}

	offline_region_status :: proc(
		self: ^Offline,
		region_id: i64,
		reply: Reply(mln_engine.Offline_Region_Status),
	) -> mln_style.Error {
		return reply_refuse(reply, runtime_no_database())
	}

	offline_region_expiry :: proc(
		self: ^Offline,
		region_id: i64,
		reply: Reply(mln_engine.Offline_Region_Expiry),
	) -> mln_style.Error {
		return reply_refuse(reply, runtime_no_database())
	}

	offline_invalidate_region :: proc(self: ^Offline, region_id: i64, reply: Reply(struct {})) -> mln_style.Error {
		return reply_refuse(reply, runtime_no_database())
	}

	offline_delete_region :: proc(self: ^Offline, region_id: i64, reply: Reply(struct {})) -> mln_style.Error {
		return reply_refuse(reply, runtime_no_database())
	}
}
