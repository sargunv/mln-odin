package mln_third_party_mlt_core

// Column model and layer header fields specific to tag `0x02` (v2) layers.

// A tag `0x02` layer: the `Layer01` that its geometry, ids and properties parse into.
//
// Its nested and m-value columns are parsed and checked, but left out of the layer.
Layer02 :: struct {
	layer: Layer01, // Owned.
}

// A `Layer02` whose columns are all decoded.
Parsed_Layer02 :: struct {
	layer: Parsed_Layer01, // Owned.
}

// Data type of a v2 column, the low nibble of the column type byte.
//
// Unlike v1's `Column_Type` there are no optional variants - nullability lives in the high
// nibble, see `Presence02` - and geometry is not a column (the layer's geometry section
// precedes the counted columns). A string column spends one code, its layout living in the
// extension bits of its leading stream's encoding byte, see `Str_Layout`.
@(private)
Data_Type02 :: enum u8 {
	Id      = 0x00,
	Long_Id = 0x01,
	Bool    = 0x02,
	I8      = 0x03,
	U8      = 0x04,
	I32     = 0x05,
	U32     = 0x06,
	I64     = 0x07,
	U64     = 0x08,
	F32     = 0x09,
	F64     = 0x0A,
	Str     = 0x0B,
	Struct  = 0x0C,
	List    = 0x0D,
	Map     = 0x0E,
}

// The data type nibble of a shared dictionary column, the one value no `Data_Type02` takes.
@(private)
SHARED_DICT02 :: u8(0x0F)

// Whether this is a feature id, which has no name of its own and belongs to a feature
// rather than being one of its values.
@(private, require_results)
data_type02_is_id :: proc(self: Data_Type02) -> bool {
	return self == .Id || self == .Long_Id
}

// Whether this holds other nodes rather than values.
@(private, require_results)
data_type02_is_interior :: proc(self: Data_Type02) -> bool {
	return self == .Struct || self == .List || self == .Map
}

// Mask of the column type byte holding the presence nibble.
@(private = "file")
PRESENCE_MASK :: u8(0b1111_0000)

// Mask of the column type byte holding the `Data_Type02`.
@(private)
DATA_TYPE_MASK :: u8(0b0000_1111)

// How a shared dictionary stores its corpus, the high nibble of its column type byte.
//
// Such a column has no values of its own, so the nibble that names `Presence02` elsewhere
// names the corpus encoding here.
@(private)
Shared_Dict_Kind :: enum u8 {
	// Two streams: the entry lengths, then the entries.
	Plain = 0b0000_0000,
	// Four streams: the entry lengths, the symbol lengths, the symbol table, then the corpus.
	Fsst  = 0b0001_0000,
}

@(private)
shared_dict_kind_parse :: proc(value: u8) -> (kind: Shared_Dict_Kind, err: Mlt_Error) {
	nibble := value & PRESENCE_MASK
	if nibble > u8(max(Shared_Dict_Kind)) {
		return {}, Mlt_Error_Parsing_Column_Type(value)
	}
	return Shared_Dict_Kind(nibble), nil
}

// Where a column's presence bits live, the high nibble of the column type byte.
//
// Nibble `0` says there are none; `1`-`2` name a `Presence_Coding` the column carries itself;
// `3` is reserved; `4`-`10` point at one of the layer's shared bitfields; `11`-`15` are reserved.
@(private)
Presence02 :: union #no_nil {
	// Every feature has a value and nothing is stored.
	Presence02_All_Present,
	// The column carries its own presence bits, in this coding, after its name.
	Presence_Coding,
	// The index of the layer's shared bitfield that the column reads, so columns that are
	// null on the same features store one bitfield between them.
	Presence02_Shared,
}

@(private)
Presence02_All_Present :: struct {}

@(private)
Presence02_Shared :: distinct u8

// Nibble of the first shared bitfield; the next ones count up from it.
@(private = "file")
SHARED_BASE :: 4

// The v2 column type byte: `Presence02` in bits 7-4, `Data_Type02` in bits 3-0.
@(private)
Column_Type02 :: struct {
	presence: Presence02,
	data:     Data_Type02,
}

// Split a wire byte into its two fields, rejecting reserved bit patterns, among them a
// reference past the last of the layer's `shared_count` bitfields.
@(private)
column_type02_parse :: proc(value: u8, shared_count: int) -> (column_type: Column_Type02, err: Mlt_Error) {
	invalid := Mlt_Error_Parsing_Column_Type(value)
	data := value & DATA_TYPE_MASK
	if data == SHARED_DICT02 {
		return {}, invalid
	}
	presence: Presence02
	switch nibble := int(value >> 4); {
	case nibble == 0:
		presence = Presence02_All_Present{}
	case nibble == 1:
		presence = Presence_Coding.Bitmap
	case nibble == 2:
		presence = Presence_Coding.Byte_Rle
	case nibble >= SHARED_BASE && nibble - SHARED_BASE < shared_count:
		presence = Presence02_Shared(nibble - SHARED_BASE)
	case:
		return {}, invalid
	}
	return {presence = presence, data = Data_Type02(data)}, nil
}

