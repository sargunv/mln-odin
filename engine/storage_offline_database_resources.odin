package mln_engine

// feature: sqlite-cache
@(require) import "base:intrinsics"
// feature: sqlite-cache
@(require) import "base:runtime"
// feature: sqlite-cache
@(require) import "core:fmt"
// feature: sqlite-cache
@(require) import "core:slice"
// feature: sqlite-cache
@(require) import mln_style "mln:style"
// feature: sqlite-cache
@(require) import "mln:support"
// feature: sqlite-cache
@(require) import rusqlite "mln:third_party/rusqlite"
// feature: sqlite-cache
@(require) import mln_wire "mln:wire"

// Ambient cache reads/writes, accessed-timestamp batching, and LRU eviction.

when HAS_CACHE_DATABASE {
	// The columns that `read_caching` reads.
	@(private)
	CACHING_COLUMNS :: "expires, must_revalidate"

	// Reads `CACHING_COLUMNS` from column `start` on.
	@(private)
	read_caching :: proc(row: ^rusqlite.Row, start: int) -> (caching: Caching, err: Database_Error) {
		expires := offline_database_row_get(row, Maybe(i64), start) or_return
		if secs, ok := expires.?; ok {
			caching.expires = Timestamp(secs)
		}
		caching.must_revalidate = offline_database_row_get(row, bool, start + 1) or_return
		return caching, nil
	}

	// The database size (pages in use) when it was created. The database is
	// passed to the procs that query it.
	@(private)
	Database_Size_Change_Stats :: struct {
		page_size:    i64,
		page_count:   i64,
		initial_size: i64,
	}

	// The bytes of the pages in use, of `page_count` pages of which
	// `freelist_count` are free.
	@(private = "file")
	database_size_change_stats_size :: proc(
		self: ^Database_Size_Change_Stats,
		page_count, freelist_count: i64,
	) -> i64 {
		in_use := max(intrinsics.saturating_sub(page_count, freelist_count), 0)
		return support.saturating_mul(self.page_size, in_use)
	}

	@(private)
	database_size_change_stats_make :: proc(
		db: ^Offline_Database,
	) -> (
		stats: Database_Size_Change_Stats,
		err: Database_Error,
	) {
		page_size := offline_database_pragma_i64(db, "PRAGMA page_size") or_return
		page_count := offline_database_pragma_i64(db, "PRAGMA page_count") or_return
		freelist_count := offline_database_pragma_i64(db, "PRAGMA freelist_count") or_return
		stats = {
			page_size  = max(page_size, 0),
			page_count = page_count,
		}
		stats.initial_size = database_size_change_stats_size(&stats, page_count, freelist_count)
		return stats, nil
	}

	// The bytes of the pages currently in use in `db`.
	@(private)
	database_size_change_stats_used_bytes :: proc(db: ^Offline_Database) -> (used: u64, err: Database_Error) {
		stats := database_size_change_stats_make(db) or_return
		return u64(stats.initial_size), nil
	}

	// Returns difference between current database size and database size at
	// the time of creation of this object.
	@(private = "file")
	database_size_change_stats_diff :: proc(
		self: ^Database_Size_Change_Stats,
		db: ^Offline_Database,
	) -> (
		diff: i64,
		err: Database_Error,
	) {
		page_count := offline_database_pragma_i64(db, "PRAGMA page_count") or_return
		freelist_count := offline_database_pragma_i64(db, "PRAGMA freelist_count") or_return
		size := database_size_change_stats_size(self, page_count, freelist_count)
		return intrinsics.saturating_sub(size, self.initial_size), nil
	}

	// Returns how many bytes were released comparing to a database size at
	// the time of creation of this object.
	@(private = "file")
	database_size_change_stats_bytes_released :: proc(
		self: ^Database_Size_Change_Stats,
		db: ^Offline_Database,
	) -> (
		released: u64,
		err: Database_Error,
	) {
		freelist_count := offline_database_pragma_i64(db, "PRAGMA freelist_count") or_return
		size := database_size_change_stats_size(self, self.page_count, freelist_count)
		return u64(max(intrinsics.saturating_sub(self.initial_size, size), 0)), nil
	}

	// Returns page size for the database.
	@(private = "file")
	database_size_change_stats_page_size :: proc(self: ^Database_Size_Change_Stats) -> u64 {
		return u64(self.page_size) // Never negative.
	}

	// Sets the callback that runs after a cache hit leaves `accessed`
	// timestamps waiting to be written; the owner then calls
	// `offline_database_flush_accessed` later. It runs inside
	// `offline_database_get` and `offline_database_region_resource`, so it must
	// not use this database. Takes ownership of `callback`, and destroys the one
	// it replaces.
	@(private)
	offline_database_set_accessed_callback :: proc(
		self: ^Offline_Database,
		callback: support.Closure(proc(env: rawptr)),
	) {
		if previous, ok := &self.accessed_callback.?; ok {
			support.closure_destroy(previous)
		}
		self.accessed_callback = callback
	}

	// The number of rows whose `accessed` timestamp waits to be written.
	@(private, require_results)
	offline_database_pending_accessed_count :: proc(self: ^Offline_Database) -> int {
		return(
			mln_style.sorted_map_len(&self.pending_resource_accessed) +
			mln_style.sorted_map_len(&self.pending_tile_accessed) \
		)
	}

	// Writes the waiting `accessed` timestamps in one transaction, never
	// moving a row's timestamp back. Returns false and keeps them waiting
	// when that fails or the database is read-only or closed.
	@(private)
	offline_database_flush_accessed :: proc(self: ^Offline_Database) -> bool {
		if offline_database_pending_accessed_count(self) == 0 {
			return true
		}
		if self.read_only || self.db == nil {
			return false
		}
		err := offline_database_begin(self, .Immediate)
		if err == nil {
			err = offline_database_end(self, offline_database_apply_pending_accessed(self))
		}
		if err != nil {
			self.accessed_flush_failed = true
			offline_database_handle_error(self, err, "flush accessed timestamps")
			return false
		}
		offline_database_discard_pending_accessed(self)
		return true
	}

	@(private)
	offline_database_discard_pending_accessed :: proc(self: ^Offline_Database) {
		mln_style.sorted_map_clear(&self.pending_resource_accessed)
		mln_style.sorted_map_clear(&self.pending_tile_accessed)
		self.accessed_flush_failed = false
	}

	// Runs the `accessed` updates in the open transaction.
	@(private = "file")
	offline_database_apply_pending_accessed :: proc(self: ^Offline_Database) -> Database_Error {
		conn := offline_database_db(self) or_return
		Update :: struct {
			sql:     string,
			pending: ^mln_style.Sorted_Map(i64, i64),
		}
		updates := [2]Update {
			{"UPDATE resources SET accessed = MAX(accessed, ?1) WHERE id = ?2", &self.pending_resource_accessed},
			{"UPDATE tiles SET accessed = MAX(accessed, ?1) WHERE id = ?2", &self.pending_tile_accessed},
		}
		for update in updates {
			if mln_style.sorted_map_is_empty(update.pending) {
				continue
			}
			stmt, prepare_err := rusqlite.connection_prepare_cached(conn, update.sql)
			database_error_from_error(prepare_err) or_return
			defer rusqlite.cached_statement_destroy(&stmt)
			it := mln_style.sorted_map_iter(update.pending)
			for id, accessed in mln_style.sorted_map_iter_next(&it) {
				_, execute_err := rusqlite.statement_execute(&stmt, accessed^, id)
				database_error_from_error(execute_err) or_return
			}
		}
		return nil
	}

	// Queues the `accessed` timestamp of a cache hit, used for LRU
	// eviction.
	@(private = "file")
	offline_database_queue_accessed :: proc(self: ^Offline_Database, tile: bool, id: i64) {
		if self.read_only {
			return
		}
		accessed := i64(now())
		full := offline_database_pending_accessed_count(self) >= MAX_PENDING_ACCESSED
		pending := &self.pending_tile_accessed if tile else &self.pending_resource_accessed
		if existing, ok := mln_style.sorted_map_get(pending, id); ok {
			existing^ = max(existing^, accessed)
		} else if !full {
			mln_style.sorted_map_insert(pending, id, accessed)
		}
	}

	// The stored copy of `resource`, if any (`ok`). Returns memory from
	// `allocator`; free it with `response_destroy`.
	@(private)
	offline_database_get :: proc(
		self: ^Offline_Database,
		resource: ^Resource,
		allocator := context.allocator,
	) -> (
		response: Response,
		ok: bool,
	) {
		stored: Offline_Database_Get_Internal_Result
		err: Database_Error
		if !offline_database_disabled(self) {
			stored, ok, err = offline_database_get_internal(self, resource, allocator)
		}
		if offline_database_report(self, err, "read resource") != nil {
			return {}, false
		}
		return stored.response, ok
	}

	// A stored copy and its stored size.
	@(private)
	Offline_Database_Get_Internal_Result :: struct {
		response: Response, // Owned.
		size:     u64,
	}

	// Returns memory from `allocator`; free the response with
	// `response_destroy`.
	@(private)
	offline_database_get_internal :: proc(
		self: ^Offline_Database,
		resource: ^Resource,
		allocator := context.allocator,
	) -> (
		stored: Offline_Database_Get_Internal_Result,
		ok: bool,
		err: Database_Error,
	) {
		key := offline_database_stored_of(resource, self.allocator)
		defer offline_database_stored_destroy(&key, self.allocator)
		read: Read_Response_Result
		switch s in key {
		case Resource_Tile_Key:
			read, ok = offline_database_query_row(
				self,
				"SELECT etag, modified, data, compressed, id, expires, must_revalidate FROM tiles " +
				"WHERE url_template = ? AND pixel_ratio = ? AND x = ? AND y = ? AND z = ?",
				read_response,
				s.template,
				i64(s.pixel_ratio),
				i64(s.x),
				i64(s.y),
				i64(s.z),
				allocator = allocator,
			) or_return
		case Offline_Database_Stored_Resource:
			read, ok = offline_database_query_row(
				self,
				"SELECT etag, modified, data, compressed, id, expires, must_revalidate FROM resources WHERE url = ?",
				read_response,
				s.url,
				allocator = allocator,
			) or_return
		}
		if !ok {
			return {}, false, nil
		}
		offline_database_queue_accessed(self, offline_database_stored_is_tile(&key), read.row_id)
		if offline_database_pending_accessed_count(self) >= MAX_PENDING_ACCESSED && !self.accessed_flush_failed {
			offline_database_flush_accessed(self)
		}
		if offline_database_pending_accessed_count(self) > 0 {
			if callback, has_callback := &self.accessed_callback.?; has_callback {
				callback.call(callback.env)
			}
		}
		return {read.response, read.size}, true, nil
	}

	// The stored size and the caching rules of a saved response.
	@(private)
	Offline_Database_Has_Internal_Result :: struct {
		size:    u64,
		caching: Caching,
	}

	// The stored size and caching rules of a saved response, including one with no body.
	@(private)
	offline_database_has_internal :: proc(
		self: ^Offline_Database,
		resource: ^Resource,
	) -> (
		stored: Offline_Database_Has_Internal_Result,
		ok: bool,
		err: Database_Error,
	) {
		read :: proc(
			row: ^rusqlite.Row,
			allocator: runtime.Allocator,
		) -> (
			value: Offline_Database_Has_Internal_Result,
			err: Database_Error,
		) {
			size := offline_database_row_get(row, Maybe(i64), 0) or_return
			value.size = u64(size.? or_else 0)
			value.caching = read_caching(row, 1) or_return
			return value, nil
		}

		key := offline_database_stored_of(resource, self.allocator)
		defer offline_database_stored_destroy(&key, self.allocator)
		switch s in key {
		case Resource_Tile_Key:
			stored, ok = offline_database_query_row(
				self,
				"SELECT length(data), expires, must_revalidate FROM tiles " +
				"WHERE url_template = ? AND pixel_ratio = ? AND x = ? AND y = ? AND z = ?",
				read,
				s.template,
				i64(s.pixel_ratio),
				i64(s.x),
				i64(s.y),
				i64(s.z),
			) or_return
		case Offline_Database_Stored_Resource:
			stored, ok = offline_database_query_row(
				self,
				"SELECT length(data), expires, must_revalidate FROM resources WHERE url = ?",
				read,
				s.url,
			) or_return
		}
		return stored, ok, nil
	}

	// Stores a response in the ambient cache, which skips absent tiles.
	// Returns whether it added a row and the stored size.
	@(private)
	offline_database_put :: proc(
		self: ^Offline_Database,
		resource: ^Resource,
		response: ^Response,
	) -> (
		inserted: bool,
		size: u64,
	) {
		if self.read_only || response_is_absent_tile(response) {
			return false, 0
		}

		put :: proc(
			self: ^Offline_Database,
			resource: ^Resource,
			response: ^Response,
		) -> (
			result: Offline_Database_Put_Internal_Result,
			err: Database_Error,
		) {
			if offline_database_disabled(self) {
				return {}, nil
			}

			self.pending_applied_for_eviction = false
			offline_database_begin(self, .Immediate) or_return
			result, err = offline_database_put_internal(self, resource, response, true)
			offline_database_end(self, err) or_return
			if self.pending_applied_for_eviction {
				offline_database_discard_pending_accessed(self)
			}
			return result, nil
		}
		result, err := put(self, resource, response)
		if offline_database_report(self, err, "write resource") != nil {
			return false, 0
		}
		return result.inserted, result.size
	}

	// Whether a put added a row, and the stored size.
	@(private)
	Offline_Database_Put_Internal_Result :: struct {
		inserted: bool,
		size:     u64,
	}

	// Stores `response` for `resource`, first making room in the ambient
	// cache when `evict` is set.
	@(private)
	offline_database_put_internal :: proc(
		self: ^Offline_Database,
		resource: ^Resource,
		response: ^Response,
		evict: bool,
	) -> (
		put: Offline_Database_Put_Internal_Result,
		err: Database_Error,
	) {
		offline_database_check_flags(self) or_return

		// An error isn't stored, nor what the server forbids storing.
		if response_is_error(response) || response.no_store {
			return {}, nil
		}

		// An ambient cache with no room can't store anything, so skip compressing.
		if evict && self.maximum_ambient_cache_size == 0 {
			return {}, nil
		}

		// A copy the database has, as for a 304, only renews its caching
		// rules.
		renews := response_is_not_modified(response)
		compressed: [dynamic]u8
		defer delete(compressed)
		is_compressed := false
		data: Maybe([]u8)
		if body := response_data(response); body != nil {
			message: Maybe(string)
			compressed, message = compress(body.bytes[:], self.allocator)
			if text, failed := message.?; failed {
				return {}, Database_Error_Failed(text)
			}
			is_compressed = len(compressed) < len(body.bytes)
			data = compressed[:] if is_compressed else body.bytes[:]
		}
		size := u64(len(data.? or_else nil))

		// A renewal only updates caching headers on an existing row and adds
		// no payload bytes, so it does not trigger eviction or size scanning.
		stats: Maybe(Database_Size_Change_Stats)
		if evict && !renews {
			// Initialize the tracked size (and any missing covering indexes)
			// before `stats` snapshots page counts.
			_ = offline_database_ambient_cache_size(self) or_return
			before := database_size_change_stats_make(self) or_return
			fits := offline_database_evict(self, size, &before) or_return
			if !fits {
				support.log_event(.Info, LOG_TARGET_DATABASE, "Unable to make space for entry")
				return {}, nil
			}
			stats = before
		}

		stored := offline_database_stored_of(resource, self.allocator)
		defer offline_database_stored_destroy(&stored, self.allocator)
		inserted := offline_database_write(self, &stored, response, data, is_compressed) or_return

		if before, ok := &stats.?; ok {
			offline_database_update_ambient_cache_size(self, before) or_return
		}

		return {inserted, size}, nil
	}

	// Writes `response`, with `data` as its stored bytes, to the row of
	// `stored`, and gives whether it added the row. A copy the database has
	// (`renews`) updates only its caching rules.
	@(private = "file")
	offline_database_write :: proc(
		self: ^Offline_Database,
		stored: ^Offline_Database_Stored,
		response: ^Response,
		data: Maybe([]u8),
		compressed: bool,
	) -> (
		inserted: bool,
		err: Database_Error,
	) {
		secs :: proc(time_: Maybe(Timestamp)) -> rusqlite.To_Sql {
			if timestamp, ok := time_.?; ok {
				return i64(timestamp)
			}
			return nil
		}
		expires, modified := secs(response.caching.expires), secs(response.modified)
		etag := rusqlite.maybe_to_sql(response.etag)
		accessed := i64(now())
		// A blob, even an empty one, holds bytes. With NULL there is nothing
		// to decompress, so the bit distinguishes an absent tile from a 204.
		compressed_bit := compressed || response_is_absent_tile(response)

		must_revalidate := response.caching.must_revalidate

		// Not REPLACE, which would change the row's id. A copy that renews
		// only updates; another inserts the row when there's none to update.
		update: string
		insert: string // "" for a copy that renews
		params: [12]rusqlite.To_Sql
		count: int
		renews := response_is_not_modified(response)
		switch s in stored {
		case Resource_Tile_Key:
			pixel_ratio, x, y, z := i64(s.pixel_ratio), i64(s.x), i64(s.y), i64(s.z)
			if renews {
				update =
					"UPDATE tiles SET accessed = ?, expires = ?, must_revalidate = ?, " +
					"etag = COALESCE(?, etag), modified = COALESCE(?, modified) " +
					"WHERE url_template = ? AND pixel_ratio = ? AND x = ? AND y = ? AND z = ?"
				count = copy(
					params[:],
					[]rusqlite.To_Sql {
						accessed,
						expires,
						must_revalidate,
						etag,
						modified,
						s.template,
						pixel_ratio,
						x,
						y,
						z,
					},
				)
			} else {
				update =
					"UPDATE tiles SET accessed = ?, expires = ?, must_revalidate = ?, " +
					"etag = ?, modified = ?, data = ?, compressed = ? " +
					"WHERE url_template = ? AND pixel_ratio = ? AND x = ? AND y = ? AND z = ?"
				insert =
					"INSERT INTO tiles (accessed, expires, must_revalidate, etag, modified, data, compressed, " +
					"url_template, pixel_ratio, x, y, z) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
				count = copy(
					params[:],
					[]rusqlite.To_Sql {
						accessed,
						expires,
						must_revalidate,
						etag,
						modified,
						rusqlite.maybe_to_sql(data),
						compressed_bit,
						s.template,
						pixel_ratio,
						x,
						y,
						z,
					},
				)
			}
		case Offline_Database_Stored_Resource:
			if renews {
				update =
					"UPDATE resources SET accessed = ?, expires = ?, must_revalidate = ?, " +
					"etag = COALESCE(?, etag), modified = COALESCE(?, modified) WHERE url = ?"
				count = copy(params[:], []rusqlite.To_Sql{accessed, expires, must_revalidate, etag, modified, s.url})
			} else {
				update =
					"UPDATE resources SET accessed = ?, expires = ?, must_revalidate = ?, " +
					"etag = ?, modified = ?, data = ?, compressed = ?, kind = ? WHERE url = ?"
				insert =
					"INSERT INTO resources (accessed, expires, must_revalidate, etag, modified, data, compressed, " +
					"kind, url) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)"
				count = copy(
					params[:],
					[]rusqlite.To_Sql {
						accessed,
						expires,
						must_revalidate,
						etag,
						modified,
						rusqlite.maybe_to_sql(data),
						compressed_bit,
						i64(s.kind),
						s.url,
					},
				)
			}
		}
		changed := offline_database_execute(self, update, ..params[:count]) or_return
		if changed != 0 || insert == "" {
			return false, nil
		}
		_ = offline_database_execute(self, insert, ..params[:count]) or_return
		return true, nil
	}

	// Makes the ambient cache's copies stale, so maps revalidate them when
	// they next use them. See `offline_database_invalidate`.
	@(private)
	offline_database_invalidate_ambient_cache :: proc(self: ^Offline_Database) -> Database_Error {
		err := offline_database_invalidate(
			self,
			"id NOT IN (SELECT tile_id FROM region_tiles)",
			"id NOT IN (SELECT resource_id FROM region_resources)",
		)
		return offline_database_report(self, err, "invalidate ambient cache")
	}

	// Makes the tiles and resources whose ids match the conditions stale
	// now. A copy that must revalidate then can't be used until it has.
	@(private)
	offline_database_invalidate :: proc(
		self: ^Offline_Database,
		tiles, resources: string,
		params: ..rusqlite.To_Sql,
	) -> Database_Error {
		offline_database_check_flags(self) or_return
		now_ := i64(now())
		for copies in ([2][2]string{{"tiles", tiles}, {"resources", resources}}) {
			table, ids := copies[0], copies[1]
			sql := fmt.tprintf("UPDATE %s SET expires = MIN(IFNULL(expires, %d), %d) WHERE %s", table, now_, now_, ids)
			_ = offline_database_execute(self, sql, ..params) or_return
		}
		return nil
	}

	// Clears the ambient cache, freeing space.
	@(private)
	offline_database_clear_ambient_cache :: proc(self: ^Offline_Database) -> Database_Error {
		clear_ :: proc(self: ^Offline_Database) -> Database_Error {
			offline_database_check_flags(self) or_return
			// The deleted rows' ids may be reused.
			offline_database_discard_pending_accessed(self)
			self.current_ambient_cache_size = nil

			_ = offline_database_execute(
				self,
				"DELETE FROM tiles WHERE id NOT IN (SELECT tile_id FROM region_tiles)",
			) or_return

			_ = offline_database_execute(
				self,
				"DELETE FROM resources WHERE id NOT IN (SELECT resource_id FROM region_resources)",
			) or_return
			self.current_ambient_cache_size = 0

			if self.autopack {
				offline_database_vacuum(self) or_return
			}
			return nil
		}
		return offline_database_report(self, clear_(self), "clear ambient cache")
	}

	// Frees enough pages to fit the ambient cache and any incoming copy,
	// oldest first. A put applies pending hits in its own transaction. Returns
	// whether there is room.
	@(private)
	offline_database_evict :: proc(
		self: ^Offline_Database,
		incoming: Maybe(u64),
		stats: ^Database_Size_Change_Stats,
	) -> (
		fits: bool,
		err: Database_Error,
	) {
		offline_database_check_flags(self) or_return
		incoming_size, is_incoming := incoming.?
		reserve_ := intrinsics.saturating_add(incoming_size, database_size_change_stats_page_size(stats))
		if is_incoming && reserve_ > self.maximum_ambient_cache_size {
			return false, nil
		}
		current := offline_database_ambient_cache_size(self) or_return
		needed := intrinsics.saturating_sub(
			intrinsics.saturating_add(current, reserve_),
			self.maximum_ambient_cache_size,
		)
		if needed == 0 {
			return true, nil
		}
		if is_incoming && offline_database_pending_accessed_count(self) > 0 {
			offline_database_apply_pending_accessed(self) or_return
			self.pending_applied_for_eviction = true
		}
		for {
			oldest, _ := offline_database_query_row(
				self,
				"SELECT max(accessed) " +
				"FROM ( " +
				"SELECT accessed " +
				"FROM resources " +
				"LEFT JOIN region_resources " +
				"ON resource_id = resources.id " +
				"WHERE resource_id IS NULL " +
				"UNION ALL " +
				"SELECT accessed " +
				"FROM tiles " +
				"LEFT JOIN region_tiles " +
				"ON tile_id = tiles.id " +
				"WHERE tile_id IS NULL " +
				"ORDER BY accessed ASC LIMIT ?1 " +
				") ",
				read_optional_i64,
				i64(50),
			) or_return
			accessed, ok := oldest.?
			if !ok {
				return false, nil
			}

			resource_changes := offline_database_execute(
				self,
				"DELETE FROM resources " +
				"WHERE id IN ( " +
				"SELECT id FROM resources " +
				"LEFT JOIN region_resources " +
				"ON resource_id = resources.id " +
				"WHERE resource_id IS NULL " +
				"AND accessed <= ?1 " +
				") ",
				accessed,
			) or_return

			tile_changes := offline_database_execute(
				self,
				"DELETE FROM tiles " +
				"WHERE id IN ( " +
				"SELECT id FROM tiles " +
				"LEFT JOIN region_tiles " +
				"ON tile_id = tiles.id " +
				"WHERE tile_id IS NULL " +
				"AND accessed <= ?1 " +
				") ",
				accessed,
			) or_return

			if resource_changes == 0 && tile_changes == 0 {
				return false, nil
			}
			released := database_size_change_stats_bytes_released(stats, self) or_return
			if released >= needed {
				return true, nil
			}
		}
	}

	// The size of the ambient cache's rows, which it reads once and then
	// keeps up to date.
	@(private)
	offline_database_ambient_cache_size :: proc(self: ^Offline_Database) -> (size: u64, err: Database_Error) {
		if tracked, ok := self.current_ambient_cache_size.?; ok {
			return tracked, nil
		}
		offline_database_ensure_size_indexes(self) or_return
		sum, _ := offline_database_query_row(self, AMBIENT_CACHE_SIZE_SQL, read_optional_i64) or_return
		size = u64(sum.? or_else 0)
		self.current_ambient_cache_size = size
		return size, nil
	}

	@(private)
	offline_database_set_maximum_ambient_cache_size :: proc(self: ^Offline_Database, size: u64) -> Database_Error {
		set_maximum :: proc(self: ^Offline_Database, size: u64) -> Database_Error {
			// The ambient cache is a subset of the database's in-use pages; if
			// the whole database already fits under `size`, no eviction is
			// needed and computing the ambient size can wait until a write.
			if self.current_ambient_cache_size == nil && size > 0 {
				used := database_size_change_stats_used_bytes(self) or_return
				if used <= size {
					self.maximum_ambient_cache_size = size
					return nil
				}
			}
			current := offline_database_ambient_cache_size(self) or_return
			self.maximum_ambient_cache_size = size
			if current > size {
				stats := database_size_change_stats_make(self) or_return
				_ = offline_database_evict(self, nil, &stats) or_return
				if self.autopack {
					offline_database_vacuum(self) or_return
				}
				offline_database_update_ambient_cache_size(self, &stats) or_return
			}
			return nil
		}

		// Eviction uses the stored timestamps if this fails.
		offline_database_flush_accessed(self)
		previous_maximum_ambient_cache_size := self.maximum_ambient_cache_size

		err := set_maximum(self, size)
		if err != nil {
			self.maximum_ambient_cache_size = previous_maximum_ambient_cache_size
		}
		return offline_database_report(self, err, "set maximum ambient cache size")
	}

	@(private)
	offline_database_update_ambient_cache_size :: proc(
		self: ^Offline_Database,
		stats: ^Database_Size_Change_Stats,
	) -> Database_Error {
		current, ok := self.current_ambient_cache_size.?
		assert(ok)
		if !ok {
			return nil
		}
		diff := database_size_change_stats_diff(stats, self) or_return
		if diff >= 0 {
			self.current_ambient_cache_size = intrinsics.saturating_add(current, u64(diff))
		} else {
			// Wraps: the magnitude of `diff`, min(i64) included.
			self.current_ambient_cache_size = intrinsics.saturating_sub(current, 0 - u64(diff))
		}
		return nil
	}

	// The response, its stored size, and its row id.
	@(private = "file")
	Read_Response_Result :: struct {
		response: Response, // Owned.
		size:     u64,
		row_id:   i64,
	}

	// Reads the row's one column, which may be NULL.
	@(private = "file")
	read_optional_i64 :: proc(
		row: ^rusqlite.Row,
		allocator: runtime.Allocator,
	) -> (
		value: Maybe(i64),
		err: Database_Error,
	) {
		return offline_database_row_get(row, Maybe(i64), 0, allocator)
	}

	// Reads `etag, modified, data, compressed, id`, then the caching columns:
	// the response, its stored size, and its row id. Returns memory from
	// `allocator`; free the response with `response_destroy`.
	@(private = "file")
	read_response :: proc(
		row: ^rusqlite.Row,
		allocator: runtime.Allocator,
	) -> (
		result: Read_Response_Result,
		err: Database_Error,
	) {
		size := u64(0)
		response := Response {
			allocator = allocator,
		}
		defer response_destroy(&response)
		value, value_err := rusqlite.row_get_ref(row, 2)
		database_error_from_error(value_err) or_return
		stored, stored_err := rusqlite.value_ref_as_bytes_or_null(value)
		database_error_from_from_sql_error(stored_err) or_return
		compressed := offline_database_row_get(row, bool, 3) or_return
		if data, has_data := stored.?; has_data {
			size = u64(len(data))
			body: [dynamic]u8
			if compressed {
				message: Maybe(string)
				body, message = decompress(data, allocator)
				if text, failed := message.?; failed {
					return {}, Database_Error_Failed(text)
				}
			} else {
				body = slice.clone_to_dynamic(data, allocator)
			}
			response.body = Response_Body_Data(mln_wire.shared_bytes_create(body, allocator))
		} else if compressed {
			response.body = Response_Body_Absent_Tile{}
		} else {
			response.body = Response_Body_No_Content{}
		}
		response.etag = offline_database_row_get(row, Maybe(string), 0, allocator) or_return
		modified := offline_database_row_get(row, Maybe(i64), 1) or_return
		if secs, ok := modified.?; ok {
			response.modified = Timestamp(secs)
		}
		response.caching = read_caching(row, 5) or_return
		id := offline_database_row_get(row, i64, 4) or_return
		result = {response, size, id}
		response = {}
		return result, nil
	}
}
