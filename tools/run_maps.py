#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Maps, in the machine (`docs/maps.md`).

**M4 - the window**: `open maps` - Port Alder drawn in the light look the
suite's machine wears, its land and its main roads on the screen in their
colours; the sidebar's button hiding the sidebar and the map taking its
place; the + button zooming in a whole step; and a drag moving the map the
way the pointer went.

**M5 - places**: "market" typed into the search finds Lantern Street
Market first, Return opens its card and centres the map there with names
on it, Save keeps it, and the settings kit's `maps` holds it.

**M6d - the world from the network**: a tile server on this Mac, reached
by the guest as 10.0.2.2, serving Port Alder's tiles by `{z}/{x}/{y}` behind
a TileJSON - what OpenFreeMap does for the planet. Maps is opened on it:
the tiles server reads the TileJSON, fetches the tiles Maps asks for into
`/Home/Cache/Maps/<source>/`, and says they came; zoomed out to 10, where
the region has nothing, the map is drawn from the network alone; a tile
the server has none of is kept as an empty file and not asked for again.

**And a stalled host**: the first ask for the TileJSON is never answered,
and the tiles server is to give up after twenty seconds, say so, and ask
again - before which nothing is fetched at all.

**M6e - places in the world**: the same server on this Mac answers
`/search` as Nominatim does, with a made-up answer. "montevideo", which
Port Alder has no place called, is typed and Return pressed: the tiles
server asks the finder - the words as a query, with the User-Agent naming
Kosmos - writes the JSON into the cache, Maps reads it with `json.lua`,
and Return again takes the map to the first place found, at a zoom by its
rank.

**M3 - the Map Kit inside Kosmos**: Port Alder, carried in the image as
`maps/port-alder.pmtiles`, opened by `use("/Kosmos/Kits/map")`; its header
read; the tile at zoom 16 where Lantern Street Market is decoded; drawn
into a surface in a style of two rules - buildings grey, streets white -
and both colours on it; its labels naming the market; and the projection
there and back.

