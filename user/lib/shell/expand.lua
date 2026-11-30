-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- A word as typed, into the words a program is handed (`docs/shell.md`,
-- *Expansion*).
--
-- In the order every Bourne shell keeps, because the order is the meaning:
--
--   1. braces        {a,b}c -> ac bc, {1..3} -> 1 2 3   (csh, then bash)
--   2. tilde         ~ and ~/x -> $HOME and $HOME/x      (csh)
--   3. parameters    $x ${x} ${x:-d} ${x:=d} ${x:+a} ${x:?why} ${#x}
--                    $? $# $@ $* $0-$9                   (sh, bash)
--   4. commands      $(cmd) -> what cmd printed          (ksh, bash)
--   5. arithmetic    $((1 + n)) -> 2                     (ksh, bash)
--   6. splitting     an unquoted expansion's spaces split it into words
--   7. globbing      unquoted * ? [..] ** against the namespace
--   8. quote removal
--
-- **One pass over the word does 2 to 5 and 8**, and keeps beside every
-- character whether it was quoted. That one bit is the whole of shell
-- quoting: a quoted character is never split on and never a pattern, and
-- an unquoted one is both. A field here is therefore two strings - the
-- text, and the same text as a pattern with every quoted character behind
-- a backslash - so globbing sees exactly the stars a person typed bare.
--
-- What it needs from outside comes in `ctx`, so the host test runs it with
-- no machine:
--
--   ctx.var(name)        a variable's value as a string, or nil
--   ctx.set(name, v)     for ${x:=default}
--   ctx.special(c)       $?, $!, $#, $0-$9, $@ and $* as strings (and lists)
--   ctx.subst(src)       run src, return what it printed
--   ctx.arith(expr)      the value of $((expr)), or nil and why
--   ctx.home             what ~ means
--   ctx.glob(pattern)    paths, or an empty list
--
-- Errors - `${x:?unset}` - are raised as `{ shell_error = why }`, which
-- the executor turns into a failed command rather than a stopped shell.

local M = {}

local function fail(why) error({ shell_error = why }, 0) end

--------------------------------------------------------------------------
-- 1. Braces.
--
-- On the raw word, before anything else, and only on braces typed bare:
-- `'{a,b}'` and `"{a,b}"` are the word as it is. A brace with no comma and
-- no `..` in it is not an expansion either - `{}` and `{x}` stay, which is
-- what lets `find`'s `{}` and a Lua table typed as an argument through.
--------------------------------------------------------------------------

-- The first top-level `{...}` in `raw` that expands: its start, its end and
-- its alternatives. Quotes and `${` are skipped over whole.
local function find_brace(raw)
  local i, len = 1, #raw

  while i <= len do
    local c = raw:sub(i, i)

    if c == "\\" then
      i = i + 2
    elseif c == "'" then
      i = (raw:find("'", i + 1, true) or len) + 1
    elseif c == '"' then
      local j = i + 1

      while j <= len and raw:sub(j, j) ~= '"' do
        j = j + (raw:sub(j, j) == "\\" and 2 or 1)
      end

      i = j + 1
    elseif c == "$" and raw:sub(i + 1, i + 1) == "{" then
      local depth, j = 1, i + 2

      while j <= len and depth > 0 do
        local d = raw:sub(j, j)
        if d == "{" then depth = depth + 1 elseif d == "}" then depth = depth - 1 end
        j = j + 1
      end

      i = j
    elseif c == "{" then
      -- Find its partner, and the commas at its own level.
      local depth, j, commas = 1, i + 1, {}

      while j <= len do
        local d = raw:sub(j, j)

        if d == "\\" then
          j = j + 1
        elseif d == "{" then
          depth = depth + 1
        elseif d == "}" then
          depth = depth - 1
          if depth == 0 then break end
        elseif d == "," and depth == 1 then
          commas[#commas + 1] = j
        end

        j = j + 1
      end

      if j <= len then
        local inner = raw:sub(i + 1, j - 1)

        if #commas > 0 then
          local alts, from = {}, i + 1

          for _, at in ipairs(commas) do
            alts[#alts + 1] = raw:sub(from, at - 1)
            from = at + 1
          end

          alts[#alts + 1] = raw:sub(from, j - 1)
          return i, j, alts
        end

        -- A sequence: {1..5}, {5..1}, {a..e}, {1..10..2}.
        local a, b, step = inner:match("^(%-?%d+)%.%.(%-?%d+)%.%.(%-?%d+)$")

        if not a then a, b = inner:match("^(%-?%d+)%.%.(%-?%d+)$") end

        if a then
          a, b, step = tonumber(a), tonumber(b), math.abs(tonumber(step) or 1)
          if step == 0 then step = 1 end

          local alts = {}
          local dir = (a <= b) and step or -step

          for n = a, b, dir do
            alts[#alts + 1] = tostring(n)
            if #alts >= 10000 then break end   -- bounded, as globbing is
          end

          return i, j, alts
        end

        local x, y = inner:match("^(%a)%.%.(%a)$")

        if x then
          local alts = {}
          local dir = (x <= y) and 1 or -1

          for n = x:byte(), y:byte(), dir do alts[#alts + 1] = string.char(n) end

          return i, j, alts
        end
      end

      i = i + 1
    else
      i = i + 1
    end
  end

  return nil
end

function M.braces(raw)
  local start, stop, alts = find_brace(raw)

  if not start then return { raw } end

  local before, after = raw:sub(1, start - 1), raw:sub(stop + 1)
  local out = {}

  for _, alt in ipairs(alts) do
    for _, word in ipairs(M.braces(before .. alt .. after)) do
      out[#out + 1] = word
    end
  end

  return out
end

--------------------------------------------------------------------------
-- 2 to 5 and 8: one walk over the word.
--------------------------------------------------------------------------

local GLOB_CHARS = "[%*%?%[%]\\]"

--
-- A word being built: a list of fields, each `{ text, pat, split_ok }`
-- pieces. `split` breaks the current field where an unquoted expansion put
-- a space.
--
local function builder()
  local b = { fields = { { text = {}, pat = {}, any = false } } }

  function b.lit(s, quoted)
    local f = b.fields[#b.fields]

    f.text[#f.text + 1] = s
    f.pat[#f.pat + 1] = quoted and (s:gsub(GLOB_CHARS, "\\%0")) or s
    f.any = true
    if quoted then f.quoted = true end
  end

  -- An unquoted expansion's value: split on blanks, and its stars kept as
  -- stars, as bash does.
  function b.spread(s)
    local first = true

    -- A value that starts with a blank ends the field before it.
    if s:match("^%s") and b.fields[#b.fields].any then
      b.fields[#b.fields + 1] = { text = {}, pat = {}, any = false }
    end

    for piece in s:gmatch("%S+") do
      if not first then
        b.fields[#b.fields + 1] = { text = {}, pat = {}, any = false }
      end

      b.lit(piece, false)
      first = false
    end

    if s:match("%s$") and not first then
      b.fields[#b.fields + 1] = { text = {}, pat = {}, any = false }
    end
  end

  -- `"$@"`: each positional parameter a field of its own, quoted.
  function b.list(items)
    for i, item in ipairs(items) do
      if i > 1 then
        b.fields[#b.fields + 1] = { text = {}, pat = {}, any = false }
      end

      b.lit(item, true)
    end

  end

  return b
end

-- A `${...}` body: the value it stands for.
local function parameter(body, ctx)
  if body:sub(1, 1) == "#" and #body > 1 then
    local v = ctx.var(body:sub(2)) or ""
    return tostring(#v)
  end

  local name, op, word = body:match("^([%a_][%w_]*)(:?[-=+?])(.*)$")

  if not name then
    name = body:match("^([%a_][%w_]*)$") or body:match("^([%d%?#@%*!])$")

    if not name then fail("bad substitution: ${" .. body .. "}") end

    if name:match("^[%d%?#@%*!]$") then return ctx.special(name) end
    return ctx.var(name)
  end

  local value = ctx.var(name)
  local colon = op:sub(1, 1) == ":"
  local kind = op:sub(-1)
  local unset = value == nil or (colon and value == "")

  -- The word in `${x:-word}` is itself expanded, but only when it is used.
  local function word_value()
    return M.string(word, ctx)
  end

  if kind == "-" then
    if unset then return word_value() end
    return value
  elseif kind == "=" then
    if unset then
      local v = word_value()
      ctx.set(name, v)
      return v
    end
    return value
  elseif kind == "+" then
    if unset then return "" end
    return word_value()
  else -- "?"
    if unset then
      fail(name .. ": " .. (word ~= "" and word_value() or "not set"))
    end
    return value
  end
end

--
-- Walk `raw` and build fields. `in_double` is true inside `"..."`, where
-- nothing splits, nothing is a pattern and only `$`, `\` and `"` are special.
--
local function walk(raw, ctx, b, in_double)
  local i, len = 1, #raw

  while i <= len do
    local c = raw:sub(i, i)

    if c == "\\" then
      local d = raw:sub(i + 1, i + 1)

      if in_double then
        -- In double quotes a backslash only escapes what is special there.
        if d == "$" or d == '"' or d == "\\" or d == "`" then
          b.lit(d, true)
        else
          b.lit("\\" .. d, true)
        end
      else
        b.lit(d, true)
      end

      i = i + 2
    elseif c == "'" and not in_double then
      local stop = raw:find("'", i + 1, true) or (len + 1)

      b.lit(raw:sub(i + 1, stop - 1), true)
      i = stop + 1
    elseif c == '"' and not in_double then
      -- Find the closing quote, stepping over `\x` and `$( ... )`.
      local j, depth = i + 1, 0

      while j <= len do
        local d = raw:sub(j, j)

        if d == "\\" then
          j = j + 2
        elseif d == "$" and raw:sub(j + 1, j + 1) == "(" then
          depth = depth + 1
          j = j + 2
        elseif d == ")" and depth > 0 then
          depth = depth - 1
          j = j + 1
        elseif d == '"' and depth == 0 then
          break
        else
          j = j + 1
        end
      end

      local inner = raw:sub(i + 1, j - 1)

      if inner == "$@" then
        -- Each parameter a word, and none at all when there are none.
        b.list(ctx.special("@list") or {})
      else
        -- `""` is a field, even empty: `cmd ""` hands cmd an empty word.
        b.lit("", true)
        walk(inner, ctx, b, true)
      end

      i = j + 1
    elseif c == "$" then
      local d = raw:sub(i + 1, i + 1)
      local value, consumed

      if raw:sub(i + 1, i + 2) == "((" then
        -- Arithmetic. Its closing `))` is found by depth, so `$(( (1+2)*3 ))`
        -- works.
        local depth, j = 2, i + 3

        while j <= len and depth > 0 do
          local e = raw:sub(j, j)
          if e == "(" then depth = depth + 1 elseif e == ")" then depth = depth - 1 end
          j = j + 1
        end

        local expr = raw:sub(i + 3, j - 3)
        local result, why = ctx.arith(M.string(expr, ctx))

        if result == nil then fail("arithmetic: " .. tostring(why)) end

        value, consumed = tostring(result), j - i
      elseif d == "(" then
        local depth, j = 1, i + 2

        while j <= len and depth > 0 do
          local e = raw:sub(j, j)

          if e == "\\" then
            j = j + 1
          elseif e == "'" then
            j = raw:find("'", j + 1, true) or len
          elseif e == "(" then
            depth = depth + 1
          elseif e == ")" then
            depth = depth - 1
          end

          j = j + 1
        end

        -- What it printed, its trailing newlines taken off, as every shell.
        value = (ctx.subst(raw:sub(i + 2, j - 2)) or ""):gsub("\n+$", "")
        consumed = j - i
      elseif d == "{" then
        local depth, j = 1, i + 2

        while j <= len and depth > 0 do
          local e = raw:sub(j, j)
          if e == "{" then depth = depth + 1 elseif e == "}" then depth = depth - 1 end
          j = j + 1
        end

        value = parameter(raw:sub(i + 2, j - 2), ctx) or ""
        consumed = j - i
      elseif d:match("[%a_]") then
        local name = raw:match("^[%a_][%w_]*", i + 1)

        value, consumed = ctx.var(name) or "", #name + 1
      elseif d == "@" and not in_double then
        -- Bare `$@` is `$*`: words, split.
        value, consumed = ctx.special("*"), 2
      elseif d:match("[%d%?#%*@!]") and d ~= "" then
        value, consumed = ctx.special(d), 2
      else
        value, consumed = nil, 1
        b.lit("$", true)
      end

      if value ~= nil then
        if in_double then b.lit(value, true) else b.spread(value) end
      end

      i = i + consumed
    elseif c == "~" and i == 1 and not in_double then
      -- `~` alone or `~/...` at the word's start. `~name` is a user's home
      -- elsewhere; there are no users here, so it is the word as typed.
      local after = raw:sub(2, 2)

      if after == "" or after == "/" then
        b.lit(ctx.home or "/", true)
      else
        b.lit("~", false)
      end

      i = i + 1
    else
      -- A run of ordinary characters, at once.
      local stop = raw:find("[\\'\"$]", i) or (len + 1)

      if stop == i then stop = i + 1 end
      if in_double then
        local s = raw:sub(i, stop - 1)
        b.lit(s, true)
      else
        b.lit(raw:sub(i, stop - 1), false)
      end

      i = stop
    end
  end
end

--
-- One raw word to a string, the way `"..."` reads it: no splitting, no
-- globbing. What a `for`'s list does not need and what `${x:-word}`, a
-- redirection's file and an assignment's value do.
--
function M.string(raw, ctx, as_double)
  local b = builder()

  if as_double then
    walk(raw, ctx, b, true)
  else
    walk(raw, ctx, b, false)
  end

  local parts = {}

  for i, f in ipairs(b.fields) do
    if i > 1 then parts[#parts + 1] = " " end
    parts[#parts + 1] = table.concat(f.text)
  end

  return table.concat(parts)
end

--
-- A `case` pattern: the word expanded as a string, with what was quoted in
-- it escaped, so `'*'` matches a star and `*` matches anything
-- (`glob.match`). Nothing splits, as nothing does in a `case`.
--
function M.pattern(raw, ctx)
  local b = builder()

  walk(raw, ctx, b, false)

  local parts = {}

  for i, f in ipairs(b.fields) do
    if i > 1 then parts[#parts + 1] = " " end
    parts[#parts + 1] = table.concat(f.pat)
  end

  return table.concat(parts)
end

--
-- A here-document's text, when its delimiter was not quoted: parameters,
-- `$( )` and `$(( ))` as inside double quotes, and nothing else - its
-- quotes are characters (`lexer.lua`).
--
function M.here(text, ctx)
  return M.string(text, ctx, true)
end

--
-- An assignment's value: tilde, parameters, commands and arithmetic, but
-- not splitting and not globbing - `x=*` is a star, as in every shell.
--
function M.value(raw, ctx)
  return M.string(raw, ctx)
end

--
-- A list of raw words to the fields a command is handed. Every word goes
-- through braces, then the walk, then globbing; an unquoted word that
-- expanded to nothing at all is dropped, as `$empty` is in every shell.
--
function M.words(raws, ctx)
  local out = {}
  local glob = use("/Kosmos/Libraries/shell/glob.lua")

  for _, raw in ipairs(raws) do
    for _, word in ipairs(M.braces(raw)) do
      local b = builder()

      walk(word, ctx, b, false)

      for _, f in ipairs(b.fields) do
        if f.any then
          local text = table.concat(f.text)
          local pat = table.concat(f.pat)

          if ctx.glob and glob.has_magic(pat) then
            local found = ctx.glob(pat)

            if found and #found > 0 then
              for _, path in ipairs(found) do out[#out + 1] = path end
            elseif not ctx.nullglob then
              -- Nothing matched: the word as typed (bash), or nothing at
              -- all with `nullglob` (zsh's `(N)`, bash's option).
              out[#out + 1] = text
            end
          elseif text ~= "" or f.quoted then
            out[#out + 1] = text
          end
        end
      end
    end
  end

  return out
end

return M
