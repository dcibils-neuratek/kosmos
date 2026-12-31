-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- OAuth 2 held on the Mac with no machine booted (`docs/mailrework.md`
-- R6): `user/lib/oauth.lua`, the sign-in Mail's Google and Microsoft
-- accounts use - the page's address, PKCE against RFC 7636's own example,
-- the answer taken apart and a stranger's refused, the code and a refresh
-- token exchanged, the XOAUTH2 string, and the keyring refusing a token too
-- long for it rather than cutting it.
--
-- Its kits stand in here: a SHA-256 and base64 written in Lua below, the
-- JSON library itself, and an HTTP whose POSTs are answered from a table.
--
--   build/host/lua tools/test_oauth.lua

local checks, failed = 0, 0

local function ok(what, cond)
  checks = checks + 1

  if not cond then
    failed = failed + 1
    print("  FAIL: " .. what)
  end
end

use = function(path) error("no " .. path .. " on the Mac") end

--------------------------------------------------------------------------
-- SHA-256 and base64, small and slow, for the checks only.
--------------------------------------------------------------------------

local K = {
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

local function sha256_hex(msg)
  local M = 0xffffffff
  local function rotr(x, n) return ((x >> n) | (x << (32 - n))) & M end
  local h = { 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19 }
  local bits = #msg * 8

  msg = msg .. "\128" .. ("\0"):rep((55 - #msg) % 64) .. string.pack(">I8", bits)

  for chunk = 1, #msg, 64 do
    local w = {}

    for i = 0, 15 do w[i] = string.unpack(">I4", msg, chunk + i * 4) end

    for i = 16, 63 do
      local s0 = rotr(w[i - 15], 7) ~ rotr(w[i - 15], 18) ~ (w[i - 15] >> 3)
      local s1 = rotr(w[i - 2], 17) ~ rotr(w[i - 2], 19) ~ (w[i - 2] >> 10)

      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & M
    end

    local a, b, c, d, e, f, g, hh = table.unpack(h)

    for i = 0, 63 do
      local S1 = rotr(e, 6) ~ rotr(e, 11) ~ rotr(e, 25)
      local ch = (e & f) ~ (~e & g)
      local t1 = (hh + S1 + ch + K[i + 1] + w[i]) & M
      local S0 = rotr(a, 2) ~ rotr(a, 13) ~ rotr(a, 22)
      local maj = (a & b) ~ (a & c) ~ (b & c)
      local t2 = (S0 + maj) & M

      hh, g, f, e, d, c, b, a = g, f, e, (d + t1) & M, c, b, a, (t1 + t2) & M
    end

    for i, v in ipairs({ a, b, c, d, e, f, g, hh }) do h[i] = (h[i] + v) & M end
  end

  return ("%08x%08x%08x%08x%08x%08x%08x%08x"):format(table.unpack(h))
end

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

local function base64(s)
  return ((s:gsub(".", function(x)
    local r, b = "", x:byte()

    for i = 8, 1, -1 do r = r .. (b % 2 ^ i - b % 2 ^ (i - 1) > 0 and "1" or "0") end
    return r
  end) .. "0000"):gsub("%d%d%d?%d?%d?%d?", function(x)
    if #x < 6 then return "" end

    local c = 0

    for i = 1, 6 do c = c + (x:sub(i, i) == "1" and 2 ^ (6 - i) or 0) end
    return B64:sub(c + 1, c + 1)
  end) .. ({ "", "==", "=" })[#s % 3 + 1])
end

ok("the test's own SHA-256 is SHA-256",
   sha256_hex("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
ok("the test's own base64 is base64", base64("any carnal pleas") == "YW55IGNhcm5hbCBwbGVhcw==")

--------------------------------------------------------------------------
-- The kits, standing in.
--------------------------------------------------------------------------

local oauth = dofile("user/lib/oauth.lua")
local json = dofile("user/lib/json.lua")

local counter = 0
local posts = {}             -- every POST: { address, body }
local replies = {}           -- what the next POSTs are answered with

local function http_reply(status, t)
  local body = json.encode(t)

  return ("HTTP/1.1 %d X\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s")
         :format(status, #body, body)
end

local kept = {}

oauth.kits = {
  crypto = {
    random = function(n)
      counter = counter + 1
      return (string.char(counter % 256)):rep(n)
    end,
    sha256 = sha256_hex,
  },
  compress = { base64 = base64 },
  json = json,
  prefs = { read = function(name)
    if name == "oauth" then return { google = { client_id = "kosmos-test.apps.example", client_secret = "not-secret" } } end
  end },
  http = {
    post = function(address, body, opts)
      posts[#posts + 1] = { address = address, body = body, opts = opts }
      return table.remove(replies, 1)
    end,
    parse = function(reply)
      return tonumber(reply:match("^HTTP/%d%.%d%s+(%d%d%d)")), reply:match("^(.-)\r\n\r\n"),
             reply:match("\r\n\r\n(.*)$")
    end,
  },
  fs = {
    mail_password_keep = function(service, account, secret)
      kept[service .. " " .. account] = secret
      return { id = 1 }
    end,
    mail_password = function(service, account) return kept[service .. " " .. account] end,
  },
}

--------------------------------------------------------------------------
-- PKCE, against RFC 7636 appendix B.
--------------------------------------------------------------------------

ok("RFC 7636's verifier gives its challenge",
   oauth.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")

local v, c = oauth.pkce()

ok("a verifier of 43 URL-safe letters, and its challenge",
   #v == 43 and not v:find("[^%w%-_]") and c == oauth.challenge(v))

--------------------------------------------------------------------------
-- Providers.
--------------------------------------------------------------------------

local google = oauth.provider("google")

ok("Google with the client from the settings", google and google.client_id == "kosmos-test.apps.example"
   and google.imap.host == "imap.gmail.com")

local ms = oauth.provider("microsoft")

ok("Microsoft with the client Kosmos ships, none in the settings",
   ms and ms.client_id == "bcfa2475-497e-4be9-b639-f34cb212d06e" and ms.client_secret == nil
   and ms.imap.host == "outlook.office365.com")

local shipped = oauth.PROVIDERS.microsoft.client_id
oauth.PROVIDERS.microsoft.client_id = nil
local none, mswhy = oauth.provider("microsoft")
oauth.PROVIDERS.microsoft.client_id = shipped

ok("control: Microsoft with no client at all says so: " .. tostring(mswhy),
   none == nil and tostring(mswhy):find("client registered with Microsoft", 1, true))
ok("control: no such provider", oauth.provider("yahoo") == nil)

--------------------------------------------------------------------------
-- The page's address.
--------------------------------------------------------------------------

local flow = oauth.begin(google, { listen = false, redirect = "http://127.0.0.1:50123/",
                                   login_hint = "lena@gmail.com" })
local q = oauth.query(flow.url)

ok("the page is Google's", flow.url:sub(1, #google.auth + 1) == google.auth .. "?")
ok("it asks for a code for this client, to come back to the loopback address",
   q.response_type == "code" and q.client_id == "kosmos-test.apps.example"
   and q.redirect_uri == "http://127.0.0.1:50123/")
ok("full mail access, offline, with S256", q.scope == "https://mail.google.com/" and q.access_type == "offline"
   and q.code_challenge_method == "S256" and q.code_challenge == oauth.challenge(flow.verifier))
ok("the address named, and the state", q.login_hint == "lena@gmail.com" and q.state == flow.state)
ok("escaped as a query: no space or slash left bare in a value",
   flow.url:find("redirect_uri=http%3A%2F%2F127.0.0.1%3A50123%2F", 1, true) ~= nil)

--------------------------------------------------------------------------
-- The answer.
--------------------------------------------------------------------------

local code = oauth.answer(flow, "/?state=" .. oauth.escape(flow.state) .. "&code=4%2F0Ab-made-up&scope=x")

ok("the code out of the answer, unescaped", code == "4/0Ab-made-up")

local none, why = oauth.answer(flow, "/?state=someone-else&code=stolen")

ok("control: an answer with another state is refused", none == nil and why:find("for another sign-in", 1, true))

local _, denied = oauth.answer(flow, "/?error=access_denied&state=" .. oauth.escape(flow.state))

ok("a cancelled sign-in says so", denied == "you did not allow the sign-in")

--------------------------------------------------------------------------
-- The code for a token.
--------------------------------------------------------------------------

replies[1] = http_reply(200, { access_token = "ya29.access-1", refresh_token = "1//refresh-1",
                               expires_in = 3599, token_type = "Bearer" })

local t = oauth.exchange(google, flow, code, { now = 1000 })
local sent = oauth.query(posts[1] and posts[1].body)

ok("exchanged at the token address", posts[1] and posts[1].address == google.token)
ok("with the code, the verifier and the same loopback address",
   sent.grant_type == "authorization_code" and sent.code == "4/0Ab-made-up"
   and sent.code_verifier == flow.verifier and sent.redirect_uri == "http://127.0.0.1:50123/"
   and sent.client_secret == "not-secret")
ok("the tokens back, and when the access runs out",
   t and t.access == "ya29.access-1" and t.refresh == "1//refresh-1" and t.expires_at == 4599)

replies[1] = http_reply(200, { access_token = "ya29.access-2", expires_in = 3599 })

local r = oauth.refresh(google, "1//refresh-1", { now = 5000 })

ok("refreshed: a new access token, the refresh token kept when none came",
   r and r.access == "ya29.access-2" and r.refresh == "1//refresh-1"
   and oauth.query(posts[2].body).grant_type == "refresh_token")

replies[1] = http_reply(400, { error = "invalid_grant", error_description = "Token has been expired or revoked." })

local gone, gwhy, word = oauth.refresh(google, "1//refresh-1")

ok("control: a refresh token taken back says so, and the word for it",
   gone == nil and word == "invalid_grant" and gwhy:find("expired or revoked", 1, true))

local saved_post = oauth.kits.http.post
oauth.kits.http.post = nil
local _, nopost = oauth.refresh(google, "x")
oauth.kits.http.post = saved_post

ok("control: an http.lua without POST says what is missing", tostring(nopost):find("cannot POST", 1, true))

--------------------------------------------------------------------------
-- XOAUTH2 and the keyring.
--------------------------------------------------------------------------

ok("the XOAUTH2 string, as Google documents it",
   base64(oauth.xoauth2("someuser@example.com", "ya29.vF9dft4qmTc2Nvb3RlckBhdHRhdmlzdGEuY29tCg"))
   == "dXNlcj1zb21ldXNlckBleGFtcGxlLmNvbQFhdXRoPUJlYXJlciB5YTI5LnZGOWRmdDRxbVRjMk52YjNSbGNrQmhkSFJoZG1semRHRXVZMjl0Q2cBAQ==")

ok("a refresh token kept and read back", oauth.keep("google", "lena@gmail.com", "1//refresh-1")
   and oauth.kept("google", "lena@gmail.com") == "1//refresh-1" and kept["oauth://google lena@gmail.com"])

local long, lwhy = oauth.keep("microsoft", "lena@outlook.com", ("M"):rep(900))

ok("control: a token too long for the keyring refused, not cut: " .. tostring(lwhy),
   long == nil and kept["oauth://microsoft lena@outlook.com"] == nil)

-- The long door (`keyproto.h`, *A long secret*): Microsoft's token kept
-- whole, read back whole, and one past the long shape's most refused.
local long_kept = {}
oauth.kits.fs.mail_token_keep = function(service, account, secret)
  long_kept[service .. " " .. account] = secret
  return { id = 2 }
end
oauth.kits.fs.mail_token = function(service, account) return long_kept[service .. " " .. account] end

local token = ("M.C5_BAY.0.U.-"):rep(70):sub(1, 980)
local kept_long, kwhy = oauth.keep("microsoft", "lena@outlook.com", token)

ok("a token of 980 bytes kept through the long door: " .. tostring(kwhy),
   kept_long and long_kept["oauth://microsoft lena@outlook.com"] == token
   and oauth.kept("microsoft", "lena@outlook.com") == token)

local over, owhy = oauth.keep("microsoft", "lena@outlook.com", ("M"):rep(oauth.KEYRING_LONG_MOST + 1))

ok("control: a token past the long door's most refused, not cut: " .. tostring(owhy),
   over == nil and long_kept["oauth://microsoft lena@outlook.com"] == token)

ok("a short token through the long door too", oauth.keep("google", "lena@gmail.com", "1//refresh-2")
   and long_kept["oauth://google lena@gmail.com"] == "1//refresh-2"
   and kept["oauth://google lena@gmail.com"] == "1//refresh-1")

if failed > 0 then
  print(("FAIL: %d of %d checks on OAuth 2"):format(failed, checks))
  os.exit(1)
end

print(("PASS: %d checks on OAuth 2 (PKCE against RFC 7636's example; Google's page for this client, "
       .. "offline, coming back to the loopback address; the code taken from the answer and a "
       .. "stranger's refused; the code and a refresh token exchanged, a revoked one said; XOAUTH2 "
       .. "as Google documents it; the keyring refusing a token too long rather than cutting it, "
       .. "and keeping Microsoft's whole through its long door)")
      :format(checks))
