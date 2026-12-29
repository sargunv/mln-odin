package mln_third_party_regex

// Unicode classes by property name and value, simple case folding and the
// Unicode-aware Perl classes, over the tables of
// `syntax_unicode_tables_*_generated.odin`.
//
// The tables are always there, so `Case_Fold_Error`, `Unicode_Word_Error` and
// `Unicode_Error.Perl_Class_Not_Found` are never returned.

import "core:slice"
import "core:unicode/utf8"

// An error that occurs when dealing with Unicode. `.None` is success.
@(private)
Unicode_Error :: enum u8 {
	None,
	Property_Not_Found,
	Property_Value_Not_Found,
	// Never returned: the tables of the Perl classes are always there.
	Perl_Class_Not_Found,
}

// An error that occurs when the tables of Unicode-aware simple case folding are
// unavailable. `.None` is success.
@(private)
Case_Fold_Error :: enum u8 {
	None,
	Unavailable,
}

// An error that occurs when the table of the Unicode-aware `\w` class is
// unavailable. `.None` is success.
@(private)
Unicode_Word_Error :: enum u8 {
	None,
	Unavailable,
}

// A state oriented traverser of the simple case folding table.
//
// After construction with `simple_case_folder_make`, it is expected that
// callers will use `simple_case_folder_mapping` by calling it with codepoints
// in strictly increasing order. The main idea of this type is that it tries
// hard to make mapping lookups fast by exploiting the structure of the
// underlying table, and the ordering assumption enables this.
@(private)
Simple_Case_Folder :: struct {
	// The simple case fold table. It's a sorted association list, where the
	// keys are Unicode scalar values and the values are the corresponding
	// equivalence class (not including the key) of the "simple" case folded
	// Unicode scalar values.
	table: []Case_Folding_Simple_Entry, // Borrowed: static.
	// The last codepoint that was used for a lookup.
	last:  Maybe(rune),
	// The index to the entry in `table` corresponding to the smallest key `k`
	// such that `k > k0`, where `k0` is the most recent key lookup. Note that
	// in particular, `k0` may not be in the table!
	next:  int,
}

// Create a new simple case folder, returning an error if the underlying
// case folding table is unavailable.
@(private)
simple_case_folder_make :: proc() -> (folder: Simple_Case_Folder, err: Case_Fold_Error) {
	return {table = case_folding_simple[:]}, .None
}

// Return the equivalence class of case folded codepoints for the given
// codepoint. The equivalence class returned never includes the codepoint given.
// If the given codepoint has no case folded codepoints (i.e., no entry in the
// underlying case folding table), then this returns an empty slice.
//
// This is fast for strictly increasing values of `c_`. After a value that is
// less than or equal to the previous call's, the walk starts again from the
// table's start.
@(private)
simple_case_folder_mapping :: proc(self: ^Simple_Case_Folder, c_: rune) -> []rune {
	if last, ok := self.last.?; ok && c_ <= last {
		self.next = 0
	}
	self.last = c_
	if self.next >= len(self.table) {
		return nil
	}
	if entry := self.table[self.next]; entry.char == c_ {
		self.next += 1
		return entry.folds
	}
	i, found := simple_case_folder_get(self, c_)
	if !found {
		self.next = i
		return nil
	}
	self.next = i + 1
	return self.table[i].folds
}

