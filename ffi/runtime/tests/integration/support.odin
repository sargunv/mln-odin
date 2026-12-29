#+test
package mln_ffi_runtime_tests_integration

// The harness that the integration tests of `mln:ffi/runtime` share.
//
// Most procs of the harness end the test through `fmt.assertf` and take no `t`.
//
// A runtime's thread, and those of its commands' callbacks, can still free
// memory once the test has its results, so what the harness makes comes from
// `support.process_allocator()`, the allocator of its runtimes too, which the
// results of their commands come from. A test sets
// `context.allocator = support.process_allocator()` right after
// `testkit.begin(t)`, so that what it gives the library and frees of its results
// is from the same one. An error lives in the temp memory of the test's thread.

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

@(private)
EMPTY_STYLE :: `{"version":8,"sources":{},"layers":[]}`

// Options of a runtime whose network status is its own, which starts online.
// Free them with `mln_engine.context_options_destroy`; a string that a test sets
// in them comes from the same `context.allocator`.
@(private, require_results)
online_options :: proc() -> mln_engine.Context_Options {
	allocator := support.process_allocator()
	return {
		network_status = support.arc_create(
			mln_engine.network_status_make(allocator),
			mln_engine.network_status_destroy,
			allocator,
		),
	}
}

// Free it with `test_runtime_destroy`.
@(private, require_results)
support_runtime_ :: proc(loc := #caller_location) -> Test_Runtime {
	options := online_options()
	defer mln_engine.context_options_destroy(&options)
	return {runtime_make(&options, loc)}
}

// A runtime that shuts down fully when the test ends: once every map, and
// every render session that holds one, has let go, which a dropped handle
// only starts. A session still freeing its GPU objects when the test binary
// exits can call into a Vulkan layer or driver that the exit unloaded.
//
// `&runtime_` is a `^mln_runtime.Runtime`. A movable value.
@(private)
Test_Runtime :: struct {
	using runtime: mln_runtime.Runtime, // Owned.
}

// Releases the runtime, trying again while a map, or a session holding one,
// hasn't let go yet, which nothing reports, so a test that leaks one hangs
// here; waits until it shut down, unless the test released it already; and
// drops the handle.
@(private)
test_runtime_destroy :: proc(self: ^Test_Runtime) {
	if self.shared == nil {
		return
	}
	defer mln_runtime.runtime_destroy(&self.runtime)
	for {
		// The errors of a wait of many turns.
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		reply, released := reply_waiter_pair(struct {})
		err := mln_runtime.runtime_release(&self.runtime, reply)
		if err == nil {
			_, end := reply_waiter_wait(released)
			fmt.assertf(end == nil, "the runtime shuts down: %s", end.message if end != nil else "")
			return
		}
		reply_waiter_destroy(&released)
		if !strings.contains(err.message, "maps first") {
			// Released by the test already.
			return
		}
		// Refused while a map, or a session holding one, hasn't
		// let go yet, which nothing reports: a test that leaks one
		// hangs here.
		thread.yield()
	}
}

// Options of a 256 by 256 map. They own no memory.
@(private, require_results)
map_options :: proc() -> mln_runtime.Map_Options {
	options := mln_runtime.MAP_OPTIONS_DEFAULT
	options.map_.size = {256, 256}
	return options
}

// Takes ownership of `options`, whose strings come from `context.allocator`.
// Free the map with `mln_runtime.map_destroy`; `created` waits for its creation.
@(private, require_results)
create_map :: proc(
	runtime_: ^mln_runtime.Runtime,
	options: mln_runtime.Map_Options,
	loc := #caller_location,
) -> (
	map_: mln_runtime.Map,
	created: Reply_Waiter(mln_runtime.Applied),
) {
	reply, created_ := reply_waiter_pair(mln_runtime.Applied)
	made, err := mln_runtime.runtime_create_map(runtime_, options, reply)
	expect_ok(err, loc)
	return made, created_
}

// A map of `options` that the runtime has built. Takes ownership of `options`,
// as `create_map` does. Free it with `mln_runtime.map_destroy`.
@(private, require_results)
map_with :: proc(
	runtime_: ^mln_runtime.Runtime,
	options: mln_runtime.Map_Options,
	loc := #caller_location,
) -> mln_runtime.Map {
	made, created := create_map(runtime_, options, loc)
	_, err := reply_waiter_wait(created, loc)
	expect_ok(err, loc)
	return made
}

// A map that the runtime has built. Free it with `mln_runtime.map_destroy`.
@(private, require_results)
map_ :: proc(runtime_: ^mln_runtime.Runtime, loc := #caller_location) -> mln_runtime.Map {
	return map_with(runtime_, map_options(), loc)
}

// A style of one background of `color`, whose changes don't transition. Text in
// memory from `allocator`.
@(private, require_results)
solid_style :: proc(color: string, allocator := context.temp_allocator) -> string {
	return strings.concatenate(
		{
			`{"version":8,"transition":{"duration":0,"delay":0},"sources":{},"layers":[{"id":"bg","type":"background","paint":{"background-color":"`,
			color,
			`"}}]}`,
		},
		allocator,
	)
}

// A 256 by 256 map of `mode` that draws `solid_style`'s `color`. A
// session that attaches sizes it to its target. Free it with
// `mln_runtime.map_destroy`.
@(private, require_results)
solid_map :: proc(
	runtime_: ^mln_runtime.Runtime,
	mode: mln_engine.Map_Mode,
	color: string,
	loc := #caller_location,
) -> mln_runtime.Map {
	options := map_options()
	options.map_.map_mode = mode
	made := map_with(runtime_, options, loc)
	wait(command(&made, mln_runtime.map_set_style_json, solid_style(color)), loc)
	return made
}

// The backend that `MLN_RENDER_BACKEND` names (`webgpu`, `metal`, `vulkan`,
// `d3d12`, `gl` or `gl-desktop`), with the options its devices are made
// with, or none (`ok` false) without it.
@(private, require_results)
selected_backend :: proc() -> (backend: mln_gfx.Type, options: mln_engine.Device_Options, ok: bool) {
	err: mln_style.Error
	backend, options, ok, err = mln_engine.backend_from_env()
	fmt.assertf(err == nil, "valid MLN_RENDER_BACKEND: %s", err.message if err != nil else "")
	return backend, options, ok
}

// Whether the tests may make devices of `backend`: without
// `MLN_RENDER_BACKEND`, every backend, and with it, the one it names.
@(private, require_results)
backend_selected :: proc(backend: mln_gfx.Type) -> bool {
	selected, _, ok := selected_backend()
	return !ok || selected == backend
}

// The device the tests render on: one of the backend that
// `MLN_RENDER_BACKEND` names, or without it nil, the platform's default. A
// target takes it over; free one that reaches none with
// `mln_engine.target_device_destroy`.
@(private, require_results)
test_device :: proc() -> Maybe(mln_engine.Target_Device) {
	backend, options, ok := selected_backend()
	if !ok {
		return nil
	}
	device, err := mln_engine.target_device_with_backend(backend, options, support.process_allocator())
	fmt.assertf(err == nil, "a device of MLN_RENDER_BACKEND's backend: %s", err.message if err != nil else "")
	return device
}

// Whether this machine has the device that the tests render on (`test_device`), for the
// second line of every test that attaches a target to it:
// `if !testkit.require_device(t, has_device()) do return`. Only a machine without one
// skips the test: a device that fails otherwise fails it as it attaches.
@(private, require_results)
has_device :: proc() -> bool {
	device: mln_engine.Target_Device
	err: mln_style.Error
	if backend, options, selected := selected_backend(); selected {
		device, err = mln_engine.target_device_with_backend(backend, options, support.process_allocator())
	} else {
		device, err = mln_engine.target_device_make(mln_engine.DEVICE_OPTIONS_DEFAULT, support.process_allocator())
	}
	if err != nil {
		return err.kind != .Unsupported
	}
	mln_engine.target_device_destroy(&device)
	return true
}

