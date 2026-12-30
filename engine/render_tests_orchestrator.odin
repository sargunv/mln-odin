#+test
#+private file
package mln_engine

// What the orchestrator destroys on its workers, and that it waits for them.

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// Runs its job, if it has one, as it is destroyed.
On_Destroy :: struct {
	job: support.Job, // Owned.
}

// Runs the job, once.
on_destroy_destroy :: proc(self: ^On_Destroy) {
	support.job_run(&self.job)
}

Shared_Atomic_Bool :: struct {
	using arc:   support.Arc,
	atomic_bool: bool, // atomic
}

load :: proc(flag: ^Shared_Atomic_Bool) -> bool {
	return sync.atomic_load_explicit(&flag.atomic_bool, .Seq_Cst)
}

// Sets `flag` as it is destroyed. Takes ownership of `flag`, a strong
// reference.
sets_on_destroy :: proc(flag: ^Shared_Atomic_Bool, allocator := context.allocator) -> On_Destroy {
	return {support.job_make(flag, proc(flag: ^^Shared_Atomic_Bool) {
				sync.atomic_store_explicit(&flag^.atomic_bool, true, .Seq_Cst)
			}, proc(flag: ^^Shared_Atomic_Bool) {
				support.arc_release(flag^)
			}, allocator)}
}

@(test)
render__tests__orchestrator__a_value_dropped_on_the_workers_drops_on_a_worker :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool_ := pool()
	orchestrator_ := orchestrator(&pool_)
	pool_destroy(&pool_)
	defer render_orchestrator_destroy(&orchestrator_)
	sender, dropped_on := support.channel_make(int)
	defer support.receiver_destroy(&dropped_on)
	render_orchestrator_destroy_on_workers(
		&orchestrator_,
		On_Destroy{support.job_make(sender, proc(sender: ^support.Sender(int)) {
					sent := support.sender_send(sender^, sync.current_thread_id())
					assert(sent, "the test receives")
				}, proc(sender: ^support.Sender(int)) {
					support.sender_destroy(sender)
				})},
		on_destroy_destroy,
	)
	thread, received := support.receiver_recv(dropped_on)
	testing.expect(t, received, "the value dropped")
	testing.expect(t, thread != sync.current_thread_id())
}

// Destroying the orchestrator waits for a value that a worker destroys, and
// destroys one that no worker took yet itself.
@(test)
render__tests__orchestrator__the_orchestrator_waits_for_what_it_drops_on_workers :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool_ := pool_make(1)
	orchestrator_ := orchestrator(&pool_)
	pool_destroy(&pool_)
	defer render_orchestrator_destroy(&orchestrator_)
	// The pool's one worker destroys the first value, which waits for the
	// second to go.
	started, worker_started := support.channel_make(struct {})
	defer support.receiver_destroy(&worker_started)
	open, gate := support.channel_make(struct {})
	worker_done := support.arc_create(Shared_Atomic_Bool{})
	defer support.arc_release(worker_done)
	First :: struct {
		started: support.Sender(struct {}), // Owned.
		gate:    support.Receiver(struct {}), // Owned.
		done:    ^Shared_Atomic_Bool, // Strong.
	}
	render_orchestrator_destroy_on_workers(
		&orchestrator_,
		On_Destroy{support.job_make(First{started, gate, support.arc_clone(worker_done)}, proc(captured: ^First) {
					sent := support.sender_send(captured.started)
					assert(sent, "the test receives")
					_, opened := support.receiver_recv(captured.gate)
					assert(opened, "the second value dropped")
					sync.atomic_store_explicit(&captured.done.atomic_bool, true, .Seq_Cst)
				}, proc(captured: ^First) {
					support.sender_destroy(&captured.started)
					support.receiver_destroy(&captured.gate)
					support.arc_release(captured.done)
				})},
		on_destroy_destroy,
	)
	_, has_started := support.receiver_recv(worker_started)
	testing.expect(t, has_started, "the worker started")
	sender, queued_dropped_on := support.channel_make(int)
	defer support.receiver_destroy(&queued_dropped_on)
	Second :: struct {
		sender: support.Sender(int), // Owned.
		open:   support.Sender(struct {}), // Owned.
	}
	render_orchestrator_destroy_on_workers(
		&orchestrator_,
		On_Destroy{support.job_make(Second{sender, open}, proc(captured: ^Second) {
					sent := support.sender_send(captured.sender, sync.current_thread_id())
					assert(sent, "the test receives")
					opened := support.sender_send(captured.open)
					assert(opened, "the first value waits")
				}, proc(captured: ^Second) {
					support.sender_destroy(&captured.sender)
					support.sender_destroy(&captured.open)
				})},
		on_destroy_destroy,
	)

	render_orchestrator_destroy(&orchestrator_)
	thread, received := support.receiver_recv(queued_dropped_on)
	testing.expect(t, received && thread == sync.current_thread_id(), "the drop dropped the queued value")
	testing.expect(t, load(worker_done), "the drop waited for the worker's")
}

