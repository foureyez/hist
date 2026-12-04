package main

import "cli"
import "core:os"

zsh_init := #load("../shell/hist.zsh")

init_cmd :: proc(args: []string) -> ^cli.Error {
	if len(args) == 0 {
		return cli.error("'shell' required")
	}

	shell := args[0]
	switch shell {
	case "zsh":
		os.write(os.stdout, zsh_init)
		os.write_string(os.stdout, "bindkey -M emacs '^r' hist-search\n")
		os.write_string(os.stdout, "bindkey -M viins '^r' hist-search\n")
	case:
		return cli.error("shell not supported")
	}
	return nil
}
