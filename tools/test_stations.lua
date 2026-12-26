-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Station files and the kept list (`user/lib/stations.lua`).
--
-- Usage: lua test_stations.lua [path to stations.lua]

local stations = dofile(arg[1] or "user/lib/stations.lua")
local fails, checks = 0, 0

local function check(got, want, what)
  checks = checks + 1
  if got ~= want then
    fails = fails + 1
    print(("FAIL: %s: %s, not %s"):format(what, tostring(got), tostring(want)))
  end
end

local function flat(list)
  local out = {}
  for _, s in ipairs(list) do out[#out + 1] = s.address .. "|" .. (s.name or "-") end
  return table.concat(out, " ")
end

check(flat(stations.read("[playlist]\r\nNumberOfEntries=2\r\nFile2=https://b.example/two\r\n"
  .. "Title2=Two\r\nFile1=http://a.example:8000/one\r\nTitle1=One = 1\r\nLength1=-1\r\n")),
  "http://a.example:8000/one|One = 1 https://b.example/two|Two", "a .pls")
check(flat(stations.read("\xEF\xBB\xBF[Playlist]\nfile1=http://a.example/x\n")),
  "http://a.example/x|-", "a .pls with a mark and no title")
check(flat(stations.read("#EXTM3U\n#EXTINF:-1,Jazz, all day\nhttp://j.example/s.mp3\n\nhttp://k.example/\n")),
  "http://j.example/s.mp3|Jazz, all day http://k.example/|-", "an .m3u with a name")
check(flat(stations.read("http://j.example/s.mp3")), "http://j.example/s.mp3|-", "an .m3u of one line")
check(flat(stations.read("#EXTINF:1,Gone\nsong.mp3\nhttp://j.example/s\n")),
  "http://j.example/s|-", "a file's name is not given to the next address")
check(flat(stations.read("/etc/passwd\nfile:///x\nftp://x/y\nhttp://\n")), "", "only HTTP addresses")
check(flat(stations.read("<html><body>Not found</body></html>")), "", "a page has no stations")
check(flat(stations.read("")), "", "nothing")

check(stations.is_list("audio/x-mpegurl", "/x"), true, "an m3u's type")
check(stations.is_list("audio/x-scpls; charset=utf-8", "/x"), true, "a pls's type")
check(stations.is_list("audio/mpeg", "/live.m3u"), false, "sound at a name ending in .m3u")
check(stations.is_list("text/plain", "/Live.PLS?id=1"), true, "a .pls sent as text")
check(stations.is_list("text/html", "/live"), false, "a page")
check(stations.is_list(nil, nil), false, "nothing said")

local list = { { address = "http://a.example/x", name = "A\tb\nc" }, { address = "https://b.example/y" } }
check(flat(stations.unpack(stations.pack(list))), "http://a.example/x|A b c https://b.example/y|-",
  "the list kept and read")
check(flat(stations.unpack(stations.pack({}))), "", "an empty list kept")
local kept = stations.unpack(stations.pack({ { address = "http://a.example/x", kind = "Jazz",
                                               sends = "MP3 \u{00b7} 128 kbps" } }))[1]
check(kept.kind, "Jazz", "a station's kind kept")
check(kept.sends, "MP3 \u{00b7} 128 kbps", "what it sends kept")
check(kept.name, nil, "no name kept as none")
check(flat(stations.unpack(nil)), "", "no file")
check(flat(stations.unpack("something else\nhttp://a/\tb\n")), "", "another file")

print(("%s: stations - %d checks, %d failed"):format(fails > 0 and "FAIL" or "PASS", checks, fails))
os.exit(fails == 0)