// An offscreen target of `size` on `test_device`. The attach takes it over;
// free one that reaches none with `mln_engine.map_target_destroy`.
@(private, require_results)
offscreen :: proc(size: mln_style.Size) -> mln_engine.Map_Target {
	return mln_engine.Map_Target_Offscreen{size = size, device = test_device()}
}

// A device of `backend`; `ok` is false where this build, machine, or
// `MLN_RENDER_BACKEND` leaves it out. Free it with
// `mln_engine.target_device_destroy`.
@(private, require_results)
device_of :: proc(backend: mln_gfx.Type) -> (device: mln_engine.Target_Device, ok: bool) {
	return device_with(backend, mln_engine.DEVICE_OPTIONS_DEFAULT)
}

// A device of `backend` made with `options`; `ok` is false where this build,
// machine, or `MLN_RENDER_BACKEND` leaves it out. Free it with
// `mln_engine.target_device_destroy`.
@(private, require_results)
device_with :: proc(
	backend: mln_gfx.Type,
	options: mln_engine.Device_Options,
) -> (
	device: mln_engine.Target_Device,
	ok: bool,
) {
	if !backend_selected(backend) {
		return
	}
	made, err := mln_engine.target_device_with_backend(backend, options, support.process_allocator())
	if err == nil {
		return made, true
	}
	name := mln_gfx.type_debug_names[backend]
	if err.kind == .Unsupported {
		fmt.eprintfln("skipped: no %s device with %v: %s", name, options, err.message)
		return
	}
	fmt.panicf("a %s device with %v: %s", name, options, err.message)
}

// The pixel at `x`, `y`.
@(private, require_results)
pixel :: proc(image: ^mln_style.Premultiplied_Image, x, y: u32) -> [4]u8 {
	offset := int(y) * mln_style.bitmap_image_stride(image) + int(x) * 4
	channels: [4]u8
	copy(channels[:], image.data[offset:offset + 4])
	return channels
}

// The pixel in the image's center.
@(private, require_results)
center_pixel :: proc(image: ^mln_style.Premultiplied_Image) -> [4]u8 {
	return pixel(image, image.size.width / 2, image.size.height / 2)
}

// The premultiplied RGBA of the center pixel of the frame that `map_`
// rendered last.
@(private, require_results)
drawn_center :: proc(map_: ^mln_runtime.Map, loc := #caller_location) -> [4]u8 {
	image := wait(command(map_, mln_runtime.map_read_texture), loc)
	defer mln_style.bitmap_image_destroy(&image)
	return center_pixel(&image)
}

// A style centered on 10° N, 20° E at zoom 12 and pitch 60, over the
// terrain of `serve_level_dem`'s tiles.
@(private)
LEVEL_TERRAIN_STYLE :: `{"version":8,"center":[20,10],"zoom":12,"pitch":60,"terrain":{"source":"dem"},"sources":{"dem":{"type":"raster-dem","tiles":["custom://dem/{z}/{x}/{y}.png"],"maxzoom":0}},"layers":[{"id":"bg","type":"background","paint":{"background-color":"#ff0000"}}]}`

// Answers every resource request of `runtime_` with a DEM tile of ground
// 1000 m high everywhere, in the Mapbox encoding:
// (1 · 65536 + 173 · 256 + 176) · 0.1 − 10000.
@(private)
serve_level_dem :: proc(runtime_: ^mln_runtime.Runtime, loc := #caller_location) {
	allocator := support.process_allocator()
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {4, 4}, allocator)
	defer mln_style.bitmap_image_destroy(&image)
	for offset := 0; offset < len(image.data); offset += 4 {
		copy(image.data[offset:offset + 4], []u8{1, 173, 176, 255})
	}
	dem: mln_engine.Data = mln_wire.shared_bytes_create(mln_engine.encode_png(&image, allocator), allocator)
	provider := mln_engine.resource_provider_from_closure(
		support.closure_create(dem, proc(env: rawptr, request: mln_engine.Resource_Request) {
				data := support.arc_clone((^mln_engine.Data)(env)^)
				_ = mln_engine.resource_request_respond(
					request,
					mln_engine.response_ok(data, support.process_allocator()),
				)
			}, proc(env: ^mln_engine.Data) {
				support.arc_release(env^)
			}, allocator),
		allocator,
	)
	wait(command(runtime_, mln_runtime.runtime_set_resource_provider, provider), loc)
}

// A 256 by 256 still map of `LEVEL_TERRAIN_STYLE` on `runtime_`, which
// `serve_level_dem` serves, whose center the terrain doesn't clamp, so
// it stays at sea level, with an attached offscreen target. It has drawn none
// yet. Free it with `mln_runtime.map_destroy`.
@(private, require_results)
level_terrain_map :: proc(runtime_: ^mln_runtime.Runtime, loc := #caller_location) -> mln_runtime.Map {
	options := map_options()
	options.map_.map_mode = .Static
	options.map_.center_clamped_to_ground = false
	made := map_with(runtime_, options, loc)
	wait(command(&made, mln_runtime.map_set_style_json, LEVEL_TERRAIN_STYLE), loc)
	target := offscreen({256, 256})
	wait(command(&made, mln_runtime.map_attach_target, target, mln_runtime.Attach_Options{}), loc)
	return made
}

// A receiver paired with a `mln_runtime.Reply` for tests that inspect or await
// an asynchronous command's result later.
//
// `reply_waiter_wait` uses it up; free one that no test waits for with
// `reply_waiter_destroy`. A movable value; the zero value waits for nothing.
@(private)
Reply_Waiter :: struct($T: typeid) {
	receiver: support.Receiver(Reply_Waiter_Item(T)), // Owned.
}

// What the callback sends: the command's result, its error a clone from
// `support.process_allocator()`, with what drops a value that nobody takes.
@(private = "file")
Reply_Waiter_Item :: struct($T: typeid) {
	result:    mln_runtime.Reply_Result(T), // Owned.
	destroy_t: proc(value: ^T), // nil: `T` owns nothing.
}

@(private = "file")
reply_waiter_item_destroy :: proc(item: ^Reply_Waiter_Item($T)) {
	allocator := support.process_allocator()
	if item.result.err == nil && item.destroy_t != nil {
		context.allocator = allocator
		item.destroy_t(&item.result.value)
	}
	mln_style.error_destroy(&item.result.err, allocator)
	item^ = {}
}

// `reply` goes to a command, or to `mln_runtime.reply_destroy`; free `waiter`
// as `Reply_Waiter` says. `destroy_t` drops a value that the test never takes: nil
// when `T` owns nothing, or when the test takes it.
@(private, require_results)
reply_waiter_pair :: proc(
	$T: typeid,
	destroy_t: proc(value: ^T) = nil,
) -> (
	reply: mln_runtime.Reply(T),
	waiter: Reply_Waiter(T),
) {
	Captures :: struct {
		sender:    support.Sender(Reply_Waiter_Item(T)), // Owned.
		destroy_t: proc(value: ^T),
	}
	allocator := support.process_allocator()
	destroy_item :: proc(item: ^Reply_Waiter_Item(T)) {reply_waiter_item_destroy(item)}
	sender, receiver := support.channel_make(Reply_Waiter_Item(T), destroy_item, allocator)
	reply = mln_runtime.reply_callback(
		support.task_make(Captures{sender, destroy_t}, proc(c_: ^Captures, result: mln_runtime.Reply_Result(T)) {
				_ = support.sender_send(c_.sender, Reply_Waiter_Item(T){result_keep(result), c_.destroy_t})
			}, proc(c_: ^Captures) {support.sender_destroy(&c_.sender)}, allocator),
	)
	return reply, {receiver}
}

// Waits for the command's result, and ends the test when the reply dropped
// without running. Takes ownership of `self`; the caller owns `value`.
@(private)
reply_waiter_wait :: proc(self: Reply_Waiter($T), loc := #caller_location) -> (value: T, err: mln_style.Error) {
	self := self
	item, ok := support.receiver_recv(self.receiver)
	reply_waiter_destroy(&self)
	fmt.assertf(ok, "the reply completes", loc = loc)
	return result_take(item.result)
}

