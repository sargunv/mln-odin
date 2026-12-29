package mln_style

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "core:sync"
import "core:time"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// Source types as values.
//
// A source type is either a compile-time marker type described by a
// `Style_Source_Type_VTable` or a runtime-named `Custom_Style_Source_Type`. A
// style holds each of its sources as a `Source`: its id, the members every
// source has (`Source_Common`), and its type's data shared as an
// `^Erased_Source`. A `Style_Registry` holds every source type as an
// `^Erased_Style_Source_Type`, by name.
//
// A source's description is what loading its options finds, such as the
// tileset of a TileJSON. This package holds it without knowing its type, as
// an `Erased_Description`: the engine's half of the source type says how it
// loads, and the map's loader applies what a load finds as an
// `Edit_Set_Source_Description`.

// What the engine needs to know about a source type besides its data. The
// name identifies the type: two registries that agree on a name agree on
// the type.
//
// `name` is a constant for a marker type and the type's own string for a custom
// one, so whoever keeps the info longer than the type clones it.
Source_Type_Info :: struct {
	// The source type as style JSON names it, or as the API does for a type
	// that style JSON can't create.
	name:       string, // Borrowed: valid while the source type lives.
	// The kind of layer that the type's sources feed.
	layer_kind: Source_Kind,
	// Whether style JSON can create a source of the type.
	from_json:  bool,
}

// A source's description, of the type its source type's loading half names,
// which this package holds without reading it: a strong reference where a field
// or result holds one, or nil for none. `support.arc_erased_get` reads it as
// its type.
Erased_Description :: ^support.Arc_Erased

// A source type's style half: its name, what its sources hold and how style
// JSON describes them.
//
// A marker type `T`, never a value, is a struct whose one field, `options`,
// has the type of its sources' options (`Geo_Json_Source_Type :: struct {
// options: Geo_Json_Source_Options }`). Its style half is a constant
// `Style_Source_Type_VTable(T)`, which the group `style_source_type_vtable`
// finds: each type adds a `<type>_vtable($T: typeid) ->
// ^Style_Source_Type_VTable(T) where T == <Type>`, which it marks
// `// impl(StyleSourceType)`. Generic code takes the marker type as `$T:
// typeid`. This struct is that half as a value. Crosses threads: the table is
// constant.
Style_Source_Type :: struct($T: typeid) {
	vtable: ^Style_Source_Type_VTable(T), // Borrowed: the type's constant table.
}

// The style half of the marker type `T`, and how to clone and free its options.
// A nil `clone_options` is a plain copy, and a nil `destroy_options` means that
// the options own nothing.
Style_Source_Type_VTable :: struct($T: typeid) {
	info:            Source_Type_Info,
	// The data of a source from its style JSON `value`, whose expressions parse
	// against `functions`; only a type whose `info` has `from_json` is asked.
	// Nil fails with "invalid source type".
	from_json:       proc(
		value: ^Convertible,
		functions: ^Functions,
		error: ^Convertible_Error,
		allocator: runtime.Allocator,
	) -> (
		data: Source_Data(T),
		ok: bool,
	),
	// Writes the style JSON members of a source of `options` to `out`, besides
	// its `type`. Nil writes nothing, as a type that style JSON can't create
	// does.
	serialize:       proc(options: ^intrinsics.type_field_type(T, "options"), out: ^Json_Object),
	// Returns a copy from `allocator`.
	clone_options:   proc(
		options: ^intrinsics.type_field_type(T, "options"),
		allocator: runtime.Allocator,
	) -> intrinsics.type_field_type(T, "options"),
	destroy_options: proc(options: ^intrinsics.type_field_type(T, "options")),
}

// The data of a source of the type `T` from its style JSON `value`, whose
// expressions parse against `functions`. On failure `ok` is false and `error`'s
// message, which `error` owns, says why. Returns memory from `allocator`; free
// it with `source_data_destroy`.
style_source_type_from_json :: proc(
	$T: typeid,
	value: ^Convertible,
	functions: ^Functions,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	data: Source_Data(T),
	ok: bool,
) {
	vtable := style_source_type_vtable(T)
	if vtable.from_json == nil {
		convertible_error_set(error, "invalid source type")
		return {}, false
	}
	return vtable.from_json(value, functions, error, allocator)
}

