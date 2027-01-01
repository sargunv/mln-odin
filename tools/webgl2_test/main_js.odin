package mln_tools_webgl2_test// lint: os-token (a module for browsers alone)

import "base:runtime"
import "core:strings"
import "core:time"

import mln_gl "mln:backends/gl"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import "mln:support"
import web "mln:sys/web"

#assert(mln_builtins.FEATURE_GPU_CONFORMANCE, "build with -define:MLN_BUILTINS_GPU_CONFORMANCE=true")
#assert(mln_gl.FEATURE_TESTING, "build with -define:MLN_TESTING=true")
#assert(mln_engine.HAS_WEBGL && !mln_engine.HAS_WEBGPU, "build with `build.sh wasm --webgl2`")

foreign import mln_webgl2_test "mln_webgl2_test"

@(private, default_calling_convention = "contextless")
foreign mln_webgl2_test {
	// Suspends the module for a turn of the event loop.
	turn_wait :: proc() ---
	// `test_frame` ended: with an error's text, or none.
	test_ended :: proc(error: [^]u8, error_size: i32) ---
}

@(private = "file", default_calling_convention = "contextless")
foreign mln_webgl2_test {
	// How a check ended: with an error's text, or none.
	check_ended :: proc(name: [^]u8, name_size: i32, error: [^]u8, error_size: i32, milliseconds: f64) ---
	// A new `Uint8Array` of the bytes. Owned.
	array_create :: proc(bytes: [^]u8, size: i32) -> web.Object ---
}

main :: proc() {
	context = support.thread_context(support.process_allocator())
	mln_engine.web_start()
}

// Runs every check, each on a backend of its own, whose context goes with it.
@(export, private = "file")
test_run :: proc "c" () {
	context = support.thread_context(support.process_allocator())
	for check in mln_builtins.checks {
		run(check.name, check.check)
	}
	run("wall_quads", mln_builtins.wall_quads)
	run("copied_targets", mln_builtins.copied_targets)
	run("host_writes", proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		return mln_builtins.host_writes(gpu, proc(bytes_: []u8) -> web.Object {
			return array_create(raw_data(bytes_), i32(len(bytes_)))
		})
	})
	run("foreign_ids", proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		other, err := gpu_create()
		if err != nil {
			return mln_gfx.Gpu_Error_Invalid(err.message)
		}
		defer gpu_destroy(other)
		return mln_builtins.foreign_ids(other, gpu)
	})
	run("custom_layers", custom_layers)
	run("imported_textures", proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		return mln_builtins.imported_textures(
			gpu,
			proc(gpu: ^mln_gfx.Gpu, texture: mln_gfx.Texture_Id) -> (id: mln_gfx.Texture_Id, err: mln_gfx.Gpu_Error) {
				again, ok := mln_gl.testing_gl_gpu_import_again(container_of(gpu, mln_gl.Gl_Gpu, "gpu"), texture)
				if !ok {
					return {}, mln_gfx.Gpu_Error_Unknown_Id("texture")
				}
				return again, nil
			},
		)
	})
}

@(private = "file")
run :: proc(name: string, check: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	began := time.tick_now()
	b := strings.builder_make(context.temp_allocator)
	gpu, made_err := gpu_create()
	if made_err != nil {
		strings.write_string(&b, made_err.message)
	} else {
		err := check(gpu)
		if err == nil {
			// WebGL tells of a bad call only once it is asked.
			err = mln_gfx.gpu_flush(gpu, .Until_Done)
		}
		gpu_destroy(gpu)
		if err != nil {
			mln_gfx.gpu_error_format(&b, err)
		}
	}
	took := time.duration_milliseconds(time.tick_since(began))
	check_ended(raw_data(name), i32(len(name)), raw_data(b.buf), i32(len(b.buf)), took)
}

@(private = "file")
custom_layers :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
	Lent :: struct {
		encoder, pass: bool,
	}
	lent: Lent
	mln_builtins.custom_layers(
		gpu,
		{
			call = proc(env: rawptr, value: any) {
				encoder, ok := value.(mln_gl.Custom_Layer_Encoder)
				(^Lent)(env).encoder = ok && encoder.gl != nil && encoder.webgl2 != {}
			},
			env = &lent,
		},
		{
			call = proc(env: rawptr, value: any) {
				pass, ok := value.(mln_gl.Custom_Layer_Pass)
				if !ok || pass.gl == nil {
					return
				}
				vertex_array := i32(-1)
				pass.gl.GetIntegerv(0x85B5, &vertex_array) // GL_VERTEX_ARRAY_BINDING
				(^Lent)(env).pass =
					vertex_array == 0 && pass.webgl2 != {} && pass.framebuffer != 0 && pass.web_framebuffer != {}
			},
			env = &lent,
		},
	) or_return
	if !lent.encoder {
		return mln_gfx.Gpu_Error_Invalid("no WebGL2 context was lent")
	}
	if !lent.pass {
		return mln_gfx.Gpu_Error_Invalid("no WebGL2 pass was lent, on a null vertex array")
	}
	return nil
}

// A backend on a canvas of its own. Free it with `gpu_destroy`.
@(private = "file")
gpu_create :: proc() -> (gpu: ^mln_gfx.Gpu, err: mln_gfx.Error) {
	device := mln_gl.device_make(.High_Performance)
	defer mln_gl.device_destroy(&device)
	made := mln_gl.gl_gpu_make(&device) or_return
	return &new_clone(made).gpu, nil
}

@(private = "file")
gpu_destroy :: proc(gpu: ^mln_gfx.Gpu) {
	self := container_of(gpu, mln_gl.Gl_Gpu, "gpu")
	mln_gl.gl_gpu_destroy(self)
	free(self)
}
