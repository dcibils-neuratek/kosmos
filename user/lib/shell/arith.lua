-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- `$(( ))`: the shell's arithmetic, as bash and every POSIX shell do it
-- (`docs/shell.md`, *Decided*, 7).
--
-- Integers, and C's operators at C's precedence, highest first:
--
--   ( )                        grouping
--   n++ n--  ++n --n           (on a variable)
--   + - ! ~                    unary
--   **                         power, right to left
--   * / %                      `/` and `%` truncate toward nought, as C's
--   + -
--   << >>
--   < <= > >=
--   == !=
--   &   ^   |
--   &&  ||                     nought or one, and short-circuited
--   ?:                         right to left
--   = += -= *= /= %= <<= >>= &= ^= |=      right to left
--   ,                          the last one's value
--
-- A name is a variable: its value as a number, or nought when it is unset
-- or is not one, as bash has it. `0x1f`, `017` and `2#101` are hex, octal
-- and a base, also as bash has them.
--
-- Diego, 29 November 2026, agreeing with integer division: a script
-- written for another shell expects `$((7 / 2))` to be 3. Lua's own
-- arithmetic is one line away at this prompt - `= 7 / 2` - so nothing is
-- lost by the shell's being the shell's.
local M = {}

local BINARY = {
  ["||"] = 1, ["&&"] = 2,
  ["|"] = 3, ["^"] = 4, ["&"] = 5,
  ["=="] = 6, ["!="] = 6,
  ["<"] = 7, ["<="] = 7, [">"] = 7, [">="] = 7,
  ["<<"] = 8, [">>"] = 8,
  ["+"] = 9, ["-"] = 9,
  ["*"] = 10, ["/"] = 10, ["%"] = 10,
  ["**"] = 11,
}

local ASSIGN = {
  ["="] = true, ["+="] = "+", ["-="] = "-", ["*="] = "*", ["/="] = "/",
  ["%="] = "%", ["<<="] = "<<", [">>="] = ">>", ["&="] = "&", ["^="] = "^",
  ["|="] = "|",
}

-- Longest first, so `<<=` is not `<<` and then `=`.
local OPERATORS = {
  "<<=", ">>=", "**", "++", "--", "<<", ">>", "<=", ">=", "==", "!=", "&&",
  "||", "+=", "-=", "*=", "/=", "%=", "&=", "^=", "|=",
  "+", "-", "*", "/", "%", "<", ">", "&", "^", "|", "!", "~", "?", ":",
  "=", "(", ")", ",",
}