// Writes the style JSON members of a source of `options` to `out`, besides its
// `type`, so that `from_json` makes a source of the same options from them. A
// type that style JSON can't create writes nothing. What it writes comes from
// `out`'s allocator.
style_source_type_serialize :: proc(
	$T: typeid,
	options: ^$O,
	out: ^Json_Object,
) where O ==
	intrinsics.type_field_type(T, "options") {
	vtable := style_source_type_vtable(T)
	if vtable.serialize != nil {
		vtable.serialize(options, out)
	}
}

// A JSON object, as `source_serialize` writes one.
Json_Object :: serde_json.Object

// Sets the member `name` of `out`, whose key is a copy of `name`, and frees the
// value it replaces. Takes ownership of `value`, which comes from `out`'s
// allocator.
@(private)
json_object_put :: proc(out: ^Json_Object, name: string, value: serde_json.Value) {
	replaced, _ := serde_json.object_insert(out, strings.clone(name, out.allocator), value)
	serde_json.value_destroy(&replaced, out.allocator)
}

@(private = "file")
warn_if_overscale_factor_caps_prefetch_delta :: proc(overscale: Maybe(u8), prefetch: Maybe(u8)) {
	prefetch_delta := max(DEFAULT_PREFETCH_ZOOM_DELTA, prefetch.? or_else 0)
	if factor, ok := overscale.?; ok && factor < prefetch_delta {
		support.log_event(
			.Warn,
			LOG_TARGET_STYLE,
			"Parent tile overscale factor caps the prefetch delta",
			{"delta", i64(factor)},
		)
	}
}

// The members every source has, which tune how its tiles load.
Source_Common :: struct {
	// How many zoom levels below the ideal ones to load tiles of first;
	// nil uses the map's.
	prefetch_zoom_delta:          Maybe(u8),
	// How many zoom levels a parent tile may stand in for its children
	// while they load; nil doesn't limit it.
	max_overscale_factor:         Maybe(u8),
	// How long a tile waits before it reloads after its data expires.
	minimum_tile_update_interval: time.Duration,
	// Whether the source's tiles stay out of the offline cache.
	volatile:                     bool,
}

// Compares member by member, since `==` of a struct with padding compares the
// padding too.
@(private, require_results)
source_common_equal :: proc(a, b: Source_Common) -> bool {
	return(
		a.prefetch_zoom_delta == b.prefetch_zoom_delta &&
		a.max_overscale_factor == b.max_overscale_factor &&
		a.minimum_tile_update_interval == b.minimum_tile_update_interval &&
		a.volatile == b.volatile \
	)
}

// The data of a source of the type `T`: its options and what loading them
// found.
//
// Held by value (a source type's `from_json`, the copy `source_data_clone`
// makes) and, once a `Source` holds it, behind a refcount as the implementation
// of its `Erased_Source`, where `source_data_recover` finds it. `arc` and
// `erased_source` are zero when it is held by value. Free one held by value
// with `source_data_destroy`. Crosses threads.
Source_Data :: struct($T: typeid) {
	using arc:     support.Arc,
	erased_source: Erased_Source,
	options:       intrinsics.type_field_type(T, "options"), // Owned.
	// Nil until the source's description loads. Strong.
	description:   Erased_Description,
	// Grows with each change to the options or the data that starts a new
	// load, and tags that load.
	load:          u64,
}

// The copy shares the description. Returns memory from `allocator`; free it
// with `source_data_destroy`.
@(require_results)
source_data_clone :: proc(self: ^Source_Data($T), allocator := context.allocator) -> Source_Data(T) {
	vtable := style_source_type_vtable(T)
	return Source_Data(T) {
		options = vtable.clone_options(&self.options, allocator) if vtable.clone_options != nil else self.options,
		description = support.arc_clone(self.description),
		load = self.load,
	}
}

// Frees the options and releases the description. Leaves the zero value but for
// `arc` and `erased_source`, which the last release still reads.
source_data_destroy :: proc(self: ^Source_Data($T)) {
	vtable := style_source_type_vtable(T)
	if vtable.destroy_options != nil {
		vtable.destroy_options(&self.options)
	}
	self.options = {}
	support.arc_release(self.description)
	self.description = nil
	self.load = 0
}

// `source`'s data as a `T` source's, or nil for another type's. Borrowed:
// valid while `source` lives.
@(require_results)
source_data_recover :: proc($T: typeid, source: ^Source) -> ^Source_Data(T) {
	if source.data.vtable != source_data_vtable(T) {
		return nil
	}
	return source_data_self(T, source.data)
}

