# Heimdall for Garry's Mod

Connects a Garry's Mod server to [Heimdall](https://heimdall.gg), a Discord bot.

- Chat between the game and a Discord channel, both ways. In Discord, each player's
  messages show their Steam name and avatar.
- Joins, leaves and deaths in Discord.
- A status card in Discord with the map, gamemode and players, and a message when the
  server goes offline.

## Install

There are two versions of the same addon. Use one of them.

| | GitHub | Steam Workshop |
|---|---|---|
| Updates | By itself | Through the Workshop. Heimdall says when one is out |
| Connection | WebSocket, module included | Long polling, or a WebSocket when the [GWSockets](https://github.com/FredyH/GWSockets) module is installed |

**GitHub:** download `heimdall-gmod.zip` from the
[latest release](https://github.com/Bifrostdotgg/heimdall-gmod/releases/latest), extract it
over the server's `garrysmod` folder, and restart the server.

**Steam Workshop:** add the addon to the server's Workshop collection and restart the server.

## Set up

1. On the Heimdall dashboard, open **Garry's Mod** and add a server. It gives a setup code.
2. In the server's console, run `heimdall setup CODE`.

The server keeps its key in `garrysmod/data/heimdall/server.json`. Do not share that file.

## Console

| | |
|---|---|
| `heimdall status` | Whether it is connected, and how |
| `heimdall reconnect` | Connect again now |
| `heimdall forget` | Delete this server's key |
| `heimdall_autoupdate 0` | GitHub version: say when an update is out instead of installing it |

## Good to know

- An empty Garry's Mod server stops running addons, and would show as offline. Heimdall
  sets `sv_hibernate_think 1` to keep it connected.
- Lines starting with `!`, `/` or `@` are commands or admin chat, and stay in the game. So
  does team chat.
- Only chat that every player can read is relayed. On DarkRP that is out of character chat
  (`//`, `/ooc` and `/a`), and in Trouble in Terrorist Town it leaves out the dead. The rest
  is off until it is turned on for the server on the dashboard.
- The GitHub version checks each update against a hash it gets from Heimdall, and goes back
  to the version it came with if an update does not start or cannot connect.

## Building

`./build.sh` writes both versions to `dist/`. `core/` is the code they share, joined into
one file in name order. `builds/` is what differs between them, and `addon/` is copied into
both.

To release, change `VERSION`, commit, and push a tag such as `v0.2.0`. The Workshop version
is uploaded by hand from `dist/workshop`.

## License

[PolyForm Shield 1.0.0](LICENSE). The GitHub version includes GWSockets, which is under the
[MIT License](third-party/GWSockets-LICENSE).
