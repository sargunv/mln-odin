package mln_third_party_regex

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:strings"
import "mln:support"

// Provides types for dealing with capturing groups.
//
// Capturing groups refer to sub-patterns of regexes that some regex engines
// can report matching offsets for. For example, matching `[a-z]([0-9]+)`
// against `a789` would give `a789` as the overall match (for the implicit
// capturing group at index `0`) and `789` as the match for the capturing
// group `([0-9]+)` (an explicit capturing group at index `1`).
//
// * `Util_Captures` records the capturing group offsets found during a search.
// * `Group_Info` records the mapping between capturing groups and "slots,"
//   where the latter are how capturing groups are recorded during a regex
//   search. This also keeps a mapping from capture group name to index, and
//   capture group index to name.

// The span offsets of capturing groups after a match has been found.
//
// This type represents the output of regex engines that can report the
// offsets at which capturing groups matched or "submatches" occurred.
//
// `Captures` is the public type around it. Free it with
// `util_captures_destroy`.
Util_Captures :: struct {
	// The group info that these capture groups are coupled to: the slots of
	// each group, and the index of each name.
	group_info: Group_Info, // Strong.
	// The ID of the pattern that matched. Regex engines must set this to
	// nil when no match occurs.
	pid:        Maybe(Pattern_ID),
	// The slot values, i.e., submatch offsets (0 is an unset slot).
	//
	// In theory, the smallest sequence of slots would be something like
	// `max(groups(pattern) for pattern in regex) * 2`, but instead, we use
	// `sum(groups(pattern) for pattern in regex) * 2`. Why?
	//
	// Well, the former could be used in theory, because we don't generally
	// have any overlapping APIs that involve capturing groups. Therefore,
	// there's technically never any need to have slots set for multiple
	// patterns. However, this might change some day, in which case, we would
	// need to have slots available.
	//
	// The other reason is that during the execution of some regex engines,
	// there exists a point in time where multiple slots for different patterns
	// may be written to before knowing which pattern has matched. Therefore,
	// the regex engines themselves, in order to support multiple patterns
	// correctly, must have all slots available. Without them, an engine can't
	// write directly into the caller's captures and must instead write into
	// some other storage and then copy the slots involved in the match at the
	// end of the search.
	//
	// So overall, at least as of the time of writing, it seems like the path
	// of least resistance is to just require allocating all possible slots
	// instead of the conceptually minimum.
	slots:      [dynamic]Non_Max_Usize, // Owned.
}

// Create new storage for the offsets of all matching capturing groups.
//
// This routine provides the most information for matches---namely, the
// spans of matching capturing groups---but also requires the most
// expensive searches.
//
// Takes ownership of `group_info`. Returns memory from `allocator`; free
// with `util_captures_destroy`.
util_captures_all :: proc(group_info: Group_Info, allocator := context.allocator) -> Util_Captures {
	slots := group_info_slot_len(group_info)
	return {group_info = group_info, slots = make([dynamic]Non_Max_Usize, slots, allocator)}
}

// Returns memory from `allocator`; free with `util_captures_destroy`.
util_captures_clone :: proc(caps: ^Util_Captures, allocator := context.allocator) -> Util_Captures {
	slots := make([dynamic]Non_Max_Usize, len(caps.slots), allocator)
	copy(slots[:], caps.slots[:])
	return {group_info = group_info_clone(caps.group_info), pid = caps.pid, slots = slots}
}

// Releases the group info and frees the slots.
util_captures_destroy :: proc(caps: ^Util_Captures) {
	group_info_destroy(&caps.group_info)
	delete(caps.slots)
	caps^ = {}
}

// Returns true if and only if this capturing group represents a match.
//
// This is a convenience routine for `caps.pid != nil`.
util_captures_is_match :: proc "contextless" (caps: ^Util_Captures) -> bool {
	return caps.pid != nil
}

// Returns the identifier of the pattern that matched when this capturing
// group represents a match. If no match was found, then this always returns
// false.
util_captures_pattern :: proc "contextless" (caps: ^Util_Captures) -> (pid: Pattern_ID, ok: bool) {
	return caps.pid.?
}

// Returns the pattern ID and the span of the match, if one occurred.
//
// This always returns false when `util_captures_is_match` returns false.
util_captures_get_match :: proc(caps: ^Util_Captures) -> (m: Search_Match, ok: bool) {
	pid := util_captures_pattern(caps) or_return
	span := util_captures_get_group(caps, 0) or_return
	return search_match_make(pid, span)
}

