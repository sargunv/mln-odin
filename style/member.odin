package mln_style

import "base:runtime"
import "core:slice"
import "core:strings"
import "mln:support"

// Extension members: members of the style's root or of a layer named
// `<namespace>:<name>`, which no style spec member is, and which the style
// spec leaves to extensions.
//
// A style keeps every such member as the JSON value it was given, writes it
// back out and lets the set calls change it. An extension declares a
// `Member`, which gives the member's value a type: a style parses the value
// of a member its registry has once, and readers get the parsed value
// (`members_get`). A member the registry lacks is kept as it is, with a
// warning.

// Where a member is.
Place :: enum {
	// The style's root.
	Root,
	// Every layer, of any type.
	Layer,
}

// An extension's member of the style's root or of every layer, which it
// declares as a package-level variable that nothing writes after start, and
// registers with the engine's registry (`&group.erased_member`, which has no
// refcount).
//
//	Group :: struct { name: string }
//
//	// Not written after start.
//	@(private)
//	group := mln_style.member_layer(
//		Group,
//		"org.example:group",
//		proc(value: ^mln_style.Convertible, _: ^mln_style.Functions) -> (Group, Maybe(mln_style.Convertible_Error)) {
//			name, ok := mln_style.convertible_to_string(value)
//			if !ok {
//				return {}, mln_style.convertible_error_make("expected a group's name", context.temp_allocator)
//			}
//			return Group{name}, nil
//		},
//		group_destroy,
//	)
//
// Crosses threads.
Member :: struct($T: typeid) {
	// Its `owner` is nil: a `Member` has no refcount.
	erased_member: Erased_Member,
	name:          string, // A constant.
	place:         Place,
	// Reads the value from style JSON, whose expressions parse against
	// `functions`. The result comes from the context's allocator.
	parse:         proc(value: ^Convertible, functions: ^Functions) -> (parsed: T, err: Maybe(Convertible_Error)),
	// Frees what a value that `parse` returned owns, with `context.allocator`
	// set as it was for `parse`; nil when `T` owns nothing.
	destroy_t:     proc(value: ^T),
}

// A member of the style's root, whose value `parse` reads and `destroy_t` frees
// (nil when `T` owns nothing).
//
// `name` must be `<namespace>:<name>` (`is_extension_member`), which nothing
// checks here. Contextless, so that it can initialize a package-level variable.
@(require_results)
member_root :: proc "contextless" (
	$T: typeid,
	name: string,
	parse: proc(value: ^Convertible, functions: ^Functions) -> (parsed: T, err: Maybe(Convertible_Error)),
	destroy_t: proc(value: ^T) = nil,
) -> Member(T) {
	return member_make(T, name, .Root, parse, destroy_t)
}

// A member of every layer, as `member_root` makes one of the style's root.
@(require_results)
member_layer :: proc "contextless" (
	$T: typeid,
	name: string,
	parse: proc(value: ^Convertible, functions: ^Functions) -> (parsed: T, err: Maybe(Convertible_Error)),
	destroy_t: proc(value: ^T) = nil,
) -> Member(T) {
	return member_make(T, name, .Layer, parse, destroy_t)
}

@(private = "file", require_results)
member_make :: proc "contextless" (
	$T: typeid,
	name: string,
	place: Place,
	parse: proc(value: ^Convertible, functions: ^Functions) -> (parsed: T, err: Maybe(Convertible_Error)),
	destroy_t: proc(value: ^T),
) -> Member(T) {
	return {
		erased_member = {vtable = member_vtable(T)},
		name = name,
		place = place,
		parse = parse,
		destroy_t = destroy_t,
	}
}

// Whether `name` is an extension member's: it has a `:` with something
// before and after it.
@(require_results)
is_extension_member :: proc(name: string) -> bool {
	return len(name) > 2 && strings.index_byte(name[1:len(name) - 1], ':') >= 0
}

// A `Member` of any value type, a package-level variable or behind a refcount.
// Crosses threads.
Erased_Member :: struct {
	owner:  ^support.Arc, // the implementation's header; nil for a package-level member
	vtable: ^Erased_Member_VTable,
}

Erased_Member_VTable :: struct {
	name:                    proc(m: ^Erased_Member) -> string,
	place:                   proc(m: ^Erased_Member) -> Place,
	// Parses a value of the member: a Strong reference to the parsed value,
	// or why the value isn't one of the member's, which the caller frees with
	// `convertible_error_destroy`.
	parse:                   proc(
		m: ^Erased_Member,
		value: ^Convertible,
		functions: ^Functions,
	) -> (
		parsed: ^support.Arc_Erased,
		err: Maybe(Convertible_Error),
	),
	// nil: `parse`, and the value depends on nothing.
	parse_with_dependencies: proc(
		m: ^Erased_Member,
		value: ^Convertible,
		functions: ^Functions,
	) -> (
		parsed: ^support.Arc_Erased,
		dependencies: Dependencies,
		err: Maybe(Convertible_Error),
	),
}

// Releases a strong reference; a package-level member has none. Nil is allowed.
erased_member_release :: proc(m: ^Erased_Member) {
	if m != nil {
		support.arc_release(m.owner)
	}
}

