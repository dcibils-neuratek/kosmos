-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- OAuth 2 for an installed application: a person signs in on the
-- provider's own page, in the browser, and what comes back is a token this
-- machine keeps (`docs/mailrework.md` R6; RFC 6749, RFC 8252, RFC 7636).
--
--   local oauth = use("/Kosmos/Libraries/oauth.lua")
--   local p = oauth.provider("google")        or "microsoft", or a table
--   local flow, why = oauth.begin(p, { login_hint = "lena@gmail.com" })
--   oauth.open(flow)                          the page, in JetSki
--   flow:step()                               -> code, or nil and why, or
--                                                nil while it waits
--   oauth.answer(flow, url)                   -> code, or nil and why: the
--                                                address the page came back
--                                                to, taken apart
--   local t, why = oauth.exchange(p, flow, code)
--                                -> { access =, refresh =, expires_at = }
--   local t, why = oauth.refresh(p, refresh_token)
--   oauth.keep(provider, account, refresh)    the keyring, through Mail's door
--   oauth.kept(provider, account)             -> the refresh token, or nil
--   oauth.xoauth2(user, access)               -> the SASL string IMAP and SMTP
--                                                send, before base64
--
-- **A library from the start**: Mail is its first user, and Calendar's
-- Google account will want the same (decision 6). Nothing here is Mail's.
--
-- **How it goes**, RFC 8252's way for a native application:
--
--   1. A verifier is made (PKCE, RFC 7636) and a `state` to know the answer
--      by; a port is listened on, and the provider's page is opened in
--      JetSki with the loopback address `http://127.0.0.1:<port>/` as
--      where it comes back to. Google will not show its sign-in inside an
--      application's own view, which is why it is the browser.
--   2. The person signs in and allows it. The page goes to the loopback
--      address with `?code=...&state=...`, which the listening port takes
--      and answers with a sentence saying the tab can be closed.
--   3. The code and the verifier are exchanged for a token, by a POST to
--      the provider's token address (`http.post`). What comes back is an
--      access token for an hour and a refresh token for later.
--   4. The refresh token is kept by the keyring. The access token is held
--      in memory by whoever uses it - `maild` - and asked for again with
--      the refresh token when it runs out or is refused.
--
-- **Nothing here waits**: the listening port is looked at by `flow:step()`
-- on the caller's own clock, and the POSTs take `opts.pause`, as every
-- `http.lua` request does, so `maild` yields while one is out.
--
-- **The clients are Diego's to register** with Google and with Microsoft
-- (decision 6: "a client registered with Google and with Microsoft in
-- Diego's name"). Their ids are read from the settings file `oauth`
-- (`prefs.lua`), `{ google = { client_id =, client_secret = },
-- microsoft = { client_id = } }`, and the one a provider ships with below
-- otherwise - Microsoft's since 6 December 2026; Google's when it is known. Google gives an installed application a "secret" that is not one
-- and says so; it is sent because Google's token address asks for it.
--
-- What this depends on: the network stack answering 127.0.0.1 on this
-- machine (step 2, `net.c`'s loopback route), `http.post` (step 3), and the
-- keyring's long shape for a token past 128 bytes (step 4) -
-- `docs/mailrework.md` R6 says where each stands.

local oauth = {}

--------------------------------------------------------------------------
-- The providers.
--------------------------------------------------------------------------

oauth.PROVIDERS = {
  google = {
    id = "google", name = "Google",
    auth = "https://accounts.google.com/o/oauth2/v2/auth",
    token = "https://oauth2.googleapis.com/token",
    -- Full mail access, which IMAP and SMTP need. Google calls it a
    -- restricted scope: an unverified client is limited to people added by
    -- hand, and its refresh tokens run out after days (decision 6).
    scope = "https://mail.google.com/",
    extra = { access_type = "offline", prompt = "consent" },
    imap = { host = "imap.gmail.com", port = 993 },
    smtp = { host = "smtp.gmail.com", port = 465, security = "tls" },
  },
  microsoft = {
    id = "microsoft", name = "Microsoft",
    auth = "https://login.microsoftonline.com/common/oauth2/v2.0/authorize",
    token = "https://login.microsoftonline.com/common/oauth2/v2.0/token",
    -- Kosmos Mail's own client, registered by Diego in Microsoft Entra on
    -- 6 December 2026 for any organisation's and personal accounts, a
    -- public client with no secret, so it ships in the image (decision 6).
    client_id = "bcfa2475-497e-4be9-b639-f34cb212d06e",
    scope = "https://outlook.office.com/IMAP.AccessAsUser.All "
            .. "https://outlook.office.com/SMTP.Send offline_access",
    extra = { prompt = "select_account" },
    imap = { host = "outlook.office365.com", port = 993 },
    smtp = { host = "smtp.office365.com", port = 587, security = "starttls" },
  },
}

-- The keyring's service for a provider's refresh token, beside the
-- account's address: `oauth://google`.
function oauth.service(provider)
  return "oauth://" .. tostring(provider)
end

--------------------------------------------------------------------------
-- What this stands on, named once so a test on the Mac can stand in for it.
--------------------------------------------------------------------------

oauth.kits = {}

local function kit(name)
  local k = oauth.kits[name]

  if k then return k end

  if name == "crypto" then
    k = use("/Kosmos/Kits/crypto")
  elseif name == "compress" then
    k = use("/Kosmos/Kits/compress")
  elseif name == "json" then
    k = use("/Kosmos/Libraries/json.lua")
  elseif name == "http" then
    k = use("/Kosmos/Libraries/http.lua")
  elseif name == "prefs" then
    k = use("/Kosmos/Libraries/prefs.lua")
  elseif name == "fs" then
    k = fs
  end

  oauth.kits[name] = k
  return k
end

--
-- A provider by name, its client read from the settings; or a table given
-- whole - a test's own provider, `tools/mailpeer.py`'s. Nil and why when
-- there is no client to sign in as.
--
function oauth.provider(p)
  if type(p) == "table" then
    if not (p.auth and p.token and p.client_id) then
      return nil, "a provider needs its two addresses and a client"
    end

    return p
  end

  local known = oauth.PROVIDERS[tostring(p)]

  if not known then return nil, "no provider called " .. tostring(p) end

  local settings = (kit("prefs").read("oauth") or {})[known.id] or {}

  -- The settings' client first, so another can be tried; then the one
  -- Kosmos ships, where it has one.
  local own = type(settings.client_id) == "string" and settings.client_id ~= ""

  if not own and not known.client_id then
    return nil, ("Sign in with %s needs a client registered with %s"):format(known.name, known.name)
  end

  local out = {}

  for k, v in pairs(known) do out[k] = v end

  if own then out.client_id, out.client_secret = settings.client_id, settings.client_secret end

  return out
end

--------------------------------------------------------------------------
-- Words on the wire.
--------------------------------------------------------------------------

-- A value as a URL's query writes it (RFC 3986: what is not unreserved,
-- as %XX).
function oauth.escape(v)
  return (tostring(v):gsub("[^%w%-%._~]", function(c) return ("%%%02X"):format(c:byte()) end))
end

function oauth.unescape(v)
  return (tostring(v):gsub("%+", " "):gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

-- A table as `a=1&b=2`, its keys sorted so the same table is the same text.
function oauth.form(t)
  local keys, out = {}, {}

  for k in pairs(t) do keys[#keys + 1] = k end

  table.sort(keys)

  for _, k in ipairs(keys) do out[#out + 1] = oauth.escape(k) .. "=" .. oauth.escape(t[k]) end

  return table.concat(out, "&")
end

-- `a=1&b=2`, or an address with it after `?`, as a table.
function oauth.query(text)
  local q = tostring(text or ""):match("%?(.*)$") or tostring(text or "")
  local out = {}

  q = q:gsub("#.*$", "")

  for pair in q:gmatch("[^&]+") do
    local k, v = pair:match("^([^=]*)=?(.*)$")

    if k and k ~= "" then out[oauth.unescape(k)] = oauth.unescape(v) end
  end

  return out
end

-- Base64 as a URL carries it: `-` and `_`, no padding (RFC 7636 appendix A).
local function base64url(bytes)
  return (kit("compress").base64(bytes):gsub("%+", "-"):gsub("/", "_"):gsub("=", ""))
end

local function unhex(hex)
  return (hex:gsub("%x%x", function(h) return string.char(tonumber(h, 16)) end))
end

--
-- **PKCE**: a verifier of 43 letters from 32 random bytes, and its
-- challenge, the SHA-256 of it in base64url. The provider is shown the
-- challenge with the page and the verifier with the exchange, so a code
-- caught on the way back is no use to whoever caught it.
--
function oauth.challenge(verifier)
  return base64url(unhex(kit("crypto").sha256(verifier)))
end

function oauth.pkce()
  local verifier = base64url(kit("crypto").random(32))

  return verifier, oauth.challenge(verifier)
end

-- The SASL string for XOAUTH2, as IMAP and SMTP send it before base64.
function oauth.xoauth2(user, access)
  return "user=" .. tostring(user) .. "\1auth=Bearer " .. tostring(access) .. "\1\1"
end

--------------------------------------------------------------------------
-- Signing in.
--------------------------------------------------------------------------

local Flow = {}
Flow.__index = Flow

--
-- The page's address and what is needed to take its answer: a verifier,
-- a state, a port listened on. `opts`:
--
--   login_hint   the address the person said, so the page asks for it
--   port         the port to listen on; a free one above 49152 otherwise
--   redirect     where the page comes back to, given whole - a test's
--   listen       false: nothing listened on, the answer handed to `answer`
--
function oauth.begin(p, opts)
  opts = opts or {}

  local verifier, challenge = oauth.pkce()
  local state = base64url(kit("crypto").random(16))
  local flow = setmetatable({ provider = p, verifier = verifier, state = state }, Flow)

  if opts.listen ~= false and not opts.redirect then
    local net = kit("fs")
    local port, listener = tonumber(opts.port), nil

    -- A port of the dynamic range, tried a few times: another program may
    -- hold the first.
    for try = 1, 8 do
      local candidate = port or (49152 + (kit("crypto").random(2):byte(1) * 256
                                           + kit("crypto").random(2):byte(2)) % 16000 + try)

      listener = net.listen("/Network", candidate)

      if listener then
        port = candidate
        break
      end

      if opts.port then break end
    end

    if not listener then return nil, "could not listen for the sign-in's answer" end

    flow.listener, flow.port = listener, port
    flow.redirect = ("http://127.0.0.1:%d/"):format(port)
  else
    flow.redirect = opts.redirect or "http://127.0.0.1/"
  end

  local q = { client_id = p.client_id, redirect_uri = flow.redirect, response_type = "code",
              scope = p.scope, state = state, code_challenge = challenge,
              code_challenge_method = "S256" }

  for k, v in pairs(p.extra or {}) do q[k] = v end

  if opts.login_hint and opts.login_hint ~= "" then q.login_hint = opts.login_hint end

  flow.url = p.auth .. (p.auth:find("?", 1, true) and "&" or "?") .. oauth.form(q)

  return flow
end

-- The page, in JetSki: a new tab of the one open, or a new JetSki.
function oauth.open(flow)
  return use("/Kosmos/Libraries/weblink.lua").open(flow.url)
end

--
-- The address the page came back to - or only its query - taken apart:
-- the code, or nil and why. A state that is not this flow's is refused, as
-- an answer to somebody else's question.
--
function oauth.answer(flow, url)
  local q = oauth.query(url)

  if q.state ~= flow.state then return nil, "the answer was not to this sign-in" end

  if q.error then
    return nil, q.error == "access_denied" and "the sign-in was cancelled"
                or ("the provider said: %s"):format(q.error_description or q.error)
  end

  if not q.code or q.code == "" then return nil, "the answer carried no code" end

  return q.code
end

-- What the browser's tab is told, whichever way it went.
local PAGE = "<!doctype html><meta charset=utf-8><title>Kosmos</title>"
             .. "<body style=\"font:16px sans-serif;margin:4em\"><p>%s</p>"

--
-- **The listening port looked at**, once: the code when the browser has
-- come back, nil and why when it came back with a refusal, and nil alone
-- while nobody has come. The connection is answered and closed here.
--
function Flow:step()
  if self.code or self.why then return self.code, self.why end
  if not self.listener then return nil end

  local net = kit("fs")

  if not self.conn then
    self.conn = net.accept("/Network", self.listener, 0)
    self.got = ""

    if not self.conn then return nil end
  end

  for _ = 1, 16 do
    local piece = self.conn:read()

    if not piece or piece == "" then break end

    self.got = self.got .. piece
  end

  local line = self.got:match("^GET (%S+) HTTP/1%.%d\r\n")

  if not line then
    if #self.got > 8192 then self.why = "the browser's answer was not one" end

    return nil, self.why
  end

  local code, why = oauth.answer(self, line)
  local words = code and "Signed in. You can close this tab and go back to Kosmos."
                or ("Not signed in: %s."):format(why)
  local body = PAGE:format(words)

  self.conn:write(("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n"
                   .. "Content-Length: %d\r\nConnection: close\r\n\r\n%s"):format(#body, body))
  self.conn:close()
  self.conn = nil

  self.code, self.why = code, why

  return code, why
end

function Flow:close()
  if self.conn then self.conn:close() self.conn = nil end
  self.listener = nil
end

--------------------------------------------------------------------------
-- Tokens.
--------------------------------------------------------------------------

-- A token address's answer, as a table: the access token, the refresh token
-- when one came, and when the access token runs out, in seconds from the
-- epoch the caller's `now` names.
local function token_from(reply, now)
  local http = kit("http")
  local status, _, body = http.parse(reply)
  local t = kit("json").decode(body or "")

  if type(t) ~= "table" then return nil, ("the provider's answer was not JSON (%d)"):format(status) end

  if status ~= 200 or not t.access_token then
    return nil, ("the provider said: %s"):format(tostring(t.error_description or t.error or status)),
           t.error
  end

  return { access = t.access_token, refresh = t.refresh_token,
           expires_at = (now or 0) + (tonumber(t.expires_in) or 3600),
           scope = t.scope }
end

local function post(p, fields, opts)
  local http = kit("http")

  if not http.post then
    return nil, "this system's http.lua cannot POST yet (docs/mailrework.md R6)"
  end

  if p.client_secret and p.client_secret ~= "" then fields.client_secret = p.client_secret end

  return http.post(p.token, oauth.form(fields), { pause = opts and opts.pause,
                                                  anchors = p.anchors, name = p.tls_name })
end

-- The code for a token: the access token, the refresh token, and when the
-- first runs out. `now` is seconds from the epoch, the caller's clock.
function oauth.exchange(p, flow, code, opts)
  local reply, why = post(p, { grant_type = "authorization_code", code = code,
                               redirect_uri = flow.redirect, client_id = p.client_id,
                               code_verifier = flow.verifier }, opts)

  if not reply then return nil, why end

  return token_from(reply, opts and opts.now)
end

--
-- A new access token from the refresh token. A provider may hand a new
-- refresh token with it; when it does, that is the one to keep. The third
-- value is the provider's error word: `invalid_grant` means the refresh
-- token itself was taken back, and the person must sign in again.
--
function oauth.refresh(p, refresh_token, opts)
  local reply, why = post(p, { grant_type = "refresh_token", refresh_token = refresh_token,
                               client_id = p.client_id }, opts)

  if not reply then return nil, why end

  local t, twhy, word = token_from(reply, opts and opts.now)

  if t and not t.refresh then t.refresh = refresh_token end

  return t, twhy, word
end

--------------------------------------------------------------------------
-- The keyring.
--------------------------------------------------------------------------

-- The longest secrets the keyring holds (`keyproto.h`): a password's, in
-- the shape every door speaks, and a token's, in the long one the `mail`
-- door also takes - `fs.mail_token_keep`. Google's refresh tokens fit the
-- first; Microsoft's need the second.
oauth.KEYRING_MOST = 128
oauth.KEYRING_LONG_MOST = 1536

--
-- **The refresh token kept**, through Mail's door to the keyring, under
-- `oauth://<provider>` and the account, whole whatever its length up to the
-- long shape's most (`docs/mailrework.md` R6). A token longer than the
-- keyring can hold is refused rather than cut: a cut token is a token that
-- fails later for no reason anyone can see. A system without the long door
-- keeps what fits a password and refuses the rest.
--
function oauth.keep(provider, account, refresh, title)
  local f = kit("fs")
  local n = #tostring(refresh)

  if f.mail_token_keep then
    if n > oauth.KEYRING_LONG_MOST then
      return nil, ("the keyring cannot hold a token of %d bytes"):format(n)
    end

    return f.mail_token_keep(oauth.service(provider), account, refresh, title)
  end

  if n > oauth.KEYRING_MOST then
    return nil, ("the keyring cannot hold a token of %d bytes yet"):format(n)
  end

  return f.mail_password_keep(oauth.service(provider), account, refresh, title)
end

function oauth.kept(provider, account)
  local f = kit("fs")

  if f.mail_token then return f.mail_token(oauth.service(provider), account) end

  return f.mail_password(oauth.service(provider), account)
end

return oauth
