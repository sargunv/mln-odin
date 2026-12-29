package mln_support_testkit

import "core:os"
import "core:strings"
import "core:testing"

// Hides the system's shared libraries `names` (`libcurl.so.4`) from a child
// process, on Linux: `env`, for `child_run`, makes the loader find a file in the
// place of each that isn't a library, whether or not the system has it. It is
// valid until the test ends.
hidden_libraries :: proc(t: ^testing.T, names: []string, loc := #caller_location) -> (env: string) {
	directory := temp_dir(t, loc)
	for name in names {
		path := strings.concatenate({directory, "/", name}, context.temp_allocator)
		err := os.write_entire_file(path, "not a library")
		testing.expectf(t, err == nil, "%s: %v", path, os.error_string(err), loc = loc)
	}
	return strings.concatenate({"LD_LIBRARY_PATH=", directory}, context.temp_allocator)
}
