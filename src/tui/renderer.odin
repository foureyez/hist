#+private
package tui

import "core:mem"
import "core:os"
import "core:strings"
import "core:unicode"


Cell :: struct {
	char:  rune,
	style: Style,
}

// Marks the right half of a wide (2 column) rune, it is never sent to the terminal
WIDE_CONT :: rune(-1)

Buffer :: struct {
	width, height: int,
	cells:         []Cell,
}

init_buffer :: proc(w, h: int) -> Buffer {
	b := Buffer {
		width  = w,
		height = h,
	}
	b.cells = make([]Cell, w * h)
	clear_buffer(&b)
	return b
}

destroy_buffer :: proc(b: ^Buffer) {
	delete(b.cells)
}

clear_buffer :: proc(b: ^Buffer) {
	for i in 0 ..< len(b.cells) {
		b.cells[i] = Cell {
			char  = ' ',
			style = NoStyle,
		}
	}
}

// Rune actually sent to the terminal: control chars would be interpreted by it, so they are replaced
display_rune :: #force_inline proc(r: rune) -> rune {
	if r < 0x20 || (r >= 0x7f && r < 0xa0) {
		return '?'
	}
	return r
}

// Writes `text` starting at (x, y), clipping anything outside of the buffer.
// Returns the number of columns used.
set_cell :: proc(b: ^Buffer, x, y: int, text: string, style: Style) -> int {
	col := x
	for raw_r in text {
		r := display_rune(raw_r)
		w := _rune_width(r)
		if w == 0 {
			// Zero width runes (combining marks, ZWJ...) can't be stored in a cell
			continue
		}

		if w == 2 && col + 1 == b.width {
			// Wide rune doesn't fit in the last column
			put_cell(b, col, y, Cell{' ', style})
		} else {
			put_cell(b, col, y, Cell{r, style})
			if w == 2 {
				put_cell(b, col + 1, y, Cell{WIDE_CONT, style})
			}
		}
		col += w
	}
	return col - x
}

// Sets a single cell while keeping wide runes consistent: overwriting either half of a
// wide rune blanks the other half, matching what the terminal does.
put_cell :: proc(b: ^Buffer, x, y: int, cell: Cell) {
	if x < 0 || x >= b.width || y < 0 || y >= b.height {
		return
	}

	idx := y * b.width + x
	prev := b.cells[idx].char
	if prev == WIDE_CONT && cell.char != WIDE_CONT && x > 0 {
		b.cells[idx - 1].char = ' '
	}
	if prev != WIDE_CONT && x + 1 < b.width && b.cells[idx + 1].char == WIDE_CONT {
		b.cells[idx + 1].char = ' '
	}
	b.cells[idx] = cell
}

render_buffer :: proc(ctx: ^Context) {
	strings.builder_reset(&ctx.buffer_string)
	cursor_x, cursor_y := -1, -1
	// The terminal style left by the previous frame is unknown, force emitting it once
	last_style: Style
	style_known := false

	width := ctx.buffer.width
	cells := ctx.buffer.cells
	back := ctx.back_buffer.cells
	total := len(cells)
	cell_size := size_of(Cell)

	i := 0
	for i < total {
		// OptimizationPass: Batch-skip 4 unchanged cells at a time
		if i + 4 <= total {
			front_bytes := ([^]byte)(&cells[i])
			back_bytes := ([^]byte)(&back[i])
			span := cell_size * 4
			if mem.compare(front_bytes[:span], back_bytes[:span]) == 0 {
				i += 4
				continue
			}
		}

		if cells[i] == back[i] {
			i += 1
			continue
		}

		// The right half of a wide rune is drawn together with its left half
		if cells[i].char == WIDE_CONT {
			back[i] = cells[i]
			if i % width == 0 || cells[i - 1].char == WIDE_CONT {
				i += 1
				continue
			}
			// Left half was unchanged, redraw it
			i -= 1
		}

		cell := cells[i]
		x := i % width
		y := i / width

		if cursor_y != y || cursor_x != x {
			move_cursor_sb(&ctx.buffer_string, x + 1, ctx.origin_y + y + 1)
			cursor_x, cursor_y = x, y
		}

		is_style_changed := !style_known || last_style != cell.style
		last_style = render_cell(&ctx.buffer_string, cell, is_style_changed)
		style_known = true
		back[i] = cell

		w := 1
		if x + 1 < width && cells[i + 1].char == WIDE_CONT {
			w = 2
			back[i + 1] = cells[i + 1]
		}

		cursor_x = x + w
		// Don't rely on the terminal auto-wrap behaviour, force a cursor move on the next row
		if cursor_x >= width {
			cursor_x = -1
		}
		i += w
	}

	os.write(ctx.output, ctx.buffer_string.buf[:])
}

is_cell_changed :: proc(curr: Cell, last: Cell) -> bool {
	return curr != last
}

// Optimization: fast color value write using ascii table
@(private = "file")
write_color_val :: #force_inline proc(sb: ^strings.Builder, v: u8) {
	strings.write_byte(sb, ';')
	val := int(v)
	// 3 digit write
	if val >= 100 {
		strings.write_byte(sb, u8('0') + u8(val / 100))
		strings.write_byte(sb, u8('0') + u8((val / 10) % 10))
		strings.write_byte(sb, u8('0') + u8(val % 10))

		// 2 digit write
	} else if val >= 10 {
		strings.write_byte(sb, u8('0') + u8(val / 10))
		strings.write_byte(sb, u8('0') + u8(val % 10))
		// 1 digit write
	} else {
		strings.write_byte(sb, u8('0') + u8(val))
	}
}

render_cell :: proc(sb: ^strings.Builder, cell: Cell, is_style_changed: bool) -> Style {
	if is_style_changed {
		strings.write_string(sb, "\x1b[")

		if cell.style.fg == NoColor {
			strings.write_string(sb, "39")
		} else {
			strings.write_string(sb, "38;2")
			write_color_val(sb, cell.style.fg.r)
			write_color_val(sb, cell.style.fg.g)
			write_color_val(sb, cell.style.fg.b)
		}

		if cell.style.bg == NoColor {
			strings.write_string(sb, ";49")
		} else {
			strings.write_string(sb, ";48;2")
			write_color_val(sb, cell.style.bg.r)
			write_color_val(sb, cell.style.bg.g)
			write_color_val(sb, cell.style.bg.b)
		}
		strings.write_byte(sb, 'm')
	}

	// Write_byte for ASCII, write_rune only for non-ASCII
	if cell.char < 128 {
		strings.write_byte(sb, u8(cell.char))
	} else {
		strings.write_rune(sb, cell.char)
	}
	return cell.style
}

// Number of terminal columns used to display `r` (0, 1 or 2).
// Control chars count as 1 since they are displayed as '?'.
_rune_width :: proc(r: rune) -> int {
	if r < 0xa0 {
		return 1
	}
	if unicode.is_nonspacing_mark(r) || unicode.is_enclosing_mark(r) {
		return 0
	}
	return unicode.normalized_east_asian_width(r)
}
