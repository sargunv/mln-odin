package mln_engine

import "base:runtime"
@(require) import mln_gl "mln:backends/gl" // feature: gl
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
@(require) import web "mln:sys/web" // feature: gl

// Render-target planning, renderer installation and still-image reporting.

// Converts logical `size` at `scale_factor` to physical pixels.
@(require_results)
physical_size :: proc(size: mln_style.Size, scale_factor: f64) -> (physical: mln_style.Size, err: mln_style.Error) {
	if mln_style.size_is_empty(size) {
		return {}, mln_style.error_invalid_argument("logical size dimensions must be positive")
	}
	_ = validate_scale_factor(scale_factor) or_return
	extent := Logical_Extent{size, scale_factor}
	scaled, ok := logical_extent_physical_size(&extent)
	if !ok {
		return {}, mln_style.error_invalid_argument("scaled extent dimensions are too large")
	}
	return scaled, nil
}

// What a `Map` renders into when attached via `map_set_target`.
//
// `map_target_plan` uses one up; free one that reaches no plan with
// `map_target_destroy`.
Map_Target :: union #no_nil {
	Map_Target_Offscreen,
	Map_Target_Surface,
	Map_Target_Borrowed,
	Map_Target_Exported,
}

// An offscreen target of `size` logical pixels, rendered at the map's scale
// factor, whose pixels `map_read_pixels` reads back.
Map_Target_Offscreen :: struct {
	size:   mln_style.Size,
	device: Maybe(Target_Device), // Owned.
}

// A surface of `size` logical pixels, rendered at the map's scale factor,
// presenting each rendered frame.
Map_Target_Surface :: struct {
	size:    mln_style.Size,
	surface: Device_Surface, // Owned.
	device:  Maybe(Target_Device), // Owned.
}

// A ring of the host's textures of `size` logical pixels, on `device`, whose
// backend is the ring's. Each rendered frame goes to the host via
// `map_acquire_frame`, which returns it with `map_release_frame` or
// `map_discard_frame`.
//
// The ring's textures determine the physical pixel size. Call `map_set_ring`
// to supply new textures (for example on resize) while keeping the renderer,
// tiles, and map state.
//
// `producer_sync_kinds` lists the sync kinds the host can wait for before
// reading a frame (`mln_gfx.SYNC_KINDS_NONE` selects `.Cpu_Complete` where
// supported, or `.Queue_Order` otherwise: see `mln_gfx.sync_kinds_pick`).
Map_Target_Borrowed :: struct {
	size:                mln_style.Size,
	ring:                Borrowed_Ring, // Owned.
	device:              Target_Device, // Owned.
	producer_sync_kinds: mln_gfx.Sync_Kinds,
}

// A ring of images of `size` logical pixels, rendered at the map's scale
// factor, that the map allocates on `device` (or the first backend whose
// device exports one of `ring.kinds` when `device` is nil) and shares with the
// host in a kind of `ring.kinds`.
//
// Each rendered frame goes to the host via `map_acquire_frame`. `map_resize`
// reallocates the ring at the new size while any frames the host still holds
// keep their previous images until released.
//
// `producer_sync_kinds` lists the sync kinds the host can wait for before
// reading a frame (`mln_gfx.SYNC_KINDS_NONE` selects `.Cpu_Complete` where
// supported, or `.Queue_Order` otherwise: see `mln_gfx.sync_kinds_pick`).
Map_Target_Exported :: struct {
	size:                mln_style.Size,
	ring:                mln_gfx.Exported_Ring, // Owned.
	device:              Maybe(Target_Device), // Owned.
	producer_sync_kinds: mln_gfx.Sync_Kinds,
}

map_target_destroy :: proc(self: ^Map_Target) {
	switch &target in self {
	case Map_Target_Offscreen:
		maybe_device_destroy(&target.device)
	case Map_Target_Surface:
		device_surface_destroy(&target.surface)
		maybe_device_destroy(&target.device)
	case Map_Target_Borrowed:
		borrowed_ring_destroy(&target.ring)
		target_device_destroy(&target.device)
	case Map_Target_Exported:
		mln_gfx.exported_ring_destroy(&target.ring)
		maybe_device_destroy(&target.device)
	}
	self^ = {}
}

