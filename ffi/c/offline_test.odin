#+test
#+private file
package mln_ffi_c

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
// feature: sqlite-cache
@(require) import "core:sync"
import "core:testing"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import "mln:support"
import "mln:support/testkit"

view :: proc(text: string) -> mln_buffer_view {
	return mln_buffer_view{data = raw_data(text), size = uint(len(text))}
}

pyramid :: proc() -> mln_offline_region_definition {
	return mln_offline_region_definition {
		size = size_of(mln_offline_region_definition),
		style_url = view("custom://style.json"),
		min_zoom = 0.0,
		max_zoom = math.INF_F64,
		pixel_ratio = 2.0,
		include_ideographs = true,
		type = .TILE_PYRAMID,
		shape = {
			bounds = {southwest = {latitude = 1.0, longitude = 2.0}, northeast = {latitude = 3.0, longitude = 4.0}},
		},
	}
}

shaped :: proc(geometry: string) -> mln_offline_region_definition {
	descriptor := pyramid()
	descriptor.min_zoom = 5.0
	descriptor.max_zoom = 6.0
	descriptor.pixel_ratio = 1.0
	descriptor.include_ideographs = false
	descriptor.type = .GEOMETRY
	descriptor.shape = {
		geometry = view(geometry),
	}
	return descriptor
}

// The caller frees the definition with
// `mln_engine.offline_region_definition_destroy`.
convert :: proc(
	descriptor: ^mln_offline_region_definition,
) -> (
	value: mln_engine.Offline_Region_Definition,
	err: Error,
) {
	return definition(descriptor)
}

@(test)
offline__tests__an_expiry_sets_the_times_it_has :: proc(t: ^testing.T) {
	testkit.begin(t)
	none := expiry(&mln_engine.Offline_Region_Expiry{})
	testing.expect_value(t, none.fields, mln_offline_region_expiry_fields{})
	stale := expiry(
		&mln_engine.Offline_Region_Expiry {
			stale_after = mln_engine.Timestamp(10),
			stale_resource_count = 3,
			unusable_resource_count = 1,
		},
	)
	testing.expect_value(t, stale.fields, mln_offline_region_expiry_fields{.STALE_AFTER})
	testing.expect_value(t, stale.stale_after_unix_ms, 10_000)
	testing.expect_value(t, stale.stale_resource_count, 3)
	testing.expect_value(t, stale.unusable_resource_count, 1)
	offline := expiry(&mln_engine.Offline_Region_Expiry{usable_offline_until = mln_engine.Timestamp(20)})
	testing.expect_value(t, offline.fields, mln_offline_region_expiry_fields{.USABLE_OFFLINE_UNTIL})
	testing.expect_value(t, offline.usable_offline_until_unix_ms, 20_000)
}

// Why `descriptor` converts to no definition: in temp memory, or a text that
// names what is wrong when it does.
message :: proc(descriptor: mln_offline_region_definition) -> string {
	descriptor := descriptor
	value, err := convert(&descriptor)
	defer mln_engine.offline_region_definition_destroy(&value)
	return err.message if err != nil else "the definition converted"
}

@(test)
offline__tests__a_region_lends_the_definition_it_was_created_with :: proc(t: ^testing.T) {
	testkit.begin(t)
	line := `{"type":"LineString","coordinates":[[2,1],[4,3]]}`
	for descriptor in ([?]mln_offline_region_definition{pyramid(), shaped(line)}) {
		descriptor := descriptor
		value, err := convert(&descriptor)
		defer mln_engine.offline_region_definition_destroy(&value)
		if !testing.expect(t, err == nil, "the definition is valid") {
			continue
		}
		region := lent_region_from_parts(7, &value, {1, 2})
		defer lent_region_destroy(&region)
		info := lent_region_info(&region)
		testing.expect_value(t, info.id, 7)
		testing.expect_value(t, info.metadata_size, 2)
		lent := info.definition
		testing.expect_value(t, lent.type, descriptor.type)
		testing.expect_value(t, lent.min_zoom, descriptor.min_zoom)
		testing.expect_value(t, lent.max_zoom, descriptor.max_zoom)
		testing.expect_value(t, lent.pixel_ratio, descriptor.pixel_ratio)
		testing.expect_value(t, lent.include_ideographs, descriptor.include_ideographs)
		// The info's views point into `region`, which is live, and each union
		// read is of the member that the type names.
		if testing.expect(t, info.metadata != nil) {
			testing.expect_value(t, slice.from_ptr(info.metadata, 2)[1], 2)
		}
		url, url_err := buffer_text(lent.style_url, "url")
		testing.expect(t, url_err == nil)
		testing.expect_value(t, url, "custom://style.json")
		if descriptor.type == .TILE_PYRAMID {
			given := descriptor.shape.bounds
			testing.expect_value(t, lent.shape.bounds.southwest.longitude, given.southwest.longitude)
			testing.expect_value(t, lent.shape.bounds.northeast.latitude, given.northeast.latitude)
		} else {
			geometry, geometry_err := buffer_text(lent.shape.geometry, "geometry")
			testing.expect(t, geometry_err == nil)
			testing.expect(t, strings.contains(geometry, "LineString"), geometry)
		}
	}
	descriptor := pyramid()
	value, err := convert(&descriptor)
	defer mln_engine.offline_region_definition_destroy(&value)
	testing.expect(t, err == nil, "the definition is valid")
	empty := lent_region_from_parts(8, &value, {})
	defer lent_region_destroy(&empty)
	testing.expect(t, lent_region_info(&empty).metadata == nil)
}

