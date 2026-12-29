package mln_engine

import "base:runtime"
import "core:math"
import "core:slice"
import "core:strings"
import mln_style "mln:style"
import "mln:support"
import geo_types "mln:third_party/geo_types"
// feature: sqlite-cache
@(require) import geojson "mln:third_party/geojson"
// feature: sqlite-cache
@(require) import serde_json "mln:third_party/serde_json"

// Region definitions are JSON in the format MapLibre Native's offline API
// writes, so that this reads its databases.

@(private = "file")
check_definition :: proc(min_zoom, max_zoom: f64, pixel_ratio: f32) -> mln_style.Error {
	if !support.is_finite(min_zoom) || min_zoom < 0.0 || math.is_nan(max_zoom) || max_zoom < min_zoom {
		return mln_style.error_invalid_argument("offline region zoom range is invalid")
	}
	if !support.is_finite(pixel_ratio) || pixel_ratio < 0.0 {
		return mln_style.error_invalid_argument("offline region pixel ratio is invalid")
	}
	return nil
}

// An offline region defined by a style URL, geographic bounding box, zoom
// range, and device pixel ratio.
//
// Both min_zoom and max_zoom must be ≥ 0, and max_zoom must be ≥ min_zoom.
//
// max_zoom may be ∞, in which case for each tile source, the region will
// include tiles from min_zoom up to the maximum zoom level provided by that
// source.
//
// pixel_ratio must be ≥ 0 and should typically be 1.0 or 2.0.
//
// Free one with `offline_tile_pyramid_region_definition_destroy`. Crosses
// threads.
Offline_Tile_Pyramid_Region_Definition :: struct {
	// Every field but `bounds` is private to this package.
	style_url:          string, // Owned.
	bounds:             mln_style.Lat_Lng_Bounds,
	min_zoom:           f64,
	max_zoom:           f64,
	pixel_ratio:        f32,
	include_ideographs: bool,
	// What `style_url` is from. Not compared.
	allocator:          runtime.Allocator,
}

// Fails with `Error_Kind.Invalid_Argument` for a negative or reversed zoom
// range, or a negative or infinite pixel ratio. Copies `style_url`. Returns
// memory from `allocator`; free it with
// `offline_tile_pyramid_region_definition_destroy`.
offline_tile_pyramid_region_definition_make :: proc(
	style_url: string,
	bounds: mln_style.Lat_Lng_Bounds,
	min_zoom, max_zoom: f64,
	pixel_ratio: f32,
	include_ideographs: bool,
	allocator := context.allocator,
) -> (
	definition: Offline_Tile_Pyramid_Region_Definition,
	err: mln_style.Error,
) {
	check_definition(min_zoom, max_zoom, pixel_ratio) or_return
	definition = {
		style_url          = strings.clone(style_url, allocator),
		bounds             = bounds,
		min_zoom           = min_zoom,
		max_zoom           = max_zoom,
		pixel_ratio        = pixel_ratio,
		include_ideographs = include_ideographs,
		allocator          = allocator,
	}
	return definition, nil
}

// Returns memory from `allocator`; free it with
// `offline_tile_pyramid_region_definition_destroy`.
@(require_results)
offline_tile_pyramid_region_definition_clone :: proc(
	self: ^Offline_Tile_Pyramid_Region_Definition,
	allocator := context.allocator,
) -> Offline_Tile_Pyramid_Region_Definition {
	clone := self^
	clone.style_url = strings.clone(self.style_url, allocator)
	clone.allocator = allocator
	return clone
}

offline_tile_pyramid_region_definition_destroy :: proc(self: ^Offline_Tile_Pyramid_Region_Definition) {
	delete(self.style_url, self.allocator)
	self^ = {}
}

@(require_results)
offline_tile_pyramid_region_definition_equal :: proc(a, b: ^Offline_Tile_Pyramid_Region_Definition) -> bool {
	(a.style_url == b.style_url) or_return
	mln_style.lat_lng_bounds_equal(&a.bounds, &b.bounds) or_return
	(a.min_zoom == b.min_zoom) or_return
	(a.max_zoom == b.max_zoom) or_return
	(a.pixel_ratio == b.pixel_ratio) or_return
	return a.include_ideographs == b.include_ideographs
}