// Returns the span of a capturing group match corresponding to the group
// index given, only if both the overall pattern matched and the capturing
// group participated in that match.
//
// This returns false if `index` is invalid. `index` is valid if and only if
// it's less than `util_captures_group_len` for the matching pattern.
util_captures_get_group :: proc(caps: ^Util_Captures, index: int) -> (span: Span, ok: bool) {
	pid := util_captures_pattern(caps) or_return
	if index < 0 {
		return {}, false
	}
	// There's a little bit of work needed to map captures to slots in the
	// fully general case. But in the overwhelming common case of a single
	// pattern, we can just do some simple arithmetic.
	slot_start, slot_end: int
	if group_info_pattern_len(caps.group_info) == 1 {
		doubled, overflow := intrinsics.overflow_mul(index, 2)
		if overflow {
			return {}, false
		}
		end, end_overflow := intrinsics.overflow_add(doubled, 1)
		if end_overflow {
			return {}, false
		}
		slot_start, slot_end = doubled, end
	} else {
		slot_start, slot_end = group_info_slots(caps.group_info, pid, index) or_return
	}
	if slot_start >= len(caps.slots) || slot_end >= len(caps.slots) {
		return {}, false
	}
	start := caps.slots[slot_start]
	if start == 0 {
		return {}, false
	}
	end := caps.slots[slot_end]
	if end == 0 {
		return {}, false
	}
	return {start = non_max_usize_get(start), end = non_max_usize_get(end)}, true
}

// Returns the span of a capturing group match corresponding to the group
// name given, only if both the overall pattern matched and the capturing
// group participated in that match.
//
// This returns false if `name` does not correspond to a valid capturing
// group for the pattern that matched.
util_captures_get_group_by_name :: proc(caps: ^Util_Captures, name: string) -> (span: Span, ok: bool) {
	pid := util_captures_pattern(caps) or_return
	index := group_info_to_index(caps.group_info, pid, name) or_return
	return util_captures_get_group(caps, index)
}

// Return the total number of capturing groups for the matching pattern.
//
// This always returns `0` when there is no match.
//
// The number includes capturing groups even if they don't participate in the
// match.
util_captures_group_len :: proc(caps: ^Util_Captures) -> int {
	pid, ok := util_captures_pattern(caps)
	if !ok {
		return 0
	}
	return group_info_group_len(caps.group_info, pid)
}

// Interpolates the capture references in `replacement` with the
// corresponding substrings in `haystack` matched by each reference. The
// interpolated string is written to `dst`.
//
// See `string_` for the format of the replacement string.
//
// Without a match, `replacement` is written without the capture references it
// names.
util_captures_interpolate_string_into :: proc(
	caps: ^Util_Captures,
	haystack: string,
	replacement: string,
	dst: ^strings.Builder,
) {
	env := Interpolate_Captures_Env {
		caps     = caps,
		haystack = haystack,
	}
	string_(replacement, dst, interpolate_captures_append, interpolate_captures_name_to_index, &env)
}

// What `util_captures_interpolate_string_into` interpolates.
@(private = "file")
Interpolate_Captures_Env :: struct {
	caps:     ^Util_Captures, // Borrowed: valid until the interpolation returns.
	haystack: string,
}

// Appends the text that group `index` matched, if it did.
@(private = "file")
interpolate_captures_append :: proc(index: int, dst: ^strings.Builder, e: ^Interpolate_Captures_Env) {
	if span, ok := util_captures_get_group(e.caps, index); ok {
		strings.write_string(dst, e.haystack[span.start:span.end])
	}
}

// The index of the group `name` in the pattern that matched.
@(private = "file")
interpolate_captures_name_to_index :: proc(name: string, e: ^Interpolate_Captures_Env) -> (index: int, ok: bool) {
	pid := util_captures_pattern(e.caps) or_return
	return group_info_to_index(e.caps.group_info, pid, name)
}

// Sets the pattern that matched; nil for no match.
//
// Setting nil is cheaper than clearing the slots, which no one reads without a
// match.
util_captures_set_pattern :: proc "contextless" (caps: ^Util_Captures, pid: Maybe(Pattern_ID)) {
	caps.pid = pid
}

