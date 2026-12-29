package mln_tools_bench_workload

// The fixture snapshot's manifest: the map data that the benchmarks read,
// which `upstream/tools/bench/fixtures.json` names file by file with each one's size
// and SHA-256, and where its installation lives, in a cache that every
// checkout of the user shares.
//
// A snapshot is installed in `<cache>/<manifest hash>/`, where the hash is
// the SHA-256 of `fixtures.json`. `mln-bench fixtures` installs it.

import "base:runtime"

import "core:crypto/sha2"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"

import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// The manifest of the snapshot that the benchmarks of this checkout read.
@(private)
MANIFEST :: #load("../../../upstream/tools/bench/fixtures.json")

// The environment variable that names the directory to install snapshots
// in, in place of the per-user cache.
CACHE_VARIABLE :: "MLN_BENCH_FIXTURES"

// Free it with `manifest_destroy`.
// derive(Json)
Manifest :: struct {
	// The snapshot's id, the last segment of its base URL.
	snapshot:  string, // Owned.
	// The URL under which the snapshot's files are published, ending in `/`.
	base_url:  string, // Owned.
	// The tile sets, by name, as `Tiles` names them.
	tile_sets: mln_style.Sorted_Map(string, Tile_Set) `json:",with=tile_sets"`, // Owned.
	files:     [dynamic]File, // Owned.
	// The SHA-256 of the manifest's text, in hex: the name of the directory
	// the snapshot is installed in.
	hash:      string `json:"-"`, // Owned.
	allocator: runtime.Allocator,
}

// A tile set's archive.
// derive(Json)
Tile_Set :: struct {
	// The archive's path in the snapshot.
	archive: string, // Owned.
	// West, south, east, north: a camera centered here sees only tiles the
	// archive holds, when its view is at most two tiles across.
	area:    [4]f64,
}

// A file of the snapshot.
// derive(Json)
File :: struct {
	// Relative to the snapshot's directory and base URL, with `/` between
	// components.
	path:   string, // Owned.
	size:   u64,
	// In hex.
	sha256: string, // Owned.
}

manifest_destroy :: proc(self: ^Manifest) {
	delete(self.snapshot, self.allocator)
	delete(self.base_url, self.allocator)
	mln_style.sorted_map_destroy(&self.tile_sets)
	support.destroy_list(&self.files, file_destroy, self.allocator)
	delete(self.hash, self.allocator)
	self^ = {}
}

// `allocator` is the one that `self` was built from.
tile_set_destroy :: proc(self: ^Tile_Set, allocator := context.allocator) {
	delete(self.archive, allocator)
	self^ = {}
}

// `allocator` is the one that `self` was built from.
file_destroy :: proc(self: ^File, allocator := context.allocator) {
	delete(self.path, allocator)
	delete(self.sha256, allocator)
	self^ = {}
}

// What `manifest_current` gives, made at its first call.
@(private = "file")
shared_manifest: struct {
	once:     sync.Once, // makes `manifest`, from `support.process_allocator()`
	manifest: Manifest, // Owned.
}

// The manifest this harness was built with. Borrowed: valid for the process.
@(require_results)
manifest_current :: proc() -> ^Manifest {
	sync.once_do(
		&shared_manifest.once,
		proc() {
			manifest, err := manifest_parse(MANIFEST, support.process_allocator())
			// lint: panic (only for a build whose embedded fixtures.json is no manifest)
			fmt.ensuref(err == nil, "upstream/tools/bench/fixtures.json is a manifest: %s", err.? or_else "")
			shared_manifest.manifest = manifest
		},
	)
	return &shared_manifest.manifest
}

// Parses a manifest, refusing a path that could leave the snapshot's
// directory and a tile set whose archive it doesn't list.
//
// Returns memory from `allocator`; free it with `manifest_destroy`. The error
// text lives in temp memory.
@(require_results)
manifest_parse :: proc(text: []u8, allocator := context.allocator) -> (manifest: Manifest, err: Maybe(string)) {
	json_err: serde_json.Error
	if manifest, json_err = serde_json.read_document(string(text), manifest_from_json, allocator); json_err != nil {
		return {}, fmt.tprintf("the manifest: %s", serde_json.error_text(json_err))
	}
	if check_err := manifest_check(&manifest); check_err != nil {
		manifest_destroy(&manifest)
		return {}, check_err
	}
	hash: sha2.Context_256
	sha2.init_256(&hash)
	sha2.update(&hash, text)
	digest: [sha2.DIGEST_SIZE_256]u8
	sha2.final(&hash, digest[:])
	manifest.hash = string(hex.encode(digest[:], allocator))
	return manifest, nil
}

