// What the tools share and `core:os` lacks: errors as text, directories, text
// files and child processes.
package mln_tools_common

import "core:os"
import "core:strings"

import "mln:support"
import "mln:sys/platform"

// The text of `err`, "" for nil: `No such file or directory (os error 2)`. In
// temp memory.
@(require_results)
io_error_text :: proc(err: os.Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	support.write_rust_io_error(&b, err)
	return strings.to_string(b)
}

// `<what>: <the text of err>` for an error of `what`, mostly a path; nil for
// nil. In temp memory.
@(require_results)
path_error :: proc(what: string, err: os.Error) -> Maybe(string) {
	if err == nil {
		return nil
	}
	return strings.concatenate({what, ": ", io_error_text(err)}, context.temp_allocator)
}

// `platform.path_make_directories`, for which a directory that is there already, and the
// empty path, the working directory, are no error.
@(require_results)
make_directories :: proc(path: string) -> os.Error {
	if path == "" {
		return nil
	}
	err := platform.path_make_directories(path)
	if err == .Exist && os.is_directory(path) {
		return nil
	}
	return err
}

// Makes the directory that `path` is in. The error text names it, and lives in
// temp memory.
@(require_results)
make_parent_directory :: proc(path: string) -> Maybe(string) {
	parent, _ := os.split_path(path)
	return path_error(parent, make_directories(parent))
}

// The text of the file at `path`, from `allocator`; free it with `delete`. A
// file that isn't UTF-8 is an error too. The error text doesn't name the file,
// and lives in temp memory.
@(require_results)
read_text :: proc(path: string, allocator := context.allocator) -> (text: string, err: Maybe(string)) {
	data, read_err := os.read_entire_file(path, allocator)
	if read_err != nil {
		return "", io_error_text(read_err)
	}
	if _, valid := support.utf8_validate(data); !valid {
		delete(data, allocator)
		return "", "stream did not contain valid UTF-8"
	}
	return string(data), nil
}
