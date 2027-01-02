#+test
package mln_style

// Helpers for the package's tests: a log of this thread's records, features,
// layers and fixtures.
//
// The layer and style helpers (`new_layer`, `style_of`, `style_load_json`,
// `style_add_source_json`) are in `tests_util_2.odin`.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// A message the library logged. Its strings come from one allocator: free it
// with `log_message_destroy`.
@(private)
Log_Message :: struct {
	level:  support.Level,
	target: string, // Owned.
	// The message followed by each other field as ` name=value`.
	msg:    string, // Owned.
	// The `error` field, which carries the text a style's parser reports.
	error:  Maybe(string), // Owned.
}

// Returns memory from `allocator`; free it with `log_message_destroy`.
@(private)
@(require_results)
log_message_clone :: proc(m: ^Log_Message, allocator := context.allocator) -> Log_Message {
	error: Maybe(string)
	if e, ok := m.error.?; ok {
		error = strings.clone(e, allocator)
	}
	return {
		level = m.level,
		target = strings.clone(m.target, allocator),
		msg = strings.clone(m.msg, allocator),
		error = error,
	}
}

// Frees the strings, which came from `allocator`.
@(private)
log_message_destroy :: proc(m: ^Log_Message, allocator := context.allocator) {
	delete(m.target, allocator)
	delete(m.msg, allocator)
	if e, ok := m.error.?; ok {
		delete(e, allocator)
	}
	m^ = {}
}

@(private)
@(require_results)
log_message_equal :: proc(a, b: ^Log_Message) -> bool {
	return a.level == b.level && a.target == b.target && a.msg == b.msg && a.error == b.error
}

// The messages a capture recorded, shared by the capture and its subscriber.
// Make it with `support.arc_create(.., messages_destroy, allocator)`, release
// it with `support.arc_release`. Crosses threads.
@(private = "file")
Messages :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	entries:   [dynamic]Messages_Entry, // Owned. guarded by mutex
}

// A message, and whether a `log_capture_count` call matched it.
@(private = "file")
Messages_Entry :: struct {
	message: Log_Message, // Owned.
	matched: bool,
}

// Frees the entries, which are from the allocator of `arc`.
@(private = "file")
messages_destroy :: proc(messages: ^Messages) {
	for &entry in messages.entries {
		log_message_destroy(&entry.message, messages.allocator)
	}
	delete(messages.entries)
}

// An event's line: its message, then each other field as ` name=value`.
//
// Its strings come from one allocator: free it with `message_destroy`.
@(private = "file")
Message :: struct {
	message: string, // Owned.
	fields:  strings.Builder, // Owned.
	error:   Maybe(string), // Owned.
}

// Frees the strings, which came from `allocator`.
@(private = "file")
message_destroy :: proc(m: ^Message, allocator := context.allocator) {
	delete(m.message, allocator)
	strings.builder_destroy(&m.fields)
	if e, ok := m.error.?; ok {
		delete(e, allocator)
	}
	m^ = {}
}

// The message, then the other fields. Returns memory from `allocator`.
@(private = "file")
@(require_results)
message_line :: proc(m: ^Message, allocator := context.allocator) -> string {
	return strings.concatenate({m.message, strings.to_string(m.fields)}, allocator)
}

// Records the string `value` of the field named `field`. Copies `value` with
// `context.allocator`.
@(private = "file")
message_record_str :: proc(m: ^Message, field: string, value: string) {
	if field == "message" {
		delete(m.message)
		m.message = strings.clone(value)
	} else {
		strings.write_byte(&m.fields, ' ')
		strings.write_string(&m.fields, field)
		strings.write_byte(&m.fields, '=')
		strings.write_string(&m.fields, value)
		if field == "error" {
			if e, ok := m.error.?; ok {
				delete(e)
			}
			m.error = strings.clone(value)
		}
	}
}

