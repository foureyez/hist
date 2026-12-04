package tui

import "core:os"
import "core:unicode/utf8"

Key :: struct {
	type: Key_Type,
	char: rune,
}

Key_Type :: enum {
	None,
	Char,
	Ctrl,
	Alt,
	Enter,
	End,
	Del,
	PgUp,
	PgDown,
	Home,
	Backspace,
	Tab,
	Esc,
	Up,
	Down,
	Left,
	Right,
	// Bracketed paste markers (ESC[200~ / ESC[201~)
	Paste_Start,
	Paste_End,
}

ESC_FIRST_TIMEOUT_MS :: 50
ESC_NEXT_TIMEOUT_MS :: 20

read_byte_with_timeout :: proc(f: ^os.File, timeout_ms: int, out: ^byte) -> bool {
	if !has_input(f, timeout_ms) {
		return false
	}

	buf: [1]byte
	n, err := os.read(f, buf[:])
	if n == 0 || err != nil {
		return false
	}

	out^ = buf[0]
	return true
}

// Blocks until timeout has reached
read_key :: proc(f: ^os.File, timeout_ms: int) -> Key {
	b: byte
	// 1. Read the first byte
	if !read_byte_with_timeout(f, timeout_ms, &b) {
		return Key{.None, 0}
	}

	switch b {
	case 127, 8:
		return Key{.Backspace, 0}
	case 13, 10:
		return Key{.Enter, '\n'}
	case 9:
		return Key{.Tab, '\t'}
	case 1 ..= 26:
		// Byte 1 is Ctrl+A, 2 is Ctrl+B, etc.
		// Map 1->'a', 3->'c', etc. (ASCII 'a' starts at 97)
		return Key{.Ctrl, rune('a' + (b - 1))}
	case 27:
		return parse_escape_sequence(f)
	case 0, 28 ..= 31:
		// Ctrl+Space, Ctrl+\, Ctrl+], Ctrl+^, Ctrl+_ are not supported
		return Key{.None, 0}
	case:
		return parse_utf8_sequence(f, b)
	}
}

parse_escape_sequence :: proc(f: ^os.File) -> Key {
	b: byte
	if !read_byte_with_timeout(f, ESC_FIRST_TIMEOUT_MS, &b) {
		return Key{type = .Esc}
	}

	switch b {
	// Handle CSI sequences (starts with '[')
	case '[':
		return parse_csi_sequence(f)

	// Handle SS3 sequences (starts with 'O', usually F-keys or nav)
	// Zsh and some other shells use this for arrows (Application Mode)
	case 'O':
		c: byte
		if !read_byte_with_timeout(f, ESC_NEXT_TIMEOUT_MS, &c) {
			return Key{type = .Alt, char = 'O'}
		}

		switch c {
		case 'A':
			return Key{type = .Up}
		case 'B':
			return Key{type = .Down}
		case 'C':
			return Key{type = .Right}
		case 'D':
			return Key{type = .Left}
		case 'H':
			return Key{type = .Home}
		case 'F':
			return Key{type = .End}
		}
		return Key{type = .None}

	case 27:
		return Key{type = .Esc}

	// Handle Alt + Key (ESC followed by a printable char)
	case 0x20 ..= 0x7e:
		return Key{type = .Alt, char = rune(b)}
	}

	return Key{type = .None}
}

// CSI format: ESC [ <params 0x30-0x3F>* <intermediates 0x20-0x2F>* <final 0x40-0x7E>
// The whole sequence is consumed so unknown or modified keys (e.g. Ctrl+Up: ESC[1;5A)
// don't leak their trailing bytes into the input as regular chars.
parse_csi_sequence :: proc(f: ^os.File) -> Key {
	params: [16]byte
	n_params := 0
	final: byte

	for {
		c: byte
		if !read_byte_with_timeout(f, ESC_NEXT_TIMEOUT_MS, &c) {
			return Key{type = .None}
		}
		if c >= 0x40 && c <= 0x7e {
			final = c
			break
		}
		if c < 0x20 || c > 0x3f {
			// Malformed sequence
			return Key{type = .None}
		}
		if n_params < len(params) {
			params[n_params] = c
			n_params += 1
		}
	}

	// First numeric parameter, e.g. 3 in ESC[3~ or 1 in ESC[1;5A
	code := 0
	for c in params[:n_params] {
		if c < '0' || c > '9' do break
		code = code * 10 + int(c - '0')
	}

	switch final {
	case 'A':
		return Key{type = .Up}
	case 'B':
		return Key{type = .Down}
	case 'C':
		return Key{type = .Right}
	case 'D':
		return Key{type = .Left}
	case 'H':
		return Key{type = .Home}
	case 'F':
		return Key{type = .End}
	// Tilde sequences (Delete, PageUp/Down) often look like ESC[3~
	case '~':
		switch code {
		case 1, 7:
			return Key{type = .Home}
		case 3:
			return Key{type = .Del}
		case 4, 8:
			return Key{type = .End}
		case 5:
			return Key{type = .PgUp}
		case 6:
			return Key{type = .PgDown}
		case 200:
			return Key{type = .Paste_Start}
		case 201:
			return Key{type = .Paste_End}
		}
	}

	return Key{type = .None}
}

parse_utf8_sequence :: proc(f: ^os.File, b: byte) -> Key {
	buf: [4]byte
	buf[0] = b
	// Handle Regular utf8 input
	// Check how many total bytes this rune SHOULD have
	total_width := get_utf8_width(b)

	for i in 1 ..< total_width {
		if !read_byte_with_timeout(f, ESC_NEXT_TIMEOUT_MS, &buf[i]) {
			return Key{type = .None}
		}
	}

	r, _ := utf8.decode_rune(buf[:total_width])
	// Reject invalid sequences as well as DEL and C1 control chars
	if r == utf8.RUNE_ERROR || (r >= 0x7f && r < 0xa0) {
		return Key{type = .None}
	}
	return Key{type = .Char, char = r}
}

get_utf8_width :: proc(b: u8) -> int {
	if b < 0x80 do return 1 // 0xxxxxxx (ASCII)
	if (b & 0xE0) == 0xC0 do return 2 // 110xxxxx
	if (b & 0xF0) == 0xE0 do return 3 // 1110xxxx
	if (b & 0xF8) == 0xF0 do return 4 // 11110xxx
	return 1 // Invalid start byte, treat as 1 so we consume it and move on
}