// The member's name, as style JSON spells it. Borrowed: valid while `m`
// lives.
@(require_results)
erased_member_name :: proc(m: ^Erased_Member) -> string {
	return m.vtable.name(m)
}

@(require_results)
erased_member_place :: proc(m: ^Erased_Member) -> Place {
	return m.vtable.place(m)
}

// Parses a value of the member: a Strong reference to the parsed value,
// from the context allocator; release it with `support.arc_release`.
//
// Errors: when the value isn't one of the member's (free the error with
// `convertible_error_destroy`).
erased_member_parse :: proc(
	m: ^Erased_Member,
	value: ^Convertible,
	functions: ^Functions,
) -> (
	parsed: ^support.Arc_Erased,
	err: Maybe(Convertible_Error),
) {
	return m.vtable.parse(m, value, functions)
}

// Parses a value of the member and reports the dynamic expression dependencies
// (`.Zoom`, `.Camera`, `.Host`, `.Global_State`) embedded in it. The parsed
// value is as `erased_member_parse`'s.
//
// Errors: when the value isn't one of the member's (free the error with
// `convertible_error_destroy`).
erased_member_parse_with_dependencies :: proc(
	m: ^Erased_Member,
	value: ^Convertible,
	functions: ^Functions,
) -> (
	parsed: ^support.Arc_Erased,
	dependencies: Dependencies,
	err: Maybe(Convertible_Error),
) {
	if m.vtable.parse_with_dependencies == nil {
		parsed, err = erased_member_parse(m, value, functions)
		return parsed, {}, err
	}
	return m.vtable.parse_with_dependencies(m, value, functions)
}

// As `support.erased_make`, but `destroy_t` runs with `context.allocator` set
// to the allocator the value was parsed with, as the last reference may go on a
// thread with another one. Takes ownership of `value`; memory from the context
// allocator.
@(private = "file")
member_box :: proc(value: $T, destroy_t: proc(value: ^T)) -> support.Erased {
	Box :: struct {
		allocator: runtime.Allocator,
		destroy_t: proc(value: ^T),
		value:     T,
	}
	destroy :: proc(ptr: rawptr) {
		box := container_of((^T)(ptr), Box, "value")
		if box.destroy_t != nil {
			support.destroy_with(&box.value, box.destroy_t, box.allocator)
		}
		free(box, box.allocator)
	}
	box := new(Box)
	box^ = {context.allocator, destroy_t, value}
	return {ptr = &box.value, type = T, destroy = destroy}
}

// The vtable of `Member(T)`, one constant per `T`. Contextless, so that the
// initializer of a package-level `Member` can take it.
@(private = "file", require_results)
member_vtable :: proc "contextless" ($T: typeid) -> ^Erased_Member_VTable {
	name :: proc(m: ^Erased_Member) -> string {
		return container_of(m, Member(T), "erased_member").name
	}
	place :: proc(m: ^Erased_Member) -> Place {
		return container_of(m, Member(T), "erased_member").place
	}
	// The member's `parse`, its value boxed (with `destroy_t`) in an `Arc_Erased`
	// from the context allocator.
	parse :: proc(
		m: ^Erased_Member,
		value: ^Convertible,
		functions: ^Functions,
	) -> (
		parsed: ^support.Arc_Erased,
		err: Maybe(Convertible_Error),
	) {
		self := container_of(m, Member(T), "erased_member")
		result, parse_err := self.parse(value, functions)
		if parse_err != nil {
			return nil, parse_err
		}
		return support.arc_erased_create(member_box(result, self.destroy_t)), nil
	}
	@(static, rodata)
	vtable := Erased_Member_VTable {
		name  = name,
		place = place,
		parse = parse,
	}
	return &vtable
}

// The extension members of the style's root or of a layer, by name: each as
// the JSON value it was given, and for a registered member, as its parsed
// value.
//
// The array of the zero value takes the context allocator on its first insert.
// Free it with `members_destroy`. `arc` is zero when it is held by value.
Members :: struct {
	using arc: support.Arc,
	entries:   [dynamic]Entry, // Owned, sorted by name.
}

// One member of `Members`.
@(private = "file")
Entry :: struct {
	name:         string, // Owned.
	json:         Feature_Value, // Owned.
	// nil for a member the registry lacks. Strong.
	parsed:       ^support.Arc_Erased,
	dependencies: Dependencies,
}

// Copies the name and the JSON value into `allocator`, and shares the parsed
// value.
@(private = "file", require_results)
entry_clone :: proc(e: ^Entry, allocator := context.allocator) -> Entry {
	return {
		name = strings.clone(e.name, allocator),
		json = feature_value_clone(&e.json, allocator),
		parsed = support.arc_clone(e.parsed),
		dependencies = e.dependencies,
	}
}

// Frees the name and the JSON value, which came from `allocator`, and releases
// the parsed value.
@(private = "file")
entry_destroy :: proc(e: ^Entry, allocator := context.allocator) {
	delete(e.name, allocator)
	feature_value_destroy(&e.json, allocator)
	support.arc_release(e.parsed)
	e^ = {}
}

