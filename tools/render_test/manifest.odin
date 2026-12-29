package mln_tools_render_test

// A manifest names the suites a run's tests come from and what the run expects
// of them:
//
//	{
//	  "suites": ["../testdata/mln-rs", "../testdata/style-spec"],
//	  "assets": ["../testdata/assets", "../testdata/style-spec/assets"],
//	  "expectations": "../expectations",
//	  "allowed": ["../allowed.json"],
//	  "ignores": ["../ignores/all.json"],
//	  "level_of_detail": "gl-js"
//	}
//
// Paths are relative to the manifest. A suite is a directory of tests in
// `tests/`, each a directory with a `style.json`, and of the files they load in
// `assets/`. A test's id is its directory's path under `tests/`. A test loads a
// `local://` URL from its own suite's assets, then from the directories of
// `assets` in order. It doesn't load another suite's assets, whose files could
// stand in for ones that its suite means to be missing.
//
// `expectations` holds more expected images and results of tests, by test id: a
// test passes if it matches any of its own or these. Its `reasons.json` maps
// each test id there to why mln-rs means to draw what they show rather than what
// the test's own show. An `allowed` file maps test ids to `{"allowed":
// <fraction>, "reason": "..."}`, the fraction of pixels that may differ in place
// of the test's own. An ignore file maps test ids to why they are expected to
// fail; a test whose reason starts with "skip" doesn't run. `level_of_detail`
// says whose level of detail the tests' expected images show
// (`Level_Of_Detail`): GL JS's unless it says the map's.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"

import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"
import common "mln:tools/common"

// Whose level of detail a manifest's expected images show.
// derive(Json)
Level_Of_Detail :: enum {
	// GL JS's, as the images of the style spec's suite do: the runner sets the
	// map's zoom tolerance to what GL JS does for each view.
	Gl_Js, // json:"gl-js"
	// The map's own, with the zoom tolerance a map starts with: images that
	// mln-rs drew with its defaults.
	Map,
}

// A manifest, as its file holds it. It owns its strings and arrays, all from one
// allocator.
// derive(Json(deny_unknown))
@(private)
Manifest_File :: struct {
	suites:          [dynamic]string `json:",path"`, // Owned.
	assets:          [dynamic]string `json:",optional,path"`, // Owned.
	expectations:    Maybe(string) `json:",path"`, // Owned.
	allowed:         [dynamic]string `json:",optional,path"`, // Owned.
	ignores:         [dynamic]string `json:",optional,path"`, // Owned.
	level_of_detail: Level_Of_Detail `json:",optional"`,
}

// Frees what `self` owns, which came from `allocator`.
@(private)
manifest_file_destroy :: proc(self: ^Manifest_File, allocator := context.allocator) {
	strings_destroy(&self.suites)
	strings_destroy(&self.assets)
	maybe_string_destroy(&self.expectations, allocator)
	strings_destroy(&self.allowed)
	strings_destroy(&self.ignores)
	self^ = {}
}

// An entry of an `allowed` file.
// derive(Json(deny_unknown))
@(private)
Allowed :: struct {
	allowed: f64,
	// Documents the value in the file.
	reason:  string, // Owned.
}

// Frees what `self` owns, which came from `allocator`.
@(private)
allowed_destroy :: proc(self: ^Allowed, allocator := context.allocator) {
	delete(self.reason, allocator)
	self^ = {}
}

// A test of a manifest's suites, with what the manifest expects of it.
//
// It owns its strings and arrays, from its `allocator`. Free it with
// `test_case_destroy`.
// derive(Json)
Test_Case :: struct {
	// The test's directory under its suite's `tests/`.
	id:              string, // Owned.
	// The test's directory.
	dir:             string `json:",path"`, // Owned.
	// The directories that `local://` URLs load from, in order.
	assets:          [dynamic]string `json:",path"`, // Owned.
	// The directory of the manifest's expectations of this test, if it has one.
	expectations:    Maybe(string) `json:",path"`, // Owned.
	// The fraction of pixels that may differ, in place of the test's own.
	allowed:         Maybe(f64),
	// Why the test is expected to fail, if it is.
	ignored:         Maybe(string), // Owned.
	// Whose level of detail the test's expected images show.
	level_of_detail: Level_Of_Detail `json:",optional"`,
	allocator:       runtime.Allocator, // Of the strings and arrays above.
}

