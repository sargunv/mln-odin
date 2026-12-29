package mln_engine

import "base:runtime"
import "core:fmt"
import "core:strings"
import "mln:support"
import "mln:sys/platform"

// Copies `message`. Returns memory from `allocator`; free it with
// `response_destroy`.
@(private = "file", require_results)
error_response :: proc(reason: Reason, message: string, allocator := context.allocator) -> Response {
	return response_error(resource_error_make(reason, message), allocator)
}

// Rebuilds `relative` from normal path components only, rejecting `..`,
// root components, backslashes, NUL bytes, and empty paths (`ok` false).
//
// Returns memory from `allocator`.
@(private = "file", require_results)
clean_relative_path :: proc(relative: string, allocator := context.allocator) -> (clean: string, ok: bool) {
	if strings.has_prefix(relative, "/") {
		return "", false
	}
	path := strings.builder_make(context.temp_allocator)
	for rest, more := relative, true; more; {
		component: string
		component, rest, more = support.split_once(rest, "/")
		switch component {
		case "", ".":
		case "..":
			return "", false
		case:
			// A drive's name (`C:`) would lead out of the asset directory after a `./`, too.
			if support.path_root(component) != "" {
				return "", false
			}
			if strings.index_byte(component, 0) >= 0 || strings.index_byte(component, '\\') >= 0 {
				return "", false
			}
			if strings.builder_len(path) > 0 {
				strings.write_byte(&path, '/')
			}
			strings.write_string(&path, component)
		}
	}
	if strings.builder_len(path) == 0 {
		return "", false
	}
	return strings.clone(strings.to_string(path), allocator), true
}

// The percent-decoded, normalized relative path of an `asset://` URL, with any
// query, fragment, or leading `/` stripped. Returns memory from `allocator`.
@(private = "file", require_results)
url_relative_path :: proc(url: string, allocator := context.allocator) -> (path: string, err: Maybe(string)) {
	rest, stripped := support.strip_prefix(url, ASSET_PROTOCOL)
	if !stripped {
		return "", "Invalid asset URL"
	}
	if end := strings.index_any(rest, "?#"); end >= 0 {
		rest = rest[:end]
	}
	decoded := decode_url_path(support.trim_start_matches(rest, "/"), context.temp_allocator)
	path_buf := path_from_utf8(decoded) or_return
	clean, ok := clean_relative_path(path_buf, allocator)
	if !ok {
		return "", "Asset URL leaves the asset directory"
	}
	return clean, nil
}

// Only an Android build reads assets this way, and the tests check it everywhere.
when ODIN_TEST || ODIN_PLATFORM_SUBTARGET == .Android {
	// The path within Android's `assets/` directory when `root` names
	// `/android_asset` or a subdirectory under it; else `ok` is false.
	//
	// Returns memory from `allocator`.
	@(private, require_results)
	android_asset_name :: proc(
		root: string,
		clean: string,
		allocator := context.allocator,
	) -> (
		name: [dynamic]u8,
		ok: bool,
	) {
		APP_ASSETS :: "/android_asset"

		prefix := ""
		if root != APP_ASSETS {
			prefix = support.strip_prefix(root, APP_ASSETS) or_return
			prefix = support.strip_prefix(prefix, "/") or_return
			prefix = support.trim_end_matches(support.trim_start_matches(prefix, "/"), "/")
		}
		name = make([dynamic]u8, allocator)
		append(&name, prefix)
		for rest, more := clean, true; more; {
			component: string
			component, rest, more = support.split_once(rest, "/")
			switch component {
			case "", ".", "..":
			case:
				if len(name) > 0 {
					append(&name, '/')
				}
				append(&name, component)
			}
		}
		return name, true
	}
}

// The absolute path of `path`, without symlinks, in temp memory.
@(private = "file", require_results)
canonicalize :: proc(path: string) -> (canonical: string, err: platform.Error) {
	path_nul_error(path) or_return
	resolved, errno := platform.path_canonical(path, context.temp_allocator)
	if errno != platform.NO_ERROR {
		return "", errno
	}
	return resolved, nil
}

// Whether the canonical path `path` is `base` or within it, comparing whole
// components.
@(private = "file", require_results)
canonical_starts_with :: proc(path: string, base: string) -> bool {
	rest := support.strip_prefix(path, base) or_return
	return rest == "" || rest[0] == '/' || strings.has_suffix(base, "/")
}

// Why `root` or an asset under it can't be read, `prefix` and `err`'s text.
// Returns memory from `allocator`; free it with `response_destroy`.
@(private = "file", require_results)
io_error_response :: proc(
	reason: Reason,
	prefix: string,
	err: platform.Error,
	allocator: runtime.Allocator,
) -> Response {
	message := strings.builder_make(context.temp_allocator)
	strings.write_string(&message, prefix)
	strings.write_string(&message, ": ")
	support.write_rust_io_error(&message, err)
	return error_response(reason, strings.to_string(message), allocator)
}