// The type byte every node below a nested column's root begins with.
@(private)
Node_Type02 :: struct {
	// Whether a presence stream follows the byte and the field name. A node below the root
	// cannot use the layer's bitfields, which run over features.
	has_presence: bool,
	// Never an id.
	data:         Data_Type02,
}

// Read a wire byte, rejecting the nibbles a node cannot hold.
@(private)
node_type02_parse :: proc(value: u8) -> (node_type: Node_Type02, err: Mlt_Error) {
	presence, data := value >> 4, value & DATA_TYPE_MASK
	if presence > 1 || data == SHARED_DICT02 || data_type02_is_id(Data_Type02(data)) {
		return {}, Mlt_Error_Parsing_Column_Type(value)
	}
	return {has_presence = presence == 1, data = Data_Type02(data)}, nil
}

// v2 geometry section layout, the low nibble of the layer layout byte.
//
// Selects which geometry streams are present and in what fixed order, replacing v1's
// stream count and per-stream type bytes. Every layout leads with the types stream, unless
// the layer header names a uniform type.
@(private)
Geo_Layout :: enum u8 {
	// Vertices
	Points                      = 0x00,
	// Vertex data (dict), vertex offsets
	Points_Dict                 = 0x01,
	// Geo lengths, vertices
	Multi_Points                = 0x02,
	// Geo lengths, vertex data (dict), vertex offsets
	Multi_Points_Dict           = 0x03,
	// Part lengths, vertices
	Lines                       = 0x04,
	// Part lengths, vertex data (dict), vertex offsets
	Lines_Dict                  = 0x05,
	// Geo lengths, part lengths, vertices
	Multi_Lines                 = 0x06,
	// Geo lengths, part lengths, vertex data (dict), vertex offsets
	Multi_Lines_Dict            = 0x07,
	// Part lengths, ring lengths, vertices
	Polygons                    = 0x08,
	// Part lengths, ring lengths, vertex data (dict), vertex offsets
	Polygons_Dict               = 0x09,
	// Geo lengths, part lengths, ring lengths, vertices
	Multi_Polygons              = 0x0A,
	// Geo lengths, part lengths, ring lengths, vertex data (dict), vertex offsets
	Multi_Polygons_Dict         = 0x0B,
	// Triangle lengths, tree symbols, tree cycles, vertices
	Tess_Polygons               = 0x0C,
	// Geo lengths, part lengths, ring lengths, triangle lengths, tree symbols, tree cycles, vertices
	Tess_Polygons_With_Outlines = 0x0D,
	// Geo lengths (vertices per feature), triangle lengths, tree symbols, tree cycles,
	// `(x, y, z)` vertices. Every feature is a mesh, which the header byte names.
	Meshes                      = 0x0E,
}

// The names of the layouts, in error messages.
@(private, rodata)
geo_layout_names := [Geo_Layout]string {
	.Points                      = "Points",
	.Points_Dict                 = "PointsDict",
	.Multi_Points                = "MultiPoints",
	.Multi_Points_Dict           = "MultiPointsDict",
	.Lines                       = "Lines",
	.Lines_Dict                  = "LinesDict",
	.Multi_Lines                 = "MultiLines",
	.Multi_Lines_Dict            = "MultiLinesDict",
	.Polygons                    = "Polygons",
	.Polygons_Dict               = "PolygonsDict",
	.Multi_Polygons              = "MultiPolygons",
	.Multi_Polygons_Dict         = "MultiPolygonsDict",
	.Tess_Polygons               = "TessPolygons",
	.Tess_Polygons_With_Outlines = "TessPolygonsWithOutlines",
	.Meshes                      = "Meshes",
}

@(private, require_results)
geo_layout_has_geo_lengths :: proc(self: Geo_Layout) -> bool {
	#partial switch self {
	case .Multi_Points,
	     .Multi_Points_Dict,
	     .Multi_Lines,
	     .Multi_Lines_Dict,
	     .Multi_Polygons,
	     .Multi_Polygons_Dict,
	     .Tess_Polygons_With_Outlines,
	     .Meshes:
		return true
	}
	return false
}

@(private, require_results)
geo_layout_has_part_lengths :: proc(self: Geo_Layout) -> bool {
	#partial switch self {
	case .Lines, .Lines_Dict, .Multi_Lines, .Multi_Lines_Dict:
		return true
	}
	return geo_layout_has_ring_lengths(self)
}

@(private, require_results)
geo_layout_has_ring_lengths :: proc(self: Geo_Layout) -> bool {
	#partial switch self {
	case .Polygons, .Polygons_Dict, .Multi_Polygons, .Multi_Polygons_Dict, .Tess_Polygons_With_Outlines:
		return true
	}
	return false
}

