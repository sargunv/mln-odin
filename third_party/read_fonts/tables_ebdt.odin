package mln_third_party_read_fonts

// The [EBDT (Embedded Bitmap Data)](https://docs.microsoft.com/en-us/typography/opentype/spec/ebdt) table

ebdt_data :: proc(self: ^Ebdt, location: ^Bitmap_Location) -> (data: Bitmap_Data, err: Read_Error) {
	return bitmap_data(ebdt_offset_data(self), location, false)
}
