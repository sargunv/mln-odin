#+test
#+private file
package mln_engine

// The shaders the renderer compiles ahead of the draws: those its layers add
// from their values (`Layer_Type.shaders`), which the backend starts compiling
// on the renderer's pool (`mln_gfx.gpu_prepare_shader`).

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

SIZE :: mln_style.Size{64, 64}

STYLE :: `{"version": 8, "sources": {}, "layers": [{"id": "background", "type": "background", "paint": {"background-color": "white"}}]}`

// A transform of the tests' size, on the globe if `globe`. Free it with
// `transform_destroy`.
transform :: proc(globe: bool) -> Transform {
	transform_ := transform_make(.Height_Only)
	resize_err := transform_resize(&transform_, SIZE)
	fmt.assertf(resize_err == nil, "resizes: %v", resize_err)
	if globe {
		transform_set_projection(&transform_, view_projection_vertical_perspective())
		assert(view_is_globe(&transform_.state.view))
	}
	return transform_
}

// The view of `transform(globe)`. Free it with `view_destroy`.
view_of :: proc(globe: bool) -> View {
	transform_ := transform(globe)
	defer transform_destroy(&transform_)
	return view_clone(&transform_.state.view)
}

// Draws a continuous frame. Takes ownership of `style`, a strong reference, and
// of `view`.
draw_frame :: proc(renderer: ^Test_Renderer, style: ^mln_style.Shared_Style, view: View) {
	draw_update(renderer, update_parameters(style, view, .Continuous))
}

// Draws the frame of `update`, whose ownership it takes.
draw_update :: proc(renderer: ^Test_Renderer, update: Update_Parameters) {
	parameters := support.arc_create(update, update_parameters_destroy)
	defer support.arc_release(parameters)
	test_renderer_events_destroy(test_renderer_frame(renderer, parameters))
}

// Whether `calls` contains `call`, which it takes ownership of.
contains :: proc(calls: []Shader_Call, call: Shader_Call) -> bool {
	call := call
	defer shader_call_destroy(&call)
	for &other in calls {
		if shader_call_equal(&other, &call) {
			return true
		}
	}
	return false
}

// Whether one of `calls` is a `T`.
any_is :: proc(calls: []Shader_Call, $T: typeid) -> bool {
	for call in calls {
		if _, ok := call.(T); ok {
			return true
		}
	}
	return false
}

// The keys that `calls` made without preparing them first. Temp memory.
made_unprepared :: proc(calls: []Shader_Call) -> []string {
	unprepared := make([dynamic]string, context.temp_allocator)
	for &call, at in calls {
		created := (&call.(Shader_Call_Create)) or_continue
		key := (^mln_gfx.Shader_Key)(created)
		if contains(calls[:at], Shader_Call_Prepare(mln_gfx.shader_key_clone(key))) {
			continue
		}
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, key.program.name)
		strings.write_string(&b, " [")
		for define, i in mln_gfx.shader_key_define_values(key, context.temp_allocator) {
			strings.write_string(&b, ", (" if i > 0 else "(")
			support.write_rust_debug_str(&b, define.name)
			strings.write_string(&b, ", ")
			support.write_rust_debug_str(&b, define.value)
			strings.write_byte(&b, ')')
		}
		strings.write_byte(&b, ']')
		append(&unprepared, strings.to_string(b))
	}
	return unprepared[:]
}

// The layers of the test background shaders that `calls` prepared, in order.
// Temp memory, whose texts borrow `calls`.
prepared_layers :: proc(calls: []Shader_Call) -> []string {
	layers := make([dynamic]string, context.temp_allocator)
	for &call in calls {
		key := (&call.(Shader_Call_Prepare)) or_continue
		for define in mln_gfx.shader_key_define_values((^mln_gfx.Shader_Key)(key), context.temp_allocator) {
			if strings.has_prefix(define.name, "LAYER_") {
				append(&layers, define.name[len("LAYER_"):])
				break
			}
		}
	}
	return layers[:]
}

// How many shaders `calls` prepared.
count_prepared :: proc(calls: []Shader_Call) -> (count: int) {
	for call in calls {
		if _, ok := call.(Shader_Call_Prepare); ok {
			count += 1
		}
	}
	return count
}