@(test)
offline__tests__a_definition_needs_ordered_bounds_and_zooms :: proc(t: ^testing.T) {
	testkit.begin(t)
	inverted := pyramid()
	off_globe := pyramid()
	zooms := pyramid()
	ratio := pyramid()
	no_style := pyramid()
	inverted.shape.bounds.southwest.longitude = 5.0
	off_globe.shape.bounds.northeast.latitude = 91.0
	zooms.min_zoom = 4.0
	zooms.max_zoom = 2.0
	ratio.pixel_ratio = math.nan_f32()
	no_style.style_url = {
		data = nil,
		size = 0,
	}
	testing.expect_value(t, message(inverted), "offline region bounds are invalid")
	testing.expect_value(t, message(off_globe), "offline region bounds are invalid")
	testing.expect_value(t, message(zooms), "offline region zoom range is invalid")
	testing.expect_value(t, message(ratio), "offline region pixel ratio is invalid")
	testing.expect_value(t, message(no_style), "offline region style URL must not be empty")
	no_type := pyramid()
	no_type.type = mln_offline_region_definition_type(3)
	given := message(no_type)
	testing.expect(t, strings.contains(given, "names no type"), given)
}

@(test)
offline__tests__a_geometry_is_one_geojson_geometry_with_a_coordinate :: proc(t: ^testing.T) {
	testkit.begin(t)
	given := message(shaped("not json"))
	testing.expect(t, strings.has_prefix(given, "geometry is not valid JSON"), given)
	given = message(shaped(`{"type":"Point"}`))
	testing.expect(t, strings.has_prefix(given, "geometry is invalid"), given)
	feature := `{"type":"Feature","properties":{},"geometry":{"type":"Point","coordinates":[1,2]}}`
	testing.expect_value(t, message(shaped(feature)), "geometry must contain one GeoJSON Geometry")
	testing.expect_value(
		t,
		message(shaped(`{"type":"GeometryCollection","geometries":[]}`)),
		"offline region geometry must contain at least one coordinate",
	)
	testing.expect_value(t, message(shaped("")), "geometry must not be empty")
}

@(test)
offline__tests__an_update_checks_only_the_settings_it_sets :: proc(t: ^testing.T) {
	testkit.begin(t)
	update :: proc(fields: mln_offline_region_update_fields) -> mln_offline_region_update {
		return mln_offline_region_update {
			size = size_of(mln_offline_region_update),
			fields = fields,
			metadata = nil,
			metadata_size = 3,
			download_state = mln_offline_region_download_state(9),
			observed_events = transmute(mln_runtime_event_flags)max(u64),
		}
	}
	// Local updates, whose null metadata is read only when set.
	{
		unset := update({})
		value, err := region_update(&unset)
		defer mln_runtime.offline_region_update_destroy(&value)
		testing.expect(t, err == nil, "the unread members are not checked")
		defaults: mln_runtime.Offline_Region_Update
		testing.expect(t, mln_runtime.offline_region_update_equal(&value, &defaults))
	}
	Case :: struct {
		fields:   mln_offline_region_update_fields,
		expected: string,
	}
	cases := [4]Case {
		{{.METADATA}, "metadata"},
		{{.DOWNLOAD_STATE}, "download state"},
		{{.OBSERVED_EVENTS}, "unknown bits"},
		{transmute(mln_offline_region_update_fields)u32(1 << 31), "unknown bits"},
	}
	for c_ in cases {
		set := update(c_.fields)
		value, err := region_update(&set)
		defer mln_runtime.offline_region_update_destroy(&value)
		if !testing.expectf(t, err != nil, "the update is accepted: %s", c_.expected) {
			continue
		}
		testing.expect(t, strings.contains(err.message, c_.expected), err.message)
	}
}

