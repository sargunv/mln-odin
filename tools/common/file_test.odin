#+test
#+private file
package mln_tools_common

import "core:os"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

@(test)
port__tools_common__an_error_names_what_it_is_about :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, path_error("a/b", nil), nil)
	testing.expect_value(t, path_error("a/b", .Not_Exist).?, "a/b: " + testkit.MISSING_FILE_TEXT)
	testing.expect_value(
		t,
		io_error_text(.Permission_Denied),
		"Access is denied. (os error 5)" when ODIN_OS == .Windows else "Permission denied (os error 13)",
	)
}

@(test)
port__tools_common__directories_that_exist_are_no_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	path := support.path_join(dir, "a/b/file", context.temp_allocator)

	testing.expect_value(t, make_parent_directory(path), nil)
	testing.expect_value(t, make_parent_directory(path), nil)
	testing.expect_value(t, make_parent_directory("file"), nil)
	testing.expect_value(t, os.write_entire_file(path, "text"), nil)
	testing.expect(t, make_directories(path) != nil, "a file is not a directory")
}

@(test)
port__tools_common__read_text_refuses_what_is_not_utf8 :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	path := support.path_join(dir, "file", context.temp_allocator)

	_, err := read_text(path)
	testing.expect_value(t, err.?, testkit.MISSING_FILE_TEXT)

	testing.expect_value(t, os.write_entire_file(path, "text"), nil)
	text: string
	text, err = read_text(path)
	defer delete(text)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, text, "text")

	testing.expect_value(t, os.write_entire_file(path, []u8{0xff}), nil)
	_, err = read_text(path)
	testing.expect_value(t, err.?, "stream did not contain valid UTF-8")
}
