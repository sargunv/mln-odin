package mln_tools_webgpu_test// lint: os-token (a module for browsers alone)

import "base:runtime"
import "core:strings"
import "core:time"

import mln_webgpu "mln:backends/webgpu"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import "mln:support"
import web "mln:sys/web"

#assert(mln_builtins.FEATURE_GPU_CONFORMANCE, "build with -define:MLN_BUILTINS_GPU_CONFORMANCE=true")
#assert(mln_webgpu.FEATURE_TESTING, "build with -define:MLN_TESTING=true")

foreign import mln_webgpu_test "mln_webgpu_test"

@(private, default_calling_convention = "contextless")
foreign mln_webgpu_test {
	// Suspends the module for a turn of the event loop.
	turn_wait :: proc() ---
	// `test_frame` ended: with an error's text, or none.
	test_ended :: proc(error: [^]u8, error_size: i32) ---
}

@(private = "file", default_calling_convention = "contextless")
foreign mln_webgpu_test {
	// The device is there, or why not: an error's text, or none.
	device_ready :: proc(error: [^]u8, size: i32) ---
	// Suspends the module until `queue` has done what was submitted.
	queue_wait :: proc(queue: web.Object) ---
	// How a check ended: with an error's text, or none.
	check_ended :: proc(name: [^]u8, name_size: i32, error: [^]u8, error_size: i32, milliseconds: f64) ---
	// A new `Uint8Array` of the bytes. Owned.
	array_create :: proc(bytes: [^]u8, size: i32) -> web.Object ---
}

// Only the module's one thread reads and writes it.
@(private)
device: mln_webgpu.Device

main :: proc() {
	context = support.thread_context(support.process_allocator())
	mln_engine.web_start()
}

@(export, private = "file")
test_request_device :: proc "c" () {
	context = support.thread_context(support.process_allocator())
	mln_webgpu.device_request(.High_Performance, {
		call = proc(env: rawptr, made: mln_webgpu.Device, err: mln_gfx.Error) {
			device = made
			message := err.message if err != nil else ""
			device_ready(raw_data(message), i32(len(message)))
		},
	})
}

// Runs every check, each on a backend of its own. The page calls it so that it
// may suspend.
@(export, private = "file")
test_run :: proc "c" () {
	context = support.thread_context(support.process_allocator())
	for check in mln_builtins.checks {
		run(check.name, check.check)
	}
	run("wall_quads", mln_builtins.wall_quads)
	run("copied_targets", mln_builtins.copied_targets)
	// Of a format that shaders can't write, whose levels a pass draws.
	run("mipmapped_targets_of bgra8unorm", proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		return mln_builtins.mipmapped_targets_of(gpu, .Bgra8_Unorm)
	})
	run("host_writes", proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		return mln_builtins.host_writes(gpu, proc(bytes_: []u8) -> web.Object {
			return array_create(raw_data(bytes_), i32(len(bytes_)))
		})
	})
	run("foreign_ids", proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		other := gpu_create()
		defer gpu_destroy(other)
		return mln_builtins.foreign_ids(other, gpu)
	})
	run("custom_layers", custom_layers)
	run("imported_textures", proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		return mln_builtins.imported_textures(
			gpu,
			proc(gpu: ^mln_gfx.Gpu, texture: mln_gfx.Texture_Id) -> (id: mln_gfx.Texture_Id, err: mln_gfx.Gpu_Error) {
				return mln_webgpu.testing_web_gpu_import_again(container_of(gpu, mln_webgpu.Web_Gpu, "gpu"), texture)
			},
		)
	})
	run("canvas_frames", canvas_frames)
}

// Lets the device go, after every check and frame.
@(export, private = "file")
test_close :: proc "c" () {
	context = support.thread_context(support.process_allocator())
	mln_webgpu.device_destroy(&device)
}

