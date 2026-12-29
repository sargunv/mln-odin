package mln_ffi_plugin_c

// The memory-isolated Plugin ABI's adapter for `mln_plugin.Projection_Plugin_Type`.

import "core:encoding/endian"
import "core:slice"
import mln_plugin_abi "mln:ffi/plugin_abi"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

@(private = "file")
MAX_RETAINED_POINTS :: 4096

// The calling thread's pooled buffers, on `support.heap_allocator()`. Whatever
// fills one calls `scratch_pool_register` first, which has them freed when the
// thread ends.
@(private = "file", thread_local)
lat_lng_scratch: [dynamic]mln_plugin.Lat_Lng
@(private = "file", thread_local)
crs_point_scratch: [dynamic]mln_plugin.Crs_Point

// Whether this thread's buffers are registered to be freed when the thread
// ends; `scratch_release_pool` clears it.
@(private = "file", thread_local)
scratch_pool_registered: bool

// Registers `scratch_release_pool` for the calling thread, unless it is.
@(private = "file")
scratch_pool_register :: proc() {
	if scratch_pool_registered {
		return
	}
	scratch_pool_registered = true
	support.thread_destructor_register({run = scratch_release_pool})
}

// Frees the calling thread's pooled buffers and clears their registration.
@(private = "file")
scratch_release_pool :: proc(data: rawptr) {
	delete(lat_lng_scratch)
	lat_lng_scratch = {}
	delete(crs_point_scratch)
	crs_point_scratch = {}
	scratch_pool_registered = false
}

// A buffer borrowed from a thread-local slot, returned to it on destroy.
@(private = "file")
Proj_Scratch :: struct($T: typeid) {
	points: [dynamic]T, // Owned.
	slot:   ^[dynamic]T, // Borrowed: the calling thread's pool, valid until the thread ends.
}

// Takes the cleared buffer of `slot` (or an empty one on
// `support.heap_allocator()` while it is taken). Free it with
// `proj_scratch_destroy` on the same thread.
@(private = "file", require_results)
proj_scratch_take :: proc(slot: ^[dynamic]$T) -> Proj_Scratch(T) {
	points := slot^
	slot^ = {}
	if cap(points) == 0 {
		// The slot is taken or empty: an empty buffer, which allocates when it
		// is first written.
		points = make([dynamic]T, support.heap_allocator())
	}
	clear(&points)
	return {points = points, slot = slot}
}

// Returns the buffer to its slot, which keeps the larger of it and the one it
// holds, and frees the other; frees one of more than `MAX_RETAINED_POINTS`
// points.
@(private = "file")
proj_scratch_destroy :: proc(self: ^Proj_Scratch($T)) {
	scratch := self^
	self^ = {}
	clear(&scratch.points)
	if cap(scratch.points) == 0 || cap(scratch.points) > MAX_RETAINED_POINTS {
		delete(scratch.points)
		return
	}
	prev := scratch.slot^
	if cap(scratch.points) >= cap(prev) {
		scratch.slot^ = scratch.points
		delete(prev)
	} else {
		delete(scratch.points)
	}
}

// The two little-endian doubles at the start of `bytes_`.
@(private = "file")
read_pair :: proc(bytes_: []u8) -> [2]f64 {
	return {transmute(f64)endian.unchecked_get_u64le(bytes_), transmute(f64)endian.unchecked_get_u64le(bytes_[8:])}
}

@(private = "file")
append_pair :: proc(out: ^mln_plugin_abi.Scratch_Buf, pair: [2]f64) {
	bytes_ := transmute([16]u8)[2]f64le{f64le(pair[0]), f64le(pair[1])}
	append(out, ..bytes_[:])
}

// The registration of a projection plugin, whose type the SDK's registrar has
// erased. Crosses threads.
@(private = "file")
Proj_Reg :: struct {
	using arc:          support.Arc,
	guest_registration: Guest_Registration,
	plugin:             support.Erased, // Owned.
	// `plugin`'s procs, called with `plugin.ptr`. Borrowed: valid while
	// `plugin` lives.
	table:              ^mln_plugin.Projection_Plugin_Type(struct {}),
}

@(private = "file", rodata)
proj_reg_vtable := Guest_Registration_VTable {
	invoke = proj_reg_invoke,
}

@(private = "file")
proj_reg_destroy :: proc(self: ^Proj_Reg) {
	support.erased_destroy(&self.plugin)
}

