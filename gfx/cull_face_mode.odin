package mln_gfx

Cull_Face_Mode :: struct {
	enabled: bool,
	side:    Cull_Face_Side_Type,
	winding: Cull_Face_Winding_Type,
}

CULL_FACE_MODE_DISABLED :: Cull_Face_Mode {
	side    = .Back,
	winding = .Counter_Clockwise,
}

CULL_FACE_MODE_BACK_CCW :: Cull_Face_Mode {
	enabled = true,
	side    = .Back,
	winding = .Counter_Clockwise,
}