// The operations against a real cache database, and the conversions that the
// tests above leave out.

// A region that a completion lent. Its texts are from the process allocator:
// free it with `region_copy_destroy`.
Region_Copy :: struct {
	id:                 mln_offline_region_id,
	type:               mln_offline_region_definition_type,
	bounds:             mln_lat_lng_bounds,
	geometry:           string, // Owned.
	style_url:          string, // Owned.
	min_zoom, max_zoom: f64,
	pixel_ratio:        f32,
	include_ideographs: bool,
	metadata:           string, // Owned.
	null_metadata:      bool,
}

region_copy_destroy :: proc(self: ^Region_Copy) {
	allocator := support.process_allocator()
	delete(self.geometry, allocator)
	delete(self.style_url, allocator)
	delete(self.metadata, allocator)
	self^ = {}
}

// What a completion was called with. Its memory is from the process allocator:
// free it with `outcome_destroy`.
Outcome :: struct {
	status:     mln_status,
	diagnostic: string, // Owned.
	null_value: bool,
	count:      uint,
	regions:    [dynamic]Region_Copy, // Owned.
	progress:   mln_offline_region_status,
	expiry:     mln_offline_region_expiry,
}

outcome_destroy :: proc(self: ^Outcome) {
	delete(self.diagnostic, support.process_allocator())
	support.destroy_list(&self.regions, region_copy_destroy)
	self^ = {}
}

copy_text :: proc(text: mln_buffer_view) -> string {
	lent := string(([^]u8)(text.data)[:text.size])
	return strings.clone(lent, support.process_allocator())
}

// Sends an `Outcome` with a copy of each value. A value's type is the one that
// its size names: the three differ.
send_outcome :: proc "c" (user_data: rawptr, result: ^mln_completion_result) {
	#assert(size_of(mln_offline_region_info) != size_of(mln_offline_region_status))
	#assert(size_of(mln_offline_region_info) != size_of(mln_offline_region_expiry))
	#assert(size_of(mln_offline_region_status) != size_of(mln_offline_region_expiry))
	context = library_context()
	outcome := Outcome {
		status     = result.status,
		diagnostic = copy_text(result.diagnostic),
		null_value = result.value == nil,
		count      = result.value_count,
	}
	if result.value != nil {
		switch result.value_size {
		case size_of(mln_offline_region_info):
			outcome.regions = make([dynamic]Region_Copy, support.process_allocator())
			for info in slice.from_ptr((^mln_offline_region_info)(result.value), int(result.value_count)) {
				given := info.definition
				region := Region_Copy {
					id                 = info.id,
					type               = given.type,
					style_url          = copy_text(given.style_url),
					min_zoom           = given.min_zoom,
					max_zoom           = given.max_zoom,
					pixel_ratio        = given.pixel_ratio,
					include_ideographs = given.include_ideographs,
					metadata           = copy_text({data = info.metadata, size = info.metadata_size}),
					null_metadata      = info.metadata == nil,
				}
				if given.type == .GEOMETRY {
					region.geometry = copy_text(given.shape.geometry)
				} else {
					region.bounds = given.shape.bounds
				}
				append(&outcome.regions, region)
			}
		case size_of(mln_offline_region_status):
			outcome.progress = (^mln_offline_region_status)(result.value)^
		case size_of(mln_offline_region_expiry):
			outcome.expiry = (^mln_offline_region_expiry)(result.value)^
		}
	}
	// The sender that `channel_completion` boxed.
	support.sender_send((^support.Sender(Outcome))(user_data)^, outcome)
}

// One operation of `runtime_`, sent with `completion`.
Operation :: struct {
	id:         mln_offline_region_id,
	definition: ^mln_offline_region_definition,
	metadata:   string,
	update:     mln_offline_region_update,
	path:       string,
	call:       proc(runtime_: mln_runtime_, self: ^Operation, completion: ^mln_completion) -> mln_status,
}

