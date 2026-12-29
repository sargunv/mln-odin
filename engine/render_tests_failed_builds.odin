#+test
#+private file
package mln_engine

// A shader or pipeline that the backend refuses to build fails each frame that
// draws with it, without being built again until the renderer reduces its
// memory use; one that fails for lack of memory is built again.

import "core:slice"
import "core:strings"
import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

SIZE :: mln_style.Size{64, 64}

STYLE :: `{"version": 8, "sources": {}, "layers": [{"id": "background", "type": "background", "paint": {"background-color": "white"}}]}`

FRAMES :: 3

refused :: proc() -> mln_gfx.Gpu_Error {
	return mln_gfx.Gpu_Error_Invalid("the driver refused it")
}

out_of_memory :: proc() -> mln_gfx.Gpu_Error {
	return mln_gfx.Gpu_Error_Out_Of_Memory("the device ran out of memory")
}

// The call as text, in temp memory.
debug_text :: proc(call: ^Shader_Call) -> string {
	b := strings.builder_make(context.temp_allocator)
	shader_call_debug_format(&b, call)
	return strings.to_string(b)
}

a_failed_build_fails_each_frame_and_is_built_again_only_after_running_out_of_memory :: proc(
	t: ^testing.T,
	failing: Build,
	error: mln_gfx.Gpu_Error,
	built_again: bool,
) {
	style := mln_style.shared_style_create(style_of(STYLE))
	defer support.arc_release(style)
	pool_ := pool()
	renderer := test_renderer_make(SIZE, &pool_)
	pool_destroy(&pool_)
	defer test_renderer_destroy(&renderer)
	fake_gpu_fail_builds(&renderer.gpu, failing, error)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	resize_err := transform_resize(&transform, SIZE)
	testing.expectf(t, resize_err == nil, "resizes: %v", resize_err)
	for frame in 0 ..< FRAMES {
		parameters := support.arc_create(
			update_parameters(support.arc_clone(style), view_clone(&transform.state.view), .Continuous),
			update_parameters_destroy,
		)
		defer support.arc_release(parameters)
		events := test_renderer_frame(&renderer, parameters)
		defer test_renderer_events_destroy(events)
		failed := false
		for &event in events {
			finished, ok := &event.(Renderer_Event_Render_Frame_Finished)
			if ok && finished.error != nil {
				failed = true
				break
			}
		}
		testing.expectf(t, failed, "frame %d didn't report the failed build", frame)
	}
	calls := renderer.gpu.shader_calls[:]
	// A call and its text, by which the calls are sorted.
	Built :: struct {
		text: string,
		call: ^Shader_Call,
	}
	builds := make([dynamic]Built, context.temp_allocator)
	for &call in calls {
		builds_what: bool
		switch failing {
		case .Shaders:
			#partial switch _ in call {
			case Shader_Call_Prepare, Shader_Call_Create:
				builds_what = true
			}
		case .Pipelines:
			#partial switch _ in call {
			case Shader_Call_Prepare_Pipeline, Shader_Call_Create_Pipeline:
				builds_what = true
			}
		}
		if builds_what {
			append(&builds, Built{debug_text(&call), &call})
		}
	}
	testing.expect(t, len(builds) != 0, "no frame built anything")
	count := len(builds)
	slice.sort_by_cmp(builds[:], proc(a, b: Built) -> slice.Ordering {return slice.cmp(a.text, b.text)})
	// How many calls differ from the one before.
	distinct_builds := 0
	for build, i in builds {
		if i == 0 || !shader_call_equal(builds[i - 1].call, build.call) {
			distinct_builds += 1
		}
	}
	if (distinct_builds < count) != built_again {
		b := strings.builder_make(context.temp_allocator)
		for &call in calls {
			strings.write_string(&b, "\n")
			strings.write_string(&b, debug_text(&call))
		}
		testing.expectf(
			t,
			false,
			"built again: %v, expected %v:%s",
			distinct_builds < count,
			built_again,
			strings.to_string(b),
		)
	}
}

@(test)
render__tests__failed_builds__a_failed_build_fails_each_frame_and_is_built_again_only_after_running_out_of_memory__case_1_refused_shader :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_failed_build_fails_each_frame_and_is_built_again_only_after_running_out_of_memory(t, .Shaders, refused(), false)
}

@(test)
render__tests__failed_builds__a_failed_build_fails_each_frame_and_is_built_again_only_after_running_out_of_memory__case_2_refused_pipeline :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_failed_build_fails_each_frame_and_is_built_again_only_after_running_out_of_memory(
		t,
		.Pipelines,
		refused(),
		false,
	)
}

@(test)
render__tests__failed_builds__a_failed_build_fails_each_frame_and_is_built_again_only_after_running_out_of_memory__case_3_shader_out_of_memory :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_failed_build_fails_each_frame_and_is_built_again_only_after_running_out_of_memory(
		t,
		.Shaders,
		out_of_memory(),
		true,
	)
}

@(test)
render__tests__failed_builds__a_failed_build_fails_each_frame_and_is_built_again_only_after_running_out_of_memory__case_4_pipeline_out_of_memory :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_failed_build_fails_each_frame_and_is_built_again_only_after_running_out_of_memory(
		t,
		.Pipelines,
		out_of_memory(),
		true,
	)
}

// Reducing the renderer's memory use builds a refused shader again at its
// next use, as the memory freed may let a backend that can't tell running
// out of memory from a refusal build it.
@(test)
render__tests__failed_builds__reducing_memory_use_builds_a_refused_shader_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := mln_style.shared_style_create(style_of(STYLE))
	defer support.arc_release(style)
	pool_ := pool()
	renderer := test_renderer_make(SIZE, &pool_)
	pool_destroy(&pool_)
	defer test_renderer_destroy(&renderer)
	fake_gpu_fail_builds(&renderer.gpu, .Shaders, refused())
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	resize_err := transform_resize(&transform, SIZE)
	testing.expectf(t, resize_err == nil, "resizes: %v", resize_err)
	frame :: proc(renderer: ^Test_Renderer, style: ^mln_style.Shared_Style, transform: ^Transform) -> int {
		parameters := support.arc_create(
			update_parameters(support.arc_clone(style), view_clone(&transform.state.view), .Continuous),
			update_parameters_destroy,
		)
		defer support.arc_release(parameters)
		test_renderer_events_destroy(test_renderer_frame(renderer, parameters))
		created := 0
		for call in renderer.gpu.shader_calls {
			if _, ok := call.(Shader_Call_Create); ok {
				created += 1
			}
		}
		return created
	}
	built := frame(&renderer, style, &transform)
	testing.expect(t, built > 0, "the frame built no shader")
	second := frame(&renderer, style, &transform)
	testing.expectf(t, second == built, "a refused shader built again: %d, not %d", second, built)
	renderer_reduce_memory_use(&renderer.renderer, &renderer.gpu.gpu)
	third := frame(&renderer, style, &transform)
	testing.expectf(t, third == 2 * built, "the refused shaders weren't built again: %d, not %d", third, 2 * built)
}
