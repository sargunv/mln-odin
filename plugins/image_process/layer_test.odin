#+test
#+private file
package mln_plugins_image_process

// Golden tests of the whole package (testdata/README.md): the layer's
// callbacks, run on a recording host whose answers come from random numbers,
// make the calls the oracle's make, in their order and with their arguments.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import "mln:support/testkit"

@(test)
port__layer__the_plugin_and_its_program_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "plugin")
}

@(test)
port__layer__the_members_parse_as_rusts_do :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "parse")
}

@(test)
port__layer__evaluate_and_prepare_do_what_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "run")
}

@(test)
port__members__target_names_are_equal_by_their_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	mask := Target_Name {
		name      = strings.clone("mask"),
		allocator = context.allocator,
	}
	defer target_name_destroy(&mask)
	same := Target_Name {
		name      = strings.clone("mask"),
		allocator = context.allocator,
	}
	defer target_name_destroy(&same)
	testing.expect(t, target_name_equal(&mask, &same))
	testing.expect(t, !target_name_equal(&mask, &{name = "glow"}))
}

@(test)
port__lib__register_adds_the_members_and_the_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	Registrar :: struct {
		plugin_registrar: mln_plugin.Plugin_Registrar,
		added:            [dynamic]string,
		refuses:          int, // The addition it refuses.
	}
	add :: proc(registrar: ^mln_plugin.Plugin_Registrar, name: string) -> mln_plugin.Error {
		self := container_of(registrar, Registrar, "plugin_registrar")
		append(&self.added, name)
		return mln_plugin.error_already_exists(name) if len(self.added) == self.refuses else nil
	}
	@(static, rodata)
	vtable := mln_plugin.Plugin_Registrar_VTable {
		add_member_plugin = proc(
			registrar: ^mln_plugin.Plugin_Registrar,
			plugin: support.Erased,
			table: ^mln_plugin.Style_Member_Type(struct {}),
		) -> (
			err: mln_plugin.Error,
		) {
			plugin := plugin
			defer support.erased_destroy(&plugin)
			return add(registrar, table.name)
		},
		add_layer_plugin = proc(
			registrar: ^mln_plugin.Plugin_Registrar,
			plugin: support.Erased,
			table: ^mln_plugin.Layer_Plugin_Type(struct {}, support.Erased, support.Erased),
		) -> (
			err: mln_plugin.Error,
		) {
			plugin := plugin
			defer support.erased_destroy(&plugin)
			return add(registrar, table.desc((^struct{})(plugin.ptr)).name)
		},
	}
	names := []string{SOURCE_MEMBER, OPERATIONS_MEMBER, LAYER_TYPE}
	for refuses in 0 ..= 3 {
		registrar := Registrar {
			plugin_registrar = {vtable = &vtable},
			added = make([dynamic]string, context.temp_allocator),
			refuses = refuses,
		}
		err := register(&registrar.plugin_registrar)
		testing.expect_value(t, err != nil, refuses > 0)
		expected := names[:refuses] if refuses > 0 else names
		testing.expectf(t, slice.equal(registrar.added[:], expected), "%d: %v", refuses, registrar.added)
	}
}

// The recording host: every call a callback makes on it is a line of the trace,
// and its answers come from the scene's random numbers, drawn in call order.
// The oracle's host does the same, call for call.
Fake :: struct {
	host_backend: mln_plugin.Host,
	compile:      mln_plugin.Expr_Compile_Cx,
	evaluated:    mln_plugin.Evaluated_Layer,
	evaluate:     mln_plugin.Evaluate_Cx,
	view:         mln_plugin.View,
	frame:        mln_plugin.Frame,
	read:         mln_plugin.Prepare_Cx_Read_Backend,
	write:        mln_plugin.Prepare_Cx_Backend,
	resources:    mln_plugin.Resources,
	draws:        mln_plugin.Draws,
	group:        mln_plugin.Draw_Group,
	trace:        strings.Builder, // In temp memory, as every string here.
	rng:          u64,
	fail:         u64, // How many of 100 calls fail.
	force:        bool, // No call fails, nothing is absent and no JSON is wrong.
	next_id:      u32,
	handles:      runtime.Allocator, // The host's handles.
	source:       support.Erased, // The layer's members, as it parsed them.
	operations:   support.Erased,
	// The shared targets' textures by name, each of which changes now and
	// then.
	shared:       [dynamic]Shared_Texture,
}

Shared_Texture :: struct {
	name:    string,
	texture: ^mln_plugin.Texture,
}

FNV_OFFSET :: u64(0xcbf2_9ce4_8422_2325)

// FNV-1a.
fnv_hash :: proc(bytes_: []u8, seed := FNV_OFFSET) -> u64 {
	hash_ := seed
	for byte_ in bytes_ {
		hash_ = (hash_ ~ u64(byte_)) * 0x0000_0100_0000_01b3
	}
	return hash_
}

// Runs the golden's scenes of `kind`: one scene's trace in full, or the line
// count and hash of a block of scenes'.
replay :: proc(t: ^testing.T, kind: string) {
	path := testkit.package_file("testdata/scenes.txt")
	golden, err := os.read_entire_file(path, context.allocator)
	defer delete(golden)
	if !testing.expectf(t, err == nil, "%s: %v", path, err) {
		return
	}
	lines := strings.split_lines(strings.trim_suffix(string(golden), "\n"))
	defer delete(lines)
	ran := 0
	for i := 0; i < len(lines); {
		fields := strings.fields(strings.trim_prefix(lines[i], "< "), context.temp_allocator)
		start := i + 1
		i = start
		for i < len(lines) && strings.has_prefix(lines[i], "> ") {
			i += 1
		}
		if fields[0] != kind {
			continue
		}
		ran += 1
		seed, _ := strconv.parse_u64(fields[1])
		if len(fields) == 2 {
			done := strings.split_lines(strings.trim_suffix(scene(kind, seed), "\n"), context.temp_allocator)
			for line_, j in done {
				rust := strings.trim_prefix(lines[start + j], "> ") if start + j < i else "<nothing>"
				if !testing.expectf(
					t,
					testkit.golden_text(line_, rust),
					"%s %d, line %d:\n  Rust: %s\n  Odin: %s",
					kind,
					seed,
					j + 1,
					rust,
					line_,
				) {
					return
				}
			}
			testing.expectf(
				t,
				len(done) == i - start,
				"%s %d: %d of Rust's %d lines",
				kind,
				seed,
				len(done),
				i - start,
			)
		} else {
			count, _ := strconv.parse_u64(fields[2])
			total, hash_ := 0, FNV_OFFSET
			for n in seed ..< seed + count {
				trace := scene(kind, n)
				total += strings.count(trace, "\n")
				hash_ = fnv_hash(transmute([]u8)trace, hash_)
				free_all(context.temp_allocator)
			}
			testing.expectf(
				t,
				testkit.golden_text(fmt.tprintf("> %d %016x", total, hash_), lines[start], hashes = true),
				"%s %d %d: %d %016x, Rust %s (testdata/README.md says how to see Rust's lines)",
				kind,
				seed,
				count,
				total,
				hash_,
				lines[start],
			)
		}
		free_all(context.temp_allocator)
	}
	testing.expect(t, ran > 1)
}