// Whether vertex data is stored as a dictionary + offsets pair.
@(private, require_results)
geo_layout_is_dict :: proc(self: Geo_Layout) -> bool {
	#partial switch self {
	case .Points_Dict, .Multi_Points_Dict, .Lines_Dict, .Multi_Lines_Dict, .Polygons_Dict, .Multi_Polygons_Dict:
		return true
	}
	return false
}

// Whether the triangle length and triangle tree streams are present.
@(private, require_results)
geo_layout_is_tess :: proc(self: Geo_Layout) -> bool {
	return self == .Tess_Polygons || self == .Tess_Polygons_With_Outlines || self == .Meshes
}

// Whether the topology gives every feature's vertex count, which reading m-values back per
// feature needs.
//
// A point layer holds one vertex per feature, so a vertex-scoped column there is a property
// column. A tessellated layer without outlines has no per-feature vertex count at all.
@(private, require_results)
geo_layout_allows_m_values :: proc(self: Geo_Layout) -> bool {
	return self != .Points && self != .Points_Dict && self != .Tess_Polygons
}

// Bit of the layer header byte saying an m-value section ends the body.
@(private = "file")
M_VALUES_BIT :: u8(0b1000_0000)

// The v2 layer header byte: an m-value flag in bit 7, the uniform geometry type in bits 6-4,
// the extent code in bits 3-0.
@(private)
Layer_Header02 :: struct {
	// Whether an m-value section ends the layer body, after the counted columns.
	m_values:     bool,
	// The type every feature has, when the geometry section writes no types stream.
	uniform_type: Maybe(Geometry_Type),
	// A power of two in 64..=2097152.
	extent:       u32,
}

// Split a wire byte into its three fields. Every byte is assigned.
@(private, require_results)
layer_header02_parse :: proc(value: u8) -> Layer_Header02 {
	uniform_type: Maybe(Geometry_Type)
	if code := value >> 4 & 0b111; code != 0 {
		uniform_type = Geometry_Type(code - 1)
	}
	return {
		m_values = value & M_VALUES_BIT != 0,
		uniform_type = uniform_type,
		extent = u32(1) << (u32(value & 0b1111) + 6),
	}
}

// The v2 layer layout byte: the shared coding flag in bit 7, the shared presence bitfield
// count in bits 6-4, `Geo_Layout` in bits 3-0.
@(private)
Layer_Layout :: struct {
	// Whether each shared bitfield leads with the byte naming its presence coding.
	// Without it every shared bitfield is a plain bitmap.
	shared_coded:    bool,
	// How many shared presence bitfields the layer stores, at most `MAX_SHARED_PRESENCE`.
	// They follow this byte immediately, before the geometry section, in index order.
	shared_presence: int,
	// Which streams the geometry section holds, and in what order.
	geometry:        Geo_Layout,
}

@(private)
MAX_SHARED_PRESENCE :: 7

// Split a wire byte into its fields, rejecting reserved bit patterns.
@(private)
layer_layout_parse :: proc(value: u8) -> (layout: Layer_Layout, err: Mlt_Error) {
	layout.shared_coded = value & 0b1000_0000 != 0
	layout.shared_presence = int(value >> 4 & MAX_SHARED_PRESENCE)
	// A coding flag with no bitfield to code has a canonical spelling without it.
	if layout.shared_coded && layout.shared_presence == 0 {
		return {}, Mlt_Error_Parsing_Layer_Layout02(value)
	}
	geometry := value & 0b1111
	if geometry > u8(max(Geo_Layout)) {
		return {}, Mlt_Error_Parsing_Geo_Layout(geometry)
	}
	layout.geometry = Geo_Layout(geometry)
	return layout, nil
}

// Parse the column counts a v2 layer writes between its geometry section and its columns: of
// the ids, properties and nested columns, and of the m-value columns.
//
// With an m-value section they are one varint, a Morton code of both.
// Borrowed: `rest` is a view of `input`.
@(private)
parse_column_counts :: proc(
	input: []u8,
	has_m_values: bool,
) -> (
	rest: []u8,
	columns: u32,
	m_values: u32,
	err: Mlt_Error,
) {
	if !has_m_values {
		rest, columns = parse_varint(u32, input) or_return
		return rest, columns, 0, nil
	}
	code: u64
	rest, code = parse_varint(u64, input) or_return
	columns, m_values = even_bits(code), even_bits(code >> 1)
	if m_values == 0 {
		return nil, 0, 0, Mlt_Error_Empty_M_Value_Section{}
	}
	return rest, columns, m_values, nil
}

// The bits at the even positions of `code`, packed together.
@(private = "file")
even_bits :: proc(code: u64) -> u32 {
	x := code & 0x5555_5555_5555_5555
	x = (x | x >> 1) & 0x3333_3333_3333_3333
	x = (x | x >> 2) & 0x0F0F_0F0F_0F0F_0F0F
	x = (x | x >> 4) & 0x00FF_00FF_00FF_00FF
	x = (x | x >> 8) & 0x0000_FFFF_0000_FFFF
	x = (x | x >> 16) & 0x0000_0000_FFFF_FFFF
	return u32(x)
}