// The source's description as a `D`, or nil until it loads or if it's
// another type. Borrowed: valid while `self` lives.
@(require_results)
source_data_description :: proc(self: ^Source_Data($T), $D: typeid) -> ^D {
	description, _ := support.arc_erased_get(self.description, D)
	return description
}

// A source's data, whichever its type.
//
// Embedded in the block of a `Source_Data(T)` or a `Custom_Source_Data`, which
// `source_data_recover` and `custom_source_data_recover` find by its `vtable`.
// Shared by refcount: retain with `erased_source_retain`, release with
// `erased_source_release`. Crosses threads.
Erased_Source :: struct {
	owner:  ^support.Arc, // the implementation's header
	vtable: ^Erased_Source_VTable,
}

Erased_Source_VTable :: struct {
	source_type:      proc(self: ^Erased_Source) -> ^Erased_Style_Source_Type,
	load:             proc(self: ^Erased_Source) -> u64,
	description:      proc(self: ^Erased_Source) -> Erased_Description,
	with_description: proc(
		self: ^Erased_Source,
		description: Erased_Description,
		allocator: runtime.Allocator,
	) -> ^Erased_Source,
	serialize:        proc(self: ^Erased_Source, out: ^Json_Object),
}

// Adds a strong reference and returns `self`. Nil is allowed.
erased_source_retain :: proc(self: ^Erased_Source) -> ^Erased_Source {
	return support.arc_clone(self)
}

// Releases a strong reference; the last one frees the data. Nil is allowed.
erased_source_release :: proc(self: ^Erased_Source) {
	if self != nil {
		support.arc_release(self.owner)
	}
}

// The data's source type. Borrowed: valid while `self` lives.
@(require_results)
erased_source_source_type :: proc(self: ^Erased_Source) -> ^Erased_Style_Source_Type {
	return self.vtable.source_type(self)
}

// `Source_Data.load`.
@(require_results)
erased_source_load :: proc(self: ^Erased_Source) -> u64 {
	return self.vtable.load(self)
}

// `Source_Data.description`: nil until it loads. Borrowed: valid while
// `self` lives.
@(require_results)
erased_source_description :: proc(self: ^Erased_Source) -> Erased_Description {
	return self.vtable.description(self)
}

// This data with `description` in place of its description. Takes ownership
// of `description` (a strong reference). Returns a new block from
// `allocator` with one strong reference; release it with
// `erased_source_release`.
@(require_results)
erased_source_with_description :: proc(
	self: ^Erased_Source,
	description: Erased_Description,
	allocator := context.allocator,
) -> ^Erased_Source {
	return self.vtable.with_description(self, description, allocator)
}

// Writes the source's style JSON members to `out`, `type` included, from
// `out`'s allocator.
erased_source_serialize :: proc(self: ^Erased_Source, out: ^Json_Object) {
	self.vtable.serialize(self, out)
}

// The `Source_Data(T)` whose interface `source` is.
@(private = "file", require_results)
source_data_self :: proc($T: typeid, source: ^Erased_Source) -> ^Source_Data(T) {
	return container_of(source, Source_Data(T), "erased_source")
}

// A new block from `allocator` with one strong reference. Takes ownership of
// `data`.
@(private = "file", require_results)
source_data_box :: proc(data: Source_Data($T), allocator: runtime.Allocator) -> ^Erased_Source {
	self := support.arc_create(data, source_data_destroy, allocator)
	self.erased_source = {
		owner  = &self.arc,
		vtable = source_data_vtable(T),
	}
	return &self.erased_source
}

// The `Erased_Source` vtable of `Source_Data(T)`, one per `T`.
@(private = "file")
source_data_vtable :: proc($T: typeid) -> ^Erased_Source_VTable {
	@(static, rodata)
	vtable := Erased_Source_VTable {
		source_type = proc(s: ^Erased_Source) -> ^Erased_Style_Source_Type {
			return &source_type_entry_instance(T).erased_style_source_type
		},
		load = proc(s: ^Erased_Source) -> u64 {
			return source_data_self(T, s).load
		},
		description = proc(s: ^Erased_Source) -> Erased_Description {
			return source_data_self(T, s).description
		},
		with_description = proc(
			s: ^Erased_Source,
			description: Erased_Description,
			allocator: runtime.Allocator,
		) -> ^Erased_Source {
			self := source_data_self(T, s)
			clone_options := style_source_type_vtable(T).clone_options
			return source_data_box(
				Source_Data(T) {
					options = clone_options(&self.options, allocator) if clone_options != nil else self.options,
					description = description,
					load = self.load,
				},
				allocator,
			)
		},
		serialize = proc(s: ^Erased_Source, out: ^Json_Object) {
			info := style_source_type_vtable(T).info
			json_object_put(out, "type", serde_json.value_from_str(info.name, out.allocator))
			style_source_type_serialize(T, &source_data_self(T, s).options, out)
		},
	}
	return &vtable
}

