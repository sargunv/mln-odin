package mln_builtins

// The events that a backend logs through `support.log_event`, for its tests of
// what it logs.

import "core:strings"
@(require) import "mln:support" // feature: gpu-conformance

// An event's message, and its other fields as ` name=value`.
//
// Outside the `when`, as `line_destroy` is: the GeoJSON tiler has a `Line` for
// the whole package, which a declaration in a `when` may not shadow
// (`-vet-when-shadowing`), though a file's own may.
@(private = "file")
Line :: struct {
	message: strings.Builder, // Owned.
	fields:  strings.Builder, // Owned.
}

@(private = "file")
line_destroy :: proc(self: ^Line) {
	strings.builder_destroy(&self.message)
	strings.builder_destroy(&self.fields)
}

when FEATURE_GPU_CONFORMANCE {
	// An event that a capture caught: its level, its target, and its message
	// followed by each other field as ` name=value`.
	Caught :: struct {
		level:   support.Level,
		target:  string, // Owned.
		message: string, // Owned.
	}

	// Catches the events of the package `krate`, such as `"mln_mtl"`, that are
	// logged under the logger of its subscriber:
	//
	//	capture: Capture
	//	capture_init(&capture, "mln_mtl")
	//	defer capture_destroy(&capture)
	//	context.logger = support.subscriber_logger(&capture.subscriber)
	//
	// Must not move while that logger is in use.
	Capture :: struct {
		krate:      string, // Borrowed: static.
		caught:     [dynamic]Caught, // Owned. Its allocator holds the events' strings.
		subscriber: support.Subscriber,
	}

	// The events are kept in memory from `allocator`; free it with
	// `capture_destroy`.
	capture_init :: proc(self: ^Capture, krate: string, allocator := context.allocator) {
		self^ = {
			krate = krate,
			caught = make([dynamic]Caught, allocator),
			subscriber = {event = capture_on_event, data = self, text_logger = context.logger},
		}
	}

	// Frees the caught events.
	capture_destroy :: proc(self: ^Capture) {
		for event in self.caught {
			delete(event.target, self.caught.allocator)
			delete(event.message, self.caught.allocator)
		}
		delete(self.caught)
		self^ = {}
	}

	// The `event` of the subscriber of a `Capture`, its `data`.
	@(private = "file")
	capture_on_event :: proc(data: rawptr, event: ^support.Event) {
		self := (^Capture)(data)
		if krate, _, _ := support.split_once(event.target, "::"); krate != self.krate {
			return
		}
		line: Line
		defer line_destroy(&line)
		// The message is a field like the others; an empty one is skipped.
		line_record(&line, "message", event.message)
		for field in event.fields {
			if field.value == nil {
				continue
			}
			// A string is written as it is, not quoted.
			value := field.value
			if str, ok := value.(support.Str); ok {
				value = string(str)
			}
			line_record(&line, field.name, value)
		}
		allocator := self.caught.allocator
		text := strings.concatenate({strings.to_string(line.message), strings.to_string(line.fields)}, allocator)
		append(&self.caught, Caught{event.level, strings.clone(event.target, allocator), text})
	}

	// Writes `value` in its debug text, a string as it is. The field `message`
	// replaces the message; any other goes after the fields before it.
	@(private = "file")
	line_record :: proc(self: ^Line, field: string, value: support.Field_Value) {
		b := &self.message
		if field == "message" {
			strings.builder_reset(b)
		} else {
			b = &self.fields
			strings.write_byte(b, ' ')
			strings.write_string(b, field)
			strings.write_byte(b, '=')
		}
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
}
