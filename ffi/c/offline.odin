package mln_ffi_c

import "core:slice"
import "core:strings"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_style "mln:style"
import "mln:support"
import geo_types "mln:third_party/geo_types"
import geojson "mln:third_party/geojson"

// `map.h`'s offline regions: the regions in a runtime's cache database,
// their downloads, and the events that a download reports.

// What a region's definition covers, as a completion lends it.
@(private = "file")
Shape :: union #no_nil {
	// The bounds of a tile pyramid.
	mln_lat_lng_bounds,
	// A geometry as GeoJSON text.
	Lent_Text, // Owned.
}

@(private = "file")
shape_destroy :: proc(self: ^Shape) {
	if geometry, ok := &self.(Lent_Text); ok {
		lent_text_destroy(geometry)
	}
	self^ = {}
}

// A region that a completion lends as an `mln_offline_region_info`, with the
// text and bytes that its views point into, which stay valid when it moves.
@(private)
Lent_Region :: struct {
	id:                 mln_offline_region_id,
	shape:              Shape, // Owned.
	style_url:          Lent_Text, // Owned.
	min_zoom:           f64,
	max_zoom:           f64,
	pixel_ratio:        f32,
	include_ideographs: bool,
	metadata:           [dynamic]u8, // Owned.
}

// Returns memory from `allocator`; free it with `lent_region_destroy`.
@(private = "file", require_results)
lent_region_make :: proc(region: ^mln_engine.Offline_Region, allocator := context.allocator) -> Lent_Region {
	return lent_region_from_parts(region.id, &region.definition, region.metadata[:], allocator)
}

// Copies `definition_` and `metadata_`. Returns memory from `allocator`; free it
// with `lent_region_destroy`.
@(private, require_results)
lent_region_from_parts :: proc(
	id: mln_offline_region_id,
	definition_: ^mln_engine.Offline_Region_Definition,
	metadata_: []u8,
	allocator := context.allocator,
) -> Lent_Region {
	shape: Shape
	switch &covered in definition_ {
	case mln_engine.Offline_Tile_Pyramid_Region_Definition:
		shape = mln_lat_lng_bounds {
			southwest = from_lat_lng(covered.bounds.sw),
			northeast = from_lat_lng(covered.bounds.ne),
		}
	case mln_engine.Offline_Geometry_Region_Definition:
		object := geojson.Geometry {
			value = geojson.geometry_value_from_geometry(&covered.geometry, context.temp_allocator),
		}
		b := strings.builder_make(context.temp_allocator)
		geojson.geometry_format(&b, &object)
		shape = lent_text_make(strings.to_string(b), allocator)
	}
	return Lent_Region {
		id = id,
		shape = shape,
		style_url = lent_text_make(mln_engine.offline_region_definition_style_url(definition_), allocator),
		min_zoom = mln_engine.offline_region_definition_min_zoom(definition_),
		max_zoom = mln_engine.offline_region_definition_max_zoom(definition_),
		pixel_ratio = mln_engine.offline_region_definition_pixel_ratio(definition_),
		include_ideographs = mln_engine.offline_region_definition_include_ideographs(definition_),
		metadata = slice.clone_to_dynamic(metadata_, allocator),
	}
}

// The region's C view, valid while `self` is.
@(private, require_results)
lent_region_info :: proc(self: ^Lent_Region) -> mln_offline_region_info {
	kind: mln_offline_region_definition_type
	shape: mln_offline_region_shape
	switch &covered in self.shape {
	case mln_lat_lng_bounds:
		kind = .TILE_PYRAMID
		shape.bounds = covered
	case Lent_Text:
		kind = .GEOMETRY
		shape.geometry = lent_text_view(&covered)
	}
	return mln_offline_region_info {
		id = self.id,
		definition = {
			size = size_of(mln_offline_region_definition),
			style_url = lent_text_view(&self.style_url),
			min_zoom = self.min_zoom,
			max_zoom = self.max_zoom,
			pixel_ratio = self.pixel_ratio,
			include_ideographs = self.include_ideographs,
			type = kind,
			shape = shape,
		},
		metadata = nil if len(self.metadata) == 0 else raw_data(self.metadata),
		metadata_size = uint(len(self.metadata)),
	}
}