// Records `value`, written as text (a `support.Str` in quotes), of the field
// named `field`. Allocates with `context.allocator`.
@(private = "file")
message_record_debug :: proc(m: ^Message, field: string, value: support.Field_Value) {
	write_debug :: proc(b: ^strings.Builder, value: support.Field_Value) {
		switch v in value {
		case i64:
			strings.write_i64(b, v)
		case u64:
			strings.write_u64(b, v)
		case f64:
			support.write_rust_debug_f64(b, v)
		case bool:
			strings.write_string(b, "true" if v else "false")
		case string:
			strings.write_string(b, v)
		case support.Str:
			support.write_rust_debug_str(b, string(v))
		}
	}
	if field == "message" {
		delete(m.message)
		text: strings.Builder
		write_debug(&text, value)
		m.message = strings.to_string(text)
	} else {
		strings.write_byte(&m.fields, ' ')
		strings.write_string(&m.fields, field)
		strings.write_byte(&m.fields, '=')
		write_debug(&m.fields, value)
		if field == "error" {
			if e, ok := m.error.?; ok {
				delete(e)
			}
			text: strings.Builder
			write_debug(&text, value)
			m.error = strings.to_string(text)
		}
	}
}

// Records an event of an `mln_` target at `Info` or above. The `event` of the
// `support.Subscriber` whose `data` is the `^Messages`.
@(private = "file")
messages_on_event :: proc(data: rawptr, event: ^support.Event) {
	messages := (^Messages)(data)
	if !strings.has_prefix(event.target, "mln_") || event.level < .Info {
		return
	}
	// The messages' memory comes from their own allocator, whichever one the
	// code that logs has set.
	context.allocator = messages.arc.allocator
	message: Message
	defer message_destroy(&message)
	message_record_debug(&message, "message", event.message)
	for field in event.fields {
		switch v in field.value {
		case support.Str:
			message_record_str(&message, field.name, string(v))
		case i64, u64, f64, bool, string:
			message_record_debug(&message, field.name, v)
		}
	}
	log_message := Log_Message {
		level  = event.level,
		target = strings.clone(event.target),
		msg    = message_line(&message),
		error  = message.error,
	}
	message.error = nil // moved into `log_message`
	sync.guard(&messages.mutex)
	append(&messages.entries, Messages_Entry{log_message, false})
}

// The subscriber behind a capture's logger, whose `data` is `messages`. Must not
// move while the logger is in use.
@(private = "file")
Dispatch :: struct {
	subscriber: support.Subscriber,
	messages:   ^Messages, // Strong.
}

// Records what is logged under `logger`, which a test makes its
// `context.logger`. Free it with `log_capture_destroy`.
@(private)
Log_Capture :: struct {
	logger:    runtime.Logger, // Borrowed: of `dispatch`.
	messages:  ^Messages, // Strong.
	dispatch:  ^Dispatch, // Owned.
	allocator: runtime.Allocator,
}

// Returns memory from `allocator`; free it with `log_capture_destroy`.
@(private)
@(require_results)
log_capture_make :: proc(allocator := context.allocator) -> Log_Capture {
	messages := support.arc_create(
		Messages{entries = make([dynamic]Messages_Entry, allocator)},
		messages_destroy,
		allocator,
	)
	dispatch := new(Dispatch, allocator)
	dispatch.messages = support.arc_clone(messages)
	dispatch.subscriber = {
		event       = messages_on_event,
		data        = dispatch.messages,
		text_logger = context.logger,
	}
	return {
		logger = support.subscriber_logger(&dispatch.subscriber),
		messages = messages,
		dispatch = dispatch,
		allocator = allocator,
	}
}

// Releases the messages and frees the subscriber, whose logger must not be in
// use any more.
@(private)
log_capture_destroy :: proc(c_: ^Log_Capture) {
	if c_.messages == nil {
		return
	}
	support.arc_release(c_.messages)
	support.arc_release(c_.dispatch.messages)
	free(c_.dispatch, c_.allocator)
	c_^ = {}
}

// The number of messages at `level` to `target` that read `msg`, which
// are then checked.
@(private)
log_capture_count :: proc(c_: ^Log_Capture, level: support.Level, target: string, msg: string) -> int {
	messages := c_.messages
	sync.guard(&messages.mutex)
	count := 0
	for &entry in messages.entries {
		m := &entry.message
		if m.level == level && m.target == target && m.msg == msg {
			entry.matched = true
			count += 1
		}
	}
	return count
}

// `count`, for a message whose `error` field is `error`.
@(private)
log_capture_count_error :: proc(c_: ^Log_Capture, level: support.Level, target: string, error: string) -> int {
	messages := c_.messages
	sync.guard(&messages.mutex)
	count := 0
	for &entry in messages.entries {
		m := &entry.message
		if m.level == level && m.target == target && m.error == error {
			entry.matched = true
			count += 1
		}
	}
	return count
}