// Leaves it nil.
@(private = "file")
maybe_device_destroy :: proc(self: ^Maybe(Target_Device)) {
	if device, ok := &self.?; ok {
		target_device_destroy(device)
	}
	self^ = nil
}

// Negotiated configuration of an attached borrowed or exported texture ring.
Ring_Plan :: struct {
	// Number of texture slots in the ring.
	depth:       int,
	// Producer sync kind attached to each frame returned by
	// `map_acquire_frame`.
	producer:    mln_gfx.Sync_Kind,
	// Consumer sync kinds accepted by `map_release_frame`.
	consumer:    mln_gfx.Sync_Kinds,
	// Export mechanism chosen for an exported ring, or nil for a borrowed
	// ring.
	export_kind: Maybe(mln_gfx.Export_Kind),
}

// Capabilities fixed when a target is attached, available even off its graphics
// thread.
Target_Kind :: union #no_nil {
	Target_Kind_Offscreen,
	Target_Kind_Surface,
	// A borrowed or exported ring.
	Ring_Plan,
}

Target_Kind_Offscreen :: struct {}

Target_Kind_Surface :: struct {}

// An operation on an existing attachment. A restore may reuse the negotiated
// export plan.
//
// Built on the stack for one call and never stored: it lends what it names.
Target_Change :: union #no_nil {
	Target_Change_Resize,
	Target_Change_Surface,
	Target_Change_Borrowed,
	Target_Change_Exported,
	Target_Change_Release,
}

Target_Change_Resize :: struct {}

// Why the new surface can't be presented to, or nil if it can. The error lives
// in temp memory.
Target_Change_Surface :: distinct mln_style.Error

Target_Change_Borrowed :: struct {
	depth:  int,
	pixels: mln_gfx.Size,
}

// The ring that a restore asks for, or nil. Borrowed: valid for the call.
Target_Change_Exported :: distinct ^mln_gfx.Exported_Ring

Target_Change_Release :: struct {}

// Inspect the host window before locking session state. Report its error only
// after checking that the attachment accepts a surface.
@(require_results)
target_change_surface :: proc(surface: ^Device_Surface) -> Target_Change {
	err: mln_style.Error
	if type, ok := device_surface_surface_type(surface); ok {
		err = surface_type_check_available(type)
	}
	if err == nil {
		err = device_surface_check_area(surface)
	}
	return Target_Change_Surface(err)
}

@(require_results)
target_change_borrowed :: proc(ring: ^Borrowed_Ring) -> Target_Change {
	return Target_Change_Borrowed{depth = borrowed_ring_depth(ring), pixels = borrowed_ring_physical_size(ring)}
}

@(require_results)
target_kind_ring :: proc(self: Target_Kind) -> (plan: Ring_Plan, ok: bool) {
	return self.(Ring_Plan)
}

@(require_results)
target_kind_check_readback :: proc(self: Target_Kind) -> (err: mln_style.Error) {
	if self != Target_Kind(Target_Kind_Offscreen{}) {
		return mln_style.error_unsupported("only an offscreen target can read its frames back")
	}
	return nil
}

