package mln_builtins

import mln_style "mln:style"

// How a label's glyphs or icon align with the map or the viewport.

// What a label aligns with: the map or the viewport.
// derive(Wire)
@(private)
Alignment :: enum {
	Map,
	Viewport,
}

// How a label pitches and rotates, once `auto` is resolved.
// derive(Wire)
@(private)
Label_Alignment :: struct {
	pitch:    Alignment,
	rotation: Alignment,
}

// The alignment of the text of `layout`, whose `auto` alignments the
// layout resolved.
@(private, require_results)
label_alignment_text :: proc(layout: ^mln_style.Symbol_Layout_Properties(.Possibly_Evaluated)) -> Label_Alignment {
	return {
		pitch = .Map if mln_style.evaluated_uniform(&layout.text_pitch_alignment) == .Map else .Viewport,
		rotation = .Map if mln_style.evaluated_uniform(&layout.text_rotation_alignment) == .Map else .Viewport,
	}
}

// The alignment of the icons of `layout` that rotate in `rotation`:
// they pitch as `icon-pitch-alignment` says, or where that is `auto`,
// as they rotate.
@(private, require_results)
label_alignment_icon :: proc(
	layout: ^mln_style.Symbol_Layout_Properties(.Possibly_Evaluated),
	rotation: Alignment,
) -> Label_Alignment {
	switch mln_style.evaluated_uniform(&layout.icon_pitch_alignment) {
	case .Map:
		return {pitch = .Map, rotation = rotation}
	case .Viewport:
		return {pitch = .Viewport, rotation = rotation}
	case .Auto:
	}
	return {pitch = rotation, rotation = rotation}
}

// What an icon whose `icon-rotation-alignment` is `alignment`, of a
// layer placed as `placement`, rotates in: `auto` rotates the icons that
// follow lines with the map.
@(private, require_results)
icon_rotation :: proc(alignment: mln_style.Alignment_Type, placement: mln_style.Symbol_Placement_Type) -> Alignment {
	switch alignment {
	case .Viewport:
		return .Viewport
	case .Auto:
		return .Viewport if placement == .Point else .Map
	case .Map:
		return .Map
	}
	return {}
}
