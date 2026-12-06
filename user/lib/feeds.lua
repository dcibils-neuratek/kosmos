-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Feeds read, found and remembered (`docs/news.md`, *The feed library*).
--
--   local feeds = use("/Kosmos/Libraries/feeds.lua")
--
--   feeds.parse(bytes, address)         -> channel, items | nil, why
--   feeds.discover(html, address)       -> { addresses }, "page" | "guess"
--   feeds.request(channel)              -> headers, for http.get's opts.headers
--   feeds.merge(channel, items, reply)  -> new, changed
--   feeds.opml_read(bytes)              -> { channels } | nil, why
--   feeds.opml_write(channels)          -> bytes
--   feeds.next_look(channel)            -> seconds
--   feeds.date(text)                    -> seconds since 1970, UTC | nil
--   feeds.resolve(base, ref)            -> an absolute address
--
-- **It holds no connection and keeps no clock.** It is handed bytes and
-- answers tables, or handed a channel and answers the request to make, so
-- the same code runs in `newsd`, in Music's podcasts when they come, and on
-- the Mac in `tools/test_feeds.lua`.
--
-- **Four formats**: RSS 2.0 (and the 0.9x it grew from), RSS 1.0 (RDF),
-- Atom 1.0 and JSON Feed 1.0 and 1.1. The XML ones are read by the XML Kit,
-- expat in C, **by namespace URI**: a feed that binds Atom to `a:` or Dublin
-- Core to `purl:` gives the same items as one that uses the usual prefixes,
-- because the names arrive in this file's prefixes (`NS`), never the
-- feed's. External entities are never fetched; an entity bomb is refused by
-- expat. JSON Feed is read by `json.lua`.
--
-- **A feed is somebody else's file**, so every field is held to its type and
-- its length before anything else sees it (`LIMITS`): a 40 KB headline is
-- cut to 300 characters, on a character's boundary. A feed over 4 MB is
-- refused whole, and at most `MAX_ITEMS` items are taken.
--
-- A channel:
--
--   { address, title, home, description, mark, language, format,
--     ttl,                     seconds the feed asks to be left alone, or nil
--     section, etag, modified, last, failures, max_age, interval }
--
-- The last seven are `newsd`'s, kept between looks; `parse` fills the
-- first eight. An item:
--
--   { guid, link, title, summary, content, author, date, picture,
--     categories, seen }
--
-- `title`, `summary` and `author` are plain text, entities decoded and
-- tags taken out; `content` is the HTML the feed carried, when it carried
-- more than a summary; `date` is seconds since 1970, nil when the feed gave
-- none that could be read (the caller then uses when it was first seen,
-- `seen`); `picture` an absolute http(s) address.

local feeds = {}

local json_lib

local function json()
  json_lib = json_lib or use("/Kosmos/Libraries/json.lua")
  return json_lib
end

local xml_kit

local function xml()
  xml_kit = xml_kit or use("/Kosmos/Kits/xml")
  return xml_kit
end

-- The longest feed read, and the most items taken from one.
feeds.MAX_BYTES = 4 * 1024 * 1024
feeds.MAX_ITEMS = 1000

-- Elements in one feed, at most: a tree past this is not a feed.
local MAX_NODES = 400000

-- Every field's longest, in characters (bytes for addresses).
local LIMITS = {
  guid = 1024, link = 2048, title = 300, summary = 1000, content = 1024 * 1024,
  author = 200, picture = 2048, category = 80, categories = 20,
  description = 1000, home = 2048, mark = 2048, language = 35,
}
feeds.LIMITS = LIMITS

-- The looks: never sooner than fifteen minutes, every half hour by
-- default (Settings), never longer than a day after failures.
feeds.LOOK_MIN = 15 * 60
feeds.LOOK_DEFAULT = 30 * 60
feeds.LOOK_MAX = 24 * 60 * 60

--
-- The namespaces, by URI, in the prefixes this file reads them by.
--
local NS = {
  ["http://www.w3.org/2005/Atom"] = "atom",
  ["http://purl.org/atom/ns#"] = "atom03",
  ["http://purl.org/rss/1.0/"] = "rss1",
  ["http://www.w3.org/1999/02/22-rdf-syntax-ns#"] = "rdf",
  ["http://purl.org/dc/elements/1.1/"] = "dc",
  ["http://purl.org/dc/terms/"] = "dcterms",
  ["http://purl.org/rss/1.0/modules/content/"] = "content",
  ["http://search.yahoo.com/mrss/"] = "media",
  ["http://search.yahoo.com/mrss"] = "media",
  ["http://www.google.com/schemas/sitemap-image/1.1"] = "image",
  ["http://purl.org/rss/1.0/modules/syndication/"] = "sy",
  ["http://www.itunes.com/dtds/podcast-1.0.dtd"] = "itunes",
  ["http://www.w3.org/1999/xhtml"] = "xhtml",
  ["http://my.netscape.com/rdf/simple/0.9/"] = "rss090",
}
feeds.NS = NS

--
-- **The control** (`docs/news.md` N1): a reader that matches names by the
-- prefix a feed wrote rather than by its namespace. Set only by
-- `tools/test_feeds.lua --prefix-names`, to show that the check of a feed
-- with Atom bound to an unusual prefix fails without the URIs.
--
feeds.PREFIX_NAMES = false

--------------------------------------------------------------------------
-- Text: entities, tags, lengths.
--------------------------------------------------------------------------

