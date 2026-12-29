package mln_style

// The expression forms: the nodes that parse their own arguments, one file
// per kind of node (`expression_forms_<form>.odin`).

import "core:fmt"

// `evaluation_error_make` of a message formatted as `fmt.tprintf` does.
@(require_results)
evaluation_error_makef :: proc(format: string, args: ..any) -> Evaluation_Error {
	message := fmt.tprintf(format, ..args)
	return evaluation_error_make(message)
}
