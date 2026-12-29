#+test
#+private file
package mln_tools_c_abi_gen

import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

// The generator allocates without freeing, as a process that exits does; each
// test gives it an arena (`context.allocator = virtual.arena_allocator(&arena)`)
// that the test destroys.

record :: proc(name: string, is_union: bool, fields: ..Field) -> Record {
	r := Record {
		name     = name,
		is_union = is_union,
		fields   = make([dynamic]Field),
	}
	append(&r.fields, ..fields)
	return r
}

enum_of :: proc(name, base: string, consts: ..Enum_Const) -> Enum {
	e := Enum {
		name   = name,
		base   = base,
		consts = make([dynamic]Enum_Const),
	}
	append(&e.consts, ..consts)
	return e
}

@(test)
tests__generates_versioned_impls_only_for_leading_u32_size_structs :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	abi := abi_make()
	append(
		&abi.records,
		record("mln_b", false, {name = "size", ctype = "uint32_t"}, {name = "value", ctype = "uint64_t"}),
	)
	append(&abi.records, record("mln_a", false, {name = "size", ctype = "uint32_t"}))
	append(
		&abi.records,
		record("mln_buffer_view", false, {name = "data", ctype = "const void *"}, {name = "size", ctype = "size_t"}),
	)
	append(&abi.records, record("mln_wrong_type", false, {name = "size", ctype = "uint64_t"}))
	append(&abi.records, record("mln_not_a_struct", true, {name = "size", ctype = "uint32_t"}))
	b := strings.builder_make()
	versioned, _ := write_known(&b, &abi)
	generated := strings.to_string(b)

	testing.expect_value(t, versioned, 2)
	testing.expect(
		t,
		strings.contains(generated, "mln_a_name :: proc \"contextless\" ($T: typeid) -> string where T == mln_a {"),
	)
	testing.expect(
		t,
		strings.contains(generated, "mln_b_name :: proc \"contextless\" ($T: typeid) -> string where T == mln_b {"),
	)
	testing.expect(t, strings.index(generated, "mln_a_name") < strings.index(generated, "mln_b_name"))
	testing.expect(t, !strings.contains(generated, "mln_buffer_view"))
	testing.expect(t, !strings.contains(generated, "mln_wrong_type"))
	testing.expect(t, !strings.contains(generated, "mln_not_a_struct"))
}

@(test)
tests__generates_known_masks_for_bitmask_enums_only :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	abi := abi_make()
	append(
		&abi.enums,
		enum_of("mln_opt_field", "uint32_t", {name = "MLN_OPT_A", value = 1}, {name = "MLN_OPT_B", value = 2}),
	)
	append(&abi.typedefs, Typedef{name = "mln_opt_fields", qual = "uint32_t"})
	append(&abi.enums, enum_of("mln_wide_flag", "uint64_t", {name = "MLN_WIDE_A", value = 1}))
	append(&abi.typedefs, Typedef{name = "mln_wide_flags", qual = "uint64_t"})
	append(&abi.enums, enum_of("mln_plain", "uint32_t", {name = "MLN_PLAIN_A", value = 0}))
	testing.expect_value(t, classify(&abi), nil)
	b := strings.builder_make()
	_, masks := write_known(&b, &abi)
	generated := strings.to_string(b)

	testing.expect_value(t, masks, 2)
	testing.expect(t, strings.contains(generated, "KNOWN_OPT_FIELDS :: mln_opt_fields{.A, .B}\n"))
	testing.expect(t, strings.contains(generated, "KNOWN_WIDE_FLAGS :: mln_wide_flags{.A}\n"))
	testing.expect(t, !strings.contains(generated, "PLAIN"))
}