// Returns true if and only if the given range overlaps with any region of the
// underlying case folding table. That is, when true, there exists at least one
// codepoint in the inclusive range `[start, end]` that has a non-trivial
// equivalence class of case folded codepoints. Conversely, when this returns
// false, all codepoints in the range `[start, end]` correspond to the trivial
// equivalence class of case folded codepoints, i.e., itself.
//
// This is useful to call before iterating over the codepoints in the range and
// looking up the mapping for each. If you know none of the mappings will return
// anything, then you might be able to skip doing it altogether.
//
// An empty range (`end < start`) overlaps nothing.
@(private)
simple_case_folder_overlaps :: proc(self: ^Simple_Case_Folder, start, end: rune) -> bool {
	if start > end {
		return false
	}
	Range :: struct {
		start, end: rune,
	}
	_, found := slice.binary_search_by(
		self.table,
		Range{start, end},
		proc(entry: Case_Folding_Simple_Entry, r: Range) -> slice.Ordering {
			c := entry.char
			if r.start <= c && c <= r.end {
				return .Equal
			}
			if c > r.end {
				return .Greater
			}
			return .Less
		},
	)
	return found
}

// Returns the index at which `c_` occurs in the simple case fold table. If it
// does not occur, then `found` is false and `i` is the index of the first entry
// with a larger `char`.
@(private = "file")
simple_case_folder_get :: proc(self: ^Simple_Case_Folder, c_: rune) -> (i: int, found: bool) {
	return slice.binary_search_by(self.table, c_, proc(entry: Case_Folding_Simple_Entry, c_: rune) -> slice.Ordering {
		return slice.cmp(entry.char, c_)
	})
}

// A query for finding a character class defined by Unicode. This supports
// either use of a property name directly, or lookup by property value. The
// former generally refers to Binary properties (see UTS#44, Table 8), but
// as a special exception (see UTS#18, Section 1.2) both general categories
// (an enumeration) and scripts (a catalog) are supported as if each of their
// possible values were a binary property.
//
// In all circumstances, property names and values are normalized and
// canonicalized. That is, `GC == gc == GeneralCategory == general_category`.
//
// The strings are borrowed from the caller.
@(private)
Class_Query :: union #no_nil {
	// Return a class corresponding to a Unicode binary property, named by a
	// single letter.
	rune,
	// Return a class corresponding to a Unicode binary property.
	//
	// Note that, by special exception (see UTS#18, Section 1.2), both general
	// category values and script values are permitted here as if they were a
	// binary property.
	string,
	// Return a class corresponding to all codepoints whose property
	// (identified by `property_name`) corresponds to the given value
	// (identified by `property_value`).
	Class_Query_By_Value,
}

@(private)
Class_Query_By_Value :: struct {
	// A property name.
	property_name:  string,
	// A property value.
	property_value: string,
}

@(private)
class_query_canonicalize :: proc(self: ^Class_Query) -> (canon: Canonical_Class_Query, err: Unicode_Error) {
	switch q in self^ {
	case rune:
		bytes, n := utf8.encode_rune(q)
		return class_query_canonical_binary(string(bytes[:n]))
	case string:
		return class_query_canonical_binary(q)
	case Class_Query_By_Value:
		property_name := symbolic_name_normalize(q.property_name)
		defer delete(property_name)
		property_value := symbolic_name_normalize(q.property_value)
		defer delete(property_value)

		canon_name, found := canonical_prop(property_name) or_return
		if !found {
			return {}, .Property_Not_Found
		}
		switch canon_name {
		case "General_Category":
			canon, ok := canonical_gencat(property_value) or_return
			if !ok {
				return {}, .Property_Value_Not_Found
			}
			return Canonical_Class_Query_General_Category(canon), .None
		case "Script":
			canon, ok := canonical_script(property_value) or_return
			if !ok {
				return {}, .Property_Value_Not_Found
			}
			return Canonical_Class_Query_Script(canon), .None
		case:
			vals := property_values(canon_name) or_return
			if vals == nil {
				return {}, .Property_Value_Not_Found
			}
			canon_val, ok := canonical_value(vals, property_value)
			if !ok {
				return {}, .Property_Value_Not_Found
			}
			return Canonical_Class_Query_By_Value{canon_name, canon_val}, .None
		}
	}
	return
}

