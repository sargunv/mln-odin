package mln_tools_render_test

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"

import mln_engine "mln:engine"
import "mln:support"
import percent_encoding "mln:third_party/percent_encoding"
import common "mln:tools/common"
import mln_wire "mln:wire"

// Loads a test's resources from the files of its suites' asset directories,
// never from the network.
//
// The file of a `local://<path>` or `http://localhost:2900/<path>` URL is
// `<path>`, as on the style spec suite's test server. Any other URL's,
// `<scheme>://<host>[:<port>]/<path>`, is `<host>/<path>`: a suite keeps copies
// of the remote resources its tests load there. A query or fragment isn't part
// of the file's path.
//
// A missing zoom 1 tile of the `sparse204` tileset answers 204 No Content, as
// on the style spec suite's test server, which the sparse tileset's tests
// expect.
//
// Made by `asset_file_source_create` only. A strong reference to
// `&source.file_source` is one to the source. Crosses threads.
@(private)
Asset_File_Source :: struct {
	using arc:   support.Arc,
	file_source: mln_engine.File_Source,
	dirs:        ^support.Shared_Slice(string), // Strong, with the paths.
	pool:        mln_engine.Pool, // Owned.
}

// Loads from the first of `dirs` that has a URL's file, on `pool`.
//
// Takes ownership of `dirs`, whose strings are from the array's allocator,
// which must be `allocator`, and of `pool`. Returns a strong reference to
// memory from `allocator`, which its loads also use, on any thread; release it
// with `support.arc_release`.
@(private, require_results)
asset_file_source_create :: proc(
	dirs: [dynamic]string,
	pool: mln_engine.Pool,
	allocator := context.allocator,
) -> ^Asset_File_Source {
	self := support.arc_create(
		Asset_File_Source{dirs = support.shared_slice_from_dynamic(dirs, dir_destroy, allocator), pool = pool},
		asset_file_source_destroy,
		allocator,
	)
	self.file_source = {
		owner  = &self.arc,
		vtable = &asset_file_source_vtable,
	}
	return self
}

// Frees a directory's path, with the allocator of the shared slice, which is
// the context's when it calls this.
@(private = "file")
dir_destroy :: proc(dir: ^string) {
	delete(dir^)
}

// Releases the directories before the pool.
@(private = "file")
asset_file_source_destroy :: proc(self: ^Asset_File_Source) {
	support.arc_release(self.dirs)
	mln_engine.pool_destroy(&self.pool)
}

// The file of `url` in the first of `dirs` that has it; `ok` is false when none
// has. Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
asset_path :: proc(dirs: []string, url: string, allocator := context.allocator) -> (path: string, ok: bool) {
	relative := url_path(url, context.temp_allocator) or_return
	// `os.is_file` would cut the path at a NUL.
	if strings.index_byte(relative, 0) >= 0 {
		return "", false
	}
	for dir in dirs {
		file := support.path_join(dir, relative, allocator)
		if os.is_file(file) {
			return file, true
		}
		delete(file, allocator)
	}
	return "", false
}

// The relative path of `url`'s file; `ok` is false for a URL that names none.
// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
url_path :: proc(url: string, allocator := context.allocator) -> (path: string, ok: bool) {
	encoded, local := support.strip_prefix(url, "local://")
	if !local {
		encoded, local = support.strip_prefix(url, "http://localhost:2900/")
	}
	if !local {
		_, address := support.split_once(url, "://") or_return
		authority, rest := support.split_once(address, "/") or_return
		host, _, _ := support.split_once(authority, ":")
		return url_path(fmt.tprintf("local://%s/%s", host, rest), allocator)
	}
	if end := strings.index_any(encoded, "?#"); end >= 0 {
		encoded = encoded[:end]
	}
	encoded = support.trim_start_matches(encoded, "./")
	decoded, _ := percent_encoding.percent_decode_decode_utf8(
		percent_encoding.percent_decode_str(encoded),
		context.temp_allocator,
	) or_return
	if decoded == "" {
		return "", false
	}
	return strings.clone(decoded, allocator), true
}

// How much a read of a file, or of a part of one, reserves at least.
@(private = "file")
READ_SIZE :: 32 * 1024

