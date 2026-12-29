#+test
#+private file
package mln_builtins

import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

FRAC_PI_2 :: f32(1.57079632679489661923132169163975144)
FRAC_PI_4 :: f32(0.785398163397448309615660845819875721)

@(test)
layers__symbol__check_max_angle__tests__a_label_fits_where_the_line_turns_less_than_the_angle_under_it :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	corner := []mln_style.Geometry_Coordinate{{0, 0}, {4, 0}, {4, 0}, {4, 4}}
	straight := []mln_style.Geometry_Coordinate{{0, 0}, {10, 0}}
	at :: proc(x: f32) -> Anchor {
		return Anchor{point = {x, 0.0}, angle = 0.0, segment = 0}
	}
	at_4 := at(4.0)
	at_1 := at(1.0)
	// The turn is measured across the repeated vertex.
	testing.expect(t, !check_max_angle(corner, &at_4, 4.0, 2.0, FRAC_PI_4))
	testing.expect(t, check_max_angle(corner, &at_4, 4.0, 2.0, FRAC_PI_2 + 0.01))
	// Half the label must fit before the anchor.
	testing.expect(t, !check_max_angle(straight, &at_1, 4.0, 2.0, FRAC_PI_4))
	testing.expect(t, check_max_angle(straight, &at_1, 2.0, 2.0, FRAC_PI_4))
}
