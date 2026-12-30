#+test
#+private file
package mln_style

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// Where the expression fails, as `number` does on a string, the property
// takes the default it's evaluated with.
@(test)
property__expression__tests__falls_back_to_the_given_default_where_evaluation_fails :: proc(t: ^testing.T) {
	testkit.begin(t)
	no_default := property_expression_from_expr(f32, dsl_number(get_str("property"), nil))
	defer property_expression_destroy(&no_default)
	with_default := property_expression_from_expr(
		f32,
		dsl_number(get_str("property"), dsl_literal(Expression_Value(f64(0.0)))),
	)
	defer property_expression_destroy(&with_default)
	Case :: struct {
		value:      Feature_Value,
		expression: ^Property_Expression(f32),
		evaluated:  f32,
	}
	cases := []Case {
		{Feature_Value(u64(1)), &with_default, 1.0},
		{Feature_Value(f64(1.0)), &with_default, 1.0},
		{Feature_Value("1"), &with_default, 0.0},
		{Feature_Value("1"), &no_default, 2.0},
	}
	for &c in cases {
		feature := stub_geometry_tile_feature_make(property_map({{"property", c.value}}))
		defer stub_geometry_tile_feature_destroy(&feature)
		cx := Evaluation_Context {
			feature = &feature.geometry_tile_feature,
		}
		evaluated := property_expression_evaluate(c.expression, &cx, 2.0)
		testing.expectf(t, evaluated == c.evaluated, "%v: %v, expected %v", c.value, evaluated, c.evaluated)
	}
}

// The global state an evaluation carries wins; the captured one serves an
// evaluation that carries none.
@(test)
property__expression__tests__captured_global_state_serves_where_the_evaluation_carries_none :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	json, json_err := serde_json.from_str(`["to-number", ["global-state", "width"]]`)
	defer serde_json.value_destroy(&json)
	if !testing.expect_value(t, json_err, nil) {
		return
	}
	ctx := parsing_context_with_expected(functions, Type_Number{})
	defer parsing_context_destroy(&ctx)
	convertible := convertible_from_t(&json)
	parsed, parsed_ok := parsing_context_parse_expression(&ctx, &convertible, nil)
	if !testing.expect(t, parsed_ok) {
		return
	}
	expression := property_expression_make(f32, parsed)
	defer property_expression_destroy(&expression)
	expected_refs := sorted_set_from_slice([]string{"width"}, nil)
	defer sorted_set_destroy(&expected_refs)
	refs := property_expression_base_global_state_refs(&expression.base)
	testing.expect(t, refs != nil && sorted_set_equal(refs, &expected_refs))
	width :: proc(width: f64) -> Global_State_Map {
		return sorted_map_from_slices(
			[]string{strings.clone("width")},
			[]Feature_Value{width},
			value_object_destroy_key,
			value_object_destroy_value,
		)
	}

	cx := Evaluation_Context {
		zoom = 0.0,
	}
	testing.expect_value(t, property_expression_evaluate(&expression, &cx, 0.0), 0.0)
	state := width(3.0)
	defer sorted_map_destroy(&state)
	cx = {
		zoom         = 0.0,
		global_state = &state,
	}
	testing.expect_value(t, property_expression_evaluate(&expression, &cx, 0.0), 3.0)
	captured := support.arc_create(
		Shared_Global_State_Map{global_state_map = width(3.0)},
		shared_global_state_map_destroy,
	)
	property_expression_base_capture_global_state(&expression.base, captured)
	cx = {
		zoom = 0.0,
	}
	testing.expect_value(t, property_expression_evaluate(&expression, &cx, 0.0), 3.0)
	other_state := width(7.0)
	defer sorted_map_destroy(&other_state)
	cx = {
		zoom         = 0.0,
		global_state = &other_state,
	}
	testing.expect_value(t, property_expression_evaluate(&expression, &cx, 0.0), 7.0)

	plain := property_expression_from_expr(f32, dsl_number(get_str("width"), nil))
	defer property_expression_destroy(&plain)
	testing.expect(t, property_expression_base_global_state_refs(&plain.base) == nil)
}

