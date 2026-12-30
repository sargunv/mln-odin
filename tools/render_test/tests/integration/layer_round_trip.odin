#+test
#+private file
package mln_tools_render_test_tests_integration

// Every layer in every render- and query-test style crosses (its style data, as
// a tile worker in another wasm instance gets its layers, style's wire.odin) to
// one that encodes the same. A layer that doesn't cross couldn't be laid out
// there, and one that crosses as another layer would be laid out differently.
// Every layer also serializes to style JSON that parses back to the same layer,
// as `mln_style.style_layer_json` promises.

import "base:runtime"
import "core:fmt"
import "core:log"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

import mln_builtins "mln:builtins"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"
import render_test "mln:tools/render_test"
import mln_wire "mln:wire"

// A layer's style data, as a message to a tile worker holds it. Free it with
// `crossing_destroy`.
// derive(Wire)
@(private = "package")
Crossing :: struct {
	style: ^mln_style.Erased_Layer_Style `wire:"with=shared_layer_by_key"`, // Strong.
}

// Releases the style data.
@(private = "package")
crossing_destroy :: proc(self: ^Crossing) {
	mln_style.erased_layer_style_release(self.style)
	self^ = {}
}

// The wire form that `Crossing.style` names.
@(private = "package")
shared_layer_by_key_write :: proc(style: ^^mln_style.Erased_Layer_Style, w: ^mln_wire.Writer) {
	mln_wire.by_key_write(&mln_style.shared_layer_type, style^, w)
}

// A strong reference to the style data read.
@(private = "package")
shared_layer_by_key_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	^mln_style.Erased_Layer_Style {
	return mln_wire.by_key_read(&mln_style.shared_layer_type, r)
}

// The wire encoding of a value, over this package's `wire_write` group:
// mln_wire's own group can't reach this package's impls. Free it with
// `delete`.
wire_bytes :: proc(t: ^testing.T, value: ^$T, loc := #caller_location) -> []u8 {
	w := mln_wire.writer_make()
	wire_write(value, &w)
	bytes_, err := mln_wire.writer_finish(w)
	if message, failed := err.?; failed {
		testing.fail_now(t, message, loc)
	}
	return bytes_[:]
}

// `mln_wire.from_slice_in` over this package's `wire_read` group. Free `value`
// whatever `err` is.
from_slice_in :: proc($T: typeid, bytes_: []u8, context_: mln_wire.Context) -> (value: T, err: mln_wire.Error) {
	r := mln_wire.Reader {
		bytes    = bytes_,
		context_ = context_,
	}
	read, ok := wire_read(T, &r)
	if !ok {
		return {}, mln_wire.reader_error(&r)
	}
	return read, "bytes after the end" if len(r.bytes) != 0 else ""
}

// The built-in types' style registry, a new strong reference; release it with
// `support.arc_release`.
style_registry :: proc() -> ^mln_style.Style_Registry {
	built := mln_builtins.registry()
	defer support.arc_release(built)
	return support.arc_clone(built.style)
}

// What a layer serializes to, as text. Returns memory from `allocator`.
debug_text :: proc(serialized: ^mln_style.Feature_Value, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	mln_style.feature_value_debug_format(&b, serialized)
	return strings.to_string(b)
}

// The `debug_text` of `layer.serialize()`, in temp memory.
serialized_text :: proc(layer: ^mln_style.Layer) -> string {
	serialized := mln_style.layer_serialize(layer)
	defer mln_style.feature_value_destroy(&serialized)
	return debug_text(&serialized, context.temp_allocator)
}

// Frees each string, then the array.
strings_destroy :: proc(list: ^[dynamic]string) {
	for text in list {
		delete(text)
	}
	delete(list^)
	list^ = nil
}

// The style of every test of the suites. Free it with `strings_destroy`.
every_style :: proc(t: ^testing.T, loc := #caller_location) -> [dynamic]string {
	package_ := render_test.package_dir(testkit.crate_file("tools/render-test", ""), context.temp_allocator)
	manifest_ := support.path_join(package_, "manifests/linux-wgpu.json", context.temp_allocator)
	tests, err := render_test.load(manifest_)
	if message, failed := err.?; failed {
		testing.fail_now(t, message, loc)
	}
	defer {
		support.destroy_list(&tests, render_test.test_case_destroy)
	}
	styles := make([dynamic]string, 0, len(tests))
	for test in tests {
		append(&styles, support.path_join(test.dir, "style.json"))
	}
	return styles
}

