#+build  darwin
package tui

import "core:c"
import "core:os"
import "core:sys/darwin"
import "core:sys/posix"

get_term_size :: proc(fd: i32) -> (TermSize, bool) {
	winsize :: struct {
		row, col, xpixel, ypixel: u16,
	}

	ws := winsize{}
	res := darwin.syscall_ioctl(fd, darwin.TIOCGWINSZ, &ws)
	if res != 0 {
		return TermSize{0, 0}, false
	}

	return TermSize{rows = int(ws.row), cols = int(ws.col)}, true
}

has_input :: proc(file: ^os.File, timeout_msec: int) -> bool {
	fd := posix.FD(os.fd(file))
	if fd < 0 {
		return false
	}

	readfds := posix.fd_set{}
	posix.FD_ZERO(&readfds)
	posix.FD_SET(fd, &readfds)

	timeout_ptr: ^posix.timeval
	if timeout_msec >= 0 {
		tv := posix.timeval {
			tv_sec  = cast(posix.time_t)(timeout_msec / 1000),
			tv_usec = cast(posix.suseconds_t)((timeout_msec % 1000) * 1000),
		}
		timeout_ptr = &tv
	}

	// posix.poll() was returning NVAL for tty fd
	// got the suggestion to use select instead for darwin since poll
	// has issues with tty device.
	ret := posix.select(c.int(fd + 1), &readfds, nil, nil, timeout_ptr)
	if ret <= 0 {
		return false
	}

	return posix.FD_ISSET(fd, &readfds)
}
