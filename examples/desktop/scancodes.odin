#+build linux, windows
package mln_examples_desktop

// The key of the code that Linux's drivers give it (`KEY_*` of
// linux/input-event-codes.h).
@(private, require_results)
key_code_from_scancode :: proc(scancode: u32) -> Maybe(Key_Code) {
	switch scancode {
	case 1:
		return .Escape
	case 2 ..= 10:
		return Key_Code(u32(Key_Code.Digit1) + scancode - 2)
	case 11:
		return .Digit0
	case 12:
		return .Minus
	case 13:
		return .Equal
	case 14:
		return .Backspace
	case 15:
		return .Tab
	case 16 ..= 25:
		row := [?]Key_Code{.Key_Q, .Key_W, .Key_E, .Key_R, .Key_T, .Key_Y, .Key_U, .Key_I, .Key_O, .Key_P}
		return row[scancode - 16]
	case 26:
		return .Bracket_Left
	case 27:
		return .Bracket_Right
	case 28:
		return .Enter
	case 29:
		return .Control_Left
	case 30 ..= 38:
		row := [?]Key_Code{.Key_A, .Key_S, .Key_D, .Key_F, .Key_G, .Key_H, .Key_J, .Key_K, .Key_L}
		return row[scancode - 30]
	case 39:
		return .Semicolon
	case 40:
		return .Quote
	case 41:
		return .Backquote
	case 42:
		return .Shift_Left
	case 43:
		return .Backslash
	case 44 ..= 50:
		row := [?]Key_Code{.Key_Z, .Key_X, .Key_C, .Key_V, .Key_B, .Key_N, .Key_M}
		return row[scancode - 44]
	case 51:
		return .Comma
	case 52:
		return .Period
	case 53:
		return .Slash
	case 54:
		return .Shift_Right
	case 55:
		return .Numpad_Multiply
	case 56:
		return .Alt_Left
	case 57:
		return .Space
	case 58:
		return .Caps_Lock
	case 59 ..= 68:
		return Key_Code(u32(Key_Code.F1) + scancode - 59)
	case 69:
		return .Num_Lock
	case 71 ..= 73:
		return Key_Code(u32(Key_Code.Numpad7) + scancode - 71)
	case 74:
		return .Numpad_Subtract
	case 75 ..= 77:
		return Key_Code(u32(Key_Code.Numpad4) + scancode - 75)
	case 78:
		return .Numpad_Add
	case 79 ..= 81:
		return Key_Code(u32(Key_Code.Numpad1) + scancode - 79)
	case 82:
		return .Numpad0
	case 83:
		return .Numpad_Decimal
	case 87:
		return .F11
	case 88:
		return .F12
	case 96:
		return .Numpad_Enter
	case 97:
		return .Control_Right
	case 98:
		return .Numpad_Divide
	case 100:
		return .Alt_Right
	case 102:
		return .Home
	case 103:
		return .Arrow_Up
	case 104:
		return .Page_Up
	case 105:
		return .Arrow_Left
	case 106:
		return .Arrow_Right
	case 107:
		return .End
	case 108:
		return .Arrow_Down
	case 109:
		return .Page_Down
	case 110:
		return .Insert
	case 111:
		return .Delete
	case 114:
		return .Audio_Volume_Down
	case 115:
		return .Audio_Volume_Up
	case 117:
		return .Numpad_Equal
	case 124:
		return .Intl_Yen
	case 125:
		return .Super_Left
	case 126:
		return .Super_Right
	case 183 ..= 194:
		return Key_Code(u32(Key_Code.F13) + scancode - 183)
	}
	return nil
}