@(private)
lent_region_destroy :: proc(self: ^Lent_Region) {
	shape_destroy(&self.shape)
	lent_text_destroy(&self.style_url)
	delete(self.metadata)
	self^ = {}
}

// Regions: `value` holds one `mln_offline_region_info` for each, or is null
// for none.
@(private = "file")
Regions :: distinct [dynamic]Lent_Region // Owned.

// Borrows `regions`. Returns memory from `allocator`; free it with
// `regions_destroy`.
@(private = "file", require_results)
regions_make :: proc(regions: []mln_engine.Offline_Region, allocator := context.allocator) -> Regions {
	lent := make([dynamic]Lent_Region, 0, len(regions), allocator)
	for &region in regions {
		append(&lent, lent_region_make(&region, allocator))
	}
	return Regions(lent)
}

@(private = "file")
regions_destroy :: proc(self: ^Regions) {
	support.destroy_all(self[:], lent_region_destroy)
	delete(self^)
	self^ = {}
}

@(private = "file")
regions_lend :: proc(data: rawptr) -> Strided {
	regions := (^Regions)(data)
	infos := make([]mln_offline_region_info, len(regions), context.temp_allocator)
	for &region, i in regions {
		infos[i] = lent_region_info(&region)
	}
	return strided_make(infos)
}

// A `Regions` as a completion's value: `completion_value_make(regions,
// &regions_vtable, allocator)`.
@(private = "file", rodata)
regions_vtable := Completion_Value_VTable {
	lend = regions_lend,
	destroy = proc(data: rawptr) {regions_destroy((^Regions)(data))},
}

// A download's progress: `value` is one `mln_offline_region_status`.
@(private = "file")
offline_region_status_lend :: proc(data: rawptr) -> Strided {
	return strided_make(slice.from_ptr((^mln_offline_region_status)(data), 1))
}

// An `mln_offline_region_status` as a completion's value.
@(private = "file", rodata)
offline_region_status_vtable := Completion_Value_VTable {
	lend = offline_region_status_lend,
}

// How long a region's resources stay usable: `value` is one
// `mln_offline_region_expiry`.
@(private = "file")
offline_region_expiry_lend :: proc(data: rawptr) -> Strided {
	return strided_make(slice.from_ptr((^mln_offline_region_expiry)(data), 1))
}

// An `mln_offline_region_expiry` as a completion's value.
@(private = "file", rodata)
offline_region_expiry_vtable := Completion_Value_VTable {
	lend = offline_region_expiry_lend,
}

@(private, require_results)
expiry :: proc(expiry_: ^mln_engine.Offline_Region_Expiry) -> mln_offline_region_expiry {
	unix_ms :: proc(time_: mln_engine.Timestamp) -> i64 {
		return support.saturating_mul(i64(time_), 1000)
	}
	value := mln_offline_region_expiry {
		stale_resource_count    = expiry_.stale_resource_count,
		unusable_resource_count = expiry_.unusable_resource_count,
	}
	if stale_after, ok := expiry_.stale_after.?; ok {
		value.fields += {.STALE_AFTER}
		value.stale_after_unix_ms = unix_ms(stale_after)
	}
	if usable_offline_until, ok := expiry_.usable_offline_until.?; ok {
		value.fields += {.USABLE_OFFLINE_UNTIL}
		value.usable_offline_until_unix_ms = unix_ms(usable_offline_until)
	}
	return value
}

