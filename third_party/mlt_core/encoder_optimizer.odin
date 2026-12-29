package mln_third_party_mlt_core

// Encoding a whole layer: the sort and tessellation trials, the facts they
// share, and the pool of codec scratch buffers.

import "base:runtime"
import "core:slice"
import "core:strings"
import "mln:support"

// Encode and serialize the layer directly into `enc`, without creating any
// intermediate representation.
//
// This is the hot path inside `tile_layer_encode`: each sort-strategy
// trial calls this proc on its own fresh `Encoder`, and only the
// `Encoder` with the smallest `encoder_total_len` is kept.
//
// Takes ownership of `self` and `enc`, and frees both when it fails. Returns
// `enc`; free it with `encoder_destroy`.
@(private)
staged_layer_encode_into :: proc(self: Staged_Layer, enc: Encoder, codecs: ^Codecs) -> (out: Encoder, err: Mlt_Error) {
	if self.name == "" {
		self, enc := self, enc
		staged_layer_destroy(&self)
		encoder_destroy(&enc)
		return {}, Mlt_Error_Missing_Layer_Name{}
	}
	return encode_into01(self, enc, codecs)
}

// Scratch capacity above which a `Codecs` is dropped instead of kept for the next layer.
@(private)
POOLED_CODECS_MAX_BYTES :: 16 << 20

@(private = "file", thread_local)
thread_codecs: struct {
	codecs:     Maybe(Codecs), // Owned.
	// Whether the pool frees its codecs when this thread ends.
	registered: bool,
}

// The calling thread's pooled `Codecs`, nil while one is borrowed. Their memory
// is from `support.process_allocator()`; the first use on a thread registers
// `codecs_pool_destroy`, which frees them when the thread ends.
@(private)
codecs_pool :: proc() -> ^Maybe(Codecs) {
	if !thread_codecs.registered {
		thread_codecs.registered = true
		support.thread_destructor_register({run = codecs_pool_destroy})
	}
	return &thread_codecs.codecs
}

// Frees the pooled codecs of a thread that ends, and clears the registration.
@(private = "file")
codecs_pool_destroy :: proc(data: rawptr) {
	if codecs, ok := &thread_codecs.codecs.?; ok {
		codecs_destroy(codecs)
	}
	thread_codecs = {}
}

// A `Codecs` borrowed from this thread's pool, which keeps scratch buffers warm between layers.
//
// `pooled_codecs_get` gives the codecs. Return it to the pool with
// `pooled_codecs_destroy`, on the thread that took it.
@(private)
Pooled_Codecs :: struct {
	codecs: Maybe(Codecs), // Owned; nil once destroyed.
}

// This thread's pooled codecs, or new ones from `support.process_allocator()`
// while the pool is empty.
@(private, require_results)
pooled_codecs_take :: proc() -> Pooled_Codecs {
	pool := codecs_pool()
	if codecs, ok := pool.?; ok {
		pool^ = nil
		return Pooled_Codecs{codecs}
	}
	return Pooled_Codecs{codecs_default(support.process_allocator())}
}

// The codecs. Borrowed: valid until `self` is destroyed.
//
// Panics after `pooled_codecs_destroy`.
@(private, require_results)
pooled_codecs_get :: proc(self: ^Pooled_Codecs) -> ^Codecs {
	codecs, ok := &self.codecs.?
	assert(ok, "codecs are only taken on drop")
	return codecs
}

// Returns the codecs to this thread's pool, or frees them when they hold more
// than `POOLED_CODECS_MAX_BYTES`.
@(private)
pooled_codecs_destroy :: proc(self: ^Pooled_Codecs) {
	codecs, ok := self.codecs.?
	if !ok {
		return
	}
	self.codecs = nil
	if codecs_scratch_bytes(&codecs) > POOLED_CODECS_MAX_BYTES {
		codecs_destroy(&codecs)
		return
	}
	pool := codecs_pool()
	if old, pooled := &pool.?; pooled {
		codecs_destroy(old)
	}
	pool^ = codecs
}

