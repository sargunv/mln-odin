package mln_sys_platform

import "core:sys/linux"

// The fences that a reader of the dmabuf `dmabuf` waits for, as a sync file, which the
// caller closes with `fd_close` (Linux 6.0 and later).
@(require_results)
dma_buf_export_sync_file :: proc(dmabuf: FD) -> (sync_file: FD, err: Errno) {
	// `struct dma_buf_export_sync_file`.
	Export_Sync_File :: struct {
		flags: u32,
		fd:    i32,
	}
	// `_IOWR('b', 2, struct dma_buf_export_sync_file)`.
	DMA_BUF_IOCTL_EXPORT_SYNC_FILE :: 0xc008_6202
	DMA_BUF_SYNC_READ :: 1
	export := Export_Sync_File {
		flags = DMA_BUF_SYNC_READ,
		fd    = -1,
	}
	// The kernel returns 0, or the negated error.
	result := int(linux.ioctl(linux.Fd(dmabuf), DMA_BUF_IOCTL_EXPORT_SYNC_FILE, uintptr(&export)))
	if result < 0 {
		return -1, Errno(-result)
	}
	return FD(export.fd), NO_ERROR
}