// `manifest_parse`'s checks of a manifest that is well-formed. The error text
// lives in temp memory.
@(private = "file")
manifest_check :: proc(manifest: ^Manifest) -> Maybe(string) {
	for file in manifest.files {
		if file.path == "" || strings.index_byte(file.path, '\\') >= 0 || !path_is_normal(file.path) {
			b := strings.builder_make(context.temp_allocator)
			strings.write_string(&b, "the manifest names a file outside the snapshot: ")
			support.write_rust_debug_str(&b, file.path)
			return strings.to_string(b)
		}
	}
	it := mln_style.sorted_map_iter(&manifest.tile_sets)
	for name, set in mln_style.sorted_map_iter_next(&it) {
		if manifest_file(manifest, set.archive) == nil {
			return fmt.tprintf("the manifest doesn't list %s's archive, %s", name, set.archive)
		}
	}
	if !strings.has_suffix(manifest.base_url, "/") {
		return fmt.tprintf("the manifest's base URL %s doesn't end in /", manifest.base_url)
	}
	return nil
}

// Whether `path` leads to a place below where it starts: it isn't absolute, and
// has no `..` and no leading `.` component. Empty components and other `.` ones
// change nothing.
@(private = "file")
path_is_normal :: proc(path: string) -> bool {
	if strings.has_prefix(path, "/") {
		return false
	}
	rest := path
	for first := true;; first = false {
		component, after, more := support.split_once(rest, "/")
		if component == ".." || (component == "." && first) {
			return false
		}
		if !more {
			return true
		}
		rest = after
	}
}

// The file at `path` in the snapshot; nil when the manifest doesn't list it.
// Borrowed: valid until the manifest is destroyed.
@(require_results)
manifest_file :: proc(self: ^Manifest, path: string) -> ^File {
	for &file in self.files {
		if file.path == path {
			return &file
		}
	}
	return nil
}

// The directory that holds the installed snapshots: `$MLN_BENCH_FIXTURES`
// if it's set, else `mln-rs/bench-fixtures` in the user's cache directory
// (`~/Library/Caches` on macOS).
//
// Returns memory from `allocator`; the error text is a constant.
@(require_results)
cache_root :: proc(allocator := context.allocator) -> (path: string, err: Maybe(string)) {
	return cache_root_from(environment_variable, allocator)
}

// The environment variable `name`, in temp memory; `ok` is false when it isn't
// set or is empty.
@(private = "file")
environment_variable :: proc(name: string) -> (value: string, ok: bool) {
	value, ok = os.lookup_env(name, context.temp_allocator)
	return value, ok && value != ""
}

// `var` gives a variable's value, which may live in temp memory; `ok` is false
// when it isn't set.
@(private, require_results)
cache_root_from :: proc(
	var: proc(name: string) -> (value: string, ok: bool),
	allocator := context.allocator,
) -> (
	path: string,
	err: Maybe(string),
) {
	if dir, ok := var(CACHE_VARIABLE); ok {
		return strings.clone(dir, allocator), nil
	}
	cache := user_cache_from(var, context.temp_allocator) or_return
	return support.path_join(cache, "bench-fixtures", allocator), nil
}

// `mln-rs` in the user's cache directory, which every checkout of the user
// shares.
//
// Returns memory from `allocator`; the error text is a constant.
@(require_results)
user_cache :: proc(allocator := context.allocator) -> (path: string, err: Maybe(string)) {
	return user_cache_from(environment_variable, allocator)
}

@(private = "file", require_results)
user_cache_from :: proc(
	var: proc(name: string) -> (value: string, ok: bool),
	allocator := context.allocator,
) -> (
	path: string,
	err: Maybe(string),
) {
	cache: string
	when ODIN_OS == .Windows {
		local, ok := var("LOCALAPPDATA")
		if !ok {
			return "", "LOCALAPPDATA isn't set"
		}
		cache = local
	} else {
		DIRECTORY :: "Library/Caches" when ODIN_OS == .Darwin else ".cache"
		when ODIN_OS != .Darwin {
			cache, _ = var("XDG_CACHE_HOME")
		}
		if cache == "" {
			home, ok := var("HOME")
			if !ok {
				return "", "HOME isn't set"
			}
			cache = support.path_join(home, DIRECTORY, context.temp_allocator)
		}
	}
	return support.path_join(cache, "mln-rs", allocator), nil
}

// Reads the tile sets by name. The last one of a name that is given twice
// counts.
//
// Returns memory from `allocator`; free it with `mln_style.sorted_map_destroy`.
@(private)
tile_sets_from_json :: proc(
	source: serde_json.Source,
	allocator := context.allocator,
) -> (
	sets: mln_style.Sorted_Map(string, Tile_Set),
	err: serde_json.Error,
) {
	r := serde_json.map_reader_begin(source, "a map") or_return
	sets = mln_style.sorted_map_make(
		string,
		Tile_Set,
		destroy_k = proc(key: ^string) {delete(key^)},
		destroy_v = proc(value: ^Tile_Set) {tile_set_destroy(value)},
		allocator = allocator,
	)
	for key, value in serde_json.map_reader_next(&r) {
		set: Tile_Set
		if set, r.err = tile_set_from_json(value, allocator); r.err != nil {
			break
		}
		old, _ := mln_style.sorted_map_insert(&sets, strings.clone(key, allocator), set)
		tile_set_destroy(&old, allocator)
	}
	if err = serde_json.map_reader_end(&r); err != nil {
		mln_style.sorted_map_destroy(&sets)
		return {}, err
	}
	return sets, nil
}