// Represents information about capturing groups in a compiled regex.
//
// The information encapsulated by this type consists of the following. For
// each pattern:
//
// * A map from every capture group name to its corresponding capture group
//   index.
// * A map from every capture group index to its corresponding capture group
//   name.
// * A map from capture group index to its corresponding slot index. A slot
//   refers to one half of a capturing group. That is, a capture slot is
//   either the start or end of a capturing group. A slot is usually the
//   mechanism by which a regex engine records offsets for each capturing
//   group during a search.
//
// A `Group_Info` is a reference to shared, immutable data, so
// `group_info_clone` is cheap; each clone is released with
// `group_info_destroy`. The zero value has no patterns and no groups. It
// crosses threads.
//
// # Construction
//
// Constructing a `Group_Info` is done with `group_info_make`, from the names
// of each pattern's groups: every pattern has at least one group, and the
// first group of every pattern (its implicit group, index 0) is unnamed. Names
// are unique within one pattern.
Group_Info :: distinct ^Group_Info_Inner // Strong; nil is the empty default.

// Creates a new group info from a sequence of patterns, where each sequence
// of patterns yields a sequence of possible group names. The index of each
// pattern in the sequence corresponds to its `Pattern_ID`, and the index of
// each group in each pattern's sequence corresponds to its corresponding
// group index.
//
// # Errors
//
// This routine returns an error in the following cases:
//
// * If the number of patterns given exceeds `PATTERN_ID_LIMIT`.
// * If any pattern has no groups at all, i.e., it has zero groups instead of
//   just the implicit group.
// * If the first capture group of any pattern has a name.
// * If the number of capture groups (or slots) exceeds what fits in a
//   `Small_Index`.
// * If any pattern has a duplicate name.
//
// The names are copied. Returns memory from `allocator`; free with
// `group_info_destroy`.
group_info_make :: proc(
	pattern_groups: [][]Maybe(string),
	allocator := context.allocator,
) -> (
	gi: Group_Info,
	err: Group_Info_Error,
) {
	group_info := support.arc_create(
		Group_Info_Inner {
			slot_ranges = make([dynamic]Group_Info_Inner_Slot_Range, allocator),
			name_to_index = make([dynamic]map[string]Small_Index, allocator),
			index_to_name = make([dynamic][dynamic]Maybe(string), allocator),
			allocator = allocator,
		},
		group_info_inner_destroy,
		allocator,
	)
	defer if err != nil {
		support.arc_release(&group_info.arc)
	}
	for groups, pattern_index in pattern_groups {
		// If we can't convert the pattern index to an ID, then the caller
		// tried to build capture info for too many patterns.
		pid, pid_err := pattern_id_make(pattern_index)
		if pid_err != nil {
			return {}, group_info_error_make(Group_Info_Error_Kind_Too_Many_Patterns{pid_err})
		}

		if len(groups) == 0 {
			return {}, group_info_error_make(Group_Info_Error_Kind_Missing_Groups{pid})
		}
		if groups[0] != nil {
			return {}, group_info_error_make(Group_Info_Error_Kind_First_Must_Be_Unnamed{pid})
		}
		group_info_inner_add_first_group(group_info, pid)
		// Now iterate over the rest, which correspond to all of the
		// (conventionally) explicit capture groups in a regex pattern.
		for maybe_name, k in groups[1:] {
			group_index := k + 1
			// Just like for patterns, if the group index can't be
			// converted to a "small" index, then the caller has given too
			// many groups for a particular pattern.
			group, group_err := small_index_make(group_index)
			if group_err != nil {
				return {}, group_info_error_too_many_groups(pid, group_index)
			}
			group_info_inner_add_explicit_group(group_info, pid, group, maybe_name) or_return
		}
	}
	group_info_inner_fixup_slot_ranges(group_info) or_return
	shrink(&group_info.slot_ranges)
	shrink(&group_info.name_to_index)
	shrink(&group_info.index_to_name)
	return Group_Info(group_info), nil
}

// Adds a reference to the same group info. Nil is allowed.
group_info_clone :: proc "contextless" (gi: Group_Info) -> Group_Info {
	if gi != nil {
		support.arc_retain(&gi.arc)
	}
	return gi
}

