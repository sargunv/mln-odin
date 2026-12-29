package mln_sys_icu

import "core:fmt"
import "core:strings"

import "mln:support"
import "mln:sys/platform"

// ICU's releases put their number into the library's name and, unless a
// distribution builds it otherwise, into its symbols': `ucol_open_78` in
// libicui18n.so.78. These are the ones to look for, the newest first.
@(private = "file")
NEWEST_VERSION :: 99
@(private = "file")
OLDEST_VERSION :: 62

// The functions of the newest ICU. libicui18n needs libicuuc, which it loads,
// and a lookup in it finds the symbols of both.
@(private, require_results)
find :: proc() -> (api: Api, problem: string) {
	for version := NEWEST_VERSION; version >= OLDEST_VERSION; version -= 1 {
		name := fmt.tprintf("libicui18n.so.%d", version)
		library, why := platform.library_open(name)
		if library == nil {
			// The system's words for a library that it has but can't load, and
			// not those for one that it doesn't have.
			if problem == "" && !strings.contains(why, "No such file") {
				problem = why
			}
			continue
		}
		why = platform.library_table(library, &api, "", fmt.tprintf("_%d", version))
		if why != "" && platform.library_table(library, &api, "") == "" {
			why = ""
		}
		if why == "" {
			return api, ""
		}
		platform.library_close(library)
		problem = why
	}
	if problem == "" {
		problem = fmt.tprintf("no libicui18n.so.%d to .%d", OLDEST_VERSION, NEWEST_VERSION)
	}
	return {}, strings.clone(problem, support.process_allocator())
}
