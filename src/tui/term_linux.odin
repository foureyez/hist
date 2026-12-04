#+build linux
package tui

import "core:os"
import "core:sys/linux"
import "core:sys/posix"

get_term_size :: proc(fd: i32) -> (TermSize, bool) {
	winsize :: struct {
		row, col, xpixel, ypixel: u16,
	}

	ws := winsize{}
	res := linux.ioctl(linux.Fd(fd), linux.TIOCGWINSZ, cast(uintptr)&ws)

	if res != 0 {
		return TermSize{0, 0}, false
	}

	return TermSize{rows = int(ws.row), cols = int(ws.col)}, true
}

has_input :: proc(file: ^os.File, timeout_msec: int) -> bool {
	pfd: posix.pollfd
	pfd.fd = posix.FD(os.fd(file))
	pfd.events = {.IN}

	// Timeout 0 means return immediately (don't block), -1 blocks
	ret := posix.poll(&pfd, 1, i32(timeout_msec))
	return ret > 0 && .IN in pfd.revents
}