// Seed the encoder's curve-derived caches so the Hilbert/Morton dictionary
// builders skip their min/max scan. `morton_make` returns an error when bits > 16 or the shift passes `max(i32)`;
// `dict_may_be_beneficial` reads `morton_cache == nil` and falls back to
// a plain-only path in that case.
@(private = "file")
seed_curve_caches :: proc(enc: ^Encoder, curve_params_: Curve_Params) {
	enc.hilbert_cache = curve_params_
	if morton, err := morton_make(curve_params_.bits, curve_params_.shift); err == nil {
		enc.morton_cache = morton
	} else {
		enc.morton_cache = nil
	}
}

// Encode a `Tile_Layer` to bytes, automatically optimizing all encoding choices.
//
// This is the primary encoding entry point. It:
// 1. Determines which sort strategies to try based on `cfg`
// 2. Tries each sort strategy, encoding and measuring the output size
// 3. Returns the smallest encoding as a complete layer record (including tag and length prefix)
//
// All encoding choices - sort order, per-stream integer encodings, string compression,
// vertex buffer layout - are selected automatically to minimize output size.
//
// Returns memory from `allocator`; free it with `delete`.
tile_layer_encode :: proc(
	self: ^Tile_Layer,
	cfg: Encoder_Config,
	allocator := context.allocator,
) -> (
	record: [dynamic]u8,
	err: Mlt_Error,
) {
	return encode_layer(self, cfg, allocator)
}

// Encode the layer `source` provides, as `tile_layer_encode` describes.
//
// Returns memory from `allocator`; free it with `delete`.
@(private)
encode_layer :: proc(
	source: ^$S,
	cfg: Encoder_Config,
	allocator := context.allocator,
) -> (
	record: [dynamic]u8,
	err: Mlt_Error,
) {
	if source.name == "" {
		return nil, Mlt_Error_Missing_Layer_Name{}
	}
	feature_count := layer_source_feature_count(source)
	if feature_count == 0 {
		return make([dynamic]u8, allocator), nil
	}

	// Bounds are order-invariant, so this scan is shared across every
	// sort trial and the encoder's Hilbert/Morton dictionary builders.
	params := curve_params(source)
	// `encoder_preserve_results` clears caches only on the moved-out
	// archive, so a single seeding here serves every trial that reuses
	// `enc`.
	enc := encoder_make(cfg, allocator)
	defer encoder_destroy(&enc)
	seed_curve_caches(&enc, params)
	codecs := pooled_codecs_take()
	defer pooled_codecs_destroy(&codecs)

	if trials, ok := trials_of(source, cfg, allocator) or_return; ok {
		taken := enc
		enc = {}
		return trials_encode(trials, source, cfg, params, taken, pooled_codecs_get(&codecs))
	}
	// One pass in the stored order, without triangles or shared dictionaries.
	stats := analyze(source, allocator) or_return
	defer layer_stats_destroy(&stats)
	order := Order(Order_Stored(feature_count))
	layer := stage_layer(source, &order, &stats, stage_options_make(cfg), allocator) or_return
	taken := enc
	enc = {}
	out := staged_layer_encode_into(layer, taken, pooled_codecs_get(&codecs)) or_return
	return encoder_into_layer_bytes(out)
}

// The stagings of a layer that a config asks to try beyond the single pass.
//
// Free with `trials_destroy`.
@(private = "file")
Trials :: struct {
	sort_by:       [dynamic]Sort_Strategy, // Owned.
	tessellations: []bool, // Borrowed: a static table's.
	// The client and network that rank trials storing different triangles.
	client:        Trials_Client,
	stats:         Layer_Stats, // Owned.
	earcut:        Earcut,
}

@(private = "file")
Trials_Client :: struct {
	client:  Client,
	network: Network,
}

