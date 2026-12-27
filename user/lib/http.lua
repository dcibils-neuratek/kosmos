-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- One HTTP request, over TCP or over TLS, and the whole reply.
--
--   local http = use("/Kosmos/Libraries/http.lua")
--   local reply, why, how = http.get("https://example.com/")
--
-- **One place for what `fetch`, Mail and Packages all do** (`roadmap.md` 6zz
-- c): an address taken apart, a name looked up, a connection made, TLS laid
-- over it when the address says `https`, a request written until it has all
-- gone and a reply read until it is whole. Each had its own copy of
-- the plain half, and HTTPS would have made two copies of the harder one.
--
-- HTTP/1.1, and the connection kept for the next request to the same
-- place (`keep`, below). It was 1.0 on purpose, as `fetch` had always
-- spoken it: 1.0's answer to when a reply ends is that the server closes,
-- which is exactly what the connection reports - and every request paid a
-- lookup, a connection and a handshake for it. So a reply now ends where
-- its head says - its `Content-Length`, its last chunk - and the connection
-- goes on.
--
-- **Whom it trusts**: the roots the image carries - Mozilla's, in the TLS
-- Kit - and every certificate in `/Home/Preferences/Authorities`, in DER, a
-- person's own: a network's authority, or a test's. Nothing else.
--
-- What comes back is the reply, head and all, and a table saying how it
-- came:
--
--   how.scheme      "http" or "https"
--   how.secure      over TLS: true when the certificate checked out, false
--                   when it was taken anyway (`anyway`); nil over plain HTTP
--   how.reason      why it did not check out
--   how.resumed     over TLS, the session this process had with the host
--                   taken back, the key exchange skipped
--   how.refused     the request was refused for its certificate, and why -
--                   what an Open anyway would go past
--   how.short       the body ended before the length the server gave, or
--                   before its last chunk: { got = bytes, want = bytes },
--                   `want` nil for chunks - never passed on as whole
--   how.kept        it went over a connection kept from a request before
--   how.gzip        it came gzipped: how many bytes it was, compressed
--
-- A body sent in chunks comes back put together, and one sent gzipped comes
-- back inflated; the head is as it came.
--
-- Nothing here prints, and every request is a GET. The browser that sent
-- forms, named its own agent, showed each step and drew a progress bar was
-- removed in 0.11.461, and those options went with it in the review before
-- 0.12.0 (`docs/cleanup.md`): nothing else had ever asked for them.

local http = {}

-- The connection under a request - a name looked up, TLS laid on it - is
-- `netstream.lua`'s, which mail's conversations share (`docs/mail.md` M2).
local netstream = use("/Kosmos/Libraries/netstream.lua")

-- The certificates a person trusts, a folder the settings kit keeps.
http.AUTHORITIES = netstream.AUTHORITIES

local function trim(text)
  return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

--
-- An address in parts: `scheme`, `host`, `port`, `path`, and `hostport` as
-- it was written. No scheme means `http`, as every browser takes it.
--
function http.split(text)
  local rest = trim(text)
  local scheme = "http"
  local named, after = rest:match("^(%a[%w+.%-]*)://(.*)$")

  if named then
    named = named:lower()

    if named ~= "http" and named ~= "https" then
      return nil, ("this speaks http and https, not %s"):format(named)
    end

    scheme, rest = named, after
  end

  local hostport, path = rest:match("^([^/]+)(/.*)$")

  hostport = hostport or rest
  path = path or "/"

  if hostport == "" then return nil, "that address has no host" end

  local host, port = hostport:match("^([^:]+):(%d+)$")

  host = host or hostport

  return { scheme = scheme, host = host, hostport = hostport, path = path,
           port = tonumber(port) or (scheme == "https" and 443 or 80) }
end

--
-- **A caller's headers as lines of the head**, in the order of their names
-- so the same table writes the same bytes. Only a name of token characters
-- (RFC 9110 5.6.2) and a value with no control character in it, and none
-- of the head this file writes itself, so a value from somewhere else - an
-- ETag a server sent - cannot end the head early or say a second thing.
--
local OWN = { host = true, ["user-agent"] = true, accept = true, ["accept-encoding"] = true,
              ["content-type"] = true, ["content-length"] = true, ["transfer-encoding"] = true,
              connection = true }

