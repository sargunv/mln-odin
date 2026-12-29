#+test
#+private file
package mln_style

import "core:testing"
import "mln:support/testkit"

@(test)
expression__dsl__tests__curves_reject_a_non_number_input :: proc(t: ^testing.T) {
	testkit.begin(t)
	one :: proc() -> Expr {
		return dsl_literal(Expression_Value(f64(1.0)))
	}
	_, step_ok := step(literal_str("x"), one(), 1.0, one())
	testing.expect(t, !step_ok)
	stops_in := []Dsl_Interpolate_Stop_In{{0.0, one()}}
	_, interpolate_ok := dsl_interpolate(LINEAR, literal_str("x"), stops_in)
	testing.expect(t, !interpolate_ok)
}