// Parses a runtime-defined source's ID and JSON options into a description.
//
// The call returns a strong reference to the description, or the error message
// (in temp memory). Crosses threads.
Custom_Source_Parser :: ^support.Arc_Closure(
	proc(env: rawptr, id: string, options_json: string) -> (description: Erased_Description, err: Maybe(string)),
)

// Why a runtime-defined source type failed validation; `.None` is success.
Custom_Source_Error :: enum u8 {
	None,
	Empty_Source_Name,
}

// Writes the error's text.
custom_source_error_format :: proc(b: ^strings.Builder, err: Custom_Source_Error) {
	switch err {
	case .None:
	case .Empty_Source_Name:
		strings.write_string(b, "custom source type name must not be empty")
	}
}

// A reference-counted source type that is defined at run time: share one with
// `support.arc_clone`, and release it with `support.arc_release`. It holds the
// `Erased_Style_Source_Type` interface of the custom type, whose `owner` is
// this block's header. Crosses threads.
Custom_Style_Source_Type :: struct {
	using arc:                support.Arc,
	erased_style_source_type: Erased_Style_Source_Type,
	info:                     Source_Type_Info, // `name` Owned.
	parser:                   Custom_Source_Parser, // Strong; nil for none.
}

// Frees the info's name and releases the parser.
@(private = "file")
custom_style_source_type_destroy :: proc(self: ^Custom_Style_Source_Type) {
	delete(self.info.name, self.arc.allocator)
	support.arc_release(self.parser)
}

// Writes `CustomStyleSourceType { info: .., has_parser: .., .. }`.
custom_style_source_type_debug_format :: proc(b: ^strings.Builder, self: ^Custom_Style_Source_Type) {
	strings.write_string(b, "CustomStyleSourceType { info: SourceTypeInfo { name: ")
	support.write_rust_debug_str(b, self.info.name)
	strings.write_string(b, ", layer_kind: ")
	strings.write_string(b, source_kind_debug_names[self.info.layer_kind])
	strings.write_string(b, ", from_json: ")
	strings.write_string(b, "true" if self.info.from_json else "false")
	strings.write_string(b, " }, has_parser: ")
	strings.write_string(b, "true" if self.parser != nil else "false")
	strings.write_string(b, ", .. }")
}

// Validates `info` and constructs a runtime-defined style source type. Copies
// `info.name`; takes ownership of `parser_` (a strong reference, or nil for
// none), which it releases on failure. Returns memory from `allocator`; release
// it with `support.arc_release`.
//
// Errors: `.Empty_Source_Name` when `info.name` is empty.
custom_style_source_type_create :: proc(
	info: Source_Type_Info,
	parser_: Custom_Source_Parser,
	allocator := context.allocator,
) -> (
	source_type: ^Custom_Style_Source_Type,
	err: Custom_Source_Error,
) {
	if info.name == "" {
		support.arc_release(parser_)
		return {}, .Empty_Source_Name
	}
	info := info
	info.name = strings.clone(info.name, allocator)
	inner := support.arc_create(
		Custom_Style_Source_Type{info = info, parser = parser_},
		custom_style_source_type_destroy,
		allocator,
	)
	inner.erased_style_source_type = {
		owner  = &inner.arc,
		vtable = &custom_style_source_type_vtable,
	}
	return inner, .None
}

// Creates a `Source` of this type from pre-validated options JSON. Copies
// `id` and `options_json`. Returns memory from `allocator`; free it with
// `source_destroy`.
@(require_results)
custom_style_source_type_create_source :: proc(
	self: ^Custom_Style_Source_Type,
	id: string,
	options_json: string,
	allocator := context.allocator,
) -> Source {
	data := custom_source_data_make(support.arc_clone(self), options_json, allocator)
	return source_from_erased(id, custom_source_data_box(data, allocator), allocator)
}