// The command's result without waiting, whose value the caller owns, and whose
// error is in temp memory. While `ok` is false, `disconnected` says whether the
// reply is gone, so that no result can come.
@(private, require_results)
reply_waiter_try_recv :: proc(
	self: ^Reply_Waiter($T),
) -> (
	result: mln_runtime.Reply_Result(T),
	ok: bool,
	disconnected: bool,
) {
	item: Reply_Waiter_Item(T)
	item, ok, disconnected = support.receiver_try_recv(self.receiver)
	result.value, result.err = result_take(item.result)
	return result, ok, disconnected
}

// Drops a result that came already, and lets one that comes later go to nobody.
@(private)
reply_waiter_destroy :: proc(self: ^Reply_Waiter($T)) {
	support.receiver_destroy(&self.receiver)
}

// Sends a command whose completion the test will check later. `f`, which this
// borrows, takes ownership of its `reply`:
//
//	applied := start(
//		support.Closure(proc(env: rawptr, reply: mln_runtime.Reply(mln_runtime.Applied)) -> mln_style.Error) {
//			call = proc(env: rawptr, reply: mln_runtime.Reply(mln_runtime.Applied)) -> mln_style.Error {
//				return mln_runtime.map_request_repaint((^mln_runtime.Map)(env), reply)
//			},
//			env = &map_,
//		},
//	)
//
// `destroy_t` is `reply_waiter_pair`'s.
@(private, require_results)
start :: proc(
	f: support.Closure(proc(env: rawptr, reply: mln_runtime.Reply($T)) -> mln_style.Error),
	destroy_t: proc(value: ^T) = nil,
	loc := #caller_location,
) -> Reply_Waiter(T) {
	reply, waiter := reply_waiter_pair(T, destroy_t)
	expect_ok(f.call(f.env, reply), loc)
	return waiter
}

// Sends a command with a fresh `mln_runtime.Reply` and returns its completion
// result, whose `value` the caller owns. Borrows `f`, as `start` does.
@(private)
send :: proc(
	f: support.Closure(proc(env: rawptr, reply: mln_runtime.Reply($T)) -> mln_style.Error),
	loc := #caller_location,
) -> (
	value: T,
	err: mln_style.Error,
) {
	reply, waiter := reply_waiter_pair(T)
	if refused := f.call(f.env, reply); refused != nil {
		reply_waiter_destroy(&waiter)
		return {}, refused
	}
	return reply_waiter_wait(waiter, loc)
}

// The result of a command that was sent, which the caller owns. Borrows `f`, as
// `start` does.
@(private)
wait :: proc(
	f: support.Closure(proc(env: rawptr, reply: mln_runtime.Reply($T)) -> mln_style.Error),
	loc := #caller_location,
) -> T {
	value, err := send(f, loc)
	expect_ok(err, loc)
	return value
}

// The error a command that was sent completes with, in temp memory. Borrows
// `f`, as `start` does.
@(private)
wait_err :: proc(
	f: support.Closure(proc(env: rawptr, reply: mln_runtime.Reply($T)) -> mln_style.Error),
	loc := #caller_location,
) -> mln_style.Error {
	_, err := reply_waiter_wait(start(f, nil, loc), loc)
	fmt.assertf(err != nil, "unwrap_err: the command succeeded", loc = loc)
	return err
}

// Attaches `target` to `map_` with `mln_runtime.map_attach_target_with`, whose
// `on_claim` gets `data`. The test checks the completion later.
@(private, require_results)
start_attach_with :: proc(
	map_: ^mln_runtime.Map,
	target: mln_engine.Map_Target,
	options: mln_runtime.Attach_Options,
	on_claim: proc(id, claim_order: u64, data: ^$D),
	data: ^D,
	loc := #caller_location,
) -> Reply_Waiter(struct {}) {
	reply, waiter := reply_waiter_pair(struct {})
	expect_ok(mln_runtime.map_attach_target_with(map_, target, options, reply, on_claim, data), loc)
	return waiter
}

// A closure of a command and its arguments, which `wait`, `send`, `start` and
// `wait_err` take:
//
// 	wait(command(&map_, mln_runtime.map_set_style_json, json))
//
// `subject` is the `^mln_runtime.Map`, `^mln_runtime.Runtime` or
// `^mln_runtime.Offline` that the command takes, exactly (`&session.map_`,
// `&runtime_.runtime`), and outlives the send. The closure lives in temp memory and
// runs once: the command takes over an argument that it owns.
@(private)
command :: proc {
	command_0,
	command_1,
	command_2,
	command_3,
}

@(private, require_results)
command_0 :: proc(
	subject: ^$S,
	f: proc(subject: ^S, reply: mln_runtime.Reply($T)) -> mln_style.Error,
) -> support.Closure(proc(env: rawptr, reply: mln_runtime.Reply(T)) -> mln_style.Error) {
	Env :: struct {
		subject: ^S,
		f:       proc(subject: ^S, reply: mln_runtime.Reply(T)) -> mln_style.Error,
	}
	env := new(Env, context.temp_allocator)
	env^ = {subject, f}
	return {call = proc(env: rawptr, reply: mln_runtime.Reply(T)) -> mln_style.Error {
			bound := (^Env)(env)
			return bound.f(bound.subject, reply)
		}, env = env}
}

@(private, require_results)
command_1 :: proc(
	subject: ^$S,
	f: proc(subject: ^S, a: $A, reply: mln_runtime.Reply($T)) -> mln_style.Error,
	a: A,
) -> support.Closure(proc(env: rawptr, reply: mln_runtime.Reply(T)) -> mln_style.Error) {
	Env :: struct {
		subject: ^S,
		f:       proc(subject: ^S, a: A, reply: mln_runtime.Reply(T)) -> mln_style.Error,
		a:       A,
	}
	env := new(Env, context.temp_allocator)
	env^ = {subject, f, a}
	return {call = proc(env: rawptr, reply: mln_runtime.Reply(T)) -> mln_style.Error {
			bound := (^Env)(env)
			return bound.f(bound.subject, bound.a, reply)
		}, env = env}
}

@(private, require_results)
command_2 :: proc(
	subject: ^$S,
	f: proc(subject: ^S, a: $A, b: $B, reply: mln_runtime.Reply($T)) -> mln_style.Error,
	a: A,
	b: B,
) -> support.Closure(proc(env: rawptr, reply: mln_runtime.Reply(T)) -> mln_style.Error) {
	Env :: struct {
		subject: ^S,
		f:       proc(subject: ^S, a: A, b: B, reply: mln_runtime.Reply(T)) -> mln_style.Error,
		a:       A,
		b:       B,
	}
	env := new(Env, context.temp_allocator)
	env^ = {subject, f, a, b}
	return {call = proc(env: rawptr, reply: mln_runtime.Reply(T)) -> mln_style.Error {
			bound := (^Env)(env)
			return bound.f(bound.subject, bound.a, bound.b, reply)
		}, env = env}
}

@(private, require_results)
command_3 :: proc(
	subject: ^$S,
	f: proc(subject: ^S, a: $A, b: $B, c_: $C, reply: mln_runtime.Reply($T)) -> mln_style.Error,
	a: A,
	b: B,
	c_: C,
) -> support.Closure(proc(env: rawptr, reply: mln_runtime.Reply(T)) -> mln_style.Error) {
	Env :: struct {
		subject: ^S,
		f:       proc(subject: ^S, a: A, b: B, c_: C, reply: mln_runtime.Reply(T)) -> mln_style.Error,
		a:       A,
		b:       B,
		c_:      C,
	}
	env := new(Env, context.temp_allocator)
	env^ = {subject, f, a, b, c_}
	return {call = proc(env: rawptr, reply: mln_runtime.Reply(T)) -> mln_style.Error {
			bound := (^Env)(env)
			return bound.f(bound.subject, bound.a, bound.b, bound.c_, reply)
		}, env = env}
}