// Check before resizing the map or queuing GPU work. Only resizing an exported
// ring can preserve images still held by the host.
@(require_results)
target_kind_check :: proc(self: Target_Kind, change: Target_Change, acquired: bool) -> (err: mln_style.Error) {
	// For each change, the first check that fails decides the error.
	plan, is_ring := self.(Ring_Plan)
	_, is_offscreen := self.(Target_Kind_Offscreen)
	_, is_surface := self.(Target_Kind_Surface)
	export_kind, is_exported := plan.export_kind.?
	KEEPS_TARGET :: "an offscreen session keeps its target"
	switch requested in change {
	case Target_Change_Resize:
		if is_ring && !is_exported {
			return mln_style.error_unsupported("a borrowed ring is sized by its owner: give it new textures instead")
		}
		return nil
	case Target_Change_Surface:
		if is_surface {
			return mln_style.Error(requested)
		}
		if is_offscreen {
			return mln_style.error_unsupported(KEEPS_TARGET)
		}
		return mln_style.error_unsupported("a texture ring takes no native surface")
	case Target_Change_Borrowed:
		if is_offscreen {
			return mln_style.error_unsupported(KEEPS_TARGET)
		}
		if !is_ring || is_exported {
			return mln_style.error_unsupported("only a borrowed ring takes a caller-owned texture")
		}
		if requested.depth != plan.depth {
			return mln_style.error_invalid_argument("replacement ring depth must match the attached ring depth")
		}
		if mln_gfx.size_is_empty(requested.pixels) {
			return mln_style.error_invalid_argument("a borrowed ring needs textures of a size")
		}
	case Target_Change_Exported:
		if is_offscreen {
			return mln_style.error_unsupported(KEEPS_TARGET)
		}
		if !is_ring || !is_exported {
			return mln_style.error_unsupported("only an exported ring target restores exported images")
		}
		ring := (^mln_gfx.Exported_Ring)(requested)
		if ring != nil && (ring.depth != plan.depth || export_kind not_in ring.kinds) {
			return mln_style.error_invalid_argument("an exported ring takes the depth and kinds that it attached with")
		}
	case Target_Change_Release:
		if is_surface {
			return nil
		}
		if is_offscreen {
			return mln_style.error_unsupported(KEEPS_TARGET)
		}
	}
	if acquired {
		return mln_style.error_invalid_state(
			"release or discard every acquired frame before replacing or releasing the ring",
		)
	}
	return nil
}

@(private = "file")
Planned_Kind :: union($S: typeid) #no_nil {
	Planned_Kind_Offscreen,
	Planned_Kind_Surface(S),
	Planned_Kind_Borrowed,
	Planned_Kind_Exported,
}

@(private = "file")
Planned_Kind_Offscreen :: struct {
	device: Maybe(Target_Device), // Owned.
}

@(private = "file")
Planned_Kind_Surface :: struct($S: typeid) {
	surface: S, // Owned.
	device:  Maybe(Target_Device), // Owned.
}

@(private = "file")
Planned_Kind_Borrowed :: struct {
	ring:     Borrowed_Ring, // Owned.
	device:   Target_Device, // Owned.
	producer: mln_gfx.Sync_Kind,
}

@(private = "file")
Planned_Kind_Exported :: struct {
	ring:     mln_gfx.Exported_Ring, // Owned.
	device:   Target_Device, // Owned.
	kind:     mln_gfx.Export_Kind,
	producer: mln_gfx.Sync_Kind,
}

// `destroy_s` destroys a surface; nil when `S` owns nothing.
@(private = "file")
planned_kind_destroy :: proc(self: ^Planned_Kind($S), destroy_s: proc(surface: ^S)) {
	switch &planned in self {
	case Planned_Kind_Offscreen:
		maybe_device_destroy(&planned.device)
	case Planned_Kind_Surface(S):
		if destroy_s != nil {
			destroy_s(&planned.surface)
		}
		maybe_device_destroy(&planned.device)
	case Planned_Kind_Borrowed:
		borrowed_ring_destroy(&planned.ring)
		target_device_destroy(&planned.device)
	case Planned_Kind_Exported:
		mln_gfx.exported_ring_destroy(&planned.ring)
		target_device_destroy(&planned.device)
	}
	self^ = {}
}

// Validated render target ready to build into a `Local_Target`.
//
// Parameterized by the surface transport `S` so callers can wrap surfaces
// across queue boundaries before building. Free one that is never built with
// `target_plan_destroy`. Crosses threads.
Target_Plan :: struct($S: typeid) {
	size:      mln_style.Size,
	ring:      Maybe(Ring_Plan),
	kind:      Planned_Kind(S), // Owned.
	destroy_s: proc(surface: ^S), // nil when `S` owns nothing.
}

target_plan_destroy :: proc(self: ^Target_Plan($S)) {
	planned_kind_destroy(&self.kind, self.destroy_s)
	self^ = {}
}

