#+test
package mln_ffi_runtime_tests_integration

// The tests' `lends` layer type, whose layers lend the frame's commands to a
// host before the frame's passes and in its translucent pass, and tell a host
// that drew how the renderer stopped, once the GPU is done with what it drew:
// as the layer drops, or as the style gives the layer's id a new host.

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// What draws a `lends` layer, on the thread that renders the map: a
// `prerender` before the frame's passes, a `render` in its pass, and once
// the renderer stopped after the host drew, a `deinitialize`, or a
// `context_lost` where its graphics objects may be gone.
//
// A test shares it as a strong `^Lending_Host`: a host embeds this interface
// beside its `support.Arc`, which `owner` points at, and finds itself with
// `container_of`. The library's threads drop the last reference, so its block
// comes from `support.process_allocator()`. Crosses threads.
@(private)
Lending_Host :: struct {
	owner:  ^support.Arc, // the implementation's refcount
	vtable: ^Lending_Host_VTable,
}

// The methods of `Lending_Host`. A nil slot does nothing.
@(private)
Lending_Host_VTable :: struct {
	prerender:    proc(self: ^Lending_Host, parameters: ^Prerender_Parameters),
	render:       proc(self: ^Lending_Host, parameters: ^Render_Parameters),
	deinitialize: proc(self: ^Lending_Host),
	context_lost: proc(self: ^Lending_Host),
}

@(private)
lending_host_prerender :: proc(self: ^Lending_Host, parameters: ^Prerender_Parameters) {
	if self.vtable.prerender != nil {
		self.vtable.prerender(self, parameters)
	}
}

@(private)
lending_host_render :: proc(self: ^Lending_Host, parameters: ^Render_Parameters) {
	if self.vtable.render != nil {
		self.vtable.render(self, parameters)
	}
}

@(private)
lending_host_deinitialize :: proc(self: ^Lending_Host) {
	if self.vtable.deinitialize != nil {
		self.vtable.deinitialize(self)
	}
}

@(private)
lending_host_context_lost :: proc(self: ^Lending_Host) {
	if self.vtable.context_lost != nil {
		self.vtable.context_lost(self)
	}
}

// Drops a strong reference to the host. Nil is allowed.
@(private)
lending_host_release :: proc(self: ^Lending_Host) {
	if self != nil {
		support.arc_release(self.owner)
	}
}

// The frame that a host draws into.
@(private)
Frame :: struct {
	width:     u32,
	height:    u32,
	transform: mln_engine.Frame_Transform,
}

// The frame's commands outside its passes, as the backend's
// `Custom_Layer_Encoder`.
@(private)
Prerender_Parameters :: struct {
	encoder: any, // Borrowed: valid until the host's call returns.
	frame:   ^Frame, // Borrowed: valid until the host's call returns.
}

// The frame's pass, as the backend's `Custom_Layer_Pass`, and the depth of
// the map's 2D layers at the layer's place.
@(private)
Render_Parameters :: struct {
	pass:        any, // Borrowed: valid until the host's call returns.
	frame:       ^Frame, // Borrowed: valid until the host's call returns.
	layer_depth: f64,
}

// What `registry` returns: made by its first call from
// `support.process_allocator()` and never released.
@(private = "file")
lends_registry: struct {
	once:     sync.Once,
	registry: ^mln_engine.Registry, // Strong.
}

// The built-ins and the `lends` layer type. A new strong reference; release it
// with `support.arc_release`.
@(private = "file", require_results)
registry :: proc() -> ^mln_engine.Registry {
	sync.once_do(&lends_registry.once, proc() {
		context.allocator = support.process_allocator()
		builder := mln_engine.registry_builder_make()
		err := mln_builtins.register_builtins(&builder)
		assert(err == nil, "unwrap: the built-ins register")
		err = mln_engine.registry_builder_add_layer_type(&builder, &lending_type)
		assert(err == nil, "unwrap: the `lends` layer type registers")
		lends_registry.registry = mln_engine.registry_builder_build(builder)
	})
	return support.arc_clone(lends_registry.registry)
}