// The trace of a scene, in temp memory.
scene :: proc(kind: string, seed: u64) -> string {
	f := &Fake {
		host_backend = {&fake_host_vtable},
		compile = {&fake_compile_vtable},
		evaluated = {&fake_evaluated_vtable},
		evaluate = {&fake_evaluate_vtable},
		view = {&fake_view_vtable},
		frame = {&fake_frame_vtable},
		read = {&fake_read_vtable},
		write = {&fake_write_vtable},
		resources = {&fake_resources_vtable},
		draws = {&fake_draws_vtable},
		group = {&fake_group_vtable},
		trace = strings.builder_make(context.temp_allocator),
		rng = seed,
		handles = context.allocator,
		shared = make([dynamic]Shared_Texture, context.temp_allocator),
	}
	fail := [4]u64{0, 0, 1, 8}
	f.fail = fail[next(f) % 4]
	table := &image_process_plugin_type
	evaluated := &f.evaluated
	host := &f.host_backend

	switch kind {
	case "plugin":
		plugin := Image_Process_Plugin{}
		describe(f, table.desc(&plugin))
		last: Image_Process_Instance
		err: mln_plugin.Error
		last, err = table.create_instance(&plugin, evaluated)
		report(f, err)
		for _ in 0 ..< 4 {
			line(f, "init")
			report(f, table.init(&plugin, host))
			line(f, "create")
			created, create_err := table.create_instance(&plugin, evaluated)
			report(f, create_err)
			table.instance_type.destroy(&last)
			last = created
		}
		line(f, "drop plugin")
		// A second destroy does nothing.
		table.destroy(&plugin)
		table.destroy(&plugin)
		line(f, "drop instance")
		table.instance_type.destroy(&last)
		table.instance_type.destroy(&last)
	case "parse":
		source := parse(f, &source_member_type, target_json(f))
		line(f, "ok" if source.ptr != nil else "failed")
		operations := parse(f, &operations_member_type, operations_json(f))
		line(f, "ok" if operations.ptr != nil else "failed")
		support.erased_destroy(&operations)
		support.erased_destroy(&source)
	case "run":
		run_scene(f, host)
	}
	return strings.to_string(f.trace)
}

run_scene :: proc(f: ^Fake, host: ^mln_plugin.Host) {
	table := &image_process_plugin_type
	evaluated := &f.evaluated
	f.force = true
	plugin := Image_Process_Plugin{}
	err := table.init(&plugin, host)
	assert(err == nil)
	instance: Image_Process_Instance
	instance, err = table.create_instance(&plugin, evaluated)
	assert(err == nil)
	strings.builder_reset(&f.trace)
	table.destroy(&plugin)
	for frame in 0 ..< 4 {
		line(f, "frame %d", frame)
		f.force = true
		if frame == 0 || chance(f, 20) {
			json_ := target_json(f)
			source := parse(f, &source_member_type, json_) if chance(f, 80) else {}
			support.erased_destroy(&f.source)
			f.source = source
		}
		if frame == 0 || chance(f, 20) {
			json_ := operations_json(f)
			operations := parse(f, &operations_member_type, json_) if chance(f, 95) else {}
			support.erased_destroy(&f.operations)
			f.operations = operations
		}
		f.force = false
		e := table.instance_type.evaluate(&instance, &f.evaluate)
		assert(e == mln_plugin.Evaluation{passes = e.passes, needs_repaint = e.needs_repaint})
		line(f, "passes %d needs_repaint %d", transmute(u32)e.passes, int(e.needs_repaint))
		cx := mln_plugin.Prepare_Cx(struct {}) {
			evaluated          = evaluated,
			frame              = &f.frame,
			projection_variant = mln_plugin.Projection_Variant.Mercator,
			ro                 = &f.read,
			rw                 = &f.write,
		}
		draws := &f.draws
		table.instance_type.prepare(&instance, &cx, draws)
	}
	line(f, "drop instance")
	table.instance_type.destroy(&instance)
	table.instance_type.destroy(&instance)
	line(f, "drop host")
	support.erased_destroy(&f.source)
	support.erased_destroy(&f.operations)
	for &shared in f.shared {
		mln_plugin.texture_destroy(shared.texture)
	}
}

describe :: proc(f: ^Fake, desc: mln_plugin.Layer_Desc) {
	line(
		f,
		"layer %s %d %d %d %d %d %d %d %d",
		desc.name,
		int(desc.input),
		int(desc.tile_order),
		int(desc.terrain_mode),
		int(desc.is_volume),
		int(desc.reports_content_elevation),
		int(desc.reads_style_images),
		int(desc.participates_in_placement),
		len(desc.properties),
	)
}

// The member's value, zero when its parse failed.
parse :: proc(f: ^Fake, type: ^mln_plugin.Style_Member_Type($M), json_: string) -> support.Erased {
	member: M
	line(f, "parse %s %s", type.name, json_)
	cx := &f.compile
	value, err := type.parse(&member, json_, cx, context.allocator)
	report(f, err)
	return value
}

