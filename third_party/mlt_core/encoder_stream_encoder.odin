package mln_third_party_mlt_core

Int_Encoder :: struct {
	logical:  Logical_Encoder,
	physical: Physical_Encoder,
}

INT_ENCODER_DELTA_VARINT :: Int_Encoder {
	logical  = .Delta,
	physical = .Var_Int,
}

INT_ENCODER_FASTPFOR :: Int_Encoder {
	logical  = .None,
	physical = .Fast_PFOR,
}

INT_ENCODER_PLAIN :: Int_Encoder {
	logical  = .None,
	physical = .None,
}

INT_ENCODER_VARINT :: Int_Encoder {
	logical  = .None,
	physical = .Var_Int,
}

@(require_results)
int_encoder_varint_with :: proc(logical: Logical_Encoder) -> Int_Encoder {
	return {logical = logical, physical = .Var_Int}
}
