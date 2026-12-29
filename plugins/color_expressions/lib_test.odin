#+test
#+private file
package mln_plugins_color_expressions

import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import "mln:support/testkit"

MIX_MISMATCH :: "org.maplibre.mlnrs.plugin.mix-color expects (color, color, number)"
CONTRAST_MISMATCH :: "org.maplibre.mlnrs.plugin.contrast-color expects (color) or (color, color, color)"

parse_color :: proc(fields: []string) -> (color: mln_plugin.Color, ok: bool) {
	channels: [4]f32
	if len(fields) < len(channels) {
		return {}, false
	}
	for &channel, i in channels {
		channel = transmute(f32)u32(strconv.parse_u64_of_base(fields[i], 16) or_return)
	}
	return {channels[0], channels[1], channels[2], channels[3]}, true
}

// Bit equality, every NaN equal to every NaN.
same_channel :: proc(a, b: f32) -> bool {
	return transmute(u32)a == transmute(u32)b || (a != a && b != b)
}

same_color :: proc(a, b: mln_plugin.Color) -> bool {
	return same_channel(a.r, b.r) && same_channel(a.g, b.g) && same_channel(a.b, b.b) && same_channel(a.a, b.a)
}

// Evaluates one line of testdata/evaluate.txt; false when it is malformed.
check_golden_line :: proc(t: ^testing.T, line: string) -> (ok: bool) {
	call, _, expected := strings.partition(line, " = ")
	message := ""
	if expected == "" {
		call, _, message = strings.partition(line, " ! ")
	}
	fields := strings.split(call, " ", context.temp_allocator)
	if len(fields) < 2 {
		return false
	}
	overload_index := strconv.parse_int(fields[1], 10) or_return
	rest := fields[2:]
	args := make([dynamic]mln_plugin.Expr_Arg, 0, 3, context.temp_allocator)
	for len(rest) >= 4 {
		append(&args, parse_color(rest) or_return)
		rest = rest[4:]
	}

	value: mln_plugin.Expr_Value
	err: Maybe(string)
	cx: mln_plugin.Expr_Eval_Cx
	switch fields[0] {
	case "mix":
		if len(rest) != 1 {
			return false
		}
		append(&args, transmute(f64)(strconv.parse_u64_of_base(rest[0], 16) or_return))
		plugin := Mix_Color_Plugin{}
		value, err = mix_color_plugin_type.evaluate(&plugin, overload_index, args[:], &cx, context.allocator)
	case "contrast":
		if len(rest) != 0 {
			return false
		}
		plugin := Contrast_Color_Plugin{}
		value, err = contrast_color_plugin_type.evaluate(&plugin, overload_index, args[:], &cx, context.allocator)
	case:
		return false
	}

	if message != "" {
		testing.expectf(t, (err.? or_else "") == message, "%s: got %v", line, err)
		_, is_null := value.(mln_plugin.Expr_Value_Null)
		testing.expect(t, is_null)
		return true
	}
	want := parse_color(strings.split(expected, " ", context.temp_allocator)) or_return
	got, is_color := value.(mln_plugin.Color)
	testing.expectf(t, err == nil && is_color && same_color(got, want), "%s: got %v, %v", line, value, err)
	return true
}

check_golden :: proc(t: ^testing.T, plugin: string, count: int) {
	path := testkit.package_file("testdata/evaluate.txt")
	data, err := os.read_entire_file(path, context.allocator)
	defer delete(data)
	if !testing.expectf(t, err == nil, "could not read %s: %v", path, err) {
		return
	}
	checked := 0
	lines := string(data)
	for line in strings.split_lines_iterator(&lines) {
		if !strings.has_prefix(line, plugin) {
			continue
		}
		testing.expectf(t, check_golden_line(t, line), "malformed line: %s", line)
		checked += 1
	}
	testing.expect_value(t, checked, count)
}

@(test)
port__lib__mix_color_matches_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_golden(t, "mix ", 170)
}

@(test)
port__lib__contrast_color_matches_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_golden(t, "contrast ", 734)
}

@(test)
port__lib__mix_color_rejects_other_arguments :: proc(t: ^testing.T) {
	testkit.begin(t)
	color := mln_plugin.COLOR_BLACK
	cases := [?][]mln_plugin.Expr_Arg {
		{},
		{color, color},
		{color, color, 0.5, 0.5},
		{0.5, color, 0.5},
		{color, 0.5, 0.5},
		{color, color, color},
		{color, color, mln_plugin.Expr_Arg_Null{}},
	}
	for args in cases {
		plugin := Mix_Color_Plugin{}
		cx: mln_plugin.Expr_Eval_Cx
		value, err := mix_color_plugin_type.evaluate(&plugin, 0, args, &cx, context.allocator)
		testing.expectf(t, (err.? or_else "") == MIX_MISMATCH, "%v: got %v", args, err)
		_, is_null := value.(mln_plugin.Expr_Value_Null)
		testing.expect(t, is_null)
	}

	// The overload index is ignored.
	plugin := Mix_Color_Plugin{}
	cx: mln_plugin.Expr_Eval_Cx
	value, err := mix_color_plugin_type.evaluate(&plugin, 7, {color, color, 0.5}, &cx, context.allocator)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, value.(mln_plugin.Color) or_else {}, color)
}

Contrast_Mismatch :: struct {
	overload_index: int,
	args:           []mln_plugin.Expr_Arg,
}