// Begins an operation on the runtime's offline regions, whose completion receives `value` of its result. The result
// converts on the thread that resolves it, the runtime's own.
//
// Returns the runtime that `runtime_` names, a new strong reference, its offline regions, which borrow it, and the reply
// that the operation takes ownership of. The caller sends the operation at once, as nothing else ends the reply.
//
// `T` is the type of the runtime's result. `value` makes the completion's value of the result, which it takes ownership
// of: the memory of both is from `context.allocator`, the runtime's.
//
// `completion` is null or valid for the header's use of it.
@(private = "file")
operation_begin :: proc(
	$T: typeid,
	runtime_: mln_runtime_,
	completion: ^mln_completion,
	value: proc(result: T) -> Completion_Value,
) -> (
	object: ^Runtime_Object,
	offline: mln_runtime.Offline,
	reply_: mln_runtime.Reply(T),
	err: Error,
) {
	object = runtime_resolve(runtime_) or_return
	pending, pending_err := pending_completion_make(completion)
	if pending_err != nil {
		support.arc_release(object)
		return nil, {}, {}, pending_err
	}
	finish_ := support.task_make(value, proc(value: ^proc(result: T) -> Completion_Value, call: ^Reply_Call(T)) {
		if call.result_err != nil {
			call.err = error_from_error(call.result_err)
		} else {
			call.value = value^(call.result)
		}
		call.generations = {}
	})
	return object, mln_runtime.runtime_offline(&object.runtime), reply(pending, finish_), nil
}

// A caller's metadata bytes: `size` of them at `metadata_`, which may be
// null only when `size` is 0. Returns memory from `allocator`; free it with
// `delete`.
//
// `metadata_` is null or points to `size` readable bytes.
@(private = "file")
metadata :: proc(metadata_: ^u8, size: uint, allocator := context.allocator) -> (value: [dynamic]u8, err: Error) {
	view := mln_buffer_view {
		data = metadata_,
		size = size,
	}
	lent := bytes_(view, "offline region metadata") or_return
	return slice.clone_to_dynamic(lent, allocator), nil
}

// The style URL of a caller's definition, which must not be empty. A copy:
// returns memory from `allocator`.
//
// As for `buffer_text`.
@(private = "file")
style_url :: proc(view: mln_buffer_view, allocator := context.allocator) -> (url: string, err: Error) {
	lent := buffer_text(view, "offline region style URL") or_return
	if lent == "" {
		return "", error_invalid_argument("offline region style URL must not be empty")
	}
	return strings.clone(lent, allocator), nil
}

// The bounds of a tile pyramid, whose southwest corner must not be north or
// east of its northeast corner.
@(private = "file")
offline_bounds :: proc(bounds: mln_lat_lng_bounds) -> (value: mln_style.Lat_Lng_Bounds, err: Error) {
	southwest, southwest_err := lat_lng(bounds.southwest)
	northeast, northeast_err := lat_lng(bounds.northeast)
	if southwest_err != nil || northeast_err != nil || southwest.lat > northeast.lat || southwest.lon > northeast.lon {
		return {}, error_invalid_argument("offline region bounds are invalid")
	}
	return mln_style.lat_lng_bounds_hull(southwest, northeast), nil
}

// The GeoJSON geometry of a geometry region, parsed on the parse thread. It
// must have at least one coordinate. Returns memory from `allocator`; free it
// with `geo_types.geometry_destroy`.
@(private = "file")
offline_geometry :: proc(
	json_: string,
	allocator := context.allocator,
) -> (
	value: geo_types.Geometry(f64),
	err: Error,
) {
	if json_ == "" {
		return {}, error_invalid_argument("geometry must not be empty")
	}
	geometry := geo_geometry(json_, "geometry", allocator) or_return
	points := 0
	mln_style.for_each_point(&geometry, proc(_: ^[2]f64, points: ^int) {points^ += 1}, &points)
	if points == 0 {
		geo_types.geometry_destroy(&geometry)
		return {}, error_invalid_argument("offline region geometry must contain at least one coordinate")
	}
	return geometry, nil
}