@(private = "file")
class_query_canonical_binary :: proc(name: string) -> (canon: Canonical_Class_Query, err: Unicode_Error) {
	norm := symbolic_name_normalize(name)
	defer delete(norm)

	// This is a special case where 'cf' refers to the 'Format' general
	// category, but where the 'cf' abbreviation is also an abbreviation
	// for the 'Case_Folding' property. But we want to treat it as
	// a general category. (Currently, we don't even support the
	// 'Case_Folding' property. But if we do in the future, users will be
	// required to spell it out.)
	//
	// Also 'sc' refers to the 'Currency_Symbol' general category, but is
	// also the abbreviation for the 'Script' property. So we avoid calling
	// 'canonical_prop' for it too, which would erroneously normalize it
	// to 'Script'.
	//
	// Another case: 'lc' is an abbreviation for the 'Cased_Letter'
	// general category, but is also an abbreviation for the 'Lowercase_Mapping'
	// property. We don't currently support the latter, so as with 'cf'
	// above, we treat 'lc' as 'Cased_Letter'.
	if norm != "cf" && norm != "sc" && norm != "lc" {
		if canon, ok := canonical_prop(norm) or_return; ok {
			return Canonical_Class_Query_Binary(canon), .None
		}
	}
	if canon, ok := canonical_gencat(norm) or_return; ok {
		return Canonical_Class_Query_General_Category(canon), .None
	}
	if canon, ok := canonical_script(norm) or_return; ok {
		return Canonical_Class_Query_Script(canon), .None
	}
	return {}, .Property_Not_Found
}

// Like `Class_Query`, but its parameters have been canonicalized. This also
// differentiates binary properties from flattened general categories and
// scripts.
//
// The strings are static: they come from the tables.
@(private)
Canonical_Class_Query :: union #no_nil {
	// The canonical binary property name.
	Canonical_Class_Query_Binary,
	// The canonical general category name.
	Canonical_Class_Query_General_Category,
	// The canonical script name.
	Canonical_Class_Query_Script,
	// An arbitrary association between property and value, both of which have
	// been canonicalized.
	//
	// Note that by construction, the property name is never General_Category or
	// Script. Those two cases are subsumed by the eponymous variants.
	Canonical_Class_Query_By_Value,
}

@(private)
Canonical_Class_Query_Binary :: distinct string

@(private)
Canonical_Class_Query_General_Category :: distinct string

@(private)
Canonical_Class_Query_Script :: distinct string

@(private)
Canonical_Class_Query_By_Value :: struct {
	// The canonical property name.
	property_name:  string,
	// The canonical property value.
	property_value: string,
}

// Looks up a Unicode class given a query. If one doesn't exist, then
// an error is returned.
//
// Returns memory from `allocator`; free with `hir_class_unicode_destroy`.
@(private)
class :: proc(query: Class_Query, allocator := context.allocator) -> (cls: Hir_Class_Unicode, err: Unicode_Error) {
	query := query
	canon := class_query_canonicalize(&query) or_return
	switch c in canon {
	case Canonical_Class_Query_Binary:
		return bool_property(string(c), allocator)
	case Canonical_Class_Query_General_Category:
		return gencat(string(c), allocator)
	case Canonical_Class_Query_Script:
		return property_class(script_by_name[:], string(c), allocator)
	case Canonical_Class_Query_By_Value:
		switch c.property_name {
		case "Age":
			sets := ages(c.property_value) or_return
			cls = hir_class_unicode_empty(allocator)
			for set in sets {
				set_class := unicode_hir_class(set.ranges, allocator)
				hir_class_unicode_union(&cls, &set_class)
				hir_class_unicode_destroy(&set_class)
			}
			return cls, .None
		case "Script_Extensions":
			return property_class(script_extension_by_name[:], c.property_value, allocator)
		case "Grapheme_Cluster_Break":
			return property_class(grapheme_cluster_break_by_name[:], c.property_value, allocator)
		case "Sentence_Break":
			return property_class(sentence_break_by_name[:], c.property_value, allocator)
		case "Word_Break":
			return property_class(word_break_by_name[:], c.property_value, allocator)
		case:
			// What else should we support?
			return {}, .Property_Not_Found
		}
	}
	return
}

