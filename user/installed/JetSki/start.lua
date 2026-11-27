-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- A private window's start page, one of JetSki's files (`jetski.lua`,
-- *JetSki's files*; `docs/private.md` P2, drawn in `docs/private.html`): a
-- function of `J`, giving back the page as an address - `START.address()` -
-- and whether an address is it, `START.is(address)`.
--
-- **What it says** is the mockup's three columns: what a private window
-- does not keep, what it keeps if you choose, and - the honest one - what
-- it does not hide. The favorites beneath, as links.
--
-- **Made here, and opened as a `data:` address**, not a file: nothing is
-- written for it, and no file another program could change stands between
-- a person and the page that tells them what this window does. The mask is
-- Lucide's `venetian-mask` (ISC, `assets/icons/lucide/`), the line icon the
-- strip draws as well.

return function(J)
  local START = {}

  local MASK = '<svg viewBox="0 0 24 24" width="54" height="54" fill="none" '
    .. 'stroke="#5a4a94" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">'
    .. '<path d="M18 11c-1.5 0-2.5.5-3 2"/>'
    .. '<path d="M4 6a2 2 0 0 0-2 2v4a5 5 0 0 0 5 5 8 8 0 0 1 5 2 8 8 0 0 1 5-2 5 5 0 0 0 5-5V8'
    .. 'a2 2 0 0 0-2-2h-3a8 8 0 0 0-5 2 8 8 0 0 0-5-2z"/>'
    .. '<path d="M6 11c1.5 0 2.5.5 3 2"/></svg>'

  local function escaped(text)
    return (tostring(text):gsub("[&<>\"]", { ["&"] = "&amp;", ["<"] = "&lt;",
                                             [">"] = "&gt;", ['"'] = "&quot;" }))
  end

  local function column(class, heading, rows)
    local out = { ('<div class="col %s"><b>%s</b>'):format(class, heading) }
    for _, r in ipairs(rows) do out[#out + 1] = "<div>" .. r .. "</div>" end
    out[#out + 1] = "</div>"
    return table.concat(out)
  end

  -- The favorites, the first eight in the folder's order, as links.
  local function favorites()
    local lib = J.FAV.lib
    local links = {}
    for _, e in ipairs(lib.read() or {}) do
      if e.address and #links < 8 then
        local host = e.address:match("^%a[%w+.%-]*://([^/?#]+)") or e.address
        local name = (e.name or host):gsub("%.favorite$", "")
        links[#links + 1] = ('<a class="fav" href="%s"><i>%s</i>%s</a>')
          :format(escaped(e.address), escaped(name:sub(1, 1):upper()), escaped(name))
      end
    end
    if #links == 0 then return "" end
    return '<div class="favs">' .. table.concat(links) .. "</div>"
  end

  local function html()
    return table.concat{
      '<!doctype html><html><head><meta charset="utf-8"><title>New private tab</title><style>',
      'body{margin:0;background:#f4f1fb;font-family:"IBM Plex Sans",sans-serif;color:#3a3550}',
      '.inner{max-width:640px;margin:0 auto;padding:34px 20px}',
      '.head{display:flex;align-items:center;gap:14px}',
      'h1{font-size:24px;margin:0;color:#2a2147;font-weight:600}',
      '.lead{color:#4a4466;margin:6px 0 18px;font-size:14px;line-height:1.45}',
      '.cols{display:grid;grid-template-columns:1fr 1fr 1fr;gap:12px}',
      '.col{background:#fff;border:1px solid #e4def5;border-radius:10px;padding:10px 12px;font-size:13px}',
      '.col b{display:block;font-size:12px;letter-spacing:.04em;text-transform:uppercase;margin-bottom:6px}',
      '.no b{color:#5a3fb0}.yes b{color:#2e7a52}.not b{color:#a5531a}.col div{padding:2px 0}',
      '.favs{display:flex;flex-wrap:wrap;gap:18px;margin-top:22px}',
      '.fav{width:92px;text-align:center;font-size:12px;color:#3a3550;text-decoration:none}',
      '.fav i{display:grid;place-items:center;width:56px;height:56px;border-radius:14px;',
      'margin:0 auto 6px;background:#5a4a94;color:#fff;font-style:normal;font-weight:700;font-size:22px}',
      '</style></head><body><div class="inner">',
      '<div class="head">', MASK, '<h1>A private window</h1></div>',
      '<p class="lead">Pages you open here leave nothing on this machine once the window ',
      'closes. Other JetSki windows cannot see what you do here, and this one cannot see theirs.</p>',
      '<div class="cols">',
      column("no", "Not kept", { "History", "Cookies and site data", "The cache",
                                 "Open tabs", "The downloads list" }),
      column("yes", "Kept, if you choose", { "A favorite you add", "A page you save",
                                             "A file you download", "A change in Settings" }),
      column("not", "Not hidden", { "Your address, from the sites you visit",
                                    "Where you go, from your network",
                                    "Who you are, once you sign in" }),
      '</div>', favorites(), '</div></body></html>',
    }
  end

  START.PREFIX = "data:text/html;charset=utf-8,"

  -- The page, percent-encoded into its address: everything but what a URL
  -- carries as it is.
  function START.address()
    return START.PREFIX .. html():gsub("[^%w%-%._~!$'()*+,;=:@/]", function(c)
      return ("%%%02X"):format(c:byte())
    end)
  end

  function START.is(address)
    return type(address) == "string" and address:sub(1, #START.PREFIX) == START.PREFIX
  end

  return START
end