// Validates the target's size, surface, ring, sync kinds, and device.
//
// Takes ownership of `self` on every path. A device that the plan makes takes
// its memory from `allocator`; free the plan with `target_plan_destroy`.
@(require_results)
map_target_plan :: proc(
	self: Map_Target,
	allocator := context.allocator,
) -> (
	plan: Target_Plan(Device_Surface),
	err: mln_style.Error,
) {
	self := self
	defer map_target_destroy(&self)
	switch &target in self {
	case Map_Target_Offscreen:
		if mln_style.size_is_empty(target.size) {
			return {}, mln_style.error_invalid_argument("logical size dimensions must be positive")
		}
		plan = Target_Plan(Device_Surface) {
			size      = target.size,
			kind      = Planned_Kind_Offscreen{target.device},
			destroy_s = device_surface_destroy,
		}
		target.device = nil
	case Map_Target_Surface:
		device, has_device := &target.device.?
		if type, ok := device_surface_surface_type(&target.surface); ok {
			surface_type_check_device(type, device) or_return
		}
		if backend, ok := device_surface_host_backend(&target.surface);
		   ok &&
		   !(has_device &&
				   target_device_presents_to_host_surfaces(device) &&
				   target_device_backend(device) == backend) {
			return {}, mln_style.error_unsupported("only a device of the surface's instance or share group presents to it")
		}
		if !has_device && !device_surface_needs_no_device(&target.surface) {
			return {}, mln_style.error_invalid_argument("a surface that the host made needs the host's device")
		}
		device_surface_check_area(&target.surface) or_return
		device_surface_check_pixel_format(&target.surface, device) or_return
		if mln_style.size_is_empty(target.size) {
			return {}, mln_style.error_invalid_argument("logical size dimensions must be positive")
		}
		plan = Target_Plan(Device_Surface) {
			size = target.size,
			kind = Planned_Kind_Surface(Device_Surface){surface = target.surface, device = target.device},
			destroy_s = device_surface_destroy,
		}
		target.surface = {}
		target.device = nil
	case Map_Target_Borrowed:
		ring, device := target.ring, target.device
		target.ring, target.device = {}, {}
		return target_plan_borrowed(target.size, ring, device, target.producer_sync_kinds)
	case Map_Target_Exported:
		ring, device := target.ring, target.device
		target.ring, target.device = {}, nil
		return target_plan_exported(target.size, ring, device, target.producer_sync_kinds, allocator)
	}
	return
}

// Validates and plans a borrowed texture ring target. Takes ownership of
// `ring` and `device` on every path; free the plan with
// `target_plan_destroy`.
@(require_results)
target_plan_borrowed :: proc(
	size: mln_style.Size,
	ring: Borrowed_Ring,
	device: Target_Device,
	producer_sync_kinds: mln_gfx.Sync_Kinds,
) -> (
	plan: Target_Plan(Device_Surface),
	err: mln_style.Error,
) {
	ring := ring
	defer borrowed_ring_destroy(&ring)
	device := device
	defer target_device_destroy(&device)
	if !borrowed_ring_takes_depth_on(&ring, &device) {
		return {}, mln_style.error_unsupported("the device draws no depth into textures of the ring's depth format")
	}
	sync_ := target_device_borrowed_sync_kinds(&device, &ring) or_return
	picked, ok := mln_gfx.sync_kinds_pick(producer_sync_kinds, sync_.producer)
	if !ok {
		return {}, mln_style.error_unsupported("render target supports none of the requested producer sync kinds")
	}
	if borrowed_ring_depth(&ring) == 0 || mln_gfx.size_is_empty(borrowed_ring_physical_size(&ring)) {
		return {}, mln_style.error_invalid_argument("a borrowed ring needs textures of a size")
	}
	if mln_style.size_is_empty(size) {
		return {}, mln_style.error_invalid_argument("logical size dimensions must be positive")
	}
	plan = Target_Plan(Device_Surface) {
		size = size,
		ring = Ring_Plan{depth = borrowed_ring_depth(&ring), producer = picked, consumer = sync_.consumer},
		kind = Planned_Kind_Borrowed{ring = ring, device = device, producer = picked},
		destroy_s = device_surface_destroy,
	}
	ring = {}
	device = {}
	return
}

