package mln_ffi_plugin_c

import "core:strings"
import mln_plugin_abi "mln:ffi/plugin_abi"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// A registered expression plugin, its type erased. Crosses threads.
@(private = "file")
Expr_Reg :: struct {
	using arc:          support.Arc,
	guest_registration: Guest_Registration,
	plugin:             support.Erased, // Owned.
	// `plugin`'s procs, called with `plugin.ptr`. Borrowed: valid while
	// `plugin` lives.
	table:              ^mln_plugin.Expression_Plugin_Type(struct {}),
}

@(private = "file", rodata)
expr_reg_vtable := Guest_Registration_VTable {
	invoke = expr_reg_invoke,
}

@(private = "file")
expr_reg_destroy :: proc(self: ^Expr_Reg) {
	support.erased_destroy(&self.plugin)
}

// The result's strings borrow `arg`'s.
@(private = "file")
wire_arg_ref_to_sdk :: proc(arg: mln_plugin_abi.Wire_Expr_Arg_Ref) -> mln_plugin.Expr_Arg {
	switch a in arg {
	case mln_plugin_abi.Wire_Expr_Arg_Ref_Null:
		return mln_plugin.Expr_Arg_Null{}
	case bool:
		return a
	case f64:
		return a
	case mln_plugin_abi.Wire_Expr_Arg_Ref_String:
		return mln_plugin.Expr_Arg_String(a)
	case mln_plugin_abi.Wire_Color:
		return color_from_wire(a)
	case mln_plugin_abi.Wire_Expr_Arg_Ref_Array_Json:
		return mln_plugin.Expr_Arg_Array_Json(a)
	case mln_plugin_abi.Wire_Expr_Arg_Ref_Object_Json:
		return mln_plugin.Expr_Arg_Object_Json(a)
	}
	return {}
}

// The result borrows the strings of `val`.
@(private = "file", require_results)
expr_value_to_wire :: proc(val: mln_plugin.Expr_Value) -> mln_plugin_abi.Wire_Expr_Value {
	switch v in val {
	case mln_plugin.Expr_Value_Null:
		return mln_plugin_abi.Wire_Expr_Value_Null{}
	case bool:
		return v
	case f64:
		return v
	case mln_plugin.Expr_Value_String:
		return mln_plugin_abi.Wire_Expr_Value_String(v)
	case mln_plugin.Color:
		return color_to_wire(v)
	case mln_plugin.Expr_Value_Json:
		return mln_plugin_abi.Wire_Expr_Value_Json(v)
	}
	return {}
}

@(private = "file")
expr_reg_invoke :: proc(
	self: ^Guest_Registration,
	_host: Host_Client,
	op: mln_plugin_abi.Guest_Op,
	_handle: u64,
	request: []u8,
	_payload: []u8,
) -> (
	reply: Guest_Reply,
	err: mln_plugin.Error,
) {
	if op != .Expr_Eval {
		return {}, mln_plugin.error_unsupported("unsupported guest opcode for ExpressionPlugin")
	}
	eval: mln_plugin_abi.Expr_Eval_Ref
	defer mln_plugin_abi.expr_eval_ref_destroy(&eval)
	abi_err(mln_plugin_abi.decode_expr_eval_req_borrowed(request, &eval)) or_return
	return expr_reg_evaluate(container_of(self, Expr_Reg, "guest_registration"), &eval)
}

