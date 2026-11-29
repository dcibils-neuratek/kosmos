-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Patterns over paths: `*`, `?`, `[a-z]`, and zsh's `**` (`docs/shell.md`,
-- *Globbing*).
--
--   *.txt          every name ending in .txt, here
--   notes/?.md     one character, then .md, in notes
--   [abc]*         starting a, b or c; [!abc] or [^abc] for anything else
--   /Home/**/*.lua every .lua under /Home, at any depth - zsh's, and bash's
--                  with `globstar`
--
-- **The shell does this and not the program**, as every Unix shell does,
-- and here it matters more: a program in Kosmos is handed one argument
-- string and its own namespace, and the shell is the only thing that knows
-- which words were typed bare and which in quotes. `'*'` is a star.
--
-- **A name starting with a dot is hidden** from `*` and `?` unless the
-- pattern's own part starts with a dot, and `**` does not walk into one -
-- the convention every shell keeps, and what keeps `.super` and `.format`,
-- the disk's own names at `/Home`'s root, out of `rm *`.
--
-- **A pattern that matches nothing stays as it was typed** (bash's default,
-- not zsh's error): `ls *.nothing` hands `ls` the pattern, and `ls` says
-- there is no such path - which is the true answer, from the program that
-- owns the question.
--
-- **Bounded.** `**` stops at 32 levels and 20 000 names looked at, because
-- a share on the network or a drive full of photographs is a tree nobody
-- meant to walk by typing two stars, and a prompt that does not come back
-- is worse than an answer that says it stopped.
--
-- `fs` is passed in - `list(path)` and `getattr(path)`, as the namespace
-- answers them - so the host test runs this over a tree kept in a table.

local M = {}

M.MAX_DEPTH = 32
M.MAX_LOOKED = 20000

--
-- Whether `pattern` has anything in it a match would treat specially. A
-- backslash makes the character after it ordinary, which is how expansion
-- hands over a word whose stars were quoted.
--
function M.has_magic(pattern)
  local i, len = 1, #pattern

  while i <= len do
    local c = pattern:sub(i, i)

    if c == "\\" then
      i = i + 2
    elseif c == "*" or c == "?" then
      return true
    elseif c == "[" and pattern:find("]", i + 2, true) then
      return true
    else
      i = i + 1
    end
  end

  return false
end

-- The pattern's backslashes taken off: what a part with no magic names.
function M.unescape(pattern)
  return (pattern:gsub("\\(.)", "%1"))
end

--
-- A bracket expression at `i` (on the `[`): whether `c` is in it, and the
-- index after its `]`. Nil when there is no closing bracket, in which case
-- the `[` is an ordinary character.
--
local function bracket(pattern, i, c)
  local j = i + 1
  local negate = false
  local first = true
  local found = false

  local mark = pattern:sub(j, j)

  if mark == "!" or mark == "^" then
    negate = true
    j = j + 1
  end

  while j <= #pattern do
    local d = pattern:sub(j, j)

    if d == "]" and not first then
      if negate then found = not found end
      return found, j + 1
    end

    first = false

    if d == "\\" then
      j = j + 1
      d = pattern:sub(j, j)
    end

    if pattern:sub(j + 1, j + 1) == "-" and pattern:sub(j + 2, j + 2) ~= "]"
       and j + 2 <= #pattern then
      local hi = pattern:sub(j + 2, j + 2)

      if hi == "\\" then hi = pattern:sub(j + 3, j + 3) j = j + 1 end
      if c >= d and c <= hi then found = true end
      j = j + 3
    else
      if c == d then found = true end
      j = j + 1
    end
  end

  return nil
end

--
-- Whether `name` matches `pattern`, whole. The usual star algorithm: walk
-- both, and on a mismatch go back to the last star and let it take one
-- more character - linear in practice, and with no recursion to run out of.
--
function M.match(pattern, name, fold)
  if fold then pattern, name = pattern:lower(), name:lower() end

  local p, n = 1, 1
  local star_p, star_n = nil, nil
  local plen, nlen = #pattern, #name

  while n <= nlen do
    local c = name:sub(n, n)
    local pc = pattern:sub(p, p)
    local advanced = false

    if p <= plen then
      if pc == "*" then
        star_p, star_n = p, n
        p = p + 1
        advanced = true
      elseif pc == "?" then
        p, n = p + 1, n + 1
        advanced = true
      elseif pc == "[" then
        local found, after = bracket(pattern, p, c)

        if found == nil then
          if c == "[" then p, n = p + 1, n + 1 advanced = true end
        elseif found then
          p, n = after, n + 1
          advanced = true
        end
      elseif pc == "\\" and p < plen then
        if pattern:sub(p + 1, p + 1) == c then
          p, n = p + 2, n + 1
          advanced = true
        end
      elseif pc == c then
        p, n = p + 1, n + 1
        advanced = true
      end
    end

    if not advanced then
      if not star_p then return false end

      star_n = star_n + 1
      p, n = star_p + 1, star_n
    end
  end

  while pattern:sub(p, p) == "*" do p = p + 1 end

  return p > plen
end

local function join(dir, name)
  if dir == "" then return name end
  if dir:sub(-1) == "/" then return dir .. name end
  return dir .. "/" .. name
end

--
-- Every path `pattern` names, sorted. `cwd` is where a relative pattern is
-- from; the paths come back as the pattern was written, relative or not,
-- because `ls *.txt` should hand `ls` the names a person would have typed.
-- `opts.fold` matches without regard to case (bash's `nocaseglob`), and
-- `opts.abs` makes a path whole (`files.abs`), so `../*.md` lists the
-- folder above rather than one called `..`.
--
function M.expand(pattern, fs, cwd, opts)
  opts = opts or {}

  local absolute = pattern:sub(1, 1) == "/"
  local parts = {}

  for part in pattern:gmatch("[^/]+") do parts[#parts + 1] = part end

  local looked = 0
  local results = {}

  -- `shown` is the path as it will be printed, `real` where it is: made
  -- whole by `opts.abs` (`files.abs`), which walks a `..` in it.
  local function real_of(shown)
    local real

    if absolute then
      real = shown
    elseif cwd == "/" then
      real = "/" .. shown
    else
      real = (shown == "" and cwd) or (cwd .. "/" .. shown)
    end

    return opts.abs and opts.abs(real) or real
  end

  local function list(real)
    looked = looked + 1
    if looked > M.MAX_LOOKED then return nil end
    return fs.list(real == "" and "/" or real)
  end

  local function hidden_ok(part, name)
    return name:sub(1, 1) ~= "." or part:sub(1, 1) == "."
  end

  local walk

  -- Every directory under `shown`, `shown` itself first: what `**` stands for.
  local function under(shown, depth, into)
    into[#into + 1] = shown
    if depth >= M.MAX_DEPTH then return end

    for _, name in ipairs(list(real_of(shown)) or {}) do
      if name:sub(1, 1) ~= "." then
        local next_shown = join(shown, name)
        local attrs = fs.getattr(real_of(next_shown))

        if attrs and attrs.kind == "directory" then
          under(next_shown, depth + 1, into)
        end
      end
    end
  end

  function walk(shown, i)
    if i > #parts then
      results[#results + 1] = shown
      return
    end

    local part = parts[i]

    if part == "**" then
      local dirs = {}

      under(shown, 0, dirs)

      for _, dir in ipairs(dirs) do walk(dir, i + 1) end
      return
    end

    if not M.has_magic(part) then
      local next_shown = join(shown, M.unescape(part))

      -- Asked only at the end, or when a pattern follows: a plain part in
      -- the middle is checked by the listing under it failing.
      if i == #parts then
        if fs.getattr(real_of(next_shown)) then results[#results + 1] = next_shown end
      else
        walk(next_shown, i + 1)
      end

      return
    end

    local names = list(real_of(shown))

    if not names then return end

    local sorted = {}

    for _, name in ipairs(names) do sorted[#sorted + 1] = name end
    table.sort(sorted)

    for _, name in ipairs(sorted) do
      if hidden_ok(part, name) and M.match(part, name, opts.fold) then
        local next_shown = join(shown, name)

        if i == #parts then
          results[#results + 1] = next_shown
        else
          local attrs = fs.getattr(real_of(next_shown))

          if attrs and attrs.kind == "directory" then walk(next_shown, i + 1) end
        end
      end
    end
  end

  walk(absolute and "/" or "", 1)

  -- `**/**` reaches one path by more than one way - each `**` can stand for
  -- the folders the other did not - so each path once, in order.
  local seen, out = {}, {}

  for _, path in ipairs(results) do
    if path ~= "" and not seen[path] then
      seen[path] = true
      out[#out + 1] = path
    end
  end

  table.sort(out)
  return out, looked > M.MAX_LOOKED
end

return M