// An offline region defined by a style URL, geometry, zoom range, and
// device pixel ratio.
//
// Both min_zoom and max_zoom must be ≥ 0, and max_zoom must be ≥ min_zoom.
//
// max_zoom may be ∞, in which case for each tile source, the region will
// include tiles from min_zoom up to the maximum zoom level provided by that
// source.
//
// pixel_ratio must be ≥ 0 and should typically be 1.0 or 2.0.
//
// Free one with `offline_geometry_region_definition_destroy`. Crosses threads.
Offline_Geometry_Region_Definition :: struct {
	// Every field but `geometry` is private to this package.
	style_url:          string, // Owned.
	geometry:           geo_types.Geometry(f64), // Owned.
	min_zoom:           f64,
	max_zoom:           f64,
	pixel_ratio:        f32,
	include_ideographs: bool,
	// What `style_url` is from. Not compared.
	allocator:          runtime.Allocator,
}

// Fails with `Error_Kind.Invalid_Argument` for a negative or reversed zoom
// range, or a negative or infinite pixel ratio. Copies `style_url`, and takes
// ownership of `geometry` on every path. Returns memory from `allocator`; free
// it with `offline_geometry_region_definition_destroy`.
offline_geometry_region_definition_make :: proc(
	style_url: string,
	geometry: geo_types.Geometry(f64),
	min_zoom, max_zoom: f64,
	pixel_ratio: f32,
	include_ideographs: bool,
	allocator := context.allocator,
) -> (
	definition: Offline_Geometry_Region_Definition,
	err: mln_style.Error,
) {
	geometry := geometry
	if err = check_definition(min_zoom, max_zoom, pixel_ratio); err != nil {
		geo_types.geometry_destroy(&geometry)
		return {}, err
	}
	definition = {
		style_url          = strings.clone(style_url, allocator),
		geometry           = geometry,
		min_zoom           = min_zoom,
		max_zoom           = max_zoom,
		pixel_ratio        = pixel_ratio,
		include_ideographs = include_ideographs,
		allocator          = allocator,
	}
	return definition, nil
}

// Returns memory from `allocator`; free it with
// `offline_geometry_region_definition_destroy`.
@(require_results)
offline_geometry_region_definition_clone :: proc(
	self: ^Offline_Geometry_Region_Definition,
	allocator := context.allocator,
) -> Offline_Geometry_Region_Definition {
	clone := self^
	clone.style_url = strings.clone(self.style_url, allocator)
	clone.geometry = geo_types.geometry_clone(&self.geometry, allocator)
	clone.allocator = allocator
	return clone
}

offline_geometry_region_definition_destroy :: proc(self: ^Offline_Geometry_Region_Definition) {
	delete(self.style_url, self.allocator)
	geo_types.geometry_destroy(&self.geometry)
	self^ = {}
}

@(require_results)
offline_geometry_region_definition_equal :: proc(a, b: ^Offline_Geometry_Region_Definition) -> bool {
	(a.style_url == b.style_url) or_return
	geo_types.geometry_equal(&a.geometry, &b.geometry) or_return
	(a.min_zoom == b.min_zoom) or_return
	(a.max_zoom == b.max_zoom) or_return
	(a.pixel_ratio == b.pixel_ratio) or_return
	return a.include_ideographs == b.include_ideographs
}

// The offline region definition types supported. Free one with
// `offline_region_definition_destroy`.
Offline_Region_Definition :: union #no_nil {
	Offline_Tile_Pyramid_Region_Definition,
	Offline_Geometry_Region_Definition,
}

// Returns memory from `allocator`; free it with
// `offline_region_definition_destroy`.
@(require_results)
offline_region_definition_clone :: proc(
	self: ^Offline_Region_Definition,
	allocator := context.allocator,
) -> Offline_Region_Definition {
	switch &r in self {
	case Offline_Tile_Pyramid_Region_Definition:
		return offline_tile_pyramid_region_definition_clone(&r, allocator)
	case Offline_Geometry_Region_Definition:
		return offline_geometry_region_definition_clone(&r, allocator)
	}
	return {}
}

offline_region_definition_destroy :: proc(self: ^Offline_Region_Definition) {
	switch &r in self {
	case Offline_Tile_Pyramid_Region_Definition:
		offline_tile_pyramid_region_definition_destroy(&r)
	case Offline_Geometry_Region_Definition:
		offline_geometry_region_definition_destroy(&r)
	}
	self^ = Offline_Tile_Pyramid_Region_Definition{}
}

@(require_results)
offline_region_definition_equal :: proc(a, b: ^Offline_Region_Definition) -> bool {
	switch &x in a {
	case Offline_Tile_Pyramid_Region_Definition:
		y, ok := &b.(Offline_Tile_Pyramid_Region_Definition)
		return ok && offline_tile_pyramid_region_definition_equal(&x, y)
	case Offline_Geometry_Region_Definition:
		y, ok := &b.(Offline_Geometry_Region_Definition)
		return ok && offline_geometry_region_definition_equal(&x, y)
	}
	return false
}

