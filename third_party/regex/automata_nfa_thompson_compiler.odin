package mln_third_party_regex

// Which kinds of `Nfa_State_Capture` states are compiled into a Thompson NFA.
Which_Captures :: enum u8 {
	// All capture states, including those corresponding to both implicit and
	// explicit capture groups, are included in the Thompson NFA.
	All      = 0,
	// Only capture states corresponding to implicit capture groups are
	// included. Implicit capture groups appear in every pattern implicitly
	// and correspond to the overall match of a pattern.
	//
	// This is useful when one only cares about the overall match of a
	// pattern. By excluding capture states from explicit capture groups,
	// one might be able to reduce the memory usage of a multi-pattern regex
	// substantially if it was otherwise written to have many explicit capture
	// groups.
	Implicit = 1,
	// No capture states are compiled into the Thompson NFA. The Pike VM can
	// then not report the spans of matches, and a meta regex always returns no
	// match from its find routines.
	None     = 2,
}