// The messages no `count` call has matched. Returns memory from `allocator`:
// free each message with `log_message_destroy`, then the array.
@(private)
@(require_results)
log_capture_unchecked :: proc(c_: ^Log_Capture, allocator := context.allocator) -> []Log_Message {
	messages := c_.messages
	sync.guard(&messages.mutex)
	unchecked := make([dynamic]Log_Message, allocator)
	for &entry in messages.entries {
		if !entry.matched {
			append(&unchecked, log_message_clone(&entry.message, allocator))
		}
	}
	return unchecked[:]
}

@(private)
@(require_results)
log_capture_is_empty :: proc(c_: ^Log_Capture) -> bool {
	sync.guard(&c_.messages.mutex)
	return len(c_.messages.entries) == 0
}

// Every message recorded. Returns memory from `allocator`: free each message
// with `log_message_destroy`, then the array.
@(private)
@(require_results)
log_capture_messages :: proc(c_: ^Log_Capture, allocator := context.allocator) -> []Log_Message {
	messages := c_.messages
	sync.guard(&messages.mutex)
	all := make([dynamic]Log_Message, 0, len(messages.entries), allocator)
	for &entry in messages.entries {
		append(&all, log_message_clone(&entry.message, allocator))
	}
	return all[:]
}

// The time the tests' transitions start at: a fixed instant, which each
// test moves on from by hand.
//
// It is the system clock's reading on the first call.
@(private)
@(require_results)
start :: proc() -> time.Tick {
	@(static) start_once: sync.Once
	@(static) start_static: time.Tick // set once, under `start_once`
	sync.once_do(&start_once, proc() {start_static = clock_now(nil)})
	return start_static
}

// Reads the file at `relative` in the testdata/ of crates/core/style. Ends the
// test with the path and the error when the file can't be read. Returns memory
// from `allocator`.
@(private)
@(require_results)
read_file :: proc(relative: string, allocator := context.allocator) -> string {
	path := testkit.crate_file(
		"crates/core/style",
		strings.concatenate({"testdata/", relative}, context.temp_allocator),
		context.temp_allocator,
	)
	data, err := os.read_entire_file(path, allocator)
	if err != nil {
		b := strings.builder_make(context.temp_allocator)
		support.write_rust_io_error(&b, err)
		fmt.panicf("%s: %s", path, strings.to_string(b))
	}
	if _, ok := support.utf8_validate(data); !ok {
		fmt.panicf("%s: stream did not contain valid UTF-8", path)
	}
	return string(data)
}

// Parses `json`; text that isn't JSON ends the test. Returns memory from
// `allocator`; free it with `serde_json.value_destroy`.
@(private)
@(require_results)
parse_json :: proc(json_: string, allocator := context.allocator) -> serde_json.Value {
	value, err := serde_json.from_str(json_, allocator)
	if err != nil {
		b := strings.builder_make(context.temp_allocator)
		serde_json.error_format(&b, err)
		fmt.panicf("test JSON must parse: %s", strings.to_string(b))
	}
	return value
}

// A feature with the properties, id, type and geometry it is given.
//
// Pass `&f.geometry_tile_feature` where a `^Geometry_Tile_Feature` is expected.
// Owns its properties, id and geometry: free it with
// `stub_geometry_tile_feature_destroy`. Must not move while a
// `^Geometry_Tile_Feature` to it is in use.
@(private)
Stub_Geometry_Tile_Feature :: struct {
	geometry_tile_feature: Geometry_Tile_Feature,
	properties:            Property_Map, // Owned.
	id:                    Identifier, // Owned.
	kind:                  Feature_Type,
	geometry:              Tile_Feature_Geometry_Collection, // Owned.
}

// A null-id point feature with `properties` and no geometry. Takes ownership
// of `properties`.
@(private)
@(require_results)
stub_geometry_tile_feature_make :: proc(properties: Property_Map) -> Stub_Geometry_Tile_Feature {
	return {
		geometry_tile_feature = {vtable = &stub_geometry_tile_feature_vtable},
		properties = properties,
		id = Identifier_Null{},
		kind = .Point,
		geometry = {},
	}
}

