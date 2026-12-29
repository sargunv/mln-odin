package mln_third_party_i_overlay

// Represents the rule used to determine the "bind" of a shape, affecting how
// shapes are filled. For a visual description, see [Fill
// Rules](https://ishape-rust.github.io/iShape-js/overlay/filling_rules/filling_rules.html).
// - `Even_Odd`: Only odd-numbered sub-regions are filled.
// - `Non_Zero`: Only non-zero sub-regions are filled.
// - `Positive`: Fills regions where the winding number is positive.
// - `Negative`: Fills regions where the winding number is negative.
Fill_Rule :: enum u8 {
	Even_Odd,
	Non_Zero,
	Positive,
	Negative,
}
