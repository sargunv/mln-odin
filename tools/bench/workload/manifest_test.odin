#+test
#+private file
package mln_tools_bench_workload

import "core:crypto/sha2"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

import mln_style "mln:style"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

@(test)
manifest__tests__a_path_outside_the_snapshot_is_refused :: proc(t: ^testing.T) {
	testkit.begin(t)
	for path in ([]string{"../a", "/a", "a/../../b", "a\\b", ""}) {
		text := serde_json.json_object(
			{"snapshot", "test"},
			{"base_url", "https://example.com/"},
			{"tile_sets", serde_json.json_object()},
			{"files", serde_json.json_array(serde_json.json_object({"path", path}, {"size", u64(0)}, {"sha256", ""}))},
		)
		defer serde_json.value_destroy(&text)
		manifest, err := manifest_parse(transmute([]u8)serde_json.to_string(text, context.temp_allocator))
		defer manifest_destroy(&manifest)
		testing.expect(t, err != nil, path)
	}
}

@(test)
manifest__tests__the_checked_in_manifest_names_a_complete_snapshot :: proc(t: ^testing.T) {
	testkit.begin(t)
	manifest := manifest_current()
	hash: sha2.Context_256
	sha2.init_256(&hash)
	sha2.update(&hash, MANIFEST)
	digest: [sha2.DIGEST_SIZE_256]u8
	sha2.final(&hash, digest[:])
	testing.expect_value(t, manifest.hash, string(hex.encode(digest[:], context.temp_allocator)))
	testing.expect(t, strings.has_suffix(manifest.base_url, fmt.tprintf("/%s/", manifest.snapshot)))
	for name in ([]string{"street", "street-mlt", "world", "cjk"}) {
		set, ok := mln_style.sorted_map_index(&manifest.tile_sets, name)
		if !testing.expect(t, ok, name) {
			continue
		}
		testing.expectf(t, manifest_file(manifest, set.archive) != nil, "%s's archive", name)
	}
	testing.expect(t, manifest_file(manifest, "styles/liberty.json") != nil)
}

// A variable of the test's environment.
Var :: struct {
	name:  string,
	value: string,
}

// The value that `vars` gives `name`.
var :: proc(vars: []Var, name: string) -> (value: string, ok: bool) {
	for v in vars {
		if v.name == name {
			return v.value, true
		}
	}
	return "", false
}

@(test)
manifest__tests__the_cache_is_per_user_unless_the_variable_names_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	named, named_err := cache_root_from(proc(name: string) -> (value: string, ok: bool) {
		return var({{CACHE_VARIABLE, "/fixtures"}, {"HOME", "/home/a"}}, name)
	})
	defer delete(named)
	testing.expect_value(t, named_err, nil)
	testing.expect_value(t, named, "/fixtures")
	home, home_err := cache_root_from(proc(name: string) -> (value: string, ok: bool) {
		return var({{"HOME", "/home/a"}, {"LOCALAPPDATA", "C:\\Local"}}, name)
	})
	defer delete(home)
	testing.expect_value(t, home_err, nil)
	when ODIN_OS == .Windows {
		testing.expect_value(t, home, "C:\\Local/mln-rs/bench-fixtures")
	} else {
		testing.expect_value(t, home, "/home/a" + CACHES + "/mln-rs/bench-fixtures")
	}
	when ODIN_OS != .Windows && ODIN_OS != .Darwin {
		xdg, xdg_err := cache_root_from(proc(name: string) -> (value: string, ok: bool) {
			return var({{"HOME", "/home/a"}, {"XDG_CACHE_HOME", "/xdg"}}, name)
		})
		defer delete(xdg)
		testing.expect_value(t, xdg_err, nil)
		testing.expect_value(t, xdg, "/xdg/mln-rs/bench-fixtures")
	}
}

// The variable that a user's caches are found by, and where they are from its value.
HOME :: "LOCALAPPDATA" when ODIN_OS == .Windows else "HOME"
CACHES :: "" when ODIN_OS == .Windows else "/Library/Caches" when ODIN_OS == .Darwin else "/.cache"