// Runs `f` on the runtime's thread, with the captures `captured`, if any, and
// the engine's map. Takes ownership of `captured`, which `release` drops once
// `f` ran or never will. `destroy_r` drops a result that the test never takes;
// `f` may have none.
@(private)
start_with_core :: proc {
	start_with_core_value,
	start_with_core_plain,
	start_with_core_bare,
	start_with_core_bare_plain,
}

@(private, require_results)
start_with_core_value :: proc(
	map_: ^mln_runtime.Map,
	captured: $D,
	f: proc(captured: ^D, core: ^mln_engine.Map) -> $R,
	release: proc(captured: ^D) = nil,
	destroy_r: proc(value: ^R) = nil,
	loc := #caller_location,
) -> Reply_Waiter(R) {
	return start_core_task(map_, core_task(captured, f, release), destroy_r, loc)
}

@(private, require_results)
start_with_core_plain :: proc(
	map_: ^mln_runtime.Map,
	captured: $D,
	f: proc(captured: ^D, core: ^mln_engine.Map),
	release: proc(captured: ^D) = nil,
	loc := #caller_location,
) -> Reply_Waiter(struct {}) {
	return start_core_task(map_, core_task(captured, f, release), nil, loc)
}

@(private, require_results)
start_with_core_bare :: proc(
	map_: ^mln_runtime.Map,
	f: proc(core: ^mln_engine.Map) -> $R,
	destroy_r: proc(value: ^R) = nil,
	loc := #caller_location,
) -> Reply_Waiter(R) {
	return start_core_task(map_, core_task(f), destroy_r, loc)
}

@(private, require_results)
start_with_core_bare_plain :: proc(
	map_: ^mln_runtime.Map,
	f: proc(core: ^mln_engine.Map),
	loc := #caller_location,
) -> Reply_Waiter(struct {}) {
	return start_core_task(map_, core_task(f), nil, loc)
}

@(private = "file", require_results)
start_core_task :: proc(
	map_: ^mln_runtime.Map,
	task: support.Task(^mln_runtime.Map_With_Core_Call($R)),
	destroy_r: proc(value: ^R),
	loc: runtime.Source_Code_Location,
) -> Reply_Waiter(R) {
	reply, waiter := reply_waiter_pair(R, destroy_r)
	expect_ok(mln_runtime.map_with_core(map_, task, reply, destroy_r), loc)
	return waiter
}

// `start_with_core`, and waits for the result, which the caller owns.
@(private)
wait_with_core :: proc {
	wait_with_core_value,
	wait_with_core_plain,
	wait_with_core_bare,
	wait_with_core_bare_plain,
}

@(private)
wait_with_core_value :: proc(
	map_: ^mln_runtime.Map,
	captured: $D,
	f: proc(captured: ^D, core: ^mln_engine.Map) -> $R,
	release: proc(captured: ^D) = nil,
	destroy_r: proc(value: ^R) = nil,
	loc := #caller_location,
) -> R {
	value, err := reply_waiter_wait(start_with_core_value(map_, captured, f, release, destroy_r, loc), loc)
	expect_ok(err, loc)
	return value
}

@(private)
wait_with_core_plain :: proc(
	map_: ^mln_runtime.Map,
	captured: $D,
	f: proc(captured: ^D, core: ^mln_engine.Map),
	release: proc(captured: ^D) = nil,
	loc := #caller_location,
) {
	_, err := reply_waiter_wait(start_with_core_plain(map_, captured, f, release, loc), loc)
	expect_ok(err, loc)
}

@(private)
wait_with_core_bare :: proc(
	map_: ^mln_runtime.Map,
	f: proc(core: ^mln_engine.Map) -> $R,
	destroy_r: proc(value: ^R) = nil,
	loc := #caller_location,
) -> R {
	value, err := reply_waiter_wait(start_with_core_bare(map_, f, destroy_r, loc), loc)
	expect_ok(err, loc)
	return value
}

@(private)
wait_with_core_bare_plain :: proc(map_: ^mln_runtime.Map, f: proc(core: ^mln_engine.Map), loc := #caller_location) {
	_, err := reply_waiter_wait(start_with_core_bare_plain(map_, f, loc), loc)
	expect_ok(err, loc)
}

// `start_with_core`, whose end nobody waits for.
@(private)
post_with_core :: proc(
	map_: ^mln_runtime.Map,
	captured: $D,
	f: proc(captured: ^D, core: ^mln_engine.Map),
	release: proc(captured: ^D) = nil,
	loc := #caller_location,
) {
	expect_ok(
		mln_runtime.map_with_core(map_, core_task(captured, f, release), mln_runtime.reply_ignore(struct {}), nil),
		loc,
	)
}

@(private = "file")
core_task :: proc {
	core_task_value,
	core_task_plain,
	core_task_bare,
	core_task_bare_plain,
}

@(private = "file", require_results)
core_task_value :: proc(
	captured: $D,
	f: proc(captured: ^D, core: ^mln_engine.Map) -> $R,
	release: proc(captured: ^D),
) -> support.Task(^mln_runtime.Map_With_Core_Call(R)) {
	Call :: struct {
		captured: D,
		f:        proc(captured: ^D, core: ^mln_engine.Map) -> R,
		release:  proc(captured: ^D),
	}
	return support.task_make(
		Call{captured, f, release},
		proc(own: ^Call, call: ^mln_runtime.Map_With_Core_Call(R)) {call.value = own.f(&own.captured, call.map_)},
		proc(own: ^Call) {
			if own.release != nil {
				own.release(&own.captured)
			}
		},
		support.process_allocator(),
	)
}

@(private = "file", require_results)
core_task_plain :: proc(
	captured: $D,
	f: proc(captured: ^D, core: ^mln_engine.Map),
	release: proc(captured: ^D),
) -> support.Task(^mln_runtime.Map_With_Core_Call(struct {})) {
	Call :: struct {
		captured: D,
		f:        proc(captured: ^D, core: ^mln_engine.Map),
		release:  proc(captured: ^D),
	}
	return support.task_make(
		Call{captured, f, release},
		proc(own: ^Call, call: ^mln_runtime.Map_With_Core_Call(struct {})) {own.f(&own.captured, call.map_)},
		proc(own: ^Call) {
			if own.release != nil {
				own.release(&own.captured)
			}
		},
		support.process_allocator(),
	)
}

@(private = "file", require_results)
core_task_bare :: proc(f: proc(core: ^mln_engine.Map) -> $R) -> support.Task(^mln_runtime.Map_With_Core_Call(R)) {
	Call :: struct {
		f: proc(core: ^mln_engine.Map) -> R,
	}
	return support.task_make(Call{f}, proc(own: ^Call, call: ^mln_runtime.Map_With_Core_Call(R)) {
			call.value = own.f(call.map_)
		}, support.process_allocator())
}

@(private = "file", require_results)
core_task_bare_plain :: proc(
	f: proc(core: ^mln_engine.Map),
) -> support.Task(^mln_runtime.Map_With_Core_Call(struct {})) {
	Call :: struct {
		f: proc(core: ^mln_engine.Map),
	}
	return support.task_make(Call{f}, proc(own: ^Call, call: ^mln_runtime.Map_With_Core_Call(struct {})) {
			own.f(call.map_)
		}, support.process_allocator())
}

// Ends the test when `err` isn't nil.
@(private)
expect_ok :: proc(err: mln_style.Error, loc := #caller_location) {
	if err == nil {
		return
	}
	b := strings.builder_make(context.temp_allocator)
	mln_style.error_format(&b, err)
	fmt.panicf("unwrap: %v: %s", err.kind, strings.to_string(b), loc = loc)
}

// Expects an error of `kind`: a nil `err` fails the test too.
@(private)
expect_kind :: proc(
	t: ^testing.T,
	err: mln_style.Error,
	kind: mln_style.Error_Kind,
	what := "",
	loc := #caller_location,
) -> bool {
	if err == nil {
		testing.expectf(t, false, "%s: no error, expected %v", what, kind, loc = loc)
		return false
	}
	return testing.expectf(
		t,
		err.kind == kind,
		"%s: %v (%s), expected %v",
		what,
		err.kind,
		err.message,
		kind,
		loc = loc,
	)
}

