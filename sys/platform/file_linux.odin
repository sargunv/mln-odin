package mln_sys_platform

import "core:os"

// Makes a directory and its parents; `.Exist` where it is there.
//
// It opens none of the parents, as core:os's does: Android lets an app pass through
// `/data` but not read it.
path_make_directories :: proc(path: string) -> Error {
	err := os.make_directory(path)
	if err == .Not_Exist {
		parent := os.dir(path)
		if parent == path {
			return err
		}
		if parent_err := path_make_directories(parent); parent_err != nil && parent_err != .Exist {
			return parent_err
		}
		err = os.make_directory(path)
	}
	if err != nil && err != .Exist && os.is_directory(path) {
		// Such as `/`, or a directory of a file system that is read-only.
		return .Exist
	}
	return err
}
