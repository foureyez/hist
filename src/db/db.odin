package db

import "core:log"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:time"

// History can contain secrets, so keep the db files private to the user.
DB_FILE_PERM :: 0o600

DB :: struct {
	log:      ^os.File,
	idx:      ^os.File,
	cmds:     [dynamic]Command,
	cmd_bulk: []byte,
}

Error :: enum {
	DBOpenFailed = 1,
	AddCmdFailed,
	UpdateCmdFailed,
}

// TODO: records are stored in host byte order
Command_Index :: struct #packed {
	offset:        u32,
	length:        u16,
	timestamp_sec: u32,
	duration_ms:   u32,
	exit_code:     u8,
}

@(private)
RECORD_SIZE :: i64(size_of(Command_Index))

Command :: struct {
	cmd:           string,
	timestamp_sec: u32,
	duration_ms:   u32,
	exit_code:     u8,
}

open :: proc(path: string) -> (^DB, Error) {
	log_path, lperr := filepath.join([]string{path, "histdb.log"}, context.temp_allocator)
	if lperr != nil {
		return nil, .DBOpenFailed
	}

	idx_path, iperr := filepath.join([]string{path, "histdb.idx"}, context.temp_allocator)
	if iperr != nil {
		return nil, .DBOpenFailed
	}

	// Files are not opened with .Append: on Linux pwrite() ignores the offset for
	// O_APPEND files, which would turn in-place index updates into appends.
	perm := os.perm(DB_FILE_PERM)
	log_file, lerr := os.open(log_path, {.Read, .Write, .Create}, perm)
	if lerr != nil {
		log.error(lerr)
		return nil, .DBOpenFailed
	}

	idx_file, ierr := os.open(idx_path, {.Read, .Write, .Create}, perm)
	if ierr != nil {
		log.error(ierr)
		os.close(log_file)
		return nil, .DBOpenFailed
	}

	// Tighten permissions of files created by older versions
	os.fchmod(log_file, perm)
	os.fchmod(idx_file, perm)

	db := new(DB)
	db.log = log_file
	db.idx = idx_file
	return db, nil
}

add_cmd :: proc(db: ^DB, cmd: string) -> (i64, Error) {
	if len(cmd) > int(max(u16)) {
		log.error("command length exceeds 65535 bytes; cannot add command")
		return 0, .AddCmdFailed
	}

	if !lock_file(db.idx) {
		log.error("unable to lock the idx file")
		return 0, .AddCmdFailed
	}
	defer unlock_file(db.idx)

	log_offset, oerr := os.file_size(db.log)
	if oerr != nil {
		log.error(oerr)
		return 0, .AddCmdFailed
	}

	if log_offset > i64(max(u32)) {
		log.error("log file exceeds 4GiB limit; cannot add command")
		return 0, .AddCmdFailed
	}

	if _, err := os.write_at(db.log, transmute([]u8)cmd, log_offset); err != nil {
		log.error(err)
		return 0, .AddCmdFailed
	}

	idx_file_size, ferr := os.file_size(db.idx)
	if ferr != nil {
		log.error(ferr)
		return 0, .AddCmdFailed
	}

	// Rounding down overwrites a partially written trailing record (e.g. after a crash)
	id := idx_file_size / RECORD_SIZE
	record := Command_Index {
		offset        = u32(log_offset),
		length        = u16(len(cmd)),
		timestamp_sec = u32(time.time_to_unix(time.now())),
	}

	if _, err := os.write_at(db.idx, record_bytes(&record), id * RECORD_SIZE); err != nil {
		log.error(err)
		return 0, .AddCmdFailed
	}

	return id, nil
}

update_cmd :: proc(db: ^DB, id: i64, duration_ms: u32, exit_code: u8) -> Error {
	if id < 0 {
		log.errorf("invalid command id: %d", id)
		return .UpdateCmdFailed
	}

	if !lock_file(db.idx) {
		log.error("unable to lock the idx file")
		return .UpdateCmdFailed
	}
	defer unlock_file(db.idx)

	record: Command_Index
	buf := record_bytes(&record)
	offset := id * RECORD_SIZE

	n, err := os.read_at(db.idx, buf, offset)
	if err != nil || i64(n) != RECORD_SIZE {
		log.errorf("unable to read command %d from the idx file: %v", id, err)
		return .UpdateCmdFailed
	}

	record.duration_ms = duration_ms
	record.exit_code = exit_code

	if _, werr := os.write_at(db.idx, buf, offset); werr != nil {
		log.errorf("unable to write to the idx file: %v", werr)
		return .UpdateCmdFailed
	}

	return nil
}