line :: proc(f: ^Fake, format: string, args: ..any) {
	fmt.sbprintfln(&f.trace, format, ..args)
}

report :: proc(f: ^Fake, err: mln_plugin.Error) {
	if err != nil {
		b := strings.builder_make(context.temp_allocator)
		mln_plugin.error_format(&b, err)
		line(f, "error %s", strings.to_string(b))
	}
}

// SplitMix64.
next :: proc(f: ^Fake) -> u64 {
	f.rng += 0x9e37_79b9_7f4a_7c15
	z := (f.rng ~ (f.rng >> 30)) * 0xbf58_476d_1ce4_e5b9
	z = (z ~ (z >> 27)) * 0x94d0_49bb_1331_11eb
	return z ~ (z >> 31)
}

chance :: proc(f: ^Fake, percent: u64) -> bool {
	return (next(f) >> 32) % 100 < percent
}

// Whether something the host may not have is absent.
absent :: proc(f: ^Fake, percent: u64) -> bool {
	return chance(f, percent) && !f.force
}

fails :: proc(f: ^Fake, call: string) -> mln_plugin.Error {
	if !absent(f, f.fail) {
		return nil
	}
	line(f, "%s fails", call)
	return mln_plugin.error_native("failed")
}

double :: proc(f: ^Fake, lo, hi: f64) -> f64 {
	return lo + (hi - lo) * (f64(next(f) >> 11) / 9_007_199_254_740_992.0)
}

float :: proc(f: ^Fake, lo, hi: f64) -> f32 {
	return f32(double(f, lo, hi))
}

pick :: proc(f: ^Fake, from: []$T) -> T {
	return from[next(f) % u64(len(from))]
}

NAN :: f32(0h7fc0_0000)
INFINITY :: f32(0h7f80_0000)
NEGATIVE_ZERO :: f32(0h8000_0000)

@(rodata)
numbers := [?]f32{NAN, -INFINITY, -1.0, NEGATIVE_ZERO, 0.0, 1e-30, 0.01, 0.5, 1.0, 100.0, 1e30, INFINITY}
@(rodata)
units := [?]f32{NAN, -1.0, NEGATIVE_ZERO, 0.0, 0.5, 1.0, 1.5}
@(rodata)
ratios := [?]f32{NAN, -1.0, 0.0, 0.5, 1.0, 1.0, 1.5, 2.0, 3.0, INFINITY}
@(rodata)
sides := [?]u32{0, 1, 2, 3, max(u32)}
@(rodata)
ranges := [?]f64{1.0, 10.0, 60.0, 400.0}
@(rodata)
times := [?]i64{min(i64), max(i64)}
@(rodata)
high_channels := [?]mln_plugin.Texture_Channel_Type{.Half_Float, .Float}
@(rodata)
zooms := [?]f64{0h7ff8_0000_0000_0000, 0h7ff0_0000_0000_0000, -3.5}

number :: proc(f: ^Fake) -> f32 {
	if chance(f, 15) {
		return pick(f, numbers[:])
	}
	hi := pick(f, ranges[:])
	return float(f, 0.0, hi)
}

paint_color :: proc(f: ^Fake) -> (color: mln_plugin.Color) {
	part :: proc(f: ^Fake) -> f32 {
		return pick(f, units[:]) if chance(f, 20) else float(f, 0.0, 1.0)
	}
	color.r = part(f)
	color.g = part(f)
	color.b = part(f)
	color.a = part(f)
	return color
}

random_offset :: proc(f: ^Fake) -> (value: [2]f32) {
	if chance(f, 15) {
		return {}
	}
	value.x = pick(f, numbers[:]) if chance(f, 10) else float(f, -90.0, 90.0)
	value.y = pick(f, numbers[:]) if chance(f, 10) else float(f, -90.0, 90.0)
	return value
}

random_time :: proc(f: ^Fake) -> Maybe(i64) {
	if absent(f, 25) {
		return nil
	}
	return pick(f, times[:]) if chance(f, 4) else i64(next(f) % 100_000_000_000)
}

side :: proc(f: ^Fake) -> u32 {
	return pick(f, sides[:]) if chance(f, 6) else u32(next(f) % 2500)
}

target_info :: proc(f: ^Fake, what: string) -> (info: mln_plugin.Shared_Target_Info) {
	info.width = side(f)
	info.height = side(f)
	info.channel_type = .Unsigned_Byte if chance(f, 70) else pick(f, high_channels[:])
	line(f, "%s %d %d %d", what, info.width, info.height, int(info.channel_type))
	return info
}

// JSON: the text the oracle makes of the same random numbers.

@(rodata)
number_texts := [?]string{"0", "1", "0.5", "-3", "1e3", "2.250", "12", "4.75", "0.1", "1e400000"}
@(rodata)
value_texts := [?]string {
	"null",
	"true",
	`"x\u00e9\n"`,
	"[1, 2.0]",
	`{"b": null, "a": []}`,
	`["interpolate", ["linear"], ["zoom"], 0, 1.50, 10, 2e1]`,
}
@(rodata)
target_texts := [?]string{`"mask"`, `"glow"`, `"a\u00e9\""`, `""`}

number_json :: proc(f: ^Fake) -> string {
	// The last isn't one.
	return pick(f, number_texts[:10 if absent(f, 1) else 9])
}

value_json :: proc(f: ^Fake) -> string {
	if absent(f, 8) || chance(f, 10) {
		return pick(f, value_texts[0 if absent(f, 30) else 5:])
	}
	return number_json(f)
}

vec2_json :: proc(f: ^Fake) -> string {
	x := number_json(f)
	y := number_json(f)
	return fmt.tprintf("[%s,%s]", x, y)
}

color_json :: proc(f: ^Fake) -> string {
	return pick(f, []string{`"red"`, `"#1234"`, `["rgb", 1, 2, 3]`})
}

target_json :: proc(f: ^Fake) -> string {
	return pick(f, value_texts[:]) if absent(f, 6) else pick(f, target_texts[:])
}