// Releases this reference, freeing the group info with the last one.
group_info_destroy :: proc(gi: ^Group_Info) {
	if gi^ == nil {
		return
	}
	inner := gi^
	gi^ = {}
	support.arc_release(&inner.arc)
}

// Return the capture group index corresponding to the given name in the
// given pattern. If no such capture group name exists in the given pattern,
// then this returns false.
//
// If the given pattern ID is invalid, then this returns false.
//
// This also always returns false for all patterns if this `Group_Info`
// represents captures for a regex engine without capture states.
group_info_to_index :: proc(gi: Group_Info, pid: Pattern_ID, name: string) -> (index: int, ok: bool) {
	if gi == nil || int(pid) >= len(gi.name_to_index) {
		return 0, false
	}
	i := gi.name_to_index[pid][name] or_return
	return int(i), true
}

// Returns the starting and ending slot corresponding to the given capturing
// group for the given pattern. The ending slot is always one more than the
// starting slot returned.
//
// If either the pattern ID or the capture index is invalid, then this
// returns false.
group_info_slots :: proc(gi: Group_Info, pid: Pattern_ID, group_index: int) -> (start, end: int, ok: bool) {
	// Since 'slot' only even returns valid starting slots, we know that
	// there must also be an end slot and that end slot is always one more
	// than the start slot.
	s := group_info_slot(gi, pid, group_index) or_return
	return s, s + 1, true
}

// Returns the starting slot corresponding to the given capturing group for
// the given pattern. The ending slot is always one more than the value
// returned.
//
// If either the pattern ID or the capture index is invalid, then this
// returns false.
group_info_slot :: proc(gi: Group_Info, pid: Pattern_ID, group_index: int) -> (slot: int, ok: bool) {
	if group_index < 0 || group_index >= group_info_group_len(gi, pid) {
		return 0, false
	}
	// At this point, we know that 'pid' refers to a real pattern and that
	// 'group_index' refers to a real group. We therefore also know that
	// the pattern and group can be combined to return a correct slot.
	// That's why we don't need to use checked arithmetic below.
	if group_index == 0 {
		return int(pid) * 2, true
	}
	// As above, we don't need to check that our slot is less than the
	// end of our range since we already know the group index is a
	// valid index for the given pattern.
	start := gi.slot_ranges[pid].start
	return int(start) + ((group_index - 1) * 2), true
}

// Returns the total number of patterns in this `Group_Info`.
//
// This may return zero if the `Group_Info` was constructed with no patterns.
group_info_pattern_len :: proc "contextless" (gi: Group_Info) -> int {
	if gi == nil {
		return 0
	}
	return group_info_inner_pattern_len((^Group_Info_Inner)(gi))
}

// Return the number of capture groups in a pattern.
//
// If the pattern ID is invalid, then this returns `0`.
group_info_group_len :: proc "contextless" (gi: Group_Info, pid: Pattern_ID) -> int {
	if gi == nil {
		return 0
	}
	return group_info_inner_group_len((^Group_Info_Inner)(gi), pid)
}

// Return the total number of capture groups across all patterns.
//
// This includes implicit groups that represent the entire match of a
// pattern.
group_info_all_group_len :: proc "contextless" (gi: Group_Info) -> int {
	return group_info_slot_len(gi) / 2
}

// Returns the total number of slots in this `Group_Info` across all
// patterns.
//
// The total number of slots is always twice the total number of capturing
// groups, including both implicit and explicit groups.
group_info_slot_len :: proc "contextless" (gi: Group_Info) -> int {
	if gi == nil {
		return int(SMALL_INDEX_ZERO)
	}
	return int(group_info_inner_small_slot_len((^Group_Info_Inner)(gi)))
}

// Returns the total number of slots for implicit capturing groups.
//
// This is like `group_info_slot_len`, except it doesn't include the explicit
// slots for each pattern. Since there are always exactly 2 implicit slots for
// each pattern, the number of implicit slots is always equal to twice the
// number of patterns.
group_info_implicit_slot_len :: proc "contextless" (gi: Group_Info) -> int {
	return group_info_pattern_len(gi) * 2
}