// The zoom curve gives the same interpolation factors before and after a
// round trip through the wire: linear, exponential, cubic Bézier, inside a
// `let`, and of a `step`.
@(test)
property__expression__tests__zoom_interpolation_factor_survives_wire_round_trip :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	registry := style_registry_with_builtins()
	defer support.arc_release(&registry.arc)
	parts := style_registry_parts(registry)
	levels := Range(f64){0.0, 2.0}
	bezier := cubic_bezier_interpolator_make(0.25, 0.1, 0.25, 1.0)
	Case :: struct {
		json:     string,
		expected: f32,
	}
	cases := []Case {
		{`["interpolate", ["linear"], ["zoom"], 0, 0, 2, 10]`, 0.5},
		{`["interpolate", ["exponential", 2], ["zoom"], 0, 0, 2, 10]`, f32(f64(1.0) / 3.0)},
		{
			`["interpolate", ["cubic-bezier", 0.25, 0.1, 0.25, 1.0], ["zoom"], 0, 0, 2, 10]`,
			f32(cubic_bezier_interpolator_solve(&bezier, 0.5)),
		},
		{`["let", "s", 2, ["interpolate", ["exponential", 2], ["zoom"], 0, 0, 2, ["var", "s"]]]`, f32(f64(1.0) / 3.0)},
		{`["step", ["zoom"], 0, 1, 10]`, 0.0},
	}
	for c in cases {
		json, json_err := serde_json.from_str(c.json)
		defer serde_json.value_destroy(&json)
		testing.expect_value(t, json_err, nil)
		ctx := parsing_context_with_expected(functions, Type_Number{})
		defer parsing_context_destroy(&ctx)
		convertible := convertible_from_t(&json)
		parsed, parsed_ok := parsing_context_parse_layer_property_expression(&ctx, &convertible)
		if !testing.expect(t, parsed_ok, c.json) {
			continue
		}
		expression := property_expression_make(f32, parsed)
		defer property_expression_destroy(&expression)
		factor := property_expression_base_interpolation_factor(&expression.base, levels, 1.0)
		testing.expectf(t, factor == c.expected, "%s: %v, want %v", c.json, factor, c.expected)

		w := mln_wire.writer_make(context.temp_allocator)
		property_expression_write(&expression, &w)
		encoded, write_err := mln_wire.writer_finish(w)
		testing.expect_value(t, write_err, nil)
		r := mln_wire.Reader {
			bytes    = encoded[:],
			context_ = parts[:],
		}
		decoded, read_ok := property_expression_read(Property_Expression(f32), &r)
		if !testing.expect(t, read_ok, c.json) {
			continue
		}
		defer property_expression_destroy(&decoded)
		factor = property_expression_base_interpolation_factor(&decoded.base, levels, 1.0)
		testing.expectf(t, factor == c.expected, "%s after the wire: %v, want %v", c.json, factor, c.expected)
	}
}

// The rows of `kind` in the golden of testdata/style-property-01 (see its
// README), each given to `check` with temp memory of its own.
golden_rows :: proc {
	golden_rows_plain,
	golden_rows_data,
}

golden_rows_plain :: proc(
	t: ^testing.T,
	kind: string,
	count: int,
	check: proc(t: ^testing.T, functions: ^Functions, row: serde_json.Value),
) {
	Check :: proc(t: ^testing.T, functions: ^Functions, row: serde_json.Value)
	golden_rows_data(t, kind, count, proc(t: ^testing.T, functions: ^Functions, row: serde_json.Value, check: Check) {
			check(t, functions, row)
		}, check)
}

golden_rows_data :: proc(
	t: ^testing.T,
	kind: string,
	count: int,
	check: proc(t: ^testing.T, functions: ^Functions, row: serde_json.Value, data: $D),
	data: D,
) {
	path := testkit.package_file("testdata/style-property-01/properties.jsonl")
	text, read_err := os.read_entire_file_from_path(path, context.allocator)
	defer delete(text)
	if !testing.expectf(t, read_err == nil, "%s: %v", path, read_err) {
		return
	}
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	rows := 0
	rest := string(text)
	for line in strings.split_lines_iterator(&rest) {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		row, json_err := serde_json.from_str(line, context.temp_allocator)
		if !testing.expect(t, json_err == nil, line) {
			return
		}
		if golden_text(row, "kind") == kind {
			rows += 1
			check(t, functions, row, data)
		}
	}
	testing.expect_value(t, rows, count)
}

// The string member `name` of a row; "" when it has none.
golden_text :: proc(row: serde_json.Value, name: string) -> string {
	return serde_json.value_index(row, name).(string) or_else ""
}