// A runtime whose maps can have `lends` layers. Free it with
// `test_runtime_destroy`.
@(private, require_results)
lends_runtime_ :: proc(loc := #caller_location) -> Test_Runtime {
	options: mln_engine.Context_Options
	runtime_, err := mln_runtime.runtime_with_registry(&options, registry(), support.process_allocator())
	expect_ok(err, loc)
	return {runtime_}
}

// A `lends` layer named `id` that `host` draws. Copies `id`, and takes ownership
// of `host`, a strong reference. A map takes the layer over; free one that
// reaches none with `mln_style.layer_destroy`.
@(private, require_results)
layer :: proc(id: string, host: ^Lending_Host) -> mln_style.Layer {
	allocator := support.process_allocator()
	style := mln_style.layer_style_create(
		&lends_style_layer_type,
		strings.clone(id, allocator),
		strings.clone("", allocator),
		allocator,
	)
	style.extra = host
	registry_ := registry()
	defer support.arc_release(registry_)
	return mln_style.layer_from_style(&style.erased_layer_style, registry_.style, allocator)
}

// Adds a `lends` layer named `id` that `host` draws above `map_`'s layers.
//
// Takes ownership of `host`, a strong reference, and of `reply` on every path.
@(private)
add_layer :: proc(
	map_: ^mln_runtime.Map,
	id: string,
	host: ^Lending_Host,
	reply: mln_runtime.Reply(mln_runtime.Applied),
) -> (
	err: mln_style.Error,
) {
	return mln_runtime.map_add_style_layer(map_, layer(id, host), nil, reply)
}

// The style half of the layer type: each field has the type of a part of its
// layers.
@(private = "file")
Lends :: struct {
	layout:        mln_style.No_Properties,
	paint:         mln_style.No_Properties,
	transitioning: mln_style.No_Properties,
	evaluated:     mln_style.No_Properties,
	extra:         ^Lending_Host, // Strong; nil: none.
}

@(private = "file")
LENDS_INFO :: mln_style.Layer_Type_Info {
	name      = "lends",
	source    = .None,
	from_json = false,
}

@(private = "file", rodata)
lends_style_layer_type := mln_style.Style_Layer_Type_Type(Lends) {
	INFO = LENDS_INFO,
	clone_extra = proc(
		extra: ^^Lending_Host,
		allocator := context.allocator,
	) -> ^Lending_Host {return support.arc_clone(extra^)},
	destroy_extra = proc(extra: ^^Lending_Host, allocator := context.allocator) {
		lending_host_release(extra^)
		extra^ = nil
	},
}

@(private = "file")
Lending :: struct {
	host: ^Lending_Host, // Strong; nil: none.
	// Where the host's end waits for the GPU, once it drew.
	drew: Maybe(mln_engine.After_Gpu), // Owned.
}

// Tells the host how the renderer stopped, once the GPU is done, if it drew, and
// lets go of it and of the queue.
@(private = "file")
lending_end :: proc(self: ^Lending) {
	host_, drew := self.host, self.drew
	self.host, self.drew = nil, nil
	after_gpu, ok := &drew.?
	if host_ != nil && ok {
		mln_engine.after_gpu_push(
			after_gpu,
			support.task_make(host_, proc(host_: ^^Lending_Host, end: mln_engine.Gpu_End) {
					switch end {
					case .Finished:
						lending_host_deinitialize(host_^)
					case .Lost:
						lending_host_context_lost(host_^)
					}
				}, proc(host_: ^^Lending_Host) {
					lending_host_release(host_^)
				}, support.process_allocator()),
		)
	} else {
		lending_host_release(host_)
	}
	if ok {
		mln_engine.after_gpu_destroy(after_gpu)
	}
}

@(private = "file")
lending_destroy :: proc(self: ^Lending) {
	// It takes both fields.
	lending_end(self)
}

@(private = "file")
lending_make :: proc(values: ^mln_engine.Layer_Values(Lends), allocator: runtime.Allocator) -> Lending {
	return {host = support.arc_clone(values.style.extra)}
}

@(private = "file")
lending_evaluate :: proc(self: ^Lending, cx: mln_engine.Evaluate_Cx(Lends)) -> mln_engine.Evaluation {
	host_ := cx.values.style.extra
	if self.host == nil || self.host != host_ {
		lending_end(self)
		self.host = support.arc_clone(host_)
	}
	return mln_engine.EVALUATION_TRANSLUCENT
}

