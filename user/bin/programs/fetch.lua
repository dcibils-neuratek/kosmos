-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- One HTTP request, and whatever comes back - over TLS too.
--
--   fetch https://example.com/
--   fetch http://10.0.2.2:8000/hello
--   fetch https://10.0.2.2:8443/ --name test.local --cacert /Home/ca.der
--   fetch --quiet https://example.com/        the size and the status, no body
--   fetch 10.0.2.2 8000 /                      (the form it had first)
--   fetch --out /Home/Models/m.gguf http://192.168.1.34:47701/m.gguf
--                                              onto the disk as it arrives
--
-- **`--out FILE`, curl's `-o`**: the body written to a file rather than
-- printed, through `download.lua` - a region to the disk, summed on the
-- way, resumed where it was cut - so a file of any size, a model of a
-- gigabyte among them, which a Lua string could not hold.
--
-- **The smallest thing that exercises a whole connection**: open it, send
-- bytes, read bytes, notice the reply end. Telnet needs a person and a
-- keyboard; this needs neither, which is what makes it the thing a test
-- can drive.
--
-- HTTP/1.1 since 30 September, through `http.lua`, which knows where a
-- reply ends from its head - `Content-Length`, or chunks - rather than
-- from the server closing, and keeps the connection for the next request.
--
-- **`https://` through the TLS Kit** (`roadmap.md`, the browser: TLS, step
-- 4): the same request, written into a TLS connection laid over the TCP
-- one, the certificate held to Mozilla's roots and the machine's clock.
-- Two options, named after curl's: `--cacert FILE`, a certificate in DER
-- to trust besides the roots - a test's own authority, or a network's; and
-- `--name NAME`, the name to hold the certificate to and send, for an
-- address given rather than a name.
--
-- The request itself is `http.lua`'s, which the browser goes through too,
-- so the two cannot disagree about what a reply is or whom to trust - the
-- image's roots and `/Home/Preferences/Authorities`.

local words, named, cacert, quiet, out = {}, nil, nil, false, nil
local given = {}

for _, w in ipairs(use("/Kosmos/Libraries/files.lua").words(args)) do given[#given + 1] = w end

do
  local i = 1

  while i <= #given do
    if given[i] == "--name" then
      named, i = given[i + 1], i + 2
    elseif given[i] == "--cacert" then
      cacert, i = given[i + 1], i + 2
    elseif given[i] == "--out" then
      out, i = given[i + 1], i + 2
    elseif given[i] == "--quiet" then
      quiet, i = true, i + 1
    else
      words[#words + 1], i = given[i], i + 1
    end
  end
end

local http = use("/Kosmos/Libraries/http.lua")

--
-- The URL, or the form it had first: an address, a port and a path.
--
local url = words[1] or ""

if not url:match("^%a[%w+.%-]*://") and (words[2] or words[3]) then
  url = ("http://%s:%s%s"):format(url, words[2] or "80", words[3] or "/")
end

if url == "" then
  print("fetch: fetch https://name/path, or fetch <address> [port] [path]")
  return
end

local anchors = {}

if cacert then
  local der = fs.read(cacert)

  if type(der) ~= "string" or der == "" then
    print("fetch: --cacert " .. cacert .. ": no such file")
    return
  end

  anchors[1] = der
end

if out then
  local download = use("/Kosmos/Libraries/download.lua")
  local files = use("/Kosmos/Libraries/files.lua")
  files.make_folder(files.parent(out))   -- where it goes, as a download's folder is made
  local began = sys.ticks()
  local size, sum = download.file(url, out, { name = named, anchors = anchors })

  if not size then
    print("fetch: " .. tostring(sum))
    return
  end

  local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
  local s = math.max((sys.ticks() - began) / hz, 1e-6)
  print(("fetch: %d bytes into %s in %.1f s, %.1f MB a second, SHA-256 %s"):format(
    size, out, s, size / s / 1e6, sum))
  return
end

local reply, why, how = http.get(url, { name = named, anchors = anchors })

if not reply then
  print("fetch: " .. tostring(why))
  return
end

--
-- A connection that ended in an error after bytes came - a TLS one cut off
-- without its close, say - still printed, with why.
--
if how.ended then
  print("fetch: " .. how.ended)
end

if how.short and how.short.want then
  print(("fetch: the reply ends too early: %d of the %d bytes the server said"):format(how.short.got, how.short.want))
elseif how.short then
  print(("fetch: the reply ends too early: %d bytes, without the last chunk"):format(how.short.got))
end

print(("%d bytes"):format(#reply))

if quiet then
  print(reply:match("^[^\r\n]*") or "")
else
  print(reply)
end