array_json :: proc(f: ^Fake, len_: u64, item: proc(f: ^Fake) -> string) -> string {
	items := make([]string, int(len_), context.temp_allocator)
	for &text in items {
		text = item(f)
	}
	return strings.concatenate({"[", strings.join(items, ", ", context.temp_allocator), "]"}, context.temp_allocator)
}

stop_json :: proc(f: ^Fake) -> string {
	if absent(f, 3) {
		return pick(f, []string{"1", "[]", "[1]", `[1,"red",2]`})
	}
	at := number_json(f)
	color := color_json(f)
	return fmt.tprintf("[%s, %s]", at, color)
}

weight_json :: proc(f: ^Fake) -> string {
	return pick(f, []string{"null", `"1"`, "1e39", "-1e39"}) if absent(f, 1) else number_json(f)
}

@(rodata)
kinds := [?]string {
	"blur",
	"noise",
	"threshold",
	"invert",
	"sharpen",
	"high-pass",
	"convolve",
	"offset",
	"dilate",
	"erode",
	"combine",
	"opacity",
	"color",
	"luminance",
	"ramp",
	"gradient",
	"bands",
	"sepia",
}

operation_json :: proc(f: ^Fake) -> string {
	add :: proc(members: ^[dynamic]string, name: string, value: string) {
		append(members, fmt.tprintf(`"%s":%s`, name, value))
	}
	// Of a member an operation needs, and of one it doesn't.
	need :: proc(f: ^Fake, members: ^[dynamic]string, name: string, value: string) {
		if !absent(f, 6) {
			add(members, name, value)
		}
	}
	may :: proc(f: ^Fake, members: ^[dynamic]string, name: string, value: string) {
		if chance(f, 60) {
			add(members, name, value)
		}
	}
	if absent(f, 2) {
		return pick(f, []string{"null", "3", "[]", `"blur"`, "{}", `{"type":null}`, `{"type":4,"size":1}`})
	}
	kind := pick(f, kinds[:18 if absent(f, 20) else 17])
	members := make([dynamic]string, context.temp_allocator)
	append(&members, fmt.tprintf(`"type":"%s"`, kind))
	switch kind {
	case "blur", "high-pass", "dilate", "erode":
		need(f, &members, "size", value_json(f))
	case "noise":
		need(f, &members, "size", value_json(f))
		need(f, &members, "amount", value_json(f))
		may(f, &members, "speed", value_json(f))
		switch next(f) % 4 {
		case 0:
		case 1:
			add(&members, "anchor", `"viewport"`)
		case 2:
			add(&members, "anchor", `"adaptive"`)
		case:
			add(&members, "anchor", `"map"`)
			need(f, &members, "reference-zoom", number_json(f))
		}
		if absent(f, 10) {
			add(&members, "anchor", pick(f, []string{"null", "3", `"up"`, `"map"`}))
		}
		if absent(f, 8) {
			add(&members, "reference-zoom", pick(f, []string{"null", `"3"`, "4.5"}))
		}
	case "threshold":
		may(f, &members, "cutoff", value_json(f))
	case "sharpen":
		need(f, &members, "size", value_json(f))
		may(f, &members, "amount", value_json(f))
	case "convolve":
		len_ := next(f) % 11 if absent(f, 10) else pick(f, []u64{9, 25, 49})
		kernel := array_json(f, len_, weight_json)
		need(f, &members, "kernel", "9" if absent(f, 5) else kernel)
	case "offset":
		need(f, &members, "translate", "null" if absent(f, 8) else vec2_json(f))
	case "combine":
		need(f, &members, "target", target_json(f))
		modes := [?]string{"multiply", "subtract", "max", "min", "over", "under", "screen"}
		mode := pick(f, modes[:7 if absent(f, 20) else 6])
		may(f, &members, "mode", "2" if absent(f, 5) else fmt.tprintf(`"%s"`, mode))
	case "opacity":
		need(f, &members, "value", value_json(f))
	case "color":
		need(f, &members, "color", "null" if absent(f, 8) else color_json(f))
	case "ramp":
		len_ := next(f) % 11 if absent(f, 10) else 1 + next(f) % 8
		stops := array_json(f, len_, stop_json)
		need(f, &members, "stops", "{}" if absent(f, 5) else stops)
	case "gradient":
		if chance(f, 50) {
			add(&members, "kind", `"radial"`)
			may(f, &members, "radius", value_json(f))
		} else {
			may(f, &members, "kind", `"linear"`)
			may(f, &members, "angle", value_json(f))
			may(f, &members, "length", value_json(f))
		}
		may(f, &members, "center", vec2_json(f))
		if absent(f, 8) {
			add(&members, "kind", pick(f, []string{"null", "1", `"conic"`, `"radial"`}))
		}
	case "bands":
		need(f, &members, "count", value_json(f))
		may(f, &members, "width", value_json(f))
	}
	if absent(f, 4) {
		add(&members, "zebra", "1")
	}
	if chance(f, 30) {
		slice.reverse(members[:])
	}
	return strings.concatenate(
		{"{", strings.join(members[:], ", ", context.temp_allocator), "}"},
		context.temp_allocator,
	)
}

operations_json :: proc(f: ^Fake) -> string {
	if absent(f, 4) {
		return pick(f, []string{"{}", "null", "[", "", "[1,]", " [ ] ", `{"a":1}`, `[{"type":"blur","size":01}]`})
	}
	// Now and then many, which take more passes than one.
	len_ := 9 + next(f) % 12 if chance(f, 10) else next(f) % 6
	return array_json(f, len_, operation_json)
}

// Text. Floats are their bits in hex, and every NaN `nan`.

b32 :: proc(x: f32) -> string {
	return "nan" if x != x else fmt.tprintf("%08x", transmute(u32)x)
}

b64 :: proc(x: f64) -> string {
	return "nan" if x != x else fmt.tprintf("%016x", transmute(u64)x)
}

floats :: proc(values: []f32) -> string {
	texts := make([]string, len(values), context.temp_allocator)
	for x, i in values {
		texts[i] = b32(x)
	}
	return strings.join(texts, " ", context.temp_allocator)
}