// Returns memory from `allocator`; free it with `test_case_destroy`.
@(require_results)
test_case_clone :: proc(self: ^Test_Case, allocator := context.allocator) -> Test_Case {
	copied := self^
	copied.id = strings.clone(self.id, allocator)
	copied.dir = strings.clone(self.dir, allocator)
	copied.assets = strings_clone(self.assets[:], allocator)
	copied.expectations = maybe_string_clone(self.expectations, allocator)
	copied.ignored = maybe_string_clone(self.ignored, allocator)
	copied.allocator = allocator
	return copied
}

test_case_destroy :: proc(self: ^Test_Case) {
	delete(self.id, self.allocator)
	delete(self.dir, self.allocator)
	strings_destroy(&self.assets)
	maybe_string_destroy(&self.expectations, self.allocator)
	maybe_string_destroy(&self.ignored, self.allocator)
	self^ = {}
}

// Whether the test doesn't run: its ignore reason starts with "skip".
@(require_results)
test_case_skipped :: proc(self: ^Test_Case) -> bool {
	reason, ignored := self.ignored.?
	return ignored && strings.has_prefix(reason, "skip")
}

// The test's expected images or results, the files whose names start with
// "expected" and end with `extension`: its own, then the manifest's. Returns
// memory from `allocator`: free each path, then the array, with `delete`.
@(require_results)
test_case_expected_files :: proc(
	self: ^Test_Case,
	extension: string,
	allocator := context.allocator,
) -> [dynamic]string {
	files := test_case_own_expected_files(self, extension, allocator)
	if expectations, ok := self.expectations.?; ok {
		more := expected_files(expectations, extension, allocator)
		append(&files, ..more[:])
		delete(more)
	}
	return files
}

// The test's own expected images or results, without the manifest's. Returns
// memory from `allocator`: free each path, then the array, with `delete`.
@(require_results)
test_case_own_expected_files :: proc(
	self: ^Test_Case,
	extension: string,
	allocator := context.allocator,
) -> [dynamic]string {
	return expected_files(self.dir, extension, allocator)
}