// The trials `cfg` asks for, or `ok = false` when it asks for nothing but the single pass.
//
// Returns memory from `allocator`; free it with `trials_destroy`.
@(private = "file")
trials_of :: proc(
	source: ^$S,
	cfg: Encoder_Config,
	allocator := context.allocator,
) -> (
	trials: Trials,
	ok: bool,
	err: Mlt_Error,
) {
	@(static, rodata)
	OFF := [1]bool{false}
	@(static, rodata)
	ON := [1]bool{true}
	@(static, rodata)
	BOTH := [2]bool{false, true}

	sort_by := make([dynamic]Sort_Strategy, allocator)
	defer if err != nil {
		delete(sort_by)
	}
	append(&sort_by, Sort_Strategy.Unsorted)
	if cfg.attempt_spatial_morton_sort {
		append(&sort_by, Sort_Strategy.Spatial_Morton)
	}
	if cfg.attempt_spatial_hilbert_sort {
		append(&sort_by, Sort_Strategy.Spatial_Hilbert)
	}
	if cfg.attempt_chain_sort {
		append(&sort_by, Sort_Strategy.Chain)
	}
	// A stable sort of ascending (or absent) IDs is the source order.
	feature_count := layer_source_feature_count(source)
	if cfg.attempt_id_sort {
		ascending := true
		for f in 1 ..< feature_count {
			a, a_ok := layer_source_id(source, f - 1).?
			b, b_ok := layer_source_id(source, f).?
			// An absent ID sorts below every other.
			if a_ok && (!b_ok || a > b) {
				ascending = false
				break
			}
		}
		if !ascending {
			append(&sort_by, Sort_Strategy.Id)
		}
	}

	earcut := earcut_of(source)
	// Trials that store the same triangles differ only in bytes, so any client and network rank them alike.
	client := Trials_Client{.Native, .Offline}
	tessellations: []bool
	switch tessellation in cfg.tessellation {
	case Tessellation_Always:
		tessellations = ON[:]
	case Tessellation_Off:
		tessellations = OFF[:]
	case Tessellation_Auto:
		// FIXME: GL JS ignores stored triangles.
		// Remove the GL JS pattern once it reads them.
		// A layer without polygons has no triangles to store.
		if tessellation.client == .Gl_Js || earcut_is_empty(earcut) {
			tessellations = OFF[:]
		} else {
			tessellations = BOTH[:]
			client = Trials_Client{tessellation.client, tessellation.network}
		}
	}
	if len(sort_by) == 1 &&
	   len(tessellations) == 1 &&
	   !tessellations[0] &&
	   !cfg.allow_shared_dict &&
	   !cfg.vertex_sort {
		delete(sort_by)
		return
	}
	stats := analyze(source, allocator) or_return
	if cfg.allow_shared_dict {
		group_string_properties(source, stats.properties[:], allocator)
	}
	return Trials{sort_by = sort_by, tessellations = tessellations, client = client, stats = stats, earcut = earcut},
		true,
		nil
}

// Encode every trial into `enc` and keep the cheapest.
//
// Takes ownership of `self` and `enc`. Returns memory from `enc`'s
// allocator; free it with `delete`.
@(private = "file")
trials_encode :: proc(
	self: Trials,
	source: ^$S,
	cfg: Encoder_Config,
	curve_params_: Curve_Params,
	enc: Encoder,
	codecs: ^Codecs,
) -> (
	record: [dynamic]u8,
	err: Mlt_Error,
) {
	stage :: proc(
		trials: ^Trials,
		source: ^$S,
		cfg: Encoder_Config,
		curve_params_: Curve_Params,
		strategy: Sort_Strategy,
		tessellate: bool,
		allocator: runtime.Allocator,
	) -> (
		Staged_Layer,
		Mlt_Error,
	) {
		vertex_sort := cfg.vertex_sort
		order := sort_order(source, strategy, curve_params_, vertex_sort, allocator)
		defer order_destroy(&order)
		options := stage_options_make(cfg)
		options.tessellate = tessellate
		options.vertex_sort = vertex_sort
		return stage_layer(source, &order, &trials.stats, options, allocator)
	}

	self := self
	defer trials_destroy(&self)
	enc := enc
	defer encoder_destroy(&enc)
	allocator := enc.allocator
	if len(self.sort_by) == 1 && len(self.tessellations) == 1 {
		layer := stage(&self, source, cfg, curve_params_, self.sort_by[0], self.tessellations[0], allocator) or_return
		taken := enc
		enc = {}
		out := staged_layer_encode_into(layer, taken, codecs) or_return
		return encoder_into_layer_bytes(out)
	}
	client := client_cost_make(self.client.client, self.client.network, cfg)
	best: Maybe(Best)
	defer if b, ok := &best.?; ok {
		best_destroy(b)
	}
	for strategy in self.sort_by {
		// Triangles add about the same bytes in every order, so the source order alone decides on them.
		tessellations := self.tessellations
		one: [1]bool
		if b, ok := &best.?; ok {
			one[0] = b.tessellated
			tessellations = one[:]
		}
		for tessellate in tessellations {
			layer := stage(&self, source, cfg, curve_params_, strategy, tessellate, allocator) or_return
			price :=
				client_cost_price(client, &layer.geometry) if tessellate else client_cost_price(client, &self.earcut)
			// Even at the size of the layer without them, triangles that spare no client CPU would lose.
			if b, ok := &best.?;
			   ok &&
			   tessellate != b.tessellated &&
			   cost_cmp(price_at(price, encoder_total_len(&b.enc)), b.cost) != .Less {
				staged_layer_destroy(&layer)
				continue
			}
			taken := enc
			enc = {}
			enc = staged_layer_encode_into(layer, taken, codecs) or_return
			cost := price_at(price, encoder_total_len(&enc))
			b, ok := &best.?
			if !ok || cost_cmp(cost, b.cost) == .Less {
				if ok {
					best_destroy(b)
				}
				best = Best {
					cost        = cost,
					tessellated = tessellate,
					enc         = encoder_preserve_results(&enc),
				}
			} else {
				// Drop the losing trial's bytes, or the next trial would append to them and overcount its total_len.
				encoder_clear_results(&enc)
			}
		}
	}
	b, ok := best.?
	assert(ok, "the source order is always tried")
	best = nil
	return encoder_into_layer_bytes(b.enc)
}