// Validates and plans an exported texture ring target. Takes ownership of
// `ring` and `device` on every path. The device that it makes for a nil
// `device` takes its memory from `allocator`; free the plan with
// `target_plan_destroy`.
@(require_results)
target_plan_exported :: proc(
	size: mln_style.Size,
	ring: mln_gfx.Exported_Ring,
	device: Maybe(Target_Device),
	producer_sync_kinds: mln_gfx.Sync_Kinds,
	allocator := context.allocator,
) -> (
	plan: Target_Plan(Device_Surface),
	err: mln_style.Error,
) {
	ring := ring
	defer mln_gfx.exported_ring_destroy(&ring)
	device := device
	defer maybe_device_destroy(&device)
	if ring.depth == 0 {
		return {}, mln_style.error_invalid_argument("an exported ring needs at least one image")
	}
	if ring.kinds == {} {
		return {}, mln_style.error_invalid_argument("an exported ring needs a kind of image to share")
	}
	if mln_style.size_is_empty(size) {
		return {}, mln_style.error_invalid_argument("logical size dimensions must be positive")
	}
	exporter, has_device := &device.?
	if !has_device {
		device = target_device_for_exported_ring(&ring, allocator) or_return
		exporter, _ = &device.?
	}
	export := target_device_export_plan(exporter, &ring) or_return
	picked, ok := mln_gfx.sync_kinds_pick(producer_sync_kinds, export.sync.producer)
	if !ok {
		return {}, mln_style.error_unsupported("render target supports none of the requested producer sync kinds")
	}
	plan = Target_Plan(Device_Surface) {
		size = size,
		ring = Ring_Plan {
			depth = ring.depth,
			producer = picked,
			consumer = export.sync.consumer,
			export_kind = export.kind,
		},
		kind = Planned_Kind_Exported{ring = ring, device = exporter^, kind = export.kind, producer = picked},
		destroy_s = device_surface_destroy,
	}
	ring = {}
	device = nil
	return
}

@(require_results)
target_plan_kind :: proc(self: ^Target_Plan($S)) -> Target_Kind {
	if plan, ok := self.ring.?; ok {
		return plan
	}
	if target_plan_is_presenting(self) {
		return Target_Kind_Surface{}
	}
	return Target_Kind_Offscreen{}
}

// Whether the planned target presents to a surface.
@(require_results)
target_plan_is_presenting :: proc(self: ^Target_Plan($S)) -> bool {
	_, ok := self.kind.(Planned_Kind_Surface(S))
	return ok
}

// Negotiated ring plan for borrowed and exported rings, or nil for a target
// without a ring. Borrowed: valid while the plan lives and stays in place.
@(require_results)
target_plan_ring :: proc(self: ^Target_Plan($S)) -> ^Ring_Plan {
	plan, _ := &self.ring.?
	return plan
}

// Borrowed ring handle, or nil if this isn't a borrowed-ring target. Borrowed:
// valid while the plan lives and stays in place.
@(require_results)
target_plan_borrowed_ring :: proc(self: ^Target_Plan($S)) -> ^Borrowed_Ring {
	planned, ok := &self.kind.(Planned_Kind_Borrowed)
	return &planned.ring if ok else nil
}

// Converts the planned surface using `f`, which takes ownership of
// `surface` and is called at most once.
//
// Takes ownership of `self`. `destroy_u` drops a converted surface (nil when `U`
// owns nothing); free the plan with `target_plan_destroy`.
@(require_results)
target_plan_map_surface :: proc(
	self: Target_Plan($S),
	f: proc(surface: S) -> $U,
	destroy_u: proc(surface: ^U),
) -> Target_Plan(U) {
	kind: Planned_Kind(U)
	switch planned in self.kind {
	case Planned_Kind_Offscreen:
		kind = planned
	case Planned_Kind_Surface(S):
		kind = Planned_Kind_Surface(U) {
			surface = f(planned.surface),
			device  = planned.device,
		}
	case Planned_Kind_Borrowed:
		kind = planned
	case Planned_Kind_Exported:
		kind = planned
	}
	return {size = self.size, ring = self.ring, kind = kind, destroy_s = destroy_u}
}

