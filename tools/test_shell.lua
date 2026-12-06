-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The shell, on this computer (`docs/shell.md`, `user/lib/shell/`): its
-- lexer, its parser, expansion, globbing over a namespace kept in a table,
-- history and its `!` events, completion, the prompt's escapes, the line
-- editor typed at and its screen read back, and whole lines carried out
-- with a runner that records what it was asked to start.
--
--   build/host/lua tools/test_shell.lua
--
-- Nothing here boots anything: the shell is handed everything it reaches,
-- so a fake namespace and a fake runner are the whole machine.

local checks, failed = 0, 0

local function check(ok, what)
  checks = checks + 1

  if not ok then
    failed = failed + 1
    print("not ok - " .. what)
  end
end

local function show(v)
  if type(v) ~= "table" then return string.format("%q", tostring(v)) end

  local parts = {}

  for i, x in ipairs(v) do parts[i] = show(x) end
  return "{" .. table.concat(parts, ", ") .. "}"
end

local function same(a, b, what)
  local sa, sb = show(a), show(b)

  what = what or ("wanted " .. sb)

  check(sa == sb, what .. ": got " .. sa .. ", wanted " .. sb)
end

--------------------------------------------------------------------------
-- A namespace kept here: folders and files, as the servers answer.
--------------------------------------------------------------------------

local nodes = {}

local function reset_fs()
  nodes = {
    ["/"] = { dir = true },
    ["/Home"] = { dir = true },
    ["/Home/notes.txt"] = { text = "one\ntwo\nthree\n" },
    ["/Home/todo.md"] = { text = "- milk\n" },
    ["/Home/.super"] = { text = "x" },
    ["/Home/My Pictures"] = { dir = true },
    ["/Home/My Pictures/sea photo.png"] = { text = "png" },
    ["/Home/src"] = { dir = true },
    ["/Home/src/a.lua"] = { text = "print(1)" },
    ["/Home/src/b.lua"] = { text = "print(2)" },
    ["/Home/src/deep"] = { dir = true },
    ["/Home/src/deep/c.lua"] = { text = "print(3)" },
    ["/Home/src/deep/.hidden"] = { dir = true },
    ["/Home/src/deep/.hidden/d.lua"] = { text = "" },
    ["/Home/src/readme"] = { text = "read me" },
    ["/Home/hello.lua"] = { text = "print('hello')" },
    ["/Home/Preferences"] = { dir = true },
    ["/Temporary"] = { dir = true },
    ["/Kosmos"] = { dir = true },
  }
end

reset_fs()

local function parent(path)
  local p = path:match("^(.*)/[^/]+$")
  return (p == nil or p == "") and "/" or p
end

local fakefs = {}

