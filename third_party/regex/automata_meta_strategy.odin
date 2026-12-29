package mln_third_party_regex

// How a meta regex runs its searches. An implementation embeds this and finds
// itself with `container_of`; free it with `strategy_destroy`.
//
// It keeps the scratch space that searches need, one for each that runs at
// once, so any thread may search.
Strategy :: struct {
	vtable: ^Strategy_VTable,
}

Strategy_VTable :: struct {
	// Frees the implementation.
	destroy:        proc(s: ^Strategy),
	name:           proc(s: ^Strategy) -> string,
	group_info:     proc(s: ^Strategy) -> ^Group_Info,
	is_accelerated: proc(s: ^Strategy) -> bool,
	memory_usage:   proc(s: ^Strategy) -> int,
	search:         proc(s: ^Strategy, input: ^Input) -> (m: Search_Match, ok: bool),
	search_half:    proc(s: ^Strategy, input: ^Input) -> (m: Half_Match, ok: bool),
	is_match:       proc(s: ^Strategy, input: ^Input) -> bool,
	// 0 in a slot is an absent offset.
	search_slots:   proc(s: ^Strategy, input: ^Input, slots: []Non_Max_Usize) -> Maybe(Pattern_ID),
}

// Frees the strategy behind `s`. Nil is allowed.
strategy_destroy :: proc(s: ^Strategy) {
	if s == nil {
		return
	}
	s.vtable.destroy(s)
}

// The capture group information of the regexes the strategy runs. Borrowed:
// valid until the strategy is destroyed.
strategy_group_info :: proc(s: ^Strategy) -> ^Group_Info {
	return s.vtable.group_info(s)
}

// Runs a search and reports the overall match, if any.
strategy_search :: proc(s: ^Strategy, input: ^Input) -> (m: Search_Match, ok: bool) {
	return s.vtable.search(s, input)
}

// Runs a search and reports the end of the overall match, if any.
strategy_search_half :: proc(s: ^Strategy, input: ^Input) -> (m: Half_Match, ok: bool) {
	return s.vtable.search_half(s, input)
}

// Reports whether a match exists.
strategy_is_match :: proc(s: ^Strategy, input: ^Input) -> bool {
	return s.vtable.is_match(s, input)
}

// Runs a search, writing capture group offsets into `slots`, and reports the
// pattern that matched, if any.
strategy_search_slots :: proc(s: ^Strategy, input: ^Input, slots: []Non_Max_Usize) -> Maybe(Pattern_ID) {
	return s.vtable.search_slots(s, input, slots)
}