// The tests of the manifest at `path`, sorted by id.
//
// Fails when the manifest or a file it names doesn't read or parse, two suites
// have a test of the same id, or an ignore, allowed or expectation names a test
// that no suite has; the text lives in temp memory. Returns memory from
// `allocator`: free each test with `test_case_destroy`, then the array.
@(require_results)
load :: proc(path: string, allocator := context.allocator) -> (tests: [dynamic]Test_Case, err: Maybe(string)) {
	base, _ := support.path_parent(path)
	manifest := read_json(path, manifest_file_from_json, allocator) or_return
	defer manifest_file_destroy(&manifest, allocator)
	suites := make([dynamic]string, 0, len(manifest.suites), context.temp_allocator)
	for suite in manifest.suites {
		append(&suites, support.path_join(base, suite, context.temp_allocator))
	}
	assets := make([dynamic]string, 0, len(manifest.assets), context.temp_allocator)
	for dir in manifest.assets {
		append(&assets, support.path_join(base, dir, context.temp_allocator))
	}

	// In the order of the suites; the end sorts it.
	found := make([dynamic]Test_Case, allocator)
	kept := false
	defer if !kept {
		support.destroy_list(&found, test_case_destroy)
	}
	index := make(map[string]int, allocator) // Its keys are the tests' ids.
	defer delete(index)
	for suite in suites {
		root := support.path_join(suite, "tests", context.temp_allocator)
		if !os.is_directory(root) {
			// The style spec's suite is downloaded, not checked in.
			return nil, fmt.tprintf(
				"%s is missing: `mise deps install --force style-spec` downloads the style spec's tests",
				root,
			)
		}
		dirs := make([dynamic]string, allocator)
		defer strings_destroy(&dirs)
		if e := find_tests(root, &dirs); e != nil {
			return nil, common.path_error(root, e)
		}
		own_assets := support.path_join(suite, "assets", context.temp_allocator)
		test_assets := make([dynamic]string, 0, 1 + len(assets), context.temp_allocator)
		if os.is_directory(own_assets) {
			append(&test_assets, own_assets)
		}
		for dir in assets {
			if !support.path_equal(dir, own_assets) {
				append(&test_assets, dir)
			}
		}
		for &dir in dirs {
			id := test_id(root, dir, allocator)
			if other, twice := index[id]; twice {
				defer delete(id, allocator)
				return nil, fmt.tprintf("%s is a test of two suites: %s and %s", id, found[other].dir, suite)
			}
			index[id] = len(found)
			append(
				&found,
				Test_Case {
					id = id,
					dir = dir,
					assets = strings_clone(test_assets[:], allocator),
					level_of_detail = manifest.level_of_detail,
					allocator = allocator,
				},
			)
			dir = ""
		}
	}

	unknown := make([dynamic]string, context.temp_allocator)
	for ignores in manifest.ignores {
		file := support.path_join(base, ignores, context.temp_allocator)
		reasons := read_json(file, reasons_from_json, allocator) or_return
		defer mln_style.sorted_map_destroy(&reasons)
		it := mln_style.sorted_map_iter(&reasons)
		for id, reason in mln_style.sorted_map_iter_next(&it) {
			at, known := index[id]
			if !known {
				append(&unknown, fmt.tprintf("%s (in %s)", id, file))
				continue
			}
			if found[at].ignored != nil {
				return nil, fmt.tprintf("%s is ignored twice, the second time in %s", id, file)
			}
			found[at].ignored = strings.clone(reason^, allocator)
		}
	}
	for allowed_file in manifest.allowed {
		file := support.path_join(base, allowed_file, context.temp_allocator)
		entries := read_json(file, allowances_from_json, allocator) or_return
		defer mln_style.sorted_map_destroy(&entries)
		it := mln_style.sorted_map_iter(&entries)
		for id, allowed in mln_style.sorted_map_iter_next(&it) {
			if at, known := index[id]; known {
				found[at].allowed = allowed.allowed
			} else {
				append(&unknown, fmt.tprintf("%s (in %s)", id, file))
			}
		}
	}
	if expectations, ok := manifest.expectations.?; ok {
		root := support.path_join(base, expectations, context.temp_allocator)
		reasons_file := support.path_join(root, "reasons.json", context.temp_allocator)
		reasons := read_json(reasons_file, reasons_from_json, allocator) or_return
		defer mln_style.sorted_map_destroy(&reasons)
		dirs := make([dynamic]string, allocator)
		defer strings_destroy(&dirs)
		if e := find_expectations(root, &dirs); e != nil {
			return nil, common.path_error(root, e)
		}
		for &dir in dirs {
			id := test_id(root, dir, context.temp_allocator)
			reason, has_reason := mln_style.sorted_map_remove(&reasons, id)
			defer delete(reason, allocator)
			if !has_reason || support.trim(reason) == "" {
				return nil, fmt.tprintf("%s has expected images in %s but no reason in reasons.json", id, root)
			}
			if at, known := index[id]; known {
				found[at].expectations = dir
				dir = ""
			} else {
				append(&unknown, fmt.tprintf("%s (in %s)", id, root))
			}
		}
		if len(reasons.keys) > 0 {
			return nil, fmt.tprintf(
				"%s gives a reason for %s, which has no expected images there",
				reasons_file,
				reasons.keys[0],
			)
		}
	}
	if len(unknown) > 0 {
		names := strings.join(unknown[:], ", ", context.temp_allocator)
		return nil, fmt.tprintf("the manifest names tests that no suite has: %s", names)
	}
	kept = true
	slice.sort_by(found[:], proc(a, b: Test_Case) -> bool {return a.id < b.id})
	return found, nil
}

// The JSON file at `path`, read with `read`. The error text, which names the
// file, lives in temp memory. Returns memory from `allocator`.
@(private = "file", require_results)
read_json :: proc(
	path: string,
	read: proc(source: serde_json.Source, allocator: runtime.Allocator) -> ($T, serde_json.Error),
	allocator := context.allocator,
) -> (
	value: T,
	err: Maybe(string),
) {
	text, read_err := os.read_entire_file(path, allocator)
	if read_err != nil {
		return {}, common.path_error(path, read_err)
	}
	defer delete(text, allocator)
	json_err: serde_json.Error
	value, json_err = serde_json.read_document(string(text), read, allocator)
	if json_err != nil {
		return {}, fmt.tprintf("%s: %s", path, serde_json.error_text(json_err))
	}
	return value, nil
}