// Checks that every shader of `calls` was prepared before it was made, and that
// those of the layers `expected` were, in that order.
expect_prepared :: proc(t: ^testing.T, calls: []Shader_Call, expected: []string, loc := #caller_location) {
	unprepared := made_unprepared(calls)
	testing.expectf(t, len(unprepared) == 0, "made unprepared: %v", unprepared, loc = loc)
	layers := prepared_layers(calls)
	testing.expectf(t, slice.equal(layers, expected), "prepared: %v, not %v", layers, expected, loc = loc)
}

// Until the first complete frame, and in still images, only the layers that
// draw are prepared. Once a continuous map has drawn one, the visible layers
// outside their zoom range follow, so that zooming to them compiles nothing. A
// hidden layer is never prepared.
@(test)
render__tests__shader_prewarm__the_prepared_shaders_are_those_the_frames_draw :: proc(t: ^testing.T) {
	testkit.begin(t)
	LAYERS :: `{"version": 8, "sources": {}, "layers": [
        {"id": "shown", "type": "background"},
        {"id": "closer", "type": "background", "minzoom": 10},
        {"id": "hidden", "type": "background", "layout": {"visibility": "none"}}
    ]}`
	style := mln_style.shared_style_create(style_of(LAYERS))
	defer support.arc_release(style)
	pool_ := pool()
	defer pool_destroy(&pool_)
	renderer := test_renderer_make(SIZE, &pool_)
	defer test_renderer_destroy(&renderer)
	transform_ := transform(false)
	defer transform_destroy(&transform_)
	transform_jump_to(&transform_, &Camera_Options{zoom = 2.0})

	// Before the initial load completes, only the layers that draw.
	loading := update_parameters(support.arc_clone(style), view_clone(&transform_.state.view), .Continuous)
	loading.style_loaded = false
	draw_update(&renderer, loading)
	expect_prepared(t, renderer.gpu.shader_calls[:], {"shown"})
	// The frame that completes it doesn't wait for the others either.
	draw_frame(&renderer, support.arc_clone(style), view_clone(&transform_.state.view))
	expect_prepared(t, renderer.gpu.shader_calls[:], {"shown"})
	// The next one prepares them.
	draw_frame(&renderer, support.arc_clone(style), view_clone(&transform_.state.view))
	expect_prepared(t, renderer.gpu.shader_calls[:], {"shown", "closer"})

	// Zooming to `closer` prepares no other shader.
	before_zoom := count_prepared(renderer.gpu.shader_calls[:])
	transform_jump_to(&transform_, &Camera_Options{zoom = 11.0})
	draw_frame(&renderer, support.arc_clone(style), view_clone(&transform_.state.view))
	expect_prepared(t, renderer.gpu.shader_calls[:], {"shown", "closer"})
	testing.expect_value(t, count_prepared(renderer.gpu.shader_calls[:]), before_zoom)

	// A still image prepares only what it draws.
	still_renderer := test_renderer_make(SIZE, &pool_)
	defer test_renderer_destroy(&still_renderer)
	transform_jump_to(&transform_, &Camera_Options{zoom = 2.0})
	draw_update(
		&still_renderer,
		update_parameters(support.arc_clone(style), view_clone(&transform_.state.view), .Static),
	)
	expect_prepared(t, still_renderer.gpu.shader_calls[:], {"shown"})
}

// A visible layer that its opacity hides at this zoom is prepared after the
// first complete frame, one whose opacity is 0 at every zoom isn't.
@(test)
render__tests__shader_prewarm__zoom_faded_layers_prewarm_after_initial_load :: proc(t: ^testing.T) {
	testkit.begin(t)
	LAYERS :: `{"version": 8, "sources": {}, "layers": [
        {"id": "fades_in", "type": "background", "paint": {"background-opacity": ["interpolate", ["linear"], ["zoom"], 10, 0, 12, 1]}},
        {"id": "always_zero", "type": "background", "paint": {"background-opacity": 0}}
    ]}`
	style := mln_style.shared_style_create(style_of(LAYERS))
	defer support.arc_release(style)
	pool_ := pool()
	renderer := test_renderer_make(SIZE, &pool_)
	pool_destroy(&pool_)
	defer test_renderer_destroy(&renderer)
	transform_ := transform(false)
	defer transform_destroy(&transform_)
	transform_jump_to(&transform_, &Camera_Options{zoom = 2.0})

	draw_frame(&renderer, support.arc_clone(style), view_clone(&transform_.state.view))
	testing.expect_value(t, count_prepared(renderer.gpu.shader_calls[:]), 0)
	draw_frame(&renderer, support.arc_clone(style), view_clone(&transform_.state.view))
	expect_prepared(t, renderer.gpu.shader_calls[:], {"fades_in"})
}