@(test)
render__tests__orchestrator__a_still_image_waits_for_deferred_drops_before_finishing :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_make({64, 64}, &pool_)
	defer test_renderer_destroy(&renderer)
	dropped := support.arc_create(Shared_Atomic_Bool{})
	defer support.arc_release(dropped)
	renderer_destroy_on_workers(&renderer.renderer, sets_on_destroy(support.arc_clone(dropped)), on_destroy_destroy)
	testing.expect(t, !load(dropped), "deferred drop stays queued on the local pool")

	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	resize_err := transform_resize(&transform, {64, 64})
	testing.expectf(t, resize_err == nil, "resizes: %v", resize_err)
	style := mln_style.shared_style_create(style_of(`{"version":8,"sources":{},"layers":[]}`))
	parameters := update_parameters(style, view_clone(&transform.state.view), .Static)
	parameters.still_image = still(1)
	update := support.arc_create(parameters, update_parameters_destroy)
	defer support.arc_release(update)
	test_renderer_events_destroy(test_renderer_frame(&renderer, update))
	testing.expect(t, load(dropped), "still image drained deferred drops before finishing")
}

// Instances that tell when they are destroyed. Its `Worker_Instances` is
// `&instances.worker_instances`.
Guarded_Instances :: struct {
	worker_instances: Worker_Instances,
	_guard:           On_Destroy, // Owned.
	allocator:        runtime.Allocator, // The box's.
}

@(rodata)
drop_instances_vtable := Worker_Instances_VTable {
	count   = guarded_instances_count,
	post    = guarded_instances_post,
	destroy = guarded_instances_free,
}

guarded_instances_count :: proc(self: ^Worker_Instances) -> int {
	return 1
}

guarded_instances_post :: proc(self: ^Worker_Instances, _: int, request: Encoded) {
	request := request
	encoded_destroy(&request)
}

// Destroys the guard and frees the box.
guarded_instances_free :: proc(self: ^Worker_Instances) {
	instances := container_of(self, Guarded_Instances, "worker_instances")
	on_destroy_destroy(&instances._guard)
	free(instances, instances.allocator)
}

@(test)
render__tests__orchestrator__clear_data_and_native_lose_context_keep_tile_workers :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_make({64, 64}, &pool_)
	defer test_renderer_destroy(&renderer)
	dropped := support.arc_create(Shared_Atomic_Bool{})
	defer support.arc_release(dropped)
	registry := registry_builder_build(registry_builder_make())
	renderer_set_tile_workers(
		&renderer.renderer,
		remote_workers_make(
			registry,
			support.task_make(support.arc_clone(dropped), proc(flag: ^^Shared_Atomic_Bool, call: ^Start_Call) {
					instances := new_clone(
						Guarded_Instances {
							worker_instances = {vtable = &drop_instances_vtable},
							_guard = sets_on_destroy(flag^),
							allocator = context.allocator,
						},
					)
					flag^ = nil
					call.instances = &instances.worker_instances
				}, proc(flag: ^^Shared_Atomic_Bool) {
					support.arc_release(flag^)
				}),
		),
	)

	renderer_clear_data(&renderer.renderer, &renderer.gpu.gpu)
	testing.expect(t, !load(dropped), "clear_data must keep attached tile workers")

	renderer_lose_context(&renderer.renderer)
	testing.expect(t, !load(dropped), "native lose_context must not block joining tile worker threads")
}

// A GPU image that holds nothing.
Stub_Image :: struct {}

// Whether the image still lives.
upgrades :: proc(weak: ^mln_gfx.Weak_Gpu_Image) -> bool {
	image := support.weak_upgrade(weak^)
	support.arc_release(image)
	return image != nil
}

renderer_teardown_and_context_loss_release_gpu_image_frames :: proc(t: ^testing.T, tear_down: bool) {
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	test_renderer := test_renderer_make({64, 64}, &pool_)
	defer test_renderer_destroy(&test_renderer)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	resize_err := transform_resize(&transform, {64, 64})
	testing.expectf(t, resize_err == nil, "resizes: %v", resize_err)

	style := style_of(`{"version":8,"sources":{},"layers":[]}`)
	image, image_err := mln_style.style_image_make(
		strings.clone("badge"),
		{4, 4},
		1.0,
		false,
		make(mln_style.Image_Stretches),
		make(mln_style.Image_Stretches),
		nil,
		nil,
		nil,
	)
	testing.expectf(t, image_err == nil, "an image: %v", image_err)
	add_err := mln_style.style_apply(&style, support.arc_create(image, mln_style.style_image_destroy))
	testing.expectf(t, add_err == nil, "adds the image: %v", add_err)

	source := mln_gfx.gpu_image_create(Stub_Image{})
	weak := support.arc_downgrade(source)
	defer support.weak_release(&weak)
	frame := shared_image_frame_create(Image_Frame_Texture{source = source, region = {x = 0, y = 0, size = {4, 4}}})
	image_frames := make(Image_Frames)
	image_frames[strings.clone("badge")] = frame
	frames := shared_image_frames_create(image_frames)
	parameters := update_parameters(
		mln_style.shared_style_create(style),
		view_clone(&transform.state.view),
		.Continuous,
	)
	support.arc_release(parameters.image_frames)
	parameters.image_frames = frames
	params := support.arc_create(parameters, update_parameters_destroy)

	test_renderer_events_destroy(test_renderer_frame(&test_renderer, params))
	support.arc_release(params)
	testing.expect(t, upgrades(&weak), "renderer keeps the latest dynamic frame while active")

	if tear_down {
		test_renderer_destroy(&test_renderer)
		testing.expect(t, !upgrades(&weak), "tear_down must release all GPU image references")
	} else {
		renderer_lose_context(&test_renderer.renderer)
		testing.expect(t, !upgrades(&weak), "lose_context must release all GPU image references")
	}
}