create_region :: proc(runtime_: mln_runtime_, self: ^Operation, completion: ^mln_completion) -> mln_status {
	return _export_mln_runtime_create_offline_region(
		runtime_,
		self.definition,
		raw_data(self.metadata),
		uint(len(self.metadata)),
		completion,
		nil,
	)
}

list_regions :: proc(runtime_: mln_runtime_, _: ^Operation, completion: ^mln_completion) -> mln_status {
	return _export_mln_runtime_list_offline_regions(runtime_, completion, nil)
}

merge_regions :: proc(runtime_: mln_runtime_, self: ^Operation, completion: ^mln_completion) -> mln_status {
	return _export_mln_runtime_merge_offline_regions(runtime_, view(self.path), completion, nil)
}

update_region :: proc(runtime_: mln_runtime_, self: ^Operation, completion: ^mln_completion) -> mln_status {
	return _export_mln_runtime_update_offline_region(runtime_, self.id, &self.update, completion, nil)
}

region_progress :: proc(runtime_: mln_runtime_, self: ^Operation, completion: ^mln_completion) -> mln_status {
	return _export_mln_runtime_get_offline_region_status(runtime_, self.id, completion, nil)
}

region_expiry :: proc(runtime_: mln_runtime_, self: ^Operation, completion: ^mln_completion) -> mln_status {
	return _export_mln_runtime_get_offline_region_expiry(runtime_, self.id, completion, nil)
}

invalidate_region :: proc(runtime_: mln_runtime_, self: ^Operation, completion: ^mln_completion) -> mln_status {
	return _export_mln_runtime_invalidate_offline_region(runtime_, self.id, completion, nil)
}

delete_region :: proc(runtime_: mln_runtime_, self: ^Operation, completion: ^mln_completion) -> mln_status {
	return _export_mln_runtime_delete_offline_region(runtime_, self.id, completion, nil)
}

// Sends `operation_` and waits for its result. The caller frees it with
// `outcome_destroy`.
run :: proc(runtime_: mln_runtime_, operation_: Operation, loc := #caller_location) -> Outcome {
	operation_ := operation_
	completion, receiver := channel_completion(Outcome, send_outcome)
	defer support.receiver_destroy(&receiver)
	accepted := operation_.call(runtime_, &operation_, &completion)
	fmt.assertf(accepted == .OK, "the operation returned %v", accepted, loc = loc)
	outcome, ran := support.receiver_recv(receiver)
	fmt.assertf(ran, "the completion ran", loc = loc)
	return outcome
}

// Checks that a result is one region, and gives it. Borrows `outcome`.
one_region :: proc(t: ^testing.T, outcome: ^Outcome, loc := #caller_location) -> Region_Copy {
	testing.expect_value(t, outcome.status, mln_status.OK, loc)
	testing.expect_value(t, outcome.diagnostic, "", loc)
	if testing.expect_value(t, len(outcome.regions), 1, loc) {
		return outcome.regions[0]
	}
	return {}
}

// A runtime whose cache database is `name` in `directory`.
create_with_cache :: proc(directory, name: string, loc := #caller_location) -> mln_runtime_ {
	path, _ := os.join_path({directory, name}, context.temp_allocator)
	options := mln_runtime_options {
		size       = size_of(mln_runtime_options),
		cache_path = view(path),
	}
	runtime_: mln_runtime_
	created := _export_mln_runtime_create(&options, &runtime_, nil)
	fmt.assertf(created == .OK, "mln_runtime_create returned %v", created, loc = loc)
	return runtime_
}

LINE :: `{"type":"LineString","coordinates":[[2,1],[4,3]]}`