// Returns a Unicode aware class for \w.
//
// Returns memory from `allocator`; free with `hir_class_unicode_destroy`.
@(private)
perl_word :: proc(allocator := context.allocator) -> (cls: Hir_Class_Unicode, err: Unicode_Error) {
	return unicode_hir_class(perl_word_table[:], allocator), .None
}

// Returns a Unicode aware class for \s.
//
// Returns memory from `allocator`; free with `hir_class_unicode_destroy`.
@(private)
perl_space :: proc(allocator := context.allocator) -> (cls: Hir_Class_Unicode, err: Unicode_Error) {
	return unicode_hir_class(WHITE_SPACE, allocator), .None
}

// Returns a Unicode aware class for \d.
//
// Returns memory from `allocator`; free with `hir_class_unicode_destroy`.
@(private)
perl_digit :: proc(allocator := context.allocator) -> (cls: Hir_Class_Unicode, err: Unicode_Error) {
	return unicode_hir_class(DECIMAL_NUMBER, allocator), .None
}

// Build a Unicode HIR class from a sequence of Unicode scalar value ranges.
//
// Returns memory from `allocator`; free with `hir_class_unicode_destroy`.
@(private)
unicode_hir_class :: proc(ranges: []Range_Entry, allocator := context.allocator) -> Hir_Class_Unicode {
	hir_ranges := make([]Class_Unicode_Range, len(ranges), allocator)
	defer delete(hir_ranges, allocator)
	for r, i in ranges {
		hir_ranges[i] = class_unicode_range_make(r.first, r.last)
	}
	return hir_class_unicode_make(hir_ranges, allocator)
}

// Returns true only if the given codepoint is in the `\w` character class.
@(private)
unicode_is_word_character :: proc(c_: rune) -> (is_word: bool, err: Unicode_Word_Error) {
	if 0 <= c_ && c_ <= 0xFF && is_word_byte(u8(c_)) {
		return true, .None
	}
	_, found := slice.binary_search_by(perl_word_table[:], c_, proc(r: Range_Entry, c_: rune) -> slice.Ordering {
		start, end := r.first, r.last
		if start <= c_ && c_ <= end {
			return .Equal
		}
		if start > c_ {
			return .Greater
		}
		return .Less
	})
	return found, .None
}

@(private = "file")
canonical_gencat :: proc(normalized_value: string) -> (canon: string, ok: bool, err: Unicode_Error) {
	switch normalized_value {
	case "any":
		return "Any", true, .None
	case "assigned":
		return "Assigned", true, .None
	case "ascii":
		return "ASCII", true, .None
	case:
		gencats := property_values("General_Category") or_return
		return canonical_value(gencats, normalized_value), .None
	}
}

@(private = "file")
canonical_script :: proc(normalized_value: string) -> (canon: string, ok: bool, err: Unicode_Error) {
	scripts := property_values("Script") or_return
	return canonical_value(scripts, normalized_value), .None
}

// Find the canonical property name for the given normalized property name.
//
// `ok` is false if no such property exists.
//
// The normalized property name must have been normalized according to UAX44
// LM3, which can be done using `symbolic_name_normalize`.
@(private = "file")
canonical_prop :: proc(normalized_name: string) -> (canon: string, ok: bool, err: Unicode_Error) {
	i, found := slice.binary_search_by(
		property_names[:],
		normalized_name,
		proc(entry: Property_Names_Entry, name: string) -> slice.Ordering {
			return slice.cmp(entry.name, name)
		},
	)
	if !found {
		return
	}
	return property_names[i].canonical, true, .None
}