// Returns the memory usage, in bytes, of this `Group_Info`, counted with a
// fixed size per value, so that a size limit means the same on every target.
//
// This does **not** include the stack size used up by this `Group_Info`.
group_info_memory_usage :: proc "contextless" (gi: Group_Info) -> int {
	if gi == nil {
		return COUNTED_SIZE_OF_GROUP_INFO_INNER
	}
	return(
		COUNTED_SIZE_OF_GROUP_INFO_INNER +
		len(gi.slot_ranges) * COUNTED_SIZE_OF_SLOT_RANGE +
		len(gi.name_to_index) * COUNTED_SIZE_OF_CAPTURE_NAME_MAP +
		len(gi.index_to_name) * COUNTED_SIZE_OF_LIST +
		gi.memory_extra \
	)
}

// What `group_info_memory_usage` counts for each value: see
// `COUNTED_SIZE_OF_INNER`.
@(private = "file")
COUNTED_SIZE_OF_GROUP_INFO_INNER :: 80
@(private = "file")
COUNTED_SIZE_OF_SLOT_RANGE :: 8
@(private = "file")
COUNTED_SIZE_OF_CAPTURE_NAME_MAP :: 48
@(private = "file")
COUNTED_SIZE_OF_LIST :: 24
@(private = "file")
COUNTED_SIZE_OF_SHARED_STRING :: 16
@(private = "file")
COUNTED_SIZE_OF_SMALL_INDEX :: 4

// The data that every clone of a `Group_Info` shares.
//
// The keys of `name_to_index` alias the names in `index_to_name`.
@(private)
Group_Info_Inner :: struct {
	arc:           support.Arc,
	slot_ranges:   [dynamic]Group_Info_Inner_Slot_Range, // Owned.
	name_to_index: [dynamic]map[string]Small_Index, // Owned; keys borrow index_to_name's names.
	index_to_name: [dynamic][dynamic]Maybe(string), // Owned, names too.
	memory_extra:  int,
	allocator:     runtime.Allocator,
}

// The start and end of a pattern's explicit slots.
@(private)
Group_Info_Inner_Slot_Range :: struct {
	start: Small_Index,
	end:   Small_Index,
}

// Frees what the group info owns, but not its block.
@(private = "file")
group_info_inner_destroy :: proc(inner: ^Group_Info_Inner) {
	delete(inner.slot_ranges)
	for &m in inner.name_to_index {
		delete(m)
	}
	delete(inner.name_to_index)
	for &names in inner.index_to_name {
		for name in names {
			if s, ok := name.?; ok {
				delete(s, inner.allocator)
			}
		}
		delete(names)
	}
	delete(inner.index_to_name)
}

// This adds the first unnamed group for the given pattern ID. The given pattern
// ID must be zero if this is the first call, or must be exactly one more than
// the pattern ID of the previous call.
//
// This can be thought of as initializing the state for the given pattern and
// closing off the state for any previous pattern.
@(private = "file")
group_info_inner_add_first_group :: proc(inner: ^Group_Info_Inner, pid: Pattern_ID) {
	// `group_info_make`, the one caller, adds the patterns in order.
	assert(int(pid) == len(inner.slot_ranges))
	assert(int(pid) == len(inner.name_to_index))
	assert(int(pid) == len(inner.index_to_name))
	// This is the start of our slots for the explicit capturing groups.
	// Note that since the slots for the 0th group for every pattern appear
	// before any slots for the nth group (where n > 0) in any pattern, we
	// will have to fix up the slot ranges once we know how many patterns
	// we've added capture groups for.
	slot_start := group_info_inner_small_slot_len(inner)
	append(&inner.slot_ranges, Group_Info_Inner_Slot_Range{slot_start, slot_start})
	append(&inner.name_to_index, make(map[string]Small_Index, inner.allocator))
	names := make([dynamic]Maybe(string), inner.allocator)
	append(&names, nil)
	append(&inner.index_to_name, names)
	inner.memory_extra += COUNTED_SIZE_OF_SHARED_STRING
}