// Each text gives the manifest or the error that the oracle gives.
@(test)
port__manifest__parses_as_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden, read_err := os.read_entire_file(
		testkit.package_file("testdata/tool-bench-workload-01/manifests.json"),
		context.temp_allocator,
	)
	if !testing.expect_value(t, read_err, nil) {
		return
	}
	cases, json_err := serde_json.from_slice(golden, context.temp_allocator)
	testing.expect(t, json_err == nil)
	array, _ := cases.(serde_json.Array)
	testing.expect(t, len(array) > 0)
	for case_ in array {
		text, _ := serde_json.value_index(case_, "text").(string)
		manifest, err := manifest_parse(transmute([]u8)text)
		defer manifest_destroy(&manifest)
		expected_err, _ := serde_json.value_index(case_, "err").(string)
		testing.expect_value(t, err.? or_else "", expected_err)
		expected, is_ok := serde_json.value_get(case_, "ok")
		testing.expect_value(t, err == nil, is_ok)
		if err != nil {
			continue
		}
		// What the oracle writes of a manifest.
		context.allocator = context.temp_allocator
		sets := serde_json.json_array()
		it := mln_style.sorted_map_iter(&manifest.tile_sets)
		for name, set in mln_style.sorted_map_iter_next(&it) {
			area := serde_json.json_array(set.area[0], set.area[1], set.area[2], set.area[3])
			append(&sets.(serde_json.Array), serde_json.json_array(name, set.archive, area))
		}
		files := serde_json.json_array()
		for file in manifest.files {
			append(&files.(serde_json.Array), serde_json.json_array(file.path, file.size, file.sha256))
		}
		actual := serde_json.json_object(
			{"snapshot", manifest.snapshot},
			{"base_url", manifest.base_url},
			{"tile_sets", sets},
			{"files", files},
			{"hash", manifest.hash},
		)
		testing.expect_value(t, serde_json.to_string(actual), serde_json.to_string(expected))
	}
}

@(test)
port__manifest__without_a_home_there_is_no_cache :: proc(t: ^testing.T) {
	testkit.begin(t)
	unset :: proc(name: string) -> (value: string, ok: bool) {return}
	path, err := cache_root_from(unset)
	testing.expect_value(t, path, "")
	testing.expect_value(t, err.? or_else "", HOME + " isn't set")
}

// An empty variable is one that isn't set, and the snapshot is looked for in
// the cache of the process's own environment.
@(test)
port__manifest__an_empty_variable_names_no_cache :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.in_child_run() {
		run, ok := testkit.child_run(t, {#procedure}, {CACHE_VARIABLE + "=", "XDG_CACHE_HOME=", HOME + "=/home/a"})
		if !ok do return
		testing.expectf(t, run.exited && run.exit_code == 0, "%s", run.output)
		return
	}
	user, user_err := user_cache()
	defer delete(user)
	testing.expect_value(t, user_err, nil)
	testing.expect_value(t, user, "/home/a" + CACHES + "/mln-rs")
	root, root_err := cache_root()
	defer delete(root)
	testing.expect_value(t, root_err, nil)
	testing.expect_value(t, root, "/home/a" + CACHES + "/mln-rs/bench-fixtures")
	snapshot, err := snapshot_find()
	defer snapshot_destroy(&snapshot)
	testing.expectf(t, strings.contains(err.? or_else "", root), "%v", err)
}

// The errors of texts that a JSON golden can't hold, or that name characters
// that print escaped.
@(test)
port__manifest__odd_bytes_are_rust_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		text: string,
		err:  string,
	}
	FILE :: `{"snapshot": "s", "base_url": "u/", "tile_sets": {}, "files": [["`
	for case_ in ([]Case{{"{\"snapshot\": \"\xff\"}", "the manifest: invalid unicode code point at line 1 column 15"}, {"\xef\xbb\xbf{}", "the manifest: expected value at line 1 column 1"}, {"{\"snap\xc3\": 1}", "the manifest: invalid unicode code point at line 1 column 7"}, {FILE + `a", 18446744073709551616, ""]]}`, "the manifest: invalid type: floating point `1.8446744073709552e+19`, expected u64 at line 1 column 89"}, {FILE + `a", -0, ""]]}`, "the manifest: invalid type: floating point `-0.0`, expected u64 at line 1 column 71"}, {FILE + "\u00e9/\u202e" + `\\\u0000'", 18446744073709551615, ""]]}`, `the manifest names a file outside the snapshot: "é/\u{202e}\\\0'"`}}) {
		manifest, err := manifest_parse(transmute([]u8)case_.text)
		defer manifest_destroy(&manifest)
		testing.expect_value(t, err.? or_else "", case_.err)
	}
}
