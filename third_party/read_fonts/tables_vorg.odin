package mln_third_party_read_fonts

// The [VORG (Vertical Origin)](https://docs.microsoft.com/en-us/typography/opentype/spec/vorg) table

import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"

// Returns the y coordinate of the of the glyph's vertical origin.
vorg_vertical_origin_y :: proc(self: ^Vorg, glyph_id: font_types.Glyph_Id) -> i16 {
	gid := u32(glyph_id)
	metrics := vorg_vert_origin_y_metrics(self)
	if ix, found := support.binary_search_by(metrics, gid, vorg_metric_cmp_gid); found {
		return vert_origin_y_metrics_vert_origin_y(metrics[ix])
	}
	return vorg_default_vert_origin_y(self)
}

// `rec.glyph_index().to_u32().cmp(&gid)`.
@(private = "file")
vorg_metric_cmp_gid :: proc(rec: Vert_Origin_Y_Metrics, gid: u32) -> slice.Ordering {
	return slice.cmp(u32(vert_origin_y_metrics_glyph_index(rec)), gid)
}