// `dir`'s path under `root`, with `/` between its components. Returns memory
// from `allocator`; free it with `delete`.
@(private = "file", require_results)
test_id :: proc(root, dir: string, allocator := context.allocator) -> string {
	// A test is under its root, which `dir` starts with.
	rest := strings.trim_prefix(dir, root)
	parts := make([dynamic]string, context.temp_allocator)
	for part in support.path_component_next(&rest) {
		append(&parts, support.string_from_utf8_lossy(transmute([]u8)part))
	}
	return strings.join(parts[:], "/", allocator)
}

// Adds the directories under `dir` that hold a `style.json` to `found`, each
// path from the allocator of `found`.
@(private = "file", require_results)
find_tests :: proc(dir: string, found: ^[dynamic]string) -> os.Error {
	if os.is_file(support.path_join(dir, "style.json", context.temp_allocator)) {
		append(found, strings.clone(dir, found.allocator))
	}
	for entry in os.read_all_directory_by_path(dir, context.temp_allocator) or_return {
		path := support.path_join(dir, entry.name, context.temp_allocator)
		if os.is_directory(path) {
			find_tests(path, found) or_return
		}
	}
	return nil
}

// Adds the directories under `dir` that hold an expected image or result to
// `found`, each path from the allocator of `found`.
@(private = "file", require_results)
find_expectations :: proc(dir: string, found: ^[dynamic]string) -> os.Error {
	expects := false
	for entry in os.read_all_directory_by_path(dir, context.temp_allocator) or_return {
		path := support.path_join(dir, entry.name, context.temp_allocator)
		if os.is_directory(path) {
			find_expectations(path, found) or_return
		} else if _, ok := support.utf8_validate(transmute([]u8)entry.name);
		   ok && strings.has_prefix(entry.name, "expected") {
			expects = true
		}
	}
	if expects {
		append(found, strings.clone(dir, found.allocator))
	}
	return nil
}

// Whether the paths are equal in order, by `support.path_equal`.
@(private, require_results)
paths_equal :: proc(a, b: []string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for path, i in a {
		support.path_equal(path, b[i]) or_return
	}
	return true
}

// Returns memory from `allocator`; free it with `maybe_string_destroy`.
@(private, require_results)
maybe_string_clone :: proc(text: Maybe(string), allocator := context.allocator) -> Maybe(string) {
	value, ok := text.?
	if !ok {
		return nil
	}
	return strings.clone(value, allocator)
}

// Frees a string that came from `allocator` and leaves nil.
@(private)
maybe_string_destroy :: proc(text: ^Maybe(string), allocator := context.allocator) {
	if value, ok := text.?; ok {
		delete(value, allocator)
	}
	text^ = nil
}

// Returns memory from `allocator`; free it with `strings_destroy`.
@(private, require_results)
strings_clone :: proc(list: []string, allocator := context.allocator) -> [dynamic]string {
	copied := make([dynamic]string, 0, len(list), allocator)
	for text in list {
		append(&copied, strings.clone(text, allocator))
	}
	return copied
}

// Frees the strings of a list and the array, all from the array's allocator,
// and leaves nil.
@(private)
strings_destroy :: proc(list: ^[dynamic]string) {
	for text in list {
		delete(text, list.allocator)
	}
	delete(list^)
	list^ = nil
}

// An `ignores` file: the reason of each test by its id. Returns memory from
// `allocator`; free it with `mln_style.sorted_map_destroy`.
@(private = "file")
reasons_from_json :: proc(
	source: serde_json.Source,
	allocator := context.allocator,
) -> (
	result: mln_style.Sorted_Map(string, string),
	err: serde_json.Error,
) {
	return sorted_map_from_json(source, serde_json.read_string, proc(value: ^string) {delete(value^)}, allocator)
}

