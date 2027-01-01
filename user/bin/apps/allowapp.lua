-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies nothing
-- kosmos: icon preferences
-- kosmos: name App Access
-- kosmos: section none
-- kosmos: folders none
-- The question a person answers the first time a program on the disk asks for
-- a folder or a device, and when its files have changed (`docs/security.md`
-- D7). The window manager opens it (`wm/permits.lua`) and takes the answer
-- from this process alone.

local q, err = fs.send("/Running/wm", { type = "permit_asked" })

if not q or not q.ok then
  print("allowapp: " .. tostring(err or (q and q.error)))
  return
end

-- What it wants, in words, and what a yes means.
local DEVICES = {
  camera = { "the camera", "It can then see what the camera sees while it is open." },
  midi = { "your music keyboards", "It can then hear and play them while it is open." },
  bluetooth = { "Bluetooth", "It can then find and use the devices near this computer." },
  tiles = { "maps from the internet", "It can then bring the parts of the map it shows." },
  discovery = { "to see your network", "It can then see the names of the computers and printers on it." },
  sandboxes = { "your sandboxes", "It can then read and change everything in them." },
  models = { "your language models", "It can then read and change them." },
  gpu = { "the graphics chip", "It can then run its own work on it." },
  wifi = { "the Wi-Fi", "It can then see the networks near this computer." },
}

local title, text, yes, no

if q.want == "changed" then
  title = ("%s has changed"):format(q.name)
  text = ("Its files are different from the ones you allowed. If you didn't change them, don't allow it. %s is in %s.")
         :format(q.name, q.path)
  yes, no = "Allow Again", "Open Without Access"
else
  local how, folder = q.want:match("^([rw])/Home/(.+)$")
  local what = folder and ("your %s folder"):format(folder) or (DEVICES[q.want] or { q.want })[1]
  local means = how == "r" and "It can then open everything in that folder. It can't change it."
                or how and "It can then open, change and delete everything in that folder."
                or (DEVICES[q.want] or { "", "" })[2]

  title = ("%s wants %s"):format(q.name, what)
  text = ("%s Kosmos remembers your answer. %s is in %s."):format(means, q.name, q.path)
  no = "Not Now"
end

local win, why = use("/Kosmos/Libraries/question.lua").show("App Access", title, text, function(on)
  local r, refused = fs.send("/Running/wm", { type = "permit_answer", on = on })

  if not (r and r.ok) then print("allowapp: answer refused: " .. tostring(refused or (r and r.error))) end
end, "allowapp", yes, no)

if win then win:run() else print("allowapp: " .. tostring(why)) end