// The style data of a runtime-defined custom source: its options JSON and
// parsed description.
//
// Held by value (`custom_source_data_make`, `custom_source_data_clone`) and,
// once a `Source` holds it, behind a refcount as the implementation of its
// `Erased_Source`, where `custom_source_data_recover` finds it. `arc` and
// `erased_source` are zero when it is held by value. Free one held by value
// with `custom_source_data_destroy`. Crosses threads.
Custom_Source_Data :: struct {
	using arc:     support.Arc,
	erased_source: Erased_Source,
	options_json:  ^support.Shared_String, // Strong.
	description:   Erased_Description, // Strong; nil for none.
	source_type:   ^Custom_Style_Source_Type, // Owned.
}

// A custom source's data of `source_type` with `options_json` and no
// description. Takes ownership of `source_type`; copies `options_json` into
// memory from `allocator`. Free the result with `custom_source_data_destroy`.
@(require_results)
custom_source_data_make :: proc(
	source_type: ^Custom_Style_Source_Type,
	options_json: string,
	allocator := context.allocator,
) -> Custom_Source_Data {
	return Custom_Source_Data {
		options_json = support.shared_string_create(options_json, allocator),
		source_type = source_type,
	}
}

// The copy shares the options JSON, the description and the source type.
@(require_results)
custom_source_data_clone :: proc(self: ^Custom_Source_Data) -> Custom_Source_Data {
	return Custom_Source_Data {
		options_json = support.arc_clone(self.options_json),
		description = support.arc_clone(self.description),
		source_type = support.arc_clone(self.source_type),
	}
}

// Releases the options JSON, the description and the source type. Leaves the
// zero value but for `arc` and `erased_source`, which the last release still
// reads.
custom_source_data_destroy :: proc(self: ^Custom_Source_Data) {
	support.arc_release(self.options_json)
	self.options_json = nil
	support.arc_release(self.description)
	self.description = nil
	support.arc_release(self.source_type)
	self.source_type = nil
}

// Recovers `source`'s data as a `Custom_Source_Data`, or nil for another
// source type. Borrowed: valid while `source` lives.
@(require_results)
custom_source_data_recover :: proc(source: ^Source) -> ^Custom_Source_Data {
	data := source.data
	if data.vtable != &custom_source_data_vtable {
		return nil
	}
	return container_of(data, Custom_Source_Data, "erased_source")
}

// Borrowed: valid while `self` lives.
@(require_results)
custom_source_data_options_json :: proc(self: ^Custom_Source_Data) -> string {
	return support.shared_string_text(self.options_json)
}

// A new block from `allocator` with one strong reference. Takes ownership of
// `data`.
@(private = "file", require_results)
custom_source_data_box :: proc(data: Custom_Source_Data, allocator: runtime.Allocator) -> ^Erased_Source {
	self := support.arc_create(data, custom_source_data_destroy, allocator)
	self.erased_source = {
		owner  = &self.arc,
		vtable = &custom_source_data_vtable,
	}
	return &self.erased_source
}

@(private = "file", rodata)
custom_source_data_vtable := Erased_Source_VTable {
	source_type      = custom_source_data_source_type,
	load             = custom_source_data_load,
	description      = custom_source_data_description,
	with_description = custom_source_data_with_description,
	serialize        = custom_source_data_serialize,
}

@(private = "file")
custom_source_data_source_type :: proc(self: ^Erased_Source) -> ^Erased_Style_Source_Type {
	data := container_of(self, Custom_Source_Data, "erased_source")
	return &data.source_type.erased_style_source_type
}

@(private = "file")
custom_source_data_load :: proc(self: ^Erased_Source) -> u64 {
	return 0
}

@(private = "file")
custom_source_data_description :: proc(self: ^Erased_Source) -> Erased_Description {
	return container_of(self, Custom_Source_Data, "erased_source").description
}

@(private = "file")
custom_source_data_with_description :: proc(
	self: ^Erased_Source,
	description: Erased_Description,
	allocator: runtime.Allocator,
) -> ^Erased_Source {
	data := container_of(self, Custom_Source_Data, "erased_source")
	return custom_source_data_box(
		Custom_Source_Data {
			options_json = support.arc_clone(data.options_json),
			description = description,
			source_type = support.arc_clone(data.source_type),
		},
		allocator,
	)
}