// Evaluates the overload over the borrowed arguments and encodes what it returned.
@(private = "file")
expr_reg_evaluate :: proc(
	self: ^Expr_Reg,
	eval: ^mln_plugin_abi.Expr_Eval_Ref,
) -> (
	reply: Guest_Reply,
	err: mln_plugin.Error,
) {
	STACK_ARGS :: 8
	camera: mln_plugin.Expr_Camera
	cx: mln_plugin.Expr_Eval_Cx
	if c_, ok := eval.camera.?; ok {
		camera = {
			zoom             = c_.zoom,
			bearing          = c_.bearing,
			pitch            = c_.pitch,
			roll             = c_.roll,
			field_of_view    = c_.field_of_view,
			center           = mln_plugin.Lat_Lng{c_.center.latitude, c_.center.longitude},
			center_altitude  = c_.center_altitude,
			viewport_width   = c_.viewport_width,
			viewport_height  = c_.viewport_height,
			meters_per_pixel = c_.meters_per_pixel,
			is_globe         = c_.is_globe,
		}
		cx.camera = &camera
	}
	if t, ok := eval.tile.?; ok {
		cx.tile = mln_plugin.Canonical_Tile_Id{t.z, t.x, t.y}
	}

	stack_args: [STACK_ARGS]mln_plugin.Expr_Arg
	heap_args: []mln_plugin.Expr_Arg
	defer delete(heap_args)
	args := stack_args[:]
	if len(eval.args) > STACK_ARGS {
		heap_args = make([]mln_plugin.Expr_Arg, len(eval.args))
		args = heap_args
	}
	args = args[:len(eval.args)]
	for src, i in eval.args {
		args[i] = wire_arg_ref_to_sdk(src)
	}
	val, message := self.table.evaluate(
		(^struct{})(self.plugin.ptr),
		int(eval.overload_index),
		args,
		&cx,
		context.allocator,
	)
	defer mln_plugin.expr_value_destroy(&val)

	// Its strings are borrowed from `val` and `message`.
	eval_reply: mln_plugin_abi.Expr_Eval_Reply
	if text, failed := message.?; failed {
		eval_reply = text
	} else {
		eval_reply = mln_plugin_abi.Expr_Eval_Reply_Ok(expr_value_to_wire(val))
	}
	return guest_reply_wire(&eval_reply)
}

// Registers the expression plugin `table` describes with the host. Takes
// ownership of `plugin` on every path: the registration, from
// `support.process_allocator()`, destroys it with its last reference.
@(private)
register_expression :: proc(
	host: Host_Client,
	plugin: support.Erased,
	table: ^mln_plugin.Expression_Plugin_Type(struct {}),
) -> (
	err: mln_plugin.Error,
) {
	plugin := plugin
	defer support.erased_destroy(&plugin)
	plugin_ptr := (^struct{})(plugin.ptr)
	allocator := context.allocator
	overloads_sdk := table.overloads(plugin_ptr, allocator)
	defer {
		support.destroy_all(overloads_sdk[:], mln_plugin.expr_overload_desc_destroy, allocator)
		delete(overloads_sdk, allocator)
	}
	desc: mln_plugin_abi.Expr_Function_Desc_Json
	defer mln_plugin_abi.expr_function_desc_json_destroy(&desc)
	desc.overloads = make([dynamic]mln_plugin_abi.Expr_Overload_Desc_Json, 0, len(overloads_sdk))
	for &overload in overloads_sdk {
		append(&desc.overloads, mln_plugin_abi.Expr_Overload_Desc_Json{})
		json_ := &desc.overloads[len(desc.overloads) - 1]
		json_.params = expr_params_to_json(&overload.params) or_return
		json_.result = expr_type_to_json(&overload.result) or_return
		json_.capabilities = expr_capabilities_to_json(overload.capabilities)
	}
	desc.name = strings.clone(table.name)
	desc_json, abi_error := mln_plugin_abi.encode_json(&desc)
	defer delete(desc_json)
	abi_err(abi_error) or_return
	reg := support.arc_create(Expr_Reg{plugin = plugin, table = table}, expr_reg_destroy, support.process_allocator())
	plugin = {}
	reg.guest_registration = {
		owner  = &reg.arc,
		vtable = &expr_reg_vtable,
	}
	_ = host_client_register(host, .Register_Expression, desc_json[:], &reg.guest_registration) or_return
	return nil
}