// Frees the strategies and the statistics.
@(private = "file")
trials_destroy :: proc(self: ^Trials) {
	delete(self.sort_by)
	layer_stats_destroy(&self.stats)
	self^ = {}
}

// The cheapest trial so far.
//
// Free with `best_destroy`.
@(private = "file")
Best :: struct {
	cost:        Cost,
	tessellated: bool,
	// The encoder holding the trial's bytes.
	enc:         Encoder, // Owned.
}

// Frees the encoder.
@(private = "file")
best_destroy :: proc(self: ^Best) {
	encoder_destroy(&self.enc)
	self^ = {}
}

// Row-order-independent presence classification for IDs and properties.
Presence :: union #no_nil {
	// No feature has a value for this logical column.
	Presence_All_Null,
	// Every feature has a value for this logical column.
	Presence_All_Present,
	// Some, but not all, features have a value for this logical column.
	Presence_Mixed,
	// Mixed presence with the same per-feature mask as the earlier property
	// column at this index.
	//
	// Only tells the stager the column is nullable, same as `Presence_Mixed`. Which
	// columns actually end up sharing one presence bitfield is decided per wire
	// format at write time, from the staged masks.
	int,
}

Presence_All_Null :: struct {}
Presence_All_Present :: struct {}
Presence_Mixed :: struct {}

// The presence of an earlier property column, a `bool` for each feature, and
// the column's index.
@(private)
Presence_From_Bits_Existing :: struct {
	bits:   [dynamic]bool, // Owned.
	column: int,
}

// Create presence value
@(private, require_results)
presence_from_bits :: proc(mask: []bool, existing: []Presence_From_Bits_Existing) -> Presence {
	any_, all_ := false, true
	for bit in mask {
		any_ |= bit
		all_ &= bit
	}
	if !any_ {
		return Presence_All_Null{}
	}
	if all_ {
		return Presence_All_Present{}
	}
	for e in existing {
		if slice.equal(e.bits[:], mask) {
			return e.column
		}
	}
	return Presence_Mixed{}
}

// How a property participates in a shared dictionary group.
//
// Free an owner's prefix with `shared_dict_role_destroy`.
Shared_Dict_Role :: union #no_nil {
	// The property is encoded as a standalone column.
	Shared_Dict_Role_None,
	// The property is the first column in this group and emits the shared
	// dictionary with this prefix.
	string, // Owned.
	// The property is emitted by the group owner at this property index.
	int,
}

Shared_Dict_Role_None :: struct {}

// Frees an owner's prefix, which came from `allocator`.
shared_dict_role_destroy :: proc(self: ^Shared_Dict_Role, allocator := context.allocator) {
	if prefix, ok := self.(string); ok {
		delete(prefix, allocator)
	}
	self^ = Shared_Dict_Role_None{}
}

