#+build !linux
package mln_sys_platform

// The fences of a dmabuf as a sync file, which only Linux exports.
@(require_results)
dma_buf_export_sync_file :: proc(dmabuf: FD) -> (sync_file: FD, err: Errno) {
	when ODIN_OS == .Windows || ODIN_OS == .JS {
		return -1, UNSUPPORTED
	} else {
		return -1, Errno(CODE_UNSUPPORTED)
	}
}