// What `w` holds, in hexadecimal; all in temp memory.
written_hex :: proc(w: mln_wire.Writer) -> string {
	bytes, err := mln_wire.writer_finish(w)
	if message, failed := err.?; failed {
		return message
	}
	b := strings.builder_make(context.temp_allocator)
	for byte_ in bytes {
		fmt.sbprintf(&b, "%02x", byte_)
	}
	return strings.to_string(b)
}

property_value_hex :: proc(value: ^Property_Value($T)) -> string {
	w := mln_wire.writer_make(context.temp_allocator)
	property_value_write(value, &w)
	return written_hex(w)
}

evaluated_hex :: proc(value: ^Evaluated($T)) -> string {
	w := mln_wire.writer_make(context.temp_allocator)
	evaluated_write(value, &w)
	return written_hex(w)
}

converted_value_hex :: proc(value: ^$T) -> string {
	w := mln_wire.writer_make(context.temp_allocator)
	converted_value_write(value, &w)
	return written_hex(w)
}

faded_hex :: proc(value: ^Faded($T)) -> string {
	w := mln_wire.writer_make(context.temp_allocator)
	converted_value_write(&value.from, &w)
	converted_value_write(&value.to, &w)
	return written_hex(w)
}

// What `property_expression_debug_format` writes, in temp memory.
property_expression_debug :: proc(expression: ^Property_Expression($T)) -> string {
	b := strings.builder_make(context.temp_allocator)
	property_expression_debug_format(&b, expression)
	return strings.to_string(b)
}

shared_golden_state :: proc(width: f64) -> ^Shared_Global_State_Map {
	state := value_object_make()
	name := strings.builder_make()
	strings.write_byte(&name, 'n')
	support.write_rust_display_f64(&name, width)
	sorted_map_insert(&state, strings.clone("name"), Feature_Value(strings.to_string(name)))
	sorted_map_insert(&state, strings.clone("width"), Feature_Value(width))
	return support.arc_create(Shared_Global_State_Map{global_state_map = state}, shared_global_state_map_destroy)
}

// The frames a value is evaluated for.
golden_frames :: proc() -> [3]Property_Evaluation_Parameters {
	at :: proc(zooms: []f64) -> Property_Evaluation_Parameters {
		history := ZOOM_HISTORY_DEFAULT
		for zoom in zooms {
			zoom_history_update(&history, zoom, nil)
		}
		return property_evaluation_parameters_with_zoom_history(history, nil, 0)
	}
	frames := [3]Property_Evaluation_Parameters{at({2.5, 3.25}), at({4.5, 3.25}), at({5.0})}
	frames[1].global_state = shared_golden_state(7.0)
	frames[2].global_state = shared_golden_state(9.5)
	frames[2].canonical = canonical_tile_id_make(2, 1, 3)
	return frames
}

golden_change :: proc(key: string) -> Global_State_Change {
	keys := sorted_set_make(string, proc(key: ^string) {delete(key^)})
	sorted_set_insert(&keys, strings.clone(key))
	return Global_State_Change {
		prior_state = shared_golden_state(1.0),
		changed_keys = support.arc_create(Shared_Sorted_Set(string){sorted_set = keys}, shared_sorted_set_destroy),
	}
}