color_text :: proc(color: mln_plugin.Color) -> string {
	return floats({color.r, color.g, color.b, color.a})
}

time_text :: proc(time_: Maybe(i64)) -> string {
	value, ok := time_.?
	return fmt.tprint(value) if ok else "none"
}

// Handles: each has a number, and its drop is a line.
Fake_Handle :: struct($H: typeid) {
	handle: H,
	fake:   ^Fake,
	id:     u32,
}

// A handle the plugin shares (`Program`, `Texture`).
Fake_Shared :: struct($H: typeid) {
	using arc: support.Arc,
	handle:    H,
	fake:      ^Fake,
	id:        u32,
}

// Its texture is one it may change, unlike a real target's.
Fake_Target :: struct {
	using base: Fake_Handle(mln_plugin.Target),
	texture:    ^mln_plugin.Texture,
}

new_id :: proc(f: ^Fake, kind: string) -> u32 {
	line(f, "%s %d", kind, f.next_id)
	f.next_id += 1
	return f.next_id - 1
}

handle_create :: proc(f: ^Fake, kind: string, vtable: ^$V, $H: typeid) -> ^H {
	fake := new(Fake_Handle(H), f.handles)
	fake^ = {
		handle = {vtable = vtable},
		fake = f,
		id = new_id(f, kind),
	}
	return &fake.handle
}

handle_destroy :: proc(kind: string, handle: ^$H) {
	fake := container_of(handle, Fake_Handle(H), "handle")
	line(fake.fake, "drop %s %d", kind, fake.id)
	free(fake, fake.fake.handles)
}

handle_id :: proc(handle: ^$H) -> u32 {
	return container_of(handle, Fake_Handle(H), "handle").id
}

shared_create :: proc(f: ^Fake, kind: string, vtable: ^$V, $H: typeid, $destroy: proc(self: ^Fake_Shared(H))) -> ^H {
	fake := support.arc_create(
		Fake_Shared(H){handle = {vtable = vtable}, fake = f, id = new_id(f, kind)},
		destroy,
		f.handles,
	)
	fake.handle.owner = &fake.arc
	return &fake.handle
}

texture_create :: proc(f: ^Fake) -> ^mln_plugin.Texture {
	return shared_create(
		f,
		"texture",
		&fake_texture_vtable,
		mln_plugin.Texture,
		proc(texture: ^Fake_Shared(mln_plugin.Texture)) {
			line(texture.fake, "drop texture %d", texture.id)
		},
	)
}

fake_texture_id :: proc(texture: ^mln_plugin.Texture) -> u32 {
	return container_of(texture, Fake_Shared(mln_plugin.Texture), "handle").id
}

target_of :: proc(target: ^mln_plugin.Target) -> ^Fake_Target {
	return ((^Fake_Target)(container_of(target, Fake_Handle(mln_plugin.Target), "handle")))
}

program_id :: proc(program: ^mln_plugin.Program) -> u32 {
	return container_of(program, Fake_Shared(mln_plugin.Program), "handle").id
}

expr_id :: proc(expr: ^mln_plugin.Compiled_Expr($T)) -> u32 {
	return handle_id(mln_plugin.compiled_expr_handle(expr))
}

@(rodata)
fake_program_vtable := mln_plugin.Program_VTable {
	texture_slot = proc(self: ^mln_plugin.Program, name: string) -> (slot: u32, err: mln_plugin.Error) {
		program := container_of(self, Fake_Shared(mln_plugin.Program), "handle")
		f := program.fake
		line(f, "texture_slot %d %s", program.id, name)
		fails(f, "texture_slot") or_return
		// Now and then one past the last.
		slot = 9 if absent(f, 3) else u32(next(f) % 3)
		line(f, "= %d", slot)
		return slot, nil
	},
}

@(rodata)
fake_texture_vtable := mln_plugin.Texture_VTable {
	id = proc(self: ^mln_plugin.Texture) -> u64 {
		return u64(container_of(self, Fake_Shared(mln_plugin.Texture), "handle").id) + 1
	},
}

@(rodata)
fake_vertices_vtable := mln_plugin.Vertex_Buffer_VTable {
	destroy = proc(handle: ^mln_plugin.Vertex_Buffer) {handle_destroy("vertices", handle)},
}

@(rodata)
fake_indexes_vtable := mln_plugin.Index_Buffer_VTable {
	destroy = proc(handle: ^mln_plugin.Index_Buffer) {handle_destroy("indexes", handle)},
}

@(rodata)
fake_mesh_vtable := mln_plugin.Mesh_VTable {
	destroy = proc(handle: ^mln_plugin.Mesh) {handle_destroy("mesh", handle)},
}

@(rodata)
fake_expr_vtable := mln_plugin.Compiled_Expr_Handle_VTable {
	destroy = proc(handle: ^mln_plugin.Compiled_Expr_Handle) {handle_destroy("expr", handle)},
}

@(rodata)
fake_target_vtable := mln_plugin.Target_VTable {
	texture = proc(handle: ^mln_plugin.Target) -> ^mln_plugin.Texture {
		target := (^Fake_Target)(container_of(handle, Fake_Handle(mln_plugin.Target), "handle"))
		f := target.fake
		line(f, "target texture %d", target.id)
		if absent(f, f.fail) {
			line(f, "no texture")
			return nil
		}
		return mln_plugin.texture_clone(target.texture)
	},
	destroy = proc(handle: ^mln_plugin.Target) {
		target := (^Fake_Target)(container_of(handle, Fake_Handle(mln_plugin.Target), "handle"))
		line(target.fake, "drop target %d", target.id)
		mln_plugin.texture_destroy(target.texture)
		free(target, target.fake.handles)
	},
}

@(rodata)
fake_host_vtable := mln_plugin.Host_VTable {
	create_program = fake_create_program,
}

