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
@(require) import mln_style "mln:style"
// feature: sqlite-cache
@(require) import "mln:support"
// feature: sqlite-cache
@(require) import rusqlite "mln:third_party/rusqlite"

// Offline region management, region resources, and sideloaded database merging.

when HAS_CACHE_DATABASE {
	// Makes the region's copies stale, so maps revalidate them when they
	// next use them and its next download refreshes them. See
	// `offline_database_invalidate`.
	@(private)
	offline_database_invalidate_region :: proc(self: ^Offline_Database, region_id: i64) -> Database_Error {
		err := offline_database_invalidate(
			self,
			"id IN (SELECT tile_id FROM region_tiles WHERE region_id = ?1)",
			"id IN (SELECT resource_id FROM region_resources WHERE region_id = ?1)",
			region_id,
		)
		return offline_database_report(self, err, "invalidate region")
	}

	// A region as the database stores it.
	@(private = "file")
	Region_Row :: struct {
		id:         i64,
		definition: [dynamic]u8, // Owned.
		metadata:   [dynamic]u8, // Owned.
	}

	// The regions that `sql` selects: their id, definition and description. A region whose
	// definition is malformed fails, or, with `skip_malformed`, is left out.
	// Returns memory from `allocator`; free it with `offline_regions_destroy`.
	@(private = "file")
	offline_database_read_regions :: proc(
		self: ^Offline_Database,
		sql: string,
		params: []rusqlite.To_Sql,
		skip_malformed: bool,
		allocator := context.allocator,
	) -> (
		regions: Offline_Regions,
		err: Database_Error,
	) {
		rows := make([dynamic]Region_Row, allocator)
		defer {
			for &row in rows {
				delete(row.definition)
				delete(row.metadata)
			}
			delete(rows)
		}
		{
			conn := offline_database_db(self) or_return
			stmt, prepare_err := rusqlite.connection_prepare_cached(conn, sql)
			database_error_from_error(prepare_err) or_return
			defer rusqlite.cached_statement_destroy(&stmt)
			stmt_rows, query_err := rusqlite.statement_query(&stmt, ..params)
			database_error_from_error(query_err) or_return
			defer rusqlite.rows_destroy(&stmt_rows)
			for {
				row, next_err := rusqlite.rows_next(&stmt_rows)
				database_error_from_error(next_err) or_return
				if row == nil {
					break
				}
				append(&rows, Region_Row{})
				read := &rows[len(rows) - 1]
				read.id = offline_database_row_get(row, i64, 0) or_return
				read.definition = text_or_blob(row, 1, allocator) or_return
				read.metadata = text_or_blob(row, 2, allocator) or_return
			}
		}
		read := make(Offline_Regions, allocator)
		defer offline_regions_destroy(&read)
		for &row in rows {
			definition, decode_err := decode_offline_region_definition(row.definition[:], allocator)
			if decode_err != nil {
				if skip_malformed {
					support.log_event(
						.Error,
						LOG_TARGET_GENERAL,
						"Skipping a malformed offline region",
						{"error", decode_err.message},
					)
					continue
				}
				return nil, database_error_from_style_error(decode_err)
			}
			append(&read, Offline_Region{row.id, definition, row.metadata, allocator})
			row.metadata = nil
		}
		regions = read
		read = nil
		return regions, nil
	}

	// Every region whose definition can be read. Returns memory from
	// `allocator`; free it with `offline_regions_destroy`.
	@(private)
	offline_database_list_regions :: proc(
		self: ^Offline_Database,
		allocator := context.allocator,
	) -> (
		regions: Offline_Regions,
		err: Database_Error,
	) {
		regions, err = offline_database_read_regions(
			self,
			"SELECT id, definition, description FROM regions",
			nil,
			true,
			allocator,
		)
		return regions, offline_database_report(self, err, "list regions")
	}

	// The region `region_id`; `ok` is false when the database has none.
	// Returns memory from `allocator`; free it with `offline_region_destroy`.
	@(private)
	offline_database_region :: proc(
		self: ^Offline_Database,
		region_id: i64,
		allocator := context.allocator,
	) -> (
		region: Offline_Region,
		ok: bool,
		err: Database_Error,
	) {
		sql := "SELECT id, definition, description FROM regions WHERE id = ?1"
		regions: Offline_Regions
		regions, err = offline_database_read_regions(self, sql, {region_id}, false, allocator)
		defer offline_regions_destroy(&regions)
		if len(regions) > 0 {
			region, regions[0] = regions[0], {}
			ok = true
		}
		return region, ok, offline_database_report(self, err, "get region")
	}

	// Creates a region without resources. Copies `definition` and `metadata`.
	// Returns memory from `allocator`; free it with `offline_region_destroy`.
	@(private)
	offline_database_create_region :: proc(
		self: ^Offline_Database,
		definition: ^Offline_Region_Definition,
		metadata: []u8,
		allocator := context.allocator,
	) -> (
		region: Offline_Region,
		err: Database_Error,
	) {
		create :: proc(
			self: ^Offline_Database,
			definition: ^Offline_Region_Definition,
			metadata: []u8,
			allocator: runtime.Allocator,
		) -> (
			region: Offline_Region,
			err: Database_Error,
		) {
			offline_database_check_flags(self) or_return
			encoded := encode_offline_region_definition(definition, self.allocator)
			defer delete(encoded, self.allocator)
			_ = offline_database_execute(
				self,
				"INSERT INTO regions (definition, description) VALUES (?1, ?2)",
				encoded,
				rusqlite.maybe_to_sql(metadata_blob(metadata)),
			) or_return
			id := offline_database_last_insert_row_id(self) or_return
			region = {
				id         = id,
				definition = offline_region_definition_clone(definition, allocator),
				metadata   = slice.clone_to_dynamic(metadata, allocator),
				allocator  = allocator,
			}
			return region, nil
		}
		region, err = create(self, definition, metadata, allocator)
		return region, offline_database_report(self, err, "create region")
	}

	// How long the region's stored resources stay usable.
	@(private)
	offline_database_region_expiry :: proc(
		self: ^Offline_Database,
		region_id: i64,
	) -> (
		expiry: Offline_Region_Expiry,
		err: Database_Error,
	) {
		earliest :: proc(a, b: Maybe(Timestamp)) -> Maybe(Timestamp) {
			x, has_a := a.?
			y, has_b := b.?
			if has_a && has_b {
				return min(x, y)
			}
			return a if has_a else b
		}
		get_expiry :: proc(
			self: ^Offline_Database,
			region_id: i64,
		) -> (
			expiry: Offline_Region_Expiry,
			err: Database_Error,
		) {
			sql: [Offline_Database_Table]string
			for table in Offline_Database_Table {
				name := offline_database_table_name(table)
				regions, id := offline_database_table_regions(table)
				sql[table] = fmt.tprintf(
					"SELECT " +
					CACHING_COLUMNS +
					" FROM %s AS held JOIN %s ON %s.id = held.%s " +
					"WHERE held.region_id = ?1",
					regions,
					name,
					name,
					id,
				)
			}
			now_ := now()
			conn := offline_database_db(self) or_return
			stmt, prepare_err := rusqlite.connection_prepare_cached(
				conn,
				strings.concatenate({sql[.Tiles], " UNION ALL ", sql[.Resources]}, context.temp_allocator),
			)
			database_error_from_error(prepare_err) or_return
			defer rusqlite.cached_statement_destroy(&stmt)
			rows, query_err := rusqlite.statement_query(&stmt, region_id)
			database_error_from_error(query_err) or_return
			defer rusqlite.rows_destroy(&rows)
			for {
				row, next_err := rusqlite.rows_next(&rows)
				database_error_from_error(next_err) or_return
				if row == nil {
					break
				}
				caching := read_caching(row, 0) or_return
				expiry.stale_after = earliest(expiry.stale_after, caching.expires)
				expiry.usable_offline_until = earliest(expiry.usable_offline_until, caching_usable_until(&caching))
				expiry.stale_resource_count += u64(!caching_is_fresh(&caching, now_))
				expiry.unusable_resource_count += u64(!caching_is_usable(&caching, now_))
			}
			return expiry, nil
		}
		expiry, err = get_expiry(self, region_id)
		return expiry, offline_database_report(self, err, "get region expiry")
	}

	@(private = "file")
	offline_database_detach_side :: proc(self: ^Offline_Database) -> Database_Error {
		db := offline_database_db(self) or_return
		return database_error_from_error(exec(db, "DETACH DATABASE side"))
	}

	// The merged regions. Returns memory from `allocator`; free it with
	// `offline_regions_destroy`.
	@(private)
	offline_database_merge_database :: proc(
		self: ^Offline_Database,
		side_database_path: string,
		allocator := context.allocator,
	) -> (
		regions: Offline_Regions,
		err: Database_Error,
	) {
		merge :: proc(
			self: ^Offline_Database,
			allocator: runtime.Allocator,
		) -> (
			regions: Offline_Regions,
			err: Database_Error,
		) {
			// A sideloaded database has the main database's version, 6.
			side_user_version := offline_database_pragma_i64(self, "PRAGMA side.user_version") or_return
			main_user_version := offline_database_pragma_i64(self, "PRAGMA user_version") or_return
			if side_user_version != main_user_version {
				return nil, Database_Error_Failed("Merge database has incorrect user_version")
			}

			offline_database_begin(self, .Deferred) or_return
			db, merge_err := offline_database_db(self)
			if merge_err == nil {
				merge_err = database_error_from_error(exec(db, MERGE_SIDELOADED_DATABASE_SQL))
			}
			offline_database_end(self, merge_err) or_return
			// The merged regions hold whichever of their rows the ambient
			// cache had.
			self.current_ambient_cache_size = nil

			sql :=
				"SELECT DISTINCT r.id, r.definition, r.description FROM side.regions sr " +
				"JOIN regions r ON sr.definition = r.definition AND sr.description IS r.description " +
				"ORDER BY r.id"
			merged := offline_database_read_regions(self, sql, nil, false, allocator) or_return
			defer offline_regions_destroy(&merged)
			offline_database_detach_side(self) or_return
			regions = merged
			merged = nil
			return regions, nil
		}

		offline_database_check_flags(self) or_return

		_, attach_err := offline_database_execute(self, "ATTACH DATABASE ?1 AS side", side_database_path)
		if attach_err != nil {
			if e, ok := attach_err.(Database_Error_Sqlite); ok {
				support.log_event(
					.Error,
					LOG_TARGET_DATABASE,
					"Can't attach the database to merge",
					{"code", i64(e.code & 0xff)},
					{"path", support.Str(side_database_path)},
					{"error", e.message},
				)
			}
			return nil, attach_err
		}

		regions, err = merge(self, allocator)
		if err != nil {
			offline_database_detach_side(self) or_return
			support.log_event(
				.Error,
				LOG_TARGET_DATABASE,
				"Merging the database failed",
				{"error", database_error_text(err)},
			)
			return nil, err
		}
		return regions, nil
	}

	// Returns a copy of `metadata` from `allocator`; free it with `delete`.
	@(private)
	offline_database_update_metadata :: proc(
		self: ^Offline_Database,
		region_id: i64,
		metadata: []u8,
		allocator := context.allocator,
	) -> (
		updated: Offline_Region_Metadata,
		err: Database_Error,
	) {
		update :: proc(
			self: ^Offline_Database,
			region_id: i64,
			metadata: []u8,
			allocator: runtime.Allocator,
		) -> (
			updated: Offline_Region_Metadata,
			err: Database_Error,
		) {
			offline_database_check_flags(self) or_return

			changed := offline_database_execute(
				self,
				"UPDATE regions SET description = ?1 WHERE id = ?2",
				rusqlite.maybe_to_sql(metadata_blob(metadata)),
				region_id,
			) or_return
			// Another connection can delete the region after its caller
			// looked it up.
			if changed == 0 {
				return nil, Database_Error_Region_Not_Found(region_id)
			}

			return slice.clone_to_dynamic(metadata, allocator), nil
		}
		updated, err = update(self, region_id, metadata, allocator)
		return updated, offline_database_report(self, err, "update region metadata")
	}

	@(private)
	offline_database_delete_region :: proc(self: ^Offline_Database, region: ^Offline_Region) -> Database_Error {
		delete_ :: proc(self: ^Offline_Database, region: ^Offline_Region) -> Database_Error {
			offline_database_check_flags(self) or_return
			// Eviction uses the stored timestamps if this fails.
			offline_database_flush_accessed(self)

			_ = offline_database_execute(self, "DELETE FROM regions WHERE id = ?", region.id) or_return

			// Unshared copies of the deleted region now belong to the ambient
			// cache, so recompute its size before snapshotting page counts.
			self.current_ambient_cache_size = nil
			_ = offline_database_ambient_cache_size(self) or_return

			stats := database_size_change_stats_make(self) or_return
			_ = offline_database_evict(self, nil, &stats) or_return
			if self.autopack {
				offline_database_vacuum(self) or_return
			}
			return offline_database_update_ambient_cache_size(self, &stats)
		}
		return offline_database_report(self, delete_(self, region), "delete region")
	}

	// The stored copy of `resource`, with its stored size, whether or not
	// the ambient cache is enabled; `ok` is false when there is none. Returns
	// memory from `allocator`; free it with `response_destroy`.
	@(private)
	offline_database_region_resource :: proc(
		self: ^Offline_Database,
		resource: ^Resource,
		allocator := context.allocator,
	) -> (
		response: Response,
		size: u64,
		ok: bool,
	) {
		stored, found, err := offline_database_get_internal(self, resource, allocator)
		if offline_database_report(self, err, "read region resource") != nil {
			return {}, 0, false
		}
		return stored.response, stored.size, found
	}

	// The stored size and caching rules of a saved response, including one with
	// no body; `ok` is false when there is none.
	@(private)
	offline_database_check_region_resource :: proc(
		self: ^Offline_Database,
		resource: ^Resource,
	) -> (
		size: u64,
		caching: Caching,
		ok: bool,
	) {
		stored, found, err := offline_database_has_internal(self, resource)
		if offline_database_report(self, err, "query region resource") != nil {
			return 0, {}, false
		}
		return stored.size, stored.caching, found
	}

	// Stores `resources`, which it borrows, for the region in one transaction,
	// and adds what it stored to `status` once that commits.
	@(private)
	offline_database_put_region_resources :: proc(
		self: ^Offline_Database,
		region_id: i64,
		resources: []Offline_Download_Buffer,
		status: ^Offline_Region_Status,
	) {
		put_all :: proc(
			self: ^Offline_Database,
			region_id: i64,
			resources: []Offline_Download_Buffer,
			added: ^Offline_Region_Status,
		) -> Database_Error {
			for &pair in resources {
				resource, response := &pair.resource, &pair.response
				size := offline_database_put_region_resource_internal(self, region_id, resource, response) or_return
				added.completed_resource_count += 1
				added.completed_resource_size += size
				if resource.kind == .Tile {
					added.completed_tile_count += 1
					added.completed_tile_size += size
				}
			}
			return nil
		}
		put :: proc(
			self: ^Offline_Database,
			region_id: i64,
			resources: []Offline_Download_Buffer,
			status: ^Offline_Region_Status,
		) -> Database_Error {
			offline_database_check_flags(self) or_return

			if self.db == nil {
				offline_database_initialize(self) or_return
			}
			// Accumulate all statistics locally first before adding them to
			// the `Offline_Region_Status` to ensure correctness when the
			// transaction fails.
			added: Offline_Region_Status
			offline_database_begin(self, .Deferred) or_return
			offline_database_end(self, put_all(self, region_id, resources, &added)) or_return

			status.completed_resource_count += added.completed_resource_count
			status.completed_resource_size += added.completed_resource_size
			status.completed_tile_count += added.completed_tile_count
			status.completed_tile_size += added.completed_tile_size
			return nil
		}
		if err := put(self, region_id, resources, status); err != nil {
			offline_database_handle_error(self, err, "write region resources")
		}
	}

	@(private = "file")
	offline_database_put_region_resource_internal :: proc(
		self: ^Offline_Database,
		region_id: i64,
		resource: ^Resource,
		response: ^Response,
	) -> (
		size: u64,
		err: Database_Error,
	) {
		offline_database_check_flags(self) or_return

		put := offline_database_put_internal(self, resource, response, false) or_return
		size = put.size
		if response_is_not_modified(response) {
			// A 304 keeps the stored data, so report the size it takes up.
			stored, _ := offline_database_has_internal(self, resource) or_return
			size = stored.size
		}
		// A row that the put added was never the ambient cache's.
		if !put.inserted {
			offline_database_take_from_ambient_cache(self, resource) or_return
		}
		offline_database_mark_used(self, region_id, resource) or_return
		return size, nil
	}

	// Forgets the ambient cache's tracked size if `resource` is one of its
	// copies, for a region that is about to hold the copy: the next write
	// to the ambient cache then reads the size of what is left of it.
	@(private = "file")
	offline_database_take_from_ambient_cache :: proc(self: ^Offline_Database, resource: ^Resource) -> Database_Error {
		found :: proc(row: ^rusqlite.Row, allocator: runtime.Allocator) -> (value: struct{}, err: Database_Error) {
			return {}, nil
		}

		if self.current_ambient_cache_size == nil {
			return nil
		}
		ambient: bool
		stored := offline_database_stored_of(resource, self.allocator)
		defer offline_database_stored_destroy(&stored, self.allocator)
		switch s in stored {
		case Resource_Tile_Key:
			_, ambient = offline_database_query_row(
				self,
				"SELECT 1 FROM tiles " +
				"WHERE url_template = ? AND pixel_ratio = ? AND x = ? AND y = ? AND z = ? " +
				"AND NOT EXISTS (SELECT 1 FROM region_tiles WHERE tile_id = tiles.id)",
				found,
				s.template,
				i64(s.pixel_ratio),
				i64(s.x),
				i64(s.y),
				i64(s.z),
			) or_return
		case Offline_Database_Stored_Resource:
			_, ambient = offline_database_query_row(
				self,
				"SELECT 1 FROM resources " +
				"WHERE url = ? AND NOT EXISTS (SELECT 1 FROM region_resources WHERE resource_id = resources.id)",
				found,
				s.url,
			) or_return
		}
		if ambient {
			self.current_ambient_cache_size = nil
		}
		return nil
	}

	// Adds `resource`, which the database holds, to the region.
	@(private = "file")
	offline_database_mark_used :: proc(
		self: ^Offline_Database,
		region_id: i64,
		resource: ^Resource,
	) -> Database_Error {
		offline_database_check_flags(self) or_return
		stored := offline_database_stored_of(resource, self.allocator)
		defer offline_database_stored_destroy(&stored, self.allocator)
		switch s in stored {
		case Resource_Tile_Key:
			_ = offline_database_execute(
				self,
				"INSERT OR IGNORE INTO region_tiles (region_id, tile_id) SELECT ?, id FROM tiles " +
				"WHERE url_template = ? AND pixel_ratio = ? AND x = ? AND y = ? AND z = ?",
				region_id,
				s.template,
				i64(s.pixel_ratio),
				i64(s.x),
				i64(s.y),
				i64(s.z),
			) or_return
		case Offline_Database_Stored_Resource:
			_ = offline_database_execute(
				self,
				"INSERT OR IGNORE INTO region_resources (region_id, resource_id) SELECT ?, id FROM resources " +
				"WHERE url = ?",
				region_id,
				s.url,
			) or_return
		}
		return nil
	}

	@(private)
	offline_database_mark_used_resources :: proc(self: ^Offline_Database, region_id: i64, resources: []Resource) {
		mark :: proc(self: ^Offline_Database, region_id: i64, resources: []Resource) -> Database_Error {
			for &resource in resources {
				offline_database_take_from_ambient_cache(self, &resource) or_return
				offline_database_mark_used(self, region_id, &resource) or_return
			}
			return nil
		}
		mark_in_transaction :: proc(self: ^Offline_Database, region_id: i64, resources: []Resource) -> Database_Error {
			if self.db == nil {
				offline_database_initialize(self) or_return
			}
			offline_database_begin(self, .Deferred) or_return
			return offline_database_end(self, mark(self, region_id, resources))
		}
		if err := mark_in_transaction(self, region_id, resources); err != nil {
			offline_database_handle_error(self, err, "mark resources as used")
		}
	}

	// The number and size of the resources that the region holds, tiles
	// included, and of its tiles.
	@(private)
	offline_database_region_completed_status :: proc(
		self: ^Offline_Database,
		region_id: i64,
	) -> (
		status: Offline_Region_Status,
		err: Database_Error,
	) {
		get_status :: proc(
			self: ^Offline_Database,
			region_id: i64,
		) -> (
			status: Offline_Region_Status,
			err: Database_Error,
		) {
			for table in Offline_Database_Table {
				name := offline_database_table_name(table)
				regions, id := offline_database_table_regions(table)
				// The count and the size; zero without a row.
				held, _ := offline_database_query_row(
					self,
					fmt.tprintf(
						"SELECT COUNT(*), IFNULL(SUM(LENGTH(data)), 0) FROM %s " +
						"JOIN %s ON %s.id = %s.%s WHERE region_id = ?1",
						regions,
						name,
						name,
						regions,
						id,
					),
					proc(row: ^rusqlite.Row, allocator: runtime.Allocator) -> (value: [2]u64, err: Database_Error) {
						count := offline_database_row_get(row, i64, 0) or_return
						size := offline_database_row_get(row, i64, 1) or_return
						return {u64(count), u64(size)}, nil
					},
					region_id,
				) or_return
				count, size := held[0], held[1]
				status.completed_resource_count += count
				status.completed_resource_size += size
				if table == .Tiles {
					status.completed_tile_count = count
					status.completed_tile_size = size
				}
			}
			return status, nil
		}
		status, err = get_status(self, region_id)
		return status, offline_database_report(self, err, "get region status")
	}

	// The bytes of a TEXT or BLOB column, such as a region's definition and
	// metadata; empty for NULL. Returns memory from `allocator`.
	@(private = "file")
	text_or_blob :: proc(
		row: ^rusqlite.Row,
		index: int,
		allocator := context.allocator,
	) -> (
		bytes_: [dynamic]u8,
		err: Database_Error,
	) {
		value, value_err := rusqlite.row_get_ref(row, index)
		database_error_from_error(value_err) or_return
		stored, stored_err := rusqlite.value_ref_as_bytes_or_null(value)
		database_error_from_from_sql_error(stored_err) or_return
		return slice.clone_to_dynamic(stored.? or_else nil, allocator), nil
	}

	// The metadata as a blob to bind, which borrows it. Empty metadata is stored
	// as NULL (nil).
	@(private = "file")
	metadata_blob :: proc(metadata: []u8) -> Maybe([]u8) {
		if len(metadata) == 0 {
			return nil
		}
		return metadata
	}
}