@(test)
render__tests__orchestrator__renderer_teardown_and_context_loss_release_gpu_image_frames__case_1_tear_down :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	renderer_teardown_and_context_loss_release_gpu_image_frames(t, true)
}

@(test)
render__tests__orchestrator__renderer_teardown_and_context_loss_release_gpu_image_frames__case_2_lose_context :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	renderer_teardown_and_context_loss_release_gpu_image_frames(t, false)
}

// The slots that the orchestrator keeps for a source, and for the source of each
// layer, follow the sources that come and go.
@(test)
render__tests__orchestrator__source_and_layer_edits_keep_cached_source_slots_in_sync :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	renderer := test_renderer_make({64, 64}, &pool_)
	defer test_renderer_destroy(&renderer)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	resize_err := transform_resize(&transform, {64, 64})
	testing.expectf(t, resize_err == nil, "resizes: %v", resize_err)

	of :: proc(style: ^mln_style.Style, transform: ^Transform) -> Update_Parameters {
		shared := mln_style.shared_style_create(mln_style.style_clone(style))
		return update_parameters(shared, view_clone(&transform.state.view), .Continuous)
	}
	// Draws one frame, and returns how many draws it made.
	frame_draws :: proc(renderer: ^Test_Renderer, style: ^mln_style.Style, transform: ^Transform) -> int {
		before := len(renderer.gpu.scissors)
		update := support.arc_create(of(style, transform), update_parameters_destroy)
		defer support.arc_release(update)
		test_renderer_events_destroy(test_renderer_frame(renderer, update))
		return len(renderer.gpu.scissors) - before
	}

	// Sources `a` and `c`, in the slots 0 and 1, of which `c` draws.
	style := style_of(
		`{
			"version": 8,
			"sources": {
				"a": {"type": "geojson", "data": {"type": "FeatureCollection", "features": []}},
				"c": {"type": "geojson", "data": {"type": "Point", "coordinates": [0, 0]}}
			},
			"layers": [
				{"id": "layer-c", "type": "circle", "source": "c"}
			]
		}`,
	)
	defer mln_style.style_destroy(&style)
	draw_whole_map(&renderer, &pool_, of(&style, &transform))
	testing.expect(t, len(renderer.gpu.scissors) > 0, "layer-c drew from source c")

	// Source `b` moves `c` from slot 1 to slot 2.
	extra := style_of(
		`{
			"version": 8,
			"sources": {
				"b": {"type": "geojson", "data": {"type": "Point", "coordinates": [0, 0]}}
			},
			"layers": [
				{"id": "layer-b", "type": "circle", "source": "b"}
			]
		}`,
	)
	defer mln_style.style_destroy(&extra)
	source := mln_style.source_clone(mln_style.style_source(&extra, "b"))
	testing.expect_value(t, mln_style.style_apply(&style, mln_style.Edit_Add_Source(source)), nil)
	layer := mln_style.layer_clone(mln_style.style_layer(&extra, "layer-b"))
	testing.expect_value(t, mln_style.style_apply(&style, mln_style.Edit_Add_Layer{layer = layer}), nil)
	draw_whole_map(&renderer, &pool_, of(&style, &transform))
	testing.expect(t, frame_draws(&renderer, &style, &transform) >= 2, "both layer-b and layer-c draw")

	// Without source `a`, `b` and `c` are in the slots 0 and 1.
	remove := mln_style.Edit_Remove_Source(strings.clone("a"))
	testing.expect_value(t, mln_style.style_apply(&style, remove), nil)
	renderer_clear_data(&renderer.renderer, &renderer.gpu.gpu)
	draw_whole_map(&renderer, &pool_, of(&style, &transform))
	testing.expect(
		t,
		frame_draws(&renderer, &style, &transform) >= 2,
		"both layers still draw after the source went and the data was cleared",
	)
}