// Row-order-independent facts for a single property column.
Property_Stats :: struct {
	presence: Presence,
	stats:    Property_Typed_Stats,
}

// Row-order-independent layer facts computed once before sort trials.
//
// Owns its properties, whose strings are from `allocator`; free it with
// `layer_stats_destroy`.
Layer_Stats :: struct {
	id:         Maybe(Property_Stats),
	properties: [dynamic]Property_Stats, // Owned.
	allocator:  runtime.Allocator,
}

// Frees every column's statistics.
layer_stats_destroy :: proc(self: ^Layer_Stats) {
	if id, ok := &self.id.?; ok {
		property_typed_stats_destroy(&id.stats, self.allocator)
	}
	for &prop in self.properties {
		property_typed_stats_destroy(&prop.stats, self.allocator)
	}
	delete(self.properties)
	self^ = {}
}

// Row-order-independent value statistics for a property column.
//
// Free a string column's role with `property_typed_stats_destroy`.
Property_Typed_Stats :: union #no_nil {
	// No present values.
	Property_Typed_Stats_None,
	Property_Typed_Stats_Bool,
	Property_Typed_Stats_Signed,
	Property_Typed_Stats_Unsigned,
	Property_Typed_Stats_F32,
	Property_Typed_Stats_F64,
	Property_Typed_Stats_String,
}

Property_Typed_Stats_None :: struct {}
Property_Typed_Stats_Bool :: struct {}
Property_Typed_Stats_Signed :: struct {
	min: i64,
	max: i64,
}
Property_Typed_Stats_Unsigned :: struct {
	min: u64,
	max: u64,
}
Property_Typed_Stats_F32 :: struct {}
Property_Typed_Stats_F64 :: struct {}
Property_Typed_Stats_String :: struct {
	shared_dict: Shared_Dict_Role, // Owned.
}

// Frees a string column's role, whose prefix came from `allocator`.
property_typed_stats_destroy :: proc(self: ^Property_Typed_Stats, allocator := context.allocator) {
	if column, ok := &self.(Property_Typed_Stats_String); ok {
		shared_dict_role_destroy(&column.shared_dict, allocator)
	}
	self^ = Property_Typed_Stats_None{}
}

@(require_results)
property_typed_stats_values_fit_u32 :: proc(self: ^Property_Typed_Stats) -> bool {
	#partial switch s in self {
	case Property_Typed_Stats_Signed:
		return s.min >= 0 && s.max <= i64(max(u32))
	case Property_Typed_Stats_Unsigned:
		return s.max <= u64(max(u32))
	}
	return false
}

// Returns `true` if every value fits in an `i32`.
// Unlike `property_typed_stats_values_fit_u32` this admits negative values.
@(require_results)
property_typed_stats_values_fit_i32 :: proc(self: ^Property_Typed_Stats) -> bool {
	#partial switch s in self {
	case Property_Typed_Stats_Signed:
		return s.min >= i64(min(i32)) && s.max <= i64(max(i32))
	case Property_Typed_Stats_Unsigned:
		return s.max <= u64(max(i32))
	}
	return false
}

// The column's role, `Shared_Dict_Role_None` for one that holds no strings.
//
// Borrowed: an owner's prefix is valid until `self` is changed or freed.
@(require_results)
property_typed_stats_shared_dict :: proc(self: ^Property_Typed_Stats) -> Shared_Dict_Role {
	if s, ok := self.(Property_Typed_Stats_String); ok {
		return s.shared_dict
	}
	return Shared_Dict_Role_None{}
}

// Takes ownership of `role`. Its prefix, and the one of the role it replaces,
// come from `allocator`.
@(private)
property_typed_stats_set_shared_dict :: proc(
	self: ^Property_Typed_Stats,
	role: Shared_Dict_Role,
	allocator := context.allocator,
) {
	if s, ok := &self.(Property_Typed_Stats_String); ok {
		shared_dict_role_destroy(&s.shared_dict, allocator)
		s.shared_dict = role
	} else {
		// Only a string column can take part in a shared dictionary.
		_, none := role.(Shared_Dict_Role_None)
		assert(none)
	}
}