function http.headers(t)
  if type(t) ~= "table" then return "" end

  local names = {}

  for k, v in pairs(t) do
    if type(k) == "string" and k:match("^[%w!#$%%&'*+%-.^_`|~]+$") and not OWN[k:lower()]
       and type(v) == "string" and #v <= 1024 and not v:find("[%c]") then
      names[#names + 1] = k
    end
  end

  table.sort(names)

  local out = {}

  for _, k in ipairs(names) do out[#out + 1] = k .. ": " .. t[k] .. "\r\n" end

  return table.concat(out)
end

-- Four numbers under 256, as the four bytes the Network Kit takes; nil for
-- a name, and nil and why for four numbers that are not an address.
local numbers = netstream.numbers

-- Kosmos and its revision: `Kosmos/0.10.200`.
function http.agent()
  local build = sys.build and sys.build() or {}

  return ("%s/%s"):format(build.name or "Kosmos", build.version or "0")
end

local counter = netstream.counter

--
-- **Fifteen seconds with nothing new** is when a request is given up on -
-- measured on the counter, not counted in waits. It was a hundred and fifty
-- waits of a tenth of a second each, which is what a wait is when this
-- waits for itself; a caller whose `pause` yields - Mail's pictures, `get_many`
-- - waits a pass at a time, and a hundred and fifty of those is no time.
--
local QUIET_SECONDS = 15

local function quiet_for(since_ticks, seconds)
  return sys.ticks() - since_ticks >= (seconds or QUIET_SECONDS) * counter()
end

local plain = netstream.plain

--
-- **Connections kept** (`roadmap.md` 6zz g). HTTP/1.1, and a connection the
-- server keeps open is kept here too, for the next request to the same
-- place: no lookup, no connection and no handshake - where gnu.org's twelve
-- pictures were twelve of each. Kept by where it goes and how it was
-- checked - the scheme, the host and port, the name the certificate was
-- held to, and whether it was opened anyway - so a connection is only ever
-- taken back by a request that would have opened the same one. A request
-- with authorities of its own (`fetch --cacert`) neither keeps one nor
-- takes one: what it trusts is not what the next request trusts.
--
-- A kept connection the server has since closed is let go when it is next
-- looked at. One it closed as the request went - a race nobody can win -
-- answers with nothing at all, and the request is made once more on a new
-- connection, as every browser does for a GET.
--
-- For half a minute, which is less than most servers keep one open (nginx
-- 75 seconds; Apache 5, and a server that closes is noticed), and eight to
-- a place at most - the number `get_many` has going at once.
--
local kept = {}
local KEEP_SECONDS = 30
local KEEP_EACH = 8

local function let_go(k)
  k.stream:close()
  k.conn:close()
end

local function stale(k, now)
  return k.conn:closed() or now - k.at >= KEEP_SECONDS * counter()
end

local function take_kept(key)
  local list = kept[key]
  local now = sys.ticks()

  while list and #list > 0 do
    local k = table.remove(list)

    if not stale(k, now) then return k end

    let_go(k)
  end

  return nil
end

local function keep(key, conn, stream)
  local now = sys.ticks()

  -- The stale ones anywhere, while here: a place never asked again would
  -- otherwise hold its connections for as long as the process lives.
  for _, list in pairs(kept) do
    for i = #list, 1, -1 do
      if stale(list[i], now) then let_go(table.remove(list, i)) end
    end
  end

  local list = kept[key] or {}

  kept[key] = list

  if #list >= KEEP_EACH then
    let_go({ conn = conn, stream = stream })
  else
    list[#list + 1] = { conn = conn, stream = stream, at = now }
  end
end

--
-- **A body in chunks** - `Transfer-Encoding: chunked`, which is how a
-- server says it is done without knowing the length when it started: each
-- chunk's length in hex on a line of its own, its bytes, a line's end, and
-- a length of 0 for the last. Fed the bytes in whatever pieces they came
-- in, sliced rather than looked at one by one.
--
-- `state` is "done" at the last chunk's end and "bad" at anything that is
-- not a chunk; `extra` says bytes came after the end, which a connection
-- that is to be used again must not have.
--
local function dechunk()
  local d = { got = 0, state = "size", extra = false }
  local out, line, need = {}, "", 0

  function d.feed(s)
    local i, n = 1, #s

    while i <= n and d.state ~= "done" and d.state ~= "bad" do
      if d.state == "data" then
        local take = math.min(need, n - i + 1)

        out[#out + 1] = s:sub(i, i + take - 1)
        d.got, need, i = d.got + take, need - take, i + take

        if need == 0 then d.state = "gap" end
      else
        local e = s:find("\n", i, true)

        if not e then
          line = line .. s:sub(i)
          i = n + 1

          -- A length, or a trailer, is a line and not a page.
          if #line > 4096 then d.state = "bad" end
        else
          local l = (line .. s:sub(i, e - 1)):gsub("\r$", "")

          line, i = "", e + 1

          if d.state == "gap" then
            d.state = (l == "") and "size" or "bad"
          elseif d.state == "size" then
            local size = tonumber(l:match("^%s*(%x+)") or "", 16)

            if not size then
              d.state = "bad"
            elseif size == 0 then
              d.state = "trailer"
            else
              need, d.state = size, "data"
            end
          elseif l == "" then
            d.state = "done"
          end
        end
      end
    end

    if d.state == "done" and i <= n then d.extra = true end
  end

  function d.body() return table.concat(out) end

  -- What has come since the last call, and let go of.
  function d.part()
    local text = table.concat(out)

    out = {}
    return text
  end

  return d
end

--
-- How a reply's body ends, from its head: `length` bytes, `chunked`, `none`
-- - the statuses that never have one - or at the `close`; and whether the
-- connection may be used again after it. 1.1 keeps unless it says close,
-- 1.0 closes unless it says keep-alive, and a body that ends at the close
-- ends the connection with it.
--
local function framing(head)
  local version = head:match("^HTTP/(%d%.%d)")
  local status = tonumber(head:match("^HTTP/%d%.%d%s+(%d%d%d)")) or 200
  local low = head:lower()
  local said = low:match("\r\nconnection:%s*([^\r\n]*)") or ""
  local again = (version == "1.1" and not said:find("close", 1, true))
                or (version == "1.0" and said:find("keep-alive", 1, true) ~= nil)
  local encoding = low:match("\r\ntransfer%-encoding:%s*([^\r\n]*)")
  local length = tonumber(low:match("\r\ncontent%-length:%s*(%d+)"))

  if encoding and encoding:find("chunked", 1, true) then
    return "chunked", nil, again
  elseif status < 200 or status == 204 or status == 304 then
    return "none", 0, again
  elseif length then
    return "length", length, again
  end

  return "close", nil, false
end

--
-- `http.get(address [, opts])`.
--
--   opts.anyway      over TLS, go on whatever the certificate says
--   opts.anchors     certificates in DER to trust besides the others
--   opts.name        the name to hold the certificate to and send, for an
--                    address given by number (`fetch --name`)
--   opts.headers     more of the request's head, `{ ["If-None-Match"] = etag }`:
--                    a feed asked for again only if it changed (`feeds.lua`).
--                    A name that is not a token, or a value with a line break
--                    in it, is left out, so nothing handed here can add a
--                    line of its own (`http.headers`)
--   opts.on_part     called with each part of a 200's body as it comes, for a
--                    reply that is written while it is read (`askmodel.lua`);
--                    the reply returned is then the head alone. Any other
--                    status comes back whole, as ever
--   opts.quiet       seconds with nothing new before giving up, 15 unless said
--   opts.stopped     asked ten times a second: true ends the request there,
--                    and `how.stopped` says so
--   opts.pause       called with the connection where this would wait for it;
--                    `http.get_many` passes one that yields to its scheduler,
--                    and takes one itself, called where it would wait for
--                    any of its fetches - Mail stepping it between passes
--

--
-- One request over a connection that is open, and its reply. The fourth
-- value says the connection was a kept one that turned out to be closed -
-- nothing written, or nothing back - and the request should go again on a
-- new one.
--
local function exchange(parts, opts, conn, stream, key, was_kept, how)
  local hz = (sys.info() or {}).tick_hz or 250

  --
  -- `Host` because every server since 1.1 wants one, and HTTP/1.1 so that
  -- the server may keep the connection for the next request (above).
  --
  -- **And gzip**, which every server on the web will send a client that
  -- says it takes it: Wikipedia's Dam article is 1.4 MB as HTML and a
  -- fifth of that compressed. Inflated in C, by the Compression Kit
  -- (`gzip.c`), below.
  --
  -- Written as it is taken: over TLS nothing is taken until the handshake is
  -- done, so the request waits for it here, and a handshake that ends
  -- instead says why - the certificate's reason, when it was that.
  --
  -- **And who is asking.** Wikipedia answers a request that does not say
  -- with 126 bytes of refusal, and it is not alone. This is Kosmos and its
  -- revision, which is what `fetch` is.
  local tick = math.max(1, hz // 10)
  local pause = opts.pause or function(c) c:wait(tick) end

  -- A POST (`http.post`) carries its body and its type after the head.
  local sending = opts.body or ""
  local extra = opts.method == "POST"
                and ("Content-Type: %s\r\nContent-Length: %d\r\n"):format(
                      opts.type or "application/x-www-form-urlencoded", #sending)
                or ""
  local request = ("%s %s HTTP/1.1\r\nHost: %s\r\nUser-Agent: %s\r\n"
                   .. "Accept: text/html, */*\r\nAccept-Encoding: %s\r\n%s%s\r\n")
                  :format(opts.method or "GET", parts.path, opts.name or parts.hostport,
                          http.agent(), opts.on_part and "identity" or "gzip", extra, http.headers(opts.headers))
                  .. (opts.method == "POST" and sending or "")
  local sent, moved = 0, sys.ticks()

  while sent < #request and not quiet_for(moved) do
    local n = stream:write(request:sub(sent + 1))

    sent = sent + n

    if n > 0 then moved = sys.ticks() end

    if n == 0 then
      local over, reason, certificate = stream:done()

      if over then
        let_go({ conn = conn, stream = stream })

        if was_kept and sent == 0 then return nil, nil, how, true end

        if certificate then how.refused = reason end

        return nil, reason or "the connection closed before the request went", how
      end

      pause(conn)
    end
  end

  if sent < #request then
    let_go({ conn = conn, stream = stream })
    return nil, ("only %d of %d bytes of the request went"):format(sent, #request), how
  end

  stream:flush()

  if stream.tls then
    local trusted, reason = stream.tls:trusted()

    how.secure = trusted == true
    how.reason = reason
    how.resumed = not was_kept and stream.tls:resumed() == true
  end

  how.kept = was_kept or nil

  --
  -- Until the body is whole, or the far end closes, or fifteen seconds pass
  -- with nothing new.
  --
  -- Bounded by quiet rather than by count: a large page arrives in many
  -- pieces and every one of them is progress, while a server that has
  -- stopped is the thing to give up on.
  --
  -- **Whole** is the head's to say (`framing`): its length, its chunks, or
  -- the close. The head is found once, in what has come so far; what came
  -- after it is the body's.
  --
  local pre, head = "", nil          -- head: false when there is none
  local rule, want, again
  local chunks, body, got = nil, {}, 0
  local heard, reason, ended = sys.ticks(), nil, false
  local on_part = nil                    -- opts.on_part, once the head allows it

  local function take(text)
    if head == nil then
      local from = math.max(1, #pre - 2)

      pre = pre .. text

      local e = pre:find("\r\n\r\n", from, true)

      -- A head is a few hundred bytes. Sixty-four kilobytes without the
      -- end of one is a reply that has none, kept as it came.
      if not e and #pre > 65536 then
        head, rule, text, pre = false, "close", pre, nil
      elseif not e then
        return
      else
        head = pre:sub(1, e + 3)
        rule, want, again = framing(head)
        text, pre = pre:sub(e + 4), nil

        if rule == "chunked" then chunks = dechunk() end

        if head:match("^HTTP/%d%.%d%s+200") and not head:lower():find("\r\ncontent%-encoding:") then
          on_part = opts.on_part
        end
      end
    end

    if chunks then
      chunks.feed(text)
      got = chunks.got
      if on_part then text = chunks.part() end
    elseif text ~= "" then
      got = got + #text
      if not on_part then body[#body + 1] = text end
    end

    if on_part and text ~= "" then on_part(text) end
  end

  local function whole()
    if not head then return false end
    if chunks then return chunks.state == "done" or chunks.state == "bad" end
    if rule == "close" then return false end

    return got >= want
  end

  while not quiet_for(heard, opts.quiet) do
    if opts.stopped and opts.stopped() then
      -- Reset, so the far end stops writing.
      stream:close()
      conn:abort()
      how.stopped = true
      return head or "", nil, how
    end

    local text = stream:read()

    if text then
      take(text)
      heard = sys.ticks()
    end

    if whole() then break end

    local over, why_over = stream:done()

    if over then
      reason, ended = why_over, true
      break
    end

    if not text then pause(conn) end
  end

  --
  -- **Everything still in hand, not one read of it**, once it has ended by
  -- closing. Over TLS a read gives one record, and the connection can close
  -- with several decrypted and waiting: gnu.org arrived 24 KB of 30 on 30
  -- September, the rest left in the engine.
  --
  if ended then
    for _ = 1, 4096 do
      local last = stream:read()

      if not last then break end

      take(last)
    end
  end

  if not head then
    let_go({ conn = conn, stream = stream })

    local reply = head == false and table.concat(body) or pre

    if reply == "" then
      if was_kept then return nil, nil, how, true end

      return nil, reason or "nothing came back", how
    end

    how.ended = reason
    return reply, nil, how
  end

  local text = chunks and chunks.body() or table.concat(body)
  local over = chunks and chunks.extra or (want and got > want)

  if want and #text > want then text = text:sub(1, want) end

  --
  -- **Cut short is said, and never passed on as whole.** A page that
  -- stalled arrived as its first part and was treated as all of it -
  -- Wikipedia's Dam article was 1,374,752 bytes of 1,435,447, and the
  -- parser refused what it was given. A length is held to; chunks are held
  -- to their last.
  --
  if chunks and chunks.state ~= "done" then
    how.short = { got = chunks.got }
  elseif rule == "length" and got < want then
    how.short = { got = got, want = want }
  end

  --
  -- **Inflated, when it came gzipped** - in C, the Compression Kit's
  -- `gunzip`, each member held to its CRC and its length. What it inflates
  -- to is let as far as half the memory free and no further, so a small
  -- reply that would inflate to more than the machine has is refused
  -- rather than obeyed. A stream that stops or does not check out passes
  -- on what it inflated to, said to be cut short, as a body that stopped
  -- early is.
  --
  local coding = head:lower():match("\r\ncontent%-encoding:%s*([^\r\n]*)")

  -- Only a body there is: a 304 says the encoding of the one it stands for
  -- and brings none, and nothing inflated is not a stream cut short.
  --
  if coding and coding:find("gzip", 1, true) and #text > 0 then
    local compress = use("/Kosmos/Kits/compress")
    local room = ((sys.info() or {}).pages_free or 16384) * 4096 // 2
    local inflated_now, why = compress.gunzip(text, room)

    if inflated_now then
      how.gzip = #text
      text = inflated_now

      if why then
        how.short = how.short or { got = #inflated_now }
        reason = reason or why
      end
    else
      reason = reason or why
    end
  end

  if key and again and whole() and not ended and not over and not how.short then
    keep(key, conn, stream)
  else
    let_go({ conn = conn, stream = stream })
  end

  how.ended = reason
  return head .. text, nil, how
end

function http.get(address, opts)
  opts = opts or {}

  local parts, bad = address, nil

  if type(address) ~= "table" then parts, bad = http.split(address) end

  if not parts then return nil, bad, {} end

  local name = opts.name or parts.host

  local anyway = opts.anyway

  -- A POST is never sent on a kept connection, nor kept after: a request
  -- that changes something is not one to send twice when a kept connection
  -- turns out to have closed under it.
  local key = opts.method ~= "POST" and not (opts.anchors and #opts.anchors > 0)
              and table.concat({ parts.scheme, parts.hostport, name,
                                 anyway and "anyway" or "checked" }, " ")
              or nil

  -- A kept connection the server has since closed is tried once more on a
  -- new one, which a GET may be.
  local k = key and take_kept(key)

  if k then
    local reply, why, how, again = exchange(parts, opts, k.conn, k.stream, key, true,
                                            { scheme = parts.scheme })

    if not again then return reply, why, how end
  end

  local how = { scheme = parts.scheme }
  local where, wrong = numbers(parts.host)

  if wrong then return nil, wrong, how end

  if not where then
    local found, why, said = netstream.address(parts.host)

    if not found then
      return nil, ("cannot look up %s: %s"):format(parts.host, said or tostring(why)), how
    end

    where = found
  end

  -- At once when something else schedules the waiting: the handshake goes
  -- on while the others' do, and what is written waits in the ring.
  local conn, why, said = fs.connect("/Network", where, parts.port, opts.pause ~= nil)

  if not conn then return nil, said or tostring(why), how end

  local stream = plain(conn)

  if parts.scheme == "https" then
    local secure, why = netstream.start_tls(conn, name, { anchors = opts.anchors,
                                                          insecure = anyway })

    if not secure then
      conn:close()
      return nil, why, how
    end

    stream = secure
  end

  return exchange(parts, opts, conn, stream, key, false, how)
end

--
-- **A form posted** (`docs/mailrework.md` R6, OAuth's token address):
-- `http.post(address, body [, opts])`, `opts.type` the body's type, a
-- form's by default; the same reply, why and how as `http.get`.
--
function http.post(address, body, opts)
  local o = {}

  for k, v in pairs(opts or {}) do o[k] = v end

  o.method, o.body = "POST", tostring(body or "")

  return http.get(address, o)
end

--
-- **Several at once** (`roadmap.md` 6zz g): `http.get_many(addresses [,
-- opts])` -> a list of `{ reply, why, how }` in the same order. An address
-- may be `{ address = "...", headers = { ... } }`, its own headers in
-- place of `opts.headers`: each feed asked for again with what its own
-- server said last time (`newsd`).
--
-- gnu.org's page waited, it did not work: twelve pictures in a row, each a
-- lookup, a connection and a handshake to a server across an ocean, and the
-- processor idle for nine seconds of ten. Here each fetch is `http.get` in a
-- coroutine whose waiting yields the connection it waits on, and one
-- `fs.poll` over all of them wakes whichever have news - so the round trips
-- overlap rather than add up. Eight at a time, as browsers keep to about
-- that many at once; each finishing starts the next.
--
local AT_ONCE = 8

function http.get_many(addresses, opts)
  local results, waiting, queue = {}, {}, {}
  local hz = (sys.info() or {}).tick_hz or 250
  local tick = math.max(1, hz // 10)

  for i, address in ipairs(addresses) do queue[#queue + 1] = { at = i, address = address } end

  -- One step of one fetch: to its next wait, or to its end.
  local function step(job)
    local ok, a, b, c = coroutine.resume(job.co)

    if not ok then
      results[job.at] = { nil, tostring(a), {} }
    elseif coroutine.status(job.co) == "dead" then
      results[job.at] = { a, b, c }
    else
      job.conn = a
      waiting[#waiting + 1] = job
    end
  end

  -- As many running as there is room for: a fetch that ends on its first
  -- step - a name that will not resolve - makes room at once.
  local function fill()
    while #waiting < AT_ONCE and #queue > 0 do
      local job = table.remove(queue, 1)
      local mine = {}

      for k, v in pairs(opts or {}) do mine[k] = v end

      mine.pause = function(conn) coroutine.yield(conn) end

      local address = job.address

      if type(address) == "table" and address.address then
        mine.headers = address.headers or mine.headers
        address = address.address
      end

      job.co = coroutine.create(function() return http.get(address, mine) end)
      step(job)
    end
  end

  fill()

  --
  -- **Stepped by somebody else**: given `opts.pause`, this polls for a tick
  -- rather than a tenth of a second and then calls it - Mail fetching a
  -- message's pictures between its own passes, and back at the next one. Quiet is measured in time, so stepping often gives
  -- nothing up sooner. The poll is not only for the news: it is a word to
  -- the network's server, which says a connection's window again on the pass
  -- a message brings, once its ring has been read (`net.c`,
  -- `window_update`). A client that only read the ring and yielded told it
  -- nothing, and the sender waited for its probe timer.
  --
  local outer = opts and opts.pause

  while #waiting > 0 do
    local conns = {}

    for _, job in ipairs(waiting) do conns[#conns + 1] = job.conn end

    local ready = fs.poll("/Network", conns, {}, nil, outer and 1 or tick) or {}

    if outer then outer() end

    local news = {}

    for _, c in ipairs(ready) do news[c] = true end

    -- A pass with news steps those that have it; a quiet one steps them all,
    -- which is how each counts its own quiet towards giving up.
    local these = waiting
    waiting = {}

    for _, job in ipairs(these) do
      if #ready == 0 or news[job.conn] then
        step(job)
      else
        waiting[#waiting + 1] = job
      end
    end

    fill()
  end

  return results
end

--
-- A reply in parts: the status, the head, and the body.
--
function http.parse(reply)
  local status = tonumber(reply:match("^HTTP/%d%.%d%s+(%d%d%d)")) or 200
  local head = reply:match("^(.-)\r\n\r\n") or ""
  local body = reply:match("\r\n\r\n(.*)$") or reply

  return status, head, body
end

return http
