package mln_style

import mln_wire "mln:wire"

// Layers' style data and their expressions in the `mln_wire` encoding, for a
// tile worker in another wasm instance.
//
// A layer's style data crosses as its type's name, then the value, and the
// reading side resolves the name against the `Style_Registry` in its context
// (`mln_wire.Context`). An expression crosses as its parsed node tree, so the
// other side doesn't parse it again; the `layer_round_trip` test of
// tools/render_test sends every layer of the render and query suites across.
//
// Layers and expressions cross once per pair of sides, then by key
// (wire/shared.odin): every tile's layout job has the same layers, and the
// buckets a worker sends back refer to the layers' expressions through their
// binders.
//
// Each kind is a `mln_wire.Kind_Type` table (`shared_layer_type`,
// `shared_expression_type`) that callers pass to mln_wire's `write`, `read`
// and their `option` and `by_key` forms.

// The kind of layers' style data: the marker of `shared_layer_type`, whose
// values are `Erased_Layer_Style`s.
Shared_Layer :: struct {}

@(rodata)
shared_layer_type := mln_wire.Kind_Type(Shared_Layer, Erased_Layer_Style) {
	write = shared_layer_write,
	read  = shared_layer_read,
}

@(private = "file")
shared_layer_write :: proc(style: ^Erased_Layer_Style, w: ^mln_wire.Writer) {
	mln_wire.write_str(w, erased_layer_style_type_name(style))
	erased_layer_style_write(style, w)
}

// A strong reference to the style data read, resolved against the
// `Style_Registry` in the reader's context.
@(private = "file")
shared_layer_read :: proc(r: ^mln_wire.Reader) -> (value: ^Erased_Layer_Style, ok: bool) {
	name := mln_wire.read_str(r) or_return
	registry, found := mln_wire.context_part(r.context_, Style_Registry)
	if !found {
		mln_wire.reader_fail(r, "a layer without a registry to resolve its type against")
		return nil, false
	}
	layer_type := style_registry_layer_type(registry, name)
	if layer_type == nil {
		mln_wire.reader_fail(r, "unknown layer type")
		return nil, false
	}
	defer erased_style_layer_type_release(layer_type)
	return erased_style_layer_type_read_style(layer_type, r)
}

// The kind of shared expressions: the marker of `shared_expression_type`, whose
// values are `Shared_Expr`s.
Shared_Expression :: struct {}

@(rodata)
shared_expression_type := mln_wire.Kind_Type(Shared_Expression, Shared_Expr) {
	write = shared_expression_write,
	read  = shared_expression_read,
}

@(private = "file")
shared_expression_write :: proc(expression: ^Shared_Expr, w: ^mln_wire.Writer) {
	expr_write(&expression.expr, w)
}

// A strong reference to a new `Shared_Expr` holding the expression read,
// from `context.allocator`.
@(private = "file")
shared_expression_read :: proc(r: ^mln_wire.Reader) -> (value: ^Shared_Expr, ok: bool) {
	return shared_expr_read(r)
}

// `wire:"with=optional_expression"` for a `^Shared_Expr` that may be nil, by
// key.
@(private)
optional_expression_write :: proc(expression: ^^Shared_Expr, w: ^mln_wire.Writer) {
	mln_wire.write_option(&shared_expression_type, expression^, w)
}

// A strong reference, or nil when none was written.
@(private)
optional_expression_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == ^Shared_Expr {
	return mln_wire.read_option(&shared_expression_type, r)
}
