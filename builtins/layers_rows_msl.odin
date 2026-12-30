package mln_builtins

// The MSL that reads feature rows, which the programs' vertex stages start
// with (`rows_texture` and those beside it).

// How a stage reads a texel of the rows' texture.
@(private = "file")
READ_TEXTURE :: `
#define ROWS texture2d<float, access::read>
#define ROW_DATA feature_rows
float4 row_quad(ROWS rows, uint i) {
    return rows.read(uint2(i & 1023u, i >> 10u));
}
`

// How a stage reads a texel of the rows' storage buffer.
@(private = "file")
READ_BUFFER :: `
#define ROWS device const float4*
#define ROW_DATA featureRows
float4 row_quad(ROWS rows, uint i) {
    return rows[i];
}
`

// How a stage reads the fields of a row whose layout is packed (`rows_layout`).
@(private = "file")
FIELDS :: `
float4 row_block(ROWS rows, uint feature, uint packed_layout, uint shift) {
    uint offset = (packed_layout >> shift) & 15u;
#ifdef SOURCE_ROWS
    return row_quad(rows, feature * (packed_layout & 15u) + (offset >> 2u));
#else
    return row_quad(rows, feature * (packed_layout & 15u) + (offset >> 1u));
#endif
}

float2 row_stops(ROWS rows, uint feature, uint packed_layout, uint shift) {
    float4 quad = row_block(rows, feature, packed_layout, shift);
#ifdef SOURCE_ROWS
    return float2(quad[(packed_layout >> shift) & 3u], quad[(packed_layout >> shift) & 3u]);
#else
    return ((packed_layout >> shift) & 1u) == 0u ? quad.xy : quad.zw;
#endif
}

float4 row_color_stops(ROWS rows, uint feature, uint packed_layout, uint shift) {
    float4 quad = row_block(rows, feature, packed_layout, shift);
#ifdef SOURCE_ROWS
    return ((packed_layout >> shift) & 2u) == 0u ? quad.xyxy : quad.zwzw;
#else
    return quad;
#endif
}

float4 row_color(ROWS rows, uint feature, uint packed_layout, uint shift, float t) {
    float4 quad = row_block(rows, feature, packed_layout, shift);
#ifdef SOURCE_ROWS
    return decode_color(((packed_layout >> shift) & 2u) == 0u ? quad.xy : quad.zw);
#else
    return unpack_mix_color(quad, t);
#endif
}

float row_number(ROWS rows, uint feature, uint packed_layout, uint shift, float t) {
    float4 quad = row_block(rows, feature, packed_layout, shift);
#ifdef SOURCE_ROWS
    return quad[(packed_layout >> shift) & 3u];
#else
    return unpack_mix_float(((packed_layout >> shift) & 1u) == 0u ? quad.xy : quad.zw, t);
#endif
}

`

@(private)
MSL_ROWS_FIXED_TEXTURE :: READ_TEXTURE
@(private)
MSL_ROWS_TEXTURE :: READ_TEXTURE + FIELDS
@(private)
MSL_ROWS_FIXED_BUFFER :: READ_BUFFER
@(private)
MSL_ROWS_BUFFER :: READ_BUFFER + FIELDS