@(test)
port__lib__contrast_color_rejects_other_arguments :: proc(t: ^testing.T) {
	testkit.begin(t)
	color := mln_plugin.COLOR_BLACK
	// Not opaque: the arguments' types are checked before the background.
	clear := mln_plugin.COLOR_TRANSPARENT
	cases := [?]Contrast_Mismatch {
		{0, {}},
		{0, {0.5}},
		{0, {color, color}},
		{0, {color, color, color}},
		{1, {color}},
		{1, {color, color}},
		{1, {color, color, color, color}},
		{1, {0.5, color, color}},
		{1, {clear, 0.5, color}},
		{1, {clear, color, 0.5}},
		{2, {color}},
		{2, {color, color, color}},
	}
	for c in cases {
		plugin := Contrast_Color_Plugin{}
		cx: mln_plugin.Expr_Eval_Cx
		value, err := contrast_color_plugin_type.evaluate(&plugin, c.overload_index, c.args, &cx, context.allocator)
		testing.expectf(t, (err.? or_else "") == CONTRAST_MISMATCH, "%v: got %v", c, err)
		_, is_null := value.(mln_plugin.Expr_Value_Null)
		testing.expect(t, is_null)
	}
}

// Expects pure overloads returning a color, whose fixed parameters are
// `want`. Takes ownership of `overloads`, which are from `context.allocator`.
expect_overloads :: proc(t: ^testing.T, overloads: []mln_plugin.Expr_Overload_Desc, want: [][]mln_plugin.Expr_Type) {
	defer {
		support.destroy_all(overloads[:], mln_plugin.expr_overload_desc_destroy)
		delete(overloads, context.allocator)
	}
	if !testing.expect_value(t, len(overloads), len(want)) {
		return
	}
	for desc, i in overloads {
		params, is_fixed := desc.params.([dynamic]mln_plugin.Expr_Type)
		testing.expect(t, is_fixed)
		// The array comes from the caller's allocator.
		testing.expect(t, params.allocator == context.allocator)
		if testing.expect_value(t, len(params), len(want[i])) {
			for param, j in params {
				testing.expect(t, param == want[i][j])
			}
		}
		_, is_color := desc.result.(mln_plugin.Expr_Type_Color)
		testing.expect(t, is_color)
		testing.expect_value(t, desc.capabilities, mln_plugin.Expr_Capabilities{})
	}
}

expect_mix_color :: proc(t: ^testing.T, name: string, overloads: []mln_plugin.Expr_Overload_Desc) {
	testing.expect_value(t, name, "org.maplibre.mlnrs.plugin.mix-color")
	color := mln_plugin.Expr_Type_Color{}
	expect_overloads(t, overloads, {{color, color, mln_plugin.Expr_Type_Number{}}})
}

expect_contrast_color :: proc(t: ^testing.T, name: string, overloads: []mln_plugin.Expr_Overload_Desc) {
	testing.expect_value(t, name, "org.maplibre.mlnrs.plugin.contrast-color")
	color := mln_plugin.Expr_Type_Color{}
	expect_overloads(t, overloads, {{color}, {color, color, color}})
}

@(test)
port__lib__tables_describe_the_expressions :: proc(t: ^testing.T) {
	testkit.begin(t)
	mix := Mix_Color_Plugin{}
	mix_table := &mix_color_plugin_type
	testing.expect(t, mix_table.destroy == nil)
	expect_mix_color(t, mix_table.name, mix_table.overloads(&mix, context.allocator))

	contrast := Contrast_Color_Plugin{}
	contrast_table := &contrast_color_plugin_type
	testing.expect(t, contrast_table.destroy == nil)
	expect_contrast_color(t, contrast_table.name, contrast_table.overloads(&contrast, context.allocator))
}

// A host that checks the plugins it is given, in order, and returns `err`
// from call number `fail_at`.
Host :: struct {
	registrar: mln_plugin.Plugin_Registrar,
	t:         ^testing.T,
	calls:     int,
	fail_at:   int,
	err:       mln_plugin.Error,
}

@(rodata)
host_vtable := mln_plugin.Plugin_Registrar_VTable {
	add_expression_plugin = host_add_expression_plugin,
}

host_add_expression_plugin :: proc(
	registrar: ^mln_plugin.Plugin_Registrar,
	plugin: support.Erased,
	table: ^mln_plugin.Expression_Plugin_Type(struct {}),
) -> mln_plugin.Error {
	host := container_of(registrar, Host, "registrar")
	plugin := plugin
	defer support.erased_destroy(&plugin)
	host.calls += 1
	unit := (^struct{})(plugin.ptr)
	if host.calls == 1 {
		_, is_mix := support.erased_get(plugin, Mix_Color_Plugin)
		testing.expect(host.t, is_mix)
		expect_mix_color(host.t, table.name, table.overloads(unit, context.allocator))
	} else {
		_, is_contrast := support.erased_get(plugin, Contrast_Color_Plugin)
		testing.expect(host.t, is_contrast)
		expect_contrast_color(host.t, table.name, table.overloads(unit, context.allocator))
	}
	return host.err if host.calls == host.fail_at else nil
}

@(test)
port__lib__register_adds_both_expressions_and_stops_at_the_hosts_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	host := Host {
		registrar = {vtable = &host_vtable},
		t = t,
	}
	testing.expect(t, register(&host.registrar) == nil)
	testing.expect_value(t, host.calls, 2)

	err := mln_plugin.error_already_exists("taken")
	for fail_at in 1 ..= 2 {
		host.calls = 0
		host.fail_at = fail_at
		host.err = err
		testing.expect(t, register(&host.registrar) == err)
		testing.expect_value(t, host.calls, fail_at)
	}
}
