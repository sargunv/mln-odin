#+test
#+private file
package mln_ffi_plugin_c_tests_plugin_c

// End-to-end validation of raw backend GPU command lending (`draws_lend` +
// `Layer_Instance_Type.lend` + `After_Gpu`) built purely on the C Plugin ABI
// (`mln_plugin` + `libmaplibre_native_c`).

import "core:sync"
import "core:testing"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import "mln:support/testkit"

Lend_Event :: struct {
	at:          mln_plugin.Lend_At,
	width:       u32,
	height:      u32,
	layer_depth: Maybe(f64),
}

// What the plugin's callbacks did. The library can release them after the test
// has its result, so its memory is the process allocator's. Crosses threads.
Lend_Record :: struct {
	using arc:                support.Arc,
	backend_handles_valid:    bool, // atomic
	lend_after_gpu_runs:      int, // atomic
	lend_after_gpu_completed: bool, // atomic
	lend_after_gpu_dropped:   bool, // atomic
	drop_after_gpu_runs:      int, // atomic
	drop_after_gpu_completed: bool, // atomic
	drop_after_gpu_dropped:   bool, // atomic
	instance_dropped:         bool, // atomic
}

// Release the record with `support.arc_release`.
lend_record_create :: proc() -> ^Lend_Record {
	return support.arc_create(Lend_Record{backend_handles_valid = true}, support.process_allocator())
}

// A capture of an after-GPU callback, whose drop shows that the callback's
// captures are released: the instance's own callback when `of_instance`, else the one
// that `lend` pushes.
Callback_Destroy_Guard :: struct {
	record:      ^Lend_Record, // Strong.
	of_instance: bool,
}

callback_destroy_guard_destroy :: proc(self: ^Callback_Destroy_Guard) {
	if self.of_instance {
		sync.atomic_store_explicit(&self.record.drop_after_gpu_dropped, true, .Release)
	} else {
		sync.atomic_store_explicit(&self.record.lend_after_gpu_dropped, true, .Release)
	}
	support.arc_release(self.record)
	self^ = {}
}

// What an after-GPU callback captures.
After_Gpu_Captures :: struct {
	guard: Callback_Destroy_Guard,
	rec:   ^Lend_Record, // Strong.
}

after_gpu_captures_destroy :: proc(self: ^After_Gpu_Captures) {
	callback_destroy_guard_destroy(&self.guard)
	support.arc_release(self.rec)
	self^ = {}
}

Lend_Test_Plugin :: struct {
	record:   ^Lend_Record, // Strong.
	event_tx: support.Sender(Lend_Event), // Owned.
}

lend_test_plugin_destroy :: proc(plugin: ^Lend_Test_Plugin) {
	support.arc_release(plugin.record)
	support.sender_destroy(&plugin.event_tx)
	plugin^ = {}
}

Lend_Test_Instance :: struct {
	record:            ^Lend_Record, // Strong.
	event_tx:          support.Sender(Lend_Event), // Owned.
	after_gpu:         ^mln_plugin.After_Gpu, // Owned.
	scheduled_in_lend: bool,
}

lend_test_instance_destroy :: proc(instance: ^Lend_Test_Instance) {
	sync.atomic_store_explicit(&instance.record.instance_dropped, true, .Release)
	if after_gpu := instance.after_gpu; after_gpu != nil {
		defer mln_plugin.after_gpu_destroy(after_gpu)
		rec := support.arc_clone(instance.record)
		guard := Callback_Destroy_Guard{support.arc_clone(instance.record), true}
		err := mln_plugin.after_gpu_push(
			after_gpu,
			support.task_make(After_Gpu_Captures{guard, rec}, proc(c_: ^After_Gpu_Captures, end: mln_plugin.Gpu_End) {
					sync.atomic_add_explicit(&c_.rec.drop_after_gpu_runs, 1, .Acq_Rel)
					if end == .Completed {
						sync.atomic_store_explicit(&c_.rec.drop_after_gpu_completed, true, .Release)
					}
				}, after_gpu_captures_destroy, support.process_allocator()),
		)
		assert(err == nil, "after_gpu_push in destroy")
	}
	support.arc_release(instance.record)
	support.sender_destroy(&instance.event_tx)
	instance^ = {}
}

lend_test_plugin_type := mln_plugin.Layer_Plugin_Type(Lend_Test_Plugin, Lend_Test_Instance, struct {}) {
	instance_type   = &lend_test_instance_type,
	desc            = lend_test_plugin_desc,
	create_instance = lend_test_plugin_create_instance,
	destroy         = lend_test_plugin_destroy,
}

lend_test_plugin_desc :: proc(plugin: ^Lend_Test_Plugin) -> mln_plugin.Layer_Desc {
	return {
		name = "org.maplibre.test-lend-layer",
		input = .Frame,
		tile_order = .By_Id,
		terrain_mode = .Flat,
		is_volume = false,
		properties = nil,
		reports_content_elevation = false,
		reads_style_images = false,
		participates_in_placement = false,
	}
}

