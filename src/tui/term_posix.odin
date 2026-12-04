#+build darwin, linux
package tui

import "core:os"
import "core:sys/posix"

// Store the original settings to restore them when the app exits
@(private)
orig_termios: posix.termios

TermSize :: struct {
	rows: int,
	cols: int,
}

// `file` should be the actual terminal (e.g. /dev/tty) since the cli can be invoked as a zsh plugin.
// This guarantees you are configuring the actual physical terminal the user is typing into, regardless of how Zsh pipes the input/output.
enable_raw_mode :: proc(file: ^os.File) -> bool {
	fd := posix.FD(os.fd(file))
	if posix.tcgetattr(fd, &orig_termios) != .OK {
		return false
	}

	raw := orig_termios

	// ICRNL: Fix CTRL+M handling
	// IXON: Disable CTRL+S/CTRL+Q flow control
	raw.c_iflag -= {.ICRNL, .IXON}

	// OPOST: Turn off output processing (newline translation)
	raw.c_oflag -= {.OPOST}

	// ECHO: Turn off echoing typed keys
	// ICANON: Turn off canonical mode (read byte-by-byte)
	// ISIG: Turn off CTRL+C/CTRL+Z signals (optional, be careful!)
	raw.c_lflag -= {.ECHO, .ICANON, .ISIG} // Remove ISIG if you want CTRL+C to kill app

	// 3. Apply new attributes
	return posix.tcsetattr(fd, .TCSAFLUSH, &raw) == .OK
}

disable_raw_mode :: proc(file: ^os.File) {
	posix.tcsetattr(posix.FD(os.fd(file)), .TCSAFLUSH, &orig_termios)
}