// Widens the statistics by one present value of column `column_idx`, which
// must be of the kind the column's earlier ones are.
@(private)
property_typed_stats_push :: proc(
	self: ^Property_Typed_Stats,
	prop: Prop_Value_Ref,
	column_idx: int,
	property_name: string,
) -> Mlt_Error {
	switch v in prop {
	case bool:
		return property_typed_stats_merge_same_kind(self, Property_Typed_Stats_Bool{}, column_idx, property_name)
	case i8:
		return property_typed_stats_merge_signed(self, i64(v), column_idx, property_name)
	case u8:
		return property_typed_stats_merge_unsigned(self, u64(v), column_idx, property_name)
	case i32:
		return property_typed_stats_merge_signed(self, i64(v), column_idx, property_name)
	case u32:
		return property_typed_stats_merge_unsigned(self, u64(v), column_idx, property_name)
	case i64:
		return property_typed_stats_merge_signed(self, v, column_idx, property_name)
	case u64:
		return property_typed_stats_merge_unsigned(self, v, column_idx, property_name)
	case f32:
		return property_typed_stats_merge_same_kind(self, Property_Typed_Stats_F32{}, column_idx, property_name)
	case f64:
		return property_typed_stats_merge_same_kind(self, Property_Typed_Stats_F64{}, column_idx, property_name)
	case string:
		return property_typed_stats_merge_string(self, column_idx, property_name)
	}
	return nil
}

@(private = "file")
property_typed_stats_merge_signed :: proc(
	self: ^Property_Typed_Stats,
	value: i64,
	column_idx: int,
	property_name: string,
) -> Mlt_Error {
	switch &s in self {
	case Property_Typed_Stats_None:
		self^ = Property_Typed_Stats_Signed {
			min = value,
			max = value,
		}
	case Property_Typed_Stats_Signed:
		s.min = min(s.min, value)
		s.max = max(s.max, value)
	case Property_Typed_Stats_Bool,
	     Property_Typed_Stats_Unsigned,
	     Property_Typed_Stats_F32,
	     Property_Typed_Stats_F64,
	     Property_Typed_Stats_String:
		return mixed_prop_err(column_idx, property_name)
	}
	return nil
}

@(private = "file")
property_typed_stats_merge_unsigned :: proc(
	self: ^Property_Typed_Stats,
	value: u64,
	column_idx: int,
	property_name: string,
) -> Mlt_Error {
	switch &s in self {
	case Property_Typed_Stats_None:
		self^ = Property_Typed_Stats_Unsigned {
			min = value,
			max = value,
		}
	case Property_Typed_Stats_Unsigned:
		s.min = min(s.min, value)
		s.max = max(s.max, value)
	case Property_Typed_Stats_Bool,
	     Property_Typed_Stats_Signed,
	     Property_Typed_Stats_F32,
	     Property_Typed_Stats_F64,
	     Property_Typed_Stats_String:
		return mixed_prop_err(column_idx, property_name)
	}
	return nil
}

@(private = "file")
property_typed_stats_merge_string :: proc(
	self: ^Property_Typed_Stats,
	column_idx: int,
	property_name: string,
) -> Mlt_Error {
	switch _ in self {
	case Property_Typed_Stats_None:
		self^ = Property_Typed_Stats_String {
			shared_dict = Shared_Dict_Role_None{},
		}
	case Property_Typed_Stats_String:
	case Property_Typed_Stats_Bool,
	     Property_Typed_Stats_Signed,
	     Property_Typed_Stats_Unsigned,
	     Property_Typed_Stats_F32,
	     Property_Typed_Stats_F64:
		return mixed_prop_err(column_idx, property_name)
	}
	return nil
}

@(private = "file")
property_typed_stats_merge_same_kind :: proc(
	self: ^Property_Typed_Stats,
	kind: Property_Typed_Stats,
	column_idx: int,
	property_name: string,
) -> Mlt_Error {
	if _, empty := self.(Property_Typed_Stats_None); empty {
		self^ = kind
		return nil
	}
	return nil if self^ == kind else mixed_prop_err(column_idx, property_name)
}

