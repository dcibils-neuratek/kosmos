-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The shell's parser: tokens into a tree (`docs/shell.md`, *The parser*).
--
-- The grammar is the Bourne shell's, cut to what Kosmos can carry out:
--
--   list      := and_or ( (';' | '&' | newline) and_or )*
--   and_or    := pipeline ( ('&&' | '||') newline* pipeline )*
--   pipeline  := ['!'] command ( '|' newline* command )*
--   command   := simple | compound redirection* | function
--   compound  := if | for | while | until | case | '{' list '}' | '(' list ')'
--   case      := 'case' word 'in' ( ['('] word ('|' word)* ')' list [';;'] )* 'esac'
--   function  := name '(' ')' compound | 'function' name ['(' ')'] compound
--
-- The nodes:
--
--   { k = "list", items = { { node = and_or, bg = bool }, ... } }
--   { k = "and_or", first = pipe, rest = { { op = "&&", node = pipe } } }
--   { k = "pipe", cmds = { command, ... }, bang = bool }
--   { k = "simple", assigns = { { name =, raw = } }, words = { raw },
--     redirs = { { v =, fd =, target = raw } } }
--   (a here-document's redirection has `here = { body =, expand = }` in
--   place of a `target`: `lexer.lua` read its lines)
--   { k = "if", clauses = { { cond = list, body = list } }, else_ = list }
--   { k = "for", var = name, words = { raw } or nil, body = list }
--   { k = "while", cond = list, body = list, until_ = bool }
--   { k = "case", word = raw, items = { { patterns = { raw }, body = list } } }
--   { k = "group", body = list }    { k = "sub", body = list }
--   { k = "func", name = name, body = command }
--
-- **Reserved words are words, in one place.** `if`, `then`, `do` and the
-- rest are recognised only where a command could start and only when typed
-- plain, so `echo if` prints `if` and `"done"` is a word - which is bash's
-- rule and the only one under which a script means what it says.
--
-- **Aliases are replaced here, as tokens**, not as text: `alias ll='ls -l'`
-- then `ll /Home` is the tokens of `ls -l` followed by `/Home`, and an
-- alias holding `;` or `|` is a list as it would have been typed. An alias
-- is never expanded inside itself, which is what keeps `alias ls='ls -l'`
-- from going round for ever. (bash's rule that a value ending in a space
-- makes the next word an alias too is not kept: it is a rule nobody
-- remembers and a surprise for everyone who meets it.)
--
-- Pure: tokens in, a tree out, or nil, a reason and whether the reason is
-- only that the input stopped before the construct did.

local M = {}

local lexer = use("/Kosmos/Libraries/shell/lexer.lua")

local RESERVED = {
  ["if"] = true, ["then"] = true, ["elif"] = true, ["else"] = true, ["fi"] = true,
  ["for"] = true, ["in"] = true, ["do"] = true, ["done"] = true,
  ["while"] = true, ["until"] = true, ["{"] = true, ["}"] = true,
  ["!"] = true, ["function"] = true, ["case"] = true, ["esac"] = true,
}

-- Words that end a list, when they come where a command would start.
local CLOSERS = {
  ["then"] = true, ["elif"] = true, ["else"] = true, ["fi"] = true,
  ["do"] = true, ["done"] = true, ["}"] = true,
}

local Incomplete = {}