// The members both kinds of definition have.

// Borrowed: valid while `self` holds it.
@(require_results)
offline_region_definition_style_url :: proc(self: ^Offline_Region_Definition) -> string {
	switch &r in self {
	case Offline_Tile_Pyramid_Region_Definition:
		return r.style_url
	case Offline_Geometry_Region_Definition:
		return r.style_url
	}
	return ""
}

@(require_results)
offline_region_definition_min_zoom :: proc(self: ^Offline_Region_Definition) -> f64 {
	switch &r in self {
	case Offline_Tile_Pyramid_Region_Definition:
		return r.min_zoom
	case Offline_Geometry_Region_Definition:
		return r.min_zoom
	}
	return 0
}

@(require_results)
offline_region_definition_max_zoom :: proc(self: ^Offline_Region_Definition) -> f64 {
	switch &r in self {
	case Offline_Tile_Pyramid_Region_Definition:
		return r.max_zoom
	case Offline_Geometry_Region_Definition:
		return r.max_zoom
	}
	return 0
}

@(require_results)
offline_region_definition_pixel_ratio :: proc(self: ^Offline_Region_Definition) -> f32 {
	switch &r in self {
	case Offline_Tile_Pyramid_Region_Definition:
		return r.pixel_ratio
	case Offline_Geometry_Region_Definition:
		return r.pixel_ratio
	}
	return 0
}

@(require_results)
offline_region_definition_include_ideographs :: proc(self: ^Offline_Region_Definition) -> bool {
	switch &r in self {
	case Offline_Tile_Pyramid_Region_Definition:
		return r.include_ideographs
	case Offline_Geometry_Region_Definition:
		return r.include_ideographs
	}
	return false
}

