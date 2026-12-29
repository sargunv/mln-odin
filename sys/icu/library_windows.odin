package mln_sys_icu

import "core:strings"

import "mln:support"
import "mln:sys/platform"

// The functions of the ICU that Windows has since version 1903 of Windows 10,
// under their plain names.
@(private, require_results)
find :: proc() -> (api: Api, problem: string) {
	library, why := platform.library_open_system("icu.dll")
	if library != nil {
		why = platform.library_table(library, &api, "")
		if why == "" {
			return api, ""
		}
		platform.library_close(library)
	}
	return {}, strings.clone(why, support.process_allocator())
}
