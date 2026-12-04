package db

import "core:fmt"
import "core:log"
import "core:os"
import "core:path/filepath"
import "core:testing"

@(private = "file")
open_temp_db :: proc(t: ^testing.T) -> (dbh: ^DB, dir: string) {
	tmp, terr := os.make_directory_temp("", "hist_test_*", context.allocator)
	testing.expect_value(t, terr, nil)
	db, err := open(tmp)
	testing.expect_value(t, err, nil)
	return db, tmp
}

@(private = "file")
close_temp_db :: proc(dbh: ^DB, dir: string) {
	close(dbh)
	os.remove_all(dir)
	delete(dir)
}

@(test)
test_add_update_load :: proc(t: ^testing.T) {
	dbh, dir := open_temp_db(t)
	defer close_temp_db(dbh, dir)

	for i in 0 ..< 10 {
		id, err := add_cmd(dbh, fmt.tprintf("command%d", i))
		testing.expect_value(t, err, nil)
		testing.expect_value(t, id, i64(i))
	}
	testing.expect_value(t, update_cmd(dbh, 3, 1500, 2), nil)
	{
		// Expected failures log errors, which would fail the test
		context.logger = log.nil_logger()
		testing.expect(t, update_cmd(dbh, 100, 1, 1) != nil, "update of unknown id must fail")
		testing.expect(t, update_cmd(dbh, -1, 1, 1) != nil, "update of negative id must fail")
	}

	_, _, total := load_cmds(dbh, 0, 100)
	testing.expect_value(t, total, 10)
	testing.expect_value(t, len(dbh.cmds), 10)
	// Newest first
	testing.expect_value(t, dbh.cmds[0].cmd, "command9")
	testing.expect_value(t, dbh.cmds[9].cmd, "command0")
	testing.expect_value(t, dbh.cmds[6].cmd, "command3")
	testing.expect_value(t, dbh.cmds[6].duration_ms, 1500)
	testing.expect_value(t, dbh.cmds[6].exit_code, 2)
}

@(test)
test_load_paging :: proc(t: ^testing.T) {
	dbh, dir := open_temp_db(t)
	defer close_temp_db(dbh, dir)

	for i in 0 ..< 10 {
		add_cmd(dbh, fmt.tprintf("command%d", i))
	}

	// First page holds the most recent commands
	load_cmds(dbh, 0, 4)
	testing.expect_value(t, len(dbh.cmds), 4)
	testing.expect_value(t, dbh.cmds[0].cmd, "command9")
	testing.expect_value(t, dbh.cmds[3].cmd, "command6")

	// Last partial page
	load_cmds(dbh, 8, 4)
	testing.expect_value(t, len(dbh.cmds), 2)
	testing.expect_value(t, dbh.cmds[0].cmd, "command1")
	testing.expect_value(t, dbh.cmds[1].cmd, "command0")

	// Out of range keeps the previous page
	load_cmds(dbh, 10, 4)
	testing.expect_value(t, len(dbh.cmds), 2)
}

@(test)
test_partial_record_recovery :: proc(t: ^testing.T) {
	dbh, dir := open_temp_db(t)
	defer close_temp_db(dbh, dir)

	add_cmd(dbh, "first")
	// Simulate a crash mid-write of the index
	size, _ := os.file_size(dbh.idx)
	os.write_at(dbh.idx, []byte{1, 2, 3}, size)

	_, _, total := load_cmds(dbh, 0, 10)
	testing.expect_value(t, total, 1)
	testing.expect_value(t, len(dbh.cmds), 1)

	id, err := add_cmd(dbh, "second")
	testing.expect_value(t, err, nil)
	testing.expect_value(t, id, 1)

	load_cmds(dbh, 0, 10)
	testing.expect_value(t, len(dbh.cmds), 2)
	testing.expect_value(t, dbh.cmds[0].cmd, "second")
}

@(test)
test_search :: proc(t: ^testing.T) {
	dbh, dir := open_temp_db(t)
	defer close_temp_db(dbh, dir)

	add_cmd(dbh, "git status")
	add_cmd(dbh, "ls -la")
	add_cmd(dbh, "git commit -m test")
	load_cmds(dbh, 0, 10)

	result: [dynamic]Command
	defer delete(result)

	search_cmd(dbh, &result, "gt")
	testing.expect_value(t, len(result), 2)
	testing.expect_value(t, result[0].cmd, "git commit -m test")

	// Overlong queries must not panic or overflow the mask
	long_query: [MAX_QUERY_LEN + 10]byte
	for &b in long_query do b = 'x'
	search_cmd(dbh, &result, string(long_query[:]))
	testing.expect_value(t, len(result), 0)
}

@(test)
test_file_permissions :: proc(t: ^testing.T) {
	dbh, dir := open_temp_db(t)
	defer close_temp_db(dbh, dir)

	idx_path, _ := filepath.join({dir, "histdb.idx"}, context.temp_allocator)
	fi, err := os.stat(idx_path, context.temp_allocator)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, fi.mode & os.Permissions_All, os.perm(DB_FILE_PERM))
}