when ODIN_TEST || HAS_CACHE_DATABASE {
	// Decodes a region definition from JSON. A definition that isn't one fails
	// with `Error_Kind.Failed`, and one with invalid values with the
	// constructors' error. Returns memory from `allocator`; free it with
	// `offline_region_definition_destroy`.
	@(private)
	decode_offline_region_definition :: proc(
		region: []u8,
		allocator := context.allocator,
	) -> (
		definition: Offline_Region_Definition,
		err: mln_style.Error,
	) {
		malformed :: proc() -> mln_style.Error {
			return mln_style.error_failed("Malformed offline region definition")
		}
		number :: proc(doc: serde_json.Object, name: string) -> (value: f64, ok: bool, err: mln_style.Error) {
			member, present := serde_json.object_get(doc, name)
			if !present {
				return 0, false, nil
			}
			value, ok = serde_json.value_as_f64(member)
			if !ok {
				return 0, false, malformed()
			}
			return value, true, nil
		}
		failed :: proc(e: geojson.Error) -> mln_style.Error {
			b := strings.builder_make(context.temp_allocator)
			geojson.error_format(&b, e)
			return mln_style.error_failed(strings.to_string(b))
		}

		parsed, parse_err := serde_json.from_slice(region, allocator)
		defer serde_json.value_destroy(&parsed, allocator)
		if parse_err != nil {
			return {}, malformed()
		}
		doc, is_object := parsed.(serde_json.Object)
		if !is_object {
			return {}, malformed()
		}

		style_url, has_style_url := serde_json.value_as_str(serde_json.value_index(doc, "style_url"))
		if !has_style_url {
			return {}, malformed()
		}
		min_zoom, has_min_zoom := number(doc, "min_zoom") or_return
		if !has_min_zoom {
			return {}, malformed()
		}
		max_zoom, has_max_zoom := number(doc, "max_zoom") or_return
		if !has_max_zoom {
			max_zoom = math.INF_F64
		}
		pixel_ratio, has_pixel_ratio := number(doc, "pixel_ratio") or_return
		if !has_pixel_ratio {
			return {}, malformed()
		}
		include_ideographs := true
		if member, present := serde_json.object_get(doc, "include_ideographs"); present {
			ok: bool
			include_ideographs, ok = serde_json.value_as_bool(member)
			if !ok {
				return {}, malformed()
			}
		}

		if member, present := serde_json.object_get(doc, "bounds"); present {
			// A definition with `bounds` is a tile pyramid, whatever its
			// `geometry`.
			bounds, is_array := member.(serde_json.Array)
			if !is_array || len(bounds) != 4 {
				return {}, malformed()
			}
			// South, west, north, east.
			edges: [4]f64
			for edge, i in bounds {
				ok: bool
				edges[i], ok = serde_json.value_as_f64(edge)
				if !ok {
					return {}, malformed()
				}
			}
			southwest := mln_style.lat_lng_make(edges[0], edges[1]) or_return
			northeast := mln_style.lat_lng_make(edges[2], edges[3]) or_return
			return offline_tile_pyramid_region_definition_make(
				style_url,
				mln_style.lat_lng_bounds_hull(southwest, northeast),
				min_zoom,
				max_zoom,
				f32(pixel_ratio),
				include_ideographs,
				allocator,
			)
		}

		member := serde_json.value_index(doc, "geometry")
		if !serde_json.value_is_object(member) {
			return {}, malformed()
		}
		geojson_geometry, json_err := geojson.geometry_from_json(member, allocator)
		if json_err != nil {
			return {}, failed(geojson.error_from_serde_json_error(json_err))
		}
		geometry, geometry_err := mln_style.geometry(geojson_geometry, allocator)
		if geometry_err != nil {
			return {}, failed(geometry_err)
		}
		return offline_geometry_region_definition_make(
			style_url,
			geometry,
			min_zoom,
			max_zoom,
			f32(pixel_ratio),
			include_ideographs,
			allocator,
		)
	}

	// Returns memory from `allocator`.
	@(private, require_results)
	encode_offline_region_definition :: proc(
		region: ^Offline_Region_Definition,
		allocator := context.allocator,
	) -> string {
		b := strings.builder_make(allocator)
		json_ := serde_json.Serializer {
			b = &b,
		}
		serde_json.serializer_begin_object(&json_)

		// Encode common properties
		serde_json.serializer_key(&json_, "style_url")
		serde_json.serializer_str(&json_, offline_region_definition_style_url(region))
		serde_json.serializer_key(&json_, "min_zoom")
		serde_json.serializer_f64(&json_, offline_region_definition_min_zoom(region))
		if max_zoom := offline_region_definition_max_zoom(region); support.is_finite(max_zoom) {
			serde_json.serializer_key(&json_, "max_zoom")
			serde_json.serializer_f64(&json_, max_zoom)
		}
		serde_json.serializer_key(&json_, "pixel_ratio")
		serde_json.serializer_f64(&json_, f64(offline_region_definition_pixel_ratio(region)))
		serde_json.serializer_key(&json_, "include_ideographs")
		serde_json.serializer_bool(&json_, offline_region_definition_include_ideographs(region))

		// Encode specific properties
		switch &r in region {
		case Offline_Tile_Pyramid_Region_Definition:
			bounds := &r.bounds
			edges := [4]f64{bounds.sw.lat, bounds.sw.lon, bounds.ne.lat, bounds.ne.lon}
			serde_json.serializer_key(&json_, "bounds")
			serde_json.serializer_begin_array(&json_)
			for edge in edges {
				serde_json.serializer_element(&json_)
				serde_json.serializer_f64(&json_, edge)
			}
			serde_json.serializer_end_array(&json_)
		case Offline_Geometry_Region_Definition:
			geometry := geojson.geometry_value_from_geometry(&r.geometry, allocator)
			defer geojson.geometry_value_destroy(&geometry, allocator)
			serde_json.serializer_key(&json_, "geometry")
			geojson.geometry_value_to_json(&json_, &geometry)
		}

		serde_json.serializer_end_object(&json_)
		return strings.to_string(b)
	}
}

// Arbitrary binary region metadata, which the database stores and returns
// as is.
Offline_Region_Metadata :: [dynamic]u8

// A region is either inactive (not downloading, but previously-downloaded
// resources are available for use), or active (resources are being
// downloaded or will be downloaded, if necessary, when network access is
// available).
Offline_Region_Download_State :: enum {
	Inactive,
	Active,
}

// A region's status: its active/inactive state, the number of resources that
// have completed downloading and their total size in bytes, and the total
// number of resources that are required. `==` compares two.
Offline_Region_Status :: struct {
	download_state:                     Offline_Region_Download_State,

	// The number of resources that have been fully downloaded and are ready
	// for offline access.
	completed_resource_count:           u64,

	// The cumulative size, in bytes, of all resources (inclusive of tiles)
	// that have been fully downloaded.
	completed_resource_size:            u64,

	// The number of tiles that are known to be required for this region.
	// This is a subset of `completed_resource_count`.
	completed_tile_count:               u64,

	// The number of tiles that are known to be required for this region.
	required_tile_count:                u64,

	// The cumulative size, in bytes, of all tiles that have been fully
	// downloaded. This is a subset of `completed_resource_size`.
	completed_tile_size:                u64,

	// The number of resources that are known to be required for this
	// region. See `required_resource_count_is_precise` for an important caveat
	// about this number.
	required_resource_count:            u64,

	// True when `required_resource_count` is a precise count of the
	// required resources, and false when it is merely a lower bound.
	required_resource_count_is_precise: bool,
}

