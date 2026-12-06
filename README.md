# nfsmw-servidor-lan

Minimal EA lobby server for playing **Need for Speed: Most Wanted (Xbox 360)** over a
local network with [NFSMW Recompiled](https://github.com/victorgbd/NFSMW-Recompiled-Mobile) (native engine, Android).

The 360 version has no System Link: its multiplayer only exists through "Xbox Live",
against EA's 2005 servers, which are long gone. This program stands in for those
servers on a PC on the same network. The game connects to it for the lobby (rooms,
games, player list), and then the phones race connected **directly to each other**
over UDP. The PC never sees the race traffic.

## Reviving the 360 online with community servers

The bigger goal is to bring back the Xbox 360 version's online play. EA shut down
its servers years ago, and this project re-implements the protocol the game speaks
to them. Anyone can then run their own server, open to whoever they want to play
with: no EA, and no single server everything depends on.

The pieces the game needs are already here: the lobby, rooms, games, the player list,
gamertags, and stats and leaderboards (still in progress). For now it works on a LAN,
or over a VPN that puts everyone on the same virtual LAN (see
[Playing remotely](#playing-remotely-tailscale-vpn-or-vps)). Running an open community
server over the internet still needs NAT traversal (players race peer to peer) and
some kind of accounts (see [Limitations](#limitations)). Contributions toward that are
welcome.

## No PC? A phone can host

The app has this same server built in (a Java port, `ServidorEa.java` in the NFSMW
Recompiled repository): turn on **"Host on this phone"** under "LAN server" on one
phone, and the others enter the IP it shows. That phone races too. It works on a
Wi-Fi or over that phone's own hotspot. A protocol change here has to be made there
as well.

## Requirements

- Python 3.8 or newer. It only uses the standard library: nothing to install.
- The PC and the phones on the same network (same Wi-Fi, or wired to the same router),
  or on the same VPN (see [Playing remotely](#playing-remotely-tailscale-vpn-or-vps)).
- NFSMW Recompiled with the native engine on each phone.

## Usage

1. Find the PC's local network IP (`ipconfig` on Windows, `ip addr` on Linux), for
   example `10.0.0.2`.
2. Start the server with that IP:

   ```
   python ea_server.py --ip 10.0.0.2
   ```

   The first time, Windows asks whether to let Python accept incoming connections:
   allow it on **private networks**, or the phones won't be able to reach it.
3. On each phone, in the app settings, under "Servidor LAN (multijugador)" (LAN server
   (multiplayer)), press **Search the network** and tap the server, or add it by hand
   with the same IP. Each phone must have a **different gamertag**.
4. In the game: **Xbox Live → Quick Match**. One player creates a game and the others
   go into Quick Match and join it.

If the router gives the PC a different IP (DHCP), you have to change it in both places.
Giving the PC a fixed IP in the router avoids this.

### Options

| Option | What it does |
|---|---|
| `--ip <IP>` | The IP the phones reach the server at: the PC's LAN IP, its VPN IP, or the VPS's public IP. Required: it's what the phones are given as the lobby server address. |
| `--log <file>` | Where to write the log. Defaults to `logs/server.log`, next to the script. |
| `--hold-minutes <n>` | How long a checked gamertag stays held for the phone that checked it (below). Default 10. |
| `--name <name>` | The name the app's server search shows (below). Defaults to the PC's name. |
| `--keep-addresses` | Pass each phone's address on as the phone reports it, without replacing its IP with the one the server sees (see [Playing remotely](#how-the-race-finds-the-other-phones)). |

The server listens on all interfaces, on TCP **30960** (directory), **10901**
(lobby) and **10902** (gamertag check, below), and on UDP **10902** (LAN search,
below). The phones talk to each other over UDP
**3658** (game) and **6000** (voice), without going through the PC.

### LAN search

The app's **Search the network** button sends one UDP datagram, `NFSMW_DISCOVER`, to
port **10902**: three times to the broadcast address of its Wi-Fi (or hotspot), and
once to every address of its /24, because some routers and phones drop broadcasts.
It listens for 1.5 s. Every server that hears it answers to the sender with

```
NFSMW_SERVER
NAME=<--name, or the PC's name>
PLAYERS=<players in Xbox Live>
```

and the app lists them; tapping one saves it and selects it. A phone that hosts
answers with its gamertag (or its model). The log shows one line per phone that
searches, every 10 s at most. If the search doesn't find a PC that's running, check
that Windows lets Python receive on private networks (UDP too).

### Gamertag check

Two players with the same gamertag break the lobby (rooms and games go by name), so
the app asks before letting you in. When you set a server, change your gamertag, open
the app, or press Play, it connects to TCP **10902** and sends one line,
`GAMERTAG <name>`; the server answers `FREE` or `IN_USE`.

- *In use* means **another device** (another IP) is connected to this server with
  that name, or holds it. Case doesn't matter, like Xbox Live. Your own device
  never counts against you.
- A `FREE` answer also **holds** the name for the phone that asked, for 10 minutes
  (`--hold-minutes`). That way two phones can't both be told a name is free and then
  meet in the lobby. A phone holds one name: checking another one releases the
  previous hold at once.
- While the app's main screen is open it checks again every minute, so the hold
  doesn't run out while you're there; pressing Play renews it, which leaves time
  to boot the game and reach Xbox Live, where the connection itself counts. When a
  player leaves Xbox Live, their name stays held for their phone for another 10
  minutes.
- Holds live in memory: restarting the server clears them.
- If it's in use, the app marks the gamertag field and won't start the game until
  you change the gamertag or the server. With no server set, nothing is checked.
- If the server doesn't answer (it's down, or an older version without this port),
  the app says so and lets you play.
- An older app that doesn't check can still log in with a name already in use: the
  server lets it in and logs a `warning: gamertag ... already in use`.

You can try it by hand with any TCP client, e.g. `ncat 10.0.0.2 10902` and type
`GAMERTAG victor`.

## Playing remotely (Tailscale, VPN or VPS)

> **Not tested yet.** Everything here is on a LAN. This section is what the server and
> the game's network code say should work. If you try it, please report how it went.

### How the race finds the other phones

The server only runs the lobby. The race goes **directly from phone to phone**: each
phone puts its own IP in its address (`MADDR`), the server passes it on, and the others
send the race to that IP on UDP 3658.

The game takes "its own IP" from the phone's **default route**: on Wi-Fi something like
`192.168.1.20`, which nobody outside your house can reach. So the server **replaces
that IP with the one it sees** the phone connecting from: its VPN IP, or its public IP
for a server on a VPS. On a LAN they're the same IP, so nothing changes there.
`--keep-addresses` turns this off.

Two phones behind the same IP (two players in one house, seen from a VPS) keep their
home IPs between them, since they reach each other at home.

The player ID (XUID) is also made from the phone's own IP. Two phones in different
homes with the same Wi-Fi IP get the same ID, and their race link can get mixed up. The
server log warns about it (`has the same XUID`). A VPN that's the phone's default route
(Tailscale with an exit node, the WireGuard script below) avoids it, because then each
phone's IP is its unique VPN IP. In the log, the last 8 digits of each phone's `XUID`
are the IP it's using, in hex: `64…` for Tailscale (`100.x`), `0a08…` for the script's
WireGuard (`10.8.x`), `c0a8…` for a home Wi-Fi (`192.168.x`).

### Which ports

| Where | Port | Protocol | What for | Needed remotely? |
|---|---|---|---|---|
| Server (PC or VPS) | 30960 | TCP | Directory: the game asks where the lobby is | Yes |
| Server | 10901 | TCP | Lobby: rooms, games, player list | Yes |
| Server | 10902 | TCP | Gamertag check from the app | Yes |
| Server | 10902 | UDP | **Search the network** in the app | No: it's a broadcast and doesn't cross the internet. Add the server by hand |
| Every phone | 3658 | UDP | The race, phone to phone | Yes: each phone must reach every other phone |
| Every phone | 6000 | UDP | Voice, phone to phone | Only for voice chat |

With a VPN (options 1 and 2) you **don't forward anything on your home router**, and the
server's ports are only open to the VPN. Without a VPN (option 3), each player opens
UDP 3658 on their router.

### Option 1: Tailscale (the easiest)

1. Install [Tailscale](https://tailscale.com/download) on the PC that runs the server
   and on **every phone**. Everyone must be in the **same tailnet**: invite your
   friends as users of your tailnet. Sharing only the PC with them isn't enough,
   because the phones also have to reach each other.
2. Recommended (it avoids clashing player IDs, see above): turn the PC into an **exit
   node**. Run `tailscale up --advertise-exit-node` (on Windows, the tray icon's
   **Exit node → Run exit node**), approve it in the admin console (**Machines → … →
   Edit route settings → Use as exit node**), and pick it as the exit node in each
   phone's Tailscale app. While it's on, that phone's internet traffic goes through
   your PC. Traffic between phones still goes directly between them.
3. Find the PC's Tailscale IP with `tailscale ip -4` (e.g. `100.101.102.103`) and start
   the server with it:

   ```
   python ea_server.py --ip 100.101.102.103
   ```

4. On each phone, add the server **by hand** with that `100.x` IP (search won't find
   it) and use a different gamertag on each.
5. If Windows blocks it, open the server ports on every network profile (Tailscale's
   network is often marked as public):

   ```
   netsh advfirewall firewall add rule name="NFSMW lobby" dir=in action=allow protocol=TCP localport=30960,10901,10902
   ```

Tailscale tries to connect the phones directly. When it can't, it relays the traffic
through its servers (DERP), and the race gets laggy. `tailscale ping <other phone>`
from the PC tells you whether a phone is connected `direct` or via `DERP`.

### Option 2: a VPS with WireGuard (script)

The VPS is the meeting point: it runs the server and the VPN, and the phones' traffic
passes through it. `vps/wireguard.sh` sets it all up on Debian or Ubuntu:

```
git clone https://github.com/victorgbd/nfsmw-server-lan.git
cd nfsmw-server-lan
sudo ./vps/wireguard.sh setup ana luis      # one name per phone
sudo ./vps/wireguard.sh add marta           # later, one more phone
sudo ./vps/wireguard.sh qr ana              # show a phone's QR code again
sudo ./vps/wireguard.sh list
```

What it does:

- Installs WireGuard, `qrencode` and Python.
- Creates `wg0` (`10.8.0.1/24`, UDP 51820) with forwarding between phones and NAT to
  the internet.
- Opens UDP 51820, plus the server ports only on `wg0` (if `ufw` is active).
- Runs the server as the `nfsmw-server` service on `10.8.0.1`.
- Prints a QR code for each phone.

On each phone:

1. Install the WireGuard app and scan the QR code (**+ → Scan from QR code**).
2. Turn the tunnel on.
3. In NFSMW Recompiled, add the server by hand: `10.8.0.1`.

Each phone's tunnel is a full tunnel (`AllowedIPs = 0.0.0.0/0`), so each phone gets a
unique ID.

- If your provider has its own firewall (AWS, Oracle, Hetzner…), open UDP 51820
  there too.
- The public IP is detected automatically; set it with `ENDPOINT=<IP>` if that fails.
- Server log: `journalctl -u nfsmw-server -f`.

Every race packet goes phone → VPS → phone, so pick a VPS close to all the players.

### Option 3: a VPS without a VPN (experimental)

Nothing to install on the phones, but it depends on each player's router:

1. On the VPS, open TCP 30960, 10901 and 10902 to the internet, and start the server
   with its public IP:

   ```
   python3 ea_server.py --ip <VPS public IP>
   ```

   Anyone who knows the IP can connect: there are no accounts. If you can, allow only
   your friends' IPs in the firewall.
2. Each player gives their phone a fixed IP on their router (DHCP reservation) and
   **forwards UDP 3658** (and 6000 for voice) to it.
3. On each phone, add the server by hand with the VPS's IP.

Limits:

- **Mobile data doesn't work.** Carriers put phones behind a shared NAT (CGNAT) that
  can't be opened.
- A port goes to one device, so remote players can only reach **one phone per house**.
  Two phones in the same house still play with each other.
- If two players' phones have the same Wi-Fi IP, they get the same ID (see above). One
  of them can change their phone's fixed IP.

### Other VPNs, and hosting on a phone

Any VPN that puts everyone on the same virtual network works: the server replaces each
phone's IP with its VPN IP. To avoid clashing IDs, make the VPN the phones' default
route as well. ZeroTier works too; many "gaming" VPNs have no Android app.

A phone can also host over a VPN with **"Host on this phone"**. The app shows that
phone's Wi-Fi IP, not its VPN IP, so the others have to add its VPN IP by hand.

## What's here

| File | Purpose |
|---|---|
| `ea_server.py` | The server. Everything it receives and replies goes to the console and the log. |
| `vps/wireguard.sh` | Sets up a VPS with WireGuard and the server, and a QR code per phone (see [Option 2](#option-2-a-vps-with-wireguard-script)). |
| `ea_listener.py` | Diagnostic tool: listens on the ports you give it, logs whatever arrives and never replies. It was used to find out which ports the game calls. |

## The protocol

It's EA's 2003-2006 lobby protocol (DirtySock, "Aries"), with `PROD=nfs-xbox-2006`.
Each message has a 12-byte header:

```
4 bytes   command, as text: "@dir", "addr", "auth"...
4 bytes   subcode: 0 on success; on error, the error code as text
4 bytes   total message length, header included, big-endian
```

followed by `KEY=value` text separated by newlines, terminated by a 0.

- **Directory (30960):** the game sends `@dir` and gets back the IP and port of the
  lobby server.
- **Lobby (10901):** `addr`, `skey`, `news`, `auth`, `pers`, `sele` (plus the `+who`
  record), `user`, `usea`/`+uss` (room search), `ucre`/`ujoi`/`ulea`/`uadm`,
  `gcre`/`gjoi`/`gset`/`gsta`/`glea`/`gdel` (the game), `mesg`/`+msg`, `auxi`,
  `rank` (results) and a `~png` heartbeat every 20 s (without it the game drops back
  to the menu after 60 s).

The hard-won parts, in case they need changing:

- **The `ucre/ujoi/ulea/usea/uadm` "rooms" are *user sets*.** The game room's player
  list is the member list of the set in slot 0, and it is only filled by **`+usm`**:
  `S` (slot), `I`, `N`, `F`, `G` and `X`. `X` is the text each client sends with
  `auxi`, from which the game reads `SCF`, `LT`, `CD` and `CE` (connection, latency and
  race state). The first member must be yourself. Without this the room shows up empty
  ("Espera a que haya un número mínimo de jugadores" — "Waiting for a minimum number of
  players").
- The joining player subscribes with `sele USERSET0=<room>` before `ujoi`. The host
  sends nothing: it is given slot 0 when it creates the room.
- `+usr` is a different list (the lobby user list, where `X` is a different field). It
  doesn't count for the game room.
- The game record (`gcre`/`gjoi`/`+mgm`) carries, per player, `OPPO%d OPID%d ADDR%d
  LADDR%d MADDR%d OPPART%d OPPARAM%d OPFLAG%d PRES%d`. `MADDR` is the one the client
  sends in `auth`. `SESS` comes from the host in `gset` and must start with `$`.
- The user record (`+who`/`+usr`) needs `G` (the game the user is in; with 0 the game
  treats the match as lost) and `MA` (without it the link between players ends up with
  no XUID).

### Stats and leaderboards (work in progress)

Read from the game's code; kept in `data/stats.json` (and every race result as it
comes in `data/races.jsonl`), next to the script.

- **Personal stats** go in the reply to `user`: `STAT`, plus `LWSTAT` / `LMSTAT` (the
  same stats at the start of the week / month: the game subtracts them to show the
  progress) and `LGAME`. Each is 44 numbers in hex, comma-separated. 0–7 are general;
  then 12 per race mode, three modes: at 8+12m the points, then ranked wins, ranked
  losses, unranked wins, unranked losses.
- **Leaderboards** (and the Blacklist 15) are `snap` queries: `CHAN` (where the game
  stores the rows), `INDEX` (which leaderboard), `START`/`RANGE` or `FIND=$` (where am
  I). The reply repeats `CHAN` and says in `RANGE` how many rows follow, each a `+snp`
  with `N` name, `R` position, `P` points, `O` and `S` (7 numbers, same format: 1 and 2
  wins / losses, 6 points). `RANGE=0` means an empty leaderboard.
- **Race results** come in `rank` (`RESU`, URL-encoded base64) from each player when a
  race ends, with the whole race in it: byte 1 the number of players, byte 3 the index
  of the sender, then from byte 8 a block per player with its index and **position**
  (then floats: times, speeds...; 48 bytes, then a count and that many more bytes).
  Each player's own position goes to its stats, so a race doesn't count twice. The
  race mode and whether it's ranked come from the room (`M`, `P` in its parameters).
  Points are ours: (players − position + 1) × 10. Still unknown: which `M` is each
  block of `STAT` (only Circuit, `M=2`, is mapped) and what each `INDEX` is.

Unknown commands are answered with the same command and no data, and are logged as
`(unhandled command: replying empty)`: that's
the first thing to look for if something gets stuck.

The game side (sockets, XNet, engine hooks) lives in the NFSMW Recompiled repository,
in `docs/diario/red-y-privilegios.md`.

## Limitations

- A single LAN only, or a VPN that acts as one (see
  [Playing remotely](#playing-remotely-tailscale-vpn-or-vps)). No NAT traversal and no
  accounts. Only the stats persist between runs:
  restarting the server makes the connected games lose their session, and you have
  to go back into Xbox Live.
- If a phone goes to the background during a race, Android kills it and the other
  player finishes alone.
- Friends and news are not implemented: they get empty replies. Stats and
  leaderboards answer in the right format but stay at 0 (see above).
