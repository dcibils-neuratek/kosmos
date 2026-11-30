-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The shell's lexer: a line typed at the prompt, as words and operators
-- (`docs/shell.md`, *The lexer*).
--
-- **Words keep their quotes.** A token says where a word starts and stops,
-- and `raw` is the word exactly as it was typed - `"$HOME"/a\ b` and all.
-- Taking the quotes off is expansion's job, not this file's, because the
-- quotes are what expansion needs to see: `"$x"` is one field and `$x` may
-- be several, `'*'` is a star and `*` is a pattern, and a lexer that had
-- already thrown them away could not tell either pair apart. That is how
-- every Bourne shell is built, and the one place a shell written quickly
-- goes wrong.
--
-- **A line that stops in the middle says so.** An open quote, an open
-- `$(`, a backslash at the very end: each is a line somebody has not
-- finished typing rather than a mistake, and the answer is `incomplete`, on
-- which the prompt asks for the next line (`PS2`) instead of complaining.
--
-- Pure: a string in, a table out. Nothing here reaches `sys` or `fs`, so
-- the host test holds it on the Mac (`tools/test_shell.lua`).

local M = {}

-- What ends a word when it is not quoted.
local BREAKS = "[%s;&|<>()]"

--
-- The operators, longest first, so `&&` is never read as two `&`s and
-- `>>` never as two `>`s. `2>` and its kin are not here: a digit before a
-- redirection is a word until the `>` is reached, and is taken off then.
--
local OPS = { "<<<", "<<-", "&&", "||", ";;", "<<", ">>", "&>", ">&", ";", "&", "|", "<", ">",
              "(", ")" }

local REDIRS = { [">"] = true, [">>"] = true, ["<"] = true, ["&>"] = true, [">&"] = true,
                 ["<<"] = true, ["<<-"] = true, ["<<<"] = true }

--
-- **A here-document is read by the lexer**, because its lines are not
-- tokens: `cat <<EOF` takes the word after `<<` as the line that ends it,
-- and everything from the next newline to that line is text, whatever it
-- holds - quotes, `;`, `#`. So the `<<` token carries a table, and when the
-- lexer reaches the end of the line it fills each one in from the lines
-- that follow, and carries on after the closing line.
--
-- A delimiter with a quote in it (`<<'EOF'`, `<<"EOF"`, `<<\EOF`) means the
-- text is taken as it is; otherwise `$x`, `$( )` and `$(( ))` are expanded
-- in it, as inside double quotes. `<<-` takes the tabs off the front of
-- each line and of the closing one, so a script can indent them.
--
local function delimiter(raw)
  local quoted = raw:find("['\"\\]") ~= nil

  return (raw:gsub("\\(.)", "%1"):gsub("['\"]", "")), not quoted
end