// A row's value converted as a property of `T`, against the golden.
expect_golden_value :: proc($T: typeid, t: ^testing.T, functions: ^Functions, row: serde_json.Value) {
	flags := golden_text(row, "flags")
	document := serde_json.value_index(row, "document")
	name := fmt.tprintf(
		"%s %s %q",
		serde_json.to_string(document, context.temp_allocator),
		golden_text(row, "type"),
		flags,
	)
	info := Property_Info {
		name  = "p",
		scope = .Paint,
	}
	for flag in flags {
		switch flag {
		case 'd':
			info = property_info_data_driven(info)
		case 't':
			info = property_info_tokens(info)
		case 'e':
			info = property_info_elevation(info)
		case 'i':
			info = property_info_interpolated(info)
		case 'l':
			info.scope = .Layout
		}
	}
	convertible := convertible_from_t(&document)
	value, err := property_value_convert(Property_Value(T), &convertible, &info, functions)
	defer property_value_destroy(&value)
	if message, failed := serde_json.value_index(row, "error").(string); failed {
		e, has_error := err.?
		testing.expectf(t, has_error && e.message == message, "%s: %q, want %q", name, e.message, message)
		return
	}
	if e, failed := err.?; failed {
		testing.expectf(t, false, "%s: %s", name, e.message)
		return
	}

	wire := property_value_hex(&value)
	testing.expectf(t, wire == golden_text(row, "wire"), "%s: %s", name, wire)
	{
		w := mln_wire.writer_make(context.temp_allocator)
		property_value_write(&value, &w)
		parts := [?]any{functions^}
		r := mln_wire.Reader {
			bytes    = w.bytes[:],
			context_ = parts[:],
		}
		read, read_ok := property_value_read(Property_Value(T), &r)
		defer property_value_destroy(&read)
		testing.expectf(t, read_ok && property_value_equal(&read, &value), "%s: read back", name)
		testing.expectf(t, property_value_hex(&read) == wire, "%s: written again", name)
		// A message cut short is refused, and frees what it had read.
		for n in 0 ..< len(w.bytes) {
			short := mln_wire.Reader {
				bytes    = w.bytes[:n],
				context_ = parts[:],
			}
			_, short_ok := property_value_read(Property_Value(T), &short)
			testing.expectf(t, !short_ok, "%s: read back from %d bytes", name, n)
		}
	}
	{
		clone := property_value_clone(&value)
		defer property_value_destroy(&clone)
		testing.expectf(t, property_value_equal(&clone, &value), "%s: clone", name)
	}
	dependencies := strings.builder_make(context.temp_allocator)
	dependencies_format(&dependencies, property_value_dependencies(&value))
	testing.expectf(t, strings.to_string(dependencies) == golden_text(row, "dependencies"), "%s: dependencies", name)
	testing.expectf(
		t,
		property_value_is_data_driven(&value) == (serde_json.value_index(row, "data_driven").(bool) or_else false),
		"%s: data-driven",
		name,
	)
	{
		property := property_value_style_property(&value)
		defer style_property_destroy(&property)
		want := serde_json.value_index(row, "property").(serde_json.Array)
		kinds := [Kind]string {
			.Undefined  = "Undefined",
			.Constant   = "Constant",
			.Expression = "Expression",
			.Transition = "Transition",
		}
		testing.expectf(t, kinds[property.kind] == want[0].(string), "%s: kind", name)
		json := value_to_json(&property.value, context.temp_allocator)
		got, wanted :=
			serde_json.to_string(json, context.temp_allocator), serde_json.to_string(want[1], context.temp_allocator)
		testing.expectf(t, got == wanted, "%s: %s, want %s", name, got, wanted)
	}
	width_change, other_change := golden_change("width"), golden_change("other")
	defer global_state_change_destroy(&width_change)
	defer global_state_change_destroy(&other_change)
	transitions := serde_json.value_index(row, "transitions").(serde_json.Array)
	for changed, i in ([]^Sorted_Set(string){nil, &width_change.changed_keys.sorted_set, &other_change.changed_keys.sorted_set}) {
		testing.expectf(
			t,
			property_value_transitions_on_global_state_change(&value, changed) == transitions[i].(bool),
			"%s: transition %d",
			name,
			i,
		)
	}
	expression := property_value_as_expression(&value)
	debug := golden_text(row, "debug")
	testing.expectf(t, (expression != nil) == (debug != ""), "%s: an expression", name)
	if expression != nil {
		text := property_expression_debug(expression)
		testing.expectf(t, text == debug, "%s: %s, want %s", name, text, debug)
		stops := property_expression_base_zoom_stops(&expression.base)
		defer delete(stops, context.allocator)
		want := serde_json.value_index(row, "stops").(serde_json.Array)
		testing.expectf(t, len(stops) == len(want), "%s: stops", name)
		for stop, i in stops {
			// JSON has no infinity: a step's first stop is null.
			wanted := want[i].(f64) or_else math.inf_f64(-1)
			testing.expectf(t, stop == wanted, "%s: stop %d", name, i)
		}
		retained := property_value_clone(&value)
		defer property_value_destroy(&retained)
		property_value_retain_prior_global_state(&retained, &width_change)
		testing.expectf(t, property_value_hex(&retained) == golden_text(row, "retained"), "%s: retained", name)
	}
	if flags != "dtei" {
		return
	}

	cx := Evaluation_Context {
		zoom = 4.5,
	}
	frames := golden_frames()
	defer for &frame in frames {
		property_evaluation_parameters_destroy(&frame)
	}
	rows := serde_json.value_index(row, "evaluated").(serde_json.Array)
	testing.expectf(t, len(rows) == len(frames) * len(Evaluation), "%s: evaluations", name)
	for &frame, i in frames {
		for strategy in Evaluation {
			want := rows[i * len(Evaluation) + int(strategy)].(serde_json.Array)
			case_ := fmt.tprintf("%s: %v in frame %d", name, strategy, i)
			result := property_value_evaluate(&value, strategy, &frame, converted_value_default(T))
			defer evaluated_destroy(&result)
			testing.expectf(
				t,
				evaluated_hex(&result) == want[0].(string),
				"%s: %s, want %v",
				case_,
				evaluated_hex(&result),
				want[0],
			)
			evaluated := evaluated_evaluate(&result, &cx)
			defer converted_value_destroy(&evaluated)
			testing.expectf(t, converted_value_hex(&evaluated) == want[1].(string), "%s: evaluated", case_)
			faded := evaluated_evaluate_faded(&result, &cx)
			defer faded_destroy(&faded)
			testing.expectf(t, faded_hex(&faded) == want[2].(string), "%s: faded", case_)
			uniform := evaluated_uniform(&result)
			testing.expectf(t, converted_value_hex(&uniform) == want[3].(string), "%s: uniform", case_)
			per_feature := evaluated_expression(&result)
			text := property_expression_debug(per_feature) if per_feature != nil else ""
			testing.expectf(t, text == (want[4].(string) or_else ""), "%s: %s, want %v", case_, text, want[4])

			w := mln_wire.writer_make(context.temp_allocator)
			evaluated_write(&result, &w)
			parts := [?]any{functions^}
			r := mln_wire.Reader {
				bytes    = w.bytes[:],
				context_ = parts[:],
			}
			read, read_ok := evaluated_read(Evaluated(T), &r)
			defer evaluated_destroy(&read)
			testing.expectf(t, read_ok && evaluated_equal(&read, &result), "%s: read back", case_)
			short := mln_wire.Reader {
				bytes    = w.bytes[:len(w.bytes) - 1],
				context_ = parts[:],
			}
			_, short_ok := evaluated_read(Evaluated(T), &short)
			testing.expectf(t, !short_ok, "%s: read back cut short", case_)
			clone := evaluated_clone(&result)
			defer evaluated_destroy(&clone)
			testing.expectf(t, evaluated_equal(&clone, &result), "%s: clone", case_)
		}
	}
}

