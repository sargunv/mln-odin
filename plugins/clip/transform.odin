package mln_plugins_clip

import "core:slice"
import mln_plugin "mln:plugin_sdk"

// Feature transform that clips target layers' features against visible
// `org.maplibre.mlnrs.plugin.clip` layers in the style.
Clip_Transform :: struct {}

// The type of `Clip_Transform`, which `register` adds. It owns nothing, so
// `destroy` is nil.
@(private, rodata)
clip_transform_type := mln_plugin.Feature_Transform_Type(Clip_Transform) {
	name      = LAYER_TYPE,
	plan      = clip_transform_plan,
	transform = clip_transform_transform,
}

@(private = "file")
clip_transform_plan :: proc(
	feature_transform: ^Clip_Transform,
	style: ^mln_plugin.Style_View,
	plan: ^mln_plugin.Transform_Plan,
) {
	layer_count := mln_plugin.style_view_layer_count(style)
	for i in 0 ..< layer_count {
		layer_type := mln_plugin.style_view_layer_type(style, i) or_continue
		if layer_type != LAYER_TYPE || !mln_plugin.style_view_layer_visible(style, i) {
			continue
		}
		clip_layer_id := mln_plugin.style_view_layer_id(style, i) or_continue
		targets := mln_plugin.style_view_layer_member(style, Clip_Layers, i, CLIP_LAYERS_MEMBER)
		if targets == nil {
			continue
		}
		mode := Clip_Mode.Exclude
		if member := mln_plugin.style_view_layer_member(style, Clip_Mode, i, CLIP_MODE_MEMBER); member != nil {
			mode = member^
		}
		empty_aux := mln_plugin.Empty_Aux.Run if mode == .Include else .Pass_Through
		config := [1]u8{u8(mode)}
		for target_id in targets.ids {
			_ = mln_plugin.transform_plan_attach(plan, target_id, clip_layer_id, config[:], empty_aux)
		}
	}
}

@(private = "file")
clip_transform_transform :: proc(
	feature_transform: ^Clip_Transform,
	cx: ^mln_plugin.Feature_Transform_Cx,
	out: ^mln_plugin.Feature_Transform_Builder,
) -> (
	err: mln_plugin.Error,
) {
	mode := Clip_Mode.Exclude
	if config := mln_plugin.feature_transform_cx_config(cx); len(config) > 0 {
		ok: bool
		if mode, ok = clip_mode_from_byte(config[0]); !ok {
			return mln_plugin.error_invalid_argument("invalid clip mode config byte")
		}
	}

	aux_count := mln_plugin.feature_transform_cx_aux_feature_count(cx)
	aux_rings := make([dynamic][dynamic][2]i16)
	defer rings_destroy(&aux_rings)
	for i in 0 ..< aux_count {
		info := mln_plugin.feature_transform_cx_load_aux_feature(cx, i) or_return
		defer mln_plugin.transform_feature_info_destroy(&info)
		if info.feature_type != .Polygon {
			continue
		}
		for ring_idx in 0 ..< info.ring_count {
			ring := mln_plugin.feature_transform_cx_aux_feature_ring(cx, ring_idx) or_continue
			if len(ring) >= 3 {
				append(&aux_rings, slice.clone_to_dynamic(ring))
			}
		}
	}

	mask := clip_mask_from_rings(aux_rings[:])
	defer clip_mask_destroy(&mask)
	feature_count := mln_plugin.feature_transform_cx_feature_count(cx)
	mask_bbox, has_mask := mask.union_bbox.?
	if !has_mask {
		if mode == .Include {
			for idx in 0 ..< feature_count {
				mln_plugin.feature_transform_builder_drop_feature(out, idx) or_return
			}
		}
		return nil
	}

	for idx in 0 ..< feature_count {
		info := mln_plugin.feature_transform_cx_load_feature(cx, idx) or_return
		defer mln_plugin.transform_feature_info_destroy(&info)
		if info.feature_type == .Unknown || info.ring_count == 0 {
			continue
		}
		bounds := info.bounds.? or_continue
		if !bboxes_overlap(bbox_from_i16(bounds), mask_bbox) {
			if mode == .Include {
				mln_plugin.feature_transform_builder_drop_feature(out, idx) or_return
			}
			continue
		}

		rings := make([dynamic][dynamic][2]i16, 0, info.ring_count)
		defer rings_destroy(&rings)
		for ring_idx in 0 ..< info.ring_count {
			ring := mln_plugin.feature_transform_cx_feature_ring(cx, ring_idx) or_continue
			append(&rings, slice.clone_to_dynamic(ring))
		}

		outcome: Clip_Outcome
		defer clip_outcome_destroy(&outcome)
		switch info.feature_type {
		case .Polygon:
			outcome = clip_mask_clip_polygons(&mask, rings[:], mode)
		case .Line_String:
			outcome = clip_mask_clip_lines(&mask, rings[:], mode)
		case .Point:
			outcome = clip_mask_clip_points(&mask, rings[:], mode)
		case .Unknown:
			outcome = Clip_Outcome_Unchanged{}
		}

		switch new_rings in outcome {
		case Clip_Outcome_Unchanged:
		case Clip_Outcome_Dropped:
			mln_plugin.feature_transform_builder_drop_feature(out, idx) or_return
		case [dynamic][dynamic][2]i16:
			slices := make([dynamic][][2]i16, 0, len(new_rings))
			defer delete(slices)
			for ring in new_rings {
				append(&slices, ring[:])
			}
			mln_plugin.feature_transform_builder_replace_geometry(out, idx, info.feature_type, slices[:]) or_return
		}
	}
	return nil
}