// Expects that the text of `err`, which must not be nil, contains `text`.
@(private)
expect_message :: proc(t: ^testing.T, err: mln_style.Error, text: string, loc := #caller_location) -> bool {
	if err == nil {
		testing.expectf(t, false, "no error, expected one with %q", text, loc = loc)
		return false
	}
	return testing.expectf(t, strings.contains(err.message, text), "%s", err.message, loc = loc)
}

// The end of a test of a panic, which ends the process: the test `name` runs
// its body only in a child process (`testkit.in_child_run()`), which must die
// with `message`.
@(private)
expect_child_panics :: proc(t: ^testing.T, name, message: string, loc := #caller_location) {
	run, ok := testkit.child_run(t, {name}, loc = loc)
	if !ok {
		return
	}
	testing.expectf(t, !run.exited || run.exit_code != 0, "the child passed:\n%s", run.output, loc = loc)
	testing.expectf(t, strings.contains(run.output, message), "the child printed:\n%s", run.output, loc = loc)
}

// The origin of a frame that the host demanded with `token`.
@(private, require_results)
host :: proc "contextless" (token: u64) -> mln_engine.Demand_Origin {
	return token
}

@(private)
expect_end :: proc(
	t: ^testing.T,
	result: ^mln_engine.Frame_Result,
	origin: mln_engine.Demand_Origin,
	disposition: mln_engine.Frame_Disposition,
	what := "",
	loc := #caller_location,
) -> bool {
	return testing.expectf(
		t,
		result.origin == origin && result.disposition == disposition,
		"%s: a frame of %v finished as %v, expected %v and %v",
		what,
		result.origin,
		result.disposition,
		origin,
		disposition,
		loc = loc,
	)
}

// Borrowed: valid as long as `result`.
@(private, require_results)
frame_view :: proc(result: ^mln_engine.Frame_Result, loc := #caller_location) -> ^mln_engine.Map_View {
	view, ok := &result.view.?
	fmt.assertf(ok, "unwrap: the frame has no view", loc = loc)
	return view
}

@(private)
demand_frame :: proc(map_: ^mln_runtime.Map, mode: mln_engine.Demand_Mode, token: u64, loc := #caller_location) {
	expect_ok(mln_runtime.map_demand_frame(map_, mln_engine.Frame_Demand{mode = mode, token = token}), loc)
}

// Free the list with `frame_results_destroy`.
@(private, require_results)
drain_frame_results :: proc(map_: ^mln_runtime.Map, loc := #caller_location) -> [dynamic]mln_engine.Frame_Result {
	results, err := mln_runtime.map_drain_frame_results(map_)
	expect_ok(err, loc)
	return results
}

@(private)
extend_with_frame_results :: proc(
	results: ^[dynamic]mln_engine.Frame_Result,
	map_: ^mln_runtime.Map,
	loc := #caller_location,
) {
	drained := drain_frame_results(map_, loc)
	defer delete(drained)
	append(results, ..drained[:])
}

// Free it with `mln_engine.map_snapshot_destroy`.
@(private, require_results)
snapshot :: proc(map_: ^mln_runtime.Map, loc := #caller_location) -> mln_engine.Map_Snapshot {
	snapshot_, err := mln_runtime.map_snapshot(map_)
	expect_ok(err, loc)
	return snapshot_
}

@(private, require_results)
snapshot_update_generation :: proc(map_: ^mln_runtime.Map, loc := #caller_location) -> u64 {
	snapshot_ := snapshot(map_, loc)
	defer mln_engine.map_snapshot_destroy(&snapshot_)
	return snapshot_.update_generation
}

@(private, require_results)
snapshot_extent :: proc(map_: ^mln_runtime.Map, loc := #caller_location) -> mln_engine.Logical_Extent {
	snapshot_ := snapshot(map_, loc)
	defer mln_engine.map_snapshot_destroy(&snapshot_)
	return snapshot_.view.extent
}

// It owns nothing.
@(private, require_results)
render_snapshot :: proc(map_: ^mln_runtime.Map, loc := #caller_location) -> mln_runtime.Render_Session_Snapshot {
	snapshot_, ok, err := mln_runtime.map_render_snapshot(map_)
	expect_ok(err, loc)
	fmt.assertf(ok, "unwrap: the map has no target", loc = loc)
	return snapshot_
}

// Borrows `options`. Free the runtime with `mln_runtime.runtime_destroy`.
@(private, require_results)
runtime_make :: proc(options: ^mln_engine.Context_Options, loc := #caller_location) -> mln_runtime.Runtime {
	runtime_, err := mln_runtime.runtime_make(options, support.process_allocator())
	expect_ok(err, loc)
	return runtime_
}

// A number or a flag that a test shares with its callbacks. Each holder has a
// strong reference; release one with `support.arc_release`. Crosses threads.
@(private)
Shared_Atomic :: struct($T: typeid) {
	using arc: support.Arc,
	value:     T, // atomic
}

@(private, require_results)
atomic_create :: proc(value: $T) -> ^Shared_Atomic(T) {
	return support.arc_create(Shared_Atomic(T){value = value}, support.process_allocator())
}

@(private, require_results)
atomic_load :: proc(self: ^Shared_Atomic($T)) -> T {
	return sync.atomic_load_explicit(&self.value, .Seq_Cst)
}

@(private)
atomic_store :: proc(self: ^Shared_Atomic($T), value: T) {
	sync.atomic_store_explicit(&self.value, value, .Seq_Cst)
}

// The value before.
@(private)
atomic_swap :: proc(self: ^Shared_Atomic($T), value: T) -> T {
	return sync.atomic_exchange_explicit(&self.value, value, .Seq_Cst)
}

// The value before.
@(private)
atomic_add :: proc(self: ^Shared_Atomic(int), n: int) -> int {
	return sync.atomic_add_explicit(&self.value, n, .Seq_Cst)
}

// A list to which a test's callbacks add. Each holder has a strong reference;
// release one with `support.arc_release`. The items own nothing that the list
// frees. Crosses threads.
@(private)
Shared_List :: struct($T: typeid) {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	items:     [dynamic]T, // guarded by mutex. Owned.
}

@(private, require_results)
shared_list_create :: proc($T: typeid) -> ^Shared_List(T) {
	destroy :: proc(self: ^Shared_List(T)) {
		delete(self.items)
	}
	allocator := support.process_allocator()
	return support.arc_create(Shared_List(T){items = make([dynamic]T, allocator)}, destroy, allocator)
}

@(private)
shared_list_push :: proc(self: ^Shared_List($T), item: T) {
	if sync.guard(&self.mutex) {
		append(&self.items, item)
	}
}

// A copy of the items so far, in temp memory.
@(private, require_results)
shared_list_items :: proc(self: ^Shared_List($T)) -> []T {
	sync.guard(&self.mutex)
	return slice.clone(self.items[:], context.temp_allocator)
}

// A reply's result that outlives the callback it came to, which only borrows
// the error: the same value, with a copy of the error, which `result_take`
// frees. A test sends it over a `result_channel`.
@(private, require_results)
result_keep :: proc(result: mln_runtime.Reply_Result($T)) -> mln_runtime.Reply_Result(T) {
	return {value = result.value, err = mln_style.error_clone(result.err, support.process_allocator())}
}

// The value and the error, in temp memory, of a `result_keep`.
@(private, require_results)
result_take :: proc(result: mln_runtime.Reply_Result($T)) -> (value: T, err: mln_style.Error) {
	kept := result.err
	defer mln_style.error_destroy(&kept, support.process_allocator())
	return result.value, mln_style.error_clone(result.err, context.temp_allocator)
}