// A feature with an id, a type and properties, and no geometry. Takes
// ownership of `id` and `properties`.
@(private)
@(require_results)
stub_geometry_tile_feature_with_id_type :: proc(
	id: Identifier,
	kind: Feature_Type,
	properties: Property_Map,
) -> Stub_Geometry_Tile_Feature {
	return {
		geometry_tile_feature = {vtable = &stub_geometry_tile_feature_vtable},
		properties = properties,
		id = id,
		kind = kind,
		geometry = {},
	}
}

// The id is from `allocator`.
@(private)
stub_geometry_tile_feature_destroy :: proc(f: ^Stub_Geometry_Tile_Feature, allocator := context.allocator) {
	sorted_map_destroy(&f.properties)
	identifier_destroy(&f.id, allocator)
	tile_feature_geometry_collection_destroy(&f.geometry)
	f^ = {}
}

@(private = "file", rodata)
stub_geometry_tile_feature_vtable := Geometry_Tile_Feature_VTable {
	feature_type = stub_geometry_tile_feature_feature_type,
	value_ref    = stub_geometry_tile_feature_value_ref,
	properties   = stub_geometry_tile_feature_properties,
	id           = stub_geometry_tile_feature_id,
	geometries   = stub_geometry_tile_feature_geometries,
}

@(private = "file")
stub_geometry_tile_feature_feature_type :: proc(f: ^Geometry_Tile_Feature) -> Feature_Type {
	self := container_of(f, Stub_Geometry_Tile_Feature, "geometry_tile_feature")
	return self.kind
}

// The property `key`, borrowed from the feature.
@(private = "file")
stub_geometry_tile_feature_value_ref :: proc(f: ^Geometry_Tile_Feature, key: string) -> (value: Value_Ref, ok: bool) {
	self := container_of(f, Stub_Geometry_Tile_Feature, "geometry_tile_feature")
	property := sorted_map_get(&self.properties, key) or_return
	return value_ref_from_value(property), true
}

// The properties, borrowed from the feature.
@(private = "file")
stub_geometry_tile_feature_properties :: proc(f: ^Geometry_Tile_Feature) -> ^Property_Map {
	self := container_of(f, Stub_Geometry_Tile_Feature, "geometry_tile_feature")
	return &self.properties
}

// A copy of the feature's id. Returns memory from `allocator`; free it with
// `identifier_destroy`.
@(private = "file")
stub_geometry_tile_feature_id :: proc(f: ^Geometry_Tile_Feature, allocator: runtime.Allocator) -> Identifier {
	self := container_of(f, Stub_Geometry_Tile_Feature, "geometry_tile_feature")
	return identifier_clone(&self.id, allocator)
}

// The geometry, borrowed from the feature.
@(private = "file")
stub_geometry_tile_feature_geometries :: proc(
	f: ^Geometry_Tile_Feature,
) -> (
	geometries: ^Tile_Feature_Geometry_Collection,
	err: Error,
) {
	self := container_of(f, Stub_Geometry_Tile_Feature, "geometry_tile_feature")
	return &self.geometry, nil
}

// A key of a `property_map` and its value.
@(private)
Property_Map_Entry :: struct {
	key:   string,
	value: Feature_Value,
}

// A property map of copies of `entries`' keys and values. Returns memory from
// `allocator`; free it with `sorted_map_destroy`.
@(private)
@(require_results)
property_map :: proc(entries: []Property_Map_Entry, allocator := context.allocator) -> Property_Map {
	keys := make([]string, len(entries), context.temp_allocator)
	values := make([]Feature_Value, len(entries), context.temp_allocator)
	for &entry, i in entries {
		keys[i] = strings.clone(entry.key, allocator)
		values[i] = feature_value_clone(&entry.value, allocator)
	}
	return sorted_map_from_slices(
		keys,
		values,
		value_object_destroy_key,
		value_object_destroy_value,
		allocator = allocator,
	)
}

// Whether an expression's JSON, or an operator's name, has an operator that this
// build leaves out by a feature, and so is a parse error.
@(private)
has_left_out_operator :: proc(json_: string) -> bool {
	has :: proc(json_, operator: string) -> bool {
		return(
			json_ == operator ||
			strings.contains(json_, strings.concatenate({"\"", operator, "\""}, context.temp_allocator)) \
		)
	}
	return(
		!FEATURE_SPATIAL_EXPRESSIONS && (has(json_, "within") || has(json_, "distance")) ||
		!FEATURE_LOCALE && (has(json_, "collator") || has(json_, "number-format")) \
	)
}
