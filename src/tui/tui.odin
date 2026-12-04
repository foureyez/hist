package tui

import "base:runtime"
import "core:os"
import "core:strings"

Context :: struct {
	config_flags:  Config_Flags,
	buffer:        Buffer,
	back_buffer:   Buffer,
	curr_line:     int,
	cursor_pos:    [2]int,
	// Terminal row (0-based) where the buffer starts, non zero when not FULLSCREEN
	origin_y:      int,
	output:        ^os.File,
	input:         ^os.File,
	clear_init:    bool,
	buffer_string: strings.Builder,
	size:          [2]int,
	ui_dirty:      bool,
}

Event :: union {
	TypeEvent,
	NoneEvent,
	ResizeEvent,
}

TypeEvent :: struct {
	key: Key,
}

NoneEvent :: struct {}

// The terminal was resized, ctx.size holds the new size and the whole UI must be redrawn
ResizeEvent :: struct {}

Config_Flags :: bit_set[Config_Flag]
Config_Flag :: enum {
	FULLSCREEN,
	CLEAR_ON_EXIT,
}

// How often the terminal size is checked while waiting for input
RESIZE_POLL_MS :: 100

new_tui :: proc(
	config_flags: Config_Flags = nil,
	input: ^os.File = os.stdin,
	output: ^os.File = os.stderr,
	allocator: runtime.Allocator = context.allocator,
) -> (
	^Context,
	Error,
) {
	// Query the size before touching the terminal state so failures leave it untouched
	term_size, ok := query_term_size(input, output)
	if !ok {
		return nil, .TermSizeFailed
	}

	if !enable_raw_mode(input) {
		return nil, .RawModeFailed
	}
	curx, cury := get_cursor_pos(input)
	hide_cursor(output)

	origin_y := 0
	if .FULLSCREEN in config_flags {
		enable_alt_buffer(output)
	} else {
		// Draw from the cursor row (1-based, 0 when unknown) down to the bottom of the screen
		origin_y = max(cury, 1) - 1
	}
	height := term_size.rows - origin_y

	// The region may contain old output, clear it so it matches the empty back buffer
	clear_region(output, origin_y)

	buffer_string: strings.Builder
	strings.builder_init(&buffer_string)

	ctx := new(Context, allocator)
	ctx.buffer = init_buffer(term_size.cols, height)
	ctx.back_buffer = init_buffer(term_size.cols, height)
	ctx.input = input
	ctx.output = output
	ctx.config_flags = config_flags
	ctx.cursor_pos = {curx, cury}
	ctx.origin_y = origin_y
	ctx.buffer_string = buffer_string
	ctx.size = {term_size.cols, height}
	ctx.ui_dirty = true

	return ctx, nil
}

// Restores the terminal state. The input file is owned by the caller and is not closed.
cleanup :: proc(ctx: ^Context) {
	reset_style(ctx.output)
	if .FULLSCREEN in ctx.config_flags {
		// Leaving the alt buffer restores the original cursor position
		disable_alt_buffer(ctx.output)
	} else if .CLEAR_ON_EXIT in ctx.config_flags {
		clear_region(ctx.output, ctx.origin_y)
	} else {
		// Keep the last frame and continue below it
		move_cursor(ctx.output, 1, ctx.origin_y + ctx.buffer.height)
		os.write_string(ctx.output, "\r\n")
	}
	show_cursor(ctx.output)
	disable_raw_mode(ctx.input)

	destroy_buffer(&ctx.buffer)
	destroy_buffer(&ctx.back_buffer)
	strings.builder_destroy(&ctx.buffer_string)
	free(ctx)
}

poll_event :: proc(ctx: ^Context) -> Event {
	clear_buffer(&ctx.buffer)

	// Refresh the ui instantly if its dirty
	if ctx.ui_dirty {
		ctx.ui_dirty = false
		if key := read_key(ctx.input, 0); key.type != .None {
			return TypeEvent{key = key}
		}
		return NoneEvent{}
	}

	for {
		if handle_resize(ctx) {
			return ResizeEvent{}
		}

		key := read_key(ctx.input, RESIZE_POLL_MS)
		if key.type != .None {
			return TypeEvent{key = key}
		}
	}
}

// Number of terminal columns used to display `r` (0, 1 or 2)
rune_width :: proc(r: rune) -> int {
	return _rune_width(display_rune(r))
}

// Number of terminal columns used to display `text`
string_width :: proc(text: string) -> int {
	w := 0
	for r in text {
		w += rune_width(r)
	}
	return w
}

draw_raw :: proc(ctx: ^Context, x, y: int, text: string, style: Style) {
	set_cell(&ctx.buffer, x, y, text, style)
}

draw_line :: proc(ctx: ^Context, text: string, style: Style = DefaultStyle) {
	x := 0
	y := ctx.curr_line

	used_cols := set_cell(&ctx.buffer, x, y, text, style)

	// Clear remaining line
	for col in max(x + used_cols, 0) ..< ctx.buffer.width {
		put_cell(&ctx.buffer, col, y, Cell{char = ' ', style = style})
	}

	ctx.curr_line += 1
}


render_frame :: proc(ctx: ^Context) {
	render_buffer(ctx)
	ctx.curr_line = 0
}

@(private)
query_term_size :: proc(input, output: ^os.File) -> (TermSize, bool) {
	term_size, ok := get_term_size(i32(os.fd(output)))
	if !ok {
		term_size, ok = get_term_size(i32(os.fd(input)))
	}
	return term_size, ok && term_size.rows > 0 && term_size.cols > 0
}

// Moves to the start of `row` (0-based) and clears everything below
@(private)
clear_region :: proc(f: ^os.File, row: int) {
	move_cursor(f, 1, row + 1)
	os.write_string(f, "\x1b[J")
}

// Resizes the buffers when the terminal size changed. Returns true on resize.
@(private)
handle_resize :: proc(ctx: ^Context) -> bool {
	term_size, ok := query_term_size(ctx.input, ctx.output)
	if !ok {
		return false
	}

	if term_size.rows <= ctx.origin_y {
		// The terminal shrunk above the inline region, start over from the top
		ctx.origin_y = 0
	}
	height := term_size.rows - ctx.origin_y
	if term_size.cols == ctx.size.x && height == ctx.size.y {
		return false
	}

	destroy_buffer(&ctx.buffer)
	destroy_buffer(&ctx.back_buffer)
	ctx.buffer = init_buffer(term_size.cols, height)
	ctx.back_buffer = init_buffer(term_size.cols, height)
	ctx.size = {term_size.cols, height}

	// The terminal content is undefined after a resize (reflow), repaint everything
	reset_style(ctx.output)
	clear_region(ctx.output, ctx.origin_y)
	return true
}
