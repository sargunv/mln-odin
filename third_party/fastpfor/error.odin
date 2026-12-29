package mln_third_party_fastpfor

import "core:fmt"
import "core:strings"

// Errors that can occur when using the `FastPFor` codecs. nil is success.
Fast_PFor_Error :: union {
	Fast_PFor_Error_Unimplemented,
	Fast_PFor_Error_Not_Enough_Data,
	Fast_PFor_Error_Output_Buffer_Too_Small,
	Fast_PFor_Error_Invalid_Input_Length,
	Fast_PFor_Error_Input_Must_Be_Multiple_Of_Block_Size,
	Fast_PFor_Error_Invalid_Page_Size,
	Fast_PFor_Error_Expected_Count_Exceeds_Max,
	Fast_PFor_Error_Decoded_Count_Mismatch,
}

Fast_PFor_Error_Unimplemented :: struct {}

Fast_PFor_Error_Not_Enough_Data :: struct {}

Fast_PFor_Error_Output_Buffer_Too_Small :: struct {}

Fast_PFor_Error_Invalid_Input_Length :: distinct int

Fast_PFor_Error_Input_Must_Be_Multiple_Of_Block_Size :: struct {
	input_len:  int,
	block_size: int,
}

Fast_PFor_Error_Invalid_Page_Size :: struct {
	// The page size that was provided
	page_size:  u32,
	// The block size that the page size must be a multiple of
	block_size: u32,
}

Fast_PFor_Error_Expected_Count_Exceeds_Max :: struct {
	// The expected count provided by the caller
	expected: int,
	// The maximum allowed based on input size
	max:      int,
}

Fast_PFor_Error_Decoded_Count_Mismatch :: struct {
	// Number of elements actually decoded
	actual:   int,
	// Expected count provided by the caller
	expected: int,
}

// Writes `err`'s message to `b`; nothing for nil.
fast_pfor_error_format :: proc(b: ^strings.Builder, err: Fast_PFor_Error) {
	switch e in err {
	case Fast_PFor_Error_Unimplemented:
		strings.write_string(b, "Unsupported operation")
	case Fast_PFor_Error_Not_Enough_Data:
		strings.write_string(b, "Not enough data in the input buffer")
	case Fast_PFor_Error_Output_Buffer_Too_Small:
		strings.write_string(b, "Output buffer too small")
	case Fast_PFor_Error_Invalid_Input_Length:
		fmt.sbprintf(b, "Invalid input length %d", int(e))
	case Fast_PFor_Error_Input_Must_Be_Multiple_Of_Block_Size:
		fmt.sbprintf(b, "Input length %d is not a multiple of block size %d", e.input_len, e.block_size)
	case Fast_PFor_Error_Invalid_Page_Size:
		fmt.sbprintf(b, "Page size %d is not a multiple of block size %d", e.page_size, e.block_size)
	case Fast_PFor_Error_Expected_Count_Exceeds_Max:
		fmt.sbprintf(b, "Expected element count %d exceeds maximum %d", e.expected, e.max)
	case Fast_PFor_Error_Decoded_Count_Mismatch:
		fmt.sbprintf(b, "Decoded %d elements, expected %d", e.actual, e.expected)
	}
}