// Fallibly converts the planned surface using `f`, which takes ownership of
// `surface` on every path and is called at most once.
//
// Takes ownership of `self` on every path. `destroy_u` drops a converted surface
// (nil when `U` owns nothing); free the plan with `target_plan_destroy`.
//
// It is for a host that runs its own render thread: one that sent the plan there
// with a surface of another type gets the `Device_Surface` to build with back
// here, and may fail to. The C API's runtime sends the `Device_Surface` itself.
@(require_results)
target_plan_try_map_surface :: proc(
	self: Target_Plan($S),
	f: proc(surface: S) -> (value: $U, err: mln_style.Error),
	destroy_u: proc(surface: ^U),
) -> (
	plan: Target_Plan(U),
	err: mln_style.Error,
) {
	kind: Planned_Kind(U)
	switch planned in self.kind {
	case Planned_Kind_Offscreen:
		kind = planned
	case Planned_Kind_Surface(S):
		surface, failure := f(planned.surface)
		if failure != nil {
			device := planned.device
			maybe_device_destroy(&device)
			return {}, failure
		}
		kind = Planned_Kind_Surface(U) {
			surface = surface,
			device  = planned.device,
		}
	case Planned_Kind_Borrowed:
		kind = planned
	case Planned_Kind_Exported:
		kind = planned
	}
	return {size = self.size, ring = self.ring, kind = kind, destroy_s = destroy_u}, nil
}

// `target_device_lease` of an optional device. Takes ownership of `device`.
@(private = "file", require_results)
lease_some :: proc(device: Maybe(Target_Device)) -> (leased: Maybe(Target_Device), lease: Device_Lease) {
	if given, ok := device.?; ok {
		leased, lease = target_device_lease(given)
	}
	return
}

// Wraps any host device in a revocable `Device_Lease`. Takes ownership of
// `self`, which `plan` takes over.
@(require_results)
target_plan_lease_devices :: proc(self: Target_Plan($S)) -> (plan: Target_Plan(S), lease: Device_Lease) {
	when !HAS_ANY_BACKEND {
		return self, {}
	} else {
		plan = self
		switch &planned in plan.kind {
		case Planned_Kind_Offscreen:
			planned.device, lease = lease_some(planned.device)
		case Planned_Kind_Surface(S):
			planned.device, lease = lease_some(planned.device)
		case Planned_Kind_Borrowed:
			planned.device, lease = target_device_lease(planned.device)
		case Planned_Kind_Exported:
			planned.device, lease = target_device_lease(planned.device)
		}
		return
	}
}

when HAS_WEBGPU {
	// Whether building this plan needs a device that the browser gives on a later
	// turn of the event loop. `presents_with_web_gpu` says it of a surface without
	// a device.
	@(require_results)
	target_plan_needs_web_gpu_device :: proc(
		self: ^Target_Plan($S),
		presents_with_web_gpu: proc(surface: ^S) -> bool,
	) -> bool {
		#partial switch &planned in self.kind {
		case Planned_Kind_Offscreen:
			return planned.device == nil
		case Planned_Kind_Surface(S):
			return planned.device == nil && presents_with_web_gpu(&planned.surface)
		}
		return false
	}

	// Gives the plan the device that `target_plan_needs_web_gpu_device` says it
	// needs. Takes ownership of `device`.
	target_plan_set_web_gpu_device :: proc(self: ^Target_Plan($S), device: Target_Device) {
		#partial switch &planned in self.kind {
		case Planned_Kind_Offscreen:
			if planned.device == nil {
				planned.device = device
				return
			}
		case Planned_Kind_Surface(S):
			if planned.device == nil {
				planned.device = device
				return
			}
		}
		device := device
		target_device_destroy(&device)
	}
}

