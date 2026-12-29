#+build darwin, linux, freebsd, openbsd, netbsd
package mln_sys_platform

import "core:os"
import "core:strings"
import "core:sys/posix"

// What core:os doesn't have, or doesn't report the system's code of. A path
// must not hold a NUL, which would end it.

// A file open for positioned reads, which threads can share.
File_Handle :: posix.FD

// No file.
FILE_HANDLE_NONE :: File_Handle(-1)

// The most bytes that macOS reads in one call.
@(private = "file")
READ_LIMIT :: int(max(i32))

// Opens the file for reading, and again when a signal interrupts it. The caller
// closes it with `file_handle_close`.
//
// Unix can't prevent writes to the file: its locks are advisory, and tools that
// overwrite files, such as `cp`, don't take them.
@(require_results)
file_handle_open :: proc(path: string) -> (file: File_Handle, err: Errno) {
	return open_retrying(path, {.CLOEXEC}, {})
}

file_handle_close :: proc(file: File_Handle) {
	posix.close(file)
}

// Reads once from `file` at `offset`, and again when a signal interrupts it:
// fewer bytes than `buf` has room for may come before the file's end, where 0
// do. An offset past `i64` is an error.
@(require_results)
file_handle_read_at :: proc(file: File_Handle, buf: []u8, offset: u64) -> (n: int, err: Errno) {
	for {
		// An offset past `i64` wraps to a negative one, which is `EINVAL`.
		result := posix.pread(file, raw_data(buf), uint(min(len(buf), READ_LIMIT)), posix.off_t(offset))
		if result >= 0 {
			return int(result), NO_ERROR
		}
		if errno := posix.errno(); errno != .EINTR {
			return 0, Errno(errno)
		}
	}
}

// Opens the file `path` for reading and writing, making it if there is none, and
// closes it.
@(require_results)
path_touch :: proc(path: string) -> Errno {
	fd, err := open_retrying(path, {.RDWR, .CREAT, .CLOEXEC}, {.IRUSR, .IWUSR, .IRGRP, .IWGRP, .IROTH, .IWOTH})
	if err == NO_ERROR {
		posix.close(fd)
	}
	return err
}

@(private = "file")
open_retrying :: proc(path: string, flags: posix.O_Flags, mode: posix.mode_t) -> (fd: posix.FD, err: Errno) {
	c_path := strings.clone_to_cstring(path, context.temp_allocator)
	for {
		fd = posix.open(c_path, flags, mode)
		if fd >= 0 {
			return fd, NO_ERROR
		}
		if errno := posix.errno(); errno != .EINTR {
			return FILE_HANDLE_NONE, Errno(errno)
		}
	}
}

// Whether `path` names a regular file, through symlinks; an error when it names
// nothing, or its metadata can't be read.
@(require_results)
path_is_file :: proc(path: string) -> (is_file: bool, err: Errno) {
	metadata: posix.stat_t
	if posix.stat(strings.clone_to_cstring(path, context.temp_allocator), &metadata) != .OK {
		return false, last_errno()
	}
	return posix.S_ISREG(metadata.st_mode), NO_ERROR
}

// Removes the file `path`, never a directory.
@(require_results)
path_remove_file :: proc(path: string) -> Errno {
	if posix.unlink(strings.clone_to_cstring(path, context.temp_allocator)) != .OK {
		return last_errno()
	}
	return NO_ERROR
}

// The absolute path of the file or directory `path`, without symlinks. Returns
// memory from `allocator`.
@(require_results)
path_canonical :: proc(path: string, allocator := context.allocator) -> (canonical: string, err: Errno) {
	resolved := posix.realpath(strings.clone_to_cstring(path, context.temp_allocator))
	if resolved == nil {
		return "", last_errno()
	}
	defer posix.free(rawptr(resolved))
	return strings.clone_from_cstring(resolved, allocator), NO_ERROR
}

// Maps the first `size` bytes of `file` for reading; `file_unmap` unmaps them.
// The mapping outlives the open file.
@(require_results)
file_map :: proc(file: ^File, size: int) -> (bytes_: []u8, err: Errno) {
	// `mmap` maps no empty range, so an empty file takes one byte, which nothing
	// reads.
	address := posix.mmap(nil, uint(max(size, 1)), {.READ}, {.SHARED}, posix.FD(os.fd(file)))
	if address == posix.MAP_FAILED {
		return nil, last_errno()
	}
	return ([^]u8)(address)[:size], NO_ERROR
}

file_unmap :: proc(bytes_: []u8) {
	posix.munmap(raw_data(bytes_), uint(max(len(bytes_), 1)))
}

// A descriptor that a host or a driver hands over: a dmabuf's, a sync file's or
// an opaque memory object's.
FD :: posix.FD

fd_close :: proc(fd: FD) {
	posix.close(fd)
}

// Which file a descriptor is of: the same for each descriptor of one file.
FD_Identity :: struct {
	device: u64,
	inode:  u64,
}

// Another descriptor of the same open file, which the caller closes with `fd_close`
// and a process that this one starts doesn't inherit.
@(require_results)
fd_clone :: proc(fd: FD) -> (clone: FD, err: Errno) {
	clone = FD(posix.fcntl(fd, .DUPFD_CLOEXEC, 3))
	if clone < 0 {
		return -1, last_errno()
	}
	return clone, NO_ERROR
}

// Which file `fd` is a descriptor of.
@(require_results)
fd_identity :: proc(fd: FD) -> (identity: FD_Identity, err: Errno) {
	status: posix.stat_t
	if posix.fstat(fd, &status) != .OK {
		return {}, last_errno()
	}
	return {device = u64(status.st_dev), inode = u64(status.st_ino)}, NO_ERROR
}
