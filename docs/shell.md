# The shell, reworked

Diego, 29 November 2026: "i feel our terminal shell is really basic...
launch a rework of our bash-inspired shell so it can actually be used for
real work. take the best from bash, c shell, z shell and make it great!"

**In short.** The prompt was a Lua REPL with a dozen commands in front of
it: words split on spaces, no variables, no `;`, no pipes, no
redirection, no globbing, one editing key (backspace) and thirty-two lines
of up-arrow. This is a shell in the Bourne family - a lexer that keeps
quotes, a parser that makes a tree, expansion in the order every Bourne
shell keeps, `if`/`for`/`while`/functions, pipes and redirection carried
by the shell itself, csh's history and directory stack, zsh's prompt
escapes, `**` and history search, and a readline-style line editor - and
it is still the Lua REPL it was: `2 + 2` and `fs.list("/Home")` are Lua,
and which language a line is in is decided by which of the two can read
it. It is a library, `user/lib/shell/`, held by a host test of 787 checks
(`tools/test_shell.lua`), and runs nothing itself: init's `shell_main` and
the Terminal each hand it the namespace, the console and a function that
starts a program.

**Where it stands.** S1-S3 and S5 are built (0.12.144): the machine's
prompt is the library, pipes and redirects run, programs read their input.
S6's integer division is built. **S4, `case` and here-documents, S7's
pipes side by side and the Terminal on the library are built** (0.12.156,
`testing.md` 18.1063): `head` and `grep` read a pipe a line at a time
(`files.input_lines`), so `./forever.lua | head -n 3` prints three lines
and the prompt comes back.

---

## Part 1: the feature set

What a person can do with it, and where each came from. **Built** means in
the library and held by the host test; **needs the hook-up** means built
here but reaching the machine only once *For the main session* is done;
**designed** means written down and not built.

### Words and quoting