@(private = "file")
custom_source_data_serialize :: proc(self: ^Erased_Source, out: ^Json_Object) {
	data := container_of(self, Custom_Source_Data, "erased_source")
	if options, err := serde_json.from_str(custom_source_data_options_json(data), out.allocator); err == nil {
		if object, ok := &options.(serde_json.Object); ok {
			serde_json.object_extend(out, object)
		}
		serde_json.value_destroy(&options, out.allocator)
	}
	if !serde_json.object_contains_key(out^, "type") {
		info := &data.source_type.info
		json_object_put(out, "type", serde_json.value_from_str(info.name, out.allocator))
	}
}

@(private = "file", rodata)
custom_style_source_type_vtable := Erased_Style_Source_Type_VTable {
	info             = custom_style_source_type_erased_style_source_type_info,
	create_from_json = custom_style_source_type_create_from_json,
}

@(private = "file")
custom_style_source_type_erased_style_source_type_info :: proc(self: ^Erased_Style_Source_Type) -> Source_Type_Info {
	return container_of(self, Custom_Style_Source_Type, "erased_style_source_type").info
}

@(private = "file")
custom_style_source_type_create_from_json :: proc(
	self: ^Erased_Style_Source_Type,
	id: string,
	value: ^Convertible,
	functions: ^Functions,
	error: ^Convertible_Error,
	allocator: runtime.Allocator,
) -> (
	source: Source,
	ok: bool,
) {
	inner := container_of(self, Custom_Style_Source_Type, "erased_style_source_type")
	owned := convertible_clone_value(value, context.temp_allocator)
	json_ := serde_json.to_string(value_to_json(&owned, context.temp_allocator), context.temp_allocator)
	data := custom_source_data_make(support.arc_clone(inner), json_, allocator)
	if parser_ := inner.parser; parser_ != nil {
		description, err := parser_.closure.call(parser_.closure.env, id, custom_source_data_options_json(&data))
		if message, failed := err.?; failed {
			convertible_error_set(error, message)
			custom_source_data_destroy(&data)
			return {}, false
		}
		data.description = description
	}
	return source_from_erased(id, custom_source_data_box(data, allocator), allocator), true
}

// Which source a `Source` is, of all the sources made in the process: the
// versions of one source share it, and two sources that only share an id don't.
// Never 0.
Source_Instance :: distinct u64

// The next instance.
@(private = "file")
source_instance_next_value: u64 = 1 // atomic

@(private = "file")
source_instance_next :: proc() -> Source_Instance {
	value := sync.atomic_add_explicit(&source_instance_next_value, 1, .Relaxed)
	return Source_Instance(value if value != 0 else 1)
}

// A source of a style version: its id, which instance it is, the members
// every source has, and its type's data. A clone (`source_clone`) shares
// the data; two sources are the same when `source_ptr_eq` says so. Free one
// with `source_destroy`. Crosses threads.
Source :: struct {
	id:       ^support.Shared_String, // Strong.
	instance: Source_Instance,
	common:   Source_Common,
	data:     ^Erased_Source, // Strong.
}

// The copy shares the id and the data.
@(require_results)
source_clone :: proc(self: ^Source) -> Source {
	return Source {
		id = support.arc_clone(self.id),
		instance = self.instance,
		common = self.common,
		data = erased_source_retain(self.data),
	}
}

// Releases the id and the data.
source_destroy :: proc(self: ^Source) {
	support.arc_release(self.id)
	erased_source_release(self.data)
	self^ = {}
}

// A new source `id` of `data`, with the default common members. Copies
// `id`; takes ownership of `data`, which moves into a new block from
// `allocator`. Free the result with `source_destroy`.
@(require_results)
source_make :: proc(id: string, data: Source_Data($T), allocator := context.allocator) -> Source {
	return source_from_erased(id, source_data_box(data, allocator), allocator)
}

// A new source `id` of erased `data`, with the default common members.
// Copies `id` into memory from `allocator`; takes ownership of `data` (a
// strong reference). Free the result with `source_destroy`.
@(require_results)
source_from_erased :: proc(id: string, data: ^Erased_Source, allocator := context.allocator) -> Source {
	return Source{id = support.shared_string_create(id, allocator), instance = source_instance_next(), data = data}
}

// This source with `data` in place of its data. Takes ownership of `data`,
// which moves into a new block from `allocator`. Free the result with
// `source_destroy`.
@(require_results)
source_with_data :: proc(self: ^Source, data: Source_Data($T), allocator := context.allocator) -> Source {
	return source_with_erased_data(self, source_data_box(data, allocator))
}

