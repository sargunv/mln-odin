package mln_style

import "core:strings"
import "mln:support"

// The zoom curve of an expression: the top-level interpolate or step whose
// input is `zoom`.
//
// nil when there is none.
Zoom_Curve :: union {
	^Interpolate, // Borrowed: valid while the expression lives.
	^Step, // Borrowed: valid while the expression lives.
}

// Curves are equal when they are the same node of the expression.
@(require_results)
zoom_curve_equal :: proc(a, b: Zoom_Curve) -> bool {
	return a == b
}

// Writes `Interpolate` or `Step`.
zoom_curve_debug_format :: proc(b: ^strings.Builder, self: Zoom_Curve) {
	switch _ in self {
	case ^Interpolate:
		strings.write_string(b, "Interpolate")
	case ^Step:
		strings.write_string(b, "Step")
	}
}

@(private = "file")
zoom_input :: proc(input: ^Expr) -> bool {
	z := expr_as_compound(input)
	return z != nil && z.overload.role == .Zoom
}

// An error of `message`, a constant, without a key. Returns temp memory.
@(private = "file")
zoom_error :: proc(message: string) -> Parsing_Error {
	return Parsing_Error(new_clone(Parsing_Error_Data{message = message}, context.temp_allocator))
}

// Find a zoom curve in the expression tree: the relevant step or
// interpolate item, or the error if the expression represents an error.
//
// The curve borrows `e`; the error's strings live in temp memory.
@(private)
find_zoom_curve :: proc(e: ^Expr) -> (curve: Zoom_Curve, err: Parsing_Error) {
	found: Zoom_Curve
	#partial switch node in &e.node {
	case ^Format_Section_Override:
		if default, ok := node.default_value.(Override_Default_Expression); ok {
			return find_zoom_curve(&default.expression.expr)
		}
	case ^Let:
		found = find_zoom_curve(&node.result) or_return
	case ^Coalesce:
		for &child in node.args {
			found = find_zoom_curve(&child) or_return
			if found != nil {
				break
			}
		}
	case ^Interpolate:
		if zoom_input(&node.input) {
			found = node
		}
	case ^Step:
		if zoom_input(&node.input) {
			found = node
		}
	case:
	}

	children := expr_children(e)
	for child in expr_children_next(&children) {
		child_curve, child_err := find_zoom_curve(child)
		switch {
		case child_err != nil:
			err = child_err
		case child_curve == nil:
		case err == nil && found == nil:
			err = zoom_error(
				`"zoom" expression may only be used as input to a top-level "step" or "interpolate" expression.`,
			)
		case err != nil || !zoom_curve_equal(found, child_curve):
			err = zoom_error(`Only one zoom-based "step" or "interpolate" subexpression may be used in an expression.`)
		}
	}

	if err != nil {
		return nil, err
	}
	return found, nil
}

// Find a zoom curve in the expression tree: the relevant step or
// interpolate item, or nil if the expression has none or uses `zoom`
// invalidly, which is logged.
//
// The curve borrows `e`.
@(require_results)
find_zoom_curve_checked :: proc(e: ^Expr) -> Zoom_Curve {
	if !expr_has(e, .Zoom) {
		return nil
	}
	curve, err := find_zoom_curve(e)
	if err != nil {
		support.log_event(.Error, LOG_TARGET_STYLE, "Invalid expression", {"error", err.message})
		return nil
	}
	return curve
}
