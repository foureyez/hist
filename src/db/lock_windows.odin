#+build windows
package db

import "core:os"

// TODO: implement with LockFileEx
@(private)
lock_file :: proc(f: ^os.File) -> bool {
	return true
}

@(private)
unlock_file :: proc(f: ^os.File) {}