when HAS_WEBGL {
	// Calls `restored` once the browser restores the lost WebGL2 context of the
	// canvas that this plan presents to with a context of the library's, which
	// building the plan waits for. False, without a call, when there is nothing to
	// wait for: then `restored` stays the caller's, and else it is taken.
	// `canvas_of` gives a surface's canvas, or none.
	@(require_results)
	target_plan_wait_web_gl_restored :: proc(
		self: ^Target_Plan($S),
		canvas_of: proc(surface: ^S) -> web.Object,
		restored: support.Closure(proc(env: rawptr)),
		allocator := context.allocator,
	) -> bool {
		planned, presents := &self.kind.(Planned_Kind_Surface(S))
		if !presents {
			return false
		}
		library_context := !HAS_WEBGPU
		if device, given := &planned.device.?; given {
			gl, ok := device.(Target_Device_Gl)
			library_context = ok && !mln_gl.device_is_host(&gl)
		}
		canvas := canvas_of(&planned.surface)
		return library_context && canvas != {} && mln_gl.canvas_wait_restored(canvas, restored, allocator)
	}
}

// Builds the thread-local GPU target for this plan at `physical` pixels.
//
// Takes ownership of `self` and `overlay` on every path. Returns memory from
// `allocator`; free it with `local_target_destroy`.
@(require_results)
target_plan_build :: proc(
	self: Target_Plan(Device_Surface),
	physical: mln_style.Size,
	overlay: Maybe(Surface_Overlay),
	allocator := context.allocator,
) -> (
	local: Local_Target,
	err: mln_style.Error,
) {
	if _, ok := self.kind.(Planned_Kind_Surface(Device_Surface)); !ok {
		// Only a surface target takes the overlay.
		overlay := overlay
		maybe_overlay_destroy(&overlay)
	}
	switch planned in self.kind {
	case Planned_Kind_Offscreen:
		return local_target_offscreen(planned.device, physical, allocator)
	case Planned_Kind_Surface(Device_Surface):
		return local_target_surface(planned.surface, overlay, planned.device, physical, allocator)
	case Planned_Kind_Borrowed:
		return local_target_borrowed(planned.device, planned.ring, planned.producer, allocator)
	case Planned_Kind_Exported:
		ring := planned.ring
		defer mln_gfx.exported_ring_destroy(&ring)
		return local_target_exported(planned.device, &ring, planned.kind, physical, planned.producer, allocator)
	}
	return {}, nil
}

// Dependencies needed to construct a `Renderer` on a `Local_Target`.
//
// Free one with `renderer_factory_destroy`. Crosses threads.
Renderer_Factory :: struct {
	glyph_cache:           ^Glyph_Cache, // Strong.
	font_face_engine:      ^Font_Face_Engine, // Strong.
	registry:              ^Registry, // Strong.
	local_glyphs:          Local_Glyphs, // Owned.
	text_language:         ^support.Shared_String, // Strong; nil for none.
	pool:                  Pool, // Owned.
	tile_worker_instances: int,
}

// New strong references to the same dependencies. Free it with
// `renderer_factory_destroy`.
@(require_results)
renderer_factory_clone :: proc(self: ^Renderer_Factory) -> Renderer_Factory {
	return {
		glyph_cache = support.arc_clone(self.glyph_cache),
		font_face_engine = font_face_engine_retain(self.font_face_engine),
		registry = support.arc_clone(self.registry),
		local_glyphs = local_glyphs_clone(&self.local_glyphs),
		text_language = support.arc_clone(self.text_language),
		pool = pool_clone(&self.pool),
		tile_worker_instances = self.tile_worker_instances,
	}
}

renderer_factory_destroy :: proc(self: ^Renderer_Factory) {
	support.arc_release(self.glyph_cache)
	font_face_engine_release(self.font_face_engine)
	support.arc_release(self.registry)
	local_glyphs_destroy(&self.local_glyphs)
	support.arc_release(self.text_language)
	pool_destroy(&self.pool)
	self^ = {}
}

// Returns a clone of this factory using `local_glyphs`, which it takes
// ownership of. Free it with `renderer_factory_destroy`.
@(require_results)
renderer_factory_with_local_glyphs :: proc(self: ^Renderer_Factory, local_glyphs: Local_Glyphs) -> Renderer_Factory {
	factory := renderer_factory_clone(self)
	local_glyphs_destroy(&factory.local_glyphs)
	factory.local_glyphs = local_glyphs
	return factory
}

