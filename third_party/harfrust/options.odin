package mln_third_party_harfrust

// Optional settings for a shaping operation, built as a struct literal.
//
// By default, shaping creates a plan, applies the font's default features,
// and has no point size for the `trak` table.
Shape_Options :: struct {
	// The plan to use for shaping; nil builds one. The shape plan must be
	// compatible with the properties of the buffer passed to shaping.
	// Borrowed: valid until `shape` returns.
	plan:       ^Shape_Plan,
	// The point size used by the `trak` tracking table.
	point_size: Maybe(f32),
	// User features to apply during shaping.
	// Borrowed: valid until `shape` returns.
	features:   []Feature,
}
