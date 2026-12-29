package mln_third_party_opening_hours_syntax

// The next pair if its rule is `rule`, consuming it; else nothing, consuming
// nothing.
@(private)
pairs_next_if_rule :: proc(self: ^Pairs, rule: Rule) -> (pair: Pair, ok: bool) {
	pair = pairs_peek(self^) or_return

	if pair_as_rule(pair) == rule {
		return pairs_next(self)
	}
	return {}, false
}