// A layer of `every_layer`, with its style's path.
Style_Layer :: struct {
	path:  string, // Owned.
	layer: mln_style.Layer, // Owned.
}

// Frees each layer and its path, then the array.
every_layer_destroy :: proc(layers: ^[dynamic]Style_Layer) {
	for &layer in layers {
		delete(layer.path)
		mln_style.layer_destroy(&layer.layer)
	}
	delete(layers^)
	layers^ = nil
}

// The layers of every style, with their style's path. Layers that don't parse in
// the first place (tests of invalid styles) are left out. Free it with
// `every_layer_destroy`.
every_layer :: proc(
	t: ^testing.T,
	registry: ^mln_style.Style_Registry,
	loc := #caller_location,
) -> [dynamic]Style_Layer {
	layers := make([dynamic]Style_Layer)
	styles := every_style(t, loc)
	defer strings_destroy(&styles)
	for path in styles {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		text, read_err := os.read_entire_file(path, context.allocator)
		if read_err != nil {
			testing.fail_now(t, fmt.tprintf("could not read %s: %s", path, os.error_string(read_err)), loc)
		}
		defer delete(text)
		if invalid, valid := support.utf8_validate(text); !valid {
			message := strings.builder_make(context.temp_allocator)
			support.utf8_error_format(&message, invalid)
			testing.fail_now(t, fmt.tprintf("%s: %s", path, strings.to_string(message)), loc)
		}
		style, parse_err := serde_json.from_str(string(text))
		defer serde_json.value_destroy(&style)
		if parse_err != nil do continue
		style_layers := serde_json.value_index(style, "layers").(serde_json.Array) or_continue
		for &json in style_layers {
			error: mln_style.Convertible_Error
			defer mln_style.convertible_error_destroy(&error)
			convertible := mln_style.convertible_from_t(&json)
			if layer, ok := mln_style.convert_layer(registry, &convertible, &error); ok {
				append(&layers, Style_Layer{strings.clone(path), layer})
			}
		}
	}
	if len(layers) <= 1000 {
		testing.fail_now(t, fmt.tprintf("only %d layers found", len(layers)), loc)
	}
	return layers
}

@(test)
layer_round_trip__every_layer_crosses :: proc(t: ^testing.T) {
	testkit.begin(t)
	registry := style_registry()
	defer support.arc_release(registry)
	layers := every_layer(t, registry)
	defer every_layer_destroy(&layers)
	failures := make([dynamic]string)
	defer strings_destroy(&failures)
	for &entry in layers {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		path, layer := entry.path, &entry.layer
		crossing := Crossing{mln_style.erased_layer_style_retain(layer.style)}
		defer crossing_destroy(&crossing)
		encoded := wire_bytes(t, &crossing)
		defer delete(encoded, context.allocator)
		parts := mln_style.style_registry_parts(registry)
		decoded, err := from_slice_in(Crossing, encoded, parts[:])
		defer crossing_destroy(&decoded)
		if err == "" {
			again := wire_bytes(t, &decoded)
			defer delete(again, context.allocator)
			if !slice.equal(again, encoded) {
				append(&failures, fmt.aprintf("%s: crosses as another layer\n  %s", path, serialized_text(layer)))
			}
		} else {
			message := strings.builder_make(context.temp_allocator)
			mln_wire.error_format(&message, err)
			append(&failures, fmt.aprintf("%s: %s\n  %s", path, strings.to_string(message), serialized_text(layer)))
		}
	}
	if len(failures) != 0 {
		all := strings.join(failures[:], "\n", context.temp_allocator)
		testing.expectf(t, false, "%d of %d layers don't cross:\n%s", len(failures), len(layers), all)
	}
}

@(test)
layer_round_trip__every_layer_reparses :: proc(t: ^testing.T) {
	testkit.begin(t)
	registry := style_registry()
	defer support.arc_release(registry)
	layers := every_layer(t, registry)
	defer every_layer_destroy(&layers)
	failures := make([dynamic]string)
	defer strings_destroy(&failures)
	for &entry in layers {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		path, layer := entry.path, &entry.layer
		serialized := mln_style.layer_serialize(layer)
		defer mln_style.feature_value_destroy(&serialized)
		text := debug_text(&serialized, context.temp_allocator)
		error: mln_style.Convertible_Error
		defer mln_style.convertible_error_destroy(&error)
		convertible := mln_style.convertible_from_t(&serialized)
		reparsed, ok := mln_style.convert_layer(registry, &convertible, &error)
		defer mln_style.layer_destroy(&reparsed)
		if ok {
			// Compared as text, so that NaN equals itself.
			again := serialized_text(&reparsed)
			if again != text {
				append(&failures, fmt.aprintf("%s: parses back as another layer\n  %s\n  %s", path, text, again))
			}
		} else {
			append(&failures, fmt.aprintf("%s: %s\n  %s", path, error.message, text))
		}
	}
	if len(failures) != 0 {
		all := strings.join(failures[:], "\n", context.temp_allocator)
		testing.expectf(t, false, "%d of %d layers don't parse back:\n%s", len(failures), len(layers), all)
	}
}