lend_test_plugin_create_instance :: proc(
	plugin: ^Lend_Test_Plugin,
	_evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Lend_Test_Instance,
	err: mln_plugin.Error,
) {
	return {
			record = support.arc_clone(plugin.record),
			event_tx = support.sender_clone(plugin.event_tx),
			after_gpu = nil,
			scheduled_in_lend = false,
		},
		nil
}

@(rodata)
lend_test_instance_type := mln_plugin.Layer_Instance_Type(Lend_Test_Instance, struct {}) {
	evaluate = lend_test_instance_evaluate,
	prepare  = lend_test_instance_prepare,
	lend     = lend_test_instance_lend,
	destroy  = lend_test_instance_destroy,
}

lend_test_instance_evaluate :: proc(
	instance: ^Lend_Test_Instance,
	_cx: ^mln_plugin.Evaluate_Cx,
) -> mln_plugin.Evaluation {
	return {passes = {.Translucent}}
}

lend_test_instance_prepare :: proc(
	instance: ^Lend_Test_Instance,
	_cx: ^mln_plugin.Prepare_Cx(struct {}),
	draws: ^mln_plugin.Draws,
) {
	before_err := mln_plugin.draws_lend(draws, .Before_Passes)
	assert(before_err == nil, "draws_lend(Before_Passes)")
	pass_err := mln_plugin.draws_lend(draws, .Pass)
	assert(pass_err == nil, "draws_lend(Pass)")
}

// Whether the stage has the handles of its backend's encoder. An encoder of
// another backend than `stage.backend` is not valid.
encoder_is_valid :: proc(stage: mln_plugin.Lend_Stage_Before_Passes) -> bool {
	switch e in stage.encoder {
	case mln_plugin.Metal_Encoder:
		return stage.backend == .Metal && e.command_buffer != nil
	case mln_plugin.Vulkan_Encoder:
		return stage.backend == .Vulkan && e.command_buffer != nil && e.context_.device != nil
	case mln_plugin.D3d12_Encoder:
		return stage.backend == .D3d12 && e.device != nil && e.command_list != nil
	case mln_plugin.Open_Gl_Encoder:
		return stage.backend == .Open_Gl
	case mln_plugin.Web_Gpu_Encoder:
		return stage.backend == .Web_Gpu && e.device != 0 && e.encoder != 0
	}
	return false
}

// Whether the stage has the handles and formats of its backend's pass. A pass
// of another backend than `stage.backend` is not valid.
pass_is_valid :: proc(stage: mln_plugin.Lend_Stage_Pass) -> bool {
	switch p in stage.pass {
	case mln_plugin.Metal_Pass:
		return(
			stage.backend == .Metal &&
			p.encoder != nil &&
			p.command_buffer != nil &&
			p.color_format != 0 &&
			p.sample_count >= 1 \
		)
	case mln_plugin.Vulkan_Pass:
		return stage.backend == .Vulkan && p.command_buffer != nil && p.render_pass != 0 && p.color_format != 0
	case mln_plugin.D3d12_Pass:
		return(
			stage.backend == .D3d12 &&
			p.device != nil &&
			p.command_list != nil &&
			p.color_format != 0 &&
			p.sample_count >= 1 \
		)
	case mln_plugin.Open_Gl_Pass:
		return stage.backend == .Open_Gl
	case mln_plugin.Lend_Pass_Web_Gpu:
		return(
			stage.backend == .Web_Gpu &&
			p.device != 0 &&
			p.encoder != 0 &&
			p.color_format != "" &&
			p.sample_count >= 1 \
		)
	}
	return false
}

lend_test_instance_lend :: proc(instance: ^Lend_Test_Instance, params: ^mln_plugin.Lend_Parameters) {
	frame := &params.frame
	switch stage in params.stage {
	case mln_plugin.Lend_Stage_Before_Passes:
		support.sender_send(
			instance.event_tx,
			Lend_Event{at = .Before_Passes, width = frame.width, height = frame.height, layer_depth = nil},
		)
		if !encoder_is_valid(stage) {
			sync.atomic_store_explicit(&instance.record.backend_handles_valid, false, .Release)
		}
	case mln_plugin.Lend_Stage_Pass:
		support.sender_send(
			instance.event_tx,
			Lend_Event{at = .Pass, width = frame.width, height = frame.height, layer_depth = stage.layer_depth},
		)
		if !pass_is_valid(stage) {
			sync.atomic_store_explicit(&instance.record.backend_handles_valid, false, .Release)
		}

		if after_gpu_ref := params.after_gpu; after_gpu_ref != nil {
			if instance.after_gpu == nil {
				handle, clone_err := mln_plugin.after_gpu_ref_clone_handle(after_gpu_ref)
				assert(clone_err == nil, "clone_handle")
				instance.after_gpu = handle
			}
			if !instance.scheduled_in_lend {
				instance.scheduled_in_lend = true
				rec := support.arc_clone(instance.record)
				guard := Callback_Destroy_Guard{support.arc_clone(instance.record), false}
				err := mln_plugin.after_gpu_ref_push(
					after_gpu_ref,
					support.task_make(
						After_Gpu_Captures{guard, rec},
						proc(c_: ^After_Gpu_Captures, end: mln_plugin.Gpu_End) {
							sync.atomic_add_explicit(&c_.rec.lend_after_gpu_runs, 1, .Acq_Rel)
							if end == .Completed {
								sync.atomic_store_explicit(&c_.rec.lend_after_gpu_completed, true, .Release)
							}
						},
						after_gpu_captures_destroy,
						support.process_allocator(),
					),
				)
				assert(err == nil, "after_gpu_ref_push in lend")
			}
		} else {
			sync.atomic_store_explicit(&instance.record.backend_handles_valid, false, .Release)
		}
	}
}