function fakefs.list(path)
  local node = nodes[path]

  if not (node and node.dir) then return nil, "no such directory: " .. path end

  local out = {}

  for p in pairs(nodes) do
    if p ~= "/" and parent(p) == path then out[#out + 1] = p:match("([^/]+)$") end
  end

  table.sort(out)
  return out
end

function fakefs.getattr(path)
  local node = nodes[path]

  if not node then return nil, "no such path" end
  return { kind = node.dir and "directory" or "file", size = node.text and #node.text or 0 }
end

function fakefs.read(path)
  local node = nodes[path]

  if not node then return nil, "no such path" end
  return node.text
end

function fakefs.write(path, text)
  if not nodes[parent(path)] then return nil, "no such directory" end
  nodes[path] = { text = text }
  return true
end

function fakefs.send(path, req)
  if req.type == "mkdir" then
    nodes[path] = { dir = true }
    return true
  end
  return nil, "no"
end

--------------------------------------------------------------------------
-- `use`, as Kosmos resolves it, for the files the shell reaches.
--------------------------------------------------------------------------

local loaded = {}

function use(path)                                     -- luacheck: ignore
  if loaded[path] then return loaded[path] end

  local file = path:match("^/Kosmos/Libraries/(.+)$")

  assert(file, "use: " .. path)

  local env = setmetatable({ fs = fakefs, use = use }, { __index = _G })
  local chunk = assert(loadfile("user/lib/" .. file, "t", env))

  loaded[path] = chunk()
  return loaded[path]
end

local lexer = use("/Kosmos/Libraries/shell/lexer.lua")
local parse = use("/Kosmos/Libraries/shell/parse.lua")
local expand = use("/Kosmos/Libraries/shell/expand.lua")
local glob = use("/Kosmos/Libraries/shell/glob.lua")
local history = use("/Kosmos/Libraries/shell/history.lua")
local complete = use("/Kosmos/Libraries/shell/complete.lua")
local prompt = use("/Kosmos/Libraries/shell/prompt.lua")
local lineedit = use("/Kosmos/Libraries/shell/lineedit.lua")
local shell = use("/Kosmos/Libraries/shell/shell.lua")
local files = use("/Kosmos/Libraries/files.lua")

--------------------------------------------------------------------------
-- The lexer.
--------------------------------------------------------------------------

local function toks(src)
  local t, why, inc = lexer.tokens(src)

  if not t then return inc and "INCOMPLETE" or ("ERROR " .. tostring(why)) end

  local out = {}

  for _, tok in ipairs(t) do
    if tok.t == "word" then
      out[#out + 1] = "w:" .. tok.raw
    elseif tok.t == "op" then
      out[#out + 1] = tok.v
    elseif tok.t == "redir" then
      out[#out + 1] = tok.fd .. tok.v
    elseif tok.t == "nl" then
      out[#out + 1] = "NL"
    end
  end

  return table.concat(out, " ")
end

local function lexes(src, want, what) same(toks(src), want, what or ("lex " .. src)) end

lexes("ls -l /Home", "w:ls w:-l w:/Home")
lexes("  ls   ", "w:ls", "blanks around a word")
lexes("a;b", "w:a ; w:b", "a semicolon with no spaces")
lexes("a&&b||c", "w:a && w:b || w:c", "&& and || with no spaces")
lexes("a | b", "w:a | w:b")
lexes("a & b", "w:a & w:b")
lexes("echo 'a b' \"c d\"", "w:echo w:'a b' w:\"c d\"", "quotes keep spaces, and are kept")
lexes("echo 'a;b|c'", "w:echo w:'a;b|c'", "operators inside single quotes are text")
lexes('echo "a;b|c"', 'w:echo w:"a;b|c"', "operators inside double quotes are text")
lexes("echo a\\ b", "w:echo w:a\\ b", "a backslashed space joins a word")
lexes("echo a\\;b", "w:echo w:a\\;b", "a backslashed semicolon is text")
lexes("echo \"it's\"", "w:echo w:\"it's\"", "a single quote inside double quotes")
lexes("echo 'say \"hi\"'", "w:echo w:'say \"hi\"'", "double quotes inside single quotes")
lexes('echo "a\\"b"', 'w:echo w:"a\\"b"', "an escaped double quote inside them")
lexes("echo $(ls | wc)", "w:echo w:$(ls | wc)", "a command substitution is one word")
lexes("echo $(echo \")\")", "w:echo w:$(echo \")\")", "a quoted ) inside $( ) does not close it")
lexes("echo $(a $(b) c)", "w:echo w:$(a $(b) c)", "nested substitutions")
lexes("echo \"x $(a; b) y\"", "w:echo w:\"x $(a; b) y\"", "a substitution inside double quotes")
lexes("echo ${x:-a b}", "w:echo w:${x:-a b}", "a parameter's braces are one word")
lexes("ls > out", "w:ls 1> w:out")
lexes("ls >> out", "w:ls 1>> w:out")
lexes("ls 2> err", "w:ls 2> w:err", "a descriptor before >")
lexes("ls 2>&1", "w:ls 2>& w:1")
lexes("ls &> all", "w:ls 1&> w:all")
lexes("cat < in", "w:cat 0< w:in")
lexes("echo 2 > x", "w:echo w:2 1> w:x", "a number with a space is an argument")
lexes("ls>x", "w:ls 1> w:x")
lexes("echo a # a comment", "w:echo w:a", "a comment to the end")
lexes("echo a#b", "w:echo w:a#b", "a # in a word is not a comment")
lexes("echo '#x'", "w:echo w:'#x'")
lexes("a\nb", "w:a NL w:b", "a newline separates")
lexes("echo a \\\nb", "w:echo w:a w:b", "a backslash-newline continues")
lexes("f() { echo; }", "w:f ( ) w:{ w:echo ; w:}")
lexes("echo 'open", "INCOMPLETE", "an open single quote")
lexes('echo "open', "INCOMPLETE", "an open double quote")
lexes("echo $(open", "INCOMPLETE", "an open substitution")
lexes("echo a\\", "INCOMPLETE", "a backslash at the end")
lexes("", "", "nothing")
lexes("echo ''", "w:echo w:''", "an empty quoted word")
lexes("a ;; b", "w:a ;; w:b", ";; is one operator")
lexes("cat <<<word", "w:cat 0<<< w:word", "a here-string")
lexes("cat <<EOF\nhi\nEOF", "w:cat 0<< NL", "a here-document: its lines are not tokens")
lexes("cat <<EOF\nhi\nEOF\necho after", "w:cat 0<< NL w:echo w:after",
      "and the lexer goes on after its closing line")
lexes("cat <<EOF | grep x\nhi\nEOF", "w:cat 0<< | w:grep w:x NL", "the rest of its line is tokens")
lexes("cat <<EOF", "INCOMPLETE", "a here-document whose lines are still to come")
lexes("cat <<EOF\nhi", "INCOMPLETE", "or whose closing line is")
lexes("cat <<", "INCOMPLETE", "a << with no word yet")

do
  local function here_of(src, n)
    local t = lexer.tokens(src)
    local k = 0
    for _, tok in ipairs(t or {}) do
      if tok.here then k = k + 1 if k == (n or 1) then return tok.here end end
    end
  end

  local h = here_of("cat <<EOF\none $x\n  two\nEOF")
  same(h and h.body, "one $x\n  two\n", "a here-document's text, line by line")
  check(h and h.expand, "an unquoted delimiter expands")
  check(not here_of("cat <<'EOF'\n$x\nEOF").expand, "a quoted one does not")
  check(not here_of("cat <<\"EOF\"\n$x\nEOF").expand, "nor a double-quoted one")
  check(not here_of("cat <<\\EOF\n$x\nEOF").expand, "nor a backslashed one")
  same(here_of("cat <<'EOF'\n$x\nEOF").body, "$x\n", "and its delimiter is the word unquoted")
  same(here_of("cat <<-EOF\n\t\tindented\n\tEOF").body, "indented\n",
       "<<- takes the tabs off, and off the closing line")
  same(here_of("cat <<EOF\nEOFx\n EOF\nEOF").body, "EOFx\n EOF\n",
       "only a line that is the word, whole, closes it")
  same(here_of("cat <<A <<B\na\nA\nb\nB", 2).body, "b\n", "two on a line, in order")
  same(here_of("cat <<EOF\nEOF").body, "", "an empty one")
end

--------------------------------------------------------------------------
-- The parser.
--------------------------------------------------------------------------

local function tree(src, aliases)
  local t, why, inc = parse.text(src, aliases)

  if not t then return nil, why, inc end
  return t
end

-- A tree written short, to compare: the shape and the words.
local function shape(node)
  if node == nil then return "nil" end

  local k = node.k

  if k == "list" then
    local parts = {}

    for _, item in ipairs(node.items) do
      parts[#parts + 1] = shape(item.node) .. (item.bg and " &" or "")
    end

    return table.concat(parts, " ; ")
  elseif k == "and_or" then
    local s = shape(node.first)

    for _, r in ipairs(node.rest) do s = s .. " " .. r.op .. " " .. shape(r.node) end
    return s
  elseif k == "pipe" then
    local parts = {}

    for _, c in ipairs(node.cmds) do parts[#parts + 1] = shape(c) end
    return (node.bang and "! " or "") .. table.concat(parts, " | ")
  elseif k == "simple" then
    local parts = {}

    for _, a in ipairs(node.assigns) do parts[#parts + 1] = a.name .. "=" .. a.raw end
    for _, w in ipairs(node.words) do parts[#parts + 1] = w end
    for _, r in ipairs(node.redirs) do
      parts[#parts + 1] = r.fd .. r.v .. (r.target or ("[" .. tostring(r.here and r.here.body) .. "]"))
    end
    return "[" .. table.concat(parts, " ") .. "]"
  elseif k == "if" then
    local s = "if"

    for _, c in ipairs(node.clauses) do s = s .. "(" .. shape(c.cond) .. "){" .. shape(c.body) .. "}" end
    if node.else_ then s = s .. "else{" .. shape(node.else_) .. "}" end
    return s
  elseif k == "for" then
    return "for " .. node.var .. (node.words and (" in " .. table.concat(node.words, ",")) or "")
           .. "{" .. shape(node.body) .. "}"
  elseif k == "while" then
    return (node.until_ and "until(" or "while(") .. shape(node.cond) .. "){" .. shape(node.body) .. "}"
  elseif k == "case" then
    local parts = {}

    for _, item in ipairs(node.items) do
      parts[#parts + 1] = table.concat(item.patterns, "|") .. ")" .. shape(item.body)
    end
    return "case " .. node.word .. "{" .. table.concat(parts, ";;") .. "}"
  elseif k == "group" then
    return "{" .. shape(node.body) .. "}"
  elseif k == "sub" then
    return "(" .. shape(node.body) .. ")"
  elseif k == "func" then
    return "func " .. node.name .. " " .. shape(node.body)
  end

  return "?" .. tostring(k)
end

local function parses(src, want, what, aliases)
  local t, why, inc = tree(src, aliases)

  if not t then
    same(inc and "INCOMPLETE" or ("ERROR " .. tostring(why)), want, what or ("parse " .. src))
  else
    same(shape(t), want, what or ("parse " .. src))
  end
end

parses("ls", "[ls]")
parses("ls -l /Home", "[ls -l /Home]")
parses("a; b", "[a] ; [b]")
parses("a && b || c", "[a] && [b] || [c]")
parses("a | b | c", "[a] | [b] | [c]")
parses("! a", "! [a]", "a pipeline negated")
parses("a &", "[a] &")
parses("a & b", "[a] & ; [b]")
parses("x=1", "[x=1]", "an assignment alone")
parses("x=1 y=2 cmd a", "[x=1 y=2 cmd a]", "assignments before a command")
parses("cmd x=1", "[cmd x=1]", "an assignment-shaped argument is an argument")
parses("ls > out 2>&1", "[ls 1>out 2>&1]")
parses("cat < in | grep x > out", "[cat 0<in] | [grep x 1>out]")
parses("if a; then b; fi", "if([a]){[b]}")
parses("if a; then b; elif c; then d; else e; fi", "if([a]){[b]}([c]){[d]}else{[e]}")
parses("if a\nthen\n  b\nfi", "if([a]){[b]}", "if over lines")
parses("for f in a b c; do echo $f; done", "for f in a,b,c{[echo $f]}")
parses("for f in *.txt\ndo\necho $f\ndone", "for f in *.txt{[echo $f]}")
parses("for f; do echo $f; done", "for f{[echo $f]}", "for over the parameters")
parses("while true; do a; done", "while([true]){[a]}")
parses("until false; do a; done", "until([false]){[a]}")
parses("{ a; b; }", "{[a] ; [b]}")
parses("( cd /; ls )", "([cd /] ; [ls])", "a subshell")
parses("greet() { echo hi; }", "func greet {[echo hi]}")
parses("function greet { echo hi; }", "func greet {[echo hi]}")
parses("function greet() { echo hi; }", "func greet {[echo hi]}")
parses("echo if then fi", "[echo if then fi]", "reserved words as arguments")
parses("echo done", "[echo done]")
parses("if true; then for x in 1 2; do echo $x; done; fi", "if([true]){for x in 1,2{[echo $x]}}")
parses("a |", "INCOMPLETE", "a pipe with nothing after")
parses("a &&", "INCOMPLETE", "an && with nothing after")
parses("if a; then", "INCOMPLETE", "an if with no fi")
parses("for x in a; do", "INCOMPLETE")
parses("while a; do b", "INCOMPLETE")
parses("{ a;", "INCOMPLETE")
parses("f() {", "INCOMPLETE")
parses("( a", "INCOMPLETE")
parses("ls >", "INCOMPLETE", "a redirection with no file")
parses("fi", "ERROR unexpected 'fi'", "a fi with no if")
parses("a ;; b", "ERROR unexpected ';;'")
parses("| a", "ERROR unexpected '|'")
parses("a )", "ERROR unexpected ')'")
parses("; a", "ERROR unexpected ';'")
parses("", "", "nothing")
parses("\n\n", "", "blank lines")
parses("# just a comment", "", "a comment alone")
parses("case $x in a) echo a;; b|c) echo bc;; esac", "case $x{a)[echo a];;b|c)[echo bc]}")
parses("case $x in (a) echo a;; esac", "case $x{a)[echo a]}", "a pattern's opening paren")
parses("case $x in a) echo a; echo b;; *) ;; esac", "case $x{a)[echo a] ; [echo b];;*)}",
       "a list in an item, and an empty one")
parses("case $x in a) echo a esac;; esac", "case $x{a)[echo a esac]}", "esac as an argument is an argument")
parses("case $x in a) echo a; esac", "case $x{a)[echo a]}", "the last ;; may be left out")
parses("case x\nin\na)\n  echo a\n  ;;\nesac", "case x{a)[echo a]}", "case over lines")
parses("case $x in esac", "case $x{}", "a case with no items")
parses("echo case esac", "[echo case esac]", "case and esac as arguments")
parses("if true; then case a in a) echo y;; esac; fi", "if([true]){case a{a)[echo y]}}",
       "a case inside an if")
parses("case a in a) if b; then c; fi;; esac", "case a{a)if([b]){[c]}}", "an if inside a case")
parses("case $x in", "INCOMPLETE", "a case with no esac")
parses("case $x in a)", "INCOMPLETE")
parses("case $x in a) echo", "INCOMPLETE")
parses("case $x", "INCOMPLETE", "a case waiting for in")
parses("case $x in a echo;; esac", "ERROR expected ')' after a pattern")
parses("case $x in a) b ) esac", "ERROR expected ';;' or 'esac'")
parses("cat <<EOF\nhi $x\nEOF", "[cat 0<<[hi $x\n]]", "a here-document")
parses("cat <<EOF | wc\na\nb\nEOF", "[cat 0<<[a\nb\n]] | [wc]", "piped")
parses("cat <<<'a b'", "[cat 0<<<'a b']", "a here-string")

-- Aliases, as tokens.
local al = { ll = "ls -l", both = "a; b", p = "cat x |", self = "self -v", one = "two", two = "three" }

parses("ll /Home", "[ls -l /Home]", "an alias", al)
parses("both", "[a] ; [b]", "an alias holding a list", al)
parses("p grep y", "[cat x] | [grep y]", "an alias holding a pipe", al)
parses("self x", "[self -v x]", "an alias is not expanded in itself", al)
parses("one", "[three]", "an alias of an alias", al)
parses("echo ll", "[echo ll]", "an alias only where a command starts", al)
parses("a; ll", "[a] ; [ls -l]", "an alias after a semicolon", al)
parses("ll; ll", "[ls -l] ; [ls -l]", "the same alias twice", al)
parses("'ll'", "['ll']", "a quoted name is not an alias", al)

--------------------------------------------------------------------------
-- Expansion.
--------------------------------------------------------------------------

local vars = { HOME = "/Home", x = "hello", sp = "a  b   c", empty = "", star = "*.txt",
               n = "41", path = "/Home/My Pictures" }
local params = { "one", "two words", "three" }

local ctx = {
  var = function(name) return vars[name] end,
  set = function(name, v) vars[name] = v end,
  special = function(c)
    if c == "?" then return "0" end
    if c == "#" then return tostring(#params) end
    if c == "@list" then return params end
    if c == "*" or c == "@" then return table.concat(params, " ") end
    if c:match("%d") then return params[tonumber(c)] or "" end
    return ""
  end,
  subst = function(src)
    if src == "echo hi" then return "hi\n\n" end
    if src == "list" then return "a b\nc\n" end
    return "[" .. src .. "]"
  end,
  arith = function(expr)
    local chunk = load("return " .. expr, "=a", "t", setmetatable({}, {
      __index = function(_, k) return tonumber(vars[k] or "") or 0 end }))
    return chunk and chunk()
  end,
  home = "/Home",
  glob = function(pattern) return glob.expand(pattern, fakefs, "/Home", { abs = files.abs }) end,
}

local function words(...)
  local ok, out = pcall(expand.words, { ... }, ctx)

  if not ok then return "ERROR " .. tostring(type(out) == "table" and out.shell_error or out) end
  return out
end

same(words("plain"), { "plain" }, "a plain word")
same(words("'a b'"), { "a b" }, "single quotes taken off")
same(words('"a b"'), { "a b" }, "double quotes taken off")
same(words("a\\ b"), { "a b" }, "a backslash taken off")
same(words("'it''s'"), { "its" }, "two single-quoted parts join")
same(words([["it's"]]), { "it's" })
same(words([['say "hi"']]), { 'say "hi"' })
same(words([["a\"b"]]), { 'a"b' }, "an escaped quote in double quotes")
same(words([["a\nb"]]), { "a\\nb" }, "a backslash before n stays in double quotes")
same(words([["a\\b"]]), { "a\\b" }, "two backslashes are one in double quotes")
same(words([['a\nb']]), { "a\\nb" }, "nothing is special in single quotes")
same(words("''"), { "" }, "an empty quoted word is a word")
same(words('""'), { "" })
same(words("$x"), { "hello" }, "a variable")
same(words("${x}"), { "hello" })
same(words("${x}world"), { "helloworld" })
same(words("$x.txt"), { "hello.txt" }, "a name stops at a dot")
same(words("'$x'"), { "$x" }, "no variables in single quotes")
same(words('"$x"'), { "hello" }, "variables in double quotes")
same(words("\\$x"), { "$x" }, "an escaped dollar")
same(words("$sp"), { "a", "b", "c" }, "an unquoted value splits")
same(words('"$sp"'), { "a  b   c" }, "a quoted value does not")
same(words("$empty"), {}, "an unquoted empty value is no word at all")
same(words('"$empty"'), { "" }, "a quoted one is an empty word")
same(words("$nothing"), {}, "an unset variable is nothing")
same(words("${nothing:-fallback}"), { "fallback" }, "${x:-default}")
same(words("${empty:-fallback}"), { "fallback" }, ":- takes empty as unset")
same(words("${empty-fallback}"), {}, "- without the colon does not")
same(words("${x:-fallback}"), { "hello" })
same(words("${x:+other}"), { "other" }, "${x:+alt}")
same(words("${nothing:+other}"), {})
same(words("${made:=new}"), { "new" }, "${x:=default} assigns")
same(vars.made, "new", "and it stays")
same(words("${#x}"), { "5" }, "${#x}")
same(words("${nothing:?is required}"), "ERROR nothing: is required", "${x:?why}")
same(words("${nothing:-$x}"), { "hello" }, "a default is expanded")
same(words("$1"), { "one" }, "a positional parameter")
same(words("$2"), { "two", "words" }, "unquoted, it splits")
same(words('"$2"'), { "two words" })
same(words("$#"), { "3" })
same(words('"$@"'), { "one", "two words", "three" }, '"$@" keeps each parameter whole')
same(words("$@"), { "one", "two", "words", "three" }, "bare $@ splits")
same(words('"$*"'), { "one two words three" }, '"$*" is one word')
same(words("$?"), { "0" })
same(words("$"), { "$" }, "a dollar alone")
same(words("a$"), { "a$" })
same(words("$(echo hi)"), { "hi" }, "a substitution's trailing newlines go")
same(words("$(list)"), { "a", "b", "c" }, "an unquoted substitution splits")
same(words('"$(list)"'), { "a b\nc" }, "a quoted one does not")
same(words("x$(echo hi)y"), { "xhiy" })
same(words("$((1 + 2))"), { "3" }, "arithmetic")
same(words("$((n + 1))"), { "42" }, "arithmetic on a variable by name")
same(words("$(($n * 2))"), { "82" }, "and by $name")
same(words("$(( (1 + 2) * 3 ))"), { "9" }, "parentheses inside arithmetic")
same(words("~"), { "/Home" }, "a tilde")
same(words("~/notes.txt"), { "/Home/notes.txt" })
same(words("'~'"), { "~" }, "a quoted tilde")
same(words("a~"), { "a~" }, "a tilde not at the start")
same(words("~x"), { "~x" }, "~name is the word: there are no users")
same(words("{a,b,c}"), { "a", "b", "c" }, "braces")
same(words("x{a,b}y"), { "xay", "xby" })
same(words("{a,b}{1,2}"), { "a1", "a2", "b1", "b2" }, "two brace groups")
same(words("{a,{b,c}}"), { "a", "b", "c" }, "nested braces")
same(words("{1..4}"), { "1", "2", "3", "4" }, "a sequence")
same(words("{3..1}"), { "3", "2", "1" }, "a sequence down")
same(words("{0..10..5}"), { "0", "5", "10" }, "a sequence with a step")
same(words("{a..d}"), { "a", "b", "c", "d" }, "letters")
same(words("{}"), { "{}" }, "empty braces are the word")
same(words("{x}"), { "{x}" }, "braces with no comma are the word")
same(words("'{a,b}'"), { "{a,b}" }, "quoted braces are the word")
same(words("${x}{1,2}"), { "hello1", "hello2" }, "a parameter before braces")
same(words("*.txt"), { "notes.txt" }, "a glob")
same(words("'*.txt'"), { "*.txt" }, "a quoted star")
same(words("\\*.txt"), { "*.txt" }, "an escaped star")
same(words('"*".txt'), { "*.txt" }, "a star quoted in part")
same(words("*.none"), { "*.none" }, "a glob that matches nothing stays")
same(words("$star"), { "notes.txt" }, "an unquoted variable's star is a pattern, as in bash")
same(words('"$star"'), { "*.txt" }, "a quoted one is not")
same(words("x=*"), { "x=*" }, "a star after = with nothing matching")
same(words("My*"), { "My Pictures" }, "a match with a space is one word")
same(words("src/*.lua"), { "src/a.lua", "src/b.lua" })
same(words("$path"), { "/Home/My", "Pictures" }, "a path with a space, unquoted, splits")
same(words('"$path"'), { "/Home/My Pictures" }, "quoted, it does not")
same(expand.string("${x}-$1", ctx), "hello-one", "a string, for a redirection's file")

-- The nasty ones.
same(words([["a'b"'c"d']]), { "a'bc\"d" }, "each quote inside the other, joined")
same(words([['\']]), { "\\" }, "a backslash alone in single quotes")
same(words([["\$x"]]), { "$x" }, "an escaped dollar in double quotes")
same(words([[a\\b]]), { "a\\b" }, "an escaped backslash, bare")
same(words([["$(echo hi)"$x'$x']]), { "hihello$x" }, "three kinds of quoting in one word")
same(words([["${x:-a b}"]]), { "hello" })
same(words("${nothing:-a b}"), { "a", "b" }, "an unquoted default splits")
same(words([["${nothing:-a b}"]]), { "a b" }, "a quoted one does not")
same(words([["a"'']]), { "a" })
same(words([[""'']]), { "" }, "two empty quotes are one empty word")
same(words([[x"$empty"y]]), { "xy" })
same(words("$x$x"), { "hellohello" })
same(words([["$x"s]]), { "hellos" })
same(words([['a'\''b']]), { "a'b" }, "a single quote inside single quotes, the sh way")
same(words([["\"$x\""]]), { '"hello"' }, "escaped quotes round a variable")
same(words([[$(echo hi)$(echo hi)]]), { "hihi" })
same(words([['$(echo hi)']]), { "$(echo hi)" }, "no substitution in single quotes")
same(words("{a,b}$x"), { "ahello", "bhello" })
same(words([["{a,b}"x{1,2}]]), { "{a,b}x1", "{a,b}x2" }, "only the bare braces expand")
same(expand.value("*", ctx), "*", "an assignment's value is not globbed")

--------------------------------------------------------------------------
-- Globbing.
--------------------------------------------------------------------------

local function matches(p, n, want) check(glob.match(p, n) == want, ("%s against %s"):format(p, n)) end

matches("*", "anything", true)
matches("*", "", true)
matches("a*", "abc", true)
matches("a*", "bac", false)
matches("*c", "abc", true)
matches("*.lua", "x.lua", true)
matches("*.lua", "x.lua.bak", false)
matches("a*b*c", "aXXbYYc", true)
matches("a*b*c", "aXXbYY", false)
matches("?", "a", true)
matches("?", "ab", false)
matches("a?c", "abc", true)
matches("[abc]", "b", true)
matches("[abc]", "d", false)
matches("[a-c]x", "bx", true)
matches("[a-c]x", "dx", false)
matches("[!a-c]x", "dx", true)
matches("[^a-c]x", "ax", false)
matches("[]]", "]", true)
matches("\\*", "*", true)
matches("\\*", "a", false)
matches("a\\?", "a?", true)
matches("[", "[", true)
matches("a[", "a[", true)
matches("**", "x", true)
matches("*a*a*a*a*a*b", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", false)
check(glob.match("*.TXT", "notes.txt", true), "folded, case does not matter")
check(not glob.match("*.TXT", "notes.txt"), "not folded, it does")
check(glob.has_magic("*.c") and glob.has_magic("a?") and glob.has_magic("[ab]"), "magic")
check(not glob.has_magic("plain") and not glob.has_magic("\\*") and not glob.has_magic("a["),
      "not magic")

local function globs(p, want, cwd, what)
  same(glob.expand(p, fakefs, cwd or "/Home", { abs = files.abs }), want, what or ("glob " .. p))
end

globs("*", { "My Pictures", "Preferences", "hello.lua", "notes.txt", "src", "todo.md" },
      nil, "a star hides dot names")
globs(".*", { ".super" }, nil, "a pattern starting with a dot shows them")
globs("*.md", { "todo.md" })
globs("/Home/*.txt", { "/Home/notes.txt" }, nil, "absolute stays absolute")
globs("src/*", { "src/a.lua", "src/b.lua", "src/deep", "src/readme" })
globs("*/*.lua", { "src/a.lua", "src/b.lua" }, nil, "a pattern in the middle")
globs("src/**/*.lua", { "src/a.lua", "src/b.lua", "src/deep/c.lua" }, nil,
      "** reaches every depth, and not into a dot folder")
globs("**/*.lua", { "hello.lua", "src/a.lua", "src/b.lua", "src/deep/c.lua" }, nil,
      "** from here, nothing included")
globs("/Home/src/**/c.lua", { "/Home/src/deep/c.lua" })
globs("src/[ab].lua", { "src/a.lua", "src/b.lua" })
globs("src/?.lua", { "src/a.lua", "src/b.lua" })
globs("nothing*", {}, nil, "nothing")
globs("nowhere/*", {}, nil, "a folder that is not there")
globs("*", { "a.lua", "b.lua", "deep", "readme" }, "/Home/src", "relative to where you are")
globs("../*.md", { "../todo.md" }, "/Home/src", "a .. in a pattern")

--------------------------------------------------------------------------
-- History.
--------------------------------------------------------------------------

local h = history.new()

h:add("ls /Home")
h:add("cd /Temporary")
h:add("cd /Temporary")                 -- a duplicate, dropped
h:add("   ")                           -- blank, dropped
h:add(" secret")                       -- a leading space, not kept
h:add("grep three notes.txt")
h:add([[echo "a b" 'c d' last]])

same(#h.lines, 4, "four lines kept")
same(h:get(1), "ls /Home", "numbered from one")
same(h:next_number(), 5)

local function hx(line)
  local out, changed = h:expand(line)

  if out == nil then return "nil" end
  return out .. (changed and " *" or "")
end

same(hx("!!"), [[echo "a b" 'c d' last *]], "!!")
same(hx("!1"), "ls /Home *", "!n")
same(hx("!-2"), "grep three notes.txt *", "!-n")
same(hx("!cd"), "cd /Temporary *", "!prefix")
same(hx("!?three?"), "grep three notes.txt *", "!?text?")
same(hx("echo !$"), "echo last *", "!$")
same(hx("echo !^"), [[echo "a b" *]], "!^ is the first argument, quotes kept")
same(hx("echo !*"), [[echo "a b" 'c d' last *]], "!*")
same(hx("!!:2"), "'c d' *", "!!:n")
same(hx("!1:1"), "/Home *", "!n:n")
same(hx("!1:0"), "ls *")
same(hx("!!:1-2"), [["a b" 'c d' *]], "!!:n-m")
same(hx("sudo !!"), [[sudo echo "a b" 'c d' last *]], "!! inside a line")
same(hx("echo hi!"), "echo hi!", "a ! at the end is a !")
same(hx("echo a ! b"), "echo a ! b", "a ! before a space is a !")
same(hx("x != y"), "x != y", "!= is not an event")
same(hx("print('done!')"), "print('done!')", "no events in single quotes")
same(hx('print("wow!great")'), 'print("wow!great")', "nor in double quotes")
same(hx("echo \\!!"), "echo \\!!", "an escaped !")
same(hx("ls"), "ls", "nothing to expand")
check(h:expand("!nothing") == nil, "an event not found is an error")
check(h:expand("!99") == nil, "a number not there is an error")
same(hx("^last^first"), [[echo "a b" 'c d' first *]], "^old^new, csh's")
same(hx("^three^four"), "nil", "^old^new, old not in the line before")

h:add("grep four notes.txt")
same(hx("^nothere^x"), "nil", "^old^new with old not there")

local n, line = h:search("cd")
same({ n, line }, { 2, "cd /Temporary" }, "search back")
n, line = h:search("cd", 2)
same(n, nil, "search back past the oldest")
n, line = h:prefix("grep")
same({ n, line }, { 5, "grep four notes.txt" }, "the newest with a prefix")
n, line = h:prefix("grep", 5)
same({ n, line }, { 3, "grep three notes.txt" }, "the one before it")

same(history.words_of([[a "b c" 'd e' f\ g]]), { "a", '"b c"', "'d e'", "f\\ g" }, "words, quoted")

-- Kept across boots, a line with a newline in it included.
local hh = history.new()

hh:add("for x in a\ndo echo $x\ndone")
hh:add([[echo back\slash]])
check(hh:save(fakefs, "/Home/Preferences/hist"), "history written")

local hr = history.new()

hr:load(fakefs, "/Home/Preferences/hist")
same(hr.lines, hh.lines, "and read back the same, newlines and backslashes kept")

-- A limit: the oldest go, and the numbers stay.
local hl = history.new(3)

for i = 1, 5 do hl:add("line " .. i) end
same(hl.lines, { "line 3", "line 4", "line 5" }, "kept to the limit")
same(hl:get(3), "line 3", "numbers do not change when the oldest go")
same(hl:get(1), nil)

--------------------------------------------------------------------------
-- Completion.
--------------------------------------------------------------------------

local cctx = {
  fs = fakefs, cwd = "/Home", home = "/Home", abs = files.abs,
  commands = function() return { "ls", "lsdev", "lsusb", "cat", "cd", "grep" } end,
  vars = function() return { "HOME", "HISTORY", "x" } end,
}

local function comp(line, cursor)
  local r = complete.complete(line, cursor or #line, cctx)

  if not r then return "nil" end
  return line:sub(1, r.start - 1) .. r.insert .. line:sub(r.stop + 1)
         .. (r.unique and "" or (" | " .. table.concat(r.candidates, ",")))
end

same(comp("gr"), "grep ", "a command, unique")
same(comp("ls"), "ls | ls,lsdev,lsusb", "a command, several")
same(comp("lsd"), "lsdev ")
same(comp("zz"), "nil", "nothing fits")
same(comp("cat no"), "cat notes.txt ", "a file, unique")
same(comp("cat s"), "cat src/", "a folder ends in /")
same(comp("cat src/"), "cat src/ | a.lua,b.lua,deep/,readme", "in a folder")
same(comp("cat src/d"), "cat src/deep/")
same(comp("cat My"), "cat My\\ Pictures/", "a space is escaped")
same(comp('cat "My'), 'cat "My Pictures/', "inside a quote it is not")
same(comp('cat "My Pictures/s'), 'cat "My Pictures/sea photo.png" ', "a quote is closed after a file")
same(comp("cat My\\ P"), "cat My\\ Pictures/", "a word already escaped")
same(comp("cat /Home/t"), "cat /Home/todo.md ", "an absolute path")
same(comp("cat ~/t"), "cat ~/todo.md ", "a path under ~, the ~ kept")
same(comp("cat ."), "cat .super ", "a dot shows dot names")
same(comp("ls | gr"), "ls | grep ", "a command after a pipe")
same(comp("a && c"), "a && c | cat,cd", "after &&")
same(comp("echo $HI"), "echo $HISTORY ", "a variable")
same(comp("echo $H"), "echo $H | $HISTORY,$HOME", "several variables")
same(comp("echo ${HO"), "echo ${HOME} ", "a variable in braces")
same(comp("./s"), "./src/", "a command with a / is a path")
same(comp("cat no", 5), "cat notes.txt o", "the word at the cursor, in the middle of a line")
same(comp("cat src/x"), "nil")
same(comp("ls > no"), "ls > notes.txt ", "a file after a redirection")

same(complete.common({ "abc", "abd", "ab" }), "ab")
same(complete.common({}), "")
same(complete.columns({ "a", "bb", "ccc", "d" }, 10), { "a    ccc", "bb   d" }, "columns, down first")

--------------------------------------------------------------------------
-- The prompt.
--------------------------------------------------------------------------

local function rendered(fmt, facts)
  local runs, plain = prompt.render(fmt, facts)
  local parts = {}

  for _, r in ipairs(runs) do parts[#parts + 1] = (r.colour and ("<" .. r.colour .. ">") or "") .. r.text end
  return plain, table.concat(parts)
end

same(rendered(nil, {}), "kosmos> ", "the default is the old prompt, exactly")
same(rendered("%~> ", { cwd = "/Home/src", home = "/Home" }), "~/src> ", "%~")
same(rendered("%~> ", { cwd = "/Home", home = "/Home" }), "~> ")
same(rendered("%~> ", { cwd = "/Homework", home = "/Home" }), "/Homework> ", "a prefix is not home")
same(rendered("%/ %c", { cwd = "/Home/src" }), "/Home/src src")
same(rendered("%c", { cwd = "/" }), "/")
same(rendered("%m%#", { host = "t14" }), "t14>")
same(rendered("[%?]", { status = 127 }), "[127]")
same(rendered("%h %j", { history = 12, jobs = 2 }), "12 2")
same(rendered("%T %D", { time = { hour = 9, min = 5, year = 2026, month = 11, day = 29 } }),
     "09:05 2026-11-29")
same(rendered("100%%"), "100%")
same(rendered("%(?.ok.bad)", { status = 0 }), "ok", "%(?.yes.no)")
same(rendered("%(?.ok.bad)", { status = 1 }), "bad")
same(rendered("%(j.[%j].)", { jobs = 1 }), "[1]")
same(rendered("%(j.[%j].)", { jobs = 0 }), "")
same(rendered("%q"), "%q", "an unknown escape is itself")
same(select(2, rendered("%F{good}%~%f> ", { cwd = "/Home", home = "/Home" })), "<good>~> ",
     "a colour, as a run")
same(select(2, rendered("%(?..%F{bad}%? %f)> ", { status = 2 })), "<bad>2 > ")

--------------------------------------------------------------------------
-- The line editor, typed at, and the screen it leaves read back.
--------------------------------------------------------------------------

-- A screen of one line: characters written over, `\b` back one, `\n` a
-- new line. What a serial terminal and the framebuffer both do.
local function screen()
  local s = { rows = { "" }, col = 0 }

  -- A cell a character, whatever it is in bytes, as both sinks draw
  -- (`docs/keys.md` K3): ñ is one cell and one `\b`.
  function s.write(text)
    for _, code in utf8.codes(text) do
      local c = utf8.char(code)

      if c == "\b" then
        if s.col > 0 then s.col = s.col - 1 end
      elseif c == "\n" then
        s.rows[#s.rows + 1] = ""
        s.col = 0
      else
        local cellsof = {}

        for _, k in utf8.codes(s.rows[#s.rows]) do cellsof[#cellsof + 1] = utf8.char(k) end
        while #cellsof < s.col do cellsof[#cellsof + 1] = " " end
        cellsof[s.col + 1] = c
        s.rows[#s.rows] = table.concat(cellsof)
        s.col = s.col + 1
      end
    end
  end

  function s.line() return (s.rows[#s.rows]:gsub("%s+$", "")) end

  return s
end

local ESC = "\27"
local LEFT, RIGHT, UP, DOWN = ESC .. "[D", ESC .. "[C", ESC .. "[A", ESC .. "[B"
local HOME, END, DEL = ESC .. "[H", ESC .. "[F", ESC .. "[3~"

local function typed(keys, opts)
  local ed = lineedit.new(opts or {})
  local scr = screen()

  scr.write("> ")

  local acts, result = ed:feed(keys)

  for _, a in ipairs(acts) do
    if a[1] == "text" then scr.write(a[2]) else scr.write("> ") end
  end

  return result, scr, ed
end

local function edits(keys, want_line, want_screen, what, opts)
  local result, scr, ed = typed(keys .. "\r", opts)

  same(result and result.line, want_line, what .. " (the line)")
  -- The screen, as it was before Return moved off it.
  same((scr.rows[#scr.rows - 1]:gsub("%s+$", "")),
       ((want_screen or ("> " .. tostring(want_line))):gsub("%s+$", "")),
       what .. " (the screen)")

  return ed
end

edits("hello", "hello", nil, "typing")
edits("helo" .. LEFT .. "l", "hello", nil, "inserting in the middle")
edits("hxllo" .. HOME .. RIGHT .. RIGHT .. "\127e", "hello", nil, "backspace in the middle")
edits("hello" .. HOME .. DEL, "ello", nil, "delete under the cursor")
edits("abc\1X", "Xabc", nil, "Control-A")
edits("abc\1\5X", "abcX", nil, "Control-E")
edits("abc" .. LEFT .. LEFT .. "\11", "a", nil, "Control-K")
edits("abc" .. LEFT .. "\21", "c", nil, "Control-U")
edits("ls /Home/src\23", "ls /Home/", nil, "Control-W takes a word back to a /")
edits("one two\23\23", "", nil, "Control-W twice")
edits("one two\23\1\25 ", "two one ", "> two one", "Control-Y puts back what was taken")
edits("ab\2\2X\6\6Y", "XabY", nil, "Control-B and Control-F")
edits("one two" .. ESC .. "b" .. "X", "one Xtwo", nil, "Alt-B")
edits("one two" .. HOME .. ESC .. "f" .. "X", "oneX two", nil, "Alt-F")
edits("one two" .. ESC .. "[1;5D" .. "X", "one Xtwo", nil, "Control-left")
edits("a" .. ESC .. "[5~" .. "b", "ab", nil, "Page Up is taken whole and dropped")
edits("a" .. ESC .. "[1;2A" .. "b", "ab", nil, "Shift-Up is taken whole")
edits("abc\8\8", "a", nil, "backspace as Control-H")
edits("long line here" .. HOME .. "\11short", "short", "> short", "a shorter line blanks the rest")
edits("a\9b", "ab", nil, "Tab with nothing to complete does nothing")

-- Characters past ASCII, a cell each (`docs/keys.md` K3).
edits("año", "año", nil, "typing ñ")
edits("ao" .. LEFT .. "ñ", "año", nil, "ñ inserted in the middle")
edits("añb\127o", "año", nil, "backspace takes ñ's two bytes as one")
edits("¿Qué año?" .. HOME .. RIGHT .. RIGHT .. RIGHT .. DEL .. "e",
      "¿Que año?", nil, "moving over ¿, and deleting é whole")
edits("€uro" .. HOME .. DEL, "uro", nil, "delete under the cursor takes € whole")
edits("pingüino" .. LEFT .. LEFT .. LEFT .. "\127u", "pinguino", nil,
      "backspace over ü in the middle")
edits("a\195b", "ab", nil, "a character cut short is dropped")
edits("a\128b", "ab", nil, "a byte that starts nothing is dropped")
edits("x\240\159\152\128y", "x\240\159\152\128y", nil, "an emoji, four bytes, one cell")

local r1 = typed("abc\3")
check(r1 and r1.cancel and r1.line == "", "Control-C abandons the line")

local r2 = typed("\4")
check(r2 and r2.eof, "Control-D on an empty line is the end")

local r3 = typed("ab" .. LEFT .. "\4\r")
same(r3 and r3.line, "a", "Control-D under the cursor deletes")

-- Two lines in one burst are two lines.
do
  local ed = lineedit.new{}
  local _, first = ed:feed("one\rtwo\r")

  same(first and first.line, "one", "the first of two lines")
  check(ed:has_pending(), "the second is kept")

  local _, second = ed:feed("")
  same(second and second.line, "two", "and given next")
end

-- A Return sent as CR LF is one Return, even split across two feeds.
do
  local ed = lineedit.new{}
  local _, first = ed:feed("one\r")

  same(first and first.line, "one", "CR ends the line")

  local _, none = ed:feed("\n")
  check(none == nil, "the LF after it is not an empty line")

  local _, second = ed:feed("two\r\nthree\n")
  same(second and second.line, "two", "CR LF in one burst")
  local _, third = ed:feed("")
  same(third and third.line, "three", "and an LF alone still ends a line")
  local _, blank = ed:feed("\n")
  same(blank and blank.line, "", "an LF after an LF is an empty line")
end

-- History in the editor.
local eh = history.new()

eh:add("ls /Home")
eh:add("cd /Temporary")
eh:add("ls /Kosmos")

edits(UP, "ls /Kosmos", nil, "up", { history = eh })
edits(UP .. UP, "cd /Temporary", nil, "up twice", { history = eh })
edits(UP .. UP .. UP .. UP, "ls /Home", nil, "up past the oldest stays there", { history = eh })
edits(UP .. UP .. DOWN, "ls /Kosmos", nil, "down", { history = eh })
edits("typed" .. UP .. DOWN, "typed", nil, "down past the newest is what was typed", { history = eh })
edits("ls" .. UP, "ls /Kosmos", nil, "up with a prefix", { history = eh })
edits("ls" .. UP .. UP, "ls /Home", nil, "only lines with the prefix", { history = eh })
edits("\16\16", "cd /Temporary", nil, "Control-P", { history = eh })
edits(UP .. "x", "ls /Kosmosx", nil, "a recalled line is edited", { history = eh })
edits("\18Tem", "cd /Temporary", nil, "Control-R finds and Return takes it", { history = eh })
edits("\18ls\18", "ls /Home", nil, "Control-R again is older", { history = eh })
edits("\18ls\18\18", "ls /Home", nil, "and stays at the oldest", { history = eh })
edits("keep\18zzz\7", "keep", nil, "Control-G puts back what was typed", { history = eh })
edits("\18Tem\5!", "cd /Temporary!", nil, "a key that edits takes the match to edit",
      { history = eh })
edits("\18Tem" .. LEFT .. "X", "cd /TemporarXy", nil, "and an arrow", { history = eh })

do
  local result, scr = typed("\18Kos", { history = eh })

  check(result == nil, "searching is not a line")
  same(scr.line(), "> (search)`Kos': ls /Kosmos", "what a search shows")
end

-- Completion in the editor.
local copts = {
  complete = function(line, cursor) return complete.complete(line, cursor, cctx) end,
  columns = function(names) return complete.columns(names, 40) end,
}

edits("gr\9three", "grep three", nil, "Tab completes a command", copts)
edits("cat s\9a\9", "cat src/a.lua ", nil, "Tab into a folder and on", copts)

do
  local result, scr = typed("cat src/\9\9", copts)

  check(result == nil, "a listing is not a line")
  same(scr.rows[#scr.rows - 1]:gsub("%s+$", ""), "a.lua   b.lua   deep/   readme",
       "the second Tab lists what could follow")
  same(scr.line(), "> cat src/", "and the line comes back after it")
end

--------------------------------------------------------------------------
-- Lua or a command.
--------------------------------------------------------------------------

local lua_names = { print = true, fs = true, help = true, t = true, x = true }
local function lua_name(w) return lua_names[w] == true end

local function classed(line)
  local kind, text, unfinished = shell.classify(line, lua_name)
  return kind .. (unfinished and "+" or "") .. ":" .. text
end

same(classed("2 + 2"), "lua:2 + 2", "an expression")
same(classed('("hello"):upper()'), 'lua:("hello"):upper()')
same(classed('print("hi")'), 'lua:print("hi")', "a call of something Lua has")
same(classed('print "hi"'), 'lua:print "hi"')
same(classed("help"), "lua:help", "help names a value, as it always has")
same(classed('fs.list("/Home")'), 'lua:fs.list("/Home")')
same(classed("x = 3"), "lua:x = 3", "an assignment")
same(classed("y=3"), "shell:y=3", "name=value, unspaced, is the shell's")
same(classed("x=pear"), "shell:x=pear", "even of a name Lua has")
same(classed("t={1, 2}"), "lua:t={1, 2}", "a value only Lua means")
same(classed('l=fs.list("/")'), 'lua:l=fs.list("/")', "a call is Lua's")
same(classed("a, b = 1, 2"), "lua:a, b = 1, 2")
same(classed("for i = 1, 3 do print(i) end"), "lua:for i = 1, 3 do print(i) end", "Lua's for")
same(classed("for f in *.txt; do echo $f; done"), "shell:for f in *.txt; do echo $f; done",
     "the shell's for")
same(classed("if x then print(1) end"), "lua:if x then print(1) end", "Lua's if")
same(classed("if test -f x; then echo y; fi"), "shell:if test -f x; then echo y; fi",
     "the shell's if")
same(classed("function f() return 1 end"), "lua:function f() return 1 end")
same(classed("function greet { echo hi; }"), "shell:function greet { echo hi; }")
same(classed("greet() { echo hi; }"), "shell:greet() { echo hi; }")
same(classed("function f()"), "lua+:function f()", "unfinished Lua asks for more")
same(classed("for i = 1, 3 do"), "lua+:for i = 1, 3 do")
same(classed("ls"), "shell:ls", "a bare word Lua does not know")
same(classed("devices"), "shell:devices")
same(classed("ls -l /Home"), "shell:ls -l /Home")
same(classed("ls > out.txt"), "shell:ls > out.txt", "a redirection is not a comparison")
same(classed("cat a | grep b"), "shell:cat a | grep b")
same(classed("echo \"hi\""), "shell:echo \"hi\"", "a call-shaped line of a word Lua does not know")
same(classed("x > 3"), "lua:x > 3", "a comparison of something Lua has")
same(classed("/print hello"), "shell:print hello", "a slash means the command")
same(classed("/ps"), "shell:ps")
same(classed("/Home/hello.lua"), "shell:/Home/hello.lua", "a file by its path")
same(classed("./hello.lua arg"), "shell:./hello.lua arg")
same(classed("hello.lua"), "shell:hello.lua", "a file from here")
same(classed("t.lua"), "lua:t.lua", "a field of something Lua has")
same(classed('"/Home/my programs/hi.lua"'), 'shell:"/Home/my programs/hi.lua"', "a quoted file")
same(classed("=1+1"), "lua:return 1+1", "= is Lua's expression")
same(classed("x=1; echo $x"), "shell:x=1; echo $x", "a line Lua cannot read")
same(classed("   "), "empty:", "blank")
same(classed("# a note"), "empty:# a note", "a comment")
same(classed("{1, 2}"), "lua:{1, 2}")
same(classed("!!"), "shell:!!")

--------------------------------------------------------------------------
-- Whole lines, carried out.
--------------------------------------------------------------------------

local said, started, lua_ran

-- Programs, as a runner would start them: each named, what it would print.
local PROGRAMS = {
  ls = function(args, how)
    local path = files.abs(files.words(args)[1], how.cwd)
    local names = fakefs.list(path)

    if not names then return 1, "ls: " .. path .. ": no such directory\n" end
    return 0, table.concat(names, "\n") .. "\n"
  end,
  cat = function(args, how)
    local out = {}
    local list = files.words(args)

    if #list == 0 then return 0, how.input or "" end

    for _, w in ipairs(list) do
      local t = fakefs.read(files.abs(w, how.cwd))
      if not t then return 1, "cat: " .. w .. ": no such file\n" end
      out[#out + 1] = t
    end

    return 0, table.concat(out)
  end,
  grep = function(args, how)
    local w = files.words(args)
    local text = w[2] and fakefs.read(files.abs(w[2], how.cwd)) or how.input or ""
    local out, found = {}, false

    for l in text:gmatch("[^\n]+") do
      if l:find(w[1], 1, true) then out[#out + 1] = l .. "\n" found = true end
    end

    return found and 0 or 1, table.concat(out)
  end,
  wc = function(_, how)
    local n = 0
    for _ in (how.input or ""):gmatch("[^\n]*\n") do n = n + 1 end
    return 0, n .. "\n"
  end,
  fail = function() return 3, "" end,
  args = function(args) return 0, "<" .. args .. ">\n" end,
  ["/Home/hello.lua"] = function(args) return 0, "hello " .. args .. "\n" end,
}

local function new_shell(extra)
  said, started, lua_ran = {}, {}, {}

  local next_id = 100

  local opts = {
    fs = fakefs,
    files = files,
    out = function(text) said[#said + 1] = text end,
    exists = function(name) return PROGRAMS[name] ~= nil end,
    programs = function()
      local names = {}
      for k in pairs(PROGRAMS) do if not k:find("/") then names[#names + 1] = k end end
      return names
    end,
    run = function(argv, how)
      started[#started + 1] = { argv = argv, how = how }

      local p = PROGRAMS[argv[1]]

      if not p then return 127, "" end
      if how.detach then
        next_id = next_id + 1
        return 0, nil, next_id
      end

      local status, output = p(how.args, how)

      if not how.capture then
        said[#said + 1] = output
        return status
      end

      return status, output
    end,
    lua = function(src) lua_ran[#lua_ran + 1] = src return 0 end,
    lua_name = lua_name,
    lua_var = function(name) if name == "luanum" then return 42 end end,
    home = "/Home",
    cwd = "/Home",
    rc = false,
    history_file = false,
    alive = function(id) return id ~= 101 end,
    wait = function() return 0 end,
  }

  for k, v in pairs(extra or {}) do opts[k] = v end

  return shell.new(opts)
end

local function out() return table.concat(said) end

local function runs(sh, line, want, what)
  said = {}
  sh:line(line)
  same(out(), want, what or line)
end

local sh = new_shell()

runs(sh, "echo hello world", "hello world\n", "echo")
runs(sh, "echo -n a; echo b", "ab\n", "echo -n")
runs(sh, "echo -e 'a\\tb'", "a\tb\n", "echo -e")
runs(sh, "echo 'a  b'   c", "a  b c\n", "quotes keep spacing, words do not")
runs(sh, "x=hello; echo $x", "hello\n", "a variable set and read")
runs(sh, "echo ${x}_and_$x", "hello_and_hello\n")
runs(sh, "echo $luanum", "42\n", "a Lua global's value is a variable")
runs(sh, "false; echo $?", "1\n", "$?")
runs(sh, "true && echo yes", "yes\n", "&&")
runs(sh, "false && echo yes", "", "&& after a failure")
runs(sh, "false || echo no", "no\n", "||")
runs(sh, "true && false || echo was $?", "was 1\n", "$? is the step before's, inside && and ||")
runs(sh, "true || echo no", "")
runs(sh, "false && echo a || echo b", "b\n", "&& then ||")
runs(sh, "! false && echo negated", "negated\n", "!")
runs(sh, "pwd", "/Home\n", "pwd")
runs(sh, "cd src", "/Home/src\n", "cd prints where it went, as it always has")
runs(sh, "pwd", "/Home/src\n")
runs(sh, "cd ..", "/Home\n", "cd ..")
runs(sh, "cd /Temporary", "/Temporary\n")
runs(sh, "cd -", "/Home\n", "cd -")
runs(sh, "cd", "/Home\n", "cd alone is home")
runs(sh, "cd /nowhere", "cd: /nowhere: no such directory: /nowhere\n", "cd somewhere not there")
runs(sh, "pushd src", "/Home/src /Home\n", "pushd")
runs(sh, "pushd /Temporary", "/Temporary /Home/src /Home\n")
runs(sh, "popd", "/Home/src /Home\n", "popd")
runs(sh, "popd", "/Home\n")
runs(sh, "popd", "popd: the stack is empty\n")
runs(sh, "dirs", "/Home\n")

-- Programs.
runs(sh, "ls src", "a.lua\nb.lua\ndeep\nreadme\n", "a program, by name")
same(started[#started].how.args, "src", "its arguments")
same(started[#started].how.cwd, "/Home", "and where it runs from")
check(not started[#started].how.capture, "printing to the console, not captured")
runs(sh, "args 'a b' c", "<\"a b\" c>\n", "arguments handed on quoted, as files.words reads them")
runs(sh, "args \"say \\\"hi\\\"\"", "<\"say \\\"hi\\\"\">\n", "a quote inside an argument")
runs(sh, "args ''", "<\"\">\n", "an empty argument")
runs(sh, "args *.txt", "<notes.txt>\n", "a glob is expanded for a program")
runs(sh, "args '*.txt'", "<*.txt>\n", "a quoted one is not")
runs(sh, "args {a,b}.lua", "<a.lua b.lua>\n", "braces")
runs(sh, "nothere", "kosmos: nothere: no such command or program\n", "a name nothing has")
runs(sh, "./hello.lua x", "hello x\n", "a file from where you are")
same(started[#started].argv[1], "/Home/hello.lua", "a file is run by its whole path")
runs(sh, "/Home/hello.lua", "hello \n", "a file by its path")
runs(sh, "run args a", "<a>\n", "run, the old spelling")
runs(sh, "fail; echo $?", "3\n", "a program's status")

-- Pipes and redirections.
runs(sh, "cat notes.txt | grep t", "two\nthree\n", "a pipe")
same(started[#started].how.input, "one\ntwo\nthree\n", "the right side reads what the left printed")
check(started[#started - 1].how.capture, "the left side's output was captured")
runs(sh, "cat notes.txt | grep t | wc", "2\n", "three stages")
runs(sh, "echo one two | cat", "one two\n", "a builtin into a program")
runs(sh, "ls src > /Temporary/out", "", "a redirection")
same(nodes["/Temporary/out"] and nodes["/Temporary/out"].text, "a.lua\nb.lua\ndeep\nreadme\n",
     "the file holds what it printed")
runs(sh, "echo more >> /Temporary/out", "", ">>")
same(nodes["/Temporary/out"].text, "a.lua\nb.lua\ndeep\nreadme\nmore\n", "appended")
runs(sh, "echo new > /Temporary/out", "")
same(nodes["/Temporary/out"].text, "new\n", "> replaces")
runs(sh, "grep two < notes.txt", "two\n", "<")
runs(sh, "cat < nothere", "kosmos: nothere: no such file\n", "< from nothing")
runs(sh, "echo gone > /dev/null", "", "/dev/null")
runs(sh, "nothere 2> /Temporary/err", "", "2> takes what the shell says")
same(nodes["/Temporary/err"].text, "kosmos: nothere: no such command or program\n")
runs(sh, "nothere 2>&1 | cat", "kosmos: nothere: no such command or program\n", "2>&1 into a pipe")
runs(sh, "echo a > '/Temporary/with space'", "")
check(nodes["/Temporary/with space"] ~= nil, "a quoted file name")
runs(sh, "f=/Temporary/v; echo x > $f", "")
same(nodes["/Temporary/v"].text, "x\n", "a file name from a variable")
runs(sh, "echo $(echo inner)", "inner\n", "a command substitution of a builtin")
runs(sh, "echo \"[$(cat notes.txt | grep two)]\"", "[two]\n", "of a pipe, in quotes")
runs(sh, "n=$(cat notes.txt | wc); echo $n", "3\n", "into a variable")
runs(sh, "{ echo a; echo b; } > /Temporary/g", "", "a group redirected")
same(nodes["/Temporary/g"].text, "a\nb\n")

-- Here-documents and here-strings.
runs(sh, "cat <<EOF\none\ntwo\nEOF", "one\ntwo\n", "a here-document is what is read")
same(started[#started].how.input, "one\ntwo\n", "handed to the program as its input")
runs(sh, "y=sea; cat <<EOF\nthe $y and $((1 + 2)) and $(echo sub)\nEOF",
     "the sea and 3 and sub\n", "an unquoted one expands")
runs(sh, "cat <<'EOF'\nthe $y and $(echo sub)\nEOF", "the $y and $(echo sub)\n",
     "a quoted one does not")
runs(sh, "cat <<EOF\n'quotes' and \"these\" stay\nEOF", "'quotes' and \"these\" stay\n",
     "its quotes are characters")
runs(sh, "cat <<EOF | grep t\none\ntwo\nthree\nEOF", "two\nthree\n", "into a pipe")
runs(sh, "cat <<EOF > /Temporary/h\nkept\nEOF", "", "and to a file")
same(nodes["/Temporary/h"] and nodes["/Temporary/h"].text, "kept\n")
runs(sh, "while read a b; do echo [$b-$a]; done <<EOF\n1 x\n2 y\nEOF", "[x-1]\n[y-2]\n",
     "a loop reading one")
runs(sh, "f() { cat <<-EOF\n\t\tindented\n\tEOF\n}; f", "indented\n", "<<- in a function")
runs(sh, "grep b <<<'a b c'", "a b c\n", "a here-string")
runs(sh, "read v <<<$y; echo got-$v", "got-sea\n", "a here-string, expanded")
do
  -- Typed a line at a time, as at the prompt: it asks for more until the
  -- closing line.
  said = {}
  local _, more1 = sh:line("cat <<END")
  local _, more2 = sh:line("first line")
  local _, more3 = sh:line("END")

  check(more1 and more2 and not more3, "a here-document typed line by line asks for more")
  same(out(), "first line\n", "and runs when its closing line comes")
end

-- case.
runs(sh, "case pear in apple) echo a;; pear) echo p;; esac", "p\n", "case")
runs(sh, "case fig in apple|fig) echo af;; *) echo other;; esac", "af\n", "alternatives")
runs(sh, "case kiwi in apple) echo a;; *) echo other;; esac", "other\n", "* catches the rest")
runs(sh, "case kiwi in apple) echo a;; esac; echo $?", "0\n", "no match is nought")
runs(sh, "case notes.txt in *.md) echo md;; *.txt) echo txt;; esac", "txt\n", "a pattern")
runs(sh, "case x in [a-z]) echo low;; esac", "low\n", "a bracket")
runs(sh, "case '*' in '*') echo star;; *) echo any;; esac", "star\n", "a quoted star is a star")
runs(sh, "case abc in '*') echo star;; *) echo any;; esac", "any\n", "and matches only one")
runs(sh, "p='a*'; case abc in $p) echo var;; esac", "var\n", "a pattern from a variable")
runs(sh, "w='two words'; case $w in 'two words') echo whole;; esac", "whole\n",
     "the word is not split")
runs(sh, "case a in a) echo one; echo two;; esac", "one\ntwo\n", "a list in an item")
runs(sh, "case b in a) echo a;; b) false;; esac; echo $?", "1\n", "the item's status")
runs(sh, "for f in a.lua b.txt; do case $f in *.lua) echo lua $f;; *) echo not $f;; esac; done",
     "lua a.lua\nnot b.txt\n", "case in a loop")
runs(sh, "case $nothing in '') echo empty;; esac", "empty\n", "an empty word")
runs(sh, "case x in x) echo first;; x) echo second;; esac", "first\n", "only the first match runs")

-- Scripting.
runs(sh, "if true; then echo yes; else echo no; fi", "yes\n", "if")
runs(sh, "if false; then echo yes; else echo no; fi", "no\n", "else")
runs(sh, "if false; then echo 1; elif true; then echo 2; fi", "2\n", "elif")
runs(sh, "for f in a b c; do echo $f; done", "a\nb\nc\n", "for")
runs(sh, "for f in src/*.lua; do echo file $f; done", "file src/a.lua\nfile src/b.lua\n",
     "for over a glob")
runs(sh, "for i in {1..3}; do echo $i; done", "1\n2\n3\n", "for over a sequence")
runs(sh, "i=0; while test $i -lt 3; do echo $i; i=$((i + 1)); done", "0\n1\n2\n", "while")
runs(sh, "i=0; until [ $i -ge 2 ]; do echo $i; i=$((i+1)); done", "0\n1\n", "until and [")
runs(sh, "for i in 1 2 3 4; do if [ $i = 3 ]; then break; fi; echo $i; done", "1\n2\n", "break")
runs(sh, "for i in 1 2 3; do if [ $i = 2 ]; then continue; fi; echo $i; done", "1\n3\n",
     "continue")
runs(sh, "for a in 1 2; do for b in x y; do if [ $b = y ]; then continue 2; fi; echo $a$b; done; done",
     "1x\n2x\n", "continue 2")
runs(sh, "break", "break: not in a loop\n")
runs(sh, "greet() { echo hello $1; }; greet you", "hello you\n", "a function")
runs(sh, "greet there", "hello there\n", "and it stays")
runs(sh, "count() { echo $#; }; count a 'b c' d", "3\n", "its own $#")
runs(sh, "both() { echo \"$@\"; }; both 'a  b' c", "a  b c\n", "\"$@\" in a function")
runs(sh, "ret() { return 4; echo never; }; ret; echo $?", "4\n", "return")
runs(sh, "v=outer; f() { local v=inner; echo $v; }; f; echo $v", "inner\nouter\n", "local")
runs(sh, "g() { w=set; }; g; echo $w", "set\n", "a variable set in a function is the shell's")
runs(sh, "fact() { if [ $1 -le 1 ]; then echo 1; else echo $(( $1 * $(fact $(( $1 - 1 ))) )); fi; }; fact 5",
     "120\n", "a recursive function")
runs(sh, "(cd /Temporary; x=inside); pwd; echo $x", "/Temporary\n/Home\nhello\n",
     "a subshell keeps nothing")
runs(sh, "test -f notes.txt && echo file", "file\n", "test -f")
runs(sh, "test -d src && echo dir", "dir\n", "test -d")
runs(sh, "test -e nothere || echo absent", "absent\n", "test -e")
runs(sh, "[ -z '' ] && [ -n x ] && echo strings", "strings\n")
runs(sh, "[ a != b -a 1 -eq 1 ] && echo both", "both\n", "-a")
runs(sh, "[ ! -d notes.txt ] && echo notdir", "notdir\n", "!")
runs(sh, "[ 1 -lt x ]", "test: integers expected\n")
runs(sh, "set -- p q; echo $2 $#", "q 2\n", "set --")
runs(sh, "shift; echo $1", "q\n", "shift")
runs(sh, "echo $((7 / 2)) $((-7 / 2)) $((-7 % 2)) $((2 ** 10)) $((6 ^ 3)) $((1 < 2))",
     "3 -3 -1 1024 5 1\n", "bash's arithmetic: integers, toward nought, C's operators")
runs(sh, "n=5; echo $((n += 2)) $n $((n++)) $n $((--n))", "7 7 7 8 7\n",
     "arithmetic sets the shell's variables")
runs(sh, "echo $((0x1f)) $((017)) $((2#101)) $((1 << 4 | 1))", "31 15 5 17\n",
     "hex, octal, a base and the bit operators")
runs(sh, "echo $((1 ? 2 : 3)) $((0 && 1/0)) $((1 || 1/0)) $((a = 3, a * 2))", "2 0 1 6\n",
     "the conditional, short circuits and the comma")
runs(sh, "echo $((2 ** 3 ** 2)) $((unset_name + 1)) $(( ))", "512 1 0\n",
     "power to the right, an unset name is nought, empty is nought")
runs(sh, "printf '%s=%d\\n' a 1 b 2", "a=1\nb=2\n", "printf, the format used again")
runs(sh, "printf '%5.1f|%-3s|\\n' 3.14159 x", "  3.1|x  |\n")
runs(sh, "echo a | read first; echo $first", "a\n", "read from a pipe")
runs(sh, "cat notes.txt | while read l; do echo [$l]; done", "[one]\n[two]\n[three]\n",
     "while read, a line each")
runs(sh, "printf 'a b c\\n' | read one rest; echo $one/$rest", "a/b c\n", "read's last name takes the rest")
runs(sh, "eval 'echo evaluated'", "evaluated\n", "eval")
runs(sh, "set -e; false; echo not reached", "", "set -e stops the line")
runs(sh, "echo after", "after\n", "and the shell goes on")
runs(sh, "set +e; false; echo reached", "reached\n", "set +e")
runs(sh, "if false; then :; fi; echo $?", "0\n", "an if with nothing taken is 0")
runs(sh, "set -x; echo traced; set +x", "+ echo traced\ntraced\n+ set +x\n", "set -x")
runs(sh, "nothere &> /Temporary/both; echo $?", "127\n", "&> takes both")
same(nodes["/Temporary/both"].text, "kosmos: nothere: no such command or program\n")
runs(sh, "echo \"it's\" 'a \"test\"' a\\ b", "it's a \"test\" a b\n", "quotes of every kind at once")
runs(sh, "echo '|;&<>'", "|;&<>\n", "operators quoted are text")
runs(sh, "echo a\\|b", "a|b\n", "an escaped pipe")
runs(sh, "echo #nothing", "\n", "a comment after a command")
runs(sh, "x='a  b'; args $x; args \"$x\"", "<a b>\n<\"a  b\">\n", "splitting a variable, and not")
runs(sh, "empty=; args $empty end", "<end>\n", "an empty variable is no argument")
runs(sh, "args \"$empty\" end", "<\"\" end>\n", "a quoted empty one is")
runs(sh, "setopt nullglob; args *.none end; unsetopt nullglob", "<end>\n", "nullglob")
runs(sh, "args *.none", "<*.none>\n", "without it, the pattern")
runs(sh, "setopt nocaseglob; args *.TXT; unsetopt nocaseglob", "<notes.txt>\n", "nocaseglob")
runs(sh, "setopt nosuch", "set: nosuch: no such option\n")
runs(sh, "echo ${x:?}", "a b\n", "${x:?} set")
runs(sh, "echo ${unset_one:?}", "kosmos: unset_one: not set\n", "${x:?} unset")
runs(sh, "echo $(( 1 + ))", "kosmos: arithmetic: the expression stops too soon\n",
     "bad arithmetic is a failed command")

-- Aliases, the old spellings and the new.
runs(sh, "alias ll='ls src'", "")
runs(sh, "ll", "a.lua\nb.lua\ndeep\nreadme\n", "an alias")
runs(sh, "alias m=pwd", "")
runs(sh, "m", "/Home\n", "alias m=x, the old spelling")
runs(sh, "alias here pwd", "")
runs(sh, "here", "/Home\n", "alias name command, the old spelling")
runs(sh, "alias ll", "alias ll=\"ls src\"\n", "an alias shown")
runs(sh, "alias new=pwd; new", "kosmos: new: no such command or program\n",
     "an alias is not used on the line that makes it, as in bash")
runs(sh, "unalias ll", "")
runs(sh, "ll", "kosmos: ll: no such command or program\n", "unalias")
runs(sh, "alias aliases", "alias aliases=alias\n", "aliases is alias, as it always was")
runs(sh, "type echo cd here greet ls nope",
     "echo is a builtin\ncd is a builtin\nhere is an alias for pwd\ngreet is a function\n"
     .. "ls is a program\nnope: not found\n", "type")

-- Jobs.
runs(sh, "ls &", "[1] 101\n", "a program in the background")
check(started[#started].how.detach, "started detached")
runs(sh, "args x &", "[2] 102\n")
runs(sh, "jobs", "[1] 101      done  ls\n[2] 102      running  args x\n", "jobs")
runs(sh, "jobs", "[2] 102      running  args x\n", "a finished job is said once and goes")
runs(sh, "kill %2", "kosmos: kill: no such command or program\n")
PROGRAMS.kill = function(args) return 0, "kill " .. args .. "\n" end
runs(sh, "kill %2", "kill 102\n", "kill %n is the job's process")
runs(sh, "fg %2", "args x\n", "fg waits for it")
runs(sh, "jobs", "")
-- `run name &`, the old prompt's spelling, which suites start spinners with
-- (`run_profile.py`): the program in the background, not a refusal.
runs(sh, "run ls &", "[3] 103\n", "run name & starts the program in the background")
check(started[#started].argv[1] == "ls", "run & started the program, not run")
runs(sh, "jobs", "[3] 103      running  ls\n", "the run & job listed by its program")
runs(sh, "echo $! ${!}", "103 103\n", "$! is the last job started with &")
runs(sh, "x=pear", "", "name=value is the shell's, not Lua's")
runs(sh, "echo $x", "pear\n", "and $x is what it set")
runs(sh, "echo a && echo b &", "kosmos: only a program runs in the background here; this shell has no second thread to run the rest\n",
     "only a program in the background")

-- History, through the shell.
runs(sh, "echo history one", "history one\n")
runs(sh, "!!", "echo history one\nhistory one\n", "!! says what it ran, and runs it")
runs(sh, "echo !$", "echo one\none\n", "!$")
runs(sh, "^one^two", "echo two\ntwo\n", "^old^new")
runs(sh, "!nosuchthing", "kosmos: !nosuchthing: event not found\n")

-- The machine's shell does not end.
runs(sh, "exit", "exit: this is the machine's shell, and it does not end\n")

do
  local ended
  local sh2 = new_shell{ can_exit = true, on_exit = function(s) ended = s end }

  sh2:line("exit 5")
  same(ended, 5, "a shell that may end says so, with its status")
end

-- Lua, still.
runs(sh, "2 + 2", "")
same(lua_ran[#lua_ran], "2 + 2", "an expression goes to Lua")
runs(sh, "=fs", "")
same(lua_ran[#lua_ran], "return fs", "=")
runs(sh, "lua 1 + 1", "")
same(lua_ran[#lua_ran], "return 1 + 1", "the lua builtin")

do
  local s3 = new_shell()

  local _, more = s3:line("function f()")
  check(more, "an unfinished Lua function asks for more")
  check(s3:continuing(), "and the prompt says so")
  same(select(2, s3:prompt()), "> ", "PS2")
  s3:line("return 1")
  s3:line("end")
  same(lua_ran[#lua_ran], "function f()\nreturn 1\nend", "and is run whole")

  _, more = s3:line("for x in a b")
  check(more, "an unfinished shell for asks for more")
  s3:line("do echo $x")
  said = {}
  s3:line("done")
  same(out(), "a\nb\n", "and runs when it is finished")
  same(s3.history:last(), "for x in a b\ndo echo $x\ndone", "kept in the history whole")

  local _, more2 = s3:line("echo 'open")
  check(more2, "an open quote asks for more")
  said = {}
  s3:line("closed'")
  same(out(), "open\nclosed\n", "and the newline is in the word")
end

-- Commands the host has, and the raw ones.
do
  local got
  local s4 = new_shell{
    commands = {
      devices = function(argv, c) c.write("devices " .. c.rest .. "\n") return 0 end,
      def = function(_, c) got = c.rest return 0 end,
    },
    raw = { def = true },
  }

  said = {}
  s4:line("devices all 'of them'")
  same(out(), "devices all \"of them\"\n", "a host command, its rest quoted as words")
  said = {}
  s4:line("devices > /Temporary/d")
  same(nodes["/Temporary/d"].text, "devices \n", "a host command's output redirected")
  s4:line('def hot = local d = fs.read("/x") return d > 1')
  same(got, 'hot = local d = fs.read("/x") return d > 1', "a raw command gets the line as typed")
end

-- The rc file, and the history kept.
do
  nodes["/Home/Preferences/Shell"] = { dir = true }
  nodes["/Home/Preferences/shell/rc"] = { text = "alias l='ls src'\nPROMPT='%~ %# '\nGREETING=hi\n" }

  local s5 = new_shell{ rc = shell.RC, history_file = shell.HISTORY }

  s5:start()
  same(select(2, s5:prompt()), "~ > ", "the rc set the prompt")
  said = {}
  s5:line("l")
  same(out(), "a.lua\nb.lua\ndeep\nreadme\n", "and an alias")
  s5:line("echo $GREETING")
  check(s5:save_history(), "the history saved")
  same(nodes[shell.HISTORY].text, "l\necho $GREETING\n", "as lines")

  local s6 = new_shell{ rc = false, history_file = shell.HISTORY }

  s6:start()
  same(s6.history:last(), "echo $GREETING", "and read at the next start")

  nodes["/Home/Preferences/shell/rc"] = { text = "if true; then\n" }

  local s7 = new_shell{ rc = shell.RC }

  said = {}
  s7:start()
  check(out():find("rc", 1, true) ~= nil, "a broken rc says so")
  said = {}
  s7:line("echo still here")
  same(out(), "still here\n", "and the shell is still there")
end

-- Scripts by name keep nothing; source keeps everything.
do
  nodes["/Home/set.sh"] = { text = "#!/Kosmos/Programs/sh\nSCRIPTVAR=$1\ncd /Temporary\necho in $0 with $#\n" }

  local s8 = new_shell()

  said = {}
  s8:line("./set.sh a b")
  check(out():find("in /Home/set.sh with 2", 1, true) ~= nil, "with its own $0 and $#")
  said = {}
  s8:line("pwd; echo [$SCRIPTVAR]")
  same(out(), "/Home\n[]\n", "and keeps nothing after")
  said = {}
  s8:line("source set.sh z")
  said = {}
  s8:line("pwd; echo [$SCRIPTVAR]")
  same(out(), "/Temporary\n[z]\n", "source keeps everything")
end

-- The prompt, through the shell.
do
  local s9 = new_shell()

  same(select(2, s9:prompt()), "kosmos> ", "the shell's default prompt is the old one")
  s9:line("PROMPT='%~ [%?] '; false")
  same(select(2, s9:prompt()), "~ [1] ", "a prompt with a status")
end

-- Completion, through the shell: builtins, functions and programs.
do
  local s10 = new_shell()

  s10:line("myfunc() { :; }")

  local r = s10:complete("myf", 3)
  same(r and r.insert, "myfunc ", "a function completes")
  r = s10:complete("pus", 3)
  same(r and r.insert, "pushd ", "a builtin completes")
  r = s10:complete("gre", 3)
  same(r and r.insert, "grep ", "a program completes")
  r = s10:complete("cat no", 6)
  same(r and r.insert, "notes.txt ", "a path, from where the shell is")
end

-- The editor, through the shell.
do
  local s11 = new_shell()

  s11:line("echo remembered")

  local ed = s11:editor()
  local _, result = ed:feed(UP .. "\r")

  same(result and result.line, "echo remembered", "the editor reads the shell's history")
end

--------------------------------------------------------------------------
-- Pipes side by side (`pipes.lua`, S7): programs played as coroutines,
-- each yielding a console request and resumed with its reply, round and
-- round as a machine's cores would - so a producer that never ends really
-- never ends here either.
--------------------------------------------------------------------------

local pipes = use("/Kosmos/Libraries/shell/pipes.lua")

local function play(programs, opts, watch)
  local p = pipes.new(#programs, opts)
  local co, pending, replies = {}, {}, {}
  local shown, killed = {}, {}
  local token = 0

  local function carry(acts)
    for _, a in ipairs(acts) do
      if a[1] == "reply" then
        replies[a[2]] = a[3]
      elseif a[1] == "show" then
        shown[#shown + 1] = a[2]
      elseif a[1] == "kill" then
        killed[a[2]] = true
      end
    end
  end

  for k, fn in ipairs(programs) do
    co[k] = coroutine.create(function()
      local io = {}

      function io.write(t) coroutine.yield({ "write", t }) end

      function io.read()
        local r = coroutine.yield({ "read" })

        if r.error then return nil, r.error end
        return r.line
      end

      function io.poll() return coroutine.yield({ "poll" }).seen == 1 end

      return fn(io)
    end)
  end

  local steps = 0

  while not p:finished() and steps < 20000 do
    steps = steps + 1

    for k = 1, #programs do
      if p.ended[k] == nil then
        if killed[k] then
          carry(p:ended_with(k, 143))
        elseif pending[k] == nil or replies[pending[k]] then
          local value = pending[k] and replies[pending[k]]

          pending[k] = nil

          local ok, req = coroutine.resume(co[k], value)

          assert(ok, req)

          if coroutine.status(co[k]) == "dead" then
            carry(p:ended_with(k, req or 0))
          else
            token = token + 1
            pending[k] = token
            carry(p:request(k, req[1], token, req[2]))
          end
        end
      end
    end

    if watch then watch(p) end
  end

  return p, table.concat(shown), killed, steps
end

local P = {}

function P.lines(list, code)
  return function(io)
    for _, l in ipairs(list) do io.write(l) end
    return code or 0
  end
end

function P.forever()
  return function(io)
    local i = 0

    while true do
      io.write("line " .. i .. "\n")
      i = i + 1
    end
  end
end

function P.cat()
  return function(io)
    while true do
      local l = io.read()
      if not l then return 0 end
      io.write(l .. "\n")
    end
  end
end

function P.grep(pat)
  return function(io)
    local found = false

    while true do
      local l = io.read()
      if not l then return found and 0 or 1 end
      if l:find(pat, 1, true) then io.write(l .. "\n") found = true end
    end
  end
end

function P.head(n)
  return function(io)
    for _ = 1, n do
      local l = io.read()
      if not l then break end
      io.write(l .. "\n")
    end
    return 0
  end
end

function P.wc()
  return function(io)
    local n = 0
    while io.read() do n = n + 1 end
    io.write(n .. "\n")
    return 0
  end
end

do
  local p, shown = play({ P.lines({ "a\n", "b\n", "c\n" }), P.cat() })

  same(shown, "a\nb\nc\n", "two stages side by side")
  check(p:finished() and p:status() == 0, "and both ended")

  local p2, shown2, killed2 = play({ P.forever(), P.head(3) })

  same(shown2, "line 0\nline 1\nline 2\n", "a producer that never ends, into head")
  check(p2:finished(), "ends when head does")
  check(killed2[1] == true, "the producer is stopped when it writes to a stage that has ended")

  local _, shown3 = play({ P.forever(), P.grep("7"), P.head(2) })

  same(shown3, "line 7\nline 17\n", "three stages, the first never ending")

  local _, shown4 = play({ P.cat() }, { input = "x\ny\n" })

  same(shown4, "x\ny\n", "one stage reading what it was given")

  local p5, shown5 = play({ P.lines({ "kept\n" }), P.cat() }, { capture = true })

  same(shown5, "", "captured, nothing is shown")
  same(p5:output(), "kept\n", "and it is the output")

  local _, shown6 = play({ P.lines({ "a\nb" }), P.cat() })

  same(shown6, "a\nb\n", "a last line with no newline is still a line")

  local long = string.rep("x", pipes.LINE_MAX + 10)
  local _, shown7 = play({ P.lines({ long .. "\n" }), P.wc() })

  same(shown7, "2\n", "a line longer than a READ carries is read in pieces")

  local p8 = play({ P.lines({ "a\n" }), P.lines({ "b\n" }, 3) })

  same(p8:status(), 3, "the status is the last stage's")

  local _, shown9 = play({ P.lines({}), P.wc() })

  same(shown9, "0\n", "nothing written is no lines, and the end")

  -- Room: a fast producer waits for a slow reader.
  local most = 0
  local _, shown10 = play({ P.lines((function()
      local t = {}
      for i = 1, 200 do t[i] = ("%04d\n"):format(i) end
      return t
    end)()), P.wc() }, { limit = 20 },
    function(p) if #p.held[2] > most then most = #p.held[2] end end)

  same(shown10, "200\n", "every line arrives with a small limit")
  check(most <= 20 + 5, "and no more than the limit and a line is ever held: " .. most)

  -- Control-C: each stage is told once, whichever asked first.
  local pressed = true
  local pc = pipes.new(2, { interrupted = function() local was = pressed pressed = false return was end })
  local a1 = pc:request(1, "poll", "t1")
  local a2 = pc:request(2, "poll", "t2")
  local a3 = pc:request(2, "poll", "t3")

  same(a1[1][3].seen, 1, "the stage whose poll saw Control-C is told")
  same(a2[1][3].seen, 1, "and so is the other")
  same(a3[1][3].seen, 0, "once")

  -- A held READ, answered by the end of the stage before.
  local pe = pipes.new(2, {})
  local held = pe:request(2, "read", "r")

  check(#held == 0, "a READ with nothing to read is held")

  local after = pe:ended_with(1, 0)

  same(after[1] and after[1][3].error, "end", "and answered with the end when its producer ends")
  same(pe:request(2, "read", "r2")[1][3].error, "end", "as is every READ after")

  local pb = pipes.new(1, {})
  pb:request(1, "read", "x")
  same(pb:request(1, "read", "y")[1][3].error, "end", "a stage with no input reads the end at once")
  same(pipes.new(1, {}):request(1, "raw", "z")[1][3].error, "end", "a stage has no keyboard")

  local pk = pipes.new(2, { console = true })
  local ask = pk:request(1, "read", "k1")

  same(ask[1] and ask[1][1], "console", "with the console, the first stage's READ is the keyboard's")
  same(pk:request(1, "raw", "k2")[1][3], "raw", "and its RAW")
  same(pk:request(2, "read", "k3")[1], nil, "the second stage still reads the first")
  same(pipes.new(1, { console = true, input = "x" }):request(1, "read", "k4")[1][3].line, "x",
       "and a stage given input reads that")
end

-- The shell, handing a pipe of programs over whole.
do
  local together = {}
  local PIPED = {
    forever = function() return P.forever() end,
    head = function(argv) return P.head(tonumber(argv[3] or argv[2]) or 10) end,
    grep = function(argv) return P.grep(argv[2]) end,
    cat = function() return P.cat() end,
    wc = function() return P.wc() end,
  }
  local s12 = new_shell{
    exists = function(name) return PIPED[name] ~= nil or PROGRAMS[name] ~= nil end,
    run_pipe = function(stages, how)
      together[#together + 1] = stages

      local progs = {}

      for i, st in ipairs(stages) do progs[i] = PIPED[st.argv[1]](st.argv) end

      local p, shown = play(progs, { input = how.input, capture = how.capture })

      if not how.capture then said[#said + 1] = shown end
      return p:status(), p:output()
    end,
  }

  runs(s12, "forever | grep 3 | head -n 2", "line 3\nline 13\n", "a pipe of programs runs side by side")
  same(#together, 1, "handed over whole")
  same(together[1] and #together[1], 3, "all three stages")
  same(together[1][2].argv, { "grep", "3" }, "each stage's words")
  same(together[1][2].how.cwd, "/Home", "and where it runs")

  runs(s12, "echo a | cat", "a\n", "a builtin in the pipe")
  same(#together, 1, "keeps it one stage after another")

  runs(s12, "forever | head -n 1 > /Temporary/first", "", "the last stage to a file")
  same(nodes["/Temporary/first"] and nodes["/Temporary/first"].text, "line 0\n", "written whole")

  runs(s12, "cat < notes.txt | wc", "3\n", "the first stage from a file")
  runs(s12, "cat <<EOF | grep o\none\ntwo\nthree\nEOF", "one\ntwo\n", "or from a here-document")
  runs(s12, "x=$(forever | head -n 1); echo got $x", "got line 0\n", "captured in a substitution")
  runs(s12, "! forever | head -n 1 > /dev/null; echo $?", "1\n", "! on a pipe side by side")
  runs(s12, "cat < notes.txt | grep nothing; echo $?", "1\n", "its status is the last stage's")
end

--------------------------------------------------------------------------
-- The Terminal (`user/bin/apps/terminal.lua`), on the library: run in a
-- fake window, with a fake Console Kit and fake processes - coroutines
-- that send console requests to the endpoint they were handed and wait
-- for the answer, as a program in a Terminal does. What it draws is read
-- back from the view's `draw`.
--------------------------------------------------------------------------

do
  local keys = use("/Kosmos/Libraries/keys.lua")
  local CON = { WRITE = 1, READ = 2, KEYS = 3, WAIT = 4, POINTER = 5, POLL = 6, RAW = 9,
                OK = 0, ERR_BUSY = 1, ERR_BAD_OP = 3, ERR_NO_READER = 4, ERR_END = 5 }

  function CON.decode_request(b) return b end
  function CON.encode_reply(r) return r end

  local queues, replies, procs, ended_list = {}, {}, {}, {}
  local next_ep, next_id, next_token = 10, 200, 0
  local launched = {}

  local function step_all()
    for _, pr in ipairs(procs) do
      if not pr.dead then
        local value

        if pr.token then
          value = replies[pr.token]
          if value == nil then goto continue end
          replies[pr.token], pr.token = nil, nil
        end

        if pr.killed then
          pr.dead = true
          ended_list[#ended_list + 1] = { pr.id, 143 }
          goto continue
        end

        do
          local ok, req = coroutine.resume(pr.co, value)

          assert(ok, req)

          if coroutine.status(pr.co) == "dead" then
            pr.dead = true
            ended_list[#ended_list + 1] = { pr.id, req or 0 }
          else
            next_token = next_token + 1
            pr.token = next_token
            local q = queues[pr.cons]
            q[#q + 1] = { req, next_token }
          end
        end
      end
      ::continue::
    end
  end

  local fsys = {
    endpoint = function() next_ep = next_ep + 1 queues[next_ep] = {} return next_ep end,
    destroy = function() end,
    ticks = function() return 0 end,
    info = function() return { tick_hz = 100 } end,
    kill = function(id)
      for _, pr in ipairs(procs) do if pr.id == id then pr.killed = true end end
      return true
    end,
    reply_raw = function(token, reply) replies[token] = reply return true end,
    receive_raw = function(cap, nonblocking)
      if not nonblocking then step_all() end

      local q = queues[cap]

      if q and #q > 0 then
        local item = table.remove(q, 1)
        return item[1], item[2]
      end
    end,
    wait = function()
      local e = table.remove(ended_list, 1)
      if e then return e[1], e[2] end
    end,
  }

  -- The programs, each given an io over its console.
  local FAKE = {}

  local function program(fn)
    return function()
      local io = {}

      function io.write(t) coroutine.yield({ op = CON.WRITE, text = t, colour = 0, ticks = 0 }) end

      function io.read()
        local r = coroutine.yield({ op = CON.READ, ticks = 0 })
        if r.error then return nil end
        return r.line
      end

      function io.poll() return coroutine.yield({ op = CON.POLL, ticks = 0 }).seen == 1 end

      function io.raw() return coroutine.yield({ op = CON.RAW, ticks = 0 }).keys end

      return fn(io)
    end
  end

  FAKE.neofetch = program(function(io) io.write("BANNER\n") return 0 end)
  FAKE.greet = program(function(io) io.write("hello\n") io.write("there\n") return 0 end)
  FAKE.upper = program(function(io)
    while true do
      local l = io.read()
      if not l then return 0 end
      io.write(l:upper() .. "\n")
    end
  end)
  FAKE.ask = program(function(io) io.write("got " .. tostring(io.read()) .. "\n") return 0 end)
  FAKE.fail = program(function() return 3 end)
  FAKE.spin = program(function(io)
    while not io.poll() do end
    io.write("stopped\n")
    return 0
  end)
  FAKE.rawkey = program(function(io)
    local k = io.raw()
    io.write("key " .. tostring(k and k[1]) .. "\n")
    return 0
  end)

  local tfs = setmetatable({
    program = function(name)
      return "/Kosmos/Programs/" .. name .. ".lua"
    end,
  }, { __index = fakefs })

  local real_getattr = fakefs.getattr

  tfs.getattr = function(path)
    local stem = tostring(path):match("^/Kosmos/Programs/(.-)%.lua$")
    if stem and FAKE[stem] then return { kind = "file", size = 1 } end
    return real_getattr(path)
  end

  local function frun(path, rest, detach, shares, cwd, _, opts)
    local stem = tostring(path):match("([^/]+)%.lua$")
    local fn = FAKE[stem]

    if not fn then return false, "no such program" end

    next_id = next_id + 1
    launched[#launched + 1] = { path = path, rest = rest, detach = detach, cwd = cwd,
                                piped = opts and opts.piped }
    procs[#procs + 1] = { id = next_id, co = coroutine.create(fn),
                          cons = shares["/Devices/console"].cap }
    return true, nil, next_id
  end

  -- The window, the views and the kit, as far as the Terminal touches them.
  local twin, tview, theader

  local fui = { layout = { head = 46 } }

  function fui.window()
    twin = { origin_x = 0, origin_y = 0 }
    function twin.add() end
    function twin.open_menu(_, x, y, items) twin.context = items end
    function twin.open_app_menu(_, button, items) twin.dots = { button = button, items = items } end
    -- The kit's Edit rows (`ui.EDIT_ROWS`), dimmed as the window answers.
    function twin.edit_items(self)
      local out = {}

      for _, r in ipairs({ { "cut", "Cut", "Ctrl X" }, { "copy", "Copy", "Ctrl C" },
                           { "paste", "Paste", "Ctrl V" }, { "selectall", "Select All", "Ctrl A" } }) do
        out[#out + 1] = { edit = r[1], text = r[2], hint = r[3],
                          disabled = (self.edit_can and not self.edit_can(self, r[1])) or nil }
      end

      return out
    end
    -- The kit's merge, as a window that never calls it would see it.
    function twin.with_edit_items(_, items) return items end
    function twin.run() end
    function twin.close(self) self.closed = true end
    return twin
  end

  function fui.view(o) tview = o return o end
  function fui.iconbutton(o) return o end
  function fui.header(o) theader = o return o end
  function fui.shortcuts_foot() return { foot = "right", text = "Shortcuts", line = "keyboard" } end
  -- The kit's selection (clipboard C4), as an empty one: this suite holds
  -- the shell, and the selection is held by `x86-select` in a real window.
  function fui.selection()
    local s = { buf = { lines = { "" } } }
    function s:set(lines) self.buf.lines = lines end
    function s:range() return nil end
    function s:text() return "" end
    function s:clear() end
    function s:all() end
    function s:press() end
    function s:drag() end
    function s:paint() end
    return s
  end

  local ftextsize = { new = function()
    return { face = function() return "mono" end, size = function() return 16 end,
             items = function() return {} end,
             row = function() return { text = "Text Size", value = function() return "16" end,
                                       from_textsize = true } end }
  end }

  local saved_use = use

  local function tuse(path)
    if path == "/Kosmos/Libraries/ui.lua" then return fui end
    if path == "/Kosmos/Libraries/textsize.lua" then return ftextsize end
    if path == "/Kosmos/Kits/console" then return CON end
    -- The VT Kit is C, and only a program that asks for a grid reaches it
    -- (`docs/ssh.md` S7); the lines this test drives never do.
    if path == "/Kosmos/Kits/vt" then
      return { new = function() return nil, "no VT Kit in this test" end }
    end
    return saved_use(path)
  end

  local fgfx = { height = function() return 16 end, measure = function(t) return #t * 8 end }

  local env = setmetatable({ use = tuse, fs = tfs, sys = fsys, gfx = fgfx, run = frun,
                             args = "" }, { __index = _G })
  local chunk = assert(loadfile("user/bin/apps/terminal.lua", "t", env))

  chunk()

  local function screen()
    local texts = {}
    local g = {
      fill = function() end,
      text = function(_, x, y, t) texts[#texts + 1] = { x = x, y = y, t = t } end,
    }

    tview.w, tview.h = 640, 100000          -- every line on screen
    tview:draw(g)

    -- Rows by their y, each row's runs in order.
    local rows, order = {}, {}

    for _, t in ipairs(texts) do
      if not rows[t.y] then rows[t.y] = {} order[#order + 1] = t.y end
      table.insert(rows[t.y], t.t)
    end

    table.sort(order)

    local out = {}

    for _, y in ipairs(order) do out[#out + 1] = table.concat(rows[y]) end
    return table.concat(out, "\n")
  end

  local function frames(n)
    for _ = 1, n or 30 do
      step_all()
      twin:on_frame()
    end
  end

  local function type_keys(text)
    for i = 1, #text do twin:on_key(text:byte(i)) end
    frames()
  end

  local function shows(want, what)
    local scr = screen()
    check(scr:find(want, 1, true) ~= nil, what .. ": looked for " .. want .. " in:\n" .. scr)
  end

  frames()
  shows("BANNER", "the Terminal opens with neofetch, run through the shell")
  shows("kosmos> ", "and a prompt after it")
  same(launched[1] and launched[1].cwd, "/Home", "from /Home")

  type_keys("echo hi there\r")
  shows("\nhi there\n", "a builtin's output in the window")
  shows("kosmos> echo hi there", "the line typed stays above it")

  type_keys("cd /Temporary\r")
  same(theader.sub, "/Temporary", "cd moves the header with the shell")

  type_keys("greet | upper\r")
  shows("HELLO\nTHERE", "a pipe of two programs, side by side")
  same(launched[#launched].piped, true, "the second stage is told its input is piped")
  same(launched[#launched].cwd, "/Temporary", "and runs where the shell is")

  type_keys("ask\r")
  type_keys("blue\r")
  shows("got blue", "a program reads the line typed at it")

  type_keys("fail; echo st-$?\r")
  shows("st-3", "a program's status is $?")

  type_keys("fail && echo no || echo yes-$?\r")
  shows("yes-3", "&& and || wait for the program")

  type_keys("spin\r")
  twin:on_key(3)
  frames()
  shows("stopped", "Control-C reaches a program's poll")

  type_keys("echo again\r")
  twin:on_key(keys.UP)
  type_keys("\r")
  local _, n = screen():gsub("\nagain", "")
  same(n, 2, "the up-arrow recalls the line, and it runs again")

  type_keys("ech\9 tabbed\r")
  shows("\ntabbed\n", "Tab completes a command's name")

  type_keys("spin\r")
  type_keys("echo queued\r")
  twin:on_key(3)
  frames()
  shows("spin\necho queued\n^C\nstopped\nqueued",
        "a line typed while a program runs is shown as typed, and runs after it")

  type_keys("rawkey\r")
  twin:on_key(97)
  frames()
  shows("key 97", "a program reading raw keys gets them as typed")

  type_keys("x=$(greet | upper); echo [$x]\r")
  shows("[HELLO THERE]", "a pipe of programs in a substitution")

  type_keys("upper <<EOF\rsea\rEOF\r")
  shows("> sea\n> EOF\nSEA", "a here-document typed line by line, PS2 and all, into a program")

  --
  -- **⋮, as `docs/hig.html` draws the Terminal's** (`hig.md` 4.2): two
  -- tiles, Copy and Paste with the Terminal's Control-Shift keys under
  -- Edit and no Cut, Text Size stepped in place under View, and Help and
  -- Shortcuts in the footer.
  --
  local function dots()
    twin.dots = nil
    theader.right[1].on_click()
    return twin.dots and twin.dots.items or {}
  end

  local function find_item(items, text, kind)
    for i, it in ipairs(items) do
      if it.text == text and (kind == nil or it[kind]) then return it, i end
    end
  end

  local m = dots()
  same(twin.dots and twin.dots.button, theader.right[1], "⋮ opens from the header's last control")
  same({ m[1] and m[1].tile and m[1].text, m[2] and m[2].tile and m[2].text, m[3] and m[3].tile },
       { "New Window", "Clear", nil }, "⋮'s tiles are New Window and Clear, and only those")

  local _, edit_at = find_item(m, "Edit", "heading")
  local copy, copy_at = find_item(m, "Copy")
  local paste_row, paste_at = find_item(m, "Paste")
  local _, view_at = find_item(m, "View", "heading")
  local tsize, tsize_at = find_item(m, "Text Size")

  check(edit_at and copy_at and paste_at and view_at and tsize_at
        and edit_at < copy_at and copy_at < paste_at and paste_at < view_at and view_at < tsize_at,
        "Edit holds Copy then Paste, and View holds Text Size after it")
  same({ copy and copy.hint, paste_row and paste_row.hint }, { "Ctrl Shift C", "Ctrl Shift V" },
       "Copy and Paste carry the Terminal's own keys")
  check(find_item(m, "Cut") == nil, "there is no Cut: the scrollback cannot be cut")
  check(copy and copy.disabled == true, "Copy is dimmed with nothing selected")
  check(m.edit_merged == true, "the kit is told its Edit rows are in already")
  check(tsize and tsize.from_textsize == true and tsize.value and tsize.value() == "16"
        and not tsize.submenu, "Text Size is the size kit's stepped row, not a submenu")
  check(find_item(m, "Colours") and find_item(m, "Colours").submenu ~= nil, "the colour schemes stay, under View")

  local help_row = find_item(m, "Help")
  local shortcuts = find_item(m, "Shortcuts")
  local count = #m

  check(help_row and help_row.foot == "left" and not help_row.disabled,
        "Help is the footer's left link, live at an empty prompt")
  check(shortcuts and shortcuts.foot == "right", "Shortcuts is the footer's right link")
  check(m[count] == shortcuts and m[count - 1] == help_row, "the footer is the panel's last line")

  -- `clear` typed and Clear chosen are one thing.
  type_keys("echo by-command\r")
  type_keys("clear\r")
  check(not screen():find("by-command", 1, true), "clear typed clears the lines")

  -- Clear, from its tile: the lines gone, the prompt kept.
  type_keys("echo to-clear\r")
  shows("to-clear", "a line to clear")
  local clear_tile = find_item(dots(), "Clear", "tile")
  if clear_tile then clear_tile.on_choose() end
  frames(2)
  check(not screen():find("to-clear", 1, true), "the Clear tile clears the lines:\n" .. screen())
  shows("kosmos> ", "and the prompt stays")

  -- Help, at an empty prompt: `help` typed, and the programs it lists.
  nodes["/Kosmos/Programs"] = { dir = true }
  nodes["/Kosmos/Programs/greet.lua"] = { text = "" }
  nodes["/Kosmos/Programs/upper.lua"] = { text = "" }

  local before = #launched
  local help_now = find_item(dots(), "Help")
  if help_now then help_now.on_choose() end
  frames()
  shows("kosmos> help\ngreet  upper\nkosmos> ", "Help types help, and the programs are listed under it")
  check(#launched == before, "help is the Terminal's own command, and starts nothing")

  nodes["/Kosmos/Programs"], nodes["/Kosmos/Programs/greet.lua"] = nil, nil
  nodes["/Kosmos/Programs/upper.lua"] = nil

  -- With a line half typed, Help is dimmed and does nothing.
  for _, b in ipairs({ 101, 99 }) do twin:on_key(b) end
  frames(2)
  local typed_help = find_item(dots(), "Help")
  check(typed_help and typed_help.disabled == true, "Help is dimmed with a line half typed")
  before = #launched
  if typed_help then typed_help.on_choose() end
  frames()
  check(#launched == before, "and choosing it anyway runs nothing")
  twin:on_key(3)                              -- the half line abandoned
  frames(2)

  -- A right click: the same Edit rows, and Clear.
  twin.context = nil
  tview:on_context(10, 10)
  local ctx = twin.context or {}

  check(find_item(ctx, "Copy") and find_item(ctx, "Paste") and not find_item(ctx, "Cut"),
        "a right click offers Copy and Paste, and no Cut")
  check(find_item(ctx, "Clear") ~= nil, "and Clear")

  type_keys("exit\r")
  check(twin.closed == true, "exit closes the window")
end

print(("%d checks, %d failed"):format(checks, failed))

if failed > 0 then os.exit(1) end