@(private = "file")
proj_reg_invoke :: proc(
	self: ^Guest_Registration,
	_host: Host_Client,
	op: mln_plugin_abi.Guest_Op,
	_handle: u64,
	_request: []u8,
	payload: []u8,
) -> (
	reply: Guest_Reply,
	err: mln_plugin.Error,
) {
	POINT_SIZE :: 16
	self := container_of(self, Proj_Reg, "guest_registration")
	plugin := (^struct{})(self.plugin.ptr)
	if len(payload) % POINT_SIZE != 0 {
		return {}, abi_err(mln_plugin_abi.Abi_Error_Invalid_Payload_Stride{stride = POINT_SIZE, actual = len(payload)})
	}
	#partial switch op {
	case .Projection_Forward:
		scratch_pool_register()
		coords := proj_scratch_take(&lat_lng_scratch)
		defer proj_scratch_destroy(&coords)
		reserve(&coords.points, len(payload) / POINT_SIZE)
		for at := 0; at < len(payload); at += POINT_SIZE {
			pair := read_pair(payload[at:at + POINT_SIZE])
			append(&coords.points, mln_plugin.Lat_Lng{pair[0], pair[1]})
		}
		out := proj_scratch_take(&crs_point_scratch)
		defer proj_scratch_destroy(&out)
		resize(&out.points, len(coords.points))
		slice.fill(out.points[:], mln_plugin.CRS_POINT_INVALID)
		if self.table.forward_batch != nil {
			self.table.forward_batch(plugin, coords.points[:], out.points[:])
		} else {
			for &pt, i in out.points {
				pt = self.table.forward(plugin, coords.points[i]) or_else mln_plugin.CRS_POINT_INVALID
			}
		}
		out_bytes := mln_plugin_abi.scratch_buf_take()
		reserve(&out_bytes, len(out.points) * POINT_SIZE)
		for pt in out.points {
			append_pair(&out_bytes, {pt.x, pt.y})
		}
		return {payload = out_bytes}, nil
	case .Projection_Inverse:
		scratch_pool_register()
		points := proj_scratch_take(&crs_point_scratch)
		defer proj_scratch_destroy(&points)
		reserve(&points.points, len(payload) / POINT_SIZE)
		for at := 0; at < len(payload); at += POINT_SIZE {
			pair := read_pair(payload[at:at + POINT_SIZE])
			append(&points.points, mln_plugin.Crs_Point{pair[0], pair[1]})
		}
		out := proj_scratch_take(&lat_lng_scratch)
		defer proj_scratch_destroy(&out)
		resize(&out.points, len(points.points))
		slice.fill(out.points[:], mln_plugin.LAT_LNG_INVALID)
		if self.table.inverse_batch != nil {
			self.table.inverse_batch(plugin, points.points[:], out.points[:])
		} else {
			for &ll, i in out.points {
				ll = self.table.inverse(plugin, points.points[i]) or_else mln_plugin.LAT_LNG_INVALID
			}
		}
		out_bytes := mln_plugin_abi.scratch_buf_take()
		reserve(&out_bytes, len(out.points) * POINT_SIZE)
		for ll in out.points {
			append_pair(&out_bytes, {ll.latitude, ll.longitude})
		}
		return {payload = out_bytes}, nil
	case:
		return {}, mln_plugin.error_unsupported("unsupported guest opcode for ProjectionPlugin")
	}
}

// Registers the projection plugin `table` describes with the host. Takes
// ownership of `plugin` on every path: the registration, from
// `support.process_allocator()`, destroys it with its last reference.
@(private)
register_projection :: proc(
	host: Host_Client,
	plugin: support.Erased,
	table: ^mln_plugin.Projection_Plugin_Type(struct {}),
) -> (
	err: mln_plugin.Error,
) {
	plugin := plugin
	defer support.erased_destroy(&plugin)
	desc := table.desc((^struct{})(plugin.ptr))
	desc_tree := projection_desc_to_json(&desc)
	defer mln_plugin_abi.projection_desc_json_destroy(&desc_tree)
	desc_json, abi_error := mln_plugin_abi.encode_json(&desc_tree)
	defer delete(desc_json)
	abi_err(abi_error) or_return
	reg := support.arc_create(Proj_Reg{plugin = plugin, table = table}, proj_reg_destroy, support.process_allocator())
	plugin = {}
	reg.guest_registration = {
		owner  = &reg.arc,
		vtable = &proj_reg_vtable,
	}
	_ = host_client_register(host, .Register_Projection, desc_json[:], &reg.guest_registration) or_return
	return nil
}