// The file `relative` of the directory `root`, unless a symlink leads out of
// it. Returns memory from `allocator`; free it with `response_destroy`.
@(private = "file", require_results)
read_confined :: proc(
	root: string,
	relative: string,
	data_range: Maybe([2]u64),
	allocator := context.allocator,
) -> Response {
	display := support.string_from_utf8_lossy(transmute([]u8)relative)
	canon_root, root_err := canonicalize(root)
	if root_err != nil {
		reason: Reason = .Not_Found if platform.error_is_not_found(root_err) else .Other
		return io_error_response(reason, fmt.tprintf("Cannot open asset directory %s", root), root_err, allocator)
	}
	canon_target, target_err := canonicalize(support.path_join(canon_root, relative, context.temp_allocator))
	if target_err != nil {
		reason: Reason = .Not_Found if platform.error_is_not_found(target_err) else .Other
		return io_error_response(reason, fmt.tprintf("Cannot find asset %s", display), target_err, allocator)
	}
	if !canonical_starts_with(canon_target, canon_root) {
		return error_response(.Other, fmt.tprintf("Asset URL leaves the asset directory: %s", display), allocator)
	}
	file, err := file_open(canon_target)
	if err == platform.General_Error.Is_Dir {
		return error_response(.Not_Found, fmt.tprintf("Cannot read directory %s", display), allocator)
	}
	if err != nil {
		return io_error_response(.Other, fmt.tprintf("Cannot read asset %s", display), err, allocator)
	}
	defer platform.file_close(file)
	if platform.file_is_directory(file) {
		return error_response(.Not_Found, fmt.tprintf("Cannot read directory %s", display), allocator)
	}
	return range_response(file.stream, data_range, fmt.tprintf("Cannot read asset %s", display), allocator)
}

// The asset at an `asset://` URL under `root`, or its error. Returns memory
// from `allocator`; free it with `response_destroy`.
@(private = "file", require_results)
asset_response :: proc(root: string, resource: ^Resource, allocator := context.allocator) -> Response {
	relative, err := url_relative_path(resource.url, context.temp_allocator)
	if message, failed := err.?; failed {
		return error_response(.Other, message, allocator)
	}
	when ODIN_PLATFORM_SUBTARGET == .Android {
		if name, ok := android_asset_name(root, relative, context.temp_allocator); ok {
			return app_asset_response(string(name[:]), resource.data_range, allocator)
		}
	}
	return read_confined(root, relative, resource.data_range, allocator)
}

// The `Asset` file source: `asset://` URLs, confined to an asset directory,
// read on a thread pool. On Android, paths under `/android_asset` read from the
// app's `AssetManager`.
//
// Always shared, as `asset_file_source_create` returns it.
// `&source.file_source` is the same object, with the same reference count.
// Crosses threads.
@(private)
Asset_File_Source :: struct {
	using arc:   support.Arc,
	file_source: File_Source,
	root:        ^support.Shared_String, // Strong; its loads share it.
	pool:        Pool, // Owned.
}

// Loads `asset://` URLs from the directory `asset_path`, on `pool`.
//
// Copies `asset_path` and takes ownership of `pool`. Returns a strong
// reference to memory from `allocator`, which its loads also use, on any
// thread; release it with `support.arc_release`.
@(private, require_results)
asset_file_source_create :: proc(
	asset_path: string,
	pool: Pool,
	allocator := context.allocator,
) -> ^Asset_File_Source {
	self := support.arc_create(
		Asset_File_Source{root = support.shared_string_create(asset_path, allocator), pool = pool},
		asset_file_source_destroy,
		allocator,
	)
	self.file_source = {
		owner  = &self.arc,
		vtable = &asset_file_source_vtable,
	}
	return self
}

@(private = "file")
asset_file_source_destroy :: proc(self: ^Asset_File_Source) {
	support.arc_release(self.root)
	pool_destroy(&self.pool)
}

@(private = "file", rodata)
asset_file_source_vtable := File_Source_VTable {
	load        = asset_file_source_load,
	can_request = asset_file_source_can_request,
}

// `File_Source_VTable.load` of an `Asset_File_Source`. Takes ownership of
// `responder`.
@(private = "file")
asset_file_source_load :: proc(file_source: ^File_Source, resource: ^Resource, responder: Responder) {
	Captures :: struct {
		responder: Responder, // Owned.
		root:      ^support.Shared_String, // Strong.
		resource:  Resource, // Owned.
		allocator: runtime.Allocator,
	}
	self := container_of(file_source, Asset_File_Source, "file_source")
	allocator := self.arc.allocator
	pool_spawn(
		&self.pool,
		support.job_make(
			Captures{responder, support.arc_clone(self.root), resource_clone(resource, allocator), allocator},
			proc(captures: ^Captures) {
				if !responder_is_cancelled(&captures.responder) {
					responder_send(
						&captures.responder,
						asset_response(captures.root.text, &captures.resource, captures.allocator),
					)
				}
			},
			proc(captures: ^Captures) {
				responder_destroy(&captures.responder)
				support.arc_release(captures.root)
				resource_destroy(&captures.resource)
			},
			allocator,
		),
	)
}

// `File_Source_VTable.can_request` of an `Asset_File_Source`.
@(private = "file")
asset_file_source_can_request :: proc(file_source: ^File_Source, resource: ^Resource) -> bool {
	return strings.has_prefix(resource.url, ASSET_PROTOCOL)
}
