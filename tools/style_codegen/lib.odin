// style_codegen generates the property declarations in `style` from the
// style spec in v8.json.
//
// Each layer type gets a paint struct and a layout struct that derive
// `PropertySet` (tools/derive_gen reads their markers and tags), plus the table
// with which a test checks every derived table (layers, light and sky) against
// the spec.
//
// The output is checked in, and `generated_code_test` fails when it no longer
// matches what the generator writes. A spec the generator can't use is a
// returned error.
//
// The procs of this package allocate from `context.allocator` and free nothing:
// a caller gives them an arena, or exits with their memory. The text of an
// error can live in temp memory.
package mln_tools_style_codegen

import "core:fmt"
import "core:os"
import "core:strings"

// One output file, relative to `style`.
Generated_File :: struct {
	path:    string,
	content: string,
}

// Every generated file: each layer type's properties
// (`layers_<kind>_layer_properties_generated.odin`) and the test table of the
// derived tables (`layers_spec_table_test_generated.odin`).
@(require_results)
generate :: proc(spec_text: string) -> (files: []Generated_File, err: Maybe(string)) {
	spec := load(spec_text) or_return
	layers_ := layers(&spec) or_return
	result := make([dynamic]Generated_File, 0, len(layers_) + 1)
	for &layer in layers_ {
		name := snake(layer.kind)
		content := emit(&layer) or_return
		append(&result, Generated_File{fmt.aprintf("layers_%s_layer_properties_generated.odin", name), content})
	}
	light := light_properties(&spec) or_return
	sky := sky_properties(&spec) or_return
	content := emit_spec_tables(layers_, light, sky) or_return
	append(&result, Generated_File{"layers_spec_table_test_generated.odin", content})
	return result[:], nil
}

// Compares fresh output with the files under `root` (`style`); returns
// the paths that differ or are missing.
@(require_results)
check :: proc(spec_text: string, root: string) -> (stale: []string, err: Maybe(string)) {
	files := generate(spec_text) or_return
	outdated := make([dynamic]string)
	for file_ in files {
		path := strings.concatenate({root, "/", file_.path})
		existing, read_err := os.read_entire_file(path, context.allocator)
		if read_err == nil && string(existing) == file_.content {
			continue
		}
		append(&outdated, file_.path)
	}
	return outdated[:], nil
}
