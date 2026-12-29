package mln_third_party_opening_hours_syntax
import "mln:support"

// The parsed rule tree. It is built from one allocator, which its `_destroy`
// procs take.

// A parsed `opening_hours` value: its rules, in order.
Opening_Hours_Expression :: struct {
	rules: [dynamic]Rule_Sequence, // Owned.
}

// Whether the expression clearly has the same state at all times. May be false
// for one that has.
//
//	parse("24/7"): true
//	parse("24/7 closed"): true
//	parse("00:00-24:00 open"): true
//	parse("00:00-18:00 open"): false
//	parse("24/7 ; PH off"): false
opening_hours_expression_is_constant :: proc(self: ^Opening_Hours_Expression) -> bool {
	if len(self.rules) == 0 {
		return true
	}
	state_kind, state_comment := rule_sequence_as_state(&self.rules[len(self.rules) - 1])

	// The rules at the end that all give the same state all day.
	tail: ^Rule_Sequence
	#reverse for &rs in self.rules {
		rs_kind, rs_comment := rule_sequence_as_state(&rs)
		if day_selector_is_empty(&rs.day_selector) ||
		   !time_selector_is_00_24(&rs.time_selector) ||
		   rs_kind != state_kind ||
		   rs_comment != state_comment {
			tail = &rs
			break
		}
	}

	if tail == nil {
		return state_kind == .Closed && state_comment == ""
	}

	tail_kind, tail_comment := rule_sequence_as_state(tail)
	return tail_kind == state_kind && tail_comment == state_comment && rule_sequence_is_constant(tail)
}

// Frees the rules with the tree's `allocator`.
opening_hours_expression_destroy :: proc(self: ^Opening_Hours_Expression, allocator := context.allocator) {
	support.destroy_list(&self.rules, rule_sequence_destroy, allocator)
	self^ = {}
}

// One rule: when it applies, what state it gives and how it combines with
// the rules before it.
Rule_Sequence :: struct {
	day_selector:  Day_Selector,
	time_selector: Time_Selector,
	kind:          Rule_Kind,
	operator:      Rule_Operator,
	comment:       string, // Owned.
}

// Whether the rule applies at all times. May be false for one that does.
rule_sequence_is_constant :: proc(self: ^Rule_Sequence) -> bool {
	return day_selector_is_empty(&self.day_selector) && time_selector_is_00_24(&self.time_selector)
}

// The state that the rule gives. The comment is borrowed from `self`.
rule_sequence_as_state :: proc(self: ^Rule_Sequence) -> (kind: Rule_Kind, comment: string) {
	return self.kind, self.comment
}

// Frees the selectors, and the comment with the tree's `allocator`.
rule_sequence_destroy :: proc(self: ^Rule_Sequence, allocator := context.allocator) {
	day_selector_destroy(&self.day_selector)
	time_selector_destroy(&self.time_selector)
	if len(self.comment) > 0 {
		delete(self.comment, allocator)
	}
	self^ = {}
}

// The state a rule gives.
// derive(Debug)
Rule_Kind :: enum {
	Open,
	Closed,
	Unknown,
}

// How a rule combines with the rules before it.
// derive(Debug)
Rule_Operator :: enum {
	Normal,
	Additional,
	Fallback,
}