// Returns a clone of this factory shaping text in `text_language`, which may be
// nil: one strong reference that it takes ownership of. Free it with
// `renderer_factory_destroy`.
@(require_results)
renderer_factory_with_text_language :: proc(
	self: ^Renderer_Factory,
	text_language: ^support.Shared_String,
) -> Renderer_Factory {
	factory := renderer_factory_clone(self)
	support.arc_release(factory.text_language)
	factory.text_language = text_language
	return factory
}

// Installs a `Renderer` onto `local` if none is installed yet.
//
// The renderer keeps references of its own to `waker` and to `event_queue`;
// without a queue (nil), the renderer buffers its events. Its memory is from
// `allocator`.
renderer_factory_install :: proc(
	self: ^Renderer_Factory,
	local: ^Local_Target,
	pixel_ratio: f32,
	tile_cache_enabled: bool,
	waker: ^Event_Queue_Waker,
	event_queue: ^Renderer_Events,
	allocator := context.allocator,
) {
	Install_Env :: struct {
		factory:            ^Renderer_Factory,
		pixel_ratio:        f32,
		tile_cache_enabled: bool,
		waker:              ^Event_Queue_Waker,
		event_queue:        ^Renderer_Events,
		allocator:          runtime.Allocator,
	}
	env := Install_Env{self, pixel_ratio, tile_cache_enabled, waker, event_queue, allocator}
	local_target_renderer_or(local, proc(gpu: ^mln_gfx.Gpu, e: ^Install_Env) -> Renderer {
			renderer := renderer_with_fonts(
				gpu,
				e.pixel_ratio,
				local_glyphs_clone(&e.factory.local_glyphs),
				support.arc_clone(e.factory.glyph_cache),
				font_face_engine_retain(e.factory.font_face_engine),
				support.arc_clone(e.factory.registry),
				support.arc_clone(e.waker),
				&e.factory.pool,
				e.allocator,
			)
			renderer_set_tile_cache_enabled(&renderer, e.tile_cache_enabled)
			language := e.factory.text_language
			renderer_set_text_language(&renderer, language.text if language != nil else Maybe(string)(nil))
			if e.event_queue != nil {
				renderer_set_event_queue(&renderer, event_queue_clone(e.event_queue))
			} else {
				renderer_set_event_buffering(&renderer, true)
			}
			set_tile_workers(&renderer, e.factory.registry, e.factory.tile_worker_instances, e.allocator)
			return renderer
		}, &env)
}

@(private = "file")
set_tile_workers :: proc(renderer: ^Renderer, registry: ^Registry, instances: int, allocator := context.allocator) {
	when ODIN_OS == .JS {
		if workers, ok := web_tile_workers(registry, allocator); ok {
			renderer_set_tile_workers(renderer, workers)
		}
		return
	}
	if instances <= 0 {
		return
	}
	Layout :: struct {
		instances: int,
		registry:  ^Registry, // Strong; nil once the instances have it.
		allocator: runtime.Allocator,
	}
	start := support.task_make(
		Layout{instances, support.arc_clone(registry), allocator},
		proc(captured: ^Layout, call: ^Start_Call) {
			layout := captured.registry
			captured.registry = nil
			call.instances = thread_worker_instances_create(
				thread_worker_instances_make(captured.instances, layout, &call.replies, captured.allocator),
			)
		},
		proc(captured: ^Layout) {support.arc_release(captured.registry)},
		allocator,
	)
	renderer_set_tile_workers(renderer, remote_workers_make(support.arc_clone(registry), start, allocator))
}

// How a frame drawn against a pending still image ended.
// derive(Debug)
@(private)
Still_Outcome :: enum {
	// The frame went through its handoff and may complete the still image.
	Handed,
	// The frame was drawn for a host demand rather than the still image.
	For_Demand,
	// A presenting surface dropped the frame.
	Dropped,
}

// Clears `still_image` on frame-finished reports that must not complete a
// pending still image: frames drawn for a host demand, or frames dropped by a
// surface without an error.
@(private)
disown_still :: proc(events: []Renderer_Event, outcome: Still_Outcome) {
	if outcome == .Handed {
		return
	}
	for &event in events {
		finished, ok := &event.(Renderer_Event_Render_Frame_Finished)
		if ok && (outcome == .For_Demand || finished.error == nil) {
			finished.still_image = 0
		}
	}
}
