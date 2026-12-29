#+test
#+private file
package mln_ffi_c

import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

@(test)
registry__tests__builder_lifecycle_and_error_atomicity :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := mln_registry_builder(NULL)
	// Null out-handle rejected.
	testing.expect_value(t, _export_mln_registry_builder_create(true, nil, nil), mln_status.INVALID_ARGUMENT)

	// Create builder.
	testing.expect_value(t, _export_mln_registry_builder_create(true, &builder, nil), mln_status.OK)
	testing.expect(t, builder != NULL)

	// Non-null initial out-handle rejected.
	already_set := builder
	testing.expect_value(t, _export_mln_registry_builder_create(true, &already_set, nil), mln_status.INVALID_ARGUMENT)

	// Built-ins include strictly the enabled MapLibre Style Spec layer and source types.
	{
		state, pending, err := builder_lock(builder)
		if !testing.expect(t, err == nil) {
			return
		}
		defer builder_unlock(state)
		testing.expect_value(t, mln_engine.registry_builder_has_layer_type(pending, "fill"), FEATURE_LAYER_FILL)
		testing.expect_value(t, mln_engine.registry_builder_has_layer_type(pending, "symbol"), FEATURE_LAYER_SYMBOL)
		testing.expect(
			t,
			!mln_engine.registry_builder_has_layer_type(pending, "org.maplibre.mlnrs.plugin.location-puck"),
		)
		testing.expect(t, mln_engine.registry_builder_has_source_type(pending, "vector"))
	}

	// Build with null out_registry fails and leaves builder intact.
	testing.expect_value(t, _export_mln_registry_builder_build(builder, nil, nil), mln_status.INVALID_ARGUMENT)

	// Subsequent build succeeds.
	reg := mln_registry(NULL)
	testing.expect_value(t, _export_mln_registry_builder_build(builder, &reg, nil), mln_status.OK)
	testing.expect(t, reg != NULL)

	// Builder stays in handle table after build(), returning INVALID_STATE on further operations.
	reg2 := mln_registry(NULL)
	testing.expect_value(t, _export_mln_registry_builder_build(builder, &reg2, nil), mln_status.INVALID_STATE)
	testing.expect_value(t, reg2, NULL)
	_, _, err := builder_lock(builder)
	testing.expect(t, err != nil)

	// Dispose of both handles; disposing again does nothing.
	tests_dispose(builder)
	tests_dispose(builder)
	tests_dispose(reg)
	tests_dispose(reg)
}

@(test)
registry__tests__a_builder_starts_with_the_built_ins_only_when_asked :: proc(t: ^testing.T) {
	testkit.begin(t)
	for include_builtins in ([2]bool{false, true}) {
		builder := mln_registry_builder(NULL)
		testing.expect_value(t, _export_mln_registry_builder_create(include_builtins, &builder, nil), mln_status.OK)
		state, pending, err := builder_lock(builder)
		if !testing.expect(t, err == nil) {
			return
		}
		testing.expect_value(
			t,
			mln_engine.registry_builder_has_layer_type(pending, "fill"),
			include_builtins && FEATURE_LAYER_FILL,
		)
		testing.expect_value(t, mln_engine.registry_builder_has_source_type(pending, "geojson"), include_builtins)
		builder_unlock(state)
		tests_dispose(builder)
	}
}

@(test)
registry__tests__experimental_style_is_local_to_the_built_registry :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := mln_registry_builder(NULL)
	reg := mln_registry(NULL)
	testing.expect_value(t, _export_mln_registry_builder_create(true, &builder, nil), mln_status.OK)
	testing.expect_value(t, _export_mln_registry_builder_enable_experimental_style(builder, nil), mln_status.OK)
	testing.expect_value(t, _export_mln_registry_builder_build(builder, &reg, nil), mln_status.OK)
	testing.expect_value(
		t,
		_export_mln_registry_builder_enable_experimental_style(builder, nil),
		mln_status.INVALID_STATE,
	)
	entry, err := registry_resolve(reg)
	if !testing.expect(t, err == nil) {
		return
	}
	defer support.arc_release(entry)
	testing.expect(t, entry.registry.style.parser.experimental_style)
	default_reg := registry()
	defer support.arc_release(default_reg)
	testing.expect(t, !default_reg.style.parser.experimental_style)
	tests_dispose(builder)
	tests_dispose(reg)
}

@(test)
registry__tests__default_registry_contains_style_spec_builtins_only :: proc(t: ^testing.T) {
	testkit.begin(t)
	default_reg := registry()
	defer support.arc_release(default_reg)
	fill := mln_style.style_registry_layer_type(default_reg.style, "fill")
	defer mln_style.erased_style_layer_type_release(fill)
	testing.expect_value(t, fill != nil, FEATURE_LAYER_FILL)
	puck := mln_style.style_registry_layer_type(default_reg.style, "org.maplibre.mlnrs.plugin.location-puck")
	defer mln_style.erased_style_layer_type_release(puck)
	testing.expect(t, puck == nil)
}

when !FEATURE_PLUGINS {
	@(test)
	registry__tests__load_plugin_returns_unsupported_without_plugins_feature :: proc(t: ^testing.T) {
		testkit.begin(t)
		builder := mln_registry_builder(NULL)
		testing.expect_value(t, _export_mln_registry_builder_create(false, &builder, nil), mln_status.OK)
		// A zeroed descriptor: the feature check runs before inspecting fields.
		module := mln_plugin_module{}
		testing.expect_value(
			t,
			_export_mln_registry_builder_load_plugin(builder, &module, nil),
			mln_status.UNSUPPORTED,
		)
		tests_dispose(builder)
	}
}

@(test)
registry__tests__runtime_create_accepts_custom_registry_and_survives_registry_disposal :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := mln_registry_builder(NULL)
	reg := mln_registry(NULL)
	testing.expect_value(t, _export_mln_registry_builder_create(true, &builder, nil), mln_status.OK)
	testing.expect_value(t, _export_mln_registry_builder_build(builder, &reg, nil), mln_status.OK)
	tests_dispose(builder)

	options := mln_runtime_options {
		size     = size_of(mln_runtime_options),
		registry = reg,
	}
	runtime_ := mln_runtime_(NULL)
	testing.expect_value(t, _export_mln_runtime_create(&options, &runtime_, nil), mln_status.OK)
	if !testing.expect(t, runtime_ != NULL) {
		return
	}

	// Disposing of the registry handle does not tear down the running runtime.
	tests_dispose(reg)

	// Creating another runtime with the released registry handle fails.
	runtime2 := mln_runtime_(NULL)
	testing.expect(t, _export_mln_runtime_create(&options, &runtime2, nil) != .OK)
	testing.expect_value(t, runtime2, NULL)

	release(runtime_)
}
