#+test
#+private file
package mln_style

import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"

// The type's `Display` text, in temp memory.
display :: proc(t: ^Type) -> string {
	b := strings.builder_make(context.temp_allocator)
	type_format(&b, t)
	return strings.to_string(b)
}

@(test)
expression__type___tests__value_holds_every_type_but_collators_and_anchor_offsets :: proc(t: ^testing.T) {
	testkit.begin(t)
	array :: proc(item_type: Type, n: Maybe(int)) -> Type {
		return type_from_array(Array{item_type = item_type, n = n})
	}

	held := [?]Type {
		Type_Null{},
		Type_Boolean{},
		Type_Number{},
		Type_String{},
		Type_Object{},
		Type_Color{},
		Type_Number_Array{},
		Type_Color_Array{},
		Type_Padding{},
		Type_Projection_Definition{},
		Type_Formatted{},
		Type_Image{},
		Type_Value{},
		Type_Error{},
		array(Type_Value{}, 0),
		array(Type_Number{}, 2),
		array(array(Type_Error{}, nil), nil),
	}
	for &h in held {
		value: Type = Type_Value{}
		testing.expectf(t, check_subtype(&value, &h) == nil, "%s", display(&h))
	}
	support.destroy_all(held[:], type_destroy)

	// The mismatch names the whole type, not the item an array failed on.
	others := [?]Type {
		Type_Collator{},
		Type_Variable_Anchor_Offset_Collection{},
		array(Type_Collator{}, 0),
		array(array(Type_Variable_Anchor_Offset_Collection{}, nil), nil),
	}
	for &other in others {
		mismatch_data := Type_Mismatch_Data {
			expected = Type_Value{},
			found    = type_clone(&other),
		}
		mismatch := Type_Mismatch(&mismatch_data)
		value: Type = Type_Value{}
		testing.expectf(t, type_mismatch_equal(check_subtype(&value, &other), mismatch), "%s", display(&other))
		type_destroy(&mismatch_data.found)
	}
	support.destroy_all(others[:], type_destroy)
}

// A mismatch names both types, and a kept copy outlives the temp memory the
// mismatch is in.
@(test)
port__expression__type___a_mismatch_names_both_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := type_array_n(Type_Number{}, 2)
	defer type_destroy(&expected)
	found := type_array(type_array(Type_Value{}))
	defer type_destroy(&found)
	mismatch := check_subtype(&expected, &found)
	kept := type_mismatch_clone(mismatch)
	defer type_mismatch_destroy(&kept)
	testing.expect(t, mismatch != nil && type_mismatch_equal(mismatch, kept))
	b := strings.builder_make(context.temp_allocator)
	type_mismatch_format(&b, kept)
	testing.expect_value(t, strings.to_string(b), "Expected array<number, 2> but found array<array> instead.")
}