@(test)
tests__scans_only_host_headers_excluding_plugin_abi :: proc(t: ^testing.T) {
	testkit.begin(t)
	include_dir := testkit.crate_file("ffi/c", "include")
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	found, err := host_headers(include_dir)
	testing.expect_value(t, err, nil)
	has :: proc(found: []string, name: string) -> bool {
		for h in found {
			if h == name do return true
		}
		return false
	}
	contains :: proc(found: []string, part: string) -> bool {
		for h in found {
			if strings.contains(h, part) do return true
		}
		return false
	}
	testing.expect(t, has(found, "maplibre_native_c.h"))
	testing.expect(t, has(found, "maplibre_native_c/registry.h"))
	testing.expect(t, has(found, "maplibre_native_c/plugin_source.h"))
	testing.expect(t, !contains(found, "maplibre_plugin_abi.h"))
	testing.expect(t, !contains(found, "plugin_layer.h"))
	testing.expect(t, !contains(found, "plugin_expression.h"))
	testing.expect(t, !contains(found, "plugin_projection.h"))
	// The header that the umbrella header leaves out.
	testing.expect(t, has(found, "maplibre_native_c/binding_support.h"))
}

@(test)
port__c_abi_gen__maps_c_types_to_odin :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	abi := abi_make()
	cases := [?][2]string {
		{"const void *", "rawptr"},
		{"void *const *", "^rawptr"},
		{"const mln_lat_lng *", "^mln_lat_lng"},
		{"char[4096]", "[4096]u8"},
		{"double[4][2]", "[4][2]f64"},
		{"size_t", "uint"},
		{"struct mln_x", "mln_x"},
		{"void (*)(void *)", "proc \"c\" (rawptr)"},
		{"void (*)(void)", "proc \"c\" ()"},
		{
			"mln_status (*)(void *, mln_buffer_view, mln_status (*)(int, bool))",
			"proc \"c\" (rawptr, mln_buffer_view, proc \"c\" (i32, bool) -> mln_status) -> mln_status",
		},
	}
	for c in cases {
		got, err := odin_type(&abi, c[0], "test")
		testing.expectf(t, err == nil && got == c[1], "%s: got %q (%v), expected %q", c[0], got, err, c[1])
	}
	_, unknown := odin_type(&abi, "long double", "test")
	testing.expect(t, unknown != nil)

	abi.bitmask_enums["mln_flag"] = "mln_flags"
	_, direct := odin_type(&abi, "mln_flag", "test")
	testing.expect(t, direct != nil)
}

@(test)
port__c_abi_gen__reads_the_macros_the_headers_use :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	abi := abi_make()
	text := `#define MLN_API __attribute__((visibility("default")))
#define MLN_BINDING(contract) __attribute__((annotate("mln:" contract)))
#define MLN_PLUGIN_ENTRY_TYPES_DEFINED
#define MLN_C_VERSION 0u
#define MLN_CAP 4096u
#define MLN_PACED UINT64_C(0xFFFFFFFFFFFFFFFE)
#define MLN_STILL UINT64_MAX
#define MLN_NULL ((uint64_t)0)
#define MLN_GROUP 0ull
#define MLN_SYMBOL "mln_plugin_entry"
#define OTHER 1
`
	testing.expect_value(t, collect_macros(&abi, text), nil)
	testing.expect_value(t, len(abi.macros), 7)
	expect_macro :: proc(
		t: ^testing.T,
		abi: ^Abi,
		name: string,
		kind: Macro_Kind,
		value: u64,
		text := "",
		loc := #caller_location,
	) {
		for m in abi.macros {
			if m.name == name {
				testing.expect_value(t, m.kind, kind, loc)
				testing.expect_value(t, m.value, value, loc)
				testing.expect_value(t, m.text, text, loc)
				return
			}
		}
		testing.expectf(t, false, "no macro %s", name, loc = loc)
	}
	expect_macro(t, &abi, "MLN_C_VERSION", .Int, 0)
	expect_macro(t, &abi, "MLN_CAP", .Int, 4096)
	expect_macro(t, &abi, "MLN_PACED", .U64, 0xFFFF_FFFF_FFFF_FFFE)
	expect_macro(t, &abi, "MLN_STILL", .U64, max(u64))
	expect_macro(t, &abi, "MLN_NULL", .U64, 0)
	expect_macro(t, &abi, "MLN_GROUP", .U64, 0)
	expect_macro(t, &abi, "MLN_SYMBOL", .String, 0, "mln_plugin_entry")
	testing.expect(t, collect_macros(&abi, "#define MLN_ODD (1 << 3)\n") != nil)
}