// A channel of `result_keep`s. The value of one that nobody takes is not freed.
@(private, require_results)
result_channel :: proc(
	$T: typeid,
) -> (
	sender: support.Sender(mln_runtime.Reply_Result(T)),
	receiver: support.Receiver(mln_runtime.Reply_Result(T)),
) {
	destroy_item :: proc(item: ^mln_runtime.Reply_Result(T)) {
		mln_style.error_destroy(&item.err, support.process_allocator())
	}
	return support.channel_make(mln_runtime.Reply_Result(T), destroy_item, support.process_allocator())
}

// Ends the test when every sender is gone.
@(private)
receive :: proc(receiver: support.Receiver($T), loc := #caller_location) -> T {
	item, ok := support.receiver_recv(receiver)
	fmt.assertf(ok, "unwrap: every sender is gone", loc = loc)
	return item
}

// A thread that a test started. Join it with `spawned_join`.
@(private)
Spawned :: struct($R: typeid) {
	thread: ^thread.Thread, // Owned.
	work:   support.Task(^R), // Owned; the thread runs it.
	result: R,
}

// `f` runs on the new thread and takes over what `captured`, if any, owns.
@(private)
spawn :: proc {
	spawn_value,
	spawn_plain,
	spawn_bare,
}

@(private, require_results)
spawn_value :: proc(captured: $D, f: proc(captured: ^D) -> $R) -> ^Spawned(R) {
	Call :: struct {
		captured: D,
		f:        proc(captured: ^D) -> R,
	}
	return spawned_start(support.task_make(Call{captured, f}, proc(call: ^Call, result: ^R) {
				result^ = call.f(&call.captured)
			}, support.process_allocator()))
}

@(private, require_results)
spawn_plain :: proc(captured: $D, f: proc(captured: ^D)) -> ^Spawned(struct {}) {
	Call :: struct {
		captured: D,
		f:        proc(captured: ^D),
	}
	return spawned_start(support.task_make(Call{captured, f}, proc(call: ^Call, _: ^struct{}) {
				call.f(&call.captured)
			}, support.process_allocator()))
}

@(private, require_results)
spawn_bare :: proc(f: proc() -> $R) -> ^Spawned(R) {
	Call :: struct {
		f: proc() -> R,
	}
	return spawned_start(support.task_make(Call{f}, proc(own: ^Call, result: ^R) {
				result^ = own.f()
			}, support.process_allocator()))
}

@(private = "file", require_results)
spawned_start :: proc(work: support.Task(^$R)) -> ^Spawned(R) {
	spawned := new(Spawned(R), support.process_allocator())
	spawned.work = work
	spawned.thread = thread.create_and_start_with_data(spawned, proc(data: rawptr) {
		self := (^Spawned(R))(data)
		context = support.thread_context(support.process_allocator())
		defer support.run_thread_destructors()
		support.task_run(&self.work, &self.result)
	})
	return spawned
}

// Waits for the thread, and frees the handle.
@(private)
spawned_join :: proc(self: ^Spawned($R)) -> R {
	thread.join(self.thread)
	thread.destroy(self.thread)
	result := self.result
	free(self, support.process_allocator())
	return result
}

// Waits until `done`, which gets `data`, holds, polling it between other
// threads' turns, for a state that no event reports. It has no deadline: the
// test's hang timeout (`testkit.begin`) ends a test that hangs.
@(private)
eventually :: proc(done: proc(data: ^$D) -> bool, data: ^D) {
	for !done(data) {
		thread.yield()
	}
}

// A count that callbacks add to and tests wait on, such as the calls of a
// wake.
//
// A handle whose clones share the count: make one with `count_make`, clone it
// with `count_clone`, and free each with `count_destroy`. Crosses threads.
@(private)
Count :: ^Count_Shared // Strong.

// What the clones of a `Count` share, always behind the reference.
@(private)
Count_Shared :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	count:     int, // guarded by mutex
	changed:   sync.Cond,
}

// A count of zero. Free it with `count_destroy`.
@(private, require_results)
count_make :: proc() -> Count {
	return support.arc_create(Count_Shared{}, support.process_allocator())
}

// Another handle to the same count.
@(private, require_results)
count_clone :: proc(self: ^Count) -> Count {
	return support.arc_clone(self^)
}

@(private)
count_destroy :: proc(self: ^Count) {
	support.arc_release(self^)
	self^ = nil
}

@(private)
count_add :: proc(self: ^Count) {
	shared := self^
	if sync.guard(&shared.mutex) {
		shared.count += 1
	}
	sync.cond_broadcast(&shared.changed)
}

@(private, require_results)
count_get :: proc(self: ^Count) -> int {
	sync.guard(&self^.mutex)
	return self^.count
}

// Waits until the count reaches `count`.
@(private)
count_wait_for :: proc(self: ^Count, count: int) {
	shared := self^
	sync.guard(&shared.mutex)
	for shared.count < count {
		sync.cond_wait(&shared.changed, &shared.mutex)
	}
}

// A wake that adds to the count, after it calls `inner` (nil: none). Takes
// ownership of `inner`. A new strong reference; release it with
// `support.arc_release`, or give it to an attach's options.
@(private, require_results)
count_wake_after :: proc(self: ^Count, inner: mln_runtime.Wake) -> mln_runtime.Wake {
	Captures :: struct {
		inner: mln_runtime.Wake, // Strong; nil: none.
		count: Count, // Owned.
	}
	return support.arc_closure_create(Captures{inner, count_clone(self)}, proc(env: rawptr) {
			c_ := (^Captures)(env)
			if c_.inner != nil {
				c_.inner.closure.call(c_.inner.closure.env)
			}
			count_add(&c_.count)
		}, proc(c_: ^Captures) {
			support.arc_release(c_.inner)
			count_destroy(&c_.count)
		}, support.process_allocator())
}

// A wake that adds to the count, as `count_wake_after` makes.
@(private, require_results)
count_wake :: proc(self: ^Count) -> mln_runtime.Wake {
	return count_wake_after(self, nil)
}

// Waits until `done`, which gets `data`, holds, checking it again each time
// `count` grows: for a state that only the events that `count` counts change.
@(private)
until :: proc(count: ^Count, done: proc(data: ^$D) -> bool, data: ^D) {
	for {
		seen := count_get(count)
		if done(data) {
			return
		}
		count_wait_for(count, seen + 1)
	}
}

// A map with an attached render target whose frame wake counts its calls, so
// that a test can wait for its frame results.
//
// `&session` is a `^mln_runtime.Map`. Free it with `session_destroy`; a movable
// value.
@(private)
Session :: struct {
	using map_:  mln_runtime.Map `debug:"map"`, // Owned.
	// The calls of the frame wake.
	frame_wakes: Count, // Owned.
	// The token of the next frame that `session_next_frame`
	// demands, above those that tests pick.
	next_token:  u64, // atomic
}

@(private)
session_destroy :: proc(self: ^Session) {
	mln_runtime.map_destroy(&self.map_)
	count_destroy(&self.frame_wakes)
	self^ = {}
}

// Attaches a render target to `map_` as `mln_runtime.map_attach_target` does,
// whose frame wake counts its calls after it calls the one of `options`.
//
// Takes ownership of `target` and `options` on every path; `session` holds a
// handle of its own to the map. `attached` waits for the attach.
@(private, require_results)
session_attach :: proc(
	map_: ^mln_runtime.Map,
	target: mln_engine.Map_Target,
	options: mln_runtime.Attach_Options,
) -> (
	session: Session,
	attached: Reply_Waiter(struct {}),
	err: mln_style.Error,
) {
	options := options
	frame_wakes := count_make()
	options.frame_wake = count_wake_after(&frame_wakes, options.frame_wake)
	reply, waiter := reply_waiter_pair(struct {})
	if refused := mln_runtime.map_attach_target(map_, target, options, reply); refused != nil {
		reply_waiter_destroy(&waiter)
		count_destroy(&frame_wakes)
		return {}, {}, refused
	}
	return {map_ = mln_runtime.map_clone(map_), frame_wakes = frame_wakes, next_token = 1 << 32}, waiter, nil
}

