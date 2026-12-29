#+test
#+private file
package mln_style

import "core:testing"

import "mln:support"
import "mln:support/testkit"

@(test)
expression__zoom_curve__tests__a_zoom_curve_below_the_top_level_is_logged :: proc(t: ^testing.T) {
	testkit.begin(t)
	log := log_capture_make()
	defer log_capture_destroy(&log)
	context.logger = log.logger
	one :: proc() -> Expr {
		return dsl_literal(f64(1.0))
	}
	stepped, stepped_ok := step(zoom(), one(), 5.0, dsl_literal(f64(2.0)))
	if !testing.expect(t, stepped_ok) {
		return
	}
	expression := eq(stepped, one())
	testing.expect(t, find_zoom_curve_checked(&expression) == nil)

	messages := log_capture_messages(&log)
	defer {
		support.destroy_all(messages[:], log_message_destroy)
		delete(messages, context.allocator)
	}
	testing.expect_value(t, len(messages), 1)
	if len(messages) == 1 {
		testing.expect_value(t, messages[0].level, support.Level.Error)
		testing.expect_value(t, messages[0].target, LOG_TARGET_STYLE)
		testing.expect_value(
			t,
			messages[0].msg,
			`Invalid expression error="zoom" expression may only be used as input to a top-level "step" or "interpolate" expression.`,
		)
	}
}