when FEATURE_SQLITE_CACHE {
	@(test)
	port__offline__a_region_lives_from_its_creation_to_its_deletion :: proc(t: ^testing.T) {
		testkit.begin(t)
		runtime_ := create_with_cache(testkit.temp_dir(t), "cache.db")
		defer release(runtime_)
		{
			// No regions: a null value, not an empty one.
			none := run(runtime_, {call = list_regions})
			defer outcome_destroy(&none)
			testing.expect_value(t, none.status, mln_status.OK)
			testing.expect(t, none.null_value)
			testing.expect_value(t, none.count, 0)
		}
		bounded := pyramid()
		first := run(runtime_, {call = create_region, definition = &bounded, metadata = "ab"})
		defer outcome_destroy(&first)
		created := one_region(t, &first)
		testing.expect_value(t, created.type, mln_offline_region_definition_type.TILE_PYRAMID)
		testing.expect_value(t, created.bounds, bounded.shape.bounds)
		testing.expect_value(t, created.style_url, "custom://style.json")
		testing.expect_value(t, created.min_zoom, 0)
		testing.expect_value(t, created.max_zoom, math.INF_F64)
		testing.expect_value(t, created.pixel_ratio, 2)
		testing.expect(t, created.include_ideographs)
		testing.expect_value(t, created.metadata, "ab")

		line := shaped(LINE)
		second := run(runtime_, {call = create_region, definition = &line})
		defer outcome_destroy(&second)
		lined := one_region(t, &second)
		testing.expect(t, lined.id != created.id)
		testing.expect_value(t, lined.type, mln_offline_region_definition_type.GEOMETRY)
		testing.expect_value(t, lined.min_zoom, 5)
		testing.expect_value(t, lined.max_zoom, 6)
		testing.expect(t, !lined.include_ideographs)
		testing.expect(t, lined.null_metadata)
		testing.expect(t, strings.contains(lined.geometry, "LineString"), lined.geometry)
		{
			both := run(runtime_, {call = list_regions})
			defer outcome_destroy(&both)
			testing.expect_value(t, both.count, 2)
			if testing.expect_value(t, len(both.regions), 2) {
				testing.expect_value(t, both.regions[0].id, created.id)
				testing.expect_value(t, both.regions[0].metadata, "ab")
				testing.expect_value(t, both.regions[1].id, lined.id)
				testing.expect_value(t, both.regions[1].geometry, lined.geometry)
			}
		}
		{
			progress := run(runtime_, {call = region_progress, id = lined.id})
			defer outcome_destroy(&progress)
			testing.expect_value(t, progress.status, mln_status.OK)
			testing.expect_value(t, progress.count, 1)
			testing.expect_value(t, progress.progress.download_state, mln_offline_region_download_state.INACTIVE)
			testing.expect(t, !progress.progress.complete)
		}
		{
			lasting := run(runtime_, {call = region_expiry, id = lined.id})
			defer outcome_destroy(&lasting)
			testing.expect_value(t, lasting.status, mln_status.OK)
			testing.expect_value(t, lasting.count, 1)
			testing.expect_value(t, lasting.expiry, mln_offline_region_expiry{})
		}
		{
			invalidated := run(runtime_, {call = invalidate_region, id = lined.id})
			defer outcome_destroy(&invalidated)
			testing.expect_value(t, invalidated.status, mln_status.OK)
			testing.expect(t, invalidated.null_value)
		}
		{
			deleted := run(runtime_, {call = delete_region, id = created.id})
			defer outcome_destroy(&deleted)
			testing.expect_value(t, deleted.status, mln_status.OK)
			testing.expect(t, deleted.null_value)
			left := run(runtime_, {call = list_regions})
			defer outcome_destroy(&left)
			testing.expect_value(t, one_region(t, &left).id, lined.id)
		}
	}

	// A provider that keeps a request unanswered, so that its download stays active.
	Holder :: struct {
		asked:  sync.Sema,
		handle: mln_resource_request, // Written once, before `asked` is posted.
	}

	hold_request :: proc "c" (user_data: rawptr, _: ^mln_resource_request_info, handle: mln_resource_request) {
		holder := (^Holder)(user_data)
		holder.handle = handle
		sync.sema_post(&holder.asked)
	}

	@(test)
	port__offline__an_update_changes_the_settings_it_sets :: proc(t: ^testing.T) {
		testkit.begin(t)
		holder: Holder
		runtime_ := create_with_cache(testkit.temp_dir(t), "cache.db")
		defer release(runtime_)
		provider := mln_resource_provider {
			size      = size_of(mln_resource_provider),
			callback  = hold_request,
			user_data = &holder,
		}
		provided := waiter_make()
		testing.expect_value(
			t,
			_export_mln_runtime_set_resource_provider(runtime_, &provider, &provided.descriptor, nil),
			mln_status.OK,
		)
		testing.expect_value(t, waiter_status(provided), mln_status.OK)
		bounded := pyramid()
		first := run(runtime_, {call = create_region, definition = &bounded, metadata = "ab"})
		defer outcome_destroy(&first)
		id := one_region(t, &first).id
		size := u32(size_of(mln_offline_region_update))
		{
			// Metadata that `fields` leaves out stays.
			update := mln_offline_region_update {
				size            = size,
				fields          = {.DOWNLOAD_STATE, .OBSERVED_EVENTS},
				download_state  = .ACTIVE,
				observed_events = {},
			}
			started := run(runtime_, {call = update_region, id = id, update = update})
			defer outcome_destroy(&started)
			testing.expect_value(t, one_region(t, &started).metadata, "ab")
			sync.sema_wait(&holder.asked)
			progress := run(runtime_, {call = region_progress, id = id})
			defer outcome_destroy(&progress)
			testing.expect_value(t, progress.progress.download_state, mln_offline_region_download_state.ACTIVE)
		}
		{
			text := "xyz"
			update := mln_offline_region_update {
				size           = size,
				fields         = {.METADATA, .DOWNLOAD_STATE},
				metadata       = raw_data(text),
				metadata_size  = 3,
				download_state = .INACTIVE,
			}
			renamed := run(runtime_, {call = update_region, id = id, update = update})
			defer outcome_destroy(&renamed)
			testing.expect_value(t, one_region(t, &renamed).metadata, "xyz")
			progress := run(runtime_, {call = region_progress, id = id})
			defer outcome_destroy(&progress)
			testing.expect_value(t, progress.progress.download_state, mln_offline_region_download_state.INACTIVE)
			tests_dispose(holder.handle)
		}
		{
			missing := run(runtime_, {call = update_region, id = id + 1, update = {size = size}})
			defer outcome_destroy(&missing)
			testing.expect_value(t, missing.status, mln_status.NOT_FOUND)
			testing.expect(t, missing.diagnostic != "")
			testing.expect(t, missing.null_value)
		}
	}

	@(test)
	port__offline__a_merge_copies_the_regions_of_another_database :: proc(t: ^testing.T) {
		testkit.begin(t)
		directory := testkit.temp_dir(t)
		side_path, _ := os.join_path({directory, "side.db"}, context.temp_allocator)
		{
			side := create_with_cache(directory, "side.db")
			defer release(side)
			for metadata_ in ([?]string{"one", "two"}) {
				line := shaped(LINE)
				made := run(side, {call = create_region, definition = &line, metadata = metadata_})
				defer outcome_destroy(&made)
				testing.expect_value(t, one_region(t, &made).metadata, metadata_)
			}
		}
		runtime_ := create_with_cache(directory, "cache.db")
		defer release(runtime_)
		merged := run(runtime_, {call = merge_regions, path = side_path})
		defer outcome_destroy(&merged)
		testing.expect_value(t, merged.status, mln_status.OK)
		if testing.expect_value(t, len(merged.regions), 2) {
			testing.expect(t, merged.regions[0].id != merged.regions[1].id)
			metadatas := [2]string{merged.regions[0].metadata, merged.regions[1].metadata}
			slice.sort(metadatas[:])
			testing.expect_value(t, metadatas, [2]string{"one", "two"})
		}
	}

	// A refused call neither runs its completion nor releases its user data, and
	// frees what it had converted.
	@(test)
	port__offline__a_refused_call_leaves_its_completion_with_the_caller :: proc(t: ^testing.T) {
		testkit.begin(t)
		directory := testkit.temp_dir(t)
		runtime_ := create_with_cache(directory, "cache.db")
		line := shaped(LINE)
		out := diagnostic()
		defer free(out)
		{
			unused := waiter_make()
			// Converts the definition, then refuses the metadata.
			status_ := _export_mln_runtime_create_offline_region(runtime_, &line, nil, 3, &unused.descriptor, out)
			testing.expect_value(t, status_, mln_status.INVALID_ARGUMENT)
			testing.expect(
				t,
				strings.contains(string(cstring(&out.message[0])), "offline region metadata"),
				string(cstring(&out.message[0])),
			)
			waiter_unused(unused)
		}
		{
			unused := waiter_make()
			missing, _ := os.join_path({directory, "missing.db"}, context.temp_allocator)
			status_ := _export_mln_runtime_merge_offline_regions(runtime_, view(missing), &unused.descriptor, out)
			testing.expect_value(t, status_, mln_status.INVALID_ARGUMENT)
			waiter_unused(unused)
		}
		{
			unused := waiter_make()
			text := "xyz"
			update := mln_offline_region_update {
				size            = size_of(mln_offline_region_update),
				fields          = {.METADATA, .OBSERVED_EVENTS},
				metadata        = raw_data(text),
				metadata_size   = 3,
				observed_events = KNOWN_RUNTIME_EVENT_FLAGS,
			}
			// Map events, which a region doesn't report.
			status_ := _export_mln_runtime_update_offline_region(runtime_, 1, &update, &unused.descriptor, out)
			testing.expect_value(t, status_, mln_status.INVALID_ARGUMENT)
			waiter_unused(unused)
		}
		// Each needs a completion.
		testing.expect_value(
			t,
			_export_mln_runtime_create_offline_region(runtime_, &line, nil, 0, nil, out),
			mln_status.INVALID_ARGUMENT,
		)
		testing.expect_value(
			t,
			_export_mln_runtime_list_offline_regions(runtime_, nil, out),
			mln_status.INVALID_ARGUMENT,
		)
		release(runtime_)
		{
			unused := waiter_make()
			status_ := _export_mln_runtime_create_offline_region(runtime_, &line, nil, 0, &unused.descriptor, out)
			testing.expect_value(t, status_, mln_status.INVALID_STATE)
			waiter_unused(unused)
		}
	}
}

