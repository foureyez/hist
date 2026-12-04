package main

import "cli"
import "core:log"
import "core:mem"
import "core:os"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import "db"
import "tui"

style_cmd_highlighted := tui.Style {
	fg = tui.White,
	bg = tui.DarkGreen,
}

style_cmd_default := tui.Style {
	fg = tui.White,
	bg = tui.NoColor,
}

style_cmd_err := tui.Style {
	fg = tui.Red,
	bg = tui.NoColor,
}

DEFAULT_LOAD_LIMIT :: 100000

search_table_cols := [?]tui.Column {
	{name = "Command", align = .Left},
	{name = "When", align = .Right, width = 12},
	{name = "Duration", align = .Right, width = 10},
}

Search_Model :: struct {
	cmds:          [dynamic]db.Command,
	query:         strings.Builder,
	line_buf:      strings.Builder,
	table:         tui.Table,
	table_arena:   mem.Dynamic_Arena,
	// Number of most recent commands skipped by the loaded page
	curr_load_idx: int,
	total_cmds:    int,
	low_ts:        time.Time,
	high_ts:       time.Time,
	// Inside a bracketed paste
	pasting:       bool,
}


search_cmd :: proc(args: []string) -> ^cli.Error {
	start_query := os.get_env_alloc("HIST_QUERY", context.temp_allocator)
	tty, tferr := os.open("/dev/tty", {.Read, .Write})
	if tferr != nil {
		log.error(tferr)
		return cli.error("unable to open /dev/tty")
	}
	defer os.close(tty)

	ctx, err := tui.new_tui({.FULLSCREEN}, input = tty)
	if err != nil {
		log.error(err)
		return cli.error("unable to initialize the terminal")
	}

	model := Search_Model{}
	search_init(ctx, &model, start_query)
	defer search_cleanup(ctx, &model)

	result := search_update(ctx, &model)
	if len(result) > 0 {
		os.write_string(os.stdout, result)
	}
	return nil
}

search_cleanup :: proc(ctx: ^tui.Context, m: ^Search_Model) {
	tui.cleanup(ctx)
	delete(m.cmds)
	strings.builder_destroy(&m.query)
	strings.builder_destroy(&m.line_buf)
	tui.table_destroy(&m.table)
	mem.dynamic_arena_destroy(&m.table_arena)
}

search_init :: proc(ctx: ^tui.Context, m: ^Search_Model, start_query: string) {
	strings.builder_init(&m.query)
	strings.builder_init(&m.line_buf)
	mem.dynamic_arena_init(&m.table_arena)

	m.table = tui.table_new(
		search_table_cols[:],
		style_cmd_highlighted,
		border_set = tui.ASCII_BORDERS,
		flags = {.SHOW_HEADERS, .SHOW_BORDERS},
		height = ctx.size.y - 2,
	)

	for r in start_query {
		append_query_rune(m, r)
	}
	load_page(ctx, m, 0)
}

search_update :: proc(ctx: ^tui.Context, m: ^Search_Model) -> string {
	for {
		event := tui.poll_event(ctx)
		#partial switch e in event {
		case tui.ResizeEvent:
			// Command column width depends on the terminal width, keep the selection
			sel := m.table.selected
			m.table.height = ctx.size.y - 2
			rebuild_table(ctx, m)
			m.table.selected = sel
		case tui.TypeEvent:
			#partial switch e.key.type {
			case .Char:
				if append_query_rune(m, e.key.char) {
					refresh_search(ctx, m)
				}
			case .Enter, .Tab:
				// Newlines and tabs inside a pasted text become part of the query
				if m.pasting {
					if append_query_rune(m, ' ') {
						refresh_search(ctx, m)
					}
				} else if e.key.type == .Enter {
					sel := m.table.selected
					if sel >= 0 && sel < len(m.cmds) {
						return m.cmds[sel].cmd
					}
				}
			case .Paste_Start:
				m.pasting = true
			case .Paste_End:
				m.pasting = false
			case .Backspace:
				strings.pop_rune(&m.query)
				refresh_search(ctx, m)
			case .Up:
				tui.table_select_up(&m.table)
			case .Down:
				tui.table_select_down(&m.table)
			case .Ctrl:
				switch e.key.char {
				case 'c':
					return ""
				case 'r':
					// Load next (older) page records in db
					if m.curr_load_idx + DEFAULT_LOAD_LIMIT < m.total_cmds {
						load_page(ctx, m, m.curr_load_idx + DEFAULT_LOAD_LIMIT)
					}
				case 'g':
					// Load prev (newer) page records in db
					if m.curr_load_idx > 0 {
						load_page(ctx, m, max(m.curr_load_idx - DEFAULT_LOAD_LIMIT, 0))
					}
				}
			case .Esc:
				return ""
			}
		}
		search_view(ctx, m)
		tui.render_frame(ctx)
	}
}