// The definition that a caller's `mln_offline_region_definition` gives.
//
// `definition_` is null or points to a readable definition of the size it
// declares, whose member for its type is initialized and whose views are
// valid.
//
// Returns memory from `allocator`; free it with
// `mln_engine.offline_region_definition_destroy`.
@(private)
definition :: proc(
	definition_: ^mln_offline_region_definition,
	allocator := context.allocator,
) -> (
	value: mln_engine.Offline_Region_Definition,
	err: Error,
) {
	given := read_sized(definition_) or_return
	// The definition's constructor copies it.
	url := style_url(given.style_url, context.temp_allocator) or_return
	#partial switch given.type {
	case .TILE_PYRAMID:
		// The type names this member, which the caller's contract initializes.
		bounds := offline_bounds(given.shape.bounds) or_return
		pyramid, pyramid_err := mln_engine.offline_tile_pyramid_region_definition_make(
			url,
			bounds,
			given.min_zoom,
			given.max_zoom,
			given.pixel_ratio,
			given.include_ideographs,
			allocator,
		)
		error_from_error(pyramid_err) or_return
		return pyramid, nil
	case .GEOMETRY:
		// As above, and the caller's contract makes the view valid.
		text := buffer_text(given.shape.geometry, "geometry") or_return
		geometry := offline_geometry(text, allocator) or_return
		shaped, shaped_err := mln_engine.offline_geometry_region_definition_make(
			url,
			geometry,
			given.min_zoom,
			given.max_zoom,
			given.pixel_ratio,
			given.include_ideographs,
			allocator,
		)
		error_from_error(shaped_err) or_return
		return shaped, nil
	}
	return {}, error_invalid_argumentf("offline region definition type %d names no type", u32(given.type))
}

// The completion's value of an operation that gives one region. Takes ownership
// of `region`.
@(private = "file")
region_value :: proc(region: mln_engine.Offline_Region) -> Completion_Value {
	region := region
	defer mln_engine.offline_region_destroy(&region)
	return completion_value_make(regions_make(slice.from_ptr(&region, 1)), &regions_vtable)
}

