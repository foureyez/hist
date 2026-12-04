package cli

import "base:runtime"
import "core:fmt"
import "core:log"
import "core:os"
import "core:slice"

Flag_Type :: enum {
	Bool,
	String,
	Int,
}

Error :: struct {
	message: string,
}

Flag :: struct {
	name:        string,
	short_name:  string,
	description: string,
	type:        Flag_Type,
	value:       any,
}

Action_Err :: proc(args: []string) -> ^Error
Action_Void :: proc(args: []string)

Command_Proc :: union {
	Action_Err,
	Action_Void,
}

Command :: struct {
	name:        string,
	description: string,
	action:      Command_Proc,
	subcommands: map[string]Command,
	flags:       map[string]Flag,
}

Cli :: struct {
	app_name:  string,
	commands:  map[string]Command,
	allocator: runtime.Allocator,
}

create :: proc(allocator: runtime.Allocator) -> ^Cli {
	cli := new(Cli, allocator)
	cli.allocator = allocator
	cli.commands = make(map[string]Command, allocator)
	return cli
}

destroy :: proc(cli: ^Cli) {
	for _, cmd in cli.commands {
		for _, sub in cmd.subcommands {
			delete(sub.flags)
		}
		delete(cmd.subcommands)
		delete(cmd.flags)
	}
	delete(cli.commands)
	free(cli, cli.allocator)
}


add_subcommand :: proc(cli: ^Cli, parent_name, name, description: string, action: Command_Proc) {
	cmd := Command {
		name        = name,
		description = description,
		action      = action,
		flags       = make(map[string]Flag, cli.allocator),
	}
	parent, ok := &cli.commands[parent_name]
	if !ok {
		log.fatalf("Unknown parent command '%s' for subcommand '%s'", parent_name, name)
	}
	parent.subcommands[name] = cmd
}

add_command :: proc(cli: ^Cli, name, description: string, action: Command_Proc) {
	cmd := Command {
		name        = name,
		description = description,
		action      = action,
		subcommands = make(map[string]Command, cli.allocator),
		flags       = make(map[string]Flag, cli.allocator),
	}
	cli.commands[name] = cmd
}

cli_add_flag :: proc(
	cmd: ^Command,
	name: string,
	short_name: string,
	description: string,
	value: any,
) {
	flag: Flag
	flag.name = name
	flag.short_name = short_name
	flag.description = description
	flag.value = value

	switch v in value {
	case bool:
		flag.type = .Bool
	case string:
		flag.type = .String
	case int:
		flag.type = .Int
	case:
		panic("invalid flag type")
	}
	cmd.flags[name] = flag
}


cli_print_help :: proc(cli: ^Cli, out: ^os.File = os.stdout) {
	fmt.fprintf(out, "Usage: %s <command> [flags]\n\n", cli.app_name)
	fmt.fprintln(out, "Available commands:")

	names := make([]string, len(cli.commands), context.temp_allocator)
	i := 0
	for name in cli.commands {
		names[i] = name
		i += 1
	}
	slice.sort(names)
	for name in names {
		fmt.fprintf(out, "  %-15s %s\n", name, cli.commands[name].description)
	}
	fmt.fprintln(out, "\nRun '<command> --help' for more information on a specific command.")
}

cli_print_command_help :: proc(cli: ^Cli, cmd: Command) {
	fmt.printf("Usage: %s %s [flags]\n\n", cli.app_name, cmd.name)
	fmt.printf("%s\n\n", cmd.description)
	if len(cmd.flags) > 0 {
		fmt.println("Flags:")
		for _, flag in cmd.flags {
			short_str := ""
			if flag.short_name != "" {
				short_str = fmt.tprintf("-%s, ", flag.short_name)
			}
			fmt.printf("  %s--%-15s %s\n", short_str, flag.name, flag.description)
		}
	}
}

// Runs the command selected by os.args and returns the process exit code
cli_run :: proc(cli: ^Cli) -> (exit_code: int) {
	args := os.args
	if len(args) > 0 {
		cli.app_name = args[0]
	}

	if len(args) < 2 {
		cli_print_help(cli)
		return 0
	}

	command_name := args[1]

	if command_name == "help" || command_name == "--help" || command_name == "-h" {
		cli_print_help(cli)
		return 0
	}

	command, ok := &cli.commands[command_name]
	if !ok {
		fmt.eprintf("Error: Unknown command '%s'\n\n", command_name)
		cli_print_help(cli, os.stderr)
		return 1
	}

	final_command := command^
	arg_index := 2
	for arg_index < len(args) {
		curr_arg := args[arg_index]
		subcommand, sub_ok := &final_command.subcommands[curr_arg]
		if !sub_ok {
			break
		}
		final_command = subcommand^
		arg_index += 1
	}

	if final_command.action != nil {
		switch execute in final_command.action {
		case Action_Void:
			execute(args[arg_index:])
		case Action_Err:
			// Errors go to stderr: stdout of some commands is captured by the shell (e.g. `add start`)
			if err := execute(args[arg_index:]); err != nil {
				fmt.eprintfln("Error: %s", err.message)
				cli_print_help(cli, os.stderr)
				free(err)
				return 1
			}
		}
	}
	return 0
}

error :: proc(msg: string) -> ^Error {
	err := new(Error)
	err.message = msg
	return err
}

