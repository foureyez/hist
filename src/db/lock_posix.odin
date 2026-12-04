#+build darwin, linux
package db

import "core:os"
import "core:sys/posix"

// Advisory whole-file write lock so concurrent shells don't interleave appends.
@(private)
lock_file :: proc(f: ^os.File) -> bool {
	fl := posix.flock {
		l_type = .WRLCK,
	}
	for {
		if posix.fcntl(posix.FD(os.fd(f)), .SETLKW, &fl) != -1 do return true
		if posix.errno() != .EINTR do return false
	}
}

@(private)
unlock_file :: proc(f: ^os.File) {
	fl := posix.flock {
		l_type = .UNLCK,
	}
	posix.fcntl(posix.FD(os.fd(f)), .SETLK, &fl)
}