// Add an explicit capturing group for the given pattern with the given
// index. If the group has a name, then that must be given as well.
//
// Note that every capturing group except for the first or zeroth group is
// explicit.
//
// This returns an error if adding this group would result in overflowing
// slot indices or if a capturing group with the same name for this pattern
// has already been added.
@(private = "file")
group_info_inner_add_explicit_group :: proc(
	inner: ^Group_Info_Inner,
	pid: Pattern_ID,
	group: Small_Index,
	maybe_name: Maybe(string),
) -> Group_Info_Error {
	// We also need to check that the slot index generated for this group is
	// also valid. Although, this is a little weird because we offset these
	// indices below, at which point, we'll have to recheck them. Gosh this is
	// annoying. The '+2' can't overflow, since 'end' is a small index.
	end := &inner.slot_ranges[pid].end
	new_end, new_end_err := small_index_make(int(end^) + 2)
	if new_end_err != nil {
		return group_info_error_too_many_groups(pid, int(group))
	}
	end^ = new_end
	if name, ok := maybe_name.?; ok {
		if name in inner.name_to_index[pid] {
			return group_info_error_make(
				Group_Info_Error_Kind_Duplicate{pattern = pid, name = strings.clone(name, context.temp_allocator)},
			)
		}
		owned := strings.clone(name, inner.allocator)
		inner.name_to_index[pid][owned] = group
		append(&inner.index_to_name[pid], owned)
		// The name counts once for each of the two maps.
		inner.memory_extra += 2 * (len(owned) + COUNTED_SIZE_OF_SHARED_STRING)
		// And also the value entry for the 'name_to_index' map. This is
		// probably an underestimate for 'name_to_index' since maps likely have
		// some non-zero overhead, but we assume here that they have zero
		// overhead.
		inner.memory_extra += COUNTED_SIZE_OF_SMALL_INDEX
	} else {
		append(&inner.index_to_name[pid], nil)
		inner.memory_extra += COUNTED_SIZE_OF_SHARED_STRING
	}
	// This is a sanity assert that checks that our group index is in line with
	// the number of groups added so far for this pattern.
	assert(small_index_one_more(group) == group_info_inner_group_len(inner, pid))
	// And is also in line with the 'index_to_name' map.
	assert(small_index_one_more(group) == len(inner.index_to_name[pid]))
	return nil
}

// This corrects the slot ranges to account for the slots corresponding
// to the zeroth group of each pattern. That is, every slot range is
// offset by 'pattern_len() * 2', since each pattern uses two slots to
// represent the zeroth group.
@(private = "file")
group_info_inner_fixup_slot_ranges :: proc(inner: ^Group_Info_Inner) -> Group_Info_Error {
	// The number of patterns fits in a small index, so twice that number
	// doesn't overflow.
	offset := group_info_inner_pattern_len(inner) * 2
	for &range, i in inner.slot_ranges {
		pid := Pattern_ID(i)
		start := &range.start
		end := &range.end
		group_len := 1 + ((int(end^) - int(start^)) / 2)
		new_end, overflow := intrinsics.overflow_add(int(end^), offset)
		if overflow {
			return group_info_error_too_many_groups(pid, group_len)
		}
		new_end_idx, new_end_err := small_index_make(new_end)
		if new_end_err != nil {
			return group_info_error_too_many_groups(pid, group_len)
		}
		end^ = new_end_idx
		// Since start <= end, if end is valid then start must be too.
		start^ = Small_Index(int(start^) + offset)
	}
	return nil
}

// Return the total number of patterns represented by this capture slot
// info.
@(private = "file")
group_info_inner_pattern_len :: proc "contextless" (inner: ^Group_Info_Inner) -> int {
	return len(inner.slot_ranges)
}

// Return the total number of capturing groups for the given pattern. If
// the given pattern isn't valid for this capture slot info, then 0 is
// returned.
@(private = "file")
group_info_inner_group_len :: proc "contextless" (inner: ^Group_Info_Inner, pid: Pattern_ID) -> int {
	if int(pid) >= len(inner.slot_ranges) {
		return 0
	}
	range := inner.slot_ranges[pid]
	// start<=end by construction, and there are never more groups than a small
	// index can count, so this doesn't overflow.
	return 1 + ((int(range.end) - int(range.start)) / 2)
}

// Return the total number of slots in this capture slot info as a
// "small index."
@(private = "file")
group_info_inner_small_slot_len :: proc "contextless" (inner: ^Group_Info_Inner) -> Small_Index {
	// Since slots are allocated in order of pattern (starting at 0) and
	// then in order of capture group, it follows that the number of slots
	// is the end of the range of slots for the last pattern. This is
	// true even when the last pattern has no capturing groups, since
	// 'slot_ranges' will still represent it explicitly with an empty
	// range.
	if len(inner.slot_ranges) == 0 {
		return SMALL_INDEX_ZERO
	}
	return inner.slot_ranges[len(inner.slot_ranges) - 1].end
}