// The FNV-1a of `item`'s length, as a little-endian `u64`, and its bytes, from
// `basis`: the oracle's (testdata/README.md).
fnv_item :: proc(basis: u64, item: []u8) -> u64 {
	PRIME :: 0x100_0000_01b3
	fnv := basis
	length := u64(len(item))
	for i in uint(0) ..< 8 {
		fnv = (fnv ~ ((length >> (8 * i)) & 0xff)) * PRIME
	}
	for b in item {
		fnv = (fnv ~ u64(b)) * PRIME
	}
	return fnv
}

// Every layer that the oracle parses parses here, encodes to its bytes and
// serializes to its value (testdata/layers.tsv). The two tests above hold for
// whatever parses, so they miss a layer that doesn't, or that parses as
// another.
@(test)
port__layer_round_trip__layers_encode_and_serialize_as_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	Style :: struct {
		count:      int,
		bytes_hash: u64,
		text_hash:  u64,
	}
	BASIS :: 0xcbf2_9ce4_8422_2325

	registry := style_registry()
	defer support.arc_release(registry)
	layers := every_layer(t, registry)
	defer every_layer_destroy(&layers)
	styles := make(map[string]Style)
	defer delete(styles)
	for &entry in layers {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		style, seen := styles[entry.path]
		if !seen {
			style = {0, BASIS, BASIS}
		}
		crossing := Crossing{mln_style.erased_layer_style_retain(entry.layer.style)}
		defer crossing_destroy(&crossing)
		encoded := wire_bytes(t, &crossing)
		defer delete(encoded, context.allocator)
		style.count += 1
		style.bytes_hash = fnv_item(style.bytes_hash, encoded)
		style.text_hash = fnv_item(style.text_hash, transmute([]u8)serialized_text(&entry.layer))
		styles[entry.path] = style
	}

	golden, read_err := os.read_entire_file(testkit.package_file("testdata/layers.tsv"), context.allocator)
	defer delete(golden)
	if read_err != nil {
		testing.fail_now(t, fmt.tprintf("could not read the golden: %s", os.error_string(read_err)))
	}
	paths := every_style(t)
	defer strings_destroy(&paths)
	by_name := make(map[string]string) // The path of each style, by its path in the package.
	defer delete(by_name)
	for path in paths {
		by_name[path[strings.last_index(path, "/testdata/") + 1:]] = path
	}
	compared, total := 0, 0
	rest := string(golden)
	for line in strings.split_lines_iterator(&rest) {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		columns := strings.split(line, "\t", context.temp_allocator)
		if !testing.expect_value(t, len(columns), 4) do return
		path, found := by_name[columns[0]]
		testing.expectf(t, found, "%s is not a test's style", columns[0])
		style, seen := styles[path]
		if !seen {
			style = {0, BASIS, BASIS}
		}
		// Styles whose layers hold 0/0: the NaN that x86 makes of it has its sign bit set, the
		// golden's doesn't.
		holds_nan :=
			strings.has_suffix(columns[0], "/text-size/nan/style.json") ||
			strings.has_suffix(columns[0], "/polygon-radius-not-a-number/style.json")
		if ODIN_ARCH == .amd64 && holds_nan {
			log.infof("skipping the hash of the bytes of %s: they hold a NaN", columns[0])
			style.bytes_hash, _ = strconv.parse_u64_of_base(columns[2], 16)
		}
		actual := fmt.tprintf("%s\t%d\t%016x\t%016x", columns[0], style.count, style.bytes_hash, style.text_hash)
		testing.expectf(t, line == actual, "here %s, in Rust %s", actual, line)
		compared += 1
		total += style.count
	}
	testing.expect(t, compared > 0)
	testing.expect_value(t, total, len(layers))
}
