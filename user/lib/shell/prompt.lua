-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The prompt, from zsh's escapes (`docs/shell.md`, *The prompt*).
--
--   %~    where you are, /Home as ~          %/   where you are, whole
--   %c    the last part of where you are     %m   the machine's name
--   %?    the last command's status          %#   `>`, there being no root
--   %h %! the next line's history number     %j   how many jobs are running
--   %T    the time, HH:MM                    %D   the date, YYYY-MM-DD
--   %F{name} ... %f   a colour, by the console's names (good, bad, dim,
--                     accent, tab, ring, text) or 0xAARRGGBB
--   %(?.yes.no)       yes when the last status was 0; %(j.yes.no) when
--                     there are jobs - zsh's ternary, for those two
--   %%    a percent sign
--
-- **The default is `kosmos> `, exactly**, because seventy-one suites wait
-- for it (`tools/run_*.py`); a person who wants more sets `PROMPT` in
-- `/Home/Preferences/shell/rc`, for example
--
--   PROMPT='%F{good}%~%f %(?..%F{bad}%? %f)> '
--
-- **What comes back is runs**, `{ text, colour }`, not a string with escape
-- sequences in it: neither of the two things that show a prompt - the
-- console on the screen and a Terminal window - understands an escape
-- sequence, and both take a colour with each write (`write_text`). The
-- plain text, for measuring, is the second result.
--
-- Pure: what it says about the machine comes in `facts`.

local M = {}

M.DEFAULT = "kosmos> "

local function cwd_tilde(cwd, home)
  if home and home ~= "/" and (cwd == home or cwd:sub(1, #home + 1) == home .. "/") then
    return "~" .. cwd:sub(#home + 1)
  end

  return cwd
end

--
-- facts: cwd, home, status, host, history (the next number), jobs (how
-- many), time ({ hour, min, year, month, day }, or nil when there is no
-- clock to ask).
--
function M.render(format, facts)
  format = format or M.DEFAULT

  local runs, plain = {}, {}
  local colour = nil

  local function put(text)
    if text == "" then return end

    local last = runs[#runs]

    if last and last.colour == colour then
      last.text = last.text .. text
    else
      runs[#runs + 1] = { text = text, colour = colour }
    end

    plain[#plain + 1] = text
  end

  local function value(c)
    if c == "~" then return cwd_tilde(facts.cwd or "/", facts.home) end
    if c == "/" then return facts.cwd or "/" end
    if c == "c" then
      local cwd = facts.cwd or "/"
      return cwd == "/" and "/" or cwd:match("([^/]+)$")
    end
    if c == "m" then return facts.host or "kosmos" end
    if c == "?" then return tostring(facts.status or 0) end
    if c == "#" then return ">" end
    if c == "h" or c == "!" then return tostring(facts.history or 1) end
    if c == "j" then return tostring(facts.jobs or 0) end
    if c == "T" then
      local t = facts.time
      return t and ("%02d:%02d"):format(t.hour or 0, t.min or 0) or "--:--"
    end
    if c == "D" then
      local t = facts.time
      return t and ("%04d-%02d-%02d"):format(t.year or 0, t.month or 0, t.day or 0)
             or "----------"
    end
    if c == "%" then return "%" end
    return nil
  end

  -- Renders `fmt` into the runs; used again for a ternary's branches.
  local function emit(fmt)
    local i, len = 1, #fmt

    while i <= len do
      local c = fmt:sub(i, i)

      if c ~= "%" then
        local stop = fmt:find("%", i, true) or (len + 1)

        put(fmt:sub(i, stop - 1))
        i = stop
      else
        local e = fmt:sub(i + 1, i + 1)

        if e == "F" and fmt:sub(i + 2, i + 2) == "{" then
          local stop = fmt:find("}", i + 3, true) or len
          local name = fmt:sub(i + 3, stop - 1)

          colour = tonumber(name) or name
          i = stop + 1
        elseif e == "f" then
          colour = nil
          i = i + 2
        elseif e == "(" then
          -- %(X.yes.no): the separator is whatever follows X, as in zsh.
          local test = fmt:sub(i + 2, i + 2)
          local sep = fmt:sub(i + 3, i + 3)
          local yes_end = fmt:find(sep, i + 4, true)
          local no_end = yes_end and fmt:find(")", yes_end + 1, true)

          if not (yes_end and no_end) then
            put(fmt:sub(i))
            return
          end

          local truth

          if test == "?" then
            truth = (facts.status or 0) == 0
          elseif test == "j" then
            truth = (facts.jobs or 0) > 0
          else
            truth = false
          end

          emit(truth and fmt:sub(i + 4, yes_end - 1) or fmt:sub(yes_end + 1, no_end - 1))
          i = no_end + 1
        else
          local v = value(e)

          if v then put(v) else put("%" .. e) end
          i = i + 2
        end
      end
    end
  end

  emit(format)

  return runs, table.concat(plain)
end

return M