fake_create_program :: proc(
	self: ^mln_plugin.Host,
	desc: ^mln_plugin.Program_Desc,
) -> (
	program: ^mln_plugin.Program,
	err: mln_plugin.Error,
) {
	variants_text :: proc(variants: mln_plugin.Variants) -> string {
		switch _ in variants {
		case mln_plugin.Variants_All:
			return "all"
		case mln_plugin.Variants_Standing:
			return "standing"
		case mln_plugin.Variants_Per_Vertex:
			return "per-vertex"
		case string:
			return "defined"
		}
		return "?"
	}
	f := container_of(self, Fake, "host_backend")
	line(f, "create_program %s", desc.name)
	fails(f, "create_program") or_return
	handle := shared_create(
		f,
		"program",
		&fake_program_vtable,
		mln_plugin.Program,
		proc(program: ^Fake_Shared(mln_plugin.Program)) {
			line(program.fake, "drop program %d", program.id)
		},
	)
	for b in desc.buffers {
		line(
			f,
			"buffer %s %d %d %d %s %d",
			b.name,
			int(b.kind),
			b.slot,
			int(b.stages),
			variants_text(b.variants),
			b.storage_stride,
		)
		block, has_block := b.block.?
		assert(has_block)
		line(f, "block %s %d", block.name, block.byte_size)
		for m in block.members {
			type := "?"
			#partial switch count in m.ty {
			case mln_plugin.Block_Member_Type_Vec4:
				type = "vec4"
			case u32:
				type = fmt.tprintf("vec4 array of %d", count)
			}
			line(f, "member %s %s %d", m.name, type, m.offset)
		}
	}
	stages, has_stages := desc.paint_params.?
	line(f, "paint_params %d projection %d", int(stages) if has_stages else -1, int(desc.projection))
	for a in desc.attributes {
		line(f, "attribute %s %d %s", a.name, int(a.format), variants_text(a.variants))
	}
	line(f, "instance_attributes %d", len(desc.instance_attributes))
	for t in desc.textures {
		line(f, "texture '%s' %d %d %s", t.name, int(t.read), int(t.stages), variants_text(t.variants))
	}
	line(f, "properties %d", len(desc.properties))
	msl := desc.msl.? or_else {}
	line(
		f,
		"msl %s %s %d %d %016x",
		msl.vertex_main_function,
		msl.fragment_main_function,
		int(msl.fast_math),
		len(msl.source),
		fnv_hash(transmute([]u8)msl.source),
	)
	// The package has no other dialect.
	assert(desc.wgsl == nil && desc.hlsl == nil && desc.spirv == nil && desc.glsl_es == nil)
	return handle, nil
}

compile_expr :: proc(
	backend: ^mln_plugin.Expr_Compile_Cx,
	kind: string,
	json_: string,
	constant: proc(f: ^Fake) -> $T,
) -> (
	expr: mln_plugin.Compiled_Expr(T),
	err: mln_plugin.Error,
) {
	f := container_of(backend, Fake, "compile")
	line(f, "compile_%s %s", kind, json_)
	fails(f, "compile") or_return
	if chance(f, 25) {
		return mln_plugin.compiled_expr_constant(constant(f)), nil
	}
	handle := handle_create(f, "expr", &fake_expr_vtable, mln_plugin.Compiled_Expr_Handle)
	return mln_plugin.compiled_expr_from_handle(T, handle), nil
}

@(rodata)
fake_compile_vtable := mln_plugin.Expr_Compile_Cx_VTable {
	compile_f32 = proc(
		self: ^mln_plugin.Expr_Compile_Cx,
		json_: string,
	) -> (
		expr: mln_plugin.Compiled_Expr(f32),
		err: mln_plugin.Error,
	) {
		return compile_expr(self, "f32", json_, number)
	},
	compile_color = proc(
		self: ^mln_plugin.Expr_Compile_Cx,
		json_: string,
	) -> (
		expr: mln_plugin.Compiled_Expr(mln_plugin.Color),
		err: mln_plugin.Error,
	) {
		return compile_expr(self, "color", json_, paint_color)
	},
	compile_vec2 = proc(
		self: ^mln_plugin.Expr_Compile_Cx,
		json_: string,
	) -> (
		expr: mln_plugin.Compiled_Expr([2]f32),
		err: mln_plugin.Error,
	) {
		return compile_expr(self, "vec2", json_, random_offset)
	},
}

@(rodata)
fake_evaluated_vtable := mln_plugin.Evaluated_Layer_VTable {
	member_any = proc(self: ^mln_plugin.Evaluated_Layer, name: string) -> any {
		f := container_of(self, Fake, "evaluated")
		line(f, "member %s", name)
		switch name {
		case SOURCE_MEMBER:
			return support.erased_lend(f.source)
		case OPERATIONS_MEMBER:
			return support.erased_lend(f.operations)
		}
		return {}
	},
}

@(rodata)
fake_evaluate_vtable := mln_plugin.Evaluate_Cx_VTable {
	evaluated = proc(self: ^mln_plugin.Evaluate_Cx) -> ^mln_plugin.Evaluated_Layer {
		return &container_of(self, Fake, "evaluate").evaluated
	},
	time_point_ns = proc(self: ^mln_plugin.Evaluate_Cx) -> (time_ns: i64, ok: bool) {
		f := container_of(self, Fake, "evaluate")
		time_ := random_time(f)
		line(f, "evaluate time %s", time_text(time_))
		return time_.?
	},
	eval_expr_f32 = proc(self: ^mln_plugin.Evaluate_Cx, expr: ^mln_plugin.Compiled_Expr(f32), fallback: f32) -> f32 {
		f := container_of(self, Fake, "evaluate")
		value := fallback if chance(f, 5) else number(f)
		line(f, "eval_f32 %d %s = %s", expr_id(expr), b32(fallback), b32(value))
		return value
	},
	eval_expr_color = proc(
		self: ^mln_plugin.Evaluate_Cx,
		expr: ^mln_plugin.Compiled_Expr(mln_plugin.Color),
		fallback: mln_plugin.Color,
	) -> mln_plugin.Color {
		f := container_of(self, Fake, "evaluate")
		value := fallback if chance(f, 5) else paint_color(f)
		line(f, "eval_color %d %s = %s", expr_id(expr), color_text(fallback), color_text(value))
		return value
	},
	eval_expr_vec2 = proc(
		self: ^mln_plugin.Evaluate_Cx,
		expr: ^mln_plugin.Compiled_Expr([2]f32),
		fallback: [2]f32,
	) -> [2]f32 {
		f := container_of(self, Fake, "evaluate")
		value := fallback if chance(f, 5) else random_offset(f)
		line(f, "eval_vec2 %d %s = %s", expr_id(expr), floats({fallback.x, fallback.y}), floats({value.x, value.y}))
		return value
	},
}