// Returns memory from `allocator`; free it with `members_destroy`.
@(require_results)
members_clone :: proc(m: ^Members, allocator := context.allocator) -> Members {
	entries := make([dynamic]Entry, 0, len(m.entries), allocator)
	for &entry in m.entries {
		append(&entries, entry_clone(&entry, allocator))
	}
	return {entries = entries}
}

// Leaves the zero value but for `arc`.
members_destroy :: proc(m: ^Members) {
	support.destroy_list(&m.entries, entry_destroy, m.entries.allocator)
	arc := m.arc
	m^ = {}
	m.arc = arc
}

// The parsed value of `member`, if it is set. Borrowed: valid while `m`
// holds it.
@(require_results)
members_get :: proc(m: ^Members, member: ^Member($T)) -> ^T {
	return members_get_by_name(m, T, member.name)
}

// The parsed value of the member `name`, if it is set and has type `T`.
// Borrowed: valid while `m` holds it.
@(require_results)
members_get_by_name :: proc(m: ^Members, $T: typeid, name: string) -> ^T {
	value, _ := support.arc_erased_get(members_parsed(m, name), T)
	return value
}

// The type-erased parsed value of the member `name`, if it is set (nil
// otherwise). Borrowed: valid while `m` holds it.
@(require_results)
members_parsed :: proc(m: ^Members, name: string) -> ^support.Arc_Erased {
	index, found := members_find(m, name)
	return m.entries[index].parsed if found else nil
}

// The union of dynamic expression dependencies across all parsed members.
@(require_results)
members_dependencies :: proc(m: ^Members) -> Dependencies {
	dependencies: Dependencies
	for entry in m.entries {
		dependencies |= entry.dependencies
	}
	return dependencies
}

// The JSON value of the member `name`, if it is set (nil otherwise).
// Borrowed: valid while `m` holds it.
@(require_results)
members_json :: proc(m: ^Members, name: string) -> ^Feature_Value {
	index, found := members_find(m, name)
	return &m.entries[index].json if found else nil
}

@(require_results)
members_is_empty :: proc(m: ^Members) -> bool {
	return len(m.entries) == 0
}

// Sets the member `name` to the value's JSON, parsed as its parsed value,
// or with nil unsets it. Copies `name`; takes ownership of `value`, whose
// JSON comes from the allocator of `m`'s array (`allocator` for the zero
// value).
@(private)
members_set :: proc(m: ^Members, name: string, value: Maybe(Member_Value), allocator := context.allocator) {
	if m.entries.allocator.procedure == nil {
		m.entries.allocator = allocator
	}
	index, found := members_find(m, name)
	new_value, ok := value.?
	parsed := new_value.parsed.? or_else {}
	switch {
	case found && ok:
		entry := &m.entries[index]
		feature_value_destroy(&entry.json, m.entries.allocator)
		entry.json = new_value.json
		support.arc_release(entry.parsed)
		entry.parsed = parsed.erased
		entry.dependencies = parsed.dependencies
	case found:
		entry := m.entries[index]
		ordered_remove(&m.entries, index)
		entry_destroy(&entry, m.entries.allocator)
	case ok:
		inject_at(
			&m.entries,
			index,
			Entry {
				name = strings.clone(name, m.entries.allocator),
				json = new_value.json,
				parsed = parsed.erased,
				dependencies = parsed.dependencies,
			},
		)
	}
}

// Writes each member into `out` under its name: copies of the names and
// JSON values, from `out`'s allocator.
@(private)
members_serialize :: proc(m: ^Members, out: ^Value_Object) {
	allocator := out.allocator if out.allocator.procedure != nil else context.allocator
	for &entry in m.entries {
		old, replaced := sorted_map_insert(
			out,
			strings.clone(entry.name, allocator),
			feature_value_clone(&entry.json, allocator),
		)
		if replaced {
			feature_value_destroy(&old, allocator)
		}
	}
}

// The position of the member `name`, or where it would go when it isn't
// `found`.
@(private = "file")
members_find :: proc(m: ^Members, name: string) -> (index: int, found: bool) {
	return support.binary_search_by(m.entries[:], name, proc(entry: Entry, name: string) -> slice.Ordering {
		return support.string_cmp(entry.name, name)
	})
}

// Members are equal when their JSON values are: a member's parsed value
// follows from its JSON.
@(require_results)
members_equal :: proc(a, b: ^Members) -> bool {
	if len(a.entries) != len(b.entries) {
		return false
	}
	for &entry, i in a.entries {
		other := &b.entries[i]
		if entry.name != other.name || !feature_value_equal(&entry.json, &other.json) {
			return false
		}
	}
	return true
}

// Writes a map of each name to its JSON value, `{"name": json, ..}`.
members_debug_format :: proc(b: ^strings.Builder, m: ^Members) {
	strings.write_byte(b, '{')
	for &entry, i in m.entries {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		support.write_rust_debug_str(b, entry.name)
		strings.write_string(b, ": ")
		feature_value_debug_format(b, &entry.json)
	}
	strings.write_byte(b, '}')
}
