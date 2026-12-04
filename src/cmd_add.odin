package main

import "cli"
import "core:fmt"
import "core:strconv"
import "db"


add_start_cmd :: proc(args: []string) -> ^cli.Error {
	if len(args) < 1 {
		return cli.error("'cmd' required")
	}

	cmd := args[0]
	id, err := db.add_cmd(dbh, cmd)
	if err != nil {
		// Print nothing on stdout so the shell hook doesn't get a bogus id
		return cli.error("unable to add the command to history")
	}
	fmt.println(id)
	return nil
}

add_end_cmd :: proc(args: []string) -> ^cli.Error {
	if len(args) < 2 {
		return cli.error("'id', 'exit_code', ['duration'] required")
	}

	id, id_ok := strconv.parse_i64_of_base(args[0], 10)
	exit_code, exit_ok := strconv.parse_int(args[1], 10)
	if !id_ok || !exit_ok {
		return cli.error("'id' and 'exit_code' must be integers")
	}

	// Duration is optional since the shell can't always measure it
	duration_ms: u64
	if len(args) >= 3 && args[2] != "" {
		ok: bool
		duration_ms, ok = strconv.parse_u64(args[2], 10)
		if !ok {
			return cli.error("'duration' must be a non-negative integer")
		}
	}

	if db.update_cmd(dbh, id, u32(min(duration_ms, u64(max(u32)))), u8(clamp(exit_code, 0, 255))) != nil {
		return cli.error("unable to update the command in history")
	}
	return nil
}