// An error that may occur when building a `Group_Info`.
//
// Building a `Group_Info` does a variety of checks to make sure the
// capturing groups satisfy a number of invariants. This includes, but is not
// limited to, ensuring that the first capturing group is unnamed and that
// there are no duplicate capture groups for a specific pattern.
//
// Lives in temp memory; nil is success.
Group_Info_Error :: distinct ^Group_Info_Error_Data

// The data of a `Group_Info_Error`.
Group_Info_Error_Data :: struct {
	kind: Group_Info_Error_Kind,
}

// The kind of `Group_Info_Error` that occurred.
@(private)
Group_Info_Error_Kind :: union #no_nil {
	Group_Info_Error_Kind_Too_Many_Patterns,
	Group_Info_Error_Kind_Too_Many_Groups,
	Group_Info_Error_Kind_Missing_Groups,
	Group_Info_Error_Kind_First_Must_Be_Unnamed,
	Group_Info_Error_Kind_Duplicate,
}

// This occurs when too many patterns have been added. i.e., It would
// otherwise overflow a `Pattern_ID`.
@(private)
Group_Info_Error_Kind_Too_Many_Patterns :: struct {
	err: Pattern_ID_Error,
}

// This occurs when too many capturing groups have been added for a
// particular pattern.
@(private)
Group_Info_Error_Kind_Too_Many_Groups :: struct {
	// The ID of the pattern that had too many groups.
	pattern: Pattern_ID,
	// The minimum number of groups that the caller has tried to add for
	// a pattern.
	minimum: int,
}

// An error that occurs when a pattern has no capture groups. Either the
// group info must be empty, or all patterns must have at least one group
// (corresponding to the unnamed group for the entire pattern).
@(private)
Group_Info_Error_Kind_Missing_Groups :: struct {
	// The ID of the pattern that had no capturing groups.
	pattern: Pattern_ID,
}

// An error that occurs when one tries to provide a name for the capture
// group at index 0. This capturing group must currently always be unnamed.
@(private)
Group_Info_Error_Kind_First_Must_Be_Unnamed :: struct {
	// The ID of the pattern that was found to have a named first group.
	pattern: Pattern_ID,
}

// An error that occurs when duplicate capture group names for the same
// pattern are added.
//
// This error can only occur when the builder is used to hand construct NFAs:
// the parser itself rejects patterns with duplicate capture group names.
@(private)
Group_Info_Error_Kind_Duplicate :: struct {
	// The pattern in which the duplicate capture group name was found.
	pattern: Pattern_ID,
	// The duplicate name (temp memory).
	name:    string,
}

@(private = "file")
group_info_error_make :: proc(kind: Group_Info_Error_Kind) -> Group_Info_Error {
	return Group_Info_Error(new_clone(Group_Info_Error_Data{kind = kind}, context.temp_allocator))
}

@(private = "file")
group_info_error_too_many_groups :: proc(pattern: Pattern_ID, minimum: int) -> Group_Info_Error {
	return group_info_error_make(Group_Info_Error_Kind_Too_Many_Groups{pattern = pattern, minimum = minimum})
}

group_info_error_format :: proc(b: ^strings.Builder, err: Group_Info_Error) {
	switch k in err.kind {
	case Group_Info_Error_Kind_Too_Many_Patterns:
		strings.write_string(b, "too many patterns to build capture info: ")
		pattern_id_error_format(b, k.err)
	case Group_Info_Error_Kind_Too_Many_Groups:
		fmt.sbprintf(b, "too many capture groups (at least %d) were found for pattern %d", k.minimum, int(k.pattern))
	case Group_Info_Error_Kind_Missing_Groups:
		fmt.sbprintf(
			b,
			"no capturing groups found for pattern %d (either all patterns have zero groups or all patterns have at least one group)",
			int(k.pattern),
		)
	case Group_Info_Error_Kind_First_Must_Be_Unnamed:
		fmt.sbprintf(
			b,
			"first capture group (at index 0) for pattern %d has a name (it must be unnamed)",
			int(k.pattern),
		)
	case Group_Info_Error_Kind_Duplicate:
		fmt.sbprintf(b, "duplicate capture group name '%s' found for pattern %d", k.name, int(k.pattern))
	}
}
