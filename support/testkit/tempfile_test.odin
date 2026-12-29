#+test
#+private file
package mln_support_testkit

import "core:log"
import "core:os"
import "core:strings"
import "core:testing"

// Destroying a temporary directory removes it with its contents; destroying
// it again does nothing.
@(test)
port__testkit__temp_dir_destroy_removes_the_directory_and_its_contents :: proc(t: ^testing.T) {
	begin(t)
	dir, err := temp_dir_make()
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect(t, os.is_dir(dir.path))
	testing.expect(t, strings.has_prefix(os.base(dir.path), TEMP_PREFIX))

	nested, _ := os.join_path({dir.path, "nested"}, context.temp_allocator)
	testing.expect_value(t, os.make_directory(nested), nil)
	file, _ := os.join_path({nested, "data.bin"}, context.temp_allocator)
	testing.expect_value(t, os.write_entire_file(file, []byte{1, 2, 3}), nil)

	path := strings.clone(dir.path, context.temp_allocator)
	temp_dir_destroy(&dir)
	testing.expect(t, !os.exists(path))
	testing.expect_value(t, dir, Temp_Dir{})
	temp_dir_destroy(&dir)
	temp_dir_destroy(nil)
}

// A test's temporary directory is gone once the test ends, whether it passed
// or ended early on a failure.
@(test)
port__testkit__a_tests_temp_dir_is_removed_when_the_test_ends :: proc(t: ^testing.T) {
	begin(t)
	if !require_service(t, HAS_THREAD_END, "the end of another thread") {
		return
	}
	run, ok := child_run(
		t,
		{"port__testkit__fixture__temp_dir_then_pass", "port__testkit__fixture__temp_dir_then_fail_now"},
	)
	if !ok {
		return
	}
	testing.expectf(t, run.exited && run.exit_code == 1, "the child exited with %d:\n%s", run.exit_code, run.output)
	expect_output(t, run, "1 test failed.")
	paths := 0
	for line in strings.split_lines_iterator(&run.output) {
		_, _, path := strings.partition(line, "temp dir: ")
		if path == "" {
			continue
		}
		paths += 1
		testing.expectf(t, !os.exists(path), "%s outlived its test", path)
	}
	testing.expect_value(t, paths, 2)
}

@(test)
port__testkit__fixture__temp_dir_then_pass :: proc(t: ^testing.T) {
	begin(t)
	if !in_child_run() {
		return
	}
	dir := temp_dir(t)
	file, _ := os.join_path({dir, "file"}, context.temp_allocator)
	testing.expect_value(t, os.write_entire_file(file, "x"), nil)
	log.infof("temp dir: %s", dir)
}

@(test)
port__testkit__fixture__temp_dir_then_fail_now :: proc(t: ^testing.T) {
	begin(t)
	if !in_child_run() {
		return
	}
	dir := temp_dir(t)
	log.infof("temp dir: %s", dir)
	testing.fail_now(t, "ending the test early")
}
