#+build js, windows
package mln_sys_platform

import "core:c"

// A system without a file of its own here: what opens or changes a file fails.

// A file open for positioned reads, which threads can share.
File_Handle :: distinct int

// No file.
FILE_HANDLE_NONE :: File_Handle(-1)

@(require_results)
file_handle_open :: proc(path: string) -> (file: File_Handle, err: Errno) {
	return FILE_HANDLE_NONE, UNSUPPORTED
}

file_handle_close :: proc(file: File_Handle) {
}

@(require_results)
file_handle_read_at :: proc(file: File_Handle, buf: []u8, offset: u64) -> (n: int, err: Errno) {
	return 0, UNSUPPORTED
}

@(require_results)
path_touch :: proc(path: string) -> Errno {
	return UNSUPPORTED
}

@(require_results)
path_is_file :: proc(path: string) -> (is_file: bool, err: Errno) {
	return false, UNSUPPORTED
}

@(require_results)
path_remove_file :: proc(path: string) -> Errno {
	return UNSUPPORTED
}

@(require_results)
path_canonical :: proc(path: string, allocator := context.allocator) -> (canonical: string, err: Errno) {
	return "", UNSUPPORTED
}

@(require_results)
file_map :: proc(file: ^File, size: int) -> (bytes_: []u8, err: Errno) {
	return nil, UNSUPPORTED
}

file_unmap :: proc(bytes_: []u8) {
}

// A Unix descriptor, which only a Unix system hands over.
FD :: distinct c.int

fd_close :: proc(fd: FD) {
}
