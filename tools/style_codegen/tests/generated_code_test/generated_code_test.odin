#+test
#+private file
// Fails when the checked-in generated style code (`style`) differs from
// what the generator writes for the style spec in v8.json.
package mln_tools_style_codegen_tests_generated_code_test

import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
import style_codegen "mln:tools/style_codegen"

// Returns temp memory.
spec_path :: proc() -> string {
	return testkit.crate_file("tools/style-codegen", "v8.json")
}

@(test)
generated_code_is_up_to_date :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	spec_path_ := spec_path()
	spec, read_err := os.read_entire_file(spec_path_, context.allocator)
	if !testing.expectf(t, read_err == nil, "%s: %s", spec_path_, os.error_string(read_err)) {
		return
	}
	root, _ := os.join_path({testkit.repo_root(), "style"}, context.temp_allocator)
	stale, err := style_codegen.check(string(spec), root)
	if !testing.expectf(t, err == nil, "generator: %s", err.? or_else "") {
		return
	}
	testing.expectf(
		t,
		len(stale) == 0,
		"generated style code is out of date: %v\nRegenerate it with `mise run gen`.",
		stale,
	)
}

@(test)
the_generator_writes_each_layer_type_s_sets_and_the_table_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	spec, read_err := os.read_entire_file(spec_path(), context.allocator)
	if !testing.expect_value(t, read_err, nil) {
		return
	}

	files, err := style_codegen.generate(string(spec))
	if !testing.expect_value(t, err, nil) {
		return
	}

	paths := make([dynamic]string, 0, len(files), context.temp_allocator)
	for file in files {
		append(&paths, file.path)
	}
	support.sort_unstable(paths[:])
	want := [?]string {
		"layers_background_layer_properties_generated.odin",
		"layers_circle_layer_properties_generated.odin",
		"layers_color_relief_layer_properties_generated.odin",
		"layers_fill_extrusion_layer_properties_generated.odin",
		"layers_fill_layer_properties_generated.odin",
		"layers_heatmap_layer_properties_generated.odin",
		"layers_hillshade_layer_properties_generated.odin",
		"layers_line_layer_properties_generated.odin",
		"layers_raster_layer_properties_generated.odin",
		"layers_spec_table_test_generated.odin",
		"layers_symbol_layer_properties_generated.odin",
	}
	testing.expectf(t, slice.equal(paths[:], want[:]), "expected %v, got %v", want, paths)
}

// The arms of `check` that a clean tree never takes. Each file is fresh, stale
// once its content differs, and stale when it is missing.
@(test)
port__generated_code_test__check_names_the_changed_and_the_missing_files :: proc(t: ^testing.T) {
	testkit.begin(t)
	root := testkit.temp_dir(t)
	context.allocator = context.temp_allocator
	spec, read_err := os.read_entire_file(spec_path(), context.allocator)
	if !testing.expect_value(t, read_err, nil) {
		return
	}
	files, err := style_codegen.generate(string(spec))
	if !testing.expect_value(t, err, nil) || !testing.expect(t, len(files) > 2) {
		return
	}

	for file in files {
		write_generated(t, root, file.path, file.content)
	}
	expect_stale(t, string(spec), root, {})

	missing, changed := files[0], files[len(files) - 1]
	remove_err := os.remove(generated_path(root, missing.path))
	testing.expect_value(t, remove_err, nil)
	// The same length, so that only the content tells them apart.
	content := strings.concatenate({changed.content[:len(changed.content) - 1], " "}, context.temp_allocator)
	write_generated(t, root, changed.path, content)
	expect_stale(t, string(spec), root, {missing.path, changed.path})
}

// Returns temp memory.
generated_path :: proc(root, path: string) -> string {
	joined, _ := os.join_path({root, path}, context.temp_allocator)
	return joined
}

write_generated :: proc(t: ^testing.T, root, path, content: string) {
	err := os.write_entire_file(generated_path(root, path), content)
	testing.expectf(t, err == nil, "%s: %s", path, os.error_string(err))
}

// Expects `check` to name `want`, in the generator's order.
expect_stale :: proc(t: ^testing.T, spec, root: string, want: []string, loc := #caller_location) {
	stale, err := style_codegen.check(spec, root)
	testing.expect_value(t, err, nil, loc = loc)
	testing.expectf(t, slice.equal(stale, want), "expected %v, got %v", want, stale, loc = loc)
}