// What only tests call.
when HAS_CACHE_DATABASE && ODIN_TEST {
	@(private)
	offline_database_put_region_resource :: proc(
		self: ^Offline_Database,
		region_id: i64,
		resource: ^Resource,
		response: ^Response,
	) -> u64 {
		put :: proc(
			self: ^Offline_Database,
			region_id: i64,
			resource: ^Resource,
			response: ^Response,
		) -> (
			size: u64,
			err: Database_Error,
		) {
			offline_database_check_flags(self) or_return

			if self.db == nil {
				offline_database_initialize(self) or_return
			}
			offline_database_begin(self, .Deferred) or_return
			size, err = offline_database_put_region_resource_internal(self, region_id, resource, response)
			return size, offline_database_end(self, err)
		}
		size, err := put(self, region_id, resource, response)
		if err != nil {
			offline_database_handle_error(self, err, "write region resource")
			return 0
		}
		return size
	}

	// Returns memory from `allocator`; free it with
	// `offline_region_definition_destroy`.
	@(private)
	offline_database_region_definition :: proc(
		self: ^Offline_Database,
		region_id: i64,
		allocator := context.allocator,
	) -> (
		definition: Offline_Region_Definition,
		err: Database_Error,
	) {
		load :: proc(
			self: ^Offline_Database,
			region_id: i64,
			allocator: runtime.Allocator,
		) -> (
			definition: Offline_Region_Definition,
			err: Database_Error,
		) {
			// A missing region reads as an empty, malformed definition.
			stored, _ := offline_database_query_row(
				self,
				"SELECT definition FROM regions WHERE id = ?1",
				proc(row: ^rusqlite.Row, allocator: runtime.Allocator) -> (value: [dynamic]u8, err: Database_Error) {
					return text_or_blob(row, 0, allocator)
				},
				region_id,
				allocator = allocator,
			) or_return
			defer delete(stored)

			decode_err: mln_style.Error
			definition, decode_err = decode_offline_region_definition(stored[:], allocator)
			return definition, database_error_from_style_error(decode_err)
		}
		definition, err = load(self, region_id, allocator)
		return definition, offline_database_report(self, err, "load region")
	}
}