@(test)
lend_plugin__lend_plugin_layer_receives_before_passes_and_pass_and_runs_after_gpu :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	record := lend_record_create()
	defer support.arc_release(record)
	event_tx, event_rx := support.channel_make(Lend_Event, nil, support.process_allocator())
	defer support.receiver_destroy(&event_rx)
	defer support.sender_destroy(&event_tx)

	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "RegistryBuilder::new")
	defer registry_builder_destroy(&builder)
	plugin := Lend_Test_Plugin {
		record   = support.arc_clone(record),
		event_tx = event_tx,
	}
	event_tx = {} // Moved into the plugin.
	register_err := registry_builder_register_layer(&builder, plugin, &lend_test_plugin_type)
	expect_ok(register_err, "register_layer")
	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build registry")
	defer registry_destroy(&registry)

	host := c_map_host_make(&registry, 128, 128)
	defer c_map_host_destroy(&host)
	c_map_host_set_style_json(
		&host,
		`{
  "version": 8,
  "center": [0, 0],
  "zoom": 0,
  "layers": [
    {
      "id": "bg",
      "type": "background",
      "paint": { "background-color": "#204060" }
    },
    {
      "id": "lend-layer",
      "type": "org.maplibre.test-lend-layer"
    }
  ]
}`,
	)

	c_map_host_render_still(&host)

	events := make([dynamic]Lend_Event)
	defer delete(events)
	for {
		event, ok, _ := support.receiver_try_recv(event_rx)
		if !ok {
			break
		}
		append(&events, event)
	}
	if !testing.expectf(t, len(events) >= 2, "expected Before_Passes + Pass lend events, got %v", events) do return
	testing.expectf(t, events[0].at == .Before_Passes, "Before_Passes must run before Pass, got %v", events)
	testing.expectf(t, events[1].at == .Pass, "Pass must follow Before_Passes, got %v", events)
	depths := make([dynamic]f64)
	defer delete(depths)
	for e in events {
		testing.expectf(t, e.width == 128 && e.height == 128, "unexpected frame sizes: %v", events)
		if depth, ok := e.layer_depth.?; ok {
			append(&depths, depth)
		}
	}
	testing.expect(t, len(depths) != 0)
	for d in depths {
		testing.expectf(t, 0.0 <= d && d <= 1.0, "layer_depth should lie within [0, 1], got %v", depths)
	}
	testing.expect(
		t,
		sync.atomic_load_explicit(&record.backend_handles_valid, .Acquire),
		"backend encoder/pass handles must be valid",
	)

	// Removing the layer and rendering again drops the instance on the render thread,
	// which pushes its `After_Gpu` teardown callback.
	c_map_host_remove_style_layer(&host, "lend-layer")
	c_map_host_render_still(&host)
	c_map_host_destroy(&host)
	registry_destroy(&registry)

	testing.expect(t, sync.atomic_load_explicit(&record.instance_dropped, .Acquire), "the instance's destroy must run")
	testing.expectf(
		t,
		sync.atomic_load_explicit(&record.lend_after_gpu_runs, .Acquire) == 1,
		"lend After_Gpu callback must run once, ran %d times",
		sync.atomic_load_explicit(&record.lend_after_gpu_runs, .Acquire),
	)
	testing.expect(
		t,
		sync.atomic_load_explicit(&record.lend_after_gpu_completed, .Acquire),
		"lend After_Gpu must finish with Completed",
	)
	testing.expect(
		t,
		sync.atomic_load_explicit(&record.lend_after_gpu_dropped, .Acquire),
		"lend After_Gpu closure must drop (no leak)",
	)
	testing.expectf(
		t,
		sync.atomic_load_explicit(&record.drop_after_gpu_runs, .Acquire) == 1,
		"drop After_Gpu callback must run once, ran %d times",
		sync.atomic_load_explicit(&record.drop_after_gpu_runs, .Acquire),
	)
	testing.expect(
		t,
		sync.atomic_load_explicit(&record.drop_after_gpu_completed, .Acquire),
		"drop After_Gpu must finish with Completed",
	)
	testing.expect(
		t,
		sync.atomic_load_explicit(&record.drop_after_gpu_dropped, .Acquire),
		"drop After_Gpu closure must drop (no leak)",
	)
}
