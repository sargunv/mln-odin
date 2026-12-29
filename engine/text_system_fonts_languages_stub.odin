#+build !darwin
#+build !windows
#+build !linux, linux:android
package mln_engine

// The languages of a platform that isn't asked for the user's.

when FEATURE_SYSTEM_FONTS {
	// No languages. The list's memory is from `allocator`.
	@(private, require_results)
	sys_locale_get_locales :: proc(allocator := context.allocator) -> [dynamic]string {
		return make([dynamic]string, allocator)
	}
}
