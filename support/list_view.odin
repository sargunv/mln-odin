package mln_support

import "base:runtime"

// `items` as a list, for a caller that reads one. Borrowed, as `items`: it must
// neither grow nor be freed.
@(require_results)
list_view :: proc "contextless" (items: []$T) -> [dynamic]T {
	return transmute([dynamic]T)runtime.Raw_Dynamic_Array{raw_data(items), len(items), len(items), {}}
}