// Loads up to `limit` commands into db.cmds (newest first), skipping the `skip` most recent ones.
// db.cmds is left untouched when nothing could be loaded.
// Returns the time range of the loaded page and the total number of stored commands.
load_cmds :: proc(db: ^DB, skip, limit: int) -> (low_ts, high_ts: time.Time, total: int) {
	idx_size, serr := os.file_size(db.idx)
	if serr != nil {
		log.error(serr)
		return
	}

	// A partial trailing record is ignored
	total = int(idx_size / RECORD_SIZE)
	if skip < 0 || limit <= 0 || skip >= total {
		return
	}

	end := total - skip
	start := max(end - limit, 0)

	raw := make([]byte, i64(end - start) * RECORD_SIZE)
	defer delete(raw)
	n, rerr := os.read_at(db.idx, raw, i64(start) * RECORD_SIZE)
	if rerr != nil || n < len(raw) {
		log.errorf("unable to read the idx file: %v", rerr)
		return
	}

	records := slice.reinterpret([]Command_Index, raw)
	first := records[0]
	last := records[len(records) - 1]

	// Single bulk read: compute the byte span covering all commands
	// TODO: instead of single bulk read cap and paginate the load
	span_start := i64(first.offset)
	span_end := i64(last.offset) + i64(last.length)
	if span_end < span_start {
		log.error("corrupted index file: unexpected command offsets")
		return
	}

	bulk := make([]byte, span_end - span_start)
	bulk_n, bulk_err := os.read_at(db.log, bulk, span_start)
	if bulk_err != nil || bulk_n < len(bulk) {
		log.errorf("unable to read the log file: %v", bulk_err)
		delete(bulk)
		return
	}

	reset_cmds(db)
	db.cmd_bulk = bulk
	reserve(&db.cmds, len(records))

	// Records are stored oldest first, walk backwards so the newest come first
	#reverse for record in records {
		lo := i64(record.offset) - span_start
		hi := lo + i64(record.length)
		if lo < 0 || hi > i64(len(bulk)) {
			log.error("corrupted index file: command range out of bounds")
			continue
		}

		append(
			&db.cmds,
			Command {
				cmd = string(bulk[lo:hi]),
				timestamp_sec = record.timestamp_sec,
				duration_ms = record.duration_ms,
				exit_code = record.exit_code,
			},
		)
	}

	low_ts = time.unix(i64(first.timestamp_sec), 0)
	high_ts = time.unix(i64(last.timestamp_sec), 0)
	log.infof("loaded %d commands: %v — %v", len(records), low_ts, high_ts)
	return
}

search_cmd :: proc(db: ^DB, result: ^[dynamic]Command, query: string = {}, limit := 100) {
	clear(result)

	// The bitap mask only supports MAX_QUERY_LEN bytes
	query := query
	if len(query) > MAX_QUERY_LEN {
		query = query[:MAX_QUERY_LEN]
	}

	mask := prepare_mask(query)
	for entry in db.cmds {
		if fuzzy_search(entry.cmd, query, mask) {
			append(result, entry)
			if limit != -1 && len(result) >= limit {
				return
			}
		}
	}
}

close :: proc(db: ^DB) {
	if db == nil {
		return
	}

	reset_cmds(db)
	delete(db.cmds)

	if db.log != nil {
		os.close(db.log)
	}

	if db.idx != nil {
		os.close(db.idx)
	}
	free(db)
}

@(private)
reset_cmds :: proc(db: ^DB) {
	delete(db.cmd_bulk)
	db.cmd_bulk = nil
	clear(&db.cmds)
}

@(private)
record_bytes :: proc(record: ^Command_Index) -> []byte {
	return slice.bytes_from_ptr(record, size_of(Command_Index))
}
