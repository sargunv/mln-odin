package mln_support_testkit

import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"

// The start of a temporary directory's name, the tempfile crate's; the random
// part follows it.
@(private)
TEMP_PREFIX :: ".tmp"

// A new, empty directory that `temp_dir_destroy` removes with everything in it.
Temp_Dir :: struct {
	path:      string, // Owned.
	allocator: runtime.Allocator,
}

// A new directory in the system's temporary directory (`$TMPDIR`). Returns
// memory from `allocator`; free it with `temp_dir_destroy`.
temp_dir_make :: proc(allocator := context.allocator) -> (dir: Temp_Dir, err: os.Error) {
	path := os.make_directory_temp("", TEMP_PREFIX + "*", context.temp_allocator) or_return
	dir.path = os.replace_path_separators(path, '/', allocator) or_return
	dir.allocator = allocator
	return
}

// Removes the directory and its contents, ignoring errors, and frees the path.
// One already destroyed is allowed. Nil is allowed.
temp_dir_destroy :: proc(dir: ^Temp_Dir) {
	if dir == nil || dir.path == "" {
		return
	}
	_ = os.remove_all(dir.path)
	delete(dir.path, dir.allocator)
	dir^ = {}
}

// A new temporary directory that lives until the test ends: the test's
// cleanup removes it, whether the test passes, fails, panics or times out.
// A directory that can't be made fails the test and ends it. The path is
// valid until the test ends.
temp_dir :: proc(t: ^testing.T, loc := #caller_location) -> string {
	dir, err := temp_dir_make(context.allocator)
	if err != nil {
		testing.fail_now(
			t,
			strings.concatenate(
				{"could not make a temporary directory: ", os.error_string(err)},
				context.temp_allocator,
			),
			loc,
		)
	}
	owned := new_clone(dir)
	testing.cleanup(t, proc(data: rawptr) {
			owned := (^Temp_Dir)(data)
			allocator := owned.allocator
			temp_dir_destroy(owned)
			free(owned, allocator)
		}, owned)
	return owned.path
}