// Only support query string upto db.MAX_QUERY_LEN bytes since the fuzzy search mask supports upto that length
append_query_rune :: proc(m: ^Search_Model, r: rune) -> bool {
	if strings.builder_len(m.query) + utf8.rune_size(r) > db.MAX_QUERY_LEN {
		return false
	}
	strings.write_rune(&m.query, r)
	return true
}

load_page :: proc(ctx: ^tui.Context, m: ^Search_Model, skip: int) {
	low_ts, high_ts, total := db.load_cmds(dbh, skip, DEFAULT_LOAD_LIMIT)
	m.total_cmds = total
	if skip < total {
		m.curr_load_idx = skip
		m.low_ts, m.high_ts = low_ts, high_ts
	}
	// and filter the new cmds
	refresh_search(ctx, m)
}

refresh_search :: proc(ctx: ^tui.Context, m: ^Search_Model) {
	db.search_cmd(dbh, &m.cmds, strings.to_string(m.query))
	rebuild_table(ctx, m)
}

search_view :: proc(ctx: ^tui.Context, m: ^Search_Model) {
	draw_query(ctx, m)
	draw_cmds(ctx, m)
	draw_footer(ctx, m)
}

draw_query :: proc(ctx: ^tui.Context, m: ^Search_Model) {
	strings.builder_reset(&m.line_buf)
	strings.write_string(&m.line_buf, "> ")
	strings.write_string(&m.line_buf, strings.to_string(m.query))
	tui.draw_line(ctx, strings.to_string(m.line_buf))
}

draw_cmds :: proc(ctx: ^tui.Context, m: ^Search_Model) {
	tui.table_draw(ctx, &m.table)
}

rebuild_table :: proc(ctx: ^tui.Context, m: ^Search_Model) {
	tui.table_clear(&m.table)
	mem.dynamic_arena_free_all(&m.table_arena)
	arena_allocator := mem.dynamic_arena_allocator(&m.table_arena)
	cmd_width := tui.table_column_widths(&m.table, ctx.size.x)[0]
	for entry in m.cmds {
		strings.builder_reset(&m.line_buf)
		cmd := get_cmd_string(&m.line_buf, entry.cmd, cmd_width)
		cmd_str := strings.clone(cmd, arena_allocator)

		strings.builder_reset(&m.line_buf)
		humanize_time_sb(&m.line_buf, entry.timestamp_sec)
		time_str := strings.clone(strings.to_string(m.line_buf), arena_allocator)

		strings.builder_reset(&m.line_buf)
		humanize_duration_sb(&m.line_buf, entry.duration_ms)
		dur_str := strings.clone(strings.to_string(m.line_buf), arena_allocator)

		style := entry.exit_code > 0 ? style_cmd_err : style_cmd_default
		tui.table_add_row(&m.table, style, cmd_str, time_str, dur_str)
	}
}

draw_footer :: proc(ctx: ^tui.Context, m: ^Search_Model) {
	strings.builder_reset(&m.line_buf)
	strings.write_byte(&m.line_buf, '[')
	write_datetime_sb(&m.line_buf, m.low_ts)
	strings.write_string(&m.line_buf, " — ")
	write_datetime_sb(&m.line_buf, m.high_ts)
	strings.write_byte(&m.line_buf, ']')
	range_str := strings.to_string(m.line_buf)
	tui.draw_raw(ctx, 0, ctx.size.y - 1, range_str, style_cmd_highlighted)

	// Only show the version when it doesn't overlap the time range
	version_str := "hist:version: " + VERSION
	meta_x := ctx.size.x - tui.string_width(version_str)
	if meta_x > tui.string_width(range_str) {
		tui.draw_raw(ctx, meta_x, ctx.size.y - 1, version_str, style_cmd_highlighted)
	}
}

CMD_ELLIPSIS :: "..."

// Writes a single line, terminal safe, representation of `cmd` that fits in `max_width` columns.
// Control chars are replaced so stored escape sequences can't be interpreted by the terminal.
get_cmd_string :: proc(sb: ^strings.Builder, cmd: string, max_width: int) -> string {
	limit := max(max_width - len(CMD_ELLIPSIS), 0)
	// Byte length of the builder when the text first went past `limit`
	cut := -1
	width := 0

	for r in strings.trim_right_space(cmd) {
		repl := ""
		switch {
		case r == '\n':
			repl = " ⏎ "
		case r == '\t':
			repl = " "
		case r < 0x20 || (r >= 0x7f && r < 0xa0):
			repl = "?"
		}
		w := repl == "" ? tui.rune_width(r) : tui.string_width(repl)

		if width + w > max_width {
			if cut >= 0 {
				resize(&sb.buf, cut)
			}
			strings.write_string(sb, CMD_ELLIPSIS)
			break
		}
		if cut < 0 && width + w > limit {
			cut = len(sb.buf)
		}

		if repl == "" {
			strings.write_rune(sb, r)
		} else {
			strings.write_string(sb, repl)
		}
		width += w
	}
	return strings.to_string(sb^)
}
