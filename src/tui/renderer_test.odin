package tui

import "core:os"
import "core:strings"
import "core:testing"

// Builds a context that renders into a temp file instead of a terminal
@(private = "file")
test_context :: proc(t: ^testing.T, w, h: int) -> ^Context {
	f, err := os.create_temp_file("", "hist_tui_test_*")
	testing.expect_value(t, err, nil)

	ctx := new(Context)
	ctx.output = f
	ctx.buffer = init_buffer(w, h)
	ctx.back_buffer = init_buffer(w, h)
	ctx.size = {w, h}
	strings.builder_init(&ctx.buffer_string)
	return ctx
}

@(private = "file")
destroy_test_context :: proc(ctx: ^Context) {
	name := os.name(ctx.output)
	os.close(ctx.output)
	os.remove(name)
	destroy_buffer(&ctx.buffer)
	destroy_buffer(&ctx.back_buffer)
	strings.builder_destroy(&ctx.buffer_string)
	free(ctx)
}

// Renders a frame and returns the bytes that were sent to the terminal
@(private = "file")
render :: proc(ctx: ^Context) -> string {
	render_frame(ctx)
	return strings.to_string(ctx.buffer_string)
}

@(test)
test_style_is_reset_between_frames :: proc(t: ^testing.T) {
	ctx := test_context(t, 4, 1)
	defer destroy_test_context(ctx)

	green := Style{fg = White, bg = DarkGreen}
	draw_raw(ctx, 0, 0, "ab", NoStyle)
	draw_raw(ctx, 3, 0, "x", green)
	render(ctx)

	// Only the unstyled cell changes, the terminal still has the green style active
	clear_buffer(&ctx.buffer)
	draw_raw(ctx, 0, 0, "zb", NoStyle)
	draw_raw(ctx, 3, 0, "x", green)
	out := render(ctx)
	testing.expectf(t, strings.contains(out, "\x1b[39;49m"), "style not re-emitted: %q", out)
}

@(test)
test_wide_runes_take_two_columns :: proc(t: ^testing.T) {
	ctx := test_context(t, 6, 1)
	defer destroy_test_context(ctx)

	n := set_cell(&ctx.buffer, 0, 0, "a界b", NoStyle)
	testing.expect_value(t, n, 4)
	testing.expect_value(t, ctx.buffer.cells[1].char, '界')
	testing.expect_value(t, ctx.buffer.cells[2].char, WIDE_CONT)
	testing.expect_value(t, ctx.buffer.cells[3].char, 'b')

	out := render(ctx)
	// 'b' directly follows the wide rune, the terminal cursor already is at column 4
	testing.expectf(t, strings.contains(out, "a界b"), "unexpected output: %q", out)
	testing.expect(t, !strings.contains(out, "\uFFFD"), "continuation cell must not be emitted")

	// Overwriting half of a wide rune must blank the other half
	clear_buffer(&ctx.buffer)
	set_cell(&ctx.buffer, 0, 0, "a界b", NoStyle)
	set_cell(&ctx.buffer, 2, 0, "c", NoStyle)
	testing.expect_value(t, ctx.buffer.cells[1].char, ' ')
	testing.expect_value(t, ctx.buffer.cells[2].char, 'c')
	out = render(ctx)
	testing.expectf(t, strings.contains(out, " c"), "unexpected output: %q", out)
}

@(test)
test_wide_rune_at_right_edge :: proc(t: ^testing.T) {
	ctx := test_context(t, 3, 1)
	defer destroy_test_context(ctx)

	set_cell(&ctx.buffer, 0, 0, "ab界", NoStyle)
	testing.expect_value(t, ctx.buffer.cells[2].char, ' ')
}

@(test)
test_control_and_zero_width_runes :: proc(t: ^testing.T) {
	ctx := test_context(t, 8, 1)
	defer destroy_test_context(ctx)

	// ESC must never reach the terminal, combining marks take no column
	n := set_cell(&ctx.buffer, 0, 0, "a\x1b[31me\u0301", NoStyle)
	// a ? [ 3 1 m e
	testing.expect_value(t, n, 7)
	out := render(ctx)
	testing.expectf(t, !strings.contains(out, "\x1b[31m"), "control char leaked: %q", out)
	testing.expect_value(t, ctx.buffer.cells[1].char, '?')
	testing.expect_value(t, ctx.buffer.cells[6].char, 'e')
	testing.expect_value(t, ctx.buffer.cells[7].char, ' ')
}

@(test)
test_cursor_moves_after_line_end :: proc(t: ^testing.T) {
	ctx := test_context(t, 2, 2)
	defer destroy_test_context(ctx)

	set_cell(&ctx.buffer, 0, 0, "ab", NoStyle)
	set_cell(&ctx.buffer, 0, 1, "cd", NoStyle)
	out := render(ctx)
	// Don't rely on auto-wrap: explicitly move to the next row
	testing.expectf(t, strings.contains(out, "\x1b[2;1H"), "missing cursor move: %q", out)
}

@(test)
test_draw_line_pads_by_width :: proc(t: ^testing.T) {
	ctx := test_context(t, 5, 1)
	defer destroy_test_context(ctx)

	style := Style{fg = White, bg = DarkGreen}
	draw_line(ctx, "界", style)
	testing.expect_value(t, ctx.buffer.cells[2].char, ' ')
	testing.expect_value(t, ctx.buffer.cells[4].style, style)
}

@(test)
test_table_cell_width :: proc(t: ^testing.T) {
	sb: strings.Builder
	defer strings.builder_destroy(&sb)

	cols := []Column{{name = "c", align = .Left, width = 4}}
	tbl := table_new(cols, NoStyle)
	defer table_destroy(&tbl)
	table_add_row(&tbl, NoStyle, "界界界")

	ctx := test_context(t, 4, 1)
	defer destroy_test_context(ctx)
	table_draw(ctx, &tbl)
	// 4 columns hold exactly 2 wide runes
	testing.expect_value(t, ctx.buffer.cells[0].char, '界')
	testing.expect_value(t, ctx.buffer.cells[2].char, '界')
}