// Takes ownership of `data` (a strong reference).
@(private = "file", require_results)
source_with_erased_data :: proc(self: ^Source, data: ^Erased_Source) -> Source {
	return Source{id = support.arc_clone(self.id), instance = self.instance, common = self.common, data = data}
}

// This source with `description` as its description. Takes ownership of
// `description` (a strong reference, or nil for none). The new data is a block
// from `allocator`; free the result with `source_destroy`.
@(require_results)
source_with_description :: proc(
	self: ^Source,
	description: Erased_Description,
	allocator := context.allocator,
) -> Source {
	return source_with_erased_data(self, erased_source_with_description(self.data, description, allocator))
}

// This source with `common` in place of its common members. Logs a warning
// when its overscale factor caps its prefetch delta. Free the result with
// `source_destroy`.
@(require_results)
source_with_common :: proc(self: ^Source, common: Source_Common) -> Source {
	warn_if_overscale_factor_caps_prefetch_delta(common.max_overscale_factor, common.prefetch_zoom_delta)
	return Source {
		id = support.arc_clone(self.id),
		instance = self.instance,
		common = common,
		data = erased_source_retain(self.data),
	}
}

// Borrowed: valid while `self` lives.
@(require_results)
source_id :: proc(self: ^Source) -> string {
	return support.shared_string_text(self.id)
}

// The info's name is borrowed: valid while `self` lives.
@(require_results)
source_info :: proc(self: ^Source) -> Source_Type_Info {
	return erased_style_source_type_info(erased_source_source_type(self.data))
}

// Borrowed: valid while `self` lives.
@(require_results)
source_source_type :: proc(self: ^Source) -> ^Erased_Style_Source_Type {
	return erased_source_source_type(self.data)
}

// The source as a
// [source](https://maplibre.org/maplibre-style-spec/sources/) object of
// style JSON. Adding it back gives a source of the same options, except
// for data that the source holds rather than loads from a URL, such as
// a GeoJSON source's GeoJSON or an image. Returns memory from `allocator`;
// free it with `serde_json.value_destroy`.
@(require_results)
source_serialize :: proc(self: ^Source, allocator := context.allocator) -> serde_json.Value {
	out := serde_json.object_make(allocator)
	erased_source_serialize(self.data, &out)
	// The source's own setting, which replaces any `volatile` its data
	// keeps from the JSON it was made from.
	if self.common.volatile {
		json_object_put(&out, "volatile", true)
	} else {
		removed, _ := serde_json.object_shift_remove(&out, "volatile")
		serde_json.value_destroy(&removed, allocator)
	}
	return out
}

// Whether `a` and `b` are the same source: the same id, instance and
// common members, and data that's the same allocation.
@(require_results)
source_ptr_eq :: proc(a, b: ^Source) -> bool {
	return(
		a.data == b.data &&
		source_common_equal(a.common, b.common) &&
		a.instance == b.instance &&
		source_id(a) == source_id(b) \
	)
}

// Writes `Source { id: "..", instance: SourceInstance(..), type: "..", common:
// SourceCommon { .. }, .. }`.
source_debug_format :: proc(b: ^strings.Builder, self: ^Source) {
	write_u8 :: proc(b: ^strings.Builder, v: u8) {
		strings.write_uint(b, uint(v))
	}
	strings.write_string(b, "Source { id: ")
	support.write_rust_debug_str(b, source_id(self))
	strings.write_string(b, ", instance: SourceInstance(")
	strings.write_u64(b, u64(self.instance))
	strings.write_string(b, "), type: ")
	info := source_info(self)
	support.write_rust_debug_str(b, info.name)
	strings.write_string(b, ", common: SourceCommon { prefetch_zoom_delta: ")
	support.write_rust_debug_maybe(b, self.common.prefetch_zoom_delta, write_u8)
	strings.write_string(b, ", max_overscale_factor: ")
	support.write_rust_debug_maybe(b, self.common.max_overscale_factor, write_u8)
	strings.write_string(b, ", minimum_tile_update_interval: ")
	support.write_rust_debug_duration(b, self.common.minimum_tile_update_interval)
	strings.write_string(b, ", volatile: ")
	strings.write_string(b, "true" if self.common.volatile else "false")
	strings.write_string(b, " }, .. }")
}