local ENTITIES = {
  amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = "\194\160",
  hellip = "…", mdash = "—", ndash = "–", lsquo = "‘", rsquo = "’", sbquo = "‚",
  ldquo = "“", rdquo = "”", bdquo = "„", laquo = "«", raquo = "»", lsaquo = "‹",
  rsaquo = "›", copy = "©", reg = "®", trade = "™", euro = "€", pound = "£",
  yen = "¥", cent = "¢", deg = "°", middot = "·", bull = "•", iexcl = "¡",
  iquest = "¿", ordf = "ª", ordm = "º", sect = "§", para = "¶", times = "×",
  divide = "÷", plusmn = "±", frac12 = "½", frac14 = "¼", frac34 = "¾",
  shy = "", zwj = "", zwnj = "", lrm = "", rlm = "", thinsp = " ", ensp = " ",
  emsp = " ", prime = "′", Prime = "″", dagger = "†", Dagger = "‡",
  aacute = "á", eacute = "é", iacute = "í", oacute = "ó", uacute = "ú",
  Aacute = "Á", Eacute = "É", Iacute = "Í", Oacute = "Ó", Uacute = "Ú",
  agrave = "à", egrave = "è", igrave = "ì", ograve = "ò", ugrave = "ù",
  Agrave = "À", Egrave = "È", Igrave = "Ì", Ograve = "Ò", Ugrave = "Ù",
  acirc = "â", ecirc = "ê", icirc = "î", ocirc = "ô", ucirc = "û",
  Acirc = "Â", Ecirc = "Ê", Icirc = "Î", Ocirc = "Ô", Ucirc = "Û",
  auml = "ä", euml = "ë", iuml = "ï", ouml = "ö", uuml = "ü", yuml = "ÿ",
  Auml = "Ä", Euml = "Ë", Iuml = "Ï", Ouml = "Ö", Uuml = "Ü",
  atilde = "ã", otilde = "õ", ntilde = "ñ", Atilde = "Ã", Otilde = "Õ", Ntilde = "Ñ",
  ccedil = "ç", Ccedil = "Ç", aring = "å", Aring = "Å", aelig = "æ", AElig = "Æ",
  oslash = "ø", Oslash = "Ø", szlig = "ß", eth = "ð", thorn = "þ", oelig = "œ",
  OElig = "Œ", scaron = "š", Scaron = "Š", zcaron = "ž", Zcaron = "Ž",
}

-- A code point as UTF-8, or nothing for one that is not a character.
local function char(n)
  if not n or n == 0 or n > 0x10FFFF or (n >= 0xD800 and n <= 0xDFFF) then return "" end

  return utf8.char(n)
end

local function decode_entities(s)
  return (s:gsub("&(#?)([%w]+);", function(hash, name)
    if hash == "#" then
      local n = name:match("^[xX](%x+)$")

      n = n and tonumber(n, 16) or tonumber(name:match("^%d+$") or "")

      if not n or n > 0x10FFFF then return "" end

      return char(n)
    end

    return ENTITIES[name]
  end))
end
feeds.decode_entities = decode_entities

local BLOCK = { p = true, br = true, div = true, li = true, h1 = true, h2 = true,
                h3 = true, h4 = true, h5 = true, h6 = true, tr = true, blockquote = true,
                figure = true, figcaption = true, ul = true, ol = true, hr = true }

