package mln_third_party_read_fonts

// The [CBDT (Color Bitmap Data)](https://docs.microsoft.com/en-us/typography/opentype/spec/cbdt) table

cbdt_data :: proc(self: ^Cbdt, location: ^Bitmap_Location) -> (data: Bitmap_Data, err: Read_Error) {
	return bitmap_data(cbdt_offset_data(self), location, true)
}