| | | from |
|---|---|---|
| `'single'` - nothing inside is special | built | sh |
| `"double"` - `$`, `\` and `` ` `` are; nothing splits, nothing globs | built | sh |
| `\x` outside quotes - the character itself | built | sh |
| `'it'\''s'` - a single quote inside single quotes, the sh way | built | sh |
| `# comment`, at a word's start | built | sh |
| a line ending in `\` goes on to the next | built | sh |
| an unfinished line (open quote, `if` with no `fi`, `a |`) asks for more with `PS2` | built | sh |

### Expansion, in this order

| | | from |
|---|---|---|
| `{a,b,c}`, `{1..10}`, `{10..0..5}`, `{a..e}`, nested | built | csh, bash |
| `~`, `~/x` | built | csh |
| `$x`, `${x}`, `${x:-default}`, `${x:=default}`, `${x:+alt}`, `${x:?why}`, `${#x}`, and without the colon | built | sh |
| `$?`, `$#`, `$0`, `$1`-`$9`, `"$@"` (each whole), `$*` | built | sh |
| a Lua global with a plain value is a variable: `n = #fs.list("/Home")`, then `echo $n` | built | Kosmos |
| `$(command)` - what it printed, trailing newlines off, nested | built | ksh, bash |
| `$((1 + n))` - integer arithmetic with C's operators, `**`, `?:`, `+=` and `n++`, names standing for their numbers (`arith.lua`) | built | ksh, bash |
| an unquoted expansion splits into words; a quoted one does not | built | sh |
| an unquoted empty expansion is no word at all | built | sh |
| `` `command` `` | not done: `$( )` nests and reads better; every modern guide says so | |

### Globbing

| | | from |
|---|---|---|
| `*`, `?`, `[abc]`, `[a-z]`, `[!a]`, `[^a]`, `\*` | built | sh |
| `**` - any depth, as zsh and bash's `globstar` | built | zsh |
| a dot name is hidden unless the pattern's part starts with a dot | built | sh |
| no match: the word as typed (bash's default) | built | bash |
| `setopt nullglob` - no match is no word (zsh's `(N)`) | built | bash, zsh |
| `setopt nocaseglob` | built | bash |
| `**` stops at 32 levels and 20 000 names looked at | built | Kosmos |

### Commands and lists

| | | from |
|---|---|---|
| `a ; b`, `a && b`, `a || b`, `! a` | built | sh |
| `a | b | c` | built | sh |
| `> file`, `>> file`, `< file` | built | sh |
| `2> file`, `2>&1`, `>&2`, `&> file` - for what the *shell* says (see *Not here*) | built | sh, bash |
| `/dev/null`, understood by name | built | Unix |
| `{ a; b; } > file` - a group, redirected whole | built | sh |
| `( cd /x; ... )` - a subshell: the shell's state put back after | built | sh |
| `x=1` alone, and `x=1 cmd` (for the command only) | built | sh |

### Scripting

| | | from |
|---|---|---|
| `if ... then ... elif ... else ... fi` | built | sh |
| `for x in words; do ... done`, `for x; do` (the parameters) | built | sh |
| `while ...; do ... done`, `until` | built | sh |
| `break [n]`, `continue [n]` | built | sh |
| `name() { ...; }`, `function name { ...; }` | built | sh, ksh |
| `local`, `return [n]`, `shift [n]`, `set -- a b` | built | sh, bash |
| `test` and `[`: `-e -f -d -s -z -n`, `= != -eq -ne -lt -le -gt -ge`, `!`, `-a`, `-o` | built | sh |
| `read [-p prompt] a b rest`, from a pipe or the console | built | sh |
| `echo [-n] [-e]`, `printf` (C's conversions through `string.format`) | built | sh |
| `eval`, `source file [args]`, `. file` | built | sh |
| `./script.sh args` - its own `$0` and arguments, keeping nothing after | built | sh |
| `set -e` (`errexit`), `set -x` (`xtrace`), `set -o name`, `setopt`/`unsetopt` | built | sh, zsh |
| `case word in a\|b) ...;; *) ...;; esac`, quoted patterns literal | built | sh |
| here-documents: `<<EOF` (expanded), `<<'EOF'` (as typed), `<<-EOF` (tabs off) | built | sh |
| here-strings, `<<< word` | built | bash |
| arrays | not planned: Lua is the language for data at this prompt | |

### Aliases

| | | from |
|---|---|---|
| `alias ll='ls -l'`, and the old `alias m=monitor`, `alias ll devices` | built | csh, sh |
| an alias may hold a list or a pipe: `alias p='cat x |'` | built | sh |
| not expanded inside itself; an alias of an alias goes through | built | sh |
| `unalias name`, `unalias -a`, `alias` lists them, `aliases` still lists them | built | sh |
| like bash, an alias is not used on the line that defines it | built | bash |

### History

| | | from |
|---|---|---|
| `!!`, `!n`, `!-n`, `!str`, `!?str?` | built | csh |
| `!$`, `!^`, `!*`, `!!:n`, `!n:n-m` | built | csh |
| `^old^new` | built | csh |
| the expanded line is printed before it runs | built | csh |
| `history [n]`, `history -c` | built | csh |
| a line typed with a leading space is not kept | built | zsh, bash |
| consecutive duplicates are not kept | built | bash |
| kept across boots in `/Home/Preferences/shell/history`, a thousand lines | built | zsh, bash |
| Control-R: search back, again for older | built; at the prompt behind `opt/kosmos/lineedit`, always in the Terminal | bash, zsh |
| up and down: with something typed, only lines starting with it | built; the same | zsh |

### The line editor

readline's emacs keys, which bash, zsh and tcsh share: left/right,
Control-B/F, Control-left/right and Alt-B/F by word, Home/End and
Control-A/E, Backspace, Delete, Control-D under the cursor, Control-W and
Alt-Backspace, Control-U, Control-K, Control-Y, Control-L, Control-C, and
Control-D on an empty line. Built. At the machine's prompt it reads the
console's raw keys (`CON_OP_RAW`, step 3) and is **behind the boot word
`opt/kosmos/lineedit`** until a gate has run with it (decision 1); in the
Terminal it is always the editor. A Return sent as CR LF is one Return. The
machine's keyboard sends Alt with a letter
as the letter alone (`hal/keys.c`), so Alt-B/F work from a serial line or
telnet and not from the keyboard; Control-left/right work from both.

### Completion

| | | from |
|---|---|---|
| Tab: a command's name - builtin, function, alias, host command, program | built; where the line editor is | bash, zsh |
| Tab: a path, a folder ending in `/`, `~/` kept | built; where the line editor is | bash, zsh |
| Tab: `$name` and `${name` | built; where the line editor is | bash, zsh |
| a name with a space comes back as `My\ Pictures`, or inside the quote you opened | built | bash |
| a second Tab lists what could follow, in columns | built; where the line editor is | bash |

### The prompt

zsh's escapes: `%~ %/ %c %m %? %# %h %! %j %T %D %%`, `%F{colour}...%f`
in the console's own colour names, and `%(?.yes.no)` / `%(j.yes.no)`.
**The default stays `kosmos> ` exactly** - seventy-one suites wait for it.
Built.

### Moving around

| | | from |
|---|---|---|
| `cd` alone is `$HOME`, which is `/Home` | built | sh |
| `cd -`, `$OLDPWD`, `$PWD` | built | ksh, bash |
| `pushd dir`, `pushd` (swap), `popd`, `dirs` | built | csh |
| `cd` prints where it went, as this prompt's always has | built | Kosmos |

### Jobs

| | | from |
|---|---|---|
| `program &` - started, `[1] 42` | built | sh |
| `jobs` - running or done; a finished one is said once | built | csh |
| `fg [%n]`, `wait [%n]` - wait for it here | built | csh |
| `kill %n` - the job's process | built | csh |
| Control-Z, `bg` | **not here**: see *Not here* | |

### The rc file

`/Home/Preferences/shell/rc`, run at the start in this shell (as `source`
runs a file): aliases, functions, `PROMPT`, options. A broken one says so,
and the prompt comes up anyway - a prompt you cannot reach because of a line
in a file is a prompt you cannot fix the file from. `layout.html` puts every
preference under `/Home/Preferences`, a folder where it is more than one
table (`VPN` is one); this is two files, so it is a folder. Built.

### Kept from the old prompt

`./x.lua`, `/Home/x.lua`, `"/Home/my programs/x.lua"`, `x.lua` from where
you are; a program by its bare name; `run name args`; `/name` for the
command when Lua also knows the word; `def`, taking its Lua as typed;
`kill`, `service`, `open` and every other program, unchanged; `help` as the
Lua value it has always been; `alias` in both its old spellings; `cd`
printing where it went; `kosmos> `. All held by the host test.

---

## Part 2: the architecture

```
user/lib/shell/
  lexer.lua      text -> tokens; words keep their quotes
  parse.lua      tokens -> tree; reserved words, aliases as tokens
  expand.lua     a raw word -> the words a command is handed
  glob.lua       patterns over the namespace
  history.lua    the list, ! events, search, the file
  complete.lua   what Tab puts in
  prompt.lua     PROMPT -> runs of text and colour
  lineedit.lua   bytes from the keyboard -> a line, and what to write
  pipes.lua      a pipe's stages served side by side: who reads, who waits
  shell.lua      Lua or command; the tree carried out; builtins; state
```

**All of it is pure Lua with no `sys` and no `fs`.** What it reaches comes
in `shell.new{ ... }`: the namespace (`list`, `getattr`, `read`, `write`),
the files library, the console (`out(text, colour)`), and functions -
`run` to start a program, `exists` and `programs` to name them, `lua` to
run a line of Lua, `lua_name` and `lua_var` to ask about Lua's globals,
`read_line`, `alive` and `wait`. That is why 641 checks run on the Mac in a
fraction of a second, and why the machine's shell and a Terminal's shell can
be the same shell: each hands it what it holds.

**It is a library, not a kit and not a server.** *A kit is code you run; a
server is someone you ask*: nobody asks the shell anything, and nothing in
it is a loop over bytes or sits where a collector pause would be felt - a
line is parsed once, after a person pressed Return. So Lua, on the right
side of the language split. The one loop that is per byte is the line
editor's, and it runs per *keystroke*, which is a person's speed.

**Does another application want this?** Yes, two: the Terminal
(`user/bin/apps/terminal.lua`) has its own copy of `cd`, `pwd`, `tidy`,
history and a line editor, and the IDE's console would want completion.
That is the argument for `user/lib/shell/` rather than code in `init.lua`:
the Terminal's second copy is a defect this removes once it is wired
(*For the main session*, step 6). **Does something already supply this?**
`files.words`/`files.quote`/`files.line` are the one door for argument
strings, and the shell uses them - a program still reads its `args` with
`files.words`, exactly as now - and `files.abs` makes every path whole. The
console server's history ring stays, for programs that read a line through
it.

### Lua, or a command

The prompt has been a Lua REPL with commands in front since it was
written, and stays one. `shell.classify` decides, in order:

1. `=expr` is Lua, always (Lua 5.1's own REPL spelling) - new.
2. `/name ...` is the command `name`, always - as before.
3. A first word ending in `.lua` is a file to run, unless its stem is
   something Lua has (`t.lua`) - as before.
4. A line Lua cannot compile is a command line.
5. A line Lua can compile is Lua when its first word is a keyword or names
   something Lua has (`print`, `fs`, `help`), when it starts with a digit,
   a bracket or a quote, or when it assigns (`x = 3`, `a, b = 1, 2`).
6. Anything else - `ls`, which compiles as `return ls` - is a command.

Rule 5 is the old `shadows_lua` with one change, and rule 4 is the reason
the line is compiled at all: `if`, `for`, `while` and `function` are Lua's
keywords *and* the shell's, so `for i = 1, 3 do print(i) end` is Lua and
`for f in *.txt; do echo $f; done` is not, decided by which language can
read the line rather than by its first word. Lua's unfinished lines
(`function f()`) ask for more, as the shell's do.

### Pipes and redirection

**There is no descriptor to hand between processes, and the shell does not
need one.** `a | b` runs `a` with its console *captured* - what it prints
comes back to the shell rather than going to the screen - and then runs
`b` with that text as what it *reads*: each `read` of `/Devices/console`
is a line of it, and the end of it is the end of input. `> file` captures
and writes the file when the command ends; `< file` reads the file and
hands it on the same way. This is the namespace doing what the Terminal
already relies on: a child's `/Devices/console` is whatever its parent
mounts there, so the shell mounts *itself* (*For the main session*,
step 2). Builtins and functions never leave the shell, so for them it is a
buffer and nothing more - `history | grep cd` and `echo x > f` work without
a process at all.

**Side by side when every stage is a program** (S7, decision 2). The
library hands the whole pipe to the host's `run_pipe`, which starts every
stage with an endpoint of its own as its console and serves them all at
once; `pipes.lua` keeps the books - a READ answered a line at a time from
what the stage before wrote, and held while there is none; a WRITE held
while more than 64 KB waits for its reader, so a fast producer cannot fill
the shell's memory; a stage that writes into one that has ended is
stopped, as SIGPIPE stops it; one Control-C told to every stage once. So
`log -f | grep x` shows each line as it comes, and `forever | head -n 3`
ends. **A pipe with a builtin or a function in it stays one stage after
another**, as MS-DOS's pipes were: those are the shell, and the shell has
one thread. So does a redirection anywhere but `<` on the first stage and
`>` on the last. The choice is made from the words as typed, so a `$( )`
in a stage runs once either way.

**Control by message, data by shared memory** applies, and is not broken
here: a console `write` is a line of text sent because a program printed
it, the same one-shot payload it is on the screen; nothing recurs because
a clock said so. A pipe that carried a file's bytes - `cat` of a hundred
megabytes into `unzip` - would be a stream, and would want a region and a
ring; that is a different feature (*For Diego to decide*).

### Where the time goes

The busy path is a keystroke: the console replies with the bytes typed,
the editor works out what to write (a few dozen bytes), and one `write`
goes back. A line is lexed, parsed and expanded once, in microseconds of
Lua. A glob is one `list` per folder it reads and one `getattr` per entry
it must know is a folder - the same round trips `ls` makes. Nothing here
runs every frame and nothing waits on hardware.

---

## Part 3: not here, and why

`docs/design.md` §17: no POSIX personality - no `fork`, no `exec`, no
signals, no global descriptors, no `ioctl`, no authority a process was not
handed.

- **No `fork`, so no subshell process.** `( list )` and `./script.sh` are
  the shell's own state saved and put back after (variables, functions,
  aliases, the directory, options), which is what a subshell is *for*. A
  `&` on a list, a function or a builtin is refused - there is no second
  thread in the shell to run it - and only a program goes in the
  background.
- **No signals, so no Control-Z, no `bg`, no `trap`.** A program started
  with `&` already prints to the console; `fg` waits for it, because there
  is nothing to bring forward and nothing to stop it with. Control-C
  reaches a program as it always has: by the program asking the console
  (`poll`, `ns.interrupted`).
- **No environment.** `export` is accepted, and changes nothing a program
  sees: a program here is born with what it was handed - its capabilities,
  its arguments, its `cwd` - and nothing inherited. `x=1 cmd` holds for a
  function or a builtin, not for a program.
- **One console, so `2>` is the shell's.** A Kosmos program has one place
  to print; there is no second stream to separate. `2>`, `2>&1`, `>&2` and
  `&>` route what the *shell* says - "no such command", `test`'s
  complaints - which is what a script redirecting them wants. A descriptor
  above 2, `exec 3<`, and `<&` are not offered.
- **No `$$`, `umask`, `ulimit`, `chmod`, `exec`, `trap`, `nohup`,
  `disown`, `sudo`.** No process ids worth naming to a script, no permission
  bits, no users, no replacing the shell with a program. `kill %n` is the
  one place a process id is worth having, and the shell fills it in.
- **Not inside programs.** The shell never reads a program to run it: a
  name is handed to the runner as before, which reads it in its own
  process.

---

## Behaviour that changes at the prompt

Written down, because each is a difference a suite or a person may meet:

- **A line Lua cannot compile is now a command line**, so a Lua typo says
  `kosmos: x: no such command or program` where it said `error: ...`. A
  line with a Lua word first (`print(`, `fs.`) is still Lua and still says
  `error:`.
- **Arguments are re-quoted from words.** `cmd 'a b'` hands `"a b"`, and
  `cmd a   b` hands `a b`. A program reading with `files.words` sees the
  same words; one that read `args` raw sees single quotes as double ones and
  runs of spaces as one. `def` is raw and gets the line as typed.
- **`!` events.** `!!` and `!word` outside quotes are history; `x != y`,
  `hi!` and anything in quotes are not.
- **`cd` alone** goes to `/Home`, not `/`.
- **`alias`** no longer refuses a target that is not a command: an alias
  is text, as in every shell.
- **`|`, `>`, `<`, `;`, `&`, `*` and `{a,b}`** now mean what they mean
  everywhere. The old help page's *TWO RULES THAT WILL CATCH YOU* - no
  pipes, Lua punctuation makes a line Lua - are both gone, and that page
  must be rewritten (*For the main session*, step 7).

---

## For the main session

The lane touched only `docs/shell.md`, `user/lib/shell/` and
`tools/test_shell.lua`. What else must change, in order:

**1. The Makefile.**
- `LUA_FILES` (line 238): add `$(wildcard user/lib/shell/*.lua)`.
- Beside `GROOVE_PARTS` (line 3681): `SHELL_PARTS := $(wildcard
  user/lib/shell/*.lua)` and `SHELL_ROOTED := --rooted user/lib/shell
  shell/`; add `$(SHELL_PARTS)` to `$(GEN)/libraries.c`'s prerequisites
  (line 3696) and `$(SHELL_ROOTED) $(SHELL_PARTS)` to its `progs2c.py`
  command (lines 3699-3705), so they are served as `/Kosmos/Libraries/shell/*.lua`.
- The host recipe, beside `test_files.lua` (line 6658): `$(HOSTDIR)/lua
  tools/test_shell.lua`. `tools/suite_subjects.py` should name the host
  suite's new subject.

**2. The runner: capture and input.** `run_program` (`init.lua` 5676)
gains a fifth argument, `how = { capture, input }`, and returns the exit
code as well:
- Attached programs: `local _, code = sys.wait()` (line 5749) and return
  `code` (0 when nil), so `$?` is the program's status.
- With `capture` or `input`: the runner replies only when the program ends
  (`init.lua` 8264-8330), so the call must be **detached** (`detach =
  true` in the message) and the shell then serves the child's console
  itself until the child is collected:
  - `local cons = sys.endpoint()`; hand `cons` in `caps[2]` in place of
    `console_cap` (the runner mounts index 1 as the child's
    `/Devices/console`, speaking the console protocol).
  - loop: `bytes, who = sys.receive_raw(cons, false, 1)`; decode with the
    Console Kit (`console_kit()`, as `ns.watch_input` reaches it at line 4485, `con.decode_request`); `WRITE`
    appends `req.text` to a buffer; `READ` replies the next line of `input`,
    or `{ error = con.ERR_NO_READER }` when it is spent (end of input - or a
    new `CON_ERR_END`, see Diego's decisions); `POLL` replies `{ seen =
    ns.interrupted("/Devices/console") }`, so Control-C still reaches it;
    `KEYS` replies `{}`; reply with `con.encode_reply`, as `terminal.lua`
    does (lines 512-580).
  - after each receive, `local id, code = sys.wait(true)`: the child's id
    ends the loop with its `code`; another id is a background job, kept
    in a table `alive`/`wait` answer from.
  - `sys.destroy(cons)`; return `code, buffer`.
- **Programs that read their input.** `grep`, `wc`, `head`, `tail`, `cat`
  and `sort`-shaped programs in `user/bin/programs/` read only files today.
  For `a | grep x` to mean something, each must read `/Devices/console`
  line by line until `nil` when it is given no file. That is a change to
  each program, and the pipe is no use until `grep` and `wc` at least have
  it. (A program that does not read simply ignores its input.)

**3. The console: raw keys, for the line editor.** The console server
edits the line itself (`user/servers/console.c`, `edit()`, 275-399) and
drops Tab and every control byte (392). The editor in `lineedit.lua` needs
the bytes. One new operation, `CON_OP_RAW` (9, `conproto.h`): held like
`READ` until at least one byte is waiting, then answered with the bytes in
`keys`/`nkeys`, unechoed - `reading_raw` beside `reading` (68), `answer()`
taking it as it takes `READ` (617-638), and the loop's `if (reading)
edit();` (894) answering a raw reader with `drain_keys` instead. The
namespace gains `ns.raw_keys(path)` beside `ns.interrupted` (`init.lua`
4501), and `terminal.lua` answers `RAW` with the keys typed into its window.
`\b` is already a cursor-left on both sinks (`kernel/console.c` 511), which
is all the editor writes besides text.

**4. `shell_main`.** Keep everything up to `out` and `readline` (4853-5097),
`help`'s topics, the commands that are the machine's (`devices`, `cpu`,
`mem`, `ps`, `commands`, `clear`, `def`, `help`), `env` (6028), the banner
and the boot programs (6074-6241). Then:
- A loader, since the shell process has no `use`:
  ```lua
  local shell_libs = {}
  local function shell_use(path)
    local key = path:lower()
    if key == "/kosmos/libraries/files.lua" then return files_door() end
    if shell_libs[key] == nil then
      local source = ns.read(path)
      local chunk = type(source) == "string" and load(source, "=" .. path, "t",
        setmetatable({ fs = ns, use = shell_use }, { __index = _G }))
      shell_libs[key] = assert(chunk, path .. " could not be read")()
    end
    return shell_libs[key]
  end
  local shell = shell_use("/Kosmos/Libraries/shell/shell.lua")
  ```
- Build it (the `commands` table's entries become `function(argv, ctx)`;
  the old ones take a string, so wrap: point `out` at `ctx.write` for the
  call, so their output can be redirected - `out` is one local, and every
  command reaches it as an upvalue):
  ```lua
  local host = {}
  for name, fn in pairs(commands) do
    host[name] = function(argv, ctx)
      local saved = out; out = ctx.write
      local ok, e = pcall(fn, ctx.rest); out = saved
      if not ok then error(e, 0) end
      return 0
    end
  end
  local sh = shell.new{
    fs = ns, files = files_door(), out = function(t, c) write_text(ns, "/Devices/console", t, c) end,
    run = function(argv, how)                    -- step 2
      local ok, code_or_err, output, id = run_program(argv[1], how.args, how.detach, how)
      ...                                        -- return status, output, id
    end,
    exists = function(name) return ns.getattr((ns.program(name))) ~= nil end,
    programs = function() ... names in /Kosmos/Programs and /Kosmos/Apps, .lua off ... end,
    commands = host, raw = { def = true },    -- cd, pwd, alias and run are the library's now
    lua = function(src) ... the chunk-loading block at 6388-6404, returning 0 or 1 ... end,
    lua_name = shadows_lua, lua_var = function(n) return env[n] end,
    read_line = function() return readline() end,
    home = "/Home", cwd = "/",
  }
  sh:start()
  ```
  `cwd` then lives in `sh.cwd`: `run_program`'s message (5723) reads it
  from there, and `resolve`/`tidy`/`commands.cd`/`commands.pwd`/
  `commands.alias`/`commands.run`/`split_detach` (5511-5782, 5952-5991) are
  the library's now and go.
- The loop (6243-6410) becomes:
  ```lua
  while true do
    for _, run in ipairs((sh:prompt())) do write_text(ns, "/Devices/console", run.text, run.colour) end
    local input = readline()                     -- or the editor, step 3
    if input == nil then return end
    sh:line(input)
    reap()
    sh:save_history()
  end
  ```
  With step 3: `local ed = sh:editor()`, and in place of `readline()` feed
  `ns.raw_keys("/Devices/console")` to `ed:feed(bytes)` until it returns a
  result, writing `{ "text", s }` and the prompt for `{ "prompt" }`; a
  `cancel` is an empty line and `eof` is ignored at the machine's prompt.
  **Gate it on a boot word first** (`opt/kosmos/lineedit`), since the
  suites type over the serial line and read the echo.
- The autostart (6234) goes through `sh:line(autostart, false)`, so
  `boot=wm` is still exactly what typing `wm` does.

**5. The suites.** `tools/run_shell.py` gains a session that pipes,
redirects, globs, loops and uses `!!`, checked against each other as that
suite already checks `wc` against `head`.

**6. The Terminal.** `terminal.lua`'s `launch` (316-410) and its history
(587-) become a `shell.new{ ... }` whose `run` is its `run(path, rest,
true, shares, cwd)` and whose console is its own `emit` - which removes the
second copy of `cd`, `pwd`, `tidy` and the history ring.

**7. The documents.** `help "shell"` (`init.lua` 5154-5236) rewritten from
this page; `README.md`'s decision log, `docs/design.md` §17 (the shell's
pipes are the shell holding the bytes), `docs/roadmap.md` (this rework and
its steps), and `testing.md` for the new suite.

**Ready for the main session (lane, 29 November).** Four pieces, each
host-checked; none built, gated or committed.

*S4, raw keys.* `CON_OP_RAW` (9) in `user/include/conproto.h`;
`user/servers/console.c` holds a raw reader (`reading_raw`, `raw_reader`)
as it holds READ, answers it with `drain_keys` when a byte waits
(`give_raw`, at the request and on every pass of the loop), polls while
one is held, and refuses READ and RAW while either is held (`ERR_BUSY`).
Syntax-checked here with both cross compilers and the mandatory flags; not
run. `user/init/init.lua`: `raw = CON.RAW` in `CON_OPS`, `op == "raw"` in
`con_request`, `ns.raw_keys(path)` beside `ns.interrupted`, and in
`shell_main` the editor fed from it when `opt/kosmos/lineedit` is set
(anything but empty, `0` or `off`); without the word, or if the console
refuses RAW, it is `readline()` as before, said once. `lineedit.lua` now
takes CR LF as one Return. **Needed outside the lane's files**: one line in
`user/kits/console/con_kosmos.c`, beside `POLL`:
`set_int(L, "RAW", CON_OP_RAW);` - without it `CON.RAW` is nil and the
editor falls back to `readline()` with its sentence.

*`case` and here-documents.* `parse.lua` (`case`, `esac` reserved; a case
item's list ends at `;;` or `esac`), `lexer.lua` (`<<`, `<<-`, `<<<`; a
here-document's lines read at the end of its line, `incomplete` until its
closing line), `expand.lua` (`pattern`, `here`), `shell.lua` (the
redirections and `case` carried out). `help "shell"` in `init.lua` names
them, and the line editor's boot word.

*S7, pipes side by side.* `user/lib/shell/pipes.lua` (new; the Makefile's
wildcard serves it), `shell.lua`'s `side_by_side` before `exec_pipe` and a
`run_pipe` option, and in `init.lua` `serve_child` replaced by
`serve_stages` (one program served is a pipe of one), `run_program`'s
`spawn_only` and `piped`, and `run_pipe` handed to `shell.new`.

*The Terminal.* `user/bin/apps/terminal.lua` is a `shell.new{...}`: its
`cd`, `pwd`, `tidy`, history ring and line editing are gone; each program
gets an endpoint of its own (a pipe is served side by side with
`pipes.lua`); a line runs in a coroutine so the window draws while it
waits; a program can read a typed line, raw keys and Control-C; `exit`
closes the window; Lua lines run in the window with `print` drawn there.
Its prompt is the shell's, `kosmos> ` where it was `> ` - **the gallery and
the book's pictures of the Terminal will show it**. **Needed outside the
lane's files**: `launch` in `init.lua` (the runner's `run`) takes a seventh
argument, `{ piped = true }`, which the Terminal already passes, and must
put `piped = opts and opts.piped or nil` in its message to the child, as
`run_program` does - without it `grep x` as the second stage of a pipe in
the Terminal sees no file and no pipe and prints its usage (the last
Terminal check in `run_shell.py` names this).

*For the gate.* `x86-shell` grows by two boots and a desktop session (the
Terminal typed at a character at a time); time it against the budget.
`tools/suite_subjects.py` should name `terminal` among `x86-shell`'s
subjects, so a change to the Terminal runs it. When a gate has passed with
`opt/kosmos/lineedit`, decision 1 says it can become the default; the
suites that read the console's echo would then need the word turned off,
or to read the editor's.

---

## Decided (29 November 2026)

Diego: "Agreed on all eight, go with your proposals". So: `CON_OP_RAW`, behind
a boot word until a gate has run with it (1); pipes one stage after another
now, side by side next, for a producer that never ends (2); `CON_ERR_END`
(3); `grep`, `wc`, `head`, `tail` and `cat` read their input, and `sort`
and `uniq` are added (4); history kept on the disk (5); `cd` alone goes to
`/Home` (6); **`$(( ))` divides as bash does** - `7 / 2` is 3, against the
recommendation below, because a script written for another shell expects it
and Lua is still a line away (7); and `case` and here-documents next (8).

The questions as they were put:


1. **Line editing on the machine's keyboard.** It needs `CON_OP_RAW` in the
   console server (step 3) - a C change to a server every program uses.
   Recommended: yes, behind a boot word until a gate has run with it.
2. **Pipes side by side.** One stage after another is simple and honest,
   and cannot show the first lines of a long producer. Serving every
   stage's console at once is perhaps a hundred lines more in `shell_main`.
   Recommended: one after another first, and side by side when a program
   that never ends wants a pipe (`log -f`).
3. **The end of input.** Reuse `CON_ERR_NO_READER` (no header change) or
   add `CON_ERR_END` (explicit: "there was input, and it ended").
   Recommended: `CON_ERR_END`, because a program should be able to tell
   "nobody will ever type here" from "you have read all of it".
4. **Which programs learn to read their input** (step 2): `grep`, `wc`,
   `head`, `tail`, `cat`, and a new `sort` and `uniq`?
5. **History on the disk.** Kept in `/Home/Preferences/shell/history`,
   written after each line. The console server keeps its thirty-two lines
   in memory on purpose; the shell has a home to keep them in. Keep?
6. **`cd` alone to `/Home`** rather than `/`, as every shell goes home.
7. **Arithmetic is Lua's**: `7 / 2` is 3.5 and `7 // 2` is 3, where bash
   says 3. Kept as Lua's, because this prompt is Lua's too.
8. **`case` and here-documents** next, or not at all.

---

## Testing

`build/host/lua tools/test_shell.lua` - 787 checks, all passing, in well
under a second:

- the lexer: every operator, descriptors before `>`, quotes of each kind
  inside the other, `$( )` with quotes and nesting, comments, continuation,
  and every way a line can stop unfinished;
- the parser: every construct, reserved words as arguments, aliases as
  tokens (a list, a pipe, itself, an alias of an alias), and every error;
- expansion: forty cases of quoting, every parameter form, `"$@"` against
  `$@` and `$*`, splitting and not, substitution, arithmetic, tilde, braces
  and sequences, globs quoted and not;
- globbing: the matcher's corners, dot names, `**`, `..`, folders not there;
- history: every `!` form, the quotes it leaves alone, `^old^new`, search,
  prefixes, the limit, and a file with newlines and backslashes read back;
- completion: commands, paths, folders, spaces escaped or quoted, `~`,
  variables, after a pipe and a redirection, and columns;
- the prompt's escapes and colours, and that the default is `kosmos> `;
- the line editor typed at, with the screen read back through a model of a
  `\b` terminal: every key, history, Control-R, Tab and the listing;
- Lua or a command, for every line the old prompt took and the new ones;
- whole lines carried out against a fake runner: programs and their
  arguments, pipes, redirections, substitution, scripting, functions,
  subshells, `set -e` and `-x`, aliases, jobs, history, the rc file, scripts
  against `source`, and that the machine's shell does not `exit`;
- `case` and here-documents: lexed, parsed and run - quoted delimiters,
  `<<-`, two on a line, typed a line at a time, into pipes and loops;
- pipes side by side: `pipes.lua` played with programs as coroutines - a
  producer that never ends into `head`, three stages, a held READ, room for
  a writer, Control-C told once to each - and the shell handing a pipe of
  programs over whole and keeping one with a builtin in it sequential;
- the Terminal itself, `terminal.lua` run against a fake window, Console
  Kit and processes: its banner, builtins, `cd` moving the header, a pipe
  of programs, a program reading a typed line, `$?`, Control-C reaching a
  program, the up-arrow, Tab, a line typed ahead, raw keys, a here-document
  typed line by line, and `exit` closing it.

`tools/run_shell.py` adds the guest's side for the main session to run:
the line editor under `opt/kosmos/lineedit` (Home, Control-W, Control-R,
the left arrow, Tab), `case`, here-documents and a here-string, a pipe from
a program that never ends into `head` with the prompt coming back and the
producer gone from `ps`, and the Terminal typed at on the desktop with what
it wrote read back at the prompt.