@(require_results)
offline_region_status_complete :: proc(self: ^Offline_Region_Status) -> bool {
	return self.completed_resource_count >= self.required_resource_count
}

// How long a region's stored resources stay usable, from their caching rules.
// `==` compares two.
Offline_Region_Expiry :: struct {
	// When the first of the region's resources goes stale, which may have
	// passed; nil if none ever does. Maps show a stale resource while
	// they revalidate it, unless it must revalidate first, and a download
	// refreshes it.
	stale_after:             Maybe(Timestamp),
	// When the first of its resources that must revalidate once stale
	// stops being usable until maps reach the server, which may have
	// passed; nil if none ever does.
	usable_offline_until:    Maybe(Timestamp),
	// The resources that are stale now, tiles included.
	stale_resource_count:    u64,
	// The stale resources that maps can't use now until they reach the
	// server.
	unusable_resource_count: u64,
}

// A region can have a single observer, which gets notified whenever a
// change to the region's status occurs. The procs run on the database
// thread. The download calls them re-entrantly, e.g. an observer that
// deactivates the download from `status_changed` gets a nested
// `status_changed`.
//
// It is embedded in its implementation; share it with
// `offline_region_observer_retain` and `offline_region_observer_release`.
Offline_Region_Observer :: struct {
	owner:  ^support.Arc,
	vtable: ^Offline_Region_Observer_VTable,
}

Offline_Region_Observer_VTable :: struct {
	// Notified of a change in the status of an offline region. nil ignores it.
	status_changed: proc(self: ^Offline_Region_Observer, status: Offline_Region_Status),

	// Notified of errors encountered while downloading regional resources. nil
	// ignores them. `error` is borrowed for the call: a keeper clones it with
	// `resource_error_clone`.
	response_error: proc(self: ^Offline_Region_Observer, error: Resource_Error),
}

offline_region_observer_status_changed :: proc(self: ^Offline_Region_Observer, status: Offline_Region_Status) {
	if self.vtable.status_changed != nil {
		self.vtable.status_changed(self, status)
	}
}

offline_region_observer_response_error :: proc(self: ^Offline_Region_Observer, error: Resource_Error) {
	if self.vtable.response_error != nil {
		self.vtable.response_error(self, error)
	}
}

// A new strong reference to `self` (nil stays nil).
offline_region_observer_retain :: proc(self: ^Offline_Region_Observer) -> ^Offline_Region_Observer {
	return support.arc_clone(self)
}

// Releases a strong reference; the last one destroys the implementation. Nil is
// allowed.
offline_region_observer_release :: proc(self: ^Offline_Region_Observer) {
	if self != nil {
		support.arc_release(self.owner)
	}
}

// A region in the offline database. Free one with `offline_region_destroy`.
// Crosses threads.
Offline_Region :: struct {
	// The database's id for the region.
	id:         i64,
	// The area and zoom levels the region downloads.
	definition: Offline_Region_Definition, // Owned.
	// The app's bytes for the region.
	metadata:   Offline_Region_Metadata, // Owned.
	// What the definition and the metadata are from: whoever replaces one
	// allocates the new one from it. Not compared.
	allocator:  runtime.Allocator,
}

// Returns memory from `allocator`; free it with `offline_region_destroy`.
@(require_results)
offline_region_clone :: proc(self: ^Offline_Region, allocator := context.allocator) -> Offline_Region {
	return {
		id = self.id,
		definition = offline_region_definition_clone(&self.definition, allocator),
		metadata = slice.clone_to_dynamic(self.metadata[:], allocator),
		allocator = allocator,
	}
}

offline_region_destroy :: proc(self: ^Offline_Region) {
	offline_region_definition_destroy(&self.definition)
	delete(self.metadata)
	self^ = {}
}

@(require_results)
offline_region_equal :: proc(a, b: ^Offline_Region) -> bool {
	(a.id == b.id) or_return
	offline_region_definition_equal(&a.definition, &b.definition) or_return
	return slice.equal(a.metadata[:], b.metadata[:])
}

when HAS_CACHE_DATABASE {
	// Free it with `offline_regions_destroy`.
	@(private)
	Offline_Regions :: [dynamic]Offline_Region

	// Destroys each region and frees the array.
	@(private)
	offline_regions_destroy :: proc(self: ^Offline_Regions) {
		support.destroy_all(self[:], offline_region_destroy)
		delete(self^)
		self^ = {}
	}
}
