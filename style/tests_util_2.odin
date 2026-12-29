#+test
package mln_style

import "mln:support"
import serde_json "mln:third_party/serde_json"

// The layer and style helpers of the package's tests. The others are in
// `tests_util.odin`.

// A layer of the built-in type `kind`. A type that the registry lacks ends the
// test. Returns memory from `allocator`; free it with `layer_destroy`.
@(private)
@(require_results)
new_layer :: proc(kind: string, id: string, source: string, allocator := context.allocator) -> Layer {
	registry := style_registry_with_builtins(allocator)
	defer support.arc_release(registry)
	layer, err := layer_make(registry, kind, id, source, allocator)
	if err != nil {
		panic(err.message)
	}
	return layer
}

// The style data of `layer`, a `T` layer. A layer of another type ends the
// test. Borrowed: valid while `layer` lives unchanged.
@(private)
@(require_results)
style_of :: proc($T: typeid, layer: ^Layer) -> ^Layer_Style(T) {
	style := layer_style_recover_ref(T, layer.style)
	if style == nil {
		panic("the layer is of another type")
	}
	return style
}

// Replaces the style with the one `json` describes, as a map's loader
// does; a document that doesn't parse leaves the style as it was.
@(private)
style_load_json :: proc(self: ^Style, json_: string) {
	if parsed, err := style_from_json(self.registry, json_, self.allocator); err == nil {
		style_destroy(self)
		self^ = parsed
	}
}

// Records the source that `json` describes, as the map does when it adds one. A
// `json` that isn't JSON or describes no source ends the test.
@(private)
style_add_source_json :: proc(self: ^Style, id: string, json_: string) {
	value, json_err := serde_json.from_str(json_, self.allocator)
	if json_err != nil {
		panic("JSON")
	}
	defer serde_json.value_destroy(&value, self.allocator)
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	convertible := convertible_from_t(&value)
	source, ok := convert_source(&convertible, &error, id, self.registry, self.allocator)
	if !ok {
		panic("a source")
	}
	_ = style_apply(self, Edit_Add_Source(source))
}