// Runs tile workers for a session of the module that draws, as `serveTileWorkers` asks.
@(export, private = "file")
test_serve_tile_worker :: proc "c" (session, data_cache_bytes: i32) {
	context = support.thread_context(support.process_allocator())
	mln_engine.web_tile_worker_serve(session, mln_builtins.registry(), data_cache_bytes)
}

@(export, private = "file")
test_panic :: proc "c" () {
	context = support.thread_context(support.process_allocator())
	panic("the page asked for it")
}

@(private = "file")
run :: proc(name: string, check: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	began := time.tick_now()
	gpu := gpu_create()
	err := check(gpu)
	if err == nil {
		// The browser tells of a bad call only once the queue got to it.
		err = mln_gfx.gpu_flush(gpu, .Until_Done)
	}
	gpu_destroy(gpu)
	b := strings.builder_make(context.temp_allocator)
	if err != nil {
		mln_gfx.gpu_error_format(&b, err)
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
	mln_builtins.custom_layers(gpu, {
		call = proc(env: rawptr, value: any) {
			encoder, ok := value.(mln_webgpu.Custom_Layer_Encoder)
			(^Lent)(env).encoder = ok && encoder.device != {} && encoder.queue != {} && encoder.encoder != {}
		},
		env = &lent,
	}, {
		call = proc(env: rawptr, value: any) {
			pass, ok := value.(mln_webgpu.Custom_Layer_Pass)
			(^Lent)(env).pass =
				ok &&
				pass.device != {} &&
				pass.queue != {} &&
				pass.pass != {} &&
				pass.color_format == .Rgba8_Unorm &&
				pass.depth_stencil_format == nil &&
				pass.sample_count == 1
		},
		env = &lent,
	}) or_return
	if !lent.encoder {
		return mln_gfx.Gpu_Error_Invalid("no WebGPU encoder was lent")
	}
	if !lent.pass {
		return mln_gfx.Gpu_Error_Invalid("no WebGPU pass of the target's format was lent")
	}
	return nil
}

// A backend whose `gpu_take_readback` and `gpu_flush` wait when they are asked
// to, as a native backend's do. Free it with `gpu_destroy`.
@(private = "file")
gpu_create :: proc() -> ^mln_gfx.Gpu {
	self := new(mln_webgpu.Web_Gpu)
	self^ = mln_webgpu.web_gpu_make(&device)
	if browser_vtable == nil {
		browser_vtable = self.gpu.vtable
		waiting_vtable = browser_vtable^
		waiting_vtable.flush = flush_waiting
		waiting_vtable.take_readback = take_readback_waiting
	}
	self.gpu.vtable = &waiting_vtable
	return &self.gpu
}

@(private = "file")
gpu_destroy :: proc(gpu: ^mln_gfx.Gpu) {
	self := container_of(gpu, mln_webgpu.Web_Gpu, "gpu")
	mln_webgpu.web_gpu_destroy(self)
	free(self)
}

// The backend's procs, and those with the two that wait. Written with the first
// backend.
@(private = "file")
browser_vtable: ^mln_gfx.Gpu_VTable
@(private = "file")
waiting_vtable: mln_gfx.Gpu_VTable

@(private = "file")
flush_waiting :: proc(gpu: ^mln_gfx.Gpu, wait: mln_gfx.Wait) -> mln_gfx.Gpu_Error {
	browser_vtable.flush(gpu, wait) or_return
	if wait == .No {
		return nil
	}
	queue_wait(mln_webgpu.device_queue(&device))
	// Takes the errors of the work that is done.
	return browser_vtable.flush(gpu, .No)
}

@(private = "file")
take_readback_waiting :: proc(
	gpu: ^mln_gfx.Gpu,
	readback: mln_gfx.Readback_Id,
	wait: mln_gfx.Wait,
	allocator: runtime.Allocator,
) -> (
	texels: Maybe([dynamic]u8),
	err: mln_gfx.Gpu_Error,
) {
	for {
		texels = browser_vtable.take_readback(gpu, readback, wait, allocator) or_return
		if texels != nil || wait == .No {
			return
		}
		turn_wait()
	}
}
