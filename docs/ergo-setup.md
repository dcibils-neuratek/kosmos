# Setting up the Kosmos network on Ergo

This guide puts the Kosmos IRC network on a rented Linux machine. Chat
connects to it by default and joins `#kosmos` and `#ideas` (`docs/irc.md`,
C5). The server is [Ergo](https://ergo.chat), one program with its own
accounts, history and services, so there is nothing else to install.

You need three things before you start:

- a small VPS running Debian 12 or 13, with its IP address and root login
  from the provider (1 CPU and 1 GB of memory is plenty);
- a domain you control, where you can add a DNS record;
- your Mac, with a terminal.

The files this guide copies to the server are in `tools/ergo/` in the
repository:

| File | What it is |
|---|---|
| `ircd.yaml` | Ergo's configuration: Ergo 2.19.1's default, with each Kosmos change marked `Kosmos:` |
| `ircd.motd` | The rules, shown to everyone who connects |
| `ergo.service` | The systemd unit that keeps Ergo running |
| `install-ergo-certificates` | certbot's hook, which hands Ergo a renewed certificate |
| `backup-ergo` | The nightly copy of the accounts database |

Throughout, `irc.example.org` stands for your server's name and
`203.0.113.7` for its IP address. Replace both with your own.

Where a step says *not checked*, I wrote it from general knowledge and did
not find it in Ergo's documentation. Everything else was checked against
Ergo 2.19.1's `default.yaml`, `MANUAL.md` and `USERGUIDE.md`.

## 1. Make an SSH key on your Mac

An SSH key lets you log in without a password, and lets the server refuse
passwords from everyone else. If `~/.ssh/id_ed25519.pub` already exists on
your Mac, skip to step 2.

```
ssh-keygen -t ed25519
```

Press Return to accept the file name, then choose a passphrase. The key
stays on your Mac; only the `.pub` half is ever copied anywhere.

## 2. Log in and put your key on the server

Many providers ask for your public key when the machine is created. If yours
did, you can already log in as root with the key. If not, copy it over with
the root password the provider gave you:

```
ssh-copy-id root@203.0.113.7
ssh root@203.0.113.7
```

Now make an account of your own, so you stop working as root:

```
adduser diego
usermod -aG sudo diego
mkdir -p /home/diego/.ssh
cp /root/.ssh/authorized_keys /home/diego/.ssh/
chown -R diego:diego /home/diego/.ssh
chmod 700 /home/diego/.ssh
chmod 600 /home/diego/.ssh/authorized_keys
```

Open a **second** terminal on your Mac and check that this works before you
go on:

```
ssh diego@203.0.113.7
sudo whoami
```

It should print `root`. Keep that second window open. From here on, every
command runs in it.

## 3. Turn off password logins

With the key working, nobody needs a password to reach this machine.
Write a small file that says so:

```
sudo tee /etc/ssh/sshd_config.d/kosmos.conf <<'EOF'
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
EOF
sudo systemctl reload ssh
```

Then open a third terminal and log in again with `ssh diego@203.0.113.7`.
If it works, close the first window. If it does not, the window you still
have open can undo the file.

## 4. Keep the machine up to date

```
sudo apt update
sudo apt full-upgrade
sudo apt install unattended-upgrades
sudo dpkg-reconfigure -plow unattended-upgrades
```

Answer *Yes*. Debian then installs security fixes by itself every day.

## 5. Turn on the firewall

Three ports are open, and nothing else: 22 for SSH, 6697 for IRC over TLS,
and 80, which certbot uses for a few seconds every couple of months to prove
you own the name.

```
sudo apt install ufw
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow 22/tcp
sudo ufw allow 6697/tcp
sudo ufw allow 80/tcp
sudo ufw enable
sudo ufw status
```

Ergo also listens on 6667 without encryption, but only on the machine itself
(`127.0.0.1`), so the firewall never has to let it in.

## 6. Point the name at the server

At your domain's DNS provider, add an **A** record: name `irc`, value
`203.0.113.7`. If the VPS has an IPv6 address, add an **AAAA** record for it
as well. Wait until it answers from your Mac:

```
dig +short irc.example.org
```

## 7. Make Ergo's user

Ergo runs as a user of its own that can read nothing but its own folder.
These are the manual's commands:

```
sudo adduser --system --group --home=/home/ergo ergo
sudo chmod 0700 /home/ergo
```

## 8. Download Ergo and check it

The current release is **2.19.1**, published on 5 August 2026. Its page is
<https://github.com/ergochat/ergo/releases/tag/v2.19.1>. Download the
archive for the machine and the list of checksums the release carries:

```
cd /tmp
wget https://github.com/ergochat/ergo/releases/download/v2.19.1/ergo-2.19.1-linux-x86_64.tar.gz
wget https://github.com/ergochat/ergo/releases/download/v2.19.1/ergo-2.19.1-checksums.txt
sha256sum -c --ignore-missing ergo-2.19.1-checksums.txt
```

The last command must print `ergo-2.19.1-linux-x86_64.tar.gz: OK`. If it
prints anything else, stop: the file is not the one the Ergo developers
published. Delete it and download it again.

On an ARM VPS, use `ergo-2.19.1-linux-arm64.tar.gz` instead.

The release also has a signature for the checksum list,
`ergo-2.19.1-checksums.txt.sig`. Checking it needs the Ergo developers'
signing key, and I did not find where they publish it (*not checked*). The
checksum alone proves the file arrived intact from GitHub's release page.

Unpack it:

```
tar xzf ergo-2.19.1-linux-x86_64.tar.gz
ls
```

The archive unpacks into a folder of its own; `ls` shows its name, which I
expect to be `ergo-2.19.1-linux-x86_64` (*not checked*). Copy the program
out of it:

```
sudo install -o ergo -g ergo -m 0755 ergo-2.19.1-linux-x86_64/ergo /home/ergo/ergo
```

## 9. Copy the configuration and choose the operator password

From your Mac, in the repository, send the files across:

```
scp tools/ergo/ircd.yaml tools/ergo/ircd.motd tools/ergo/install-ergo-certificates \
    tools/ergo/backup-ergo tools/ergo/ergo.service diego@203.0.113.7:/tmp/
```

On the server, move the two Ergo reads into its folder:

```
sudo install -o ergo -g ergo -m 0600 /tmp/ircd.yaml /home/ergo/ircd.yaml
sudo install -o ergo -g ergo -m 0644 /tmp/ircd.motd /home/ergo/ircd.motd
```

The operator is the person who can ban and suspend. Choose a long password,
then let Ergo turn it into a hash:

```
sudo -u ergo /home/ergo/ergo genpasswd
```

Type the password twice. It prints a line starting with `$2a$`. Now edit the
configuration:

```
sudo -u ergo nano /home/ergo/ircd.yaml
```

and change the two places marked `TODO(Diego)`:

1. `server:` → `name: irc.kosmos.example` becomes `name: irc.example.org`.
2. `opers:` → `admin:` → `password:` becomes the hash you just made, in
   double quotes.

Save with Control-O and leave with Control-X. The password itself is never
written anywhere; keep it in Passwords.

## 10. Get a certificate

The certificate is what lets Chat check it is talking to your server. It
comes free from Let's Encrypt, through certbot. These are the manual's
commands for a machine with no web server:

```
sudo apt install certbot
sudo certbot certonly --standalone --preferred-challenges http -d irc.example.org
```

Give it your email address when it asks, and agree to the terms. The
certificate lands in `/etc/letsencrypt/live/irc.example.org/`, readable only
by root.

Ergo cannot read root's files, so a hook copies them to Ergo's folder after
every renewal. Edit the hook's `DOMAIN` line to your name, then install it
where certbot looks:

```
nano /tmp/install-ergo-certificates
sudo install -m 0755 /tmp/install-ergo-certificates \
    /etc/letsencrypt/renewal-hooks/deploy/install-ergo-certificates
sudo /etc/letsencrypt/renewal-hooks/deploy/install-ergo-certificates
ls -l /home/ergo
```

Run by hand like this, the hook installs the first certificate:
`fullchain.pem` and `privkey.pem` should now be in `/home/ergo`, owned by
`ergo`. Debian's certbot package renews by itself on a timer
(`systemctl list-timers | grep certbot`; *not checked* against Ergo's
documentation, which leaves renewal to certbot).

## 11. Start Ergo as a service

```
sudo install -m 0644 /tmp/ergo.service /etc/systemd/system/ergo.service
sudo systemctl daemon-reload
sudo systemctl enable ergo.service
sudo systemctl start ergo.service
sudo systemctl status ergo.service
```

It should say `active (running)`. If not, Ergo says why in the journal:

```
sudo journalctl -u ergo -n 50
```

The usual reasons are a mistake in `ircd.yaml` (Ergo names the line) and a
certificate it cannot read (step 10).

After any change to `ircd.yaml` or `ircd.motd`, `sudo systemctl reload ergo`
reads them again without dropping anybody.

## 12. Check it from your Mac

```
openssl s_client -connect irc.example.org:6697 -servername irc.example.org </dev/null
```

Near the top it should say `Verify return code: 0 (ok)`. Then connect with
Kosmos's Chat, or any IRC client, to `irc.example.org` port 6697 with TLS
on.

## 13. Make your account and register the two rooms

Connect with a client as the nickname you want to own, then:

```
/msg NickServ register <a password>
/join #kosmos
/msg ChanServ register #kosmos
/join #ideas
/msg ChanServ register #ideas
```

Registering a room makes your account its founder: whoever holds the room
when you are away, `/msg ChanServ op #kosmos` gives it back to you. Ergo
cannot register rooms from its configuration file; this has to be done once,
by hand, like this.

Set the rooms' topics while you are there:

```
/topic #kosmos Talk about Kosmos: using it, building it, asking
/topic #ideas What Kosmos should do next
```

## 14. Become an operator, and deal with trouble

Operator powers are off until you ask for them:

```
/oper admin <the password from step 9>
```

The manual's workflow for someone abusing the network:

1. `/UBAN INFO <nickname>` says who they are and where they connect from.
2. If they are signed in, `/UBAN ADD <account>` suspends the account and
   disconnects them.
3. If they are not, or if one address is making account after account,
   `/UBAN ADD <ip or network>` bans the address for a while.
4. During a flood of new accounts, `/DEFCON 4` stops registrations for a
   while. `/DEFCON 2` makes every new connection sign in first, which shuts
   out new people as well, so it is the last resort.

`/HELPOP UBAN` and `/HELPOP DEFCON` give the full commands, including how to
lift a ban and how to go back to normal.

Inside one room, a room operator does not need server powers:
`/msg ChanServ HOWTOBAN #kosmos <nickname>` suggests the right ban.

Private messages need an account on this network (`default-user-modes: +iR`
in `ircd.yaml`). A spam bot that has not registered cannot message anyone,
and registering is limited to ten accounts an hour across the server.
`docs/irc.md` decision 6 asked for new accounts to wait a day before
messaging strangers; Ergo 2.19.1 has no setting for an account's age, so
this is the nearest it offers.

## 15. Back up the accounts every night

Accounts and registered rooms live in one file, `/home/ergo/ircd.db`. Chat
history is in memory, kept for a day, and is never in it. The manual says to
copy the database with Ergo stopped, so the backup stops Ergo for the second
the copy takes, at five in the morning:

```
sudo install -m 0755 /tmp/backup-ergo /usr/local/sbin/backup-ergo
echo '0 5 * * * root /usr/local/sbin/backup-ergo' | sudo tee /etc/cron.d/backup-ergo
sudo /usr/local/sbin/backup-ergo
ls -l /var/backups/ergo
```

Everyone connected at that moment is dropped and reconnects a few seconds
later. Fourteen nights of copies are kept. Copying the database while Ergo
runs might work, but the manual does not say so (*not checked*), and a
backup you cannot trust is worse than none.

Now and then, copy the newest backup to your Mac, so a lost VPS does not
take the accounts with it:

```
scp diego@203.0.113.7:/var/backups/ergo/ircd-*.db ~/Kosmos/ergo-backups/
```

To restore one: `sudo systemctl stop ergo`, copy it over
`/home/ergo/ircd.db`, `sudo chown ergo:ergo /home/ergo/ircd.db`,
`sudo systemctl start ergo`.

## 16. Keep the logs short

Ergo writes its log to the journal. The configuration leaves out what people
say, so nothing anyone writes is logged. Limit how long the journal keeps
the rest:

```
sudo mkdir -p /etc/systemd/journald.conf.d
sudo tee /etc/systemd/journald.conf.d/kosmos.conf <<'EOF'
[Journal]
MaxRetentionSec=7day
EOF
sudo systemctl restart systemd-journald
```

## 17. Tell Kosmos where the network is

In the repository, `user/bin/programs/chatd.lua` names the server once:

```
local KOSMOS_HOST = "irc.kosmos.example"
```

Change it to `irc.example.org`. The next build connects every new `/Home`
to your server. A `/Home` that already wrote its Kosmos network keeps the
old address until it is changed in Chat's Settings, or until
`/Home/Chat/Kosmos` and `/Home/Chat/.kosmos-network` are deleted.

## Updating Ergo later

From the manual: read the release's changelog first, for anything marked as
a config change. Then download and check the new release as in step 8, and:

```
sudo systemctl stop ergo
sudo cp /home/ergo/ircd.db /var/backups/ergo/ircd-before-update.db
sudo install -o ergo -g ergo -m 0755 ergo-<version>-linux-x86_64/ergo /home/ergo/ergo
sudo systemctl start ergo
```

If the release changes the database's format, the changelog says so and the
manual's steps are: stop, back up, `sudo -u ergo /home/ergo/ergo upgradedb
--conf /home/ergo/ircd.yaml` from `/home/ergo`, start.

## What this configuration changes from Ergo's default

Every change is marked `Kosmos:` in `ircd.yaml`:

- the network is called Kosmos, and cloaks end in `.kosmos`;
- the plain port listens on the machine itself only;
- the rules are in `ircd.motd`;
- eight connections at once from one address, where the default is sixteen;
- ten new accounts an hour, where the default is thirty in ten minutes;
- private messages only from signed-in people (`+R`);
- `LIST` answers at once (`list-delay: 0s`), so Chat's Browse Channels is
  never empty;
- history kept in memory for a day, never on disk.

Accounts with SASL, cloaking, flood control (`fakelag`), login throttling and
the logs that leave out what people say are Ergo's defaults already, and are
left as they are.