// A source type, whichever it is.
//
// Embedded in the block of a `Source_Type_Entry(T)` or a
// `Custom_Style_Source_Type`, and shared by refcount: retain with
// `erased_style_source_type_retain`, release with
// `erased_style_source_type_release`. `owner` is nil for a constant entry
// (`source_type_entry_instance`), which retain and release leave alone. Crosses
// threads.
Erased_Style_Source_Type :: struct {
	owner:  ^support.Arc, // the implementation's header; nil for a constant entry
	vtable: ^Erased_Style_Source_Type_VTable,
}

Erased_Style_Source_Type_VTable :: struct {
	info:             proc(self: ^Erased_Style_Source_Type) -> Source_Type_Info,
	create_from_json: proc(
		self: ^Erased_Style_Source_Type,
		id: string,
		value: ^Convertible,
		functions: ^Functions,
		error: ^Convertible_Error,
		allocator: runtime.Allocator,
	) -> (
		source: Source,
		ok: bool,
	),
}

// Adds a strong reference and returns `self`. Nil is allowed.
erased_style_source_type_retain :: proc(self: ^Erased_Style_Source_Type) -> ^Erased_Style_Source_Type {
	return support.arc_clone(self)
}

// Releases a strong reference. Nil is allowed.
erased_style_source_type_release :: proc(self: ^Erased_Style_Source_Type) {
	if self != nil {
		support.arc_release(self.owner)
	}
}

// The info's name is borrowed: valid while `self` lives.
@(require_results)
erased_style_source_type_info :: proc(self: ^Erased_Style_Source_Type) -> Source_Type_Info {
	return self.vtable.info(self)
}

// The source `id` of `style_source_type_from_json`'s data. On failure `ok`
// is false and `error`'s message, which `error` owns, says why. Returns memory
// from `allocator`; free it with `source_destroy`.
erased_style_source_type_create_from_json :: proc(
	self: ^Erased_Style_Source_Type,
	id: string,
	value: ^Convertible,
	functions: ^Functions,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	source: Source,
	ok: bool,
) {
	return self.vtable.create_from_json(self, id, value, functions, error, allocator)
}

// The `Erased_Style_Source_Type` of `T`, which `style_source_entry` returns.
// Lives behind a refcount (`style_source_entry`) or as `T`'s constant entry
// (`source_type_entry_instance`, no refcount). Crosses threads.
Source_Type_Entry :: struct($T: typeid) {
	using arc:                support.Arc,
	erased_style_source_type: Erased_Style_Source_Type,
}

// The one entry of the source type `T` that lives as long as the process. It
// has no refcount: its interface's `owner` is nil.
@(require_results)
source_type_entry_instance :: proc($T: typeid) -> ^Source_Type_Entry(T) {
	@(static) once: sync.Once
	@(static) entry: Source_Type_Entry(T)
	sync.once_do(&once, proc(data: rawptr) {
			(^Source_Type_Entry(T))(data).erased_style_source_type = {
				vtable = source_type_entry_vtable(T),
			}
		}, &entry)
	return &entry
}

// The `Erased_Style_Source_Type` vtable of `Source_Type_Entry(T)`, one per `T`.
@(private = "file")
source_type_entry_vtable :: proc($T: typeid) -> ^Erased_Style_Source_Type_VTable {
	@(static, rodata)
	vtable := Erased_Style_Source_Type_VTable {
		info = proc(s: ^Erased_Style_Source_Type) -> Source_Type_Info {
			return style_source_type_vtable(T).info
		},
		create_from_json = proc(
			s: ^Erased_Style_Source_Type,
			id: string,
			value: ^Convertible,
			functions: ^Functions,
			error: ^Convertible_Error,
			allocator: runtime.Allocator,
		) -> (
			source: Source,
			ok: bool,
		) {
			data := style_source_type_from_json(T, value, functions, error, allocator) or_return
			return source_make(id, data, allocator), true
		},
	}
	return &vtable
}

// The source type `T` as an `^Erased_Style_Source_Type`: a new strong
// reference from `allocator` (release it with
// `erased_style_source_type_release`).
@(require_results)
style_source_entry :: proc($T: typeid, allocator := context.allocator) -> ^Erased_Style_Source_Type {
	entry := support.arc_create(Source_Type_Entry(T){}, allocator)
	entry.erased_style_source_type = {
		owner  = &entry.arc,
		vtable = source_type_entry_vtable(T),
	}
	return &entry.erased_style_source_type
}