// Waits until the session has `count` frame results, and takes them,
// and any that came with them. Free them with `frame_results_destroy`.
@(private, require_results)
session_take_results :: proc(self: ^Session, count: int, loc := #caller_location) -> [dynamic]mln_engine.Frame_Result {
	Env :: struct {
		session: ^Session,
		results: [dynamic]mln_engine.Frame_Result,
		count:   int,
		loc:     runtime.Source_Code_Location,
	}
	env := Env{self, make([dynamic]mln_engine.Frame_Result, support.process_allocator()), count, loc}
	until(&self.frame_wakes, proc(env: ^Env) -> bool {
			extend_with_frame_results(&env.results, &env.session.map_, env.loc)
			return len(env.results) >= env.count
		}, &env)
	return env.results
}

// Waits for the session's next frame result, and takes it, which must
// be the only one. Free it with `mln_engine.frame_result_destroy`, or an ignored
// one with `frame_result_discard`.
@(private, require_results)
session_take_one :: proc(self: ^Session, loc := #caller_location) -> mln_engine.Frame_Result {
	results := session_take_results(self, 1, loc)
	fmt.assertf(len(results) == 1, "1 != %d: %v", len(results), results[:], loc = loc)
	result := results[0]
	delete(results)
	return result
}

// Demands a frame in `mode` with `token`, and waits for its result,
// taking the results before it. Free it as `session_take_one`'s.
@(private, require_results)
session_frame :: proc(
	self: ^Session,
	mode: mln_engine.Demand_Mode,
	token: u64,
	loc := #caller_location,
) -> mln_engine.Frame_Result {
	demand_frame(&self.map_, mode, token, loc)
	Env :: struct {
		session: ^Session,
		results: [dynamic]mln_engine.Frame_Result,
		token:   u64,
		loc:     runtime.Source_Code_Location,
	}
	env := Env{self, make([dynamic]mln_engine.Frame_Result, support.process_allocator()), token, loc}
	defer frame_results_destroy(&env.results)
	until(&self.frame_wakes, proc(env: ^Env) -> bool {
			extend_with_frame_results(&env.results, &env.session.map_, env.loc)
			for result in env.results {
				if result.origin == host(env.token) {
					return true
				}
			}
			return false
		}, &env)
	found: mln_engine.Frame_Result
	for &result in env.results {
		if result.origin == host(token) {
			found, result = result, {}
			break
		}
	}
	return found
}

// Demands a frame in `mode`, with a token of the session's own, and
// waits for its result. Free it as `session_take_one`'s.
@(private, require_results)
session_next_frame :: proc(
	self: ^Session,
	mode: mln_engine.Demand_Mode,
	loc := #caller_location,
) -> mln_engine.Frame_Result {
	return session_frame(self, mode, sync.atomic_add_explicit(&self.next_token, 1, .Relaxed), loc)
}

// Frees a result that a test ignores:
// `frame_result_discard(session_take_one(&session))`.
@(private)
frame_result_discard :: proc(result: mln_engine.Frame_Result) {
	result := result
	mln_engine.frame_result_destroy(&result)
}

// Frees what `session_take_results` or `mln_runtime.map_drain_frame_results`
// returned.
@(private)
frame_results_destroy :: proc(results: ^[dynamic]mln_engine.Frame_Result) {
	support.destroy_all(results[:], mln_engine.frame_result_destroy)
	delete(results^)
	results^ = nil
}

// The events that a runtime's handler received.
//
// A handle whose clones share the events: make one with `event_log_install` or
// `event_log_make`, clone it with `event_log_clone`, and free each with
// `event_log_destroy`. Crosses threads.
@(private)
Event_Log :: struct {
	shared: ^Event_Log_Shared, // Strong.
}

// What the clones of an `Event_Log` share, always behind the reference.
@(private)
Event_Log_Shared :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	// guarded by mutex. Owned, with the events, from `arc.allocator`.
	events:    [dynamic]mln_runtime.Runtime_Event,
	changed:   sync.Cond,
}

// No events yet. Free it with `event_log_destroy`.
@(private, require_results)
event_log_make :: proc() -> Event_Log {
	allocator := support.process_allocator()
	destroy :: proc(self: ^Event_Log_Shared) {
		runtime_events_destroy(self.events[:], self.allocator)
	}
	return {
		support.arc_create(
			Event_Log_Shared{events = make([dynamic]mln_runtime.Runtime_Event, allocator)},
			destroy,
			allocator,
		),
	}
}

// Another handle to the same events.
@(private, require_results)
event_log_clone :: proc(self: ^Event_Log) -> Event_Log {
	return {support.arc_clone(self.shared)}
}

// Drops the handle; the last one frees the events.
@(private)
event_log_destroy :: proc(self: ^Event_Log) {
	support.arc_release(self.shared)
	self^ = {}
}

// Sets the runtime's handler to one that records into the log. Free the log
// with `event_log_destroy`.
@(private, require_results)
event_log_install :: proc(runtime_: ^mln_runtime.Runtime, loc := #caller_location) -> Event_Log {
	log := event_log_make()
	handler: mln_runtime.Event_Handler = support.arc_closure_create(
		event_log_clone(&log),
		proc(env: rawptr, events: []mln_runtime.Runtime_Event) {event_log_push((^Event_Log)(env), events)},
		event_log_destroy,
		support.process_allocator(),
	)
	wait(command(runtime_, mln_runtime.runtime_set_event_handler, handler), loc)
	return log
}

// Records copies of `events`.
@(private)
event_log_push :: proc(self: ^Event_Log, events: []mln_runtime.Runtime_Event) {
	shared := self.shared
	if sync.guard(&shared.mutex) {
		for &event in events {
			append(&shared.events, mln_runtime.runtime_event_clone(&event, shared.arc.allocator))
		}
	}
	sync.cond_broadcast(&shared.changed)
}

// A copy of the events so far, all in `allocator`.
@(private, require_results)
event_log_events :: proc(self: ^Event_Log, allocator := context.temp_allocator) -> []mln_runtime.Runtime_Event {
	shared := self.shared
	sync.guard(&shared.mutex)
	events := make([dynamic]mln_runtime.Runtime_Event, 0, len(shared.events), allocator)
	for &event in shared.events {
		append(&events, mln_runtime.runtime_event_clone(&event, allocator))
	}
	return events[:]
}

// Frees what `event_log_events` returns from the same `allocator`: the events
// can hold references.
@(private)
runtime_events_destroy :: proc(events: []mln_runtime.Runtime_Event, allocator := context.temp_allocator) {
	support.destroy_all(events[:], mln_runtime.runtime_event_destroy, allocator)
	delete(events, allocator)
}

// Waits until the events hold an event that `wanted` accepts, and returns it: a
// copy in `allocator`. `wanted` gets `data`, if it takes any, and runs while the
// log is locked.
@(private)
event_log_wait_for :: proc {
	event_log_wait_for_plain,
	event_log_wait_for_data,
}

@(private)
event_log_wait_for_plain :: proc(
	self: ^Event_Log,
	wanted: proc(event: ^mln_runtime.Runtime_Event) -> bool,
	allocator := context.temp_allocator,
) -> mln_runtime.Runtime_Event {
	Wanted :: proc(event: ^mln_runtime.Runtime_Event) -> bool
	wanted: Wanted = wanted
	return event_log_wait_for_data(
		self,
		proc(event: ^mln_runtime.Runtime_Event, wanted: ^Wanted) -> bool {return wanted^(event)},
		&wanted,
		allocator,
	)
}

@(private)
event_log_wait_for_data :: proc(
	self: ^Event_Log,
	wanted: proc(event: ^mln_runtime.Runtime_Event, data: ^$D) -> bool,
	data: ^D,
	allocator := context.temp_allocator,
) -> mln_runtime.Runtime_Event {
	shared := self.shared
	sync.guard(&shared.mutex)
	for {
		for &event in shared.events {
			if wanted(&event, data) {
				return mln_runtime.runtime_event_clone(&event, allocator)
			}
		}
		sync.cond_wait(&shared.changed, &shared.mutex)
	}
}

