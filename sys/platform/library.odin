package mln_sys_platform

@(require) import "core:reflect"
@(require) import "core:strings"

// Fills `table`, a struct of procedures, with the symbols of `library` that
// have the fields' names between `prefix` and `suffix`: "", or the system's
// words for the first that is missing, in temp memory.
@(require_results)
library_table :: proc(library: Library, table: ^$T, prefix: string, suffix := "") -> (problem: string) {
	for field in reflect.struct_fields_zipped(T) {
		symbol := strings.concatenate({prefix, field.name, suffix}, context.temp_allocator)
		address, why := library_symbol(library, symbol)
		if address == nil {
			return why if why != "" else strings.concatenate({"no symbol ", symbol}, context.temp_allocator)
		}
		(^rawptr)(uintptr(table) + field.offset)^ = address
	}
	return ""
}
