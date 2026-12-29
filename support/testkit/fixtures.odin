package mln_support_testkit

// Paths of the files that tests read, in place in the repository. They have a `/`
// between directories on every system.

import "base:runtime"
import "core:os"
import "core:path/slashpath"
import "core:strings"
import "core:testing"

// The environment variable that points fixture paths at another copy of the
// repository, such as one on a device.
REPO_ROOT_ENV :: "MLN_TEST_REPO_ROOT"

// The repository this package was compiled from, whose root is the collection's,
// found from this file's own directory, `<repo>/support/testkit`.
@(private = "file")
compiled_repo_root :: proc() -> string {
	return os.dir(os.dir(strings.trim_right(#directory, "/")))
}

// The repository root the tests read fixtures from: `MLN_TEST_REPO_ROOT` when
// set and not empty, else the repository this package was compiled from.
// Returns memory from `allocator`.
repo_root :: proc(allocator := context.temp_allocator) -> string {
	root := os.get_env(REPO_ROOT_ENV, allocator)
	if root != "" {
		return root
	}
	delete(root, allocator)
	return strings.clone(compiled_repo_root(), allocator)
}

// The path of the file `rel` of the crate at `crate_dir`: one of mln-rs, by its
// path there, such as "crates/core/engine", whose files are in `upstream/`, or a
// package of `third_party/`, by its path here. Without a `crate_dir`, `rel` has
// the whole path. Returns memory from `allocator`.
crate_file :: proc(crate_dir: string, rel: string, allocator := context.temp_allocator) -> string {
	root := repo_root(context.temp_allocator)
	here := strings.has_prefix(crate_dir if crate_dir != "" else rel, "third_party/")
	return slashpath.join({root, "" if here else "upstream", crate_dir, rel}, allocator)
}

// The path of `rel` beside the calling file, such as "testdata/x.json". Under
// `MLN_TEST_REPO_ROOT` it is the same place in that copy of the repository.
// Returns memory from `allocator`.
package_file :: proc(rel: string, allocator := context.temp_allocator, loc := #caller_location) -> string {
	dir := os.dir(loc.file_path)
	compiled := compiled_repo_root()
	override := os.get_env(REPO_ROOT_ENV, context.temp_allocator)
	if override != "" &&
	   strings.has_prefix(dir, compiled) &&
	   (len(dir) == len(compiled) || dir[len(compiled)] == '/') {
		return slashpath.join({override, dir[len(compiled):], rel}, allocator)
	}
	return slashpath.join({dir, rel}, allocator)
}

// Reads the file `rel` of the crate at `crate_dir` (see `crate_file`). A file
// that can't be read fails the test with its path and the error, and returns
// `ok = false`. Returns memory from `allocator`; free it with `delete`.
read_crate_file :: proc(
	t: ^testing.T,
	crate_dir: string,
	rel: string,
	allocator := context.allocator,
	loc := #caller_location,
) -> (
	data: []byte,
	ok: bool,
) {
	return read_fixture(t, crate_file(crate_dir, rel, context.temp_allocator), allocator, loc)
}

// Reads the file `rel` beside the calling file (see `package_file`), as
// `read_crate_file` does a crate's.
read_package_file :: proc(
	t: ^testing.T,
	rel: string,
	allocator := context.allocator,
	loc := #caller_location,
) -> (
	data: []byte,
	ok: bool,
) {
	return read_fixture(t, package_file(rel, context.temp_allocator, loc), allocator, loc)
}

@(private = "file")
read_fixture :: proc(
	t: ^testing.T,
	path: string,
	allocator: runtime.Allocator,
	loc: runtime.Source_Code_Location,
) -> (
	data: []byte,
	ok: bool,
) {
	err: os.Error
	data, err = os.read_entire_file(path, allocator)
	if err != nil {
		testing.expectf(t, false, "could not read the fixture %s: %v", path, os.error_string(err), loc = loc)
		return nil, false
	}
	return data, true
}
