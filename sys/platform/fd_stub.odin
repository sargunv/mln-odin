#+build js, windows
package mln_sys_platform

import "core:c"

// A Unix descriptor, which only a Unix system hands over.
FD :: distinct c.int

fd_close :: proc(fd: FD) {
}

// Which file a descriptor is of: the same for each descriptor of one file.
FD_Identity :: struct {
	device: u64,
	inode:  u64,
}

@(require_results)
fd_clone :: proc(fd: FD) -> (clone: FD, err: Errno) {
	return -1, UNSUPPORTED
}

@(require_results)
fd_identity :: proc(fd: FD) -> (identity: FD_Identity, err: Errno) {
	return {}, UNSUPPORTED
}
