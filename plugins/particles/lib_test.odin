#+test
#+private file
package mln_plugins_particles

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

expect_registered :: proc(t: ^testing.T, builder: ^mln_engine.Registry_Builder) {
	if err := register(&builder.plugin_registrar); err != nil {
		text := strings.builder_make(context.temp_allocator)
		mln_plugin.error_format(&text, err)
		testing.fail_now(t, fmt.tprintf("register: %s", strings.to_string(text)))
	}
}

@(test)
tests__register_adds_particle_overlay_layer_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	expect_registered(t, &builder)
	testing.expect(t, mln_engine.registry_builder_has_layer_type(&builder, LAYER_TYPE))
	testing.expect(t, register(&builder.plugin_registrar) != nil, "duplicate registration must fail")
	registry := mln_engine.registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	layer_type := mln_engine.registry_layer_type(registry, LAYER_TYPE)
	defer mln_engine.erased_layer_type_release(layer_type)
	testing.expect(t, layer_type != nil)
}

@(test)
tests__overlay_idle_and_repaint_contract :: proc(t: ^testing.T) {
	testkit.begin(t)

	// What the cases check: the layer's paint, the zoom and the clock, and what
	// it evaluates to.
	Eval_Case :: struct {
		label:    string,
		paint:    string,
		zoom:     f64,
		clock:    Maybe(time.Tick),
		passes:   mln_engine.Passes,
		repaints: bool,
	}

	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	if err := mln_builtins.register_builtins(&builder); err != nil {
		text := strings.builder_make(context.temp_allocator)
		mln_style.register_error_format(&text, err)
		testing.fail_now(t, fmt.tprintf("builtins: %s", strings.to_string(text)))
	}
	expect_registered(t, &builder)
	registry := mln_engine.registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	layer_type := mln_engine.registry_layer_type(registry, LAYER_TYPE)
	defer mln_engine.erased_layer_type_release(layer_type)
	if !testing.expect(t, layer_type != nil, "particle overlay registered") do return
	now := mln_style.clock_now(nil)

	translucent := mln_engine.Passes{.Translucent}
	cases := [?]Eval_Case {
		{"active animated", "{}", 10.0, now, translucent, true},
		{"static clock", "{}", 10.0, nil, translucent, false},
		{"frozen at zero", `{"particle-time": 0}`, 10.0, now, translucent, false},
		{"frozen positive", `{"particle-time": 3.5}`, 10.0, now, translucent, false},
		{
			"motionless",
			`{"particle-speed": 0, "particle-turbulence": 0, "particle-spin": 0}`,
			10.0,
			now,
			translucent,
			false,
		},
		{"turbulence only", `{"particle-speed": 0, "particle-turbulence": 12}`, 10.0, now, translucent, true},
		{"spin only", `{"particle-speed": 0, "particle-spin": 45}`, 10.0, now, translucent, true},
		{"zero opacity", `{"particle-opacity": 0}`, 10.0, now, {}, false},
		{"zero density", `{"particle-density": 0}`, 10.0, now, {}, false},
		{"zero size", `{"particle-size": 0}`, 10.0, now, {}, false},
		{"transparent color", `{"particle-color": "rgba(255, 255, 255, 0)"}`, 10.0, now, {}, false},
		{
			"zoom-interpolated density off at z4",
			`{"particle-density": ["interpolate", ["linear"], ["zoom"], 4, 0, 8, 4]}`,
			4.0,
			now,
			{},
			false,
		},
		{
			"zoom-interpolated density on at z6",
			`{"particle-density": ["interpolate", ["linear"], ["zoom"], 4, 0, 8, 4]}`,
			6.0,
			now,
			translucent,
			true,
		},
		{
			"zoom-interpolated size off at z4",
			`{"particle-size": ["interpolate", ["linear"], ["zoom"], 4, 0, 8, 6]}`,
			4.0,
			now,
			{},
			false,
		},
		{
			"zoom-interpolated size on at z6",
			`{"particle-size": ["interpolate", ["linear"], ["zoom"], 4, 0, 8, 6]}`,
			6.0,
			now,
			translucent,
			true,
		},
	}

	for case_ in cases {
		label, paint_json, zoom, clock := case_.label, case_.paint, case_.zoom, case_.clock
		expected_passes, expected_repaint := case_.passes, case_.repaints

		style_json := strings.concatenate(
			{
				`{"version": 8, "sources": {}, "layers": [{"id": "fx", "type": "`,
				LAYER_TYPE,
				`", "paint": `,
				paint_json,
				`}]}`,
			},
			context.temp_allocator,
		)
		style, style_err := mln_style.style_from_json(registry.style, style_json)
		defer mln_style.style_destroy(&style)
		if style_err != nil {
			text := strings.builder_make(context.temp_allocator)
			mln_style.error_format(&text, style_err)
			testing.fail_now(t, fmt.tprintf("%s: %s", label, strings.to_string(text)))
		}
		layer := mln_style.style_layer(&style, "fx")
		if !testing.expect(t, layer != nil, "fx layer") do return
		render_layer := mln_engine.erased_layer_type_create_render_layer(layer_type, layer.style)
		if !testing.expect(t, render_layer != nil, "render layer") do return
		defer mln_engine.render_layer_destroy(render_layer)
		params := mln_style.property_evaluation_parameters_make(zoom)
		defer mln_style.property_evaluation_parameters_destroy(&params)
		params.now = clock
		mln_engine.render_layer_evaluate(render_layer, &params)
		passes := mln_engine.render_layer_base(render_layer).passes
		_, repaint := mln_engine.render_layer_repaint(render_layer).(mln_engine.Repaint_Now)

		testing.expectf(
			t,
			passes == expected_passes,
			"%s: passes mismatch: %v, want %v",
			label,
			passes,
			expected_passes,
		)
		testing.expectf(
			t,
			repaint == expected_repaint,
			"%s: needs_repaint mismatch: %v, want %v",
			label,
			repaint,
			expected_repaint,
		)
	}
}
