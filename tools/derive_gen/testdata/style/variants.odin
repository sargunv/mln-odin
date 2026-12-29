// derive_gen's fixture of unions whose Rust default variant isn't Rust's first.
package mln_style

// Rust `enum Placement { Point, #[default] Line { spacing: f32, repeat: bool }, Center(f32) }`,
// held in an `Option` wherever it is used: a union without `#no_nil`.
// derive(Wire(default_index = 1))
Placement :: union {
	Placement_Line,
	Placement_Point,
	Placement_Center,
}
Placement_Line :: struct {
	spacing: f32,
	repeat:  bool,
}
Placement_Point :: struct {}
Placement_Center :: distinct f32

// A Rust struct whose fields are an Option of a plain enum and a sequence of a generic
// struct, read through the package's groups.
// derive(Wire)
Labelled :: struct($T: typeid) {
	label:  Maybe(string), // Owned.
	values: [dynamic]T, // Owned.
	cached: int `wire:"skip,default=labelled_cached_default"`,
}

labelled_cached_default :: proc() -> int {
	return -1
}
