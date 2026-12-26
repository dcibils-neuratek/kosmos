-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
--
-- Mail's rules (`docs/mailrework.html`, *Reading and Rules*): what is done
-- with a message as it arrives. `maild` applies them; Mail Settings makes
-- them and says them in words.
--
-- A rule is a table:
--
--   name      what it is called
--   off       true while it is turned off
--   account   the one account it is for, by address; nil for every account
--   any       true when one condition is enough; otherwise all must be true
--   when      its conditions, each { field =, how =, text = }
--   move      the mailbox the message goes to, by its name at the server
--   title     that mailbox's name as Mail shows it
--   read, flag, quiet    marked as read, flagged, no notification
--
-- Pure Lua, held on the Mac by `tools/test_mailrules.lua`.

local mailrules = {}

mailrules.FIELDS = { { "from", "From" }, { "to", "To" }, { "subject", "Subject" },
                     { "list", "Mailing list" }, { "attachment", "Attachment" } }
mailrules.HOWS = { { "contains", "contains" }, { "without", "does not contain" }, { "is", "is" } }

local function word_of(list, id)
  for _, e in ipairs(list) do
    if e[1] == id then return e[2] end
  end

  return nil
end

-- The texts of a message a field is looked for in. `m` has `from` and
-- `from_address`, `subject`, `list`, and lists of texts in `to` and
-- `attachments`.
local function texts(m, field)
  if field == "from" then return { m.from or "", m.from_address or "" } end
  if field == "to" then return m.to or {} end
  if field == "attachment" then return m.attachments or {} end
  return { m[field] or "" }
end

-- Whether a condition is true of a message. One with no text, or with a
-- field or a comparison this does not know, is never true.
local function holds(c, m)
  local want = tostring(c.text or ""):lower():match("^%s*(.-)%s*$")

  if want == "" or not word_of(mailrules.FIELDS, c.field) or not word_of(mailrules.HOWS, c.how) then
    return false
  end

  local found = false

  for _, text in ipairs(texts(m, c.field)) do
    local have = tostring(text):lower()

    if c.how == "is" then
      found = found or have == want
    else
      found = found or have:find(want, 1, true) ~= nil
    end
  end

  if c.how == "without" then return not found end
  return found
end

-- Whether a rule is for a message of an account. A rule without conditions
-- matches nothing.
function mailrules.matches(rule, m, account)
  if type(rule) ~= "table" or rule.off then return false end
  if rule.account and rule.account:lower() ~= tostring(account or ""):lower() then return false end

  local when = type(rule.when) == "table" and rule.when or {}

  if #when == 0 then return false end

  for _, c in ipairs(when) do
    local yes = type(c) == "table" and holds(c, m)

    if rule.any and yes then return true end
    if not rule.any and not yes then return false end
  end

  return not rule.any
end

-- What the rules do with a message: `move`, `read`, `flag` and `quiet`, and
-- `names`, the rules that applied; nil when none did. They are tried in
-- order until one moves the message. `has(name)` says whether the account
-- has a mailbox: a rule that moves to one that is gone does nothing.
function mailrules.apply(rules, m, account, has)
  local out = nil

  for _, rule in ipairs(type(rules) == "table" and rules or {}) do
    if mailrules.matches(rule, m, account) and (not rule.move or has(rule.move)) then
      out = out or { names = {} }
      out.names[#out.names + 1] = rule.name or "Rule"
      out.read = out.read or rule.read or nil
      out.flag = out.flag or rule.flag or nil
      out.quiet = out.quiet or rule.quiet or nil

      if rule.move then
        out.move = rule.move
        break
      end
    end
  end

  return out
end

-- Why a rule cannot be kept, or nil.
function mailrules.wrong(rule)
  if not tostring(rule.name or ""):match("%S") then return "Give the rule a name" end
  if #(rule.when or {}) == 0 then return "Add a condition" end

  for _, c in ipairs(rule.when) do
    if not tostring(c.text or ""):match("%S") then return "Fill in every condition" end
  end

  if not (rule.move or rule.read or rule.flag or rule.quiet) then return "Choose what the rule does" end
  return nil
end

-- A rule in words: "From contains Library, Subject contains receipt: move
-- to Receipts".
function mailrules.words(rule)
  local when, does = {}, {}

  for _, c in ipairs(rule.when or {}) do
    when[#when + 1] = ("%s %s %s"):format(word_of(mailrules.FIELDS, c.field) or "?",
                                          word_of(mailrules.HOWS, c.how) or "?", tostring(c.text or ""))
  end

  if rule.move then does[#does + 1] = "move to " .. (rule.title or rule.move) end
  if rule.read then does[#does + 1] = "mark as read" end
  if rule.flag then does[#does + 1] = "flag" end
  if rule.quiet then does[#does + 1] = "no notification" end

  return table.concat(when, rule.any and " or " or ", ") .. ": " .. table.concat(does, ", ")
end

return mailrules