// The file's bytes, or the `range` of them, both ends inclusive. Returns memory
// from `allocator`; free it with `delete`.
@(private = "file", require_results)
read :: proc(
	file: string,
	range: Maybe([2]u64),
	allocator := context.allocator,
) -> (
	data: [dynamic]u8,
	err: os.Error,
) {
	opened := os.open(file) or_return
	defer os.close(opened)
	limit := max(u64)
	if bounds, ok := range.?; ok {
		start, end := bounds[0], bounds[1]
		// A start past `max(i64)` is negative here, which the seek refuses.
		_ = os.seek(opened, i64(start), .Start) or_return
		limit = intrinsics.saturating_add(end - start if end > start else 0, 1)
	} else if size, size_err := os.file_size(opened); size_err == nil {
		// The last byte is room to find the file's end.
		data = make([dynamic]u8, 0, int(size) + 1, allocator)
	}
	if data == nil {
		data = make([dynamic]u8, allocator)
	}
	for limit > 0 {
		if len(data) == cap(data) {
			reserve(&data, max(2 * cap(data), READ_SIZE))
		}
		filled := len(data)
		wanted := int(min(u64(cap(data) - filled), limit))
		resize(&data, filled + wanted)
		count, read_err := os.read(opened, data[filled:])
		resize(&data, filled + count)
		limit -= u64(count)
		if read_err == .EOF || (read_err == nil && count == 0) {
			break
		}
		if read_err != nil {
			delete(data)
			return nil, read_err
		}
	}
	return data, nil
}

// The answer to a request for `resource`. Returns memory from `allocator`; free
// it with `mln_engine.response_destroy`.
@(private, require_results)
response :: proc(
	dirs: []string,
	resource: ^mln_engine.Resource,
	allocator := context.allocator,
) -> mln_engine.Response {
	if file, found := asset_path(dirs, resource.url, context.temp_allocator); found {
		data, err := read(file, resource.data_range, allocator)
		if err != nil {
			message := fmt.tprintf("%s: %s", file, common.io_error_text(err))
			return mln_engine.response_error(mln_engine.resource_error_make(.Other, message), allocator)
		}
		return mln_engine.response_ok(mln_wire.shared_bytes_create(data, allocator), allocator)
	}
	if strings.contains(resource.url, "/sparse204/1-") {
		return mln_engine.response_no_content(allocator)
	}
	return mln_engine.response_not_found(fmt.tprintf("No asset of the test has %s", resource.url), allocator)
}

@(private = "file", rodata)
asset_file_source_vtable := mln_engine.File_Source_VTable {
	load        = asset_file_source_load,
	can_request = asset_file_source_can_request,
}

// What a load's task captures.
@(private = "file")
Asset_File_Source_Load_Env :: struct {
	responder: mln_engine.Responder, // Owned.
	dirs:      ^support.Shared_Slice(string), // Strong.
	resource:  mln_engine.Resource, // Owned.
	allocator: runtime.Allocator, // Of the response.
}

@(private = "file")
asset_file_source_load_run :: proc(env: ^Asset_File_Source_Load_Env) {
	if !mln_engine.responder_is_cancelled(&env.responder) {
		mln_engine.responder_send(
			&env.responder,
			response(support.shared_slice_items(env.dirs), &env.resource, env.allocator),
		)
	}
}

@(private = "file")
asset_file_source_load_release :: proc(env: ^Asset_File_Source_Load_Env) {
	mln_engine.responder_destroy(&env.responder)
	support.arc_release(env.dirs)
	mln_engine.resource_destroy(&env.resource)
}

// `File_Source_VTable.load` of an `Asset_File_Source`. Takes ownership of
// `responder`.
@(private = "file")
asset_file_source_load :: proc(
	file_source: ^mln_engine.File_Source,
	resource: ^mln_engine.Resource,
	responder: mln_engine.Responder,
) {
	self := container_of(file_source, Asset_File_Source, "file_source")
	env := Asset_File_Source_Load_Env {
		dirs      = support.arc_clone(self.dirs),
		resource  = mln_engine.resource_clone(resource, self.allocator),
		responder = responder,
		allocator = self.allocator,
	}
	mln_engine.pool_spawn(
		&self.pool,
		support.job_make(env, asset_file_source_load_run, asset_file_source_load_release, self.allocator),
	)
}

@(private = "file")
asset_file_source_can_request :: proc(file_source: ^mln_engine.File_Source, resource: ^mln_engine.Resource) -> bool {
	return true
}
