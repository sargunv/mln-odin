package mln_engine

// feature: sqlite-cache
@(require) import "base:intrinsics"
// feature: sqlite-cache
@(require) import "base:runtime"
// feature: sqlite-cache
@(require) import "core:container/queue"
// feature: sqlite-cache
@(require) import "core:fmt"
// feature: sqlite-cache
@(require) import "core:strings"
// feature: sqlite-cache
@(require) import "core:sync"
// feature: sqlite-cache
@(require) import mln_style "mln:style"
// feature: sqlite-cache
@(require) import "mln:support"
// feature: sqlite-cache
@(require) import geo_types "mln:third_party/geo_types"

// The downloads of a database's offline regions live with the database, on the
// thread that owns both (the database's worker): `Downloads` keeps one
// `Offline_Download` per region, which works on the database it's handed. What
// a download sets off comes back as a task on that thread (`queue_post`), which
// names the region and the request: a request's response, or the queued check
// of a resource the region may hold. A request removed from the download, as a
// pause removes them all, finds nothing when its task comes.
//
// The observer is called while the download works; it reaches the download
// again only through a task.
//
// Built only with the cache database (`HAS_CACHE_DATABASE`).

when HAS_CACHE_DATABASE {
	@(private = "file")
	RESOURCES_BATCH_SIZE :: 64
	@(private = "file")
	MARK_BATCH_SIZE :: 200

	@(private = "file", require_results)
	covering_zoom_range :: proc(
		definition: ^Offline_Region_Definition,
		round_zoom: bool,
		tile_size: u16,
		zoom_range: mln_style.Range(u8),
	) -> mln_style.Range(u8) {
		// Tiles larger than 512 px cover a view at zoom 0 from a zoom below 0,
		// where the map shows zoom 0's tiles.
		covering :: proc(zoom: f64, round_zoom: bool, tile_size: u16) -> u8 {
			return u8(clamp(covering_zoom_level(zoom, round_zoom, tile_size), 0, i32(max(u8))))
		}
		// Past the source's last zoom, the map shows that zoom's tiles; below
		// its first, none.
		min_z := min(
			max(covering(offline_region_definition_min_zoom(definition), round_zoom, tile_size), zoom_range.min),
			zoom_range.max,
		)
		max_z := min(covering(offline_region_definition_max_zoom(definition), round_zoom, tile_size), zoom_range.max)
		return {min = min_z, max = max_z}
	}

	// Where a region lies in the world square of a registered projection. Free
	// it with `in_world_destroy`.
	@(private)
	In_World :: struct {
		world: mln_style.World_Mapping, // Owned.
		shape: In_World_Shape, // Owned.
	}

	@(private)
	in_world_destroy :: proc(self: ^In_World) {
		mln_style.world_mapping_destroy(&self.world)
		in_world_shape_destroy(&self.shape)
	}

	@(private = "file")
	In_World_Shape :: union #no_nil {
		// A tile pyramid's bounds, as the rectangle around them.
		mln_style.World_Box,
		// A geometry's projected shape, if any of it has a place there.
		In_World_Shape_Geometry,
	}

	@(private = "file")
	In_World_Shape_Geometry :: struct {
		geometry: Maybe(geo_types.Geometry(f64)), // Owned.
	}

	@(private = "file")
	in_world_shape_destroy :: proc(self: ^In_World_Shape) {
		switch &shape in self {
		case mln_style.World_Box:
		case In_World_Shape_Geometry:
			if geometry, ok := &shape.geometry.?; ok {
				geo_types.geometry_destroy(geometry)
			}
		}
		self^ = {}
	}

	// Where the region lies in the world square of `world`. Copies what it keeps
	// of both. Returns memory from `allocator`; free it with
	// `in_world_destroy`.
	@(private, require_results)
	in_world_make :: proc(
		definition: ^Offline_Region_Definition,
		world: ^mln_style.World_Mapping,
		allocator := context.allocator,
	) -> In_World {
		shape: In_World_Shape
		switch &reg in definition {
		case Offline_Tile_Pyramid_Region_Definition:
			shape = mln_style.world_mapping_lng_lat_box_to_world_box(world, &reg.bounds)
		case Offline_Geometry_Region_Definition:
			// The type of `mln_style.features_to_world`'s features.
			features := make([dynamic]mln_style.Feature(f64, mln_style.Property_Map), 0, 1, allocator)
			append(
				&features,
				mln_style.feature_make(
					geo_types.geometry_clone(&reg.geometry, allocator),
					nil,
					feature_properties_destroy,
					allocator,
				),
			)
			features = mln_style.features_to_world(features, world, allocator)
			defer delete(features)
			projected: In_World_Shape_Geometry
			for &feature, i in features {
				if i == 0 {
					projected.geometry = feature.geometry
					feature.geometry = nil
				}
				mln_style.feature_destroy(&feature, allocator)
			}
			shape = projected
		}
		return {world = mln_style.world_mapping_clone(world), shape = shape}
	}

	// Walks the tiles of the square that a region covers at one zoom, with
	// `in_world_cover_next`. nil has none. Free it with
	// `in_world_cover_destroy`.
	@(private)
	In_World_Cover :: union {
		Tile_Range_Iter,
		World_Cover, // Owned.
	}

	// The tiles of the square that the region covers at zoom `z`.
	@(private, require_results)
	in_world_cover :: proc(self: ^In_World, z: u8) -> In_World_Cover {
		switch &shape in self.shape {
		case mln_style.World_Box:
			range := tile_range_from_world_box_for(&self.world, &shape, z, z)
			return tile_range_iter_at_zoom(&range, z)
		case In_World_Shape_Geometry:
			if geometry, ok := &shape.geometry.?; ok {
				return world_cover_make(geometry, &self.world, z)
			}
		}
		return nil
	}

	@(private)
	in_world_cover_next :: proc(self: ^In_World_Cover) -> (id: mln_style.Canonical_Tile_ID, ok: bool) {
		switch &cover in self {
		case Tile_Range_Iter:
			return tile_range_iter_next(&cover)
		case World_Cover:
			return world_cover_next(&cover)
		}
		return
	}

	@(private)
	in_world_cover_destroy :: proc(self: ^In_World_Cover) {
		if cover, ok := &self.(World_Cover); ok {
			world_cover_destroy(cover)
		}
		self^ = nil
	}

	// How many tiles of the square the region covers at zoom `z`; a box's
	// are counted, not walked, and as many as a `u64` holds at most.
	@(private, require_results)
	in_world_count :: proc(self: ^In_World, z: u8) -> u64 {
		if world_box, ok := &self.shape.(mln_style.World_Box); ok {
			range := tile_range_from_world_box_for(&self.world, world_box, z, z)
			return tile_range_count_at_zoom(&range, z)
		}
		cover := in_world_cover(self, z)
		defer in_world_cover_destroy(&cover)
		count: u64
		for _ in in_world_cover_next(&cover) {
			count += 1
		}
		return count
	}

	// Appends the tiles that the region covers in the grid that `world` maps
	// lng/lat to.
	@(private = "file")
	offline_download_tile_cover :: proc(
		definition: ^Offline_Region_Definition,
		world: ^mln_style.World_Mapping,
		round_zoom: bool,
		tile_size: u16,
		zoom_range: mln_style.Range(u8),
		tiles: ^queue.Queue(mln_style.Canonical_Tile_ID),
	) {
		clamped_zoom_range := covering_zoom_range(definition, round_zoom, tile_size, zoom_range)
		in_world := in_world_make(definition, world)
		defer in_world_destroy(&in_world)

		// A zoom can be `max(u8)`: the loop counts in int.
		for z in int(clamped_zoom_range.min) ..= int(clamped_zoom_range.max) {
			cover := in_world_cover(&in_world, u8(z))
			defer in_world_cover_destroy(&cover)
			for id in in_world_cover_next(&cover) {
				queue.push_back(tiles, id)
			}
		}
	}

	// How many tiles the region covers in the grid that `world` maps lng/lat
	// to.
	@(private, require_results)
	tile_count :: proc(
		definition: ^Offline_Region_Definition,
		world: ^mln_style.World_Mapping,
		round_zoom: bool,
		tile_size: u16,
		zoom_range: mln_style.Range(u8),
	) -> u64 {
		clamped_zoom_range := covering_zoom_range(definition, round_zoom, tile_size, zoom_range)
		in_world := in_world_make(definition, world)
		defer in_world_destroy(&in_world)

		result: u64
		// A zoom can be `max(u8)`: the loop counts in int.
		for z in int(clamped_zoom_range.min) ..= int(clamped_zoom_range.max) {
			result = intrinsics.saturating_add(result, in_world_count(&in_world, u8(z)))
		}

		return result
	}

	// The downloads of a database's offline regions, by region id, on the
	// thread that owns the database. Free it with `downloads_destroy`.
	@(private)
	Downloads :: struct {
		downloads: map[i64]Offline_Download, // Owned.
		network:   ^File_Source, // Strong; may be nil.
		queue:     Queue(Database_Worker), // Owned. `Database_Queue`, inline as it is in a type cycle.
		registry:  ^Registry, // Strong.
		allocator: runtime.Allocator,
	}

	// Stops the downloads.
	@(private)
	downloads_destroy :: proc(self: ^Downloads) {
		if self.allocator.procedure == nil {
			return
		}
		downloads_clear(self)
		delete(self.downloads)
		file_source_release(self.network)
		queue_destroy(&self.queue)
		support.arc_release(self.registry)
		self^ = {}
	}

	// Downloads that load through `network`, which can be nil, come back
	// through `queue_`, and read their styles against `registry`.
	//
	// Takes ownership of `queue_`, and of `network` and `registry`, a strong
	// reference each. Returns memory from `allocator`, which the downloads also
	// allocate from later; free it with `downloads_destroy`.
	@(private, require_results)
	downloads_make :: proc(
		network: ^File_Source,
		queue_: Database_Queue,
		registry: ^Registry,
		allocator := context.allocator,
	) -> Downloads {
		return {
			downloads = make(map[i64]Offline_Download, allocator),
			network = network,
			queue = queue_,
			registry = registry,
			allocator = allocator,
		}
	}

	// The download of the region `region_id`, made at its first use. Fails
	// without a network, and for a region that the database doesn't have.
	//
	// Borrowed: valid until a download is added or removed. The error lives in
	// temp memory.
	@(private)
	downloads_download :: proc(
		self: ^Downloads,
		db: ^Offline_Database,
		region_id: i64,
	) -> (
		download: ^Offline_Download,
		err: Database_Error,
	) {
		if existing, occupied := &self.downloads[region_id]; occupied {
			return existing, nil
		}
		if self.network == nil {
			return nil, Database_Error_Failed("Network file source unavailable.")
		}
		region, ok := offline_database_region(db, region_id, self.allocator) or_return
		if !ok {
			return nil, Database_Error_Region_Not_Found(region_id)
		}
		defer offline_region_destroy(&region)
		definition := region.definition
		region.definition = {}
		self.downloads[region_id] = offline_download_make(
			region_id,
			definition,
			file_source_retain(self.network),
			queue_clone(&self.queue),
			support.arc_clone(self.registry),
			self.allocator,
		)
		return &self.downloads[region_id], nil
	}

	// Stops all downloads and releases their observers.
	@(private)
	downloads_clear :: proc(self: ^Downloads) {
		for _, &download in self.downloads {
			offline_download_destroy(&download)
		}
		clear(&self.downloads)
	}

	// Stops and forgets the download of `region_id`; `ok` is false when it has
	// none. The caller owns the download, whose requests end when it is freed
	// with `offline_download_destroy`.
	@(private)
	downloads_remove :: proc(self: ^Downloads, region_id: i64) -> (download: Offline_Download, ok: bool) {
		if region_id not_in self.downloads {
			return {}, false
		}
		_, download = delete_key(&self.downloads, region_id)
		return download, true
	}

	// A response to the request `request` of the region's download. Takes
	// ownership of `response`.
	@(private = "file")
	downloads_on_response :: proc(
		self: ^Downloads,
		db: ^Offline_Database,
		region_id: i64,
		request: u64,
		response: Response,
	) {
		response := response
		if download, ok := &self.downloads[region_id]; ok {
			offline_download_on_online_response(download, db, request, response)
		} else {
			response_destroy(&response)
		}
	}

	// The queued check of a resource that the region's download needs.
	@(private = "file")
	downloads_on_ensure :: proc(self: ^Downloads, db: ^Offline_Database, region_id: i64, request: u64) {
		if download, ok := &self.downloads[region_id]; ok {
			offline_download_ensure_resource_task(download, db, request)
		}
	}

	// The default observer.
	@(private = "file")
	Null_Observer :: struct {
		using arc:               support.Arc,
		offline_region_observer: Offline_Region_Observer,
	}

	@(private = "file", rodata)
	null_observer_vtable := Offline_Region_Observer_VTable{}

	// Returns a strong reference to memory from `allocator`.
	@(private = "file", require_results)
	null_observer_create :: proc(allocator := context.allocator) -> ^Offline_Region_Observer {
		self := support.arc_create(Null_Observer{}, allocator)
		self.offline_region_observer = {
			owner  = &self.arc,
			vtable = &null_observer_vtable,
		}
		return &self.offline_region_observer
	}

	// What a downloaded resource lists, which the download goes on to load.
	//
	// It holds no allocator: `then_clone` and `then_destroy` take it, a
	// download's being the download's.
	@(private = "file")
	Then :: union #no_nil {
		// Nothing: a resource that lists no others.
		Then_Nothing,
		// The style, which lists the sources, glyphs and sprites.
		Then_Style,
		// A source's TileJSON, which lists its tiles.
		Then_Source,
	}

	@(private = "file")
	Then_Nothing :: struct {}

	@(private = "file")
	Then_Style :: struct {}

	@(private = "file")
	Then_Source :: struct {
		url:        string, // Owned.
		source:     mln_style.Source, // Owned.
		tile_size:  u16,
		round_zoom: bool,
	}

	// The copy shares the source's data. Returns memory from `allocator`; free
	// it with `then_destroy`.
	@(private = "file", require_results)
	then_clone :: proc(self: ^Then, allocator := context.allocator) -> Then {
		switch &v in self {
		case Then_Nothing, Then_Style:
		case Then_Source:
			return Then_Source {
				url = strings.clone(v.url, allocator),
				source = mln_style.source_clone(&v.source),
				tile_size = v.tile_size,
				round_zoom = v.round_zoom,
			}
		}
		return self^
	}

	// The URL came from `allocator`.
	@(private = "file")
	then_destroy :: proc(self: ^Then, allocator := context.allocator) {
		switch &v in self {
		case Then_Nothing, Then_Style:
		case Then_Source:
			delete(v.url, allocator)
			mln_style.source_destroy(&v.source)
		}
		self^ = {}
	}

	@(private = "file", require_results)
	then_reads :: proc(self: ^Then) -> bool {
		_, nothing := self.(Then_Nothing)
		return !nothing
	}

	// A resource the download waits for.
	@(private = "file")
	Pending :: union #no_nil {
		// Its check of what the region holds is queued.
		Pending_Queued,
		// It loads from the network, revalidating the stored copy, if any, with
		// its stored size.
		Pending_Loading,
	}

	@(private = "file")
	Pending_Queued :: struct {
		resource: Resource, // Owned.
		then:     Then, // Owned.
	}

	@(private = "file")
	Pending_Loading :: struct {
		_request: Request, // Owned: destroying it cancels the request.
		resource: Resource, // Owned.
		then:     Then, // Owned.
		stale:    Maybe(Pending_Loading_Stale), // Owned.
	}

	// The stored copy and its stored size.
	@(private = "file")
	Pending_Loading_Stale :: struct {
		response: Response, // Owned.
		size:     u64,
	}

	// Cancels the request in flight. The URL of what the resource lists came
	// from `allocator`.
	@(private = "file")
	pending_destroy :: proc(self: ^Pending, allocator := context.allocator) {
		switch &v in self {
		case Pending_Queued:
			resource_destroy(&v.resource)
			then_destroy(&v.then, allocator)
		case Pending_Loading:
			request_destroy(&v._request)
			resource_destroy(&v.resource)
			then_destroy(&v.then, allocator)
			if stale, ok := &v.stale.?; ok {
				response_destroy(&stale.response)
			}
		}
		self^ = {}
	}

	// The tiles of a tileset left to load, in order, and how to request them.
	@(private = "file")
	Queued_Tileset :: struct {
		url_template: string, // Owned.
		addressing:   Tile_Addressing,
		format:       Tile_Format,
		tiles:        queue.Queue(mln_style.Canonical_Tile_ID), // Owned.
	}

	// The template came from `allocator`.
	@(private = "file")
	queued_tileset_destroy :: proc(self: ^Queued_Tileset, allocator := context.allocator) {
		delete(self.url_template, allocator)
		queue.destroy(&self.tiles)
		self^ = {}
	}

	// Named outside `Offline_Download`, where the field `queue` hides the package.
	@(private = "file")
	Offline_Download_Tiles_Remaining :: queue.Queue(Queued_Tileset)

	// The download of an offline region's resources into the database. Free it
	// with `offline_download_destroy`.
	@(private)
	Offline_Download :: struct {
		id:                             i64,
		definition:                     Offline_Region_Definition, // Owned.
		network:                        ^File_Source, // Strong.
		queue:                          Queue(Database_Worker), // Owned. `Database_Queue`, inline as above.
		registry:                       ^Registry, // Strong.
		// How lng/lat maps to the tiles of the region's style, once it's read.
		world:                          mln_style.World_Mapping, // Owned.
		// The most requests the download has in flight at once.
		maximum_concurrent_requests:    u32,
		status:                         Offline_Region_Status,
		observer:                       ^Offline_Region_Observer, // Strong.
		// The resources it waits for, by request id.
		requests:                       mln_style.Sorted_Map(u64, Pending), // Owned.
		required_source_urls:           map[string]struct{}, // Owned, with the strings.
		// The resources other than tiles left to load, the next one last. They
		// load before the tiles.
		resources_remaining:            [dynamic]Resource, // Owned.
		// The tilesets with tiles left to load, in order. A tile's resource is
		// made as it loads: a region may cover millions of tiles.
		tiles_remaining:                Offline_Download_Tiles_Remaining, // Owned.
		resources_to_be_marked_as_used: [dynamic]Resource, // Owned.
		buffer:                         [dynamic]Offline_Download_Buffer, // Owned.
		allocator:                      runtime.Allocator,
	}

	// A resource and the answer that the database is to store of it.
	@(private)
	Offline_Download_Buffer :: struct {
		resource: Resource, // Owned.
		response: Response, // Owned.
	}

	@(private = "file")
	clear_source_urls :: proc(self: ^Offline_Download) {
		for url in self.required_source_urls {
			delete(url, self.allocator)
		}
		clear(&self.required_source_urls)
	}

	// Whether the download had `url`.
	@(private = "file")
	remove_source_url :: proc(self: ^Offline_Download, url: string) -> bool {
		if url not_in self.required_source_urls {
			return false
		}
		owned, _ := delete_key(&self.required_source_urls, url)
		delete(owned, self.allocator)
		return true
	}

	@(private = "file")
	clear_resources :: proc(resources: ^[dynamic]Resource) {
		support.destroy_all(resources[:], resource_destroy)
		clear(resources)
	}

	@(private = "file")
	clear_tilesets :: proc(self: ^Offline_Download) {
		for i in 0 ..< queue.len(self.tiles_remaining) {
			queued_tileset_destroy(queue.get_ptr(&self.tiles_remaining, i), self.allocator)
		}
		queue.clear(&self.tiles_remaining)
	}

	@(private = "file")
	clear_buffer :: proc(self: ^Offline_Download) {
		for &buffered in self.buffer {
			resource_destroy(&buffered.resource)
			response_destroy(&buffered.response)
		}
		clear(&self.buffer)
	}

	// Forgets `request`, if the download has it, and cancels it.
	@(private = "file")
	end_request :: proc(self: ^Offline_Download, request: u64) {
		if pending, found := mln_style.sorted_map_remove(&self.requests, request); found {
			pending_destroy(&pending, self.allocator)
		}
	}

	// Stops the download, as it cancels the requests in flight, and releases
	// its observer.
	@(private)
	offline_download_destroy :: proc(self: ^Offline_Download) {
		if self.allocator.procedure == nil {
			return
		}
		offline_region_definition_destroy(&self.definition)
		file_source_release(self.network)
		queue_destroy(&self.queue)
		support.arc_release(self.registry)
		mln_style.world_mapping_destroy(&self.world)
		offline_region_observer_release(self.observer)
		mln_style.sorted_map_destroy(&self.requests)
		clear_source_urls(self)
		delete(self.required_source_urls)
		clear_resources(&self.resources_remaining)
		delete(self.resources_remaining)
		clear_tilesets(self)
		queue.destroy(&self.tiles_remaining)
		clear_resources(&self.resources_to_be_marked_as_used)
		delete(self.resources_to_be_marked_as_used)
		clear_buffer(self)
		delete(self.buffer)
		self^ = {}
	}

	// The download of the region `id`, which loads through `network`, comes
	// back through `queue_`, and reads the region's style against `registry`.
	//
	// Takes ownership of `definition` and `queue_`, and of `network` and
	// `registry`, a strong reference each. Returns memory from `allocator`,
	// which the download also allocates from later; free it with
	// `offline_download_destroy`.
	@(private, require_results)
	offline_download_make :: proc(
		id: i64,
		definition: Offline_Region_Definition,
		network: ^File_Source,
		queue_: Database_Queue,
		registry: ^Registry,
		allocator := context.allocator,
	) -> Offline_Download {
		download := Offline_Download {
			id                             = id,
			definition                     = definition,
			network                        = network,
			queue                          = queue_,
			registry                       = registry,
			maximum_concurrent_requests    = DEFAULT_MAXIMUM_CONCURRENT_REQUESTS,
			observer                       = null_observer_create(allocator),
			requests                       = mln_style.sorted_map_make(u64, Pending, nil, proc(p: ^Pending) {
					pending_destroy(p)
				}, allocator = allocator),
			required_source_urls           = make(map[string]struct{}, allocator),
			resources_remaining            = make([dynamic]Resource, allocator),
			resources_to_be_marked_as_used = make([dynamic]Resource, allocator),
			buffer                         = make([dynamic]Offline_Download_Buffer, allocator),
			allocator                      = allocator,
		}
		queue.init(&download.tiles_remaining, 0, allocator)
		return download
	}

	// Sets the download's observer, or (nil) the default one that ignores
	// everything. Takes ownership of `observer`, a strong reference.
	@(private)
	offline_download_set_observer :: proc(self: ^Offline_Download, observer: ^Offline_Region_Observer) {
		previous := self.observer
		self.observer = observer if observer != nil else null_observer_create(self.allocator)
		offline_region_observer_release(previous)
	}

	@(private = "file")
	offline_download_notify_status_changed :: proc(self: ^Offline_Download) {
		offline_region_observer_status_changed(self.observer, self.status)
	}

	// The id of the next request.
	@(private = "file")
	offline_download_request_counter: u64 // atomic

	// A response can already be queued when a reset cancels its request.
	// The new database can reuse region ids, so request ids must outlive a
	// download.
	@(private = "file", require_results)
	offline_download_next_request :: proc() -> u64 {
		return sync.atomic_add_explicit(&offline_download_request_counter, 1, .Relaxed)
	}

	// Starts or stops the download.
	@(private)
	offline_download_set_state :: proc(self: ^Offline_Download, state: Offline_Region_Download_State) {
		if self.status.download_state == state {
			return
		}
		self.status.download_state = state
		if state == .Active {
			offline_download_activate_download(self)
		} else {
			offline_download_deactivate_download(self)
		}
		offline_download_notify_status_changed(self)
	}

	// The download's status: while it's active, what it found so far, else
	// what the region holds of what its stored style lists.
	@(private, require_results)
	offline_download_status :: proc(self: ^Offline_Download, db: ^Offline_Database) -> Offline_Region_Status {
		if self.status.download_state == .Active {
			return self.status
		}

		result, err := offline_database_region_completed_status(db, self.id)
		if err != nil {
			// We can't find this offline region because the database is
			// unavailable, or the download does not exist.
			return {}
		}

		result.required_resource_count += 1
		style_resource := resource_style(offline_region_definition_style_url(&self.definition), self.allocator)
		defer resource_destroy(&style_resource)
		// The zero response, which has no data, when there is none.
		style_response, _ := offline_database_get(db, &style_resource, self.allocator)
		defer response_destroy(&style_response)
		parser_ := mln_style.parser_make(self.registry.style, self.allocator)
		defer mln_style.parser_destroy(&parser_)
		// A download reports a style it can't read, and the count stays
		// imprecise.
		style_data := response_data(&style_response)
		if style_data == nil {
			return result
		}
		if mln_style.parser_parse(&parser_, support.string_from_utf8_lossy(style_data.bytes[:])) != nil {
			return result
		}

		result.required_resource_count_is_precise = true
		world := mln_style.style_registry_world(self.registry.style, &parser_.projection)
		defer mln_style.world_mapping_destroy(&world)

		for &record in parser_.sources {
			info := mln_style.source_info(&record)
			source_type := registry_source_type(self.registry, info.name)
			if source_type == nil {
				continue
			}
			tileset: Maybe(mln_style.Tileset)
			defer if listed, ok := &tileset.?; ok {
				mln_style.tileset_destroy(listed)
			}
			tile_size: u16
			round_zoom: bool
			resources := erased_source_type_offline(source_type, &record, self.allocator)
			defer offline_resources_destroy(&resources, self.allocator)
			switch &v in resources {
			case Offline_Resources_None:
				continue
			case Offline_Resources_Source, Offline_Resources_Image:
				result.required_resource_count = intrinsics.saturating_add(result.required_resource_count, 1)
				continue
			case Offline_Resources_Tiles:
				// A source without tile URLs has no tiles to download.
				tileset, tile_size, round_zoom = v.tileset, v.tile_size, v.round_zoom
				v.tileset = {}
			case Offline_Resources_Tile_Json:
				result.required_resource_count = intrinsics.saturating_add(result.required_resource_count, 1)
				source_resource := resource_source(v.url, self.allocator)
				defer resource_destroy(&source_resource)
				source_response, _ := offline_database_get(db, &source_resource, self.allocator)
				defer response_destroy(&source_response)
				if data := response_data(&source_response); data != nil {
					read, read_err := erased_source_type_offline_tileset(
						source_type,
						&record,
						data.bytes[:],
						self.allocator,
					)
					if read_err == nil {
						tileset = read
					}
				}
				// As a download does, count no tiles for a TileJSON that
				// is missing, can't be read, or has no tile URLs, and
				// leave the count imprecise.
				if listed, ok := &tileset.?; !ok || len(listed.tiles) == 0 {
					result.required_resource_count_is_precise = false
				}
				tile_size, round_zoom = v.tile_size, v.round_zoom
			}
			if listed, ok := &tileset.?; ok && len(listed.tiles) > 0 {
				count := tile_count(&self.definition, &world, round_zoom, tile_size, listed.zoom_range)
				result.required_tile_count = intrinsics.saturating_add(result.required_tile_count, count)
				result.required_resource_count = intrinsics.saturating_add(result.required_resource_count, count)
			}
		}

		if parser_.glyph_url != "" {
			per_font_stack := u64(NON_IDEOGRAPH_GLYPH_RANGES_PER_FONT_STACK)
			if offline_region_definition_include_ideographs(&self.definition) {
				per_font_stack = u64(GLYPH_RANGES_PER_FONT_STACK)
			}
			font_stacks := mln_style.parser_font_stacks(&parser_, self.allocator)
			defer mln_style.sorted_set_destroy(&font_stacks)
			result.required_resource_count = intrinsics.saturating_add(
				result.required_resource_count,
				u64(mln_style.sorted_set_len(&font_stacks)) * per_font_stack,
			)
		}

		fonts := font_urls(&parser_, self.allocator)
		defer mln_style.sorted_set_destroy(&fonts)
		result.required_resource_count = intrinsics.saturating_add(
			result.required_resource_count,
			u64(mln_style.sorted_set_len(&fonts)),
		)

		for sprite in parser_.sprites {
			if _, is_sheet := sprite.source.(string); is_sheet {
				result.required_resource_count = intrinsics.saturating_add(result.required_resource_count, 4)
			}
		}

		files := mln_style.parser_resource_urls(&parser_, self.allocator)
		defer mln_style.sorted_set_destroy(&files)
		downloaded: u64
		for url in mln_style.sorted_set_iter(&files) {
			if downloads(url) {
				downloaded += 1
			}
		}
		result.required_resource_count = intrinsics.saturating_add(result.required_resource_count, downloaded)

		return result
	}

	@(private = "file")
	offline_download_activate_download :: proc(self: ^Offline_Download) {
		self.status = {}
		self.status.download_state = .Active
		self.status.required_resource_count += 1

		style_resource := resource_style(offline_region_definition_style_url(&self.definition), self.allocator)
		resource_set_priority(&style_resource, .Low)
		resource_set_usage(&style_resource, .Offline)
		offline_download_ensure_resource(self, style_resource, Then_Style{})
	}

	// Reads what a downloaded style or TileJSON lists, and queues it. The error
	// lives in temp memory.
	@(private = "file")
	offline_download_read :: proc(self: ^Offline_Download, then: ^Then, response: ^Response) -> (err: Maybe(string)) {
		switch &v in then {
		case Then_Nothing:
		case Then_Style:
			return offline_download_on_style_response(self, response)
		case Then_Source:
			data := response_data(response)
			if data == nil {
				return "the TileJSON has no content"
			}
			info := mln_style.source_info(&v.source)
			source_type := registry_source_type(self.registry, info.name)
			if source_type == nil {
				return "a source of a type the registry lacks"
			}
			tileset := erased_source_type_offline_tileset(
				source_type,
				&v.source,
				data.bytes[:],
				self.allocator,
			) or_return
			defer mln_style.tileset_destroy(&tileset)
			if len(tileset.tiles) == 0 {
				return "the TileJSON has no tile URLs"
			}
			offline_download_queue_tiles(self, &info, v.tile_size, v.round_zoom, &tileset)
			if remove_source_url(self, v.url) && len(self.required_source_urls) == 0 {
				self.status.required_resource_count_is_precise = true
			}
		}
		return nil
	}

	// Queues the resources that the style lists. The error lives in temp memory.
	@(private = "file")
	offline_download_on_style_response :: proc(
		self: ^Offline_Download,
		style_response: ^Response,
	) -> (
		err: Maybe(string),
	) {
		style_data := response_data(style_response)
		if style_data == nil {
			return "the style has no content"
		}
		parser_ := mln_style.parser_make(self.registry.style, self.allocator)
		defer mln_style.parser_destroy(&parser_)
		if err := mln_style.parser_parse(&parser_, support.string_from_utf8_lossy(style_data.bytes[:])); err != nil {
			return err.message
		}
		self.status.required_resource_count_is_precise = true
		world := mln_style.style_registry_world(self.registry.style, &parser_.projection)
		mln_style.world_mapping_destroy(&self.world)
		self.world = world

		for &source in parser_.sources {
			record := mln_style.source_clone(&source)
			defer mln_style.source_destroy(&record)
			info := mln_style.source_info(&record)
			source_type := registry_source_type(self.registry, info.name)
			if source_type == nil {
				continue
			}
			resources := erased_source_type_offline(source_type, &record, self.allocator)
			defer offline_resources_destroy(&resources, self.allocator)
			switch &v in resources {
			case Offline_Resources_None:
			case Offline_Resources_Tiles:
				offline_download_queue_tiles(self, &info, v.tile_size, v.round_zoom, &v.tileset)
			case Offline_Resources_Tile_Json:
				self.status.required_resource_count_is_precise = false
				self.status.required_resource_count += 1
				if v.url not_in self.required_source_urls {
					self.required_source_urls[strings.clone(v.url, self.allocator)] = {}
				}

				source_resource := resource_source(v.url, self.allocator)
				resource_set_priority(&source_resource, .Low)
				resource_set_usage(&source_resource, .Offline)
				then := Then_Source{v.url, record, v.tile_size, v.round_zoom}
				// `then` owns the URL and the source now.
				v.url = ""
				record = {}
				offline_download_ensure_resource(self, source_resource, then)
			case Offline_Resources_Source:
				offline_download_queue_resource(self, resource_source(v.url, self.allocator))
			case Offline_Resources_Image:
				if v.url != "" {
					offline_download_queue_resource(self, resource_image(v.url, self.allocator))
				}
			}
		}

		if parser_.glyph_url != "" {
			include_ideographs := offline_region_definition_include_ideographs(&self.definition)
			font_stacks := mln_style.parser_font_stacks(&parser_, self.allocator)
			defer mln_style.sorted_set_destroy(&font_stacks)
			for &font_stack in mln_style.sorted_set_iter(&font_stacks) {
				for i in 0 ..< GLYPH_RANGES_PER_FONT_STACK {
					// Only skip a range when every codepoint in it can be
					// generated locally; some ranges (e.g. 0xFF00) are mixed.
					start := u16(i * GLYPHS_PER_GLYPH_RANGE)
					if include_ideographs || !mln_style.glyph_range_is_entirely_locally_generated(start) {
						range := glyph_range(Glyph_ID{code = start})
						offline_download_queue_resource(
							self,
							resource_glyphs(
								parser_.glyph_url,
								&font_stack,
								{range.first, range.second},
								self.allocator,
							),
						)
					}
				}
			}
		}
		fonts := font_urls(&parser_, self.allocator)
		defer mln_style.sorted_set_destroy(&fonts)
		for url in mln_style.sorted_set_iter(&fonts) {
			offline_download_queue_resource(self, resource_font_face(url, self.allocator))
		}

		// Always request 1x and @2x sprite images for portability.
		for sprite in parser_.sprites {
			// Only a sheet has an index and an image at both pixel ratios.
			url := sprite.source.(string) or_continue
			offline_download_queue_resource(self, resource_sprite_image(url, 1.0, self.allocator))
			offline_download_queue_resource(self, resource_sprite_image(url, 2.0, self.allocator))
			offline_download_queue_resource(self, resource_sprite_json(url, 1.0, self.allocator))
			offline_download_queue_resource(self, resource_sprite_json(url, 2.0, self.allocator))
		}

		// The files plugin layers load that the style alone names; those
		// that tile data names aren't known before the tiles are.
		files := mln_style.parser_resource_urls(&parser_, self.allocator)
		defer mln_style.sorted_set_destroy(&files)
		for url in mln_style.sorted_set_iter(&files) {
			if downloads(url) {
				offline_download_queue_resource(self, resource_plugin(url, self.allocator))
			}
		}
		return nil
	}

	// Fill up our own request queue by requesting the next few resources.
	// This is called when activating the download, or when a request
	// completes successfully.
	//
	// Note "successfully"; it's not called when a requests receives an
	// error. A request that errors will be retried after some delay. So in
	// that sense it's still "active" and consuming resources, notably the
	// request object, its timer, and network resources when the timer fires.
	//
	// We could try to squeeze in subsequent requests while we wait for the
	// errored request to retry. But that risks overloading the upstream
	// request queue -- defeating our own metering -- if there are a lot of
	// errored requests that all come up for retry at the same time. And many
	// times, the cause of a request error will apply to many requests of the
	// same type. For instance if a server is unreachable, all the requests
	// to that host are going to error. In that case, continuing to try
	// subsequent resources after the first few errors is fruitless anyway.
	@(private = "file")
	offline_download_continue_download :: proc(self: ^Offline_Download, db: ^Offline_Database) {
		if !offline_download_is_active(self) {
			return
		}

		if offline_download_nothing_remains(self) {
			// Flush pending buffers.
			offline_download_flush_resources_buffer(self, db)
			if offline_region_status_complete(&self.status) {
				offline_download_mark_pending_used_resources(self, db)
				offline_download_set_state(self, .Inactive)
				return
			}
		}

		if len(self.resources_to_be_marked_as_used) >= MARK_BATCH_SIZE {
			offline_download_mark_pending_used_resources(self, db)
		}

		for mln_style.sorted_map_len(&self.requests) < int(self.maximum_concurrent_requests) {
			resource, ok := pop_safe(&self.resources_remaining)
			if !ok {
				resource, ok = offline_download_next_tile(self)
			}
			if !ok {
				break
			}
			offline_download_ensure_resource(self, resource, Then_Nothing{})
		}
	}

	@(private = "file")
	offline_download_deactivate_download :: proc(self: ^Offline_Download) {
		clear_source_urls(self)
		clear_resources(&self.resources_remaining)
		clear_tilesets(self)
		mln_style.sorted_map_clear(&self.requests)
		clear_buffer(self)
	}

	@(private = "file", require_results)
	offline_download_is_active :: proc(self: ^Offline_Download) -> bool {
		return self.status.download_state == .Active
	}

	@(private = "file")
	offline_download_flush_resources_buffer :: proc(self: ^Offline_Download, db: ^Offline_Database) {
		if len(self.buffer) == 0 {
			return
		}
		offline_database_put_region_resources(db, self.id, self.buffer[:], &self.status)
		clear_buffer(self)
		offline_download_notify_status_changed(self)
	}

	// Takes ownership of `resource`.
	@(private = "file")
	offline_download_queue_resource :: proc(self: ^Offline_Download, resource: Resource) {
		resource := resource
		resource_set_priority(&resource, .Low)
		resource_set_usage(&resource, .Offline)
		self.status.required_resource_count += 1
		if resource.kind == .Tile {
			self.status.required_tile_count += 1
		}
		append(&self.resources_remaining, resource)
	}

	@(private = "file", require_results)
	offline_download_nothing_remains :: proc(self: ^Offline_Download) -> bool {
		return len(self.resources_remaining) == 0 && queue.len(self.tiles_remaining) == 0
	}

	// The resource of the next tile left to load, taken from the queue; `ok` is
	// false when none is left. The caller owns it: free it with
	// `resource_destroy`.
	@(private = "file", require_results)
	offline_download_next_tile :: proc(self: ^Offline_Download) -> (resource: Resource, ok: bool) {
		if queue.len(self.tiles_remaining) == 0 {
			return {}, false
		}
		tileset := queue.front_ptr(&self.tiles_remaining)
		tile := queue.pop_front_safe(&tileset.tiles) or_return
		resource = resource_tile(
			tileset.url_template,
			offline_region_definition_pixel_ratio(&self.definition),
			tile.x,
			tile.y,
			tile.z,
			tileset.addressing,
			tileset.format,
			.All,
			self.allocator,
		)
		if queue.len(tileset.tiles) == 0 {
			queued_tileset_destroy(tileset, self.allocator)
			queue.pop_front(&self.tiles_remaining)
		}
		resource_set_priority(&resource, .Low)
		resource_set_usage(&resource, .Offline)
		return resource, true
	}

	// Queues the tiles of `tileset`, of a source of type `source`, that cover
	// the region, at the zoom level nearest each of its zooms if
	// `round_zoom`.
	@(private = "file")
	offline_download_queue_tiles :: proc(
		self: ^Offline_Download,
		source: ^mln_style.Source_Type_Info,
		tile_size: u16,
		round_zoom: bool,
		tileset: ^mln_style.Tileset,
	) {
		// A source without tile URLs has no tiles to download.
		if len(tileset.tiles) == 0 {
			return
		}
		url_template := tileset.tiles[0]
		format: Tile_Format
		switch source.layer_kind {
		case .Geometry:
			format = .Mlt if tileset.vector_encoding == .Mlt else .Mvt
		case .None, .Raster, .Raster_Dem, .Any:
			format = .Image
		}
		world := &self.world
		// A tile's `{bbox}` is its box in the tile matrix set of the style's
		// world, as a map drawn in it asks for the tile.
		addressing := Tile_Addressing {
			scheme          = tileset.scheme,
			tile_matrix_set = mln_style.world_mapping_tile_matrix_set(world),
		}
		tiles: queue.Queue(mln_style.Canonical_Tile_ID)
		queue.init(&tiles, 0, self.allocator)
		offline_download_tile_cover(&self.definition, world, round_zoom, tile_size, tileset.zoom_range, &tiles)
		count := u64(queue.len(tiles))
		self.status.required_resource_count += count
		self.status.required_tile_count += count
		// `offline_download_next_tile` takes a tileset off the queue with its last
		// tile.
		if count > 0 {
			queue.push_back(
				&self.tiles_remaining,
				Queued_Tileset {
					url_template = strings.clone(url_template, self.allocator),
					addressing = addressing,
					format = format,
					tiles = tiles,
				},
			)
		} else {
			queue.destroy(&tiles)
		}
	}

	@(private = "file")
	offline_download_mark_pending_used_resources :: proc(self: ^Offline_Download, db: ^Offline_Database) {
		offline_database_mark_used_resources(db, self.id, self.resources_to_be_marked_as_used[:])
		clear_resources(&self.resources_to_be_marked_as_used)
	}

	// Queues the check of `resource` against what the region holds, which
	// loads it unless the region holds a usable copy. Takes ownership of
	// `resource` and `then`.
	@(private = "file")
	offline_download_ensure_resource :: proc(self: ^Offline_Download, resource: Resource, then: Then) {
		Captures :: struct {
			region:  i64,
			request: u64,
		}
		assert(resource.priority == .Low)
		assert(resource.usage == .Offline)

		request := offline_download_next_request()
		mln_style.sorted_map_insert(&self.requests, request, Pending_Queued{resource, then})
		captures := Captures{self.id, request}
		queue_post(&self.queue, support.task_make(captures, proc(captures: ^Captures, worker: ^Database_Worker) {
					if downloads, ok := &worker.downloads.?; ok {
						downloads_on_ensure(downloads, &worker.db, captures.region, captures.request)
					}
				}, self.allocator))
	}

	// The queued check of `offline_download_ensure_resource`.
	@(private = "file")
	offline_download_ensure_resource_task :: proc(self: ^Offline_Download, db: ^Offline_Database, request: u64) {
		pending, found := mln_style.sorted_map_remove(&self.requests, request)
		if !found {
			// Its download stopped since.
			return
		}
		queued, is_queued := pending.(Pending_Queued)
		if !is_queued {
			pending_destroy(&pending, self.allocator)
			return
		}
		resource, then := queued.resource, queued.then
		defer resource_destroy(&resource)
		defer then_destroy(&then, self.allocator)

		// The region's copy is complete while it's fresh. A stale one is
		// revalidated, and stays as it is until its refresh arrives.
		fresh :: proc(caching: Caching) -> bool {
			caching := caching
			return caching_is_fresh(&caching, now())
		}
		stale: Maybe(Pending_Loading_Stale)
		if then_reads(&then) {
			if response, size, stored := offline_database_region_resource(db, &resource, self.allocator); stored {
				if fresh(response.caching) {
					defer response_destroy(&response)
					if error, failed := offline_download_read(self, &then, &response).?; failed {
						offline_download_report_unparsable(self, &resource, error)
					}
					offline_download_complete_stored_resource(self, db, &resource, size)
					return
				}
				stale = Pending_Loading_Stale{response, size}
			}
		} else {
			if size, caching, stored := offline_database_check_region_resource(db, &resource); stored {
				if fresh(caching) {
					offline_download_complete_stored_resource(self, db, &resource, size)
					return
				}
				if response, stale_size, read := offline_database_region_resource(db, &resource, self.allocator);
				   read {
					stale = Pending_Loading_Stale{response, stale_size}
				}
			}
		}

		online_resource := resource_clone(&resource, self.allocator)
		defer resource_destroy(&online_resource)
		if copy_, ok := &stale.?; ok {
			// Lets the server answer 304 Not Modified.
			resource_set_prior(&online_resource, &copy_.response)
		}

		// What the request's callback captures.
		Loading :: struct {
			region:    i64,
			request:   u64,
			queue:     Queue(Database_Worker), // Owned.
			allocator: runtime.Allocator,
		}
		// What the task that brings a response to the database's thread captures.
		Loaded :: struct {
			region:   i64,
			request:  u64,
			response: Response, // Owned.
		}
		loading_request := offline_download_next_request()
		handle, responder := request_make(
			support.closure_create(
				Loading{self.id, loading_request, queue_clone(&self.queue), self.allocator},
				proc(env: rawptr, response: Response) {
					loading := (^Loading)(env)
					loaded := Loaded{loading.region, loading.request, response}
					queue_post(
						&loading.queue,
						support.task_make(loaded, proc(loaded: ^Loaded, worker: ^Database_Worker) {
								if downloads, ok := &worker.downloads.?; ok {
									answer := loaded.response
									loaded.response = {}
									downloads_on_response(downloads, &worker.db, loaded.region, loaded.request, answer)
								}
							}, proc(loaded: ^Loaded) {
								response_destroy(&loaded.response)
							}, loading.allocator),
					)
				},
				proc(env: ^Loading) {
					queue_destroy(&env.queue)
				},
				self.allocator,
			),
			self.allocator,
		)
		mln_style.sorted_map_insert(&self.requests, loading_request, Pending_Loading{handle, resource, then, stale})
		// The download owns them now.
		resource, then = {}, {}
		file_source_load(self.network, &online_resource, responder)
	}

	// A response to the request `request` of
	// `offline_download_ensure_resource_task`. Takes ownership of
	// `online_response`.
	@(private = "file")
	offline_download_on_online_response :: proc(
		self: ^Offline_Download,
		db: ^Offline_Database,
		request: u64,
		online_response: Response,
	) {
		online_response := online_response
		defer response_destroy(&online_response)
		pending, found := mln_style.sorted_map_get(&self.requests, request)
		if !found {
			return
		}
		loading, is_loading := &pending.(Pending_Loading)
		if !is_loading {
			return
		}
		resource := resource_clone(&loading.resource, self.allocator)
		defer resource_destroy(&resource)
		then := then_clone(&loading.then, self.allocator)
		defer then_destroy(&then, self.allocator)
		// The stored copy, nil when there is none, and its stored size.
		stale: ^Response
		stale_size: u64
		stale_copy: Response
		defer response_destroy(&stale_copy)
		if copy_, ok := &loading.stale.?; ok {
			stale_copy = response_clone(&copy_.response, self.allocator)
			stale, stale_size = &stale_copy, copy_.size
		}

		if error := response_error_ref(&online_response); error != nil {
			offline_region_observer_response_error(self.observer, error)
			// An error that the network retries keeps the request, which
			// gets the retry's response. Any other is this resource's last
			// answer.
			if !reason_retries(error.reason) {
				end_request(self, request)
				if stale != nil && then_reads(&then) {
					offline_download_continue_from_stored_copy(self, db, &resource, &then, stale, stale_size)
					return
				}

				// Skip the resource, so that the region completes without it.
				if self.status.required_resource_count == 0 {
					support.log_event(
						.Warn,
						LOG_TARGET_DATABASE,
						"offline required resource count underflow on a failed resource",
						{"url", resource.url},
					)
				} else {
					self.status.required_resource_count -= 1
					if resource.kind == .Tile {
						self.status.required_tile_count = intrinsics.saturating_sub(self.status.required_tile_count, 1)
					}
				}
				if resource.kind == .Source &&
				   remove_source_url(self, resource.url) &&
				   len(self.required_source_urls) == 0 {
					self.status.required_resource_count_is_precise = true
				}
				offline_download_notify_status_changed(self)
				offline_download_continue_download(self, db)
			}
			return
		}

		end_request(self, request)

		if then_reads(&then) {
			not_modified := response_is_not_modified(&online_response)
			// A 304 response has no data, so pass on the stored copy.
			answer := stale if stale != nil && not_modified else &online_response
			if error, failed := offline_download_read(self, &then, answer).?; failed {
				offline_download_report_unparsable(self, &resource, error)
				if stale != nil && !not_modified {
					offline_download_continue_from_stored_copy(self, db, &resource, &then, stale, stale_size)
					return
				}
			}
		}

		// Queue up for batched insertion
		append(&self.buffer, Offline_Download_Buffer{resource, online_response})
		resource, online_response = {}, {}

		// Flush buffer periodically.
		// Have to keep `offline_download_nothing_remains` as the following
		// condition would fail otherwise.
		if len(self.buffer) == RESOURCES_BATCH_SIZE || offline_download_nothing_remains(self) {
			offline_download_flush_resources_buffer(self, db)
		}

		offline_download_continue_download(self, db)
	}

	// A style or TileJSON lists the region's other resources. When its
	// refresh is missing or can't be read, the download goes on from the
	// stored copy, whose stored size is `size`.
	@(private = "file")
	offline_download_continue_from_stored_copy :: proc(
		self: ^Offline_Download,
		db: ^Offline_Database,
		resource: ^Resource,
		then: ^Then,
		stored: ^Response,
		size: u64,
	) {
		if error, failed := offline_download_read(self, then, stored).?; failed {
			offline_download_report_unparsable(self, resource, error)
		}
		offline_download_complete_stored_resource(self, db, resource, size)
	}

	// Counts a resource the region already holds as complete.
	@(private = "file")
	offline_download_complete_stored_resource :: proc(
		self: ^Offline_Download,
		db: ^Offline_Database,
		resource: ^Resource,
		size: u64,
	) {
		append(&self.resources_to_be_marked_as_used, resource_clone(resource, self.allocator))
		self.status.completed_resource_count += 1
		self.status.completed_resource_size += size
		if resource.kind == .Tile {
			self.status.completed_tile_count += 1
			self.status.completed_tile_size += size
		}
		offline_download_notify_status_changed(self)
		offline_download_continue_download(self, db)
	}

	@(private = "file")
	offline_download_report_unparsable :: proc(self: ^Offline_Download, resource: ^Resource, error: string) {
		message := fmt.tprintf("Can't parse %s: %s", resource.url, error)
		offline_region_observer_response_error(self.observer, resource_error_make(.Other, message))
	}

	// A font file can serve several faces and any number of glyph ranges.
	//
	// The URLs are borrowed: valid while `parser_` holds its faces. Returns memory
	// from `allocator`; free it with `mln_style.sorted_set_destroy`.
	@(private = "file", require_results)
	font_urls :: proc(parser_: ^mln_style.Parser, allocator := context.allocator) -> mln_style.Sorted_Set(string) {
		urls := mln_style.sorted_set_make(string, nil, allocator = allocator)
		if parser_.font_faces != nil {
			for face in parser_.font_faces.font_faces {
				if downloads(face.url) {
					mln_style.sorted_set_insert(&urls, face.url)
				}
			}
		}
		return urls
	}

	// Whether a download fetches `url`: local files and inline `data:` URIs have
	// nothing to download.
	@(private = "file", require_results)
	downloads :: proc(url: string) -> bool {
		return !reads_local_files(url) && !(len(url) >= 5 && support.eq_ignore_ascii_case(url[:5], "data:"))
	}
}

when HAS_CACHE_DATABASE {
	when ODIN_TEST {
		// What only the tests need of the downloads.

		// Adds a download that was made apart, in place of the region's. Takes
		// ownership of `download`.
		@(private)
		downloads_insert :: proc(self: ^Downloads, download: Offline_Download) {
			download := download
			previous, replaced := self.downloads[download.id]
			self.downloads[download.id] = download
			if replaced {
				offline_download_destroy(&previous)
			}
		}

		// The download of `region_id`, if it has one, else nil. Borrowed: valid
		// until a download is added or removed.
		@(private, require_results)
		downloads_get :: proc(self: ^Downloads, region_id: i64) -> ^Offline_Download {
			return &self.downloads[region_id]
		}

		// Sets the most requests the download has in flight at once.
		@(private)
		offline_download_set_maximum_concurrent_requests :: proc(self: ^Offline_Download, maximum: u32) {
			self.maximum_concurrent_requests = maximum
		}
	}
}