--
-- `aliases` is a table from name to text, and may be nil.
--
function M.parse(tokens, aliases)
  local pos = 1

  local function peek() return tokens[pos] end

  local function fail(why)
    error({ parse_error = why }, 0)
  end

  local function need_more()
    error(Incomplete, 0)
  end

  local function word_is(tok, name)
    return tok and tok.t == "word" and lexer.plain(tok.raw, name)
  end

  --
  -- An alias at command position, replaced by its tokens. Each token an
  -- alias made remembers which aliases made it, so `alias ls='ls -l'` stops
  -- at one `ls` and `alias a=b` then `alias b=c` goes through to `c`.
  --
  local function alias_at_command()
    while aliases do
      local tok = tokens[pos]

      if not (tok and tok.t == "word" and aliases[tok.raw]
              and not (tok.made_by and tok.made_by[tok.raw])) then
        return
      end

      local text = aliases[tok.raw]
      local more, why = lexer.tokens(text)

      if not more then fail("alias " .. tok.raw .. ": " .. tostring(why)) end

      local made_by = { [tok.raw] = true }

      for name in pairs(tok.made_by or {}) do made_by[name] = true end

      table.remove(more)                 -- its eof
      table.remove(tokens, pos)

      for i = #more, 1, -1 do
        more[i].made_by = made_by
        table.insert(tokens, pos, more[i])
      end

      if #more == 0 then return end
    end
  end

  local function skip_newlines()
    while peek().t == "nl" do pos = pos + 1 end
  end

  local function expect_word(name)
    skip_newlines()

    local tok = peek()

    if tok.t == "eof" then need_more() end
    if not word_is(tok, name) then
      fail(("expected '%s' near '%s'"):format(name, tostring(tok.raw or tok.v or tok.t)))
    end

    pos = pos + 1
  end

  local parse_list, parse_command

  local function parse_redirs(redirs)
    while peek().t == "redir" do
      local r = peek()
      pos = pos + 1

      if r.here then
        -- A here-document has no file: the lexer has read its lines.
        redirs[#redirs + 1] = { v = r.v, fd = r.fd, here = r.here }
      else
        local target = peek()

        if target.t == "eof" then need_more() end
        if target.t ~= "word" then fail("a redirection needs a file") end

        pos = pos + 1
        redirs[#redirs + 1] = { v = r.v, fd = r.fd, target = target.raw }
      end
    end

    return redirs
  end

  local function parse_simple()
    local node = { k = "simple", assigns = {}, words = {}, redirs = {} }

    while true do
      local tok = peek()

      if tok.t == "word" then
        local name, value = tok.raw:match("^([%a_][%w_]*)=(.*)$")

        if name and #node.words == 0 then
          node.assigns[#node.assigns + 1] = { name = name, raw = value }
        else
          node.words[#node.words + 1] = tok.raw
        end

        pos = pos + 1
      elseif tok.t == "redir" then
        parse_redirs(node.redirs)
      else
        break
      end
    end

    if #node.words == 0 and #node.assigns == 0 and #node.redirs == 0 then
      local tok = peek()

      if tok.t == "eof" then need_more() end
      fail(("unexpected '%s'"):format(tostring(tok.v or tok.raw or tok.t)))
    end

    return node
  end

  -- `for name [in words]; do list; done`
  local function parse_for()
    pos = pos + 1

    local name = peek()

    if name.t == "eof" then need_more() end
    if name.t ~= "word" or not lexer.is_name(name.raw) then
      fail("for needs a name")
    end

    pos = pos + 1

    local node = { k = "for", var = name.raw }

    skip_newlines()

    if word_is(peek(), "in") then
      pos = pos + 1
      node.words = {}

      while peek().t == "word" do
        node.words[#node.words + 1] = peek().raw
        pos = pos + 1
      end
    end

    local sep = peek()

    if sep.t == "op" and sep.v == ";" then pos = pos + 1 end

    expect_word("do")
    node.body = parse_list(true)
    expect_word("done")

    return node
  end

  local function parse_if()
    pos = pos + 1

    local node = { k = "if", clauses = {} }

    while true do
      local cond = parse_list(true)

      expect_word("then")

      local body = parse_list(true)

      node.clauses[#node.clauses + 1] = { cond = cond, body = body }
      skip_newlines()

      local tok = peek()

      if word_is(tok, "elif") then
        pos = pos + 1
      elseif word_is(tok, "else") then
        pos = pos + 1
        node.else_ = parse_list(true)
        expect_word("fi")
        return node
      elseif word_is(tok, "fi") then
        pos = pos + 1
        return node
      elseif tok.t == "eof" then
        need_more()
      else
        fail("expected 'fi'")
      end
    end
  end

  local function parse_while(until_)
    pos = pos + 1

    local node = { k = "while", until_ = until_ }

    node.cond = parse_list(true)
    expect_word("do")
    node.body = parse_list(true)
    expect_word("done")

    return node
  end

  --
  -- `case word in pattern | pattern) list ;; ... esac`. A pattern is a word
  -- as typed - quotes and all, so expansion can tell `'*'` from `*` - and
  -- the last item may leave out its `;;`, as in every shell.
  --
  local function parse_case()
    pos = pos + 1

    local subject = peek()

    if subject.t == "eof" then need_more() end
    if subject.t ~= "word" then fail("case needs a word") end
    pos = pos + 1

    expect_word("in")

    local node = { k = "case", word = subject.raw, items = {} }

    while true do
      skip_newlines()

      local tok = peek()

      if tok.t == "eof" then need_more() end

      if word_is(tok, "esac") then
        pos = pos + 1
        return node
      end

      if tok.t == "op" and tok.v == "(" then pos = pos + 1 end

      local item = { patterns = {} }

      while true do
        local p = peek()

        if p.t == "eof" then need_more() end
        if p.t ~= "word" then fail("case needs a pattern") end

        item.patterns[#item.patterns + 1] = p.raw
        pos = pos + 1

        if peek().t == "op" and peek().v == "|" then
          pos = pos + 1
        else
          break
        end
      end

      local close = peek()

      if close.t == "eof" then need_more() end
      if not (close.t == "op" and close.v == ")") then fail("expected ')' after a pattern") end
      pos = pos + 1

      item.body = parse_list("case")
      node.items[#node.items + 1] = item

      local after = peek()

      if after.t == "op" and after.v == ";;" then
        pos = pos + 1
      elseif not word_is(after, "esac") then
        if after.t == "eof" then need_more() end
        fail("expected ';;' or 'esac'")
      end
    end
  end

  local function parse_group()
    pos = pos + 1

    local node = { k = "group", body = parse_list(true) }

    expect_word("}")
    return node
  end

  local function with_redirs(node)
    node.redirs = parse_redirs({})
    return node
  end

  local function parse_compound()
    local tok = peek()

    if word_is(tok, "if") then return with_redirs(parse_if()) end
    if word_is(tok, "for") then return with_redirs(parse_for()) end
    if word_is(tok, "while") then return with_redirs(parse_while(false)) end
    if word_is(tok, "until") then return with_redirs(parse_while(true)) end
    if word_is(tok, "case") then return with_redirs(parse_case()) end
    if word_is(tok, "{") then return with_redirs(parse_group()) end

    return nil
  end

  function parse_command()
    alias_at_command()

    local tok = peek()

    if tok.t == "eof" then need_more() end

    -- `( list )`: a subshell - here the list run with the shell's state
    -- put back after, there being no process to run it in.
    if tok.t == "op" and tok.v == "(" then
      pos = pos + 1

      local body = parse_list(true)

      if peek().t == "eof" then need_more() end
      if not (peek().t == "op" and peek().v == ")") then fail("expected ')'") end
      pos = pos + 1

      return with_redirs({ k = "sub", body = body })
    end

    local compound = parse_compound()

    if compound then return compound end

    -- `function name [()] body`
    if word_is(tok, "function") then
      pos = pos + 1

      local name = peek()

      if name.t == "eof" then need_more() end
      if name.t ~= "word" then fail("function needs a name") end
      pos = pos + 1

      if peek().t == "op" and peek().v == "(" then
        pos = pos + 1
        if not (peek().t == "op" and peek().v == ")") then fail("expected ')'") end
        pos = pos + 1
      end

      skip_newlines()

      local body = parse_compound()

      if not body then
        if peek().t == "eof" then need_more() end
        fail("a function's body is a { list }")
      end

      return { k = "func", name = name.raw, body = body }
    end

    -- `name () body`
    local after, after2 = tokens[pos + 1], tokens[pos + 2]

    if tok.t == "word" and after and after.t == "op" and after.v == "("
       and after2 and after2.t == "op" and after2.v == ")" then
      pos = pos + 3
      skip_newlines()

      local body = parse_compound()

      if not body then
        if peek().t == "eof" then need_more() end
        fail("a function's body is a { list }")
      end

      return { k = "func", name = tok.raw, body = body }
    end

    if tok.t == "word" and CLOSERS[tok.raw] then
      fail(("unexpected '%s'"):format(tok.raw))
    end

    return parse_simple()
  end

  local function parse_pipeline()
    local node = { k = "pipe", cmds = {}, bang = false }

    if word_is(peek(), "!") then
      node.bang = true
      pos = pos + 1
    end

    node.cmds[1] = parse_command()

    while peek().t == "op" and peek().v == "|" do
      pos = pos + 1
      skip_newlines()
      node.cmds[#node.cmds + 1] = parse_command()
    end

    return node
  end

  local function parse_and_or()
    local node = { k = "and_or", first = parse_pipeline(), rest = {} }

    while peek().t == "op" and (peek().v == "&&" or peek().v == "||") do
      local op = peek().v

      pos = pos + 1
      skip_newlines()
      node.rest[#node.rest + 1] = { op = op, node = parse_pipeline() }
    end

    return node
  end

  -- Whether the next token ends the list we are in.
  local function at_end(nested)
    local tok = peek()

    if tok.t == "eof" then return true end
    if tok.t == "op" and tok.v == ")" then return true end
    if nested and tok.t == "word" and CLOSERS[tok.raw] then return true end

    -- Inside a `case` item, `;;` and `esac` end its list as well.
    if nested == "case" and ((tok.t == "op" and tok.v == ";;") or word_is(tok, "esac")) then
      return true
    end

    return false
  end

  --
  -- A list. `nested` is true inside a construct, where reaching the end of
  -- the input means the construct is unfinished, and where `then`, `do`,
  -- `}` and the rest end the list rather than being commands. It is "case"
  -- in a case item's body, where `;;` and `esac` end it too.
  --
  function parse_list(nested)
    local node = { k = "list", items = {} }

    while true do
      skip_newlines()

      if at_end(nested) then
        if nested and peek().t == "eof" then need_more() end
        return node
      end

      local item = { node = parse_and_or(), bg = false }
      local tok = peek()

      node.items[#node.items + 1] = item

      if tok.t == "op" and (tok.v == ";" or tok.v == "&") then
        item.bg = (tok.v == "&")
        pos = pos + 1
      elseif tok.t == "nl" then
        pos = pos + 1
      elseif not at_end(nested) then
        fail(("unexpected '%s'"):format(tostring(tok.v or tok.raw or tok.t)))
      end
    end
  end

  local ok, result = pcall(function()
    local tree = parse_list(false)
    local tok = peek()

    if tok.t ~= "eof" then
      fail(("unexpected '%s'"):format(tostring(tok.v or tok.raw or tok.t)))
    end

    return tree
  end)

  if ok then return result end
  if result == Incomplete then return nil, "incomplete", true end
  if type(result) == "table" and result.parse_error then
    return nil, result.parse_error, false
  end

  error(result, 0)
end

-- Text straight to a tree: the lexer and the parser in one call.
function M.text(src, aliases)
  local tokens, why, incomplete = lexer.tokens(src)

  if not tokens then return nil, why, incomplete end

  return M.parse(tokens, aliases)
end

M.RESERVED = RESERVED

return M