@(test)
port__c_abi_gen__finds_hand_written_definitions :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	abi := abi_make()
	for name in ([]string{"mln_a", "mln_b", "mln_c"}) {
		append(&abi.functions, Function{name = name, ret = "mln_status", params = make([dynamic]Field)})
	}
	write :: proc(t: ^testing.T, dir, name, text: string) {
		testing.expect_value(t, os.write_entire_file(join(dir, name), text), nil)
	}
	write(t, dir, "a.odin", "package p\n\nmln_a :: proc() -> Error {\n\treturn nil\n}\n")
	write(
		t,
		dir,
		"b.odin",
		"package p\n\nwhen ODIN_OS == .Darwin {\n\tmln_b :: proc() -> Error {\n\t\treturn nil\n\t}\n} else {\n\tmln_b :: proc() -> Error {\n\t\treturn nil\n\t}\n}\n",
	)
	// Generated files never count.
	write(t, dir, "stubs_generated.odin", "package p\n\nmln_c :: proc() -> Error {\n\treturn nil\n}\n")
	defined, err := defined_functions(dir, &abi)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(defined), 2)
	testing.expect_value(t, defined["mln_a"], "a.odin")
	testing.expect_value(t, defined["mln_b"], "b.odin")

	// A proc named like a C function that no header declares.
	write(t, dir, "z.odin", "package p\n\nmln_z :: proc() -> Error {\n\treturn nil\n}\n")
	_, undeclared := defined_functions(dir, &abi)
	message, failed := undeclared.?
	testing.expect(t, failed && strings.contains(message, "mln_z"))
}

@(test)
port__c_abi_gen__reserves_import_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	reserved := reserved_names(FFI_C_IMPORT_ALIASES)
	// base:, core: and vendor: packages.
	testing.expect(t, "runtime" in reserved)
	testing.expect(t, "fmt" in reserved)
	testing.expect(t, "json" in reserved)
	testing.expect(t, "queue" in reserved)
	// One that no package imports is free.
	testing.expect(t, "image" not_in reserved)
	testing.expect(t, "Metal" not_in reserved)
	// The fixed names and ffi/c's import aliases.
	testing.expect(t, "MTL" in reserved)
	testing.expect(t, "support" in reserved)
	testing.expect(t, "testkit" in reserved)
	testing.expect(t, "mln_runtime" in reserved)
	testing.expect(t, "mln_engine" in reserved)
	testing.expect(t, "mln_status" not_in reserved)
	testing.expect(t, "container" not_in reserved)

	plugin := reserved_names(PLUGIN_ABI_IMPORT_ALIASES)
	testing.expect(t, "mln_wire" in plugin)
	testing.expect(t, "mln_runtime" not_in plugin)
}