// The first frame's draws, and those of a frame in another projection,
// make shaders the layers prepared before.
@(test)
render__tests__shader_prewarm__draws_make_the_shaders_their_layers_prepared :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := mln_style.shared_style_create(style_of(STYLE))
	defer support.arc_release(style)
	pool_ := pool()
	renderer := test_renderer_make(SIZE, &pool_)
	pool_destroy(&pool_)
	defer test_renderer_destroy(&renderer)
	for globe in ([?]bool{false, true}) {
		draw_frame(&renderer, support.arc_clone(style), view_of(globe))
		calls := renderer.gpu.shader_calls[:]
		testing.expectf(t, any_is(calls, Shader_Call_Create), "globe %v: no draw", globe)
		unprepared := made_unprepared(calls)
		testing.expectf(t, len(unprepared) == 0, "globe %v: %v", globe, unprepared)
	}
}

// A backend that compiles shaders only as they're made is asked to prepare
// none: the renderer doesn't work out the keys of a style's shaders for it.
@(test)
render__tests__shader_prewarm__a_backend_that_prepares_no_shaders_is_asked_for_none :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool_ := pool()
	renderer := test_renderer_make(SIZE, &pool_)
	pool_destroy(&pool_)
	defer test_renderer_destroy(&renderer)
	fake_gpu_prepare_no_shaders(&renderer.gpu)
	view := view_of(false)
	draw_frame(&renderer, mln_style.shared_style_create(style_of(STYLE)), view)
	calls := renderer.gpu.shader_calls[:]
	testing.expect(t, any_is(calls, Shader_Call_Create), "no draw")
	testing.expect(t, !any_is(calls, Shader_Call_Prepare), "a shader prepared")
}

// The compile jobs that the backend hands out run on the renderer's pool,
// off the thread that draws.
@(test)
render__tests__shader_prewarm__compile_jobs_run_on_the_renderers_pool :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := mln_style.shared_style_create(style_of(STYLE))
	pool_ := pool()
	renderer := test_renderer_make(SIZE, &pool_)
	pool_destroy(&pool_)
	defer test_renderer_destroy(&renderer)
	jobs, ran := support.channel_make(Fake_Gpu_Job, fake_gpu_job_destroy)
	defer support.receiver_destroy(&ran)
	fake_gpu_send_jobs_to(&renderer.gpu, jobs)
	view := view_of(false)
	draw_frame(&renderer, style, view)
	job, received := support.receiver_recv(ran)
	defer fake_gpu_job_destroy(&job)
	testing.expect(t, received, "a job ran")
	testing.expect(t, job.thread_id != sync.current_thread_id())
}

// Whether a job ran.
has_run :: proc(ran: support.Receiver(Fake_Gpu_Job)) -> bool {
	job, received, _ := support.receiver_try_recv(ran)
	fake_gpu_job_destroy(&job)
	return received
}

// A compile job that hasn't started when its renderer goes doesn't run:
// nothing draws with its shader anymore.
@(test)
render__tests__shader_prewarm__compile_jobs_left_by_a_renderer_dont_run :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	style := mln_style.shared_style_create(style_of(STYLE))
	jobs, ran := support.channel_make(Fake_Gpu_Job, fake_gpu_job_destroy)
	defer support.receiver_destroy(&ran)
	{
		renderer := test_renderer_make(SIZE, &pool_)
		defer test_renderer_destroy(&renderer)
		fake_gpu_send_jobs_to(&renderer.gpu, jobs)
		view := view_of(false)
		draw_frame(&renderer, style, view)
	}
	pool_run_all(&pool_)
	testing.expect(t, !has_run(ran), "a job of a renderer that went ran")
}