// Only tests call it.
when ODIN_TEST {
	// Analyze a `Tile_Layer` and return reusable ID/property facts for the optimizer.
	//
	// Returns memory from `allocator`; free it with `layer_stats_destroy`.
	@(private)
	tile_layer_analyze :: proc(
		self: ^Tile_Layer,
		allow_shared_dict: bool,
		allocator := context.allocator,
	) -> (
		stats: Layer_Stats,
		err: Mlt_Error,
	) {
		stats = analyze(self, allocator) or_return
		if allow_shared_dict {
			group_string_properties(self, stats.properties[:], allocator)
		}
		return stats, nil
	}
}

// Analyze the layer `source` provides and return reusable ID/property facts for the optimizer.
//
// Returns memory from `allocator`; free it with `layer_stats_destroy`.
@(private)
analyze :: proc(source: ^$S, allocator := context.allocator) -> (stats: Layer_Stats, err: Mlt_Error) {
	property_bits := make([dynamic]Presence_From_Bits_Existing, 0, layer_source_property_count(source), allocator)
	defer {
		for e in property_bits {
			delete(e.bits)
		}
		delete(property_bits)
	}
	properties := analyze_properties(source, &property_bits, allocator) or_return
	id := analyze_ids(source, property_bits[:], allocator)
	return Layer_Stats{id = id, properties = properties, allocator = allocator}, nil
}

@(private = "file")
analyze_ids :: proc(
	source: ^$S,
	property_bits: []Presence_From_Bits_Existing,
	allocator := context.allocator,
) -> Maybe(Property_Stats) {
	min_, max_ := max(u64), u64(0)
	bits := make([dynamic]bool, 0, layer_source_feature_count(source), allocator)
	defer delete(bits)
	for feature in 0 ..< layer_source_feature_count(source) {
		id, ok := layer_source_id(source, feature).?
		append(&bits, ok)
		if ok {
			min_ = min(min_, id)
			max_ = max(max_, id)
		}
	}
	presence := presence_from_bits(bits[:], property_bits)
	if _, all_null := presence.(Presence_All_Null); all_null {
		return nil
	}
	return Property_Stats{presence = presence, stats = Property_Typed_Stats_Unsigned{min = min_, max = max_}}
}

// Returns memory from `allocator`: free each entry's statistics with
// `property_typed_stats_destroy`, then the array with `delete`.
//
// Appends the bits of each column of mixed presence to `property_bits`, from
// its allocator.
@(private = "file")
analyze_properties :: proc(
	source: ^$S,
	property_bits: ^[dynamic]Presence_From_Bits_Existing,
	allocator := context.allocator,
) -> (
	properties: [dynamic]Property_Stats,
	err: Mlt_Error,
) {
	kinds := layer_source_property_kinds(source)
	properties = make([dynamic]Property_Stats, 0, layer_source_property_count(source), allocator)
	for col_idx in 0 ..< layer_source_property_count(source) {
		name := layer_source_property_name(source, col_idx)
		stats: Property_Typed_Stats
		bits := make([dynamic]bool, 0, layer_source_feature_count(source), property_bits.allocator)
		for feature in 0 ..< layer_source_feature_count(source) {
			prop, ok := layer_source_property(source, feature, col_idx)
			append(&bits, ok)
			if !ok {
				continue
			}
			if col_idx >= len(kinds) || prop_value_ref_kind(prop) != kinds[col_idx] {
				err = mixed_prop_err(col_idx, name)
			} else {
				err = property_typed_stats_push(&stats, prop, col_idx, name)
			}
			if err != nil {
				delete(bits)
				delete(properties)
				return nil, err
			}
		}

		presence := presence_from_bits(bits[:], property_bits[:])
		if _, mixed := presence.(Presence_Mixed); mixed {
			append(property_bits, Presence_From_Bits_Existing{bits, col_idx})
		} else {
			delete(bits)
		}
		append(&properties, Property_Stats{presence = presence, stats = stats})
	}
	return properties, nil
}

// The error's name is copied into temp memory.
@(private = "file", require_results)
mixed_prop_err :: proc(column_idx: int, property_name: string) -> Mlt_Error {
	return Mlt_Error_Mixed_Property_Types{column_idx, strings.clone(property_name, context.temp_allocator)}
}