-- The lines from `i` up to the one that is `word`: the text, and where
-- the lexer goes on from - or nil when the input ends first.
local function read_here(src, i, word, strip)
  local lines, len = {}, #src

  while i <= len + 1 do
    local nl = src:find("\n", i, true)
    local line = src:sub(i, (nl or (len + 1)) - 1)

    if strip then line = line:gsub("^\t+", "") end

    if line == word then
      return table.concat(lines), nl and (nl + 1) or (len + 1)
    end

    if not nl then return nil end

    lines[#lines + 1] = line .. "\n"
    i = nl + 1
  end

  return nil
end

--
-- The end of a `$( ... )` starting at `i` (just after the `(`), or nil when
-- the line ends first. Parentheses nest and quotes inside it are quotes,
-- so `$(echo ")")` closes on the second `)`.
--
local function close_paren(src, i)
  local depth, len = 1, #src

  while i <= len do
    local c = src:sub(i, i)

    if c == "\\" then
      i = i + 2
    elseif c == "'" then
      local stop = src:find("'", i + 1, true)

      if not stop then return nil end
      i = stop + 1
    elseif c == '"' then
      local j = i + 1

      while j <= len and src:sub(j, j) ~= '"' do
        j = j + (src:sub(j, j) == "\\" and 2 or 1)
      end

      if j > len then return nil end
      i = j + 1
    elseif c == "(" then
      depth, i = depth + 1, i + 1
    elseif c == ")" then
      depth = depth - 1
      if depth == 0 then return i end
      i = i + 1
    else
      i = i + 1
    end
  end

  return nil
end

-- The end of a `${ ... }` starting just after the `{`, or nil.
local function close_brace(src, i)
  local depth, len = 1, #src

  while i <= len do
    local c = src:sub(i, i)

    if c == "\\" then
      i = i + 2
    elseif c == "{" then
      depth, i = depth + 1, i + 1
    elseif c == "}" then
      depth = depth - 1
      if depth == 0 then return i end
      i = i + 1
    else
      i = i + 1
    end
  end

  return nil
end

--
-- One word from `i`: where it stops, or nil and why. `$(`, `${` and quotes
-- are walked whole, so a space or a `;` inside one is part of the word.
--
local function scan_word(src, i)
  local len = #src

  while i <= len do
    local c = src:sub(i, i)

    if c:match(BREAKS) then
      return i - 1
    elseif c == "\\" then
      if i == len then return nil, "incomplete" end
      i = i + 2
    elseif c == "'" then
      local stop = src:find("'", i + 1, true)

      if not stop then return nil, "incomplete" end
      i = stop + 1
    elseif c == '"' then
      local j = i + 1

      while true do
        if j > len then return nil, "incomplete" end

        local d = src:sub(j, j)

        if d == "\\" then
          j = j + 2
        elseif d == '"' then
          break
        elseif d == "$" and src:sub(j + 1, j + 1) == "(" then
          local stop = close_paren(src, j + 2)

          if not stop then return nil, "incomplete" end
          j = stop + 1
        else
          j = j + 1
        end
      end

      i = j + 1
    elseif c == "$" and src:sub(i + 1, i + 1) == "(" then
      local stop = close_paren(src, i + 2)

      if not stop then return nil, "incomplete" end
      i = stop + 1
    elseif c == "$" and src:sub(i + 1, i + 1) == "{" then
      local stop = close_brace(src, i + 2)

      if not stop then return nil, "incomplete" end
      i = stop + 1
    else
      i = i + 1
    end
  end

  return len
end

--
-- The tokens of `src`: a list of
--
--   { t = "word", raw = "...", at = n }
--   { t = "op", v = ";" | "&&" | "||" | "&" | "|" | "(" | ")" | ";;" }
--   { t = "redir", v = ">" | ">>" | "<" | "&>" | ">&" | "<<<", fd = n }
--   { t = "redir", v = "<<", fd = 0, here = { body =, expand =, word =, strip = } }
--   { t = "nl" }
--
-- and a last `{ t = "eof" }`. Or nil, a reason, and `true` when the reason
-- is that the line is not finished.
--
function M.tokens(src)
  local out, i, len = {}, 1, #src
  local heres = {}                          -- `<<`s whose lines are still to come

  while i <= len do
    local c = src:sub(i, i)

    if c == "\\" and src:sub(i + 1, i + 1) == "\n" then
      i = i + 2                             -- a line continued
    elseif c == "\n" then
      out[#out + 1] = { t = "nl" }
      i = i + 1

      -- The here-documents this line opened, in order, from the lines after.
      for _, here in ipairs(heres) do
        local body, after = read_here(src, i, here.word, here.strip)

        if not body then return nil, "incomplete", true end

        here.body, i = body, after
      end

      heres = {}
    elseif c:match("%s") then
      i = i + 1
    elseif c == "#" then
      -- A comment runs to the end of the line, and only at a word's start:
      -- `a#b` is one word, as in every shell.
      local stop = src:find("\n", i, true)

      i = stop or (len + 1)
    else
      local op

      for _, o in ipairs(OPS) do
        if src:sub(i, i + #o - 1) == o then op = o break end
      end

      if op == "<<" or op == "<<-" then
        -- The word that ends it, read now: it is not an argument.
        local from = i + #op

        while src:sub(from, from):match("[ \t]") do from = from + 1 end

        local stop = (from <= len) and scan_word(src, from)

        if not stop or stop < from then
          if from > len then return nil, "incomplete", true end
          return nil, "a here-document needs a word to end it"
        end

        local word, expands = delimiter(src:sub(from, stop))
        local here = { word = word, strip = (op == "<<-"), expand = expands }

        heres[#heres + 1] = here
        out[#out + 1] = { t = "redir", v = "<<", fd = 0, here = here }
        i = stop + 1
      elseif op then
        if REDIRS[op] then
          out[#out + 1] = { t = "redir", v = op, fd = (op == "<" or op == "<<<") and 0 or 1 }
        else
          out[#out + 1] = { t = "op", v = op }
        end

        i = i + #op
      else
        -- A number straight before `<` or `>` is the descriptor it names:
        -- `2>`, `2>>`, `2>&1`. With a space between, it is an argument.
        local digits = src:match("^%d+", i)
        local after = digits and src:sub(i + #digits, i + #digits)

        if digits and (after == ">" or after == "<") then
          local at = i + #digits
          local v = src:sub(at, at + 1) == ">>" and ">>"
                 or src:sub(at, at + 1) == ">&" and ">&"
                 or after

          out[#out + 1] = { t = "redir", v = v, fd = tonumber(digits) }
          i = at + #v
        else
          local stop, why = scan_word(src, i)

          if not stop then return nil, why, why == "incomplete" end

          out[#out + 1] = { t = "word", raw = src:sub(i, stop), at = i }
          i = stop + 1
        end
      end
    end
  end

  -- A `<<` on the last line, its lines not typed yet.
  if #heres > 0 then return nil, "incomplete", true end

  out[#out + 1] = { t = "eof" }
  return out
end

--
-- Whether a word is exactly `name` with nothing quoted: reserved words and
-- aliases are recognised only so, and `"if"` or `\if` is the word `if`
-- as an argument, which is how a person says they mean the word.
--
function M.plain(raw, name)
  return raw == name
end

-- A name a variable can have.
function M.is_name(s)
  return type(s) == "string" and s:match("^[%a_][%w_]*$") ~= nil
end

return M