// Losing the GPU context cancels compile jobs still queued on the pool.
@(test)
render__tests__shader_prewarm__lose_context_cancels_queued_compile_jobs :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	style := mln_style.shared_style_create(style_of(STYLE))
	jobs, ran := support.channel_make(Fake_Gpu_Job, fake_gpu_job_destroy)
	defer support.receiver_destroy(&ran)
	renderer := test_renderer_make(SIZE, &pool_)
	defer test_renderer_destroy(&renderer)
	fake_gpu_send_jobs_to(&renderer.gpu, jobs)
	view := view_of(false)
	draw_frame(&renderer, style, view)
	renderer_lose_context(&renderer.renderer)
	pool_run_all(&pool_)
	testing.expect(t, !has_run(ran), "a job queued before lose_context ran")
}

// The pipelines a frame's draws make were prepared, and their compiles
// run, before the frame's passes, as the draws draw: on Mercator, where 2D layers test depth, on
// the globe, where they don't, and into the layer composite's texture, with
// the composite's onto the frame.
@(test)
render__tests__shader_prewarm__draws_make_the_pipelines_prepared_before_the_passes :: proc(t: ^testing.T) {
	testkit.begin(t)
	COMPOSITED :: `{"version": 8, "sources": {}, "layers": [{"id": "background", "type": "background", "paint": {"background-color": "white", "background-opacity": 0.5}}]}`
	Case :: struct {
		style: string,
		globe: bool,
	}
	for c_ in ([?]Case{{STYLE, false}, {STYLE, true}, {COMPOSITED, false}}) {
		globe := c_.globe
		style := mln_style.shared_style_create(style_of(c_.style))
		defer support.arc_release(style)
		pool_ := pool()
		renderer := test_renderer_make(SIZE, &pool_)
		pool_destroy(&pool_)
		defer test_renderer_destroy(&renderer)
		view := view_of(globe)
		draw_frame(&renderer, support.arc_clone(style), view)
		calls := renderer.gpu.shader_calls[:]
		made := make([dynamic]^mln_gfx.Pipeline_Key, context.temp_allocator)
		for &call, at in calls {
			created := (&call.(Shader_Call_Create_Pipeline)) or_continue
			key := (^mln_gfx.Pipeline_Key)(created)
			if !contains(calls[:at], Shader_Call_Prepare_Pipeline(mln_gfx.pipeline_key_clone(key))) {
				append(&made, key)
			}
		}
		testing.expectf(t, any_is(calls, Shader_Call_Create_Pipeline), "globe %v: no draw", globe)
		testing.expectf(t, len(made) == 0, "globe %v: pipelines made unprepared: %v", globe, len(made))
		// Each prepared pipeline's job ran before the frame's first pass.
		prepared := 0
		for call in calls {
			if _, ok := call.(Shader_Call_Prepare_Pipeline); ok {
				prepared += 1
			}
		}
		ran: Maybe(int)
		for call in calls {
			// The start of a pass, with how many jobs ran before it.
			if jobs, ok := call.(int); ok {
				ran = jobs
				break
			}
		}
		testing.expectf(
			t,
			ran == prepared,
			"globe %v: the jobs that ran by the first pass: %v, not %v",
			globe,
			ran,
			prepared,
		)
	}
}

// A backend that compiles pipelines only as they're made is asked to prepare
// none: the renderer skips the pre-pass pipeline sweep for it.
@(test)
render__tests__shader_prewarm__a_backend_that_prepares_no_pipelines_is_asked_for_none :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool_ := pool()
	renderer := test_renderer_make(SIZE, &pool_)
	pool_destroy(&pool_)
	defer test_renderer_destroy(&renderer)
	fake_gpu_prepare_no_pipelines(&renderer.gpu)
	view := view_of(false)
	draw_frame(&renderer, mln_style.shared_style_create(style_of(STYLE)), view)
	calls := renderer.gpu.shader_calls[:]
	testing.expect(t, any_is(calls, Shader_Call_Create_Pipeline), "no draw")
	testing.expect(t, !any_is(calls, Shader_Call_Prepare_Pipeline), "a pipeline prepared")
}