// Find the canonical property value for the given normalized property
// value.
//
// The given property values should correspond to the values for the property
// under question, which can be found using `property_values`.
//
// `ok` is false if no such property value exists.
//
// The normalized property value must have been normalized according to
// UAX44 LM3, which can be done using `symbolic_name_normalize`.
@(private = "file")
canonical_value :: proc(vals: []Property_Names_Entry, normalized_value: string) -> (canonical: string, ok: bool) {
	i := slice.binary_search_by(
		vals,
		normalized_value,
		proc(entry: Property_Names_Entry, value: string) -> slice.Ordering {
			return slice.cmp(entry.name, value)
		},
	) or_return
	return vals[i].canonical, true
}

// Return the table of property values for the given property name, nil when
// there is none.
@(private = "file")
property_values :: proc(canonical_property_name: string) -> (vals: []Property_Names_Entry, err: Unicode_Error) {
	i, found := slice.binary_search_by(
		property_values_table[:],
		canonical_property_name,
		proc(entry: Property_Values_Entry, name: string) -> slice.Ordering {
			return slice.cmp(entry.property, name)
		},
	)
	if !found {
		return nil, .None
	}
	return property_values_table[i].values, .None
}

// The ranges of `canonical` in `name_map`; `found` is false when it has
// none.
@(private = "file")
property_set :: proc(name_map: []By_Name_Entry, canonical: string) -> (ranges: []Range_Entry, ok: bool) {
	i := slice.binary_search_by(name_map, canonical, proc(entry: By_Name_Entry, name: string) -> slice.Ordering {
		return slice.cmp(entry.name, name)
	}) or_return
	return name_map[i].ranges, true
}

// The Unicode Age sets, in chronological order.
@(private = "file", rodata)
age_sets := [?]By_Name_Entry {
	{"V1_1", V1_1},
	{"V2_0", V2_0},
	{"V2_1", V2_1},
	{"V3_0", V3_0},
	{"V3_1", V3_1},
	{"V3_2", V3_2},
	{"V4_0", V4_0},
	{"V4_1", V4_1},
	{"V5_0", V5_0},
	{"V5_1", V5_1},
	{"V5_2", V5_2},
	{"V6_0", V6_0},
	{"V6_1", V6_1},
	{"V6_2", V6_2},
	{"V6_3", V6_3},
	{"V7_0", V7_0},
	{"V8_0", V8_0},
	{"V9_0", V9_0},
	{"V10_0", V10_0},
	{"V11_0", V11_0},
	{"V12_0", V12_0},
	{"V12_1", V12_1},
	{"V13_0", V13_0},
	{"V14_0", V14_0},
	{"V15_0", V15_0},
	{"V15_1", V15_1},
	{"V16_0", V16_0},
}
#assert(len(age_sets) == len(age_by_name), "ages are out of sync")

// Returns the Unicode Age sets: each item corresponds to a set of codepoints
// that were added in a particular revision of Unicode. The items are in
// chronological order; each one's `ranges` are its codepoints.
//
// If the given age value isn't valid, then an error is returned instead.
@(private = "file")
ages :: proc(canonical_age: string) -> (sets: []By_Name_Entry, err: Unicode_Error) {
	for entry, i in age_sets {
		if canonical_age == entry.name {
			return age_sets[:i + 1], .None
		}
	}
	return nil, .Property_Value_Not_Found
}

// Returns the Unicode HIR class corresponding to the given general category.
//
// Name canonicalization is assumed to be performed by the caller.
//
// If the given general category could not be found, then an error is returned.
@(private = "file")
gencat :: proc(
	canonical_name: string,
	allocator := context.allocator,
) -> (
	cls: Hir_Class_Unicode,
	err: Unicode_Error,
) {
	switch canonical_name {
	case "Decimal_Number":
		return perl_digit(allocator)
	case "ASCII":
		return unicode_hir_class([]Range_Entry{{0x00, 0x7F}}, allocator), .None
	case "Any":
		return unicode_hir_class([]Range_Entry{{0x00, 0x10FFFF}}, allocator), .None
	case "Assigned":
		cls = gencat("Unassigned", allocator) or_return
		hir_class_unicode_negate(&cls)
		return cls, .None
	case:
		return property_class(general_category_by_name[:], canonical_name, allocator)
	}
}