@(rodata)
fake_view_vtable := mln_plugin.View_VTable {
	info = proc(self: ^mln_plugin.View) -> (info: mln_plugin.View_Info) {
		f := container_of(self, Fake, "view")
		info.zoom = pick(f, zooms[:]) if chance(f, 3) else double(f, 0.0, 22.0)
		info.center.latitude = double(f, -85.0, 85.0)
		info.center.longitude = double(f, -180.0, 180.0)
		line(f, "view info %s %s %s", b64(info.zoom), b64(info.center.latitude), b64(info.center.longitude))
		return info
	},
	world_from_lat_lng = proc(
		self: ^mln_plugin.View,
		lat_lng: mln_plugin.Lat_Lng,
	) -> (
		x: f64,
		y: f64,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "view")
		line(f, "world_from_lat_lng %s %s", b64(lat_lng.latitude), b64(lat_lng.longitude))
		fails(f, "world_from_lat_lng") or_return
		x = double(f, 0.0, 1.0)
		y = double(f, 0.0, 1.0)
		line(f, "= %s %s", b64(x), b64(y))
		return x, y, nil
	},
}

@(rodata)
fake_frame_vtable := mln_plugin.Frame_VTable {
	info = proc(self: ^mln_plugin.Frame) -> (info: mln_plugin.Frame_Info) {
		f := container_of(self, Fake, "frame")
		info.width = side(f)
		info.height = side(f)
		info.pixel_ratio = pick(f, ratios[:])
		info.time_point_ns = random_time(f)
		line(
			f,
			"frame info %d %d %s %s",
			info.width,
			info.height,
			b32(info.pixel_ratio),
			time_text(info.time_point_ns),
		)
		return info
	},
	view = proc(self: ^mln_plugin.Frame) -> ^mln_plugin.View {
		f := container_of(self, Fake, "frame")
		line(f, "frame view")
		return &f.view
	},
	camera_relative_projection = proc(
		self: ^mln_plugin.Frame,
		origin_world: [3]f64,
		volume_depth: bool,
	) -> (
		matrix_: [16]f32,
	) {
		f := container_of(self, Fake, "frame")
		line(
			f,
			"camera_relative_projection %s %s %s %d",
			b64(origin_world.x),
			b64(origin_world.y),
			b64(origin_world.z),
			int(volume_depth),
		)
		if chance(f, 90) {
			for &x in matrix_ {
				x = pick(f, numbers[:]) if chance(f, 2) else float(f, -900.0, 900.0)
			}
		}
		line(f, "= %s", floats(matrix_[:]))
		return matrix_
	},
}

@(rodata)
fake_resources_vtable := mln_plugin.Resources_VTable {
	create_vertices = proc(
		self: ^mln_plugin.Resources,
		bytes_: []u8,
		vertex_count: int,
		stride: u32,
	) -> (
		buffer: ^mln_plugin.Vertex_Buffer,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "resources")
		line(f, "create_vertices %v %d %d", bytes_, vertex_count, stride)
		fails(f, "create_vertices") or_return
		handle := handle_create(f, "vertices", &fake_vertices_vtable, mln_plugin.Vertex_Buffer)
		return handle, nil
	},
	create_indexes = proc(
		self: ^mln_plugin.Resources,
		indexes: []u16,
	) -> (
		buffer: ^mln_plugin.Index_Buffer,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "resources")
		line(f, "create_indexes %v", indexes)
		fails(f, "create_indexes") or_return
		handle := handle_create(f, "indexes", &fake_indexes_vtable, mln_plugin.Index_Buffer)
		return handle, nil
	},
	create_texture = proc(
		self: ^mln_plugin.Resources,
		format: mln_plugin.Texture_Format,
		s: mln_plugin.Sampler_State,
	) -> (
		texture: ^mln_plugin.Texture,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "resources")
		line(
			f,
			"create_texture %d %d %d %d %d %d",
			int(format == .Rgba8_Unorm),
			int(s.filter),
			int(s.wrap_u),
			int(s.wrap_v),
			s.max_anisotropy,
			int(s.mipmapped),
		)
		fails(f, "create_texture") or_return
		return texture_create(f), nil
	},
	write_texture = proc(
		self: ^mln_plugin.Resources,
		texture: ^mln_plugin.Texture,
		data: []u8,
		width: u32,
		height: u32,
	) -> mln_plugin.Error {
		f := container_of(self, Fake, "resources")
		line(f, "write_texture %d %v %d %d", fake_texture_id(texture), data, width, height)
		return fails(f, "write_texture")
	},
	create_target = proc(
		self: ^mln_plugin.Resources,
		width: u32,
		height: u32,
		channel_type: mln_plugin.Texture_Channel_Type,
		clear_color: mln_plugin.Color,
	) -> (
		target: ^mln_plugin.Target,
		err: mln_plugin.Error,
	) {
		f := container_of(self, Fake, "resources")
		line(f, "create_target %d %d %d %s", width, height, int(channel_type), color_text(clear_color))
		fails(f, "create_target") or_return
		fake := new(Fake_Target, f.handles)
		fake.handle = {
			vtable = &fake_target_vtable,
		}
		fake.fake = f
		fake.id = new_id(f, "target")
		fake.texture = texture_create(f)
		return &fake.handle, nil
	},
	target_set_size = proc(
		self: ^mln_plugin.Resources,
		target: ^mln_plugin.Target,
		width: u32,
		height: u32,
	) -> mln_plugin.Error {
		f := container_of(self, Fake, "resources")
		fake := target_of(target)
		line(f, "target_set_size %d %d %d", fake.id, width, height)
		fails(f, "target_set_size") or_return
		if chance(f, 10) {
			texture := texture_create(f)
			mln_plugin.texture_destroy(fake.texture)
			fake.texture = texture
		}
		return nil
	},
	create_mesh = fake_create_mesh,
}