// The conversion of property values, their wire bytes, and their evaluation
// with each strategy, against the golden (see its README).
@(test)
port__property__value__converts_and_evaluates_as_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_rows(t, "value", 280, proc(t: ^testing.T, functions: ^Functions, row: serde_json.Value) {
		switch type := golden_text(row, "type"); type {
		case "f32":
			expect_golden_value(f32, t, functions, row)
		case "color":
			expect_golden_value(Color, t, functions, row)
		case "offset":
			expect_golden_value([2]f32, t, functions, row)
		case "dashes":
			expect_golden_value([dynamic]f32, t, functions, row)
		case "image":
			expect_golden_value(Expression_Image, t, functions, row)
		case "formatted":
			expect_golden_value(Formatted, t, functions, row)
		case "fonts":
			expect_golden_value([dynamic]string, t, functions, row)
		case "anchors":
			expect_golden_value([dynamic]Text_Variable_Anchor_Type, t, functions, row)
		case "numberArray":
			expect_golden_value(Number_Array, t, functions, row)
		case "colorArray":
			expect_golden_value(Color_Array, t, functions, row)
		case "offsets":
			expect_golden_value(Variable_Anchor_Offset_Collection, t, functions, row)
		case "projection":
			expect_golden_value(Projection_Definition, t, functions, row)
		case "placement":
			expect_golden_value(Symbol_Placement_Type, t, functions, row)
		case "bool":
			expect_golden_value(bool, t, functions, row)
		case "string":
			expect_golden_value(string, t, functions, row)
		case:
			testing.expectf(t, false, "a value of the type %s", type)
		}
	})
}