@(test)
port__offline__an_update_reads_the_settings_it_sets :: proc(t: ^testing.T) {
	testkit.begin(t)
	text := "xyz"
	update := mln_offline_region_update {
		size            = size_of(mln_offline_region_update),
		fields          = {.METADATA, .DOWNLOAD_STATE, .OBSERVED_EVENTS},
		metadata        = raw_data(text),
		metadata_size   = 2,
		download_state  = .ACTIVE,
		observed_events = {.OFFLINE_REGION_STATUS_CHANGED},
	}
	value, err := region_update(&update)
	defer mln_runtime.offline_region_update_destroy(&value)
	testing.expect(t, err == nil, "the update is valid")
	given, ok := value.metadata.?
	testing.expect(t, ok)
	testing.expect_value(t, string(given[:]), "xy")
	testing.expect_value(t, value.download_state, mln_engine.Offline_Region_Download_State.Active)
	observed := transmute(u64)mln_runtime_event_flags{.OFFLINE_REGION_STATUS_CHANGED}
	testing.expect_value(t, transmute(u64)(value.observed_events.? or_else {}), observed)

	// Empty metadata, which replaces the region's.
	update.fields = {.METADATA, .DOWNLOAD_STATE}
	update.metadata = nil
	update.metadata_size = 0
	update.download_state = .INACTIVE
	emptied, emptied_err := region_update(&update)
	defer mln_runtime.offline_region_update_destroy(&emptied)
	testing.expect(t, emptied_err == nil, "the update is valid")
	given, ok = emptied.metadata.?
	testing.expect(t, ok)
	testing.expect_value(t, len(given), 0)
	testing.expect_value(t, emptied.download_state, mln_engine.Offline_Region_Download_State.Inactive)
	testing.expect(t, emptied.observed_events == nil)
}

@(test)
port__offline__bounds_may_be_a_point_but_not_upside_down :: proc(t: ^testing.T) {
	testkit.begin(t)
	inverted := pyramid()
	inverted.shape.bounds.southwest.latitude = 3.5
	testing.expect_value(t, message(inverted), "offline region bounds are invalid")
	off_globe := pyramid()
	off_globe.shape.bounds.southwest.latitude = -91.0
	testing.expect_value(t, message(off_globe), "offline region bounds are invalid")
	point := pyramid()
	point.shape.bounds.northeast = point.shape.bounds.southwest
	testing.expect_value(t, message(point), "the definition converted")
}

@(test)
port__offline__an_expiry_too_far_off_is_the_last_time :: proc(t: ^testing.T) {
	testkit.begin(t)
	far := expiry(
		&mln_engine.Offline_Region_Expiry {
			stale_after = mln_engine.Timestamp(max(i64)),
			usable_offline_until = mln_engine.Timestamp(min(i64)),
		},
	)
	testing.expect_value(t, far.stale_after_unix_ms, max(i64))
	testing.expect_value(t, far.usable_offline_until_unix_ms, min(i64))
}