Usage: run_maps.py IMAGE
"""

import gzip
import http.server
import importlib
import io
import json
import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402
import run_copypicture as C                                 # noqa: E402
import kosmos_vnc as V                                      # noqa: E402
import mapcity                                              # noqa: E402
import scratch                                              # noqa: E402

# The light look's colours, as `maps.lua` draws them.
LAND, MAJOR = (0xf2, 0xef, 0xe9), (0xfd, 0xe8, 0xa8)

KIT = r"""
local map = use("/Kosmos/Kits/map")
local bytes = sys.asset("maps/port-alder.pmtiles")
print("ASSET " .. tostring(bytes and #bytes))
local region, why = map.open(bytes)
if not region then print("OPEN " .. tostring(why)) return end
local i = region:info()
print(("INFO %d %d %.5f %.5f %.5f %.5f"):format(i.min_zoom, i.max_zoom, i.west, i.south, i.east, i.north))
-- Lantern Street Market, leaned as tools/mapcity.py leans the city.
local lon, lat = -0.000234, -0.002961
local x, y = map.project(lon, lat)
local n = 1 << 16
local tx, ty = math.floor(x * n), math.floor(y * n)
local tile, twhy = region:tile(16, tx, ty)
if not tile then print("TILE " .. tostring(twhy)) return end
print(("COUNT %d %d %d"):format(tile:count()))
local style = map.style{ background = 0, rules = {
  { layer = "building", fill = 0x808080, minzoom = 14 },
  { layer = "transportation", classes = "minor,service", line = 0xffffff, width = { 14, 2, 18, 18 } },
} }
local s = gfx.surface{ w = 512, h = 512 }
s:fill(0, 0, 512, 512, 0xff000000)
local t0 = sys.ticks()
local drew = tile:draw(s, 0, 0, 512, 16, style)
local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local grey, white = 0, 0
for py = 0, 511, 4 do
  for px = 0, 511, 4 do
    local c = s:get(px, py) & 0xffffff
    if c == 0x808080 then grey = grey + 1 elseif c == 0xffffff then white = white + 1 end
  end
end
print(("DRAW %d rules, %d grey, %d white, %.1f ms"):format(drew, grey, white, (sys.ticks() - t0) * 1000 / hz))
-- Clipped between pixels, as a tile's edge falls: drawn, not refused.
local clipped, cwhy = pcall(tile.draw, tile, s, 0.5, 0.25, 512, 16, style, 10.5, 20.25, 300.7, 400.2)
print("CLIP " .. (clipped and "drawn" or tostring(cwhy)))
local market
for _, l in ipairs(tile:labels()) do
  if l.name == "Lantern Street Market" then market = l end
end
print("LABEL " .. (market and ("%s %s %.3f %.3f"):format(market.layer, market.class, market.x, market.y) or "none"))
local back_lon, back_lat = map.unproject(x, y)
print(("ROUND %.6f %.6f"):format(back_lon, back_lat))
print("NONE " .. tostring(select(2, region:tile(16, 0, 0))))
"""


# Starlight chosen, as Preferences chooses it (`run_dock.py`'s LOOK).
NIGHT = ('local th = use("/Kosmos/Libraries/ui.lua").theme\n'
         'local look = th.read(use("/Kosmos/Libraries/themes.lua").starlight, "dark")\n'
         'local c = {}\n'
         'for _, k in ipairs(th.tokens) do c[k] = look[k] end\n'
         'local r = fs.send("/Running/wm", { type = "theme", palette = c, fonts = look.fonts })\n'
         'print("LOOK " .. tostring(r and r.ok))\n')


def gz(data):
    buf = io.BytesIO()
    with gzip.GzipFile(fileobj=buf, mode="wb", mtime=0) as f:
        f.write(data)
    return buf.getvalue()


# The densest of Port Alder's tiles at 13, served for the middle of the
# world below the region's own zooms - drawn too large there, which is no
# matter: what is checked is that the network's tile was drawn.
DENSE = max((mapcity.tile_bytes(13, x, y) for x, y in mapcity.tiles_covering(13)), key=len)


# What the world has where Port Alder stands: open sea.
SEA = mapcity.lendelim(3, mapcity.layer_bytes("water", [
    ("polygon", mapcity.geometry("polygon", [[(0, 0), (mapcity.EXTENT, 0), (mapcity.EXTENT, mapcity.EXTENT),
                                              (0, mapcity.EXTENT)]]), {"class": "ocean"})]))


def tile_server():
    """Port Alder below 11 and the sea from there on, by `/t/{z}/{x}/{y}.pbf`, gzipped as a planet's are, behind
    `/tiles.json`; what was asked for, kept."""
    asked, agents = [], []

    class Handler(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *a):
            pass

        def send(self, code, body, kind="application/x-protobuf"):
            self.send_response(code)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            asked.append(self.path)

            if self.path.startswith("/search?"):
                agents.append(self.headers.get("User-Agent", ""))
                # Nominatim's shape, jsonv2; made up, as Port Alder is.
                body = json.dumps([
                    {"place_id": 1, "lat": "-34.9058916", "lon": "-56.1913095",
                     # As Nominatim answers for a city drawn as a boundary.
                     "category": "boundary", "type": "administrative", "place_rank": 16,
                     "addresstype": "city", "name": "Montevideo",
                     "display_name": "Montevideo, Uruguay"},
                    {"place_id": 2, "lat": "-34.83", "lon": "-56.01",
                     "category": "aeroway", "type": "aerodrome", "place_rank": 30,
                     "addresstype": "aeroway", "name": "Carrasco",
                     "display_name": "Carrasco, Canelones, Uruguay"},
                ]).encode()
                return self.send(200, body, "application/json")

            if self.path == "/tiles.json":
                # The first ask is never answered, as a stalled host does:
                # the tiles server is to give up after twenty seconds, say
                # so, and ask again (the M700, 8 October, waited forever).
                if asked.count("/tiles.json") == 1:
                    time.sleep(45)
                    return
                # As slow as a server across the world, so Maps draws again
                # before its tiles can be fetched - and a frame that took
                # back what the last one asked for would be seen.
                time.sleep(3)
                port = self.server.server_address[1]
                body = ('{"tilejson": "3.0.0", "tiles": ["http://10.0.2.2:%d/t/{z}/{x}/{y}.pbf"],'
                        ' "minzoom": 0, "maxzoom": 14}' % port).encode()
                return self.send(200, body, "application/json")

            m = re.match(r"/t/(\d+)/(\d+)/(\d+)\.pbf$", self.path)

            if not m:
                return self.send(404, b"", "text/plain")

            z, x, y = (int(v) for v in m.groups())
            n = 1 << z

            if z >= mapcity.MINZOOM:
                data = SEA
            elif x in (n // 2 - 1, n // 2) and y == n // 2:
                # The row south of the equator, where Port Alder is; the
                # row north of it has nothing - the sea, a 404.
                data = DENSE
            else:
                data = b""

            if not data:
                return self.send(404, b"", "text/plain")

            self.send(200, gz(data))

    httpd = http.server.ThreadingHTTPServer(("0.0.0.0", 0), Handler)
    import threading
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    return httpd, asked, agents


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/kosmos.elf"
    httpd, asked, agents = tile_server()

    # A disk, as a machine has: the map's cache is the disk server's to keep,
    # and a `/Home` held in memory has no disk server behind it.
    disk = os.path.join(scratch.directory("maps"), "disk.img")
    subprocess.run([os.path.join(os.path.dirname(HERE), "build", "host", "lua"),
                    os.path.join(HERE, "kfs.lua"), "create", disk, "32"],
                   check=True, capture_output=True, cwd=os.path.dirname(HERE))
    os.environ["KOSMOS_DISK"] = disk
    importlib.reload(R)
    source = "http://10.0.2.2:%d/tiles.json" % httpd.server_address[1]
    finder = "http://10.0.2.2:%d/search" % httpd.server_address[1]
    telnet, web = scratch.port(), scratch.port()
    guest = S.boot(image, telnet, web, extra=["-fw_cfg", "name=opt/kosmos/cliptest,string=1"])
    fails, said = [], {}

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        session.put(KIT.encode(), "/Temporary/kit.lua")
        said["kit"] = session.run("/Temporary/kit.lua").decode(errors="replace")

        # ---- M4: the window ----
        mark = len(guest.seen)
        session.run("open maps --source " + source + " --finder " + finder)
        placed = guest.wait_for_line("wm: window Maps at ", "the Maps window", mark)
        controls = guest.wait_for_line("maps: controls ", "the Maps controls", mark)
        said["first"] = guest.wait_for_line("maps: at ", "the first map drawn", mark)
        said["net"] = guest.wait_for_line("maps: tiles from ", "the tiles' source", mark)
        # Its line can be cut by another's on the same console, so the
        # address is looked for in all that was said, not in the one line.
        guest.wait_for("tiles: the source's tiles are at ", "the TileJSON read")
        said["came"] = guest.wait_for_line("tiles came, ", "the first tiles come", mark)
        said["stalled"] = "the source did not answer within twenty seconds" in guest.seen[mark:]
        said["template"] = guest.seen[mark:]
        time.sleep(2)
        wx, wy, ww, wh = (int(v) for v in re.match(r"(\d+),(\d+) (\d+)x(\d+)", placed).groups())
        width, height, _ = R.parse_ppm(guest.screendump())

        def at(name, text):
            m = re.search(name + r" (\d+),(\d+)", text)
            return (int(m.group(1)), int(m.group(2))) if m else None

        def click(x, y):
            guest.mouse_to(*R._to_tablet(wx + x, wy + y, width, height))
            time.sleep(0.3)
            guest.mouse_button(True)
            time.sleep(0.2)
            guest.mouse_button(False)
            time.sleep(0.5)

        def colours_in(x0, y0, x1, y1):
            _, _, pick = R.pixel_reader(guest.screendump())
            land = major = 0
            for y in range(wy + y0, wy + y1, 3):
                for x in range(wx + x0, wx + x1, 3):
                    c = pick(x, y)
                    land += c == LAND
                    major += c == MAJOR
            return land, major

        # The window kept as it looked, for whoever reads the run after.
        w_, h_, rgb_ = R.parse_ppm(guest.screendump())
        rows_ = [rgb_[((y_ * w_) + wx) * 3:((y_ * w_) + wx + ww) * 3]
                 for y_ in range(wy, min(h_, wy + wh))]
        os.makedirs(os.path.join(os.path.dirname(HERE), "build", "maps"), exist_ok=True)
        V.png(os.path.join(os.path.dirname(HERE), "build", "maps", "maps.png"), ww, len(rows_),
              b"".join(rows_))

        mapbox = re.search(r"map (\d+),(\d+) (\d+)x(\d+)", controls)
        mx, my, mw, mh = (int(v) for v in mapbox.groups())
        said["drawn"] = colours_in(mx + 10, my + 10, mx + mw - 10, my + mh - 10)

        # Copy with the search not in hand: the map as a picture, held to the
        # screen's, but where the zoom buttons are drawn over it.
        # And with every tile in, and drawn.
        guest.wait_for(" in all, 0 to come", "the last tile")
        guest.wait_for_line("maps: at ", "the map drawn with it",
                            guest.seen.rfind(" in all, 0 to come"))
        said["over the sea"] = colours_in(mx + 10, my + 10, mx + mw - 10, my + mh - 10)
        guest.sendkey("esc")
        mark = len(guest.seen)
        guest.sendkey("ctrl-c")
        guest.wait_for_line("maps: copied the map, done", "the map copied", mark)
        got = C.on_the_clipboard(session)
        _, _, pick = R.pixel_reader(guest.screendump())
        said["copied"] = got and (got[0], got[1]) + C.held_to_screen(got, pick, wx + mx, wy + my)

        if not got or got[:2] != (mw, mh) or said["copied"][2] > 4 or said["copied"][3] < 2:
            fails.append("the map copied is not the map shown: %r, the map %dx%d"
                         % (said["copied"], mw, mh))

        # The sidebar's button: hidden, and the map where it was.
        side = at("sidebar", controls)
        mark = len(guest.seen)
        click(side[0] + 13, side[1] + 13)
        said["hidden"] = guest.wait_for_line("maps: sidebar ", "the sidebar's button", mark)
        said["controls2"] = guest.wait_for_line("maps: controls ", "the controls again", mark)
        time.sleep(2)
        said["under"] = colours_in(20, my + 60, mx - 20, my + 300)

        # Zoom in, by its button.
        zin = at("zoom in", said["controls2"])
        mark = len(guest.seen)
        click(zin[0] + 20, zin[1] + 20)
        said["zoomed"] = guest.wait_for_line("maps: at ", "zoomed in", mark)

        # A drag, 200 to the right: the map moves with the pointer, so its
        # centre goes west.
        m2 = re.search(r"map (\d+),(\d+) (\d+)x(\d+)", said["controls2"])
        cx0 = int(m2.group(1)) + int(m2.group(3)) // 2
        cy0 = int(m2.group(2)) + int(m2.group(4)) // 2
        mark = len(guest.seen)
        guest.mouse_to(*R._to_tablet(wx + cx0, wy + cy0, width, height))
        time.sleep(0.3)
        guest.mouse_button(True)
        for k in range(1, 9):
            guest.mouse_to(*R._to_tablet(wx + cx0 + 25 * k, wy + cy0, width, height))
            time.sleep(0.25)
        guest.mouse_button(False)
        said["dragged"] = guest.wait_for_line("maps: at ", "dragged", mark)
        said["drag_frames"] = re.findall(r"maps: a drag, ([^\r\n]*)", guest.seen[mark:])

        # **A drag moves the kept map and draws only what came into view**
        # (the card "dragging feels sluggish"): what it shows must be the
        # map drawn whole. Zoomed in a step and out again - the same place,
        # drawn whole - and the map's pixels held to the dragged ones.
        time.sleep(1.5)
        mx_, my_, mw_, mh_ = (int(v) for v in m2.groups())
        _, _, after_drag = R.parse_ppm(guest.screendump())
        mark = len(guest.seen)
        guest.sendkey("equal")
        guest.wait_for_line("maps: at ", "zoomed in to look again", mark)
        mark = len(guest.seen)
        guest.sendkey("minus")
        guest.wait_for_line("maps: at ", "and out again", mark)
        time.sleep(1.5)
        _, _, whole = R.parse_ppm(guest.screendump())
        same = total = 0
        for y_ in range(wy + my_ + 4, wy + my_ + mh_ - 4, 3):
            for x_ in range(wx + mx_ + 4, wx + mx_ + mw_ - 4, 3):
                at_ = (y_ * width + x_) * 3
                total += 1
                same += after_drag[at_:at_ + 3] == whole[at_:at_ + 3]
        said["drag_same"] = same / max(1, total)

        # ---- M5: search, the card, Save ----
        # The sidebar back first, then the search field pressed and typed in.
        click(side[0] + 13, side[1] + 13)
        time.sleep(2)
        srch = at("search", controls)
        mark = len(guest.seen)
        click(srch[0] + 60, srch[1] + 18)
        for k in "market":
            guest.sendkey(k)
            time.sleep(0.4)
        found = guest.wait_for_line('maps: search "market"', "the search", mark)
        time.sleep(1)
        guest._read_available()
        said["found"] = re.findall(r'maps: search "market", (.*)', guest.seen[mark:])[-1:]
        mark = len(guest.seen)
        guest.sendkey("ret")
        said["card"] = guest.wait_for_line("maps: card ", "the card", mark)
        buttons = guest.wait_for_line("maps: card buttons ", "the card's buttons", mark)
        said["there"] = guest.wait_for_line("maps: at ", "the map at the place", mark)
        time.sleep(2)
        save = at("save", buttons)
        mark = len(guest.seen)
        click(save[0] + 20, save[1] + 15)
        said["saved"] = guest.wait_for_line("maps: saved ", "Save", mark)
        time.sleep(1)
        said["kept"] = session.run("cat /Home/Preferences/maps").decode(errors="replace")
        w_, h_, rgb_ = R.parse_ppm(guest.screendump())
        rows_ = [rgb_[((y_ * w_) + wx) * 3:((y_ * w_) + wx + ww) * 3]
                 for y_ in range(wy, min(h_, wy + wh))]
        V.png(os.path.join(os.path.dirname(HERE), "build", "maps", "card.png"), ww, len(rows_),
              b"".join(rows_))

        # ---- M6d: out to 10, where only the network has the world ----
        guest.sendkey("esc")
        time.sleep(0.5)
        mark = len(guest.seen)
        # Out a step at a time until the map says 10, each step waited for:
        # eight presses counted from where the card left it overshot to 8
        # under a loaded gate, and 10's tiles were never waited for there.
        for _ in range(12):
            guest._read_available()
            zooms = re.findall(r"maps: at \S+ \S+, zoom ([\d.]+)", guest.seen[mark:])
            if zooms and float(zooms[-1]) <= 10.0:
                break
            was = zooms[-1] if zooms else None
            seen = len(guest.seen)
            guest.sendkey("minus")
            step_by = time.time() + 15
            while time.time() < step_by:            # a frame drawn at another zoom
                guest._read_available()
                now = re.findall(r"maps: at \S+ \S+, zoom ([\d.]+)", guest.seen[seen:])
                if any(z != was for z in now):
                    break
                time.sleep(0.1)
        out_at = mark
        deadline = time.time() + 60
        said["ten"] = ""
        while time.time() < deadline:
            guest._read_available()
            tens = re.findall(r"maps: at (\S+ \S+, zoom 10\.00, \d+ tiles[^\n]*)", guest.seen[out_at:])
            if tens and int(re.search(r"(\d+) tiles", tens[-1]).group(1)) > 0:
                said["ten"] = tens[-1]
                break
            time.sleep(0.5)
        if not said["ten"]:
            said["ten"] = " | ".join(re.findall(r"maps: [^\n]*", guest.seen[out_at:])[-6:])
        key = re.search(r"into (/Home/Cache/Maps/[0-9a-f]{16})", said.get("net", ""))
        folder = key.group(1) if key else "/Home/Cache/Maps/none"
        said["ls14"] = session.run("ls " + folder + "/14").decode(errors="replace")
        said["ls10"] = session.run("ls " + folder + "/10").decode(errors="replace")
        w_, h_, rgb_ = R.parse_ppm(guest.screendump())
        rows_ = [rgb_[((y_ * w_) + wx) * 3:((y_ * w_) + wx + ww) * 3]
                 for y_ in range(wy, min(h_, wy + wh))]
        V.png(os.path.join(os.path.dirname(HERE), "build", "maps", "world.png"), ww, len(rows_),
              b"".join(rows_))

        # ---- M6e: a place in the world, by name ----
        # The click puts the caret where it lands, inside "market" (the
        # field is the kit's since 6 December 2026): End, then the
        # Backspaces take the whole word.
        click(srch[0] + 60, srch[1] + 18)
        guest.sendkey("end")
        time.sleep(0.2)
        for _ in range(8):
            guest.sendkey("backspace")
            time.sleep(0.2)
        mark = len(guest.seen)
        for k in "montevideo":
            guest.sendkey(k)
            time.sleep(0.4)
        guest.wait_for_line('maps: search "montevideo", 0 found', "montevideo typed", mark)
        time.sleep(0.5)
        guest.sendkey("ret")
        said["world"] = guest.wait_for_line("maps: searching the world for ", "the search asked", mark)
        guest.wait_for_line("found in the world", "the world's answer", mark)
        said["worldfound"] = (re.findall(r"maps: (\d+ found in the world[^\r\n]*)",
                                         guest.seen[mark:]) or [""])[-1]
        time.sleep(1)
        mark = len(guest.seen)
        guest.sendkey("ret")
        said["worldcard"] = guest.wait_for_line("maps: card ", "the world's place's card", mark)
        said["worldat"] = guest.wait_for_line("maps: at ", "the map at the world's place", mark)

        # An Escape alone is answered when it is pressed, not at the next key.
        click(srch[0] + 60, srch[1] + 18)
        time.sleep(0.5)
        mark = len(guest.seen)
        guest.sendkey("esc")
        said["esc"] = guest.wait_for_line("maps: search left", "the search's Escape", mark)

        # ---- the look: Starlight chosen, and the map goes dark with it ----
        session.put(NIGHT.encode(), "/Temporary/night.lua")
        mark = len(guest.seen)
        said["night"] = session.run("/Temporary/night.lua").decode(errors="replace")
        said["dark"] = guest.wait_for_line("maps: the map is ", "the map told the look", mark)
    finally:
        guest.close()
        httpd.shutdown()

    out = said.get("kit", "")
    asset = re.search(r"ASSET (\d+)", out)
    info = re.search(r"INFO (\d+) (\d+) (\S+) (\S+) (\S+) (\S+)", out)
    count = re.search(r"COUNT (\d+) (\d+) (\d+)", out)
    draw = re.search(r"DRAW (\d+) rules, (\d+) grey, (\d+) white", out)
    label = re.search(r"LABEL poi marketplace ([\d.]+) ([\d.]+)", out)
    round_ = re.search(r"ROUND (\S+) (\S+)", out)

    if not asset or int(asset.group(1)) < 50000:
        fails.append("Port Alder is not in the image as maps/port-alder.pmtiles: %r" % out[:300])

    if not info or (info.group(1), info.group(2)) != ("11", "16") \
            or not float(info.group(3)) < 0 < float(info.group(5)):
        fails.append("the region's header is not Port Alder's, zooms 11 to 16 round Null Island: %r"
                     % out[:400])

    if not count or int(count.group(1)) < 50:
        fails.append("the market's tile at zoom 16 decoded to too little: %r" % out[:400])

    if not draw or int(draw.group(1)) != 2 or int(draw.group(2)) < 300 or int(draw.group(3)) < 100:
        fails.append("the tile was not drawn - grey buildings and white streets on the surface: %r"
                     % (draw and draw.group(0)))

    if not label:
        fails.append("the tile's labels do not name Lantern Street Market a marketplace: %r" % out[:500])

    if not round_ or abs(float(round_.group(1)) + 0.000234) > 1e-6 \
            or abs(float(round_.group(2)) + 0.002961) > 1e-6:
        fails.append("the projection there and back is not where it started: %r"
                     % (round_ and round_.group(0)))

    if "CLIP drawn" not in out:
        fails.append("a tile clipped between pixels was not drawn: %r"
                     % (re.findall(r"CLIP [^\n]*", out) or [out[-200:]]))

    if "NONE no such tile" not in out:
        fails.append("a tile off the region was not refused as no such tile: %r" % out[-200:])

    first = re.match(r"(\S+) (\S+), zoom ([\d.]+), (\d+) tiles", said.get("first", ""))
    land, major = said.get("drawn", (0, 0))

    if not first or int(first.group(4)) < 2 or land < 1000 or major < 50:
        fails.append("Maps did not open with Port Alder drawn - its land and main roads in "
                     "their colours: %r, %d land, %d main road" % (said.get("first"), land, major))

    if said.get("over the sea", (0, 0))[0] < 1000:
        fails.append("Port Alder's land was not drawn over the world's sea: %d of land"
                     % said.get("over the sea", (0, 0))[0])

    under_land, _ = said.get("under", (0, 0))

    if (said.get("hidden") or "").strip() != "hidden" or under_land < 200:
        fails.append("the sidebar's button did not hide the sidebar and give its room to the "
                     "map: %r, %d of land where it was" % (said.get("hidden"), under_land))

    zoomed = re.match(r"\S+ \S+, zoom ([\d.]+)", said.get("zoomed", ""))

    if not first or not zoomed or abs(float(zoomed.group(1)) - float(first.group(3)) - 1) > 0.01:
        fails.append("the + button did not zoom in a whole step: %r then %r"
                     % (said.get("first"), said.get("zoomed")))

    # The dragged map, the map drawn whole: nearly every pixel the same - a
    # name may sit a pixel apart, the map is moved by whole pixels.
    if said.get("drag_same", 0) < 0.97:
        fails.append("the map after a drag is not the map drawn whole there: %.1f%% the same "
                     "(%r)" % (100 * said.get("drag_same", 0), said.get("drag_frames")))

    dragged = re.match(r"(\S+) (\S+), zoom", said.get("dragged", ""))

    if not zoomed or not dragged or not float(dragged.group(1)) < float(said["zoomed"].split()[0]):
        fails.append("a drag to the right did not move the map west: %r then %r"
                     % (said.get("zoomed"), said.get("dragged")))

    found = (said.get("found") or [""])[0].strip()

    if not found.endswith("first Lantern Street Market") or not re.match(r"[2-9] found", found):
        fails.append('"market" typed into the search did not find Lantern Street Market first '
                     "among two or more: %r" % found)

    there = re.match(r"\S+ \S+, zoom ([\d.]+), \d+ tiles in [\d.]+ ms, (\d+) names",
                     said.get("there", ""))

    if (said.get("card") or "").strip() != "Lantern Street Market" or not there \
            or float(there.group(1)) < 16 or int(there.group(2)) < 3:
        fails.append("Return did not open the market's card with the map there at 16 and names "
                     "on it: %r, %r" % (said.get("card"), said.get("there")))

    if (said.get("saved") or "").strip() != "Lantern Street Market" \
            or "Lantern Street Market" not in said.get("kept", ""):
        fails.append("Save did not keep the market in the settings kit's maps: %r, %r"
                     % (said.get("saved"), said.get("kept", "")[:300]))

    # ---- M6d ----
    if "/t/{z}/{x}/{y}.pbf" not in said.get("template", "") or "/tiles.json" not in asked:
        fails.append("the tiles server did not read the source's TileJSON for its tiles' "
                     "address: %r, asked %r" % (said.get("template"), asked[:3]))

    if not re.search(r"into /Home/Cache/Maps/[0-9a-f]{16}$", said.get("net", "").strip()):
        fails.append("Maps did not set its source and learn its cache folder: %r" % said.get("net"))

    fourteen = [a for a in asked if a.startswith("/t/14/")]
    came = re.match(r"\s*(\d+) in all", said.get("came", ""))

    if not fourteen or not came or int(came.group(1)) < 1 \
            or not re.search(r"\d+-\d+\.pbf", said.get("ls14", "")):
        fails.append("the tiles Maps asked for at 14 were not fetched into the cache and said "
                     "to have come: %d asked at 14, %r, %r" % (len(fourteen), said.get("came"),
                                                              said.get("ls14", "")[:300]))

    if not re.search(r"zoom 10\.00, [1-9]\d* tiles", said.get("ten", "")):
        fails.append("out at 10, below the region's zooms, nothing was drawn from the "
                     "network: %r" % said.get("ten"))

    # A tile the source has none of: an empty file, asked for once.
    empty = re.findall(r"(\d+-\d+)\.pbf", said.get("ls10", ""))
    sea = [a for a in asked if a.startswith("/t/10/")]
    once = len(sea) == len(set(sea))

    if not re.search(r"\b0\s+\S*\s*\d+-\d+\.pbf|\d+-\d+\.pbf\s+0\b", said.get("ls10", "")) \
            or not once:
        fails.append("a tile the source has none of was not kept as an empty file, asked for "
                     "once: %r, asked %r" % (said.get("ls10", "")[:400], sea[:12]))

    if not said.get("stalled") or asked.count("/tiles.json") < 2:
        fails.append("a source that never answered was not given up after twenty seconds and "
                     "asked again: %r, %d asks" % (said.get("stalled"), asked.count("/tiles.json")))

    # ---- M6e ----
    searches = [a for a in asked if a.startswith("/search?")]

    if not searches or "q=montevideo" not in searches[-1] or "format=jsonv2" not in searches[-1] \
            or not agents or not agents[-1].startswith("Kosmos/"):
        fails.append("the finder was not asked for montevideo as Nominatim is, naming Kosmos: "
                     "%r, %r" % (searches[-1:], agents[-1:]))

    if not re.match(r"\s*2 found in the world, first Montevideo \(City \S+ Uruguay\)",
                    said.get("worldfound", "")):
        fails.append("the finder's answer was not read into two places, Montevideo first, a "
                     "city in Uruguay: %r" % said.get("worldfound"))

    at_ = re.match(r"(\S+) (\S+), zoom ([\d.]+)", said.get("worldat", ""))

    if (said.get("worldcard") or "").strip() != "Montevideo" or not at_ \
            or abs(float(at_.group(1)) + 56.19131) > 0.001 \
            or abs(float(at_.group(2)) + 34.90589) > 0.001 or float(at_.group(3)) != 12:
        fails.append("Return did not take the map to Montevideo at 12, a city's zoom: %r, %r"
                     % (said.get("worldcard"), said.get("worldat")))

    if (said.get("dark") or "").strip() != "dark" or "LOOK true" not in said.get("night", ""):
        fails.append("Starlight chosen, the map did not go dark with it: %r, %r"
                     % (said.get("night", "")[-100:], said.get("dark")))

    if said.get("esc") is None:
        fails.append("an Escape alone in the search waited for the next key")

    checks = 28

    if fails:
        print("FAIL: %d of %d checks on Maps:" % (len(fails), checks))

        for f in fails:
            print("  " + f)

        return 1

    timing = re.search(r"DRAW .*, ([\d.]+) ms", out)
    print("PASS: %d checks on Maps (M3: Port Alder carried in the image and opened by the "
          "Map Kit, its header, the market's tile at zoom 16 decoded, drawn in a style of "
          "two rules%s, labelled, the projection there and back, a tile off the region refused; "
          "M4: the window opened with the city drawn, the sidebar's button hiding it, + zooming "
          "a step, a drag moving the map and what it shows the map drawn whole there; M5: a search finding the market, its card opened "
          "with names on the map, Save keeping it; M6d: a TileJSON read, %d tiles fetched "
          "into /Home/Cache/Maps and said to have come, the world at 10 drawn from the "
          "network alone, a tile with nothing in it kept empty and asked for once; M6e: "
          "a place in the world found by name, read and gone to)"
          % (checks, (" in " + timing.group(1) + " ms") if timing else "",
             len([a for a in asked if a.startswith("/t/")])))
    return 0


if __name__ == "__main__":
    sys.exit(main())