// The completion's value of an operation that gives regions. Takes ownership of
// `regions`.
@(private = "file")
regions_value :: proc(regions: [dynamic]mln_engine.Offline_Region) -> Completion_Value {
	defer {
		support.destroy_all(regions[:], mln_engine.offline_region_destroy)
		delete(regions)
	}
	return completion_value_make(regions_make(regions[:]), &regions_vtable)
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_runtime_create_offline_region :: proc(
	runtime_: mln_runtime_,
	definition_: ^mln_offline_region_definition,
	metadata_: ^u8,
	metadata_size: uint,
	completion: ^mln_completion,
) -> Error {
	region_definition := definition(definition_) or_return
	defer mln_engine.offline_region_definition_destroy(&region_definition)
	region_metadata := metadata(metadata_, metadata_size) or_return
	defer delete(region_metadata)
	object, offline, reply := operation_begin(mln_engine.Offline_Region, runtime_, completion, region_value) or_return
	defer support.arc_release(object)
	// The operation takes both.
	taken_definition, taken_metadata := region_definition, region_metadata
	region_definition, region_metadata = {}, {}
	return error_from_error(mln_runtime.offline_create_region(&offline, taken_definition, taken_metadata, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_runtime_list_offline_regions :: proc(runtime_: mln_runtime_, completion: ^mln_completion) -> Error {
	object, offline, reply := operation_begin(
		[dynamic]mln_engine.Offline_Region,
		runtime_,
		completion,
		regions_value,
	) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.offline_regions(&offline, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_runtime_merge_offline_regions :: proc(
	runtime_: mln_runtime_,
	side_database_path: mln_buffer_view,
	completion: ^mln_completion,
) -> Error {
	// `offline_merge_regions` copies the path.
	path := buffer_text(side_database_path, "side_database_path") or_return
	object, offline, reply := operation_begin(
		[dynamic]mln_engine.Offline_Region,
		runtime_,
		completion,
		regions_value,
	) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.offline_merge_regions(&offline, path, reply))
}

// The changes that a caller's `mln_offline_region_update` makes.
//
// `update` is null or points to a readable update of the size it declares,
// whose members that `fields` marks are initialized, and whose metadata
// pointer is valid when its bit is set.
//
// Returns memory from `allocator`; free it with
// `mln_runtime.offline_region_update_destroy`.
@(private)
region_update :: proc(
	update: ^mln_offline_region_update,
	allocator := context.allocator,
) -> (
	value: mln_runtime.Offline_Region_Update,
	err: Error,
) {
	raw := read_sized(update) or_return
	// `size` and `fields` are initialized in every caller's struct, and each
	// member below is read only when its bit marks it initialized.
	fields := check_fields(
		raw.fields,
		KNOWN_OFFLINE_REGION_UPDATE_FIELDS,
		"mln_offline_region_update.fields",
	) or_return
	changes: mln_runtime.Offline_Region_Update
	defer if err != nil {
		mln_runtime.offline_region_update_destroy(&changes)
	}
	if .METADATA in fields {
		changes.metadata = metadata(raw.metadata, raw.metadata_size, allocator) or_return
	}
	if .DOWNLOAD_STATE in fields {
		state := enum_value(raw.download_state, .INACTIVE, .ACTIVE, "offline region download state") or_return
		changes.download_state = .Active if state == .ACTIVE else .Inactive
	}
	if .OBSERVED_EVENTS in fields {
		mask, known := mln_runtime.event_mask_from_bits(transmute(u64)raw.observed_events)
		if !known {
			return {}, error_invalid_argument("event mask contains unknown bits")
		}
		changes.observed_events = mask
	}
	return changes, nil
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_runtime_update_offline_region :: proc(
	runtime_: mln_runtime_,
	region_id: mln_offline_region_id,
	update: ^mln_offline_region_update,
	completion: ^mln_completion,
) -> Error {
	changes := region_update(update) or_return
	defer mln_runtime.offline_region_update_destroy(&changes)
	object, offline, reply := operation_begin(mln_engine.Offline_Region, runtime_, completion, region_value) or_return
	defer support.arc_release(object)
	taken := changes
	changes = {}
	return error_from_error(mln_runtime.offline_update_region(&offline, region_id, taken, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_runtime_get_offline_region_status :: proc(
	runtime_: mln_runtime_,
	region_id: mln_offline_region_id,
	completion: ^mln_completion,
) -> Error {
	object, offline, reply := operation_begin(
		mln_engine.Offline_Region_Status,
		runtime_,
		completion,
		proc(result: mln_engine.Offline_Region_Status) -> Completion_Value {
			result := result
			return completion_value_make(offline_status(&result), &offline_region_status_vtable)
		},
	) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.offline_region_status(&offline, region_id, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_runtime_get_offline_region_expiry :: proc(
	runtime_: mln_runtime_,
	region_id: mln_offline_region_id,
	completion: ^mln_completion,
) -> Error {
	object, offline, reply := operation_begin(
		mln_engine.Offline_Region_Expiry,
		runtime_,
		completion,
		proc(result: mln_engine.Offline_Region_Expiry) -> Completion_Value {
			result := result
			return completion_value_make(expiry(&result), &offline_region_expiry_vtable)
		},
	) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.offline_region_expiry(&offline, region_id, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_runtime_invalidate_offline_region :: proc(
	runtime_: mln_runtime_,
	region_id: mln_offline_region_id,
	completion: ^mln_completion,
) -> Error {
	object, offline, reply := operation_begin(struct {}, runtime_, completion, no_value) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.offline_invalidate_region(&offline, region_id, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_runtime_delete_offline_region :: proc(
	runtime_: mln_runtime_,
	region_id: mln_offline_region_id,
	completion: ^mln_completion,
) -> Error {
	object, offline, reply := operation_begin(struct {}, runtime_, completion, no_value) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.offline_delete_region(&offline, region_id, reply))
}