// Waits until `done`, which gets `data`, holds for the events so far, which it
// borrows. It runs while the log is locked.
@(private)
event_log_wait_until :: proc(
	self: ^Event_Log,
	done: proc(events: []mln_runtime.Runtime_Event, data: ^$D) -> bool,
	data: ^D,
) {
	shared := self.shared
	sync.guard(&shared.mutex)
	for !done(shared.events[:], data) {
		sync.cond_wait(&shared.changed, &shared.mutex)
	}
}

// A directory of a random name, which `temp_dir_destroy` deletes.
@(private)
Temp_Dir :: testkit.Temp_Dir // Owned.

// Free it with `temp_dir_destroy`.
@(private, require_results)
temp_dir_make :: proc(loc := #caller_location) -> Temp_Dir {
	dir, err := testkit.temp_dir_make(support.process_allocator())
	fmt.assertf(err == nil, "a temporary directory: %v", err, loc = loc)
	return dir
}

// The path of `name` in the directory, in memory from `allocator`.
@(private, require_results)
temp_dir_path :: proc(self: ^Temp_Dir, name: string, allocator := context.temp_allocator) -> string {
	return support.path_join(self.path, name, allocator)
}

// Deletes the directory and what it holds, ignoring errors.
@(private)
temp_dir_destroy :: proc(self: ^Temp_Dir) {
	testkit.temp_dir_destroy(self)
}

// A wake adds to the count of each of its handles, after it called the wake
// inside it, and lets go of both as it drops.
@(test)
port__support__a_wake_counts_after_the_one_inside_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	inner, outer := count_make(), count_make()
	defer count_destroy(&inner)
	defer count_destroy(&outer)
	other := count_clone(&outer)
	defer count_destroy(&other)
	wake := count_wake_after(&outer, count_wake(&inner))
	wake.closure.call(wake.closure.env)
	wake.closure.call(wake.closure.env)
	support.arc_release(wake)
	count_wait_for(&outer, 2)
	testing.expect_value(t, count_get(&inner), 2)
	testing.expect_value(t, count_get(&outer), 2)
	testing.expect_value(t, count_get(&other), 2)
	testing.expect_value(t, support.arc_strong_count(inner), 1)
	testing.expect_value(t, support.arc_strong_count(outer), 2)
}

// A reply that no command accepted leaves its waiter without a result.
@(test)
port__support__a_waiter_learns_that_its_reply_dropped :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	reply, waiter := reply_waiter_pair(u32)
	defer reply_waiter_destroy(&waiter)
	_, ok, disconnected := reply_waiter_try_recv(&waiter)
	testing.expect(t, !ok && !disconnected)
	mln_runtime.reply_destroy(&reply)
	_, ok, disconnected = reply_waiter_try_recv(&waiter)
	testing.expect(t, !ok && disconnected)
}

// The clones of a log share its events, which are copies of those pushed.
@(test)
port__support__an_event_log_keeps_copies_of_its_events :: proc(t: ^testing.T) {
	testkit.begin(t)
	log := event_log_make()
	defer event_log_destroy(&log)
	recorder := event_log_clone(&log)
	defer event_log_destroy(&recorder)
	testing.expect_value(t, len(event_log_events(&log)), 0)
	missing := strings.clone("marker", context.temp_allocator)
	event_log_push(
		&recorder,
		{
			{
				source = mln_runtime.Event_Source_Runtime{},
				kind = mln_runtime.Runtime_Event_Kind_Offline_Region_Status_Changed{region_id = 3},
			},
			{
				source = mln_runtime.Event_Source_Map{id = 1, generation = 2},
				kind = mln_engine.Map_Event(mln_engine.Map_Event_Style_Image_Missing{id = missing}),
			},
		},
	)
	found := event_log_wait_for(&log, proc(event: ^mln_runtime.Runtime_Event) -> bool {
			return mln_runtime.runtime_event_kind_event_type(&event.kind) == .Map_Style_Image_Missing
		})
	testing.expect_value(
		t,
		found.source,
		mln_runtime.Event_Source(mln_runtime.Event_Source_Map{id = 1, generation = 2}),
	)
	map_event, is_map := found.kind.(mln_engine.Map_Event)
	testing.expect(t, is_map)
	image, is_missing := map_event.(mln_engine.Map_Event_Style_Image_Missing)
	testing.expect(t, is_missing && image.id == "marker" && raw_data(image.id) != raw_data(missing))
	testing.expect_value(t, len(event_log_events(&log)), 2)
}

// What a test's callbacks share: an atomic, a list and results sent from
// another thread, whose errors reach the test's thread as copies.
@(test)
port__support__shared_values_cross_threads :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	Captures :: struct {
		calls:  ^Shared_Atomic(int),
		list:   ^Shared_List(int),
		sender: support.Sender(mln_runtime.Reply_Result(u32)),
	}
	calls, list := atomic_create(1), shared_list_create(int)
	defer support.arc_release(calls)
	defer support.arc_release(list)
	sender, receiver := result_channel(u32)
	defer support.receiver_destroy(&receiver)
	other := spawn(Captures{support.arc_clone(calls), support.arc_clone(list), sender}, proc(c_: ^Captures) -> int {
		defer {
			support.arc_release(c_.calls)
			support.arc_release(c_.list)
			support.sender_destroy(&c_.sender)
		}
		shared_list_push(c_.list, 7)
		support.sender_send(
			c_.sender,
			result_keep(mln_runtime.Reply_Result(u32){value = 3, err = mln_style.error_failed("elsewhere")}),
		)
		return atomic_add(c_.calls, 2)
	})
	testing.expect_value(t, spawned_join(other), 1)
	testing.expect_value(t, atomic_load(calls), 3)
	testing.expect_value(t, atomic_swap(calls, 5), 3)
	items := shared_list_items(list)
	testing.expect(t, len(items) == 1 && items[0] == 7)
	value, err := result_take(receive(receiver))
	testing.expect_value(t, value, 3)
	expect_kind(t, err, .Failed)
	expect_message(t, err, "elsewhere")
	_, ok := support.receiver_recv(receiver)
	testing.expect(t, !ok)
	testing.expect_value(t, support.arc_strong_count(calls), 1)
	testing.expect_value(t, support.arc_strong_count(list), 1)
}

// `command` binds a command with its arguments, and `core_task` gives a core
// call its captures and releases them once.
@(test)
port__support__a_command_runs_with_its_arguments :: proc(t: ^testing.T) {
	testkit.begin(t)
	Subject :: struct {
		calls: int,
	}
	add :: proc(self: ^Subject, a, b: int, reply: mln_runtime.Reply(struct {})) -> mln_style.Error {
		reply := reply
		defer mln_runtime.reply_destroy(&reply)
		self.calls += a * b
		return mln_style.error_busy("no command") if a == 0 else nil
	}
	subject: Subject
	bound := command(&subject, add, 6, 7)
	testing.expect(t, bound.call(bound.env, mln_runtime.reply_ignore(struct {})) == nil)
	testing.expect_value(t, subject.calls, 42)
	refused := command(&subject, add, 0, 7)
	expect_kind(t, refused.call(refused.env, mln_runtime.reply_ignore(struct {})), .Busy)

	context.allocator = support.process_allocator()
	released := atomic_create(0)
	defer support.arc_release(released)
	Captures :: struct {
		released: ^Shared_Atomic(int),
		value:    int,
	}
	task := core_task(
		Captures{released, 4},
		proc(c_: ^Captures, core: ^mln_engine.Map) -> int {return c_.value + int(uintptr(core))},
		proc(c_: ^Captures) {atomic_add(c_.released, 1)},
	)
	call: mln_runtime.Map_With_Core_Call(int)
	support.task_run(&task, &call)
	testing.expect_value(t, call.value, 4)
	testing.expect_value(t, atomic_load(released), 1)
}
