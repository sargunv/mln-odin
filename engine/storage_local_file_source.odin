package mln_engine

import "base:runtime"
import "core:strings"
import "mln:support"

@(private = "file", require_results)
accepts_url :: proc(url: string) -> bool {
	return strings.has_prefix(url, FILE_PROTOCOL)
}

// The percent-decoded path after `file://`, on Android without a query or
// fragment. Returns memory from `allocator`.
@(private = "file", require_results)
path_from_file_url :: proc(url: string, allocator := context.allocator) -> []u8 {
	path, _ := support.strip_prefix(url, FILE_PROTOCOL)
	when ODIN_PLATFORM_SUBTARGET == .Android {
		if end := strings.index_any(path, "?#"); end >= 0 {
			path = path[:end]
		}
	}
	return decode_url_path(path, allocator)
}

// The file at a `file://` URL, or its error. Returns memory from `allocator`;
// free it with `response_destroy`.
@(private = "file", require_results)
file_response :: proc(resource: ^Resource, allocator := context.allocator) -> Response {
	if !accepts_url(resource.url) {
		return response_error(resource_error_make(.Other, "Invalid file URL"), allocator)
	}
	path := path_from_file_url(resource.url, context.temp_allocator)
	when ODIN_PLATFORM_SUBTARGET == .Android {
		if name, ok := app_asset_name(string(path)); ok {
			return app_asset_response(name, resource.data_range, allocator)
		}
	}
	return local_file_response(path, resource.data_range, allocator)
}

// The `FileSystem` file source: `file://` URLs, read on a thread pool.
//
// Always shared, as `local_file_source_create` returns it.
// `&source.file_source` is the same object, with the same reference count.
// Crosses threads.
@(private)
Local_File_Source :: struct {
	using arc:   support.Arc,
	file_source: File_Source,
	pool:        Pool, // Owned.
}

// Reads files on `pool`, of which it takes ownership. Returns a strong
// reference to memory from `allocator`, which its loads also use, on any
// thread; release it with `support.arc_release`.
@(private, require_results)
local_file_source_create :: proc(pool: Pool, allocator := context.allocator) -> ^Local_File_Source {
	self := support.arc_create(Local_File_Source{pool = pool}, local_file_source_destroy, allocator)
	self.file_source = {
		owner  = &self.arc,
		vtable = &local_file_source_vtable,
	}
	return self
}

@(private = "file")
local_file_source_destroy :: proc(self: ^Local_File_Source) {
	pool_destroy(&self.pool)
}

@(private = "file", rodata)
local_file_source_vtable := File_Source_VTable {
	load        = local_file_source_load,
	can_request = local_file_source_can_request,
}

// `File_Source_VTable.load` of a `Local_File_Source`. Takes ownership of
// `responder`.
@(private = "file")
local_file_source_load :: proc(file_source: ^File_Source, resource: ^Resource, responder: Responder) {
	Captures :: struct {
		responder: Responder, // Owned.
		resource:  Resource, // Owned.
		allocator: runtime.Allocator,
	}
	self := container_of(file_source, Local_File_Source, "file_source")
	allocator := self.arc.allocator
	pool_spawn(
		&self.pool,
		support.job_make(
			Captures{responder, resource_clone(resource, allocator), allocator},
			proc(captures: ^Captures) {
				if !responder_is_cancelled(&captures.responder) {
					responder_send(&captures.responder, file_response(&captures.resource, captures.allocator))
				}
			},
			proc(captures: ^Captures) {
				responder_destroy(&captures.responder)
				resource_destroy(&captures.resource)
			},
			allocator,
		),
	)
}

// `File_Source_VTable.can_request` of a `Local_File_Source`.
@(private = "file")
local_file_source_can_request :: proc(file_source: ^File_Source, resource: ^Resource) -> bool {
	return accepts_url(resource.url)
}