@(private = "file")
lending_prepare :: proc(
	self: ^Lending,
	_cx: ^mln_engine.Render_Layer_Prepare_Cx(Lends, struct {}),
	_tiles: []mln_engine.Frame_Tile(mln_engine.No_Tiles),
	out: ^mln_engine.Draws,
) {
	mln_engine.draws_lend(out, .Before_Passes)
	mln_engine.draws_lend(out, .Pass)
}

@(private = "file")
lending_lend :: proc(self: ^Lending, _at: mln_engine.Lend_At, lent: mln_engine.Lent) {
	if self.host == nil {
		return
	}
	if self.drew == nil {
		self.drew = mln_engine.after_gpu_clone(lent.after_gpu)
	}
	size := lent.frame.renderable_size
	frame := Frame {
		width     = size.width,
		height    = size.height,
		transform = lent.transform^,
	}
	if layer_depth, ok := lent.layer_depth.?; ok {
		parameters := Render_Parameters{lent.raw, &frame, layer_depth}
		lending_host_render(self.host, &parameters)
	} else {
		parameters := Prerender_Parameters{lent.raw, &frame}
		lending_host_prerender(self.host, &parameters)
	}
}

@(private = "file")
lending_type := mln_engine.Layer_Type(Lending, Lends, mln_engine.No_Tiles, struct {}) {
	style    = &lends_style_layer_type,
	new      = lending_make,
	evaluate = lending_evaluate,
	prepare  = lending_prepare,
	lend     = lending_lend,
	destroy  = lending_destroy,
}

// A host of the test below, which counts the calls that end it.
@(private = "file")
Idle_Host :: struct {
	using arc:    support.Arc,
	lending_host: Lending_Host,
	ends:         int, // atomic
}

@(private = "file", rodata)
idle_host_vtable := Lending_Host_VTable {
	deinitialize = proc(self: ^Lending_Host) {
		sync.atomic_add_explicit(&container_of(self, Idle_Host, "lending_host").ends, 1, .Relaxed)
	},
	context_lost = proc(self: ^Lending_Host) {
		sync.atomic_add_explicit(&container_of(self, Idle_Host, "lending_host").ends, 1, .Relaxed)
	},
}

// A layer that drops before its host drew lets go of the host without a call.
@(test)
port__support__lends__a_host_that_never_drew_hears_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	host := support.arc_create(Idle_Host{}, support.process_allocator())
	defer support.arc_release(host)
	host.lending_host = {
		owner  = &host.arc,
		vtable = &idle_host_vtable,
	}
	lending := Lending {
		host = support.arc_clone(&host.lending_host),
	}
	testing.expect_value(t, support.arc_strong_count(host), 2)
	lending_type.destroy(&lending)
	lending_type.destroy(&lending)
	testing.expect(t, lending.host == nil && lending.drew == nil)
	testing.expect_value(t, support.arc_strong_count(host), 1)
	testing.expect_value(t, sync.atomic_load_explicit(&host.ends, .Relaxed), 0)
}

// A `lends` layer holds the host that it was given, and lets go of it as it
// drops.
@(test)
port__support__lends__a_layer_holds_its_host :: proc(t: ^testing.T) {
	testkit.begin(t)
	host := support.arc_create(Idle_Host{}, support.process_allocator())
	defer support.arc_release(host)
	host.lending_host = {
		owner  = &host.arc,
		vtable = &idle_host_vtable,
	}
	made := layer("quad", support.arc_clone(&host.lending_host))
	testing.expect_value(t, mln_style.layer_id(&made), "quad")
	testing.expect_value(t, mln_style.erased_style_layer_type_info(made.layer_type).name, "lends")
	testing.expect_value(t, support.arc_strong_count(host), 2)
	copied := mln_style.layer_clone(&made)
	mln_style.layer_destroy(&made)
	testing.expect_value(t, support.arc_strong_count(host), 2)
	mln_style.layer_destroy(&copied)
	testing.expect_value(t, support.arc_strong_count(host), 1)
	testing.expect_value(t, sync.atomic_load_explicit(&host.ends, .Relaxed), 0)
}