-- HTML as plain text: scripts, styles and comments gone, tags gone, blocks
-- a space, entities decoded, white space run together.
local function plain(html)
  if not html or html == "" then return "" end

  local s = html:gsub("<!%-%-.-%-%->", " ")
               :gsub("<[sS][cC][rR][iI][pP][tT].-</[sS][cC][rR][iI][pP][tT]%s*>", " ")
               :gsub("<[sS][tT][yY][lL][eE].-</[sS][tT][yY][lL][eE]%s*>", " ")
               :gsub("<!%[CDATA%[(.-)%]%]>", "%1")
               :gsub("<(/?)(%a%w*)[^>]*>", function(_, tag)
                  return BLOCK[tag:lower()] and " " or ""
                end)

  s = decode_entities(s):gsub("\194\160", " ")

  return (s:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end
feeds.plain = plain

-- `s` cut to `n` characters at most, never inside one; invalid UTF-8
-- bytes are dropped first, so what is kept is text.
local function cut(s, n)
  if type(s) ~= "string" then return nil end

  if not utf8.len(s) then
    -- Keep what is valid, byte by byte where it is not.
    local out, i = {}, 1

    while i <= #s do
      local ok, nxt = pcall(utf8.offset, s, 2, i)
      local piece = ok and nxt and s:sub(i, nxt - 1)

      if piece and utf8.len(piece) then
        out[#out + 1] = piece
        i = nxt
      else
        i = i + 1
      end
    end

    s = table.concat(out)
  end

  if #s <= n then return s end

  local stop = utf8.offset(s, n + 1)

  if stop and stop <= #s then return s:sub(1, stop - 1) end

  return s
end
feeds.cut = cut

local function text_field(s, n)
  if type(s) ~= "string" then return nil end

  s = plain(s)

  if s == "" then return nil end

  return cut(s, n)
end

local function trim(s)
  if type(s) ~= "string" then return nil end

  s = s:gsub("^%s+", ""):gsub("%s+$", "")

  return s ~= "" and s or nil
end

--------------------------------------------------------------------------
-- Addresses.
--------------------------------------------------------------------------

local function split_url(u)
  local scheme, rest = u:match("^(%a[%w+.%-]*):(.*)$")
  local authority, path, query, fragment

  rest = rest or u

  local f = rest:find("#", 1, true)

  if f then fragment, rest = rest:sub(f + 1), rest:sub(1, f - 1) end

  local q = rest:find("?", 1, true)

  if q then query, rest = rest:sub(q + 1), rest:sub(1, q - 1) end

  if rest:sub(1, 2) == "//" then
    local slash = rest:find("/", 3, true)

    authority = rest:sub(3, (slash or 0) - 1)
    path = slash and rest:sub(slash) or ""
  else
    path = rest
  end

  return { scheme = scheme and scheme:lower(), authority = authority, path = path,
           query = query, fragment = fragment }
end

local function remove_dots(path)
  local out = {}
  local absolute = path:sub(1, 1) == "/"
  local trailing = path:match("/%.?%.?$") ~= nil or path == "." or path == ".."
  local parts = {}

  for seg in path:gmatch("[^/]+") do parts[#parts + 1] = seg end

  for _, seg in ipairs(parts) do
    if seg == ".." then
      if #out > 0 then out[#out] = nil end
    elseif seg ~= "." then
      out[#out + 1] = seg
    end
  end

  local s = table.concat(out, "/")

  if absolute then s = "/" .. s end
  if trailing and s:sub(-1) ~= "/" then s = s .. "/" end

  return s
end

local function join_url(p)
  local s = ""

  if p.scheme then s = p.scheme .. ":" end
  if p.authority then s = s .. "//" .. p.authority end

  s = s .. p.path

  if p.query then s = s .. "?" .. p.query end
  if p.fragment then s = s .. "#" .. p.fragment end

  return s
end

--
-- `ref` against `base`, RFC 3986 section 5.2: a page's `/feed.xml`, a
-- feed's `../pictures/a.jpg`, `//cdn.example.com/x`. Nil for what is not
-- text; `ref` itself when there is no base to read it against.
--
function feeds.resolve(base, ref)
  ref = trim(ref)

  if not ref then return nil end

  ref = ref:gsub("[\r\n\t]", "")

  local r = split_url(ref)

  if r.scheme then
    r.path = remove_dots(r.path)
    return join_url(r)
  end

  if not base then return ref end

  local b = split_url(base)
  local t = { scheme = b.scheme, fragment = r.fragment }

  if r.authority then
    t.authority, t.path, t.query = r.authority, remove_dots(r.path), r.query
  else
    t.authority = b.authority

    if r.path == "" then
      t.path, t.query = b.path, r.query or b.query
    else
      if r.path:sub(1, 1) == "/" then
        t.path = remove_dots(r.path)
      else
        local merged

        if b.authority and b.path == "" then
          merged = "/" .. r.path
        else
          merged = (b.path:match("^(.*/)") or "") .. r.path
        end

        t.path = remove_dots(merged)
      end

      t.query = r.query
    end
  end

  return join_url(t)
end

-- An absolute http or https address, cut to `n`, or nil.
local function web_address(base, ref, n)
  local u = feeds.resolve(base, ref)

  if not u then return nil end

  local scheme = u:match("^(%a[%w+.%-]*):")

  if not scheme or (scheme:lower() ~= "http" and scheme:lower() ~= "https") then return nil end
  if #u > (n or LIMITS.link) then return nil end

  return u
end
feeds.web_address = web_address

--------------------------------------------------------------------------
-- Dates: RFC 822 (RSS) and RFC 3339 (Atom, JSON Feed, Dublin Core).
--------------------------------------------------------------------------

-- Days from 1970-01-01 to a civil date (Howard Hinnant's algorithm).
local function days_from_civil(y, m, d)
  y = m <= 2 and y - 1 or y

  local era = (y >= 0 and y or y - 399) // 400
  local yoe = y - era * 400
  local doy = (153 * (m + (m > 2 and -3 or 9)) + 2) // 5 + d - 1
  local doe = yoe * 365 + yoe // 4 - yoe // 100 + doy

  return era * 146097 + doe - 719468
end

local function epoch(y, mo, d, h, mi, s, offset)
  if not (y and mo and d) then return nil end
  if mo < 1 or mo > 12 or d < 1 or d > 31 then return nil end

  h, mi, s = h or 0, mi or 0, s or 0

  if h > 24 or mi > 59 or s > 60 then return nil end

  return days_from_civil(y, mo, d) * 86400 + h * 3600 + mi * 60 + s - (offset or 0)
end

local MONTHS = { jan = 1, feb = 2, mar = 3, apr = 4, may = 5, jun = 6, jul = 7, aug = 8,
                 sep = 9, oct = 10, nov = 11, dec = 12,
                 -- Spanish, which some feeds here write.
                 ene = 1, abr = 4, ago = 8, set = 9, dic = 12 }

local ZONES = { ut = 0, utc = 0, gmt = 0, z = 0, est = -5, edt = -4, cst = -6, cdt = -5,
                mst = -7, mdt = -6, pst = -8, pdt = -7, cet = 1, cest = 2, bst = 1,
                art = -3, uyt = -3, brt = -3 }

local function zone_offset(z)
  if not z or z == "" then return 0 end

  local sign, hh, mm = z:match("^([+-])(%d%d):?(%d%d)$")

  if sign then
    local o = tonumber(hh) * 3600 + tonumber(mm) * 60

    return sign == "-" and -o or o
  end

  local named = ZONES[z:lower()]

  if named then return named * 3600 end

  return 0
end

local function rfc822(t)
  -- [Day,] DD Mon YYYY HH:MM[:SS] [zone]
  local s = t:gsub("^%a+,?%s*", "")
  local d, mon, y, rest = s:match("^(%d%d?)[%s%-]+(%a+)[%s%-]+(%d%d%d?%d?)%s*(.*)$")

  if not d then return nil end

  local mo = MONTHS[mon:sub(1, 3):lower()]

  if not mo then return nil end

  y = tonumber(y)

  if y < 100 then y = y + (y < 50 and 2000 or 1900) end

  local h, mi, sec, zone = rest:match("^(%d%d?):(%d%d):?(%d?%d?)%s*(%S*)")

  if not h then
    h, mi, sec, zone = 0, 0, 0, rest:match("^(%S*)")
  end

  return epoch(y, mo, tonumber(d), tonumber(h), tonumber(mi), tonumber(sec) or 0,
               zone_offset(zone))
end

local function rfc3339(t)
  local y, mo, d, rest = t:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)(.*)$")

  if not y then return nil end

  local h, mi, sec, frac, zone = rest:match("^[Tt%s](%d%d):(%d%d):?(%d?%d?)([%.,]?%d*)%s*(.*)$")

  if not h then
    if rest:match("^%s*$") then
      return epoch(tonumber(y), tonumber(mo), tonumber(d))
    end

    return nil
  end

  return epoch(tonumber(y), tonumber(mo), tonumber(d), tonumber(h), tonumber(mi),
               tonumber(sec) or 0, zone_offset(zone))
end

--
-- A feed's date as seconds since 1970, UTC: RFC 822 (`Sun, 06 Dec 2026
-- 09:12:00 -0300`, the zone a number, a name or none) or RFC 3339
-- (`2026-12-06T14:11:59-05:00`, `Z`, a fraction, or a date alone). Nil
-- for anything else.
--
function feeds.date(text)
  text = trim(type(text) == "string" and text or nil)

  if not text then return nil end

  return rfc3339(text) or rfc822(text)
end

--------------------------------------------------------------------------
-- XML into a tree. Feeds are small, at most `MAX_BYTES`, and a tree makes
-- the mapping onto fields plain to read.
--------------------------------------------------------------------------

-- The XML encodings expat reads itself; anything else is converted here.
local NATIVE = { ["utf-8"] = true, ["utf8"] = true, ["iso-8859-1"] = true,
                 ["us-ascii"] = true, ["utf-16"] = true, ["latin1"] = true }

local CP1252 = {
  [0x80] = 0x20AC, [0x82] = 0x201A, [0x83] = 0x0192, [0x84] = 0x201E, [0x85] = 0x2026,
  [0x86] = 0x2020, [0x87] = 0x2021, [0x88] = 0x02C6, [0x89] = 0x2030, [0x8A] = 0x0160,
  [0x8B] = 0x2039, [0x8C] = 0x0152, [0x8E] = 0x017D, [0x91] = 0x2018, [0x92] = 0x2019,
  [0x93] = 0x201C, [0x94] = 0x201D, [0x95] = 0x2022, [0x96] = 0x2013, [0x97] = 0x2014,
  [0x98] = 0x02DC, [0x99] = 0x2122, [0x9A] = 0x0161, [0x9B] = 0x203A, [0x9C] = 0x0153,
  [0x9E] = 0x017E, [0x9F] = 0x0178,
}

-- A feed in windows-1252 or ISO-8859-15, which expat does not read, made
-- UTF-8 and its declaration said so.
local function to_utf8(bytes)
  local decl = bytes:match("^%s*<%?xml[^>]-%?>")
  local enc = decl and decl:match("encoding%s*=%s*[\"']([^\"']+)[\"']")

  if not enc or NATIVE[enc:lower()] then return bytes end

  enc = enc:lower()

  if enc ~= "windows-1252" and enc ~= "cp1252" and enc ~= "iso-8859-15" then
    return bytes      -- expat says what it cannot read
  end

  local body = bytes:sub(#decl + 1):gsub("[\128-\255]", function(c)
    local b = c:byte()

    return utf8.char(CP1252[b] or b)
  end)

  return decl:gsub("encoding%s*=%s*[\"'][^\"']+[\"']", 'encoding="UTF-8"') .. body
end

-- The prefixes a document declared, for the control: its own spelling.
local function declared_prefixes(bytes)
  local ns, seen = {}, 0

  for prefix, uri in bytes:gmatch("xmlns:([%w_%-%.]+)%s*=%s*[\"']([^\"']*)[\"']") do
    if not ns[uri] and seen < 60 then
      ns[uri], seen = prefix, seen + 1
    end
  end

  -- A default namespace is read as the vocabulary's usual name, as a
  -- reader by prefix reads `<feed>`.
  for uri in bytes:gmatch("xmlns%s*=%s*[\"']([^\"']*)[\"']") do
    if not ns[uri] and NS[uri] then ns[uri] = NS[uri] end
  end

  return ns
end

local function tree(bytes)
  local root = { name = "#document", kids = {}, text = {} }
  local stack, top, nodes = { root }, root, 0

  local ok, why = xml().parse(bytes, {
    ns = feeds.PREFIX_NAMES and declared_prefixes(bytes) or NS,
    open = function(name, attrs)
      nodes = nodes + 1

      if nodes > MAX_NODES then error("more than " .. MAX_NODES .. " elements", 0) end

      local n = { name = name, attrs = attrs, kids = {}, text = {}, parent = top }

      top.kids[#top.kids + 1] = n
      top.text[#top.text + 1] = n      -- where it fell among the text
      stack[#stack + 1] = n
      top = n
    end,
    text = function(s)
      top.text[#top.text + 1] = s
    end,
    close = function()
      stack[#stack] = nil
      top = stack[#stack]
    end,
  })

  if not ok then return nil, why end

  return root.kids[1]
end

-- An element's own text, its children's left out.
local function own(n)
  if not n then return nil end

  local out = {}

  for _, piece in ipairs(n.text) do
    if type(piece) == "string" then out[#out + 1] = piece end
  end

  return table.concat(out)
end

local function child(n, name)
  if not n then return nil end

  for _, k in ipairs(n.kids) do
    if k.name == name then return k end
  end
end

local function children(n, name)
  local out = {}

  for _, k in ipairs(n and n.kids or {}) do
    if k.name == name then out[#out + 1] = k end
  end

  return out
end

local function text_of(n, name)
  return own(child(n, name))
end

-- XHTML content as HTML again: Atom's `type="xhtml"`, a `div` of markup.
local function escape_text(s)
  return (s:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
end

local function escape_attr(s)
  return (escape_text(s):gsub('"', "&quot;"))
end

local function serialise(n, out)
  for _, piece in ipairs(n.text) do
    if type(piece) == "string" then
      out[#out + 1] = escape_text(piece)
    else
      local tag = piece.name:gsub("^xhtml:", ""):gsub("^{[^}]*}", "")

      out[#out + 1] = "<" .. tag

      local names = {}

      for k in pairs(piece.attrs or {}) do names[#names + 1] = k end

      table.sort(names)

      for _, k in ipairs(names) do
        out[#out + 1] = (' %s="%s"'):format(k:gsub("^{[^}]*}", ""), escape_attr(piece.attrs[k]))
      end

      out[#out + 1] = ">"
      serialise(piece, out)
      out[#out + 1] = "</" .. tag .. ">"
    end
  end
end

-- Atom's text constructs (`title`, `summary`, `content`) as HTML.
local function atom_html(n)
  if not n then return nil end

  local kind = (n.attrs and n.attrs.type or "text"):lower()

  if kind == "xhtml" then
    local div = n.kids[1]
    local out = {}

    serialise(div or n, out)
    return table.concat(out)
  elseif kind == "html" or kind == "text/html" then
    return own(n)
  end

  return escape_text(own(n))
end

--------------------------------------------------------------------------
-- Pictures.
--------------------------------------------------------------------------

local function is_image_type(t)
  return type(t) == "string" and t:lower():match("^image/") ~= nil
end

local function looks_like_picture(u)
  local path = (u or ""):lower():gsub("[?#].*$", "")

  return path:match("%.jpe?g$") or path:match("%.png$") or path:match("%.gif$")
         or path:match("%.webp$")
end

-- The first `<img src>` in some HTML, its address absolute.
local function first_img(html, base)
  if type(html) ~= "string" then return nil end

  for tag in html:gmatch("<[iI][mM][gG]%s[^>]*>") do
    local src = tag:match('%ssrc%s*=%s*"([^"]+)"') or tag:match("%ssrc%s*=%s*'([^']+)'")
    local w = tonumber(tag:match('width%s*=%s*"?(%d+)'))
    local h = tonumber(tag:match('height%s*=%s*"?(%d+)'))

    -- A tracker's 1-by-1 is not a picture.
    if src and not (w and w <= 2) and not (h and h <= 2) then
      local u = web_address(base, decode_entities(src), LIMITS.picture)

      if u then return u end
    end
  end
end

-- An item's picture: Media RSS (the widest), an image enclosure, Google's
-- sitemap image, iTunes' image, then the first picture in its HTML.
local function item_picture(n, base, html)
  local best, best_w = nil, -1

  local function consider(m)
    local url = m.attrs and m.attrs.url
    local medium = m.attrs and m.attrs.medium
    local t = m.attrs and m.attrs.type

    if url and (medium == "image" or is_image_type(t) or (not medium and not t
                and looks_like_picture(url))) then
      local w = tonumber(m.attrs.width or "") or 0

      if w > best_w then
        local u = web_address(base, url, LIMITS.picture)

        if u then best, best_w = u, w end
      end
    end
  end

  for _, m in ipairs(children(n, "media:content")) do consider(m) end

  for _, g in ipairs(children(n, "media:group")) do
    for _, m in ipairs(children(g, "media:content")) do consider(m) end
  end

  if best then return best end

  for _, t in ipairs(children(n, "media:thumbnail")) do
    local u = t.attrs and web_address(base, t.attrs.url, LIMITS.picture)

    if u then return u end
  end

  for _, e in ipairs(children(n, "enclosure")) do
    if e.attrs and (is_image_type(e.attrs.type) or (not e.attrs.type and looks_like_picture(e.attrs.url))) then
      local u = web_address(base, e.attrs.url, LIMITS.picture)

      if u then return u end
    end
  end

  -- Atom's enclosure link.
  for _, l in ipairs(children(n, "atom:link")) do
    if l.attrs and l.attrs.rel == "enclosure" and is_image_type(l.attrs.type) then
      local u = web_address(base, l.attrs.href, LIMITS.picture)

      if u then return u end
    end
  end

  local img = child(n, "image:image")
  local loc = img and trim(text_of(img, "image:loc"))

  if loc then
    local u = web_address(base, loc, LIMITS.picture)

    if u then return u end
  end

  local it = child(n, "itunes:image")

  if it and it.attrs and it.attrs.href then
    local u = web_address(base, it.attrs.href, LIMITS.picture)

    if u then return u end
  end

  -- Content first, then the summary; either may be missing.
  for i = 1, 2 do
    local u = first_img(html[i], base)

    if u then return u end
  end
end

--------------------------------------------------------------------------
-- Items held to their fields.
--------------------------------------------------------------------------

local function categories_of(list)
  local out, seen = {}, {}

  for _, c in ipairs(list) do
    local t = text_field(c, LIMITS.category)

    if t and not seen[t:lower()] and #out < LIMITS.categories then
      out[#out + 1], seen[t:lower()] = t, true
    end
  end

  return out
end

-- What every format hands over, made an item: plain text where text, HTML
-- kept as HTML, lengths held, a summary made from the content when the
-- feed gave none.
local function finish(raw, base)
  local item = {}

  item.link = raw.link and web_address(base, raw.link, LIMITS.link)
  item.guid = raw.guid and cut(trim(raw.guid), LIMITS.guid)
  item.title = text_field(raw.title, LIMITS.title)
  item.author = text_field(raw.author, LIMITS.author)
  item.date = raw.date and feeds.date(raw.date)
  item.categories = categories_of(raw.categories or {})

  local summary_html, content_html = trim(raw.summary), trim(raw.content)

  -- A description that is the whole article is content too.
  if not content_html and summary_html and #summary_html > 3000 then
    content_html = summary_html
  end

  item.content = content_html and cut(content_html, LIMITS.content)
  item.summary = text_field(summary_html or content_html, LIMITS.summary)

  if item.summary and item.title and item.summary == item.title then item.summary = nil end

  item.picture = raw.picture or nil

  if not item.title and not item.summary and not item.link then return nil end

  return item
end

--------------------------------------------------------------------------
-- The four formats.
--------------------------------------------------------------------------

local function rss_channel(ch, address, format)
  local channel = { format = format, address = address }

  channel.title = text_field(text_of(ch, "title") or text_of(ch, "rss1:title")
                             or text_of(ch, "dc:title"), LIMITS.title)
  channel.description = text_field(text_of(ch, "description") or text_of(ch, "rss1:description"),
                                   LIMITS.description)

  local home = trim(text_of(ch, "link") or text_of(ch, "rss1:link"))

  channel.home = home and web_address(address, home, LIMITS.home)
  channel.language = cut(trim(text_of(ch, "language") or text_of(ch, "dc:language")),
                         LIMITS.language)

  local img = child(ch, "image")
  local mark = img and trim(text_of(img, "url"))

  if not mark then
    local it = child(ch, "itunes:image")

    mark = it and it.attrs and it.attrs.href
  end

  channel.mark = mark and web_address(address, mark, LIMITS.mark)

  local ttl = tonumber(trim(text_of(ch, "ttl")) or "")

  if ttl and ttl > 0 then channel.ttl = math.floor(ttl * 60) end

  -- The Syndication module: `hourly` and a frequency.
  local period = trim(text_of(ch, "sy:updatePeriod"))

  if period and not channel.ttl then
    local seconds = ({ hourly = 3600, daily = 86400, weekly = 604800, monthly = 2592000,
                       yearly = 31536000 })[period:lower()]
    local freq = tonumber(trim(text_of(ch, "sy:updateFrequency")) or "") or 1

    if seconds and freq >= 1 then channel.ttl = math.floor(seconds / freq) end
  end

  for _, l in ipairs(children(ch, "atom:link")) do
    if l.attrs and l.attrs.rel == "self" then
      channel.self = web_address(address, l.attrs.href, LIMITS.link)
    end
  end

  return channel
end

local function rss_item(n, base)
  local raw = { categories = {} }
  local p = function(name) return text_of(n, name) end

  raw.title = p("title") or p("rss1:title") or p("dc:title") or p("rss090:title")
  raw.link = trim(p("link") or p("rss1:link") or p("rss090:link"))

  if not raw.link then
    for _, l in ipairs(children(n, "atom:link")) do
      if l.attrs and (l.attrs.rel == nil or l.attrs.rel == "alternate") then raw.link = l.attrs.href end
    end
  end

  local g = child(n, "guid")

  raw.guid = g and own(g)

  if g and not raw.link and (not g.attrs or g.attrs.isPermaLink ~= "false") then
    raw.link = trim(own(g))
  end

  -- RDF names each item by its address.
  if not raw.guid and n.attrs and n.attrs["rdf:about"] then raw.guid = n.attrs["rdf:about"] end

  raw.summary = p("description") or p("rss1:description") or p("dc:description")
  raw.content = p("content:encoded")
  raw.date = p("pubDate") or p("dc:date") or p("dcterms:issued") or p("dcterms:created")
             or p("atom:published") or p("atom:updated")
  raw.author = p("dc:creator") or p("itunes:author")

  if not raw.author then
    -- RSS's `author` is an address with a name in brackets, or only a name.
    local a = trim(p("author"))

    raw.author = a and (a:match("%((.-)%)") or (not a:find("@", 1, true) and a) or nil)
  end

  for _, c in ipairs(children(n, "category")) do raw.categories[#raw.categories + 1] = own(c) end
  for _, c in ipairs(children(n, "dc:subject")) do raw.categories[#raw.categories + 1] = own(c) end

  local link = raw.link and web_address(base, raw.link, LIMITS.link)

  raw.picture = item_picture(n, link or base, { raw.content, raw.summary })

  return finish(raw, base)
end

local function read_rss(root, address)
  local ch = child(root, "channel")

  if not ch then return nil, "an RSS feed with no channel" end

  local channel = rss_channel(ch, address, "rss")
  local items = {}

  for _, n in ipairs(ch.kids) do
    if n.name == "item" and #items < feeds.MAX_ITEMS then
      items[#items + 1] = rss_item(n, channel.home or address)
    end
  end

  -- RSS 0.9x sometimes puts its items beside the channel.
  for _, n in ipairs(children(root, "item")) do
    if #items < feeds.MAX_ITEMS then items[#items + 1] = rss_item(n, channel.home or address) end
  end

  return channel, items
end

local function read_rdf(root, address)
  local ch = child(root, "rss1:channel") or child(root, "rss090:channel")

  if not ch then return nil, "an RDF feed with no channel" end

  local channel = rss_channel(ch, address, "rdf")
  local img = child(root, "rss1:image")
  local mark = img and trim(text_of(img, "rss1:url"))

  channel.mark = channel.mark or (mark and web_address(address, mark, LIMITS.mark))

  local items = {}

  for _, n in ipairs(root.kids) do
    if (n.name == "rss1:item" or n.name == "rss090:item") and #items < feeds.MAX_ITEMS then
      items[#items + 1] = rss_item(n, channel.home or address)
    end
  end

  return channel, items
end

local function atom_link(n, base, rel)
  for _, l in ipairs(children(n, "atom:link")) do
    local r = l.attrs and (l.attrs.rel or "alternate")

    if r == rel and l.attrs.href then
      return web_address(base, l.attrs.href, LIMITS.link), l
    end
  end
end

local function read_atom(root, address)
  local base = root.attrs and root.attrs["xml:base"] and feeds.resolve(address, root.attrs["xml:base"])
               or address
  local channel = { format = "atom", address = address }

  channel.title = text_field(atom_html(child(root, "atom:title")), LIMITS.title)
  channel.description = text_field(atom_html(child(root, "atom:subtitle")), LIMITS.description)
  channel.home = atom_link(root, base, "alternate")
  channel.self = atom_link(root, base, "self")
  channel.language = cut(trim(root.attrs and root.attrs["xml:lang"]), LIMITS.language)

  local mark = trim(text_of(root, "atom:icon")) or trim(text_of(root, "atom:logo"))

  channel.mark = mark and web_address(base, mark, LIMITS.mark)

  local feed_author = child(root, "atom:author")
  local items = {}

  for _, e in ipairs(root.kids) do
    if e.name == "atom:entry" and #items < feeds.MAX_ITEMS then
      local eb = e.attrs and e.attrs["xml:base"] and feeds.resolve(base, e.attrs["xml:base"]) or base
      local raw = { categories = {} }

      raw.title = atom_html(child(e, "atom:title"))
      raw.guid = text_of(e, "atom:id")
      raw.link = atom_link(e, eb, "alternate")

      local content = child(e, "atom:content")

      -- Content held elsewhere (`src`) is not content here.
      if content and not (content.attrs and content.attrs.src) then raw.content = atom_html(content) end

      raw.summary = atom_html(child(e, "atom:summary"))
      raw.date = text_of(e, "atom:published") or text_of(e, "atom:updated")

      local author = child(e, "atom:author") or feed_author

      raw.author = author and (text_of(author, "atom:name") or text_of(author, "atom:email"))

      for _, c in ipairs(children(e, "atom:category")) do
        local a = c.attrs or {}

        raw.categories[#raw.categories + 1] = a.label or a.term
      end

      raw.picture = item_picture(e, raw.link or eb, { raw.content, raw.summary })
      items[#items + 1] = finish(raw, eb)
    end
  end

  return channel, items
end

local function str(v) return type(v) == "string" and v or nil end

local function read_json(bytes, address)
  local doc, why = json().decode(bytes)

  if type(doc) ~= "table" then return nil, "not JSON: " .. tostring(why) end

  local version = str(doc.version)

  if not version or not version:find("jsonfeed.org/version/", 1, true) then
    return nil, "JSON, but not a JSON Feed"
  end

  local channel = { format = "json", address = address }

  channel.title = text_field(str(doc.title), LIMITS.title)
  channel.description = text_field(str(doc.description), LIMITS.description)
  channel.home = str(doc.home_page_url) and web_address(address, doc.home_page_url, LIMITS.home)
  channel.self = str(doc.feed_url) and web_address(address, doc.feed_url, LIMITS.link)
  channel.language = cut(trim(str(doc.language)), LIMITS.language)

  local mark = str(doc.icon) or str(doc.favicon)

  channel.mark = mark and web_address(address, mark, LIMITS.mark)

  local function author_of(t)
    if type(t.authors) == "table" and type(t.authors[1]) == "table" then
      return str(t.authors[1].name)
    end

    return type(t.author) == "table" and str(t.author.name) or nil
  end

  local feed_author = author_of(doc)
  local items = {}

  for _, it in ipairs(type(doc.items) == "table" and doc.items or {}) do
    if type(it) == "table" and #items < feeds.MAX_ITEMS then
      local raw = { categories = {} }
      local id = it.id

      if math.type(id) then id = tostring(id) end

      raw.guid = str(id)
      raw.link = str(it.url) or str(it.external_url)
      raw.title = str(it.title) and escape_text(it.title)
      raw.content = str(it.content_html) or (str(it.content_text) and escape_text(it.content_text))
      raw.summary = str(it.summary) and escape_text(it.summary)
      raw.date = str(it.date_published) or str(it.date_modified)
      raw.author = author_of(it) or feed_author

      for _, t in ipairs(type(it.tags) == "table" and it.tags or {}) do
        if type(t) == "string" then raw.categories[#raw.categories + 1] = escape_text(t) end
      end

      local link = raw.link and web_address(address, raw.link, LIMITS.link)
      local pic = str(it.image) or str(it.banner_image)

      raw.picture = (pic and web_address(link or address, pic, LIMITS.picture))
                    or first_img(raw.content, link or address)
      items[#items + 1] = finish(raw, address)
    end
  end

  return channel, items
end

--
-- A feed's bytes, from `address`, as a channel and its items in the
-- feed's order. Nil and why when the bytes are not a feed.
--
function feeds.parse(bytes, address)
  if type(bytes) ~= "string" then return nil, "no bytes" end
  if #bytes > feeds.MAX_BYTES then
    return nil, ("a feed of %d bytes, more than %d"):format(#bytes, feeds.MAX_BYTES)
  end

  -- A byte-order mark, and white space before the first byte that says.
  local body = bytes:gsub("^\239\187\191", "")
  local first = body:match("^%s*(.)")

  if not first then return nil, "an empty reply" end

  local channel, items

  if first == "{" then
    channel, items = read_json(body, address)
  else
    local root, why = tree(to_utf8(body:gsub("^%s+", "")))

    if not root then return nil, "not XML: " .. tostring(why) end

    if root.name == "rss" then
      channel, items = read_rss(root, address)
    elseif root.name == "rdf:RDF" then
      channel, items = read_rdf(root, address)
    elseif root.name == "atom:feed" then
      channel, items = read_atom(root, address)
    else
      return nil, "XML, but not a feed: <" .. root.name .. ">"
    end
  end

  if not channel then return nil, items end

  -- Items that said nothing at all are gone; the order is the feed's.
  local kept = {}

  for i = 1, #items do
    if items[i] then kept[#kept + 1] = items[i] end
  end

  return channel, kept
end

--------------------------------------------------------------------------
-- Discovery: a site's feed from its page.
--------------------------------------------------------------------------

local FEED_TYPES = {
  ["application/rss+xml"] = true, ["application/atom+xml"] = true,
  ["application/feed+json"] = true, ["application/json"] = true,
  ["application/rdf+xml"] = true, ["text/xml"] = true, ["application/xml"] = true,
}

-- The places a site keeps its feed when its page does not say.
feeds.GUESSES = { "/feed", "/rss", "/atom.xml", "/feed.xml", "/rss.xml", "/index.xml",
                  "/feed.json" }

local function attr(tag, name)
  return tag:match("%s" .. name .. '%s*=%s*"([^"]*)"')
         or tag:match("%s" .. name .. "%s*=%s*'([^']*)'")
         or tag:match("%s" .. name .. "%s*=%s*([^%s>\"']+)")
end

--
-- The feeds a page names (`<link rel="alternate" type="application/rss+xml"
-- href=...>`, any order of attributes, its address read against the page's
-- and its `<base href>`), with "page"; or, when it names none, the usual
-- places at the site's root, with "guess".
--
function feeds.discover(html, address)
  local found, seen = {}, {}
  local base = address

  if type(html) == "string" then
    local b = html:match("<[bB][aA][sS][eE]%s[^>]*>")

    if b and attr(b, "href") then base = feeds.resolve(address, decode_entities(attr(b, "href"))) end

    for tag in html:gmatch("<[lL][iI][nN][kK]%s[^>]*>") do
      local rel = (attr(tag, "rel") or ""):lower()
      local kind = (attr(tag, "type") or ""):lower():gsub(";.*$", ""):gsub("%s", "")
      local href = attr(tag, "href")

      if href and FEED_TYPES[kind] and (" " .. rel .. " "):find("%salternate%s") then
        local u = web_address(base, decode_entities(href), LIMITS.link)

        if u and not seen[u] then
          found[#found + 1], seen[u] = u, true
        end
      end
    end
  end

  if #found > 0 then return found, "page" end

  local p = split_url(address or "")

  if not p.scheme or not p.authority then return {}, "guess" end

  for _, g in ipairs(feeds.GUESSES) do
    found[#found + 1] = p.scheme .. "://" .. p.authority .. g
  end

  return found, "guess"
end

--------------------------------------------------------------------------
-- Asking again only for what changed.
--------------------------------------------------------------------------

local function header_value(v)
  v = trim(v)

  if not v or v:find("[%c]") or #v > 512 then return nil end

  return v
end

-- The headers a look sends: what the server said last time, so that it
-- may answer 304 and nothing else.
function feeds.request(channel)
  local h = {}

  if channel then
    h["If-None-Match"] = header_value(channel.etag)
    h["If-Modified-Since"] = header_value(channel.modified)
  end

  return h
end

-- A reply's head as a table of lower-case names, the last of each.
local function head_fields(head)
  local out = {}

  for line in (head or ""):gmatch("[^\r\n]+") do
    local k, v = line:match("^([%w%-]+)%s*:%s*(.-)%s*$")

    if k then out[k:lower()] = v end
  end

  return out
end
feeds.head_fields = head_fields

-- The keys an item can be known by, in the order they are trusted.
local function keys_of(item)
  local k = {}

  if item.guid then k[#k + 1] = "g\0" .. item.guid end
  if item.link then k[#k + 1] = "l\0" .. item.link end
  if item.title then k[#k + 1] = "t\0" .. item.title .. "\0" .. tostring(item.date or "") end

  return k
end

local SAME = { "title", "summary", "content", "link", "picture", "author", "date" }

--
-- A reply taken in: `reply` is `{ status, head, body, now }`, `now` the
-- time in seconds since 1970. The channel learns the server's ETag,
-- Last-Modified and Cache-Control and its own name and home; `items`, the
-- stored list, gains what is new and is changed where an item changed,
-- newest first after. A 304 changes nothing. What came back is the new
-- items and the changed ones; nil and why when the body was not a feed.
--
-- An item is the same item as one stored when their guids agree, else
-- their links, else their titles and dates: the order a feed's identity is
-- trusted in, since a guid is the publisher's promise and a link is only
-- usually stable.
--
function feeds.merge(channel, items, reply)
  local now = math.tointeger(reply.now) or 0
  local fields = head_fields(reply.head)

  channel.last = now

  if fields["cache-control"] then
    local age = tonumber(fields["cache-control"]:match("max%-age%s*=%s*(%d+)") or "")

    channel.max_age = age
  else
    channel.max_age = nil
  end

  if reply.status == 304 then
    channel.failures = 0
    return {}, {}
  end

  if reply.status ~= 200 then
    return nil, "the server answered " .. tostring(reply.status)
  end

  local parsed, fresh = feeds.parse(reply.body, channel.address)

  if not parsed then return nil, fresh end

  channel.etag = header_value(fields["etag"])
  channel.modified = header_value(fields["last-modified"])
  channel.failures = 0
  channel.format = parsed.format
  channel.ttl = parsed.ttl

  for _, k in ipairs({ "title", "home", "description", "mark", "language" }) do
    if parsed[k] then channel[k] = parsed[k] end
  end

  local by = {}

  for _, old in ipairs(items) do
    for _, k in ipairs(keys_of(old)) do by[k] = by[k] or old end
  end

  local new, changed = {}, {}

  for _, it in ipairs(fresh) do
    local old

    for _, k in ipairs(keys_of(it)) do
      old = by[k]
      if old then break end
    end

    if old then
      local differs = false

      for _, f in ipairs(SAME) do
        if it[f] ~= nil and it[f] ~= old[f] then
          old[f], differs = it[f], true
        end
      end

      if differs then changed[#changed + 1] = old end
    else
      it.seen = now
      items[#items + 1] = it
      new[#new + 1] = it

      for _, k in ipairs(keys_of(it)) do by[k] = by[k] or it end
    end
  end

  table.sort(items, function(a, b)
    local da, db = a.date or a.seen or 0, b.date or b.seen or 0

    if da ~= db then return da > db end

    return (a.title or "") < (b.title or "")
  end)

  return new, changed
end

--
-- When to look again, in seconds from the last look: the half hour
-- Settings say (or the channel's own `interval`), longer when the feed's
-- `<ttl>` or its server's `max-age` asks it, never sooner than fifteen
-- minutes; and doubling with each failure in a row, up to a day.
--
function feeds.next_look(channel)
  local s = math.max(feeds.LOOK_MIN, math.tointeger(channel.interval) or feeds.LOOK_DEFAULT,
                     math.tointeger(channel.ttl) or 0, math.tointeger(channel.max_age) or 0)
  local failures = math.tointeger(channel.failures) or 0

  if failures > 0 then
    s = s * (1 << math.min(failures, 20))
  end

  return math.min(s, feeds.LOOK_MAX)
end

--------------------------------------------------------------------------
-- OPML: the list of channels every feed reader reads.
--------------------------------------------------------------------------

--
-- An OPML file's channels, 1.0 or 2.0: each outline with an `xmlUrl`, its
-- section the `category` (its first part), or else the folder outline it
-- sits in. `{ address, title, home, section, language, id, muted, less }`.
--
function feeds.opml_read(bytes)
  if type(bytes) ~= "string" then return nil, "no bytes" end

  local root, why = tree(to_utf8((bytes:gsub("^\239\187\191", ""):gsub("^%s+", ""))))

  if not root then return nil, "not XML: " .. tostring(why) end
  if root.name ~= "opml" then return nil, "XML, but not OPML: <" .. root.name .. ">" end

  local out, seen = {}, {}

  local function walk(n, folder)
    for _, o in ipairs(n.kids) do
      if o.name == "outline" then
        local a = o.attrs or {}
        local address = a.xmlUrl and web_address(nil, a.xmlUrl, LIMITS.link)

        if address then
          if not seen[address] and #out < 10000 then
            local section = trim(a.category)

            section = section and section:gsub("^/", ""):match("^([^,/]+)") or folder

            out[#out + 1] = {
              address = address,
              title = cut(trim(a.title or a.text), LIMITS.title),
              home = a.htmlUrl and web_address(nil, a.htmlUrl, LIMITS.home),
              section = section and cut(trim(section), 60),
              language = cut(trim(a.language), LIMITS.language),
              id = a.id and a.id:match("^[%w%-_]+$") and #a.id <= 40 and a.id or nil,
              muted = a.muted == "true" or nil,
              less = math.tointeger(tonumber(a.less or "")) or nil,
            }
            seen[address] = true
          end
        else
          walk(o, trim(a.text or a.title) or folder)
        end
      end
    end
  end

  walk(child(root, "body") or root, nil)
  return out
end

--
-- Channels as an OPML 2.0 file, one outline each, the section in
-- `category`, and News's own `id`, `muted` and `less` beside it (any
-- reader ignores what it does not know).
--
function feeds.opml_write(channels, title)
  local out = { '<?xml version="1.0" encoding="UTF-8"?>\n<opml version="2.0">\n<head>\n',
                "  <title>", escape_text(title or "News"), "</title>\n</head>\n<body>\n" }

  for _, c in ipairs(channels or {}) do
    if type(c) == "table" and type(c.address) == "string" then
      local attrs = { ('type="rss" text="%s"'):format(escape_attr(c.title or c.address)) }

      attrs[#attrs + 1] = ('title="%s"'):format(escape_attr(c.title or c.address))
      attrs[#attrs + 1] = ('xmlUrl="%s"'):format(escape_attr(c.address))

      if c.home then attrs[#attrs + 1] = ('htmlUrl="%s"'):format(escape_attr(c.home)) end
      if c.section then attrs[#attrs + 1] = ('category="%s"'):format(escape_attr(c.section)) end
      if c.language then attrs[#attrs + 1] = ('language="%s"'):format(escape_attr(c.language)) end
      if c.id then attrs[#attrs + 1] = ('id="%s"'):format(escape_attr(c.id)) end
      if c.muted then attrs[#attrs + 1] = 'muted="true"' end
      if c.less and c.less ~= 0 then attrs[#attrs + 1] = ('less="%d"'):format(c.less) end

      out[#out + 1] = "  <outline " .. table.concat(attrs, " ") .. "/>\n"
    end
  end

  out[#out + 1] = "</body>\n</opml>\n"
  return table.concat(out)
end

return feeds