@(test)
port__c_abi_gen__reserved_names_take_a_trailing_underscore :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	abi := abi_make()
	abi.reserved["mln_runtime"] = true
	abi.reserved["image"] = true
	append(&abi.typedefs, Typedef{name = "mln_runtime", qual = "uint64_t"})
	append(
		&abi.records,
		record(
			"mln_holder",
			false,
			{name = "runtime", ctype = "mln_runtime"},
			{name = "image", ctype = "const mln_runtime *"},
			{name = "map", ctype = "uint32_t"},
		),
	)
	append(&abi.functions, Function{name = "mln_use", ret = "mln_status", params = make([dynamic]Field)})
	append(
		&abi.functions[0].params,
		Field{name = "image", ctype = "mln_runtime"},
		Field{name = "map", ctype = "uint32_t"},
		Field{name = "out_diagnostic", ctype = "mln_diagnostic *"},
	)

	testing.expect_value(t, ident(&abi, "mln_runtime"), "mln_runtime_")
	testing.expect_value(t, ident(&abi, "image"), "image_")
	testing.expect_value(t, ident(&abi, "context"), "context_")
	testing.expect_value(t, ident(&abi, "mln_status"), "mln_status")
	pointer, err := odin_type(&abi, "const mln_runtime *", "test")
	testing.expect_value(t, err, nil)
	testing.expect_value(t, pointer, "^mln_runtime_")

	types := strings.builder_make()
	testing.expect_value(t, write_types(&types, &abi), nil)
	generated := strings.to_string(types)
	testing.expect(t, strings.contains(generated, "\nmln_runtime_ :: distinct u64\n"))
	// A field keeps a reserved import name, and renames a keyword.
	testing.expect(t, strings.contains(generated, "\truntime: mln_runtime_,\n"))
	testing.expect(t, strings.contains(generated, "\timage: ^mln_runtime_,\n"))
	testing.expect(t, strings.contains(generated, "\tmap_: u32 `c:\"map\"`,\n"))

	exports, stubs, list: strings.Builder
	stub_count, exports_err := write_exports(&exports, &stubs, &list, &abi, {})
	testing.expect_value(t, exports_err, nil)
	testing.expect_value(t, stub_count, 1)
	shims := strings.to_string(exports)
	testing.expect(
		t,
		strings.contains(
			shims,
			"_export_mln_use :: proc \"c\" (image_: mln_runtime_, map_: u32, out_diagnostic: ^mln_diagnostic) -> mln_status {\n",
		),
	)
	testing.expect(t, strings.contains(shims, "\treturn finish(out_diagnostic, mln_use(image_, map_))\n"))
	testing.expect(
		t,
		strings.contains(strings.to_string(stubs), "mln_use :: proc(image_: mln_runtime_, map_: u32) -> Error {\n"),
	)
	testing.expect_value(t, strings.to_string(list), "_mln_use\n")
}

@(test)
port__c_abi_gen__drops_only_a_trailing_out_diagnostic :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	abi := abi_make()
	append(&abi.functions, Function{name = "mln_early", ret = "mln_status", params = make([dynamic]Field)})
	append(
		&abi.functions[0].params,
		Field{name = "out_diagnostic", ctype = "mln_diagnostic *"},
		Field{name = "value", ctype = "uint32_t"},
	)
	exports, stubs, list: strings.Builder
	_, err := write_exports(&exports, &stubs, &list, &abi, {})
	message, failed := err.?
	testing.expect(t, failed && strings.contains(message, "mln_early"))
}

// Also when the refusal keeps the call from its proc.
@(test)
port__c_abi_gen__a_refused_call_ends_the_handle_it_takes :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	abi := abi_make()
	append(&abi.typedefs, Typedef{name = "mln_resource_request", qual = "uint64_t"})
	append(
		&abi.functions,
		Function{name = "mln_resource_request_complete", ret = "mln_status", params = make([dynamic]Field)},
	)
	append(
		&abi.functions[0].params,
		Field{name = "handle", ctype = "mln_resource_request"},
		Field{name = "out_diagnostic", ctype = "mln_diagnostic *"},
	)
	exports, stubs, list: strings.Builder
	_, err := write_exports(&exports, &stubs, &list, &abi, {})
	testing.expect_value(t, err, nil)
	testing.expect(
		t,
		strings.contains(
			strings.to_string(exports),
			"\tif err := refusal(); err != nil {\n\t\tstatus := finish(out_diagnostic, err)\n\t\t_ = resources_dispose(handle)\n\t\treturn status\n\t}\n\treturn finish(out_diagnostic, mln_resource_request_complete(handle))\n",
		),
	)
}