// The cross-fades along a walk through zooms, against the golden (see its
// README).
@(test)
port__property__evaluation__cross_fades_as_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The walk's rows follow each other, one walk for each fade duration.
	Walk :: struct {
		history: Zoom_History,
		fade:    u64,
		zoom:    f64,
		at:      Maybe(u64),
	}
	walk := Walk {
		fade = max(u64),
	}
	golden_rows(t, "zoom", 300, proc(t: ^testing.T, _: ^Functions, row: serde_json.Value, walk: ^Walk) {
			time_of :: proc(value: serde_json.Value) -> (ms: Maybe(u64), at: Maybe(time.Tick)) {
				n, ok := value.(u64)
				if !ok {
					return nil, nil
				}
				return n, time.Tick{_nsec = 1_000_000_000_000 + i64(n * 1000 + n % 7) * 1000}
			}
			line := serde_json.to_string(row, context.temp_allocator)
			fade := serde_json.value_index(row, "fade").(u64)
			zoom := serde_json.value_index(row, "zoom").(f64)
			at_ms, at := time_of(serde_json.value_index(row, "at"))
			_, now := time_of(serde_json.value_index(row, "later"))
			if fade != walk.fade {
				walk.history = ZOOM_HISTORY_DEFAULT
			}
			if fade != walk.fade || zoom != walk.zoom || at_ms != walk.at {
				walk.fade, walk.zoom, walk.at = fade, zoom, at_ms
				changed := zoom_history_update(&walk.history, zoom, at)
				testing.expectf(t, changed == serde_json.value_index(row, "changed").(bool), "%s: changed", line)
			}
			duration := time.Duration(fade) * time.Millisecond + time.Duration(fade * 37)
			parameters := property_evaluation_parameters_with_zoom_history(walk.history, now, duration)
			crossfade := property_evaluation_parameters_crossfade_parameters(&parameters)
			want := serde_json.value_index(row, "crossfade").(serde_json.Array)
			for value, i in ([3]f32{crossfade.from_scale, crossfade.to_scale, crossfade.t}) {
				testing.expectf(t, u64(transmute(u32)value) == want[i].(u64), "%s: %d is %v", line, i, value)
			}
			testing.expectf(
				t,
				zoom_history_cross_fading(&walk.history, now, duration) ==
				serde_json.value_index(row, "fading").(bool),
				"%s: fading",
				line,
			)
		}, &walk)
}

// The conversion of transitions, against the golden (see its README).
@(test)
port__property__transition__converts_as_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_rows(t, "transition", 10, proc(t: ^testing.T, _: ^Functions, row: serde_json.Value) {
		document := serde_json.value_index(row, "document")
		name := serde_json.to_string(document, context.temp_allocator)
		error: Convertible_Error
		defer convertible_error_destroy(&error)
		convertible := convertible_from_t(&document)
		transition, ok := property_transition_convert(Property_Transition, &convertible, &error)
		if message, failed := serde_json.value_index(row, "error").(string); failed {
			testing.expectf(t, !ok && error.message == message, "%s: %q, want %q", name, error.message, message)
			return
		}
		if !testing.expectf(t, ok, "%s: %s", name, error.message) {
			return
		}
		want := serde_json.value_index(row, "transition").(serde_json.Array)
		for duration, i in ([2]Maybe(time.Duration){transition.duration, transition.delay}) {
			text := ""
			if d, given := duration.?; given {
				text = fmt.tprint(i64(d))
			}
			testing.expectf(t, text == (want[i].(string) or_else ""), "%s: %s, want %v", name, text, want[i])
		}
		if wire, given := serde_json.value_index(row, "wire").(string); given {
			w := mln_wire.writer_make(context.temp_allocator)
			property_transition_write(&transition, &w)
			got := written_hex(w)
			testing.expectf(t, got == wire, "%s: %s, want %s", name, got, wire)
		}
	})
}

// The default that `property_expression_with_default` gives wins over the one that the property is evaluated with, takes
// the place of an earlier one, and nil takes it away.
@(test)
port__property__expression__a_default_of_its_own_wins :: proc(t: ^testing.T) {
	testkit.begin(t)
	feature := stub_geometry_tile_feature_make(property_map({{"property", Feature_Value("text")}}))
	defer stub_geometry_tile_feature_destroy(&feature)
	cx := Evaluation_Context {
		feature = &feature.geometry_tile_feature,
	}
	expression := property_expression_from_expr(f32, dsl_number(get_str("property"), nil))
	defer property_expression_destroy(&expression)
	testing.expect_value(t, property_expression_evaluate(&expression, &cx, 2.0), 2.0)
	expression = property_expression_with_default(expression, f32(1.0))
	testing.expect_value(t, property_expression_evaluate(&expression, &cx, 2.0), 1.0)
	expression = property_expression_with_default(expression, f32(3.0))
	testing.expect_value(t, property_expression_evaluate(&expression, &cx, 2.0), 3.0)
	expression = property_expression_with_default(expression, nil)
	testing.expect_value(t, property_expression_evaluate(&expression, &cx, 2.0), 2.0)
}