// An `allowed` file: its entries by the test's id. Returns memory from
// `allocator`; free it with `mln_style.sorted_map_destroy`.
@(private = "file")
allowances_from_json :: proc(
	source: serde_json.Source,
	allocator := context.allocator,
) -> (
	result: mln_style.Sorted_Map(string, Allowed),
	err: serde_json.Error,
) {
	return sorted_map_from_json(source, allowed_from_json, proc(value: ^Allowed) {allowed_destroy(value)}, allocator)
}

// An object with values that `read` reads, by key: of a key given twice, the last
// value. The map frees its keys, and its values with `destroy`. Returns memory
// from `allocator`; free it with `mln_style.sorted_map_destroy`.
@(private = "file")
sorted_map_from_json :: proc(
	source: serde_json.Source,
	read: proc(source: serde_json.Source, allocator: runtime.Allocator) -> ($V, serde_json.Error),
	destroy: proc(value: ^V),
	allocator: runtime.Allocator,
) -> (
	result: mln_style.Sorted_Map(string, V),
	err: serde_json.Error,
) {
	r := serde_json.map_reader_begin(source, "a map") or_return
	result = mln_style.sorted_map_make(string, V, proc(key: ^string) {delete(key^)}, destroy, allocator = allocator)
	for key, element in serde_json.map_reader_next(&r) {
		value: V
		if value, r.err = read(element, allocator); r.err != nil {
			break
		}
		if old, replaced := mln_style.sorted_map_insert(&result, strings.clone(key, allocator), value); replaced {
			support.destroy_with(&old, destroy, allocator)
		}
	}
	if err = serde_json.map_reader_end(&r); err != nil {
		mln_style.sorted_map_destroy(&result)
		return {}, err
	}
	return result, nil
}

// `{"secs": .., "nanos": ..}`.
@(private)
duration_to_json :: proc(self: ^time.Duration, s: ^serde_json.Serializer) {
	secs := u64(self^ / time.Second)
	nanos := u64(self^ % time.Second)
	serde_json.serializer_begin_object(s)
	serde_json.serializer_key(s, "secs")
	serde_json.serializer_u64(s, secs)
	serde_json.serializer_key(s, "nanos")
	serde_json.serializer_u64(s, nanos)
	serde_json.serializer_end_object(s)
}

// Reads what `duration_to_json` writes. A length past `time.Duration`'s range,
// 292 years, is its longest.
@(private)
duration_from_json :: proc(
	source: serde_json.Source,
	allocator := context.allocator,
) -> (
	result: time.Duration,
	err: serde_json.Error,
) {
	NANOS_PER_SEC :: 1_000_000_000
	r := serde_json.struct_reader_begin(
		source,
		"struct Duration",
		{{"secs", .Required}, {"nanos", .Required}},
		deny_unknown = true,
	) or_return
	secs: u64
	nanos: u32
	elements := 0
	for field, value in serde_json.struct_reader_next(&r) {
		switch field {
		case "secs":
			secs, r.err = serde_json.read_u64(value)
		case "nanos":
			nanos, r.err = serde_json.read_u32(value)
		}
		if r.err != nil {
			return {}, serde_json.struct_reader_end(&r)
		}
		elements += 1
	}
	if seq, ok := r.seq.?; ok && seq.err == nil && elements < 2 {
		// The message doesn't say how many elements a duration needs.
		r.err = serde_json.error_invalid_length(elements, "struct Duration")
	}
	if r.err == nil {
		if _, overflow := intrinsics.overflow_add(secs, u64(nanos / NANOS_PER_SEC)); overflow {
			r.err = serde_json.error_custom("overflow deserializing Duration")
		}
	}
	serde_json.struct_reader_end(&r) or_return
	total := u128(secs) * NANOS_PER_SEC + u128(nanos)
	return time.Duration(min(total, u128(max(i64)))), nil
}

@(private)
array2_u32_to_json :: proc(self: ^[2]u32, s: ^serde_json.Serializer) {
	serde_json.serializer_begin_array(s)
	for value in self {
		serde_json.serializer_element(s)
		serde_json.serializer_u64(s, u64(value))
	}
	serde_json.serializer_end_array(s)
}

@(private)
array2_u32_from_json :: proc(
	source: serde_json.Source,
	allocator := context.allocator,
) -> (
	result: [2]u32,
	err: serde_json.Error,
) {
	return serde_json.read_array(source, "a tuple of size 2", 2, serde_json.read_u32)
}