fake_create_mesh :: proc(
	self: ^mln_plugin.Resources,
	desc: ^mln_plugin.Mesh_Desc,
) -> (
	mesh: ^mln_plugin.Mesh,
	err: mln_plugin.Error,
) {
	f := container_of(self, Fake, "resources")
	color_mode := "?"
	#partial switch desc.color_mode {
	case .Alpha_Blended:
		color_mode = "blended"
	case .Unblended:
		color_mode = "unblended"
	}
	line(
		f,
		"create_mesh program %d variant %d defines %d paint %d color %s cull %d %d %d",
		program_id(desc.program),
		int(desc.projection_variant),
		len(desc.extra_defines),
		int(desc.paint_attributes != nil),
		color_mode,
		int(desc.cull_face_mode.enabled),
		int(desc.cull_face_mode.side),
		int(desc.cull_face_mode.winding),
	)
	for b in desc.vertex_bindings {
		line(f, "binding %d %d %d", handle_id(b.buffer), b.stride, b.first_vertex)
		for a in b.attributes {
			line(f, "attribute %s %d %d", a.name, int(a.format), a.offset)
		}
	}
	for range in desc.ranges {
		line(
			f,
			"range %d %d %d %d %d",
			range.first_index,
			range.index_count,
			range.base_vertex,
			range.first_instance,
			range.instance_count,
		)
	}
	for bound in desc.textures {
		line(f, "texture %d %d", u32(bound.slot), fake_texture_id(bound.texture))
	}
	_, triangles := desc.draw_mode.(mln_plugin.Draw_Mode_Triangles)
	line(
		f,
		"triangles %d vertices %d instances %d indexes %d",
		int(triangles),
		desc.vertex_count,
		len(desc.instance_bindings),
		handle_id(desc.indexes),
	)
	fails(f, "create_mesh") or_return
	return handle_create(f, "mesh", &fake_mesh_vtable, mln_plugin.Mesh), nil
}

@(rodata)
fake_read_vtable := mln_plugin.Prepare_Cx_Read_Backend_VTable {
	destination_info = proc(self: ^mln_plugin.Prepare_Cx_Read_Backend) -> mln_plugin.Shared_Target_Info {
		return target_info(container_of(self, Fake, "read"), "destination")
	},
}

@(rodata)
fake_write_vtable := mln_plugin.Prepare_Cx_Backend_VTable {
	resources = proc(self: ^mln_plugin.Prepare_Cx_Backend) -> ^mln_plugin.Resources {
		f := container_of(self, Fake, "write")
		line(f, "resources")
		return &f.resources
	},
	read_shared_target = proc(self: ^mln_plugin.Prepare_Cx_Backend, name: string) -> ^mln_plugin.Texture {
		f := container_of(self, Fake, "write")
		line(f, "read_shared_target %s", name)
		if absent(f, 5) {
			line(f, "none")
			return nil
		}
		kept := chance(f, 85)
		for &shared in f.shared {
			if shared.name != name {
				continue
			}
			if !kept {
				texture := texture_create(f)
				mln_plugin.texture_destroy(shared.texture)
				shared.texture = texture
			}
			line(f, "= %d", fake_texture_id(shared.texture))
			return mln_plugin.texture_clone(shared.texture)
		}
		texture := texture_create(f)
		append(
			&f.shared,
			Shared_Texture{strings.clone(name, context.temp_allocator), mln_plugin.texture_clone(texture)},
		)
		return texture
	},
	shared_target_info = proc(
		self: ^mln_plugin.Prepare_Cx_Backend,
		name: string,
	) -> (
		info: mln_plugin.Shared_Target_Info,
		ok: bool,
	) {
		f := container_of(self, Fake, "write")
		line(f, "shared_target_info %s", name)
		if absent(f, 10) {
			line(f, "none")
			return {}, false
		}
		return target_info(f, "shared"), true
	},
}

@(rodata)
fake_draws_vtable := mln_plugin.Draws_VTable {
	main = proc(self: ^mln_plugin.Draws) -> ^mln_plugin.Draw_Group {
		f := container_of(self, Fake, "draws")
		line(f, "main")
		return &f.group
	},
	target = proc(self: ^mln_plugin.Draws, target: ^mln_plugin.Target) -> ^mln_plugin.Draw_Group {
		f := container_of(self, Fake, "draws")
		line(f, "target %d", target_of(target).id)
		return &f.group
	},
}

@(rodata)
fake_group_vtable := mln_plugin.Draw_Group_VTable {
	push = proc(
		self: ^mln_plugin.Draw_Group,
		mesh: ^mln_plugin.Mesh,
		options: mln_plugin.Draw_Options,
		blocks: [][]u8,
	) -> mln_plugin.Error {
		f := container_of(self, Fake, "group")
		depth: string
		switch mode in options.depth {
		case mln_plugin.Depth_Mode_Layer:
			depth = fmt.tprintf("layer %d %d", int(mode.sub_layer), int(mode.write))
		case mln_plugin.Depth_Mode_Off:
			depth = "off"
		case mln_plugin.Depth_Mode_Volume:
			depth = fmt.tprintf("volume %d", int(mode.write))
		}
		line(
			f,
			"push %d order %d opaque %d depth %s clip %d blocks %d",
			handle_id(mesh),
			options.order,
			int(options.opaque),
			depth,
			int(options.clip),
			len(blocks),
		)
		return fails(f, "push")
	},
	set_block = proc(
		self: ^mln_plugin.Draw_Group,
		program: ^mln_plugin.Program,
		buffer_name: string,
		bytes_: []u8,
	) -> mln_plugin.Error {
		f := container_of(self, Fake, "group")
		line(f, "set_block %d %s %s", program_id(program), buffer_name, floats(slice.reinterpret([]f32, bytes_)))
		return fails(f, "set_block")
	},
}