local function lex(text)
  local tokens, at = {}, 1

  while at <= #text do
    local c = text:sub(at, at)

    if c:match("%s") then
      at = at + 1
    elseif c:match("%d") then
      local word = text:match("^[%w#_]+", at)
      local value

      if word:match("^0[xX]%x+$") then
        value = tonumber(word:sub(3), 16)
      elseif word:match("^%d+#[%w_]+$") then
        local base, digits = word:match("^(%d+)#(.+)$")
        base = tonumber(base)
        value = base >= 2 and base <= 36 and tonumber(digits, base) or nil
      elseif word:match("^0[0-7]+$") then
        value = tonumber(word, 8)
      elseif word:match("^%d+$") then
        value = math.tointeger(tonumber(word))
      end

      if value == nil then return nil, "not a number: " .. word end

      tokens[#tokens + 1] = { kind = "number", value = value }
      at = at + #word
    elseif c:match("[%a_]") then
      local word = text:match("^[%w_]+", at)

      tokens[#tokens + 1] = { kind = "name", value = word }
      at = at + #word
    else
      local found

      for _, op in ipairs(OPERATORS) do
        if text:sub(at, at + #op - 1) == op then found = op break end
      end

      if not found then return nil, "unexpected '" .. c .. "'" end

      tokens[#tokens + 1] = { kind = "op", value = found }
      at = at + #found
    end
  end

  tokens[#tokens + 1] = { kind = "end" }
  return tokens
end

-- C's division: toward nought, and an error rather than a crash at nought.
local function divide(a, b, op)
  if b == 0 then error({ why = "division by nought" }) end

  local q = a // b

  if q < 0 and q * b ~= a then q = q + 1 end

  if op == "/" then return q end

  return a - q * b
end

local function apply(op, a, b)
  if op == "+" then return a + b end
  if op == "-" then return a - b end
  if op == "*" then return a * b end
  if op == "/" or op == "%" then return divide(a, b, op) end
  if op == "**" then
    if b < 0 then error({ why = "a negative power" }) end
    local r = 1
    for _ = 1, b do r = r * a end
    return r
  end
  if op == "<<" then return a << b end
  if op == ">>" then return a >> b end
  if op == "&" then return a & b end
  if op == "|" then return a | b end
  if op == "^" then return a ~ b end
  if op == "<" then return a < b and 1 or 0 end
  if op == "<=" then return a <= b and 1 or 0 end
  if op == ">" then return a > b and 1 or 0 end
  if op == ">=" then return a >= b and 1 or 0 end
  if op == "==" then return a == b and 1 or 0 end
  if op == "!=" then return a ~= b and 1 or 0 end
  error({ why = "no operator " .. op })
end

--
-- `get(name)` answers a variable's text, `set(name, text)` gives it one.
-- Answers the value, or nil and why.
--
function M.eval(text, get, set)
  local tokens, why = lex(text)

  if not tokens then return nil, why end

  local at = 1
  local skipping = 0          -- inside a branch && || ?: do not take

  local function peek() return tokens[at] end
  local function take() at = at + 1 return tokens[at - 1] end
  local function fail(msg) error({ why = msg }) end

  local function value_of(name)
    local v = get(name)
    local n = v and math.tointeger(tonumber(v)) or nil

    return n or 0
  end

  local function store(name, v)
    if skipping == 0 then set(name, tostring(v)) end
    return v
  end

  local expression

  local function primary()
    local t = take()

    if t.kind == "number" then return t.value end

    if t.kind == "name" then
      local n = peek()

      if n.kind == "op" and (n.value == "++" or n.value == "--") then
        take()
        local v = value_of(t.value)
        store(t.value, n.value == "++" and v + 1 or v - 1)
        return v
      end

      if n.kind == "op" and ASSIGN[n.value] then
        take()
        local rhs = expression(true)
        local how = ASSIGN[n.value]
        local v = how == true and rhs or apply(how, value_of(t.value), rhs)
        return store(t.value, v)
      end

      return value_of(t.value)
    end

    if t.kind == "op" then
      if t.value == "(" then
        local v = expression()
        local close = take()
        if close.kind ~= "op" or close.value ~= ")" then fail("a '(' left open") end
        return v
      end

      if t.value == "++" or t.value == "--" then
        local name = take()
        if name.kind ~= "name" then fail(t.value .. " needs a variable") end
        local v = value_of(name.value) + (t.value == "++" and 1 or -1)
        return store(name.value, v)
      end

      if t.value == "-" then return -primary() end
      if t.value == "+" then return primary() end
      if t.value == "!" then return primary() == 0 and 1 or 0 end
      if t.value == "~" then return ~primary() end
    end

    if t.kind == "end" then fail("the expression stops too soon") end

    fail("unexpected '" .. tostring(t.value) .. "'")
  end

  -- Precedence climbing over BINARY; `**` binds to the right.
  local function binary(least)
    local left = primary()

    while true do
      local t = peek()
      local rank = t.kind == "op" and BINARY[t.value]

      if not rank or rank < least then return left end

      take()

      if t.value == "&&" or t.value == "||" then
        local decided = (t.value == "&&") == (left == 0)

        if decided then skipping = skipping + 1 end
        local right = binary(rank + 1)
        if decided then skipping = skipping - 1 end

        if t.value == "&&" then
          left = (left ~= 0 and right ~= 0) and 1 or 0
        else
          left = (left ~= 0 or right ~= 0) and 1 or 0
        end
      else
        local right = binary(t.value == "**" and rank or rank + 1)

        if skipping > 0 and (t.value == "/" or t.value == "%") and right == 0 then
          left = 0                -- a branch not taken does not divide
        else
          left = apply(t.value, left, right)
        end
      end
    end
  end

  local function conditional()
    local test = binary(1)
    local t = peek()

    if t.kind == "op" and t.value == "?" then
      take()
      if test == 0 then skipping = skipping + 1 end
      local yes = conditional()
      if test == 0 then skipping = skipping - 1 end

      local colon = take()
      if colon.kind ~= "op" or colon.value ~= ":" then fail("a '?' without its ':'") end

      if test ~= 0 then skipping = skipping + 1 end
      local no = conditional()
      if test ~= 0 then skipping = skipping - 1 end

      return test ~= 0 and yes or no
    end

    return test
  end

  -- `single`: one operand of an assignment, which stops at a comma.
  function expression(single)
    local v = conditional()

    while not single do
      local t = peek()
      if t.kind ~= "op" or t.value ~= "," then break end
      take()
      v = conditional()
    end

    return v
  end

  local ok, result = pcall(function()
    if peek().kind == "end" then return 0 end   -- `$(( ))` is nought, as bash's

    local v = expression()

    if peek().kind ~= "end" then
      fail("unexpected '" .. tostring(peek().value) .. "'")
    end

    return v
  end)

  if ok then return result end
  if type(result) == "table" then return nil, result.why end

  return nil, tostring(result)
end

return M