// Returns the Unicode HIR class that `name_map` has for the given name.
//
// Name canonicalization is assumed to be performed by the caller.
//
// `.Property_Value_Not_Found` if there is none.
@(private = "file")
property_class :: proc(
	name_map: []By_Name_Entry,
	canonical_name: string,
	allocator := context.allocator,
) -> (
	cls: Hir_Class_Unicode,
	err: Unicode_Error,
) {
	ranges, found := property_set(name_map, canonical_name)
	if !found {
		return {}, .Property_Value_Not_Found
	}
	return unicode_hir_class(ranges, allocator), .None
}

// Returns the Unicode HIR class corresponding to the given Unicode boolean
// property.
//
// Name canonicalization is assumed to be performed by the caller.
//
// If the given boolean property could not be found, then an error is returned.
@(private = "file")
bool_property :: proc(
	canonical_name: string,
	allocator := context.allocator,
) -> (
	cls: Hir_Class_Unicode,
	err: Unicode_Error,
) {
	switch canonical_name {
	case "Decimal_Number":
		return perl_digit(allocator)
	case "White_Space":
		return perl_space(allocator)
	case:
		ranges, found := property_set(property_bool_by_name[:], canonical_name)
		if !found {
			return {}, .Property_Not_Found
		}
		return unicode_hir_class(ranges, allocator), .None
	}
}

// Like `symbolic_name_normalize_bytes`, but operates on a copy of a string.
//
// Returns memory from `allocator`.
@(private)
symbolic_name_normalize :: proc(x: string, allocator := context.allocator) -> string {
	tmp := make([]u8, len(x), allocator)
	copy(tmp, x)
	return string(symbolic_name_normalize_bytes(tmp))
}

// Normalize the given symbolic name in place according to UAX44-LM3.
//
// A "symbolic name" typically corresponds to property names and property value
// aliases. Note, though, that it should not be applied to property string
// values.
//
// The slice returned contains only ASCII bytes for all possible values of
// `slice_`.
//
// See: https://unicode.org/reports/tr44/#UAX44-LM3
@(private)
symbolic_name_normalize_bytes :: proc(slice_: []u8) -> []u8 {
	// I couldn't find a place in the standard that specified that property
	// names/aliases had a particular structure (unlike character names), but
	// we assume that it's ASCII only and drop anything that isn't ASCII.
	start := 0
	starts_with_is := false
	if len(slice_) >= 2 {
		// Ignore any "is" prefix.
		prefix := string(slice_[0:2])
		starts_with_is = prefix == "is" || prefix == "IS" || prefix == "iS" || prefix == "Is"
		if starts_with_is {
			start = 2
		}
	}
	next_write := 0
	for i in start ..< len(slice_) {
		b := slice_[i]
		if b == ' ' || b == '_' || b == '-' {
			continue
		}
		if 'A' <= b && b <= 'Z' {
			slice_[next_write] = b + ('a' - 'A')
			next_write += 1
		} else if b <= 0x7F {
			slice_[next_write] = b
			next_write += 1
		}
	}
	// Special case: ISO_Comment has a 'isc' abbreviation. Since we generally
	// ignore 'is' prefixes, the 'isc' abbreviation gets caught in the cross
	// fire and ends up creating an alias for 'c' to 'ISO_Comment', but it
	// is actually an alias for the 'Other' general category.
	if starts_with_is && next_write == 1 && slice_[0] == 'c' {
		slice_[0] = 'i'
		slice_[1] = 's'
		slice_[2] = 'c'
		next_write = 3
	}
	return slice_[:next_write]
}
