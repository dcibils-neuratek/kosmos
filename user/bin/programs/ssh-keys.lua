-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: needs ssh
-- kosmos: folders none
-- ssh-keys: the keys that may sign in to this machine over SSH, and its
-- own (`docs/ssh.md`, S4).
--
--   ssh-keys                         the keys let in, and the host key
--   ssh-keys add NAME ssh-ed25519 AAAA... [comment]
--                                    a key let in - the line in a
--                                    `~/.ssh/id_ed25519.pub`, pasted whole
--   ssh-keys remove NAME             by its name, or its fingerprint
--
-- The keyring keeps them, beside the password's seal: public keys, so a
-- machine whose password has not been typed since it started still lets
-- its keys in (decision 4). The Lock page in Preferences shows the same
-- list (S6).

local ssh = use("/Kosmos/Kits/ssh")

if not ssh_door then
  print("ssh-keys: this program has no access to the keyring's ssh door")
  sys.exit(1)
end

local text = tostring(args or "")
local word, rest = text:match("^%s*(%S*)%s*(.-)%s*$")

if word == "" or word == "list" then
  local host, why = ssh.host(ssh_door)

  print("this machine:  " .. tostring(host or why))

  local keys = ssh.keys(ssh_door)

  if #keys == 0 then
    print("no keys yet; `ssh-keys add NAME <line from id_ed25519.pub>` adds one")
  end

  for _, k in ipairs(keys) do
    print(("%-24s %s"):format(k.name, k.fingerprint))
  end

  return
end

if word == "add" then
  local name, line = rest:match("^(%S+)%s+(.+)$")

  if not name then
    print("ssh-keys add NAME ssh-ed25519 AAAA... [comment]")
    sys.exit(1)
  end

  local fingerprint, why = ssh.allow(ssh_door, name, line)

  if not fingerprint then
    print("ssh-keys: " .. why)
    sys.exit(1)
  end

  print(("let in: %s %s"):format(name, fingerprint))
  return
end

if word == "remove" then
  local name, why = ssh.forbid(ssh_door, rest)

  if not name then
    print("ssh-keys: " .. why)
    sys.exit(1)
  end

  print("no longer let in: " .. name)
  return
end

print("ssh-keys [list | add NAME <public key line> | remove NAME]")
sys.exit(1)
