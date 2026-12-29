package mln_engine

// feature: sqlite-cache
@(require) import "base:runtime"
// feature: sqlite-cache
@(require) import "core:fmt"
// feature: sqlite-cache
@(require) import "core:slice"
// feature: sqlite-cache
@(require) import "core:strings"
// feature: sqlite-cache
@(require) import "core:sync"
// feature: sqlite-cache
@(require) import "core:sys/posix"
// feature: sqlite-cache
@(require) import "mln:support"
// feature: sqlite-cache
@(require) import rusqlite "mln:third_party/rusqlite"
// feature: sqlite-cache
@(require) import serde_json "mln:third_party/serde_json"
// feature: sqlite-cache
@(require) import mln_wire "mln:wire"

// The database work runs on a thread pool. Needs the `sqlite-cache` feature.
//
// A database that doesn't open or query and data that doesn't decompress
// answer the request with an `Other` error carrying the message.

when HAS_CACHE_DATABASE {
	@(private = "file")
	DB_CACHE_CAPACITY :: 32

	// Returns memory from `allocator`.
	@(private = "file", require_results)
	url_to_path :: proc(url: string, allocator := context.allocator) -> (path: []u8, ok: bool) {
		rest := support.strip_prefix(url, MBTILES_PROTOCOL) or_return
		return decode_url_path(rest, allocator), true
	}

	// Returns memory from `allocator`.
	@(private = "file", require_results)
	tile_url_to_path :: proc(url: string, allocator := context.allocator) -> (path: []u8, ok: bool) {
		rest := support.strip_prefix(url, MBTILES_PROTOCOL) or_return
		before, _, _ := support.split_once(rest, "?")
		return decode_url_path(before, allocator), true
	}

	// The `N` comma-separated numbers of a metadata value such as `bounds`.
	@(private = "file", require_results)
	numbers :: proc($N: int, value: string) -> (parsed: [N]f64, ok: bool) {
		count := 0
		for rest, more := value, true; more; count += 1 {
			field: string
			field, rest, more = support.split_once(rest, ",")
			number := support.parse_f64(support.trim(field)) or_return
			if !support.is_finite(number) || count == N {
				return {}, false
			}
			parsed[count] = number
		}
		return parsed, count == N
	}

	// The error's text, in temp memory; nil gives nil.
	@(private = "file", require_results)
	sql_error_text :: proc(err: rusqlite.Error) -> Maybe(string) {
		if err == nil {
			return nil
		}
		text := strings.builder_make(context.temp_allocator)
		rusqlite.error_format(&text, err)
		return strings.to_string(text)
	}

	// `allocator` holds the connection's memory; free it with
	// `rusqlite.connection_destroy`. The error's text lives in temp memory.
	@(private = "file", require_results)
	open_read_only :: proc(
		path: string,
		allocator := context.allocator,
	) -> (
		conn: rusqlite.Connection,
		err: Maybe(string),
	) {
		opened, open_err := rusqlite.connection_open_with_flags(path, {.Read_Only, .URI}, allocator)
		sql_error_text(open_err) or_return
		return opened, nil
	}

	// A metadata value as text. The MBTiles spec makes values TEXT, but a
	// file's metadata table may store numbers. Returns memory from `allocator`.
	@(private = "file", require_results)
	metadata_text :: proc(value: rusqlite.Value_Ref, allocator := context.allocator) -> string {
		switch v in value {
		case rusqlite.Value_Ref_Null:
		case i64:
			return fmt.aprintf("%d", v, allocator = allocator)
		case f64:
			b := strings.builder_make(allocator)
			support.write_rust_display_f64(&b, v)
			return strings.to_string(b)
		case rusqlite.Value_Ref_Text:
			return strings.clone(support.string_from_utf8_lossy(([]u8)(v)), allocator)
		case rusqlite.Value_Ref_Blob:
			return strings.clone(support.string_from_utf8_lossy(([]u8)(v)), allocator)
		}
		return ""
	}

	@(private = "file")
	Tile_Row :: union #no_nil {
		Tile_Row_Absent,
		Tile_Row_Empty,
		// The row's data.
		[dynamic]u8, // Owned.
	}

	@(private = "file")
	Tile_Row_Absent :: struct {}

	@(private = "file")
	Tile_Row_Empty :: struct {}

	@(private = "file")
	tile_row_destroy :: proc(self: ^Tile_Row) {
		if data, ok := self.([dynamic]u8); ok {
			delete(data)
		}
		self^ = {}
	}

	// Its block keeps the connection in place while statements borrow it.
	// Crosses threads.
	@(private = "file")
	Shared_Connection :: struct {
		using arc:  support.Arc,
		mutex:      sync.Mutex,
		connection: rusqlite.Connection, // guarded by mutex. Owned.
	}

	// Closes the connection.
	@(private = "file")
	shared_connection_destroy :: proc(self: ^Shared_Connection) {
		rusqlite.connection_destroy(&self.connection)
	}

	// Bounded cache of open read-only MBTiles connections, each guarded by its
	// own mutex so reads on distinct archives never serialize behind one lock.
	//
	// Always shared, by `support.arc_create(databases_default(..), ..)`, whose
	// allocator the cache, its keys and its connections come from. Crosses
	// threads.
	@(private = "file")
	Databases :: struct {
		using arc:      support.Arc,
		db_cache_mutex: sync.Mutex,
		// By the bytes of the archive's path, which a `string` holds as they
		// are. guarded by db_cache_mutex. Owned, each value Strong.
		db_cache:       Lru(string, ^Shared_Connection),
	}

	// An empty cache. Returns memory from `allocator`; free it with
	// `databases_destroy`.
	@(private = "file", require_results)
	databases_default :: proc(allocator := context.allocator) -> Databases {
		return {
			db_cache = lru_with_capacity(
				string,
				^Shared_Connection,
				DB_CACHE_CAPACITY,
				proc(key: ^string) {delete(key^)},
				proc(value: ^^Shared_Connection) {support.arc_release(value^)},
				allocator,
			),
		}
	}

	// Closes the connections that no read holds.
	@(private = "file")
	databases_destroy :: proc(self: ^Databases) {
		lru_destroy(&self.db_cache)
	}

	// The caller owns `conn`, a new strong reference; the error's text lives in
	// temp memory.
	@(private = "file", require_results)
	databases_connection :: proc(self: ^Databases, path: []u8) -> (conn: ^Shared_Connection, err: Maybe(string)) {
		// Under the lock: a new reference to the archive's cached connection, or
		// nil.
		cached :: proc(cache: ^Lru(string, ^Shared_Connection), path: []u8) -> ^Shared_Connection {
			cached_conn := lru_get(cache, string(path))
			return support.arc_clone(cached_conn^) if cached_conn != nil else nil
		}

		allocator := self.arc.allocator
		{
			sync.guard(&self.db_cache_mutex)
			conn = cached(&self.db_cache, path)
		}
		if conn != nil {
			return conn, nil
		}
		// Open outside the cache lock so concurrent reads on other archives
		// aren't blocked by filesystem/SQLite open latency.
		file := path_from_utf8(path) or_return
		opened := open_read_only(file, allocator) or_return
		// Closes a connection that lost the race, after the unlock.
		defer rusqlite.connection_destroy(&opened)
		sync.guard(&self.db_cache_mutex)
		conn = cached(&self.db_cache, path)
		if conn != nil {
			return conn, nil
		}
		conn = support.arc_create(Shared_Connection{connection = opened}, shared_connection_destroy, allocator)
		opened = {}
		lru_try_insert(&self.db_cache, strings.clone(string(path), allocator), support.arc_clone(conn), 1)
		return conn, nil
	}

	// The TileJSON of an `.mbtiles` file. Runs on the worker pool.
	//
	// Returns memory from `allocator`; free it with `response_destroy`.
	@(private = "file", require_results)
	databases_request_tilejson :: proc(resource: ^Resource, allocator := context.allocator) -> Response {
		other_error :: proc(message: string, allocator: runtime.Allocator) -> Response {
			return response_error(resource_error_make(.Other, message), allocator)
		}

		decoded, ok := url_to_path(resource.url, context.temp_allocator)
		if !ok {
			return other_error("MBTilesFileSource only supports absolute path urls", allocator)
		}
		file, path_err := path_from_utf8(decoded)
		if message, failed := path_err.?; failed {
			return other_error(message, allocator)
		}
		if !strings.has_prefix(file, "/") {
			return other_error("MBTilesFileSource only supports absolute path urls", allocator)
		}
		if path_nul_error(file) == nil {
			metadata: posix.stat_t
			c_file := strings.clone_to_cstring(file, context.temp_allocator)
			if posix.stat(c_file, &metadata) != .OK && posix.errno() == .ENOENT {
				message := fmt.tprintf("path not found: %s", support.string_from_utf8_lossy(decoded[:]))
				return response_not_found(message, allocator)
			}
		}

		response, err := databases_tilejson(file, resource.url, allocator)
		if message, failed := err.?; failed {
			return other_error(message, allocator)
		}
		return response
	}

	// Returns memory from `allocator`; free it with `response_destroy`. The
	// error's text lives in temp memory.
	@(private = "file", require_results)
	databases_tilejson :: proc(
		file: string,
		url: string,
		allocator := context.allocator,
	) -> (
		response: Response,
		err: Maybe(string),
	) {
		zoom_ :: proc(rows: serde_json.Object, name: string) -> Maybe(u8) {
			text, _ := row_(rows, name)
			zoom, ok := support.parse_int(u8, support.trim(text))
			return zoom if ok else nil
		}
		row_ :: proc(rows: serde_json.Object, name: string) -> (text: string, ok: bool) {
			value := serde_json.object_get(rows, name) or_return
			return serde_json.value_as_str(value)
		}

		conn := open_read_only(file, context.temp_allocator) or_return
		defer rusqlite.connection_destroy(&conn)

		// The metadata table's rows as strings, and the members of its `json`
		// row (such as `vector_layers`) on their own. All in temp memory.
		rows := serde_json.object_make(context.temp_allocator)
		json: serde_json.Object
		{
			meta, prepare_err := rusqlite.connection_prepare(&conn, "SELECT name, value FROM metadata")
			sql_error_text(prepare_err) or_return
			defer rusqlite.statement_destroy(&meta)
			query, query_err := rusqlite.statement_query(&meta)
			sql_error_text(query_err) or_return
			defer rusqlite.rows_destroy(&query)
			for {
				row, next_err := rusqlite.rows_next(&query)
				sql_error_text(next_err) or_return
				if row == nil {
					break
				}
				name_ref, name_err := rusqlite.row_get_ref(row, 0)
				sql_error_text(name_err) or_return
				name := metadata_text(name_ref, context.temp_allocator)
				value_ref, value_err := rusqlite.row_get_ref(row, 1)
				sql_error_text(value_err) or_return
				value := metadata_text(value_ref, context.temp_allocator)
				if name == "json" {
					parsed, json_err := serde_json.from_str(value, context.temp_allocator)
					if members, ok := parsed.(serde_json.Object); json_err == nil && ok {
						json = members
					}
				} else {
					serde_json.object_insert(&rows, name, value)
				}
			}
		}

		format, has_format := row_(rows, "format")
		if !has_format {
			format = "png"
		}
		minzoom, maxzoom := zoom_(rows, "minzoom"), zoom_(rows, "maxzoom")
		if minzoom == nil || maxzoom == nil {
			// The tiles' own zoom range, where the metadata has no valid one.
			range, range_err := rusqlite.connection_query_row(
				&conn,
				"SELECT MIN(zoom_level), MAX(zoom_level) FROM tiles",
				proc(row: ^rusqlite.Row) -> (zooms: [2]Maybe(i64), err: rusqlite.Error) {
					zooms[0] = rusqlite.row_get(row, Maybe(i64), 0) or_return
					zooms[1] = rusqlite.row_get(row, Maybe(i64), 1) or_return
					return zooms, nil
				},
			)
			sql_error_text(range_err) or_return
			tile_zoom :: proc(z: Maybe(i64)) -> Maybe(u8) {
				value, ok := z.?
				if !ok {
					return nil
				}
				zoom, fits := support.try_int_cast(u8, value)
				return zoom if fits else nil
			}
			if minzoom == nil {
				minzoom = tile_zoom(range[0])
			}
			if maxzoom == nil {
				maxzoom = tile_zoom(range[1])
			}
		}

		// The tile request carries the tile's coordinates in a query parameter
		// of the file's URL.
		members := make([dynamic]serde_json.Member, context.temp_allocator)
		tiles := make(serde_json.Array, context.temp_allocator)
		append(&tiles, strings.concatenate({url, "?file={x}/{y}/{z}.", format}, context.temp_allocator))
		append(&members, serde_json.Member{"tiles", tiles})
		if zoom, ok := minzoom.?; ok {
			append(&members, serde_json.Member{"minzoom", u64(zoom)})
		}
		if zoom, ok := maxzoom.?; ok {
			append(&members, serde_json.Member{"maxzoom", u64(zoom)})
		}
		if text, has_bounds := row_(rows, "bounds"); has_bounds {
			if bounds, valid := numbers(4, text); valid {
				array := make(serde_json.Array, context.temp_allocator)
				for number in bounds {
					append(&array, number)
				}
				append(&members, serde_json.Member{"bounds", array})
			}
		}
		if text, has_center := row_(rows, "center"); has_center {
			if center, valid := numbers(3, text); valid {
				// TileJSON's center zoom is an integer.
				zoom := support.saturating_cast(u8, center[2])
				array := make(serde_json.Array, context.temp_allocator)
				append(&array, center[0], center[1], u64(zoom))
				append(&members, serde_json.Member{"center", array})
			}
		}
		switch format {
		case "mlt", "application/vnd.maplibre-tile", "application/vnd.maplibre-vector-tile":
			append(&members, serde_json.Member{"encoding", "mlt"})
		}
		metadata := make([dynamic]serde_json.Member, 0, len(rows) + len(json), context.temp_allocator)
		append(&metadata, ..rows[:])
		append(&metadata, ..json[:])
		tilejson := archive_tilejson(members[:], metadata[:], context.temp_allocator)

		data := slice.clone_to_dynamic(transmute([]u8)tilejson, allocator)
		return response_ok(mln_wire.shared_bytes_create(data, allocator), allocator), nil
	}

	// A tile's data. Returns memory from `allocator`; free it with
	// `response_destroy`.
	@(private = "file", require_results)
	databases_request_tile :: proc(self: ^Databases, resource: ^Resource, allocator := context.allocator) -> Response {
		response, err := databases_tile(self, resource, allocator)
		if message, failed := err.?; failed {
			return response_error(resource_error_make(.Other, message), allocator)
		}
		return response
	}

	// Returns memory from `allocator`; free it with `response_destroy`. The
	// error's text lives in temp memory.
	@(private = "file", require_results)
	databases_tile :: proc(
		self: ^Databases,
		resource: ^Resource,
		allocator := context.allocator,
	) -> (
		response: Response,
		err: Maybe(string),
	) {
		// The etag is the tile's URL, so a matching one means the loader
		// already has this tile: skip the re-read and its re-decode.
		if prior, ok := resource.prior.?; ok {
			if etag, has_etag := prior.etag.?; has_etag && etag == resource.url {
				response = response_not_modified(allocator)
				response.caching.expires = Timestamp(max(i64))
				response.etag = strings.clone(resource.url, allocator)
				return response, nil
			}
		}

		tile_data, has_tile_data := resource.tile_data.?
		if !has_tile_data {
			return {}, "tile resource without tile data"
		}
		z := tile_data.z
		x := tile_data.x
		y := flipped_row(tile_data.y, z)

		path, is_mbtiles := tile_url_to_path(resource.url, context.temp_allocator)
		if !is_mbtiles {
			return {}, "Invalid MBTiles URL"
		}
		conn := databases_connection(self, path) or_return
		defer support.arc_release(conn)

		// Hold the per-database lock only while reading the raw blob.
		tile_row: Tile_Row = Tile_Row_Absent{}
		{
			sync.guard(&conn.mutex)
			stmt, prepare_err := rusqlite.connection_prepare_cached(
				&conn.connection,
				"SELECT tile_data FROM tiles WHERE zoom_level = ?1 AND tile_column = ?2 AND tile_row = ?3",
			)
			sql_error_text(prepare_err) or_return
			defer rusqlite.cached_statement_destroy(&stmt)
			rows, query_err := rusqlite.statement_query(&stmt.statement, i64(z), i64(x), i64(y))
			sql_error_text(query_err) or_return
			defer rusqlite.rows_destroy(&rows)
			row, next_err := rusqlite.rows_next(&rows)
			sql_error_text(next_err) or_return
			if row != nil {
				value, value_err := rusqlite.row_get_ref(row, 0)
				sql_error_text(value_err) or_return
				blob, blob_err := rusqlite.value_ref_as_bytes_or_null(value)
				sql_error_text(rusqlite.error_from_from_sql_error(blob_err)) or_return
				if bytes_, not_null := blob.?; not_null {
					tile_row = slice.clone_to_dynamic(bytes_, allocator)
				} else {
					tile_row = Tile_Row_Empty{}
				}
			}
		}
		// Nothing to free once the response has the data.
		defer tile_row_destroy(&tile_row)

		// Decompress outside all locks.
		switch &row in tile_row {
		case Tile_Row_Absent:
			response = response_absent_tile(allocator)
		case Tile_Row_Empty:
			response = response_no_content(allocator)
		case [dynamic]u8:
			if is_compressed(row[:]) {
				decompressed := decompress(row[:], allocator) or_return
				delete(row)
				row = decompressed
			}
			data := row
			row = nil
			response = response_ok(mln_wire.shared_bytes_create(data, allocator), allocator)
			// A tile of a local archive never expires.
			response.caching.expires = Timestamp(max(i64))
			response.etag = strings.clone(resource.url, allocator)
		}
		return response, nil
	}

	// The `Mbtiles` file source: `mbtiles://` URLs with absolute paths, read
	// on a thread pool.
	//
	// Always shared, as `mb_tiles_file_source_create` returns it.
	// `&source.file_source` is the same object, with the same reference count.
	// Crosses threads.
	@(private)
	MB_Tiles_File_Source :: struct {
		using arc:   support.Arc,
		file_source: File_Source,
		databases:   ^Databases, // Strong.
		pool:        Pool, // Owned.
	}

	// Reads the databases on `pool`, of which it takes ownership. Returns a
	// strong reference to memory from `allocator`, which its loads also use, on
	// any thread; release it with `support.arc_release`.
	@(private, require_results)
	mb_tiles_file_source_create :: proc(pool: Pool, allocator := context.allocator) -> ^MB_Tiles_File_Source {
		self := support.arc_create(
			MB_Tiles_File_Source {
				databases = support.arc_create(databases_default(allocator), databases_destroy, allocator),
				pool = pool,
			},
			mb_tiles_file_source_destroy,
			allocator,
		)
		self.file_source = {
			owner  = &self.arc,
			vtable = &mb_tiles_file_source_vtable,
		}
		return self
	}

	@(private = "file")
	mb_tiles_file_source_destroy :: proc(self: ^MB_Tiles_File_Source) {
		support.arc_release(self.databases)
		pool_destroy(&self.pool)
	}

	// The argument and the result of the task that `mb_tiles_file_source_read`
	// runs.
	@(private = "file")
	Read_Call :: struct {
		databases: ^Databases, // Borrowed: valid until the task returns.
		// What the task answers with, from `databases`' allocator, for whoever
		// ran it to own.
		response:  Response,
	}

	// Answers `responder` with `read`'s response, on the pool. Takes ownership of
	// `responder` and of `read`, which is discarded when the requester cancelled
	// first.
	@(private = "file")
	mb_tiles_file_source_read :: proc(
		self: ^MB_Tiles_File_Source,
		responder: Responder,
		read: support.Task(^Read_Call),
	) {
		Captures :: struct {
			responder: Responder, // Owned.
			read:      support.Task(^Read_Call), // Owned.
			databases: ^Databases, // Strong.
		}
		pool_spawn(
			&self.pool,
			support.job_make(Captures{responder, read, support.arc_clone(self.databases)}, proc(captures: ^Captures) {
					if !responder_is_cancelled(&captures.responder) {
						call := Read_Call {
							databases = captures.databases,
						}
						support.task_run(&captures.read, &call)
						responder_send(&captures.responder, call.response)
					}
				}, proc(captures: ^Captures) {
					responder_destroy(&captures.responder)
					support.task_discard(&captures.read)
					support.arc_release(captures.databases)
				}, self.arc.allocator),
		)
	}

	@(private = "file", rodata)
	mb_tiles_file_source_vtable := File_Source_VTable {
		load        = mb_tiles_file_source_load,
		can_request = mb_tiles_file_source_can_request,
	}

	// `File_Source_VTable.load` of a `MB_Tiles_File_Source`. Takes ownership of
	// `responder`.
	@(private = "file")
	mb_tiles_file_source_load :: proc(file_source: ^File_Source, resource: ^Resource, responder: Responder) {
		self := container_of(file_source, MB_Tiles_File_Source, "file_source")
		allocator := self.arc.allocator
		owned := resource_clone(resource, allocator)
		// Assume if there is a tile request, that the mbtiles file has been
		// validated.
		read: support.Task(^Read_Call)
		if owned.kind == .Tile {
			read = support.task_make(owned, proc(resource: ^Resource, call: ^Read_Call) {
					call.response = databases_request_tile(call.databases, resource, call.databases.arc.allocator)
				}, resource_destroy, allocator)
		} else {
			read = support.task_make(owned, proc(resource: ^Resource, call: ^Read_Call) {
					call.response = databases_request_tilejson(resource, call.databases.arc.allocator)
				}, resource_destroy, allocator)
		}
		mb_tiles_file_source_read(self, responder, read)
	}

	// `File_Source_VTable.can_request` of a `MB_Tiles_File_Source`.
	@(private = "file")
	mb_tiles_file_source_can_request :: proc(file_source: ^File_Source, resource: ^Resource) -> bool {
		return strings.has_prefix(resource.url, MBTILES_PROTOCOL)
	}

}
