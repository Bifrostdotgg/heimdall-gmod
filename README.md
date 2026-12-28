# Heimdall for Garry's Mod

Connects a Garry's Mod server to [Heimdall](https://heimdall.gg), a Discord bot.

- Chat between the game and a Discord channel, both ways. In Discord, each player's
  messages show their Steam name and avatar.
- Joins, leaves and deaths in Discord.
- A status card in Discord with the map, gamemode and players, and a message when the
  server goes offline.
- Players link their Steam account to Discord with `!link`.
- Discord roles and in-game groups follow each other. Works with ULX, SAM, FAdmin and other
  admin mods that use CAMI.
- Bans, kicks, warnings, and mutes for text and voice, given in Discord or on the dashboard.
  Works without an admin mod.
- The ban message says where to appeal, and an accepted appeal unbans the player.
- Admins are told when someone plays on a copy of the game that a banned account owns. It can
  be set to kick them instead.
- Can be set to let only linked members join, or only those with a role. Someone who is not
  linked gets a code in the message that turns them away.
- Staff can run console commands from the dashboard, once the owner has allowed that in the
  server's own console.
- The bans of ULX or FAdmin and those of Heimdall can be kept the same. Off until it is turned
  on for the server on the dashboard, which first shows what would be copied.
- Other addons can share data with Discord. See [For developers](#for-developers).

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
| `heimdall addons` | What other addons have registered. Also runs `HeimdallReady` again |
| `heimdall whitelist off` | Let everyone join, whatever the dashboard says. `on` undoes it |
| `heimdall console on` | Let staff run console commands from the dashboard. `off` undoes it |
| `heimdall forget` | Delete this server's key |
| `heimdall_autoupdate 0` | GitHub version: say when an update is out instead of installing it |
| `heimdall_link_command link` | The chat command for linking, without the `!`. Empty turns it off |

## Good to know

- An empty Garry's Mod server stops running addons, and would show as offline. Heimdall
  sets `sv_hibernate_think 1` to keep it connected.
- Lines starting with `!`, `/` or `@` are commands or admin chat, and stay in the game. So
  does team chat.
- Only chat that every player can read is relayed. On DarkRP that is out of character chat
  (`//`, `/ooc` and `/a`), and in Trouble in Terrorist Town it leaves out the dead. The rest
  is off until it is turned on for the server on the dashboard.
- The ban message only has an address once an appeal form on the dashboard is for
  "Garry's Mod ban". The code at the end of it belongs to that one ban.
- The server keeps its own copy of the bans and mutes, so they also count while Heimdall
  cannot be reached. `heimdall forget` deletes that copy.
- While its bans are kept the same, a ban that goes missing from the admin mod is put back:
  only an unban lifts one. A server that loses its database does not unban everyone.
- The server also keeps its own list of who is linked, so "only linked members can join" holds
  while Heimdall cannot be reached. New players cannot get a code in that time. After
  removing the server on the dashboard, everyone can join again. If the server was offline at
  that moment, run `heimdall whitelist off` as well.
- `heimdall console on` gives everyone with the "Send Console Commands" permission in Discord
  the same power as the server's console. Garry's Mod itself still blocks a few commands, such
  as `quit` and `exec`.
- The GitHub version checks each update against a hash it gets from Heimdall, and goes back
  to the version it came with if an update does not start or cannot connect.

## For developers

Other addons can answer questions from Discord, and say when something happens. All of it is
on the server; nothing is sent to players.

```lua
hook.Add("HeimdallReady", "MyServer", function()
  -- Answers "show this player's inventory" from Discord
  Heimdall.RegisterData("inventory", {
    label = "Inventory",
    fetch = function(steamid64, done)
      done({ { label = "Crates", value = 12 }, { label = "Knives", value = 2 } })
    end,
  })

  -- Announces something that just happened
  Heimdall.RegisterEvent("unbox", { label = "Unboxes", fields = { "item", "rarity" } })
end)

-- Called from the unbox addon
if Heimdall then
  Heimdall.Emit("unbox", ply, { item = "Karambit", rarity = "Legendary" })
end
```

`HeimdallReady` runs once, a second after the server's first tick, when every addon has
loaded. After changing a file, run `heimdall addons` to run it again.

**`Heimdall.RegisterData(name, { label, fetch })`** adds a panel to `/gmod data` in Discord.

- `fetch(steamid64, done)` is given a SteamID64 as text. The player may be offline, so read
  from the database rather than from the player.
- Call `done(rows)` once, now or later. Each row is `{ label = ..., value = ... }`, and 25 are
  shown. If there is nothing to show because something is wrong, call `done(nil, "why")`.
- Discord shows an error if `done` is not called within 10 seconds.
- Never build a query by joining `steamid64` into it. Use a prepared query, or `sql.SQLStr`.

**`Heimdall.RegisterEvent(name, { label, fields })`** adds an event. Which channel it is posted
in, and the message, are chosen on the dashboard. `player`, `member` and `server` are filled
in for every event, so a field cannot have those names.

**`Heimdall.Emit(name, ply, values)`** says that an event happened to a player. It returns
`false` if it was not accepted. Events wait up to a minute for the connection. After that they
are left out, and so are the oldest when more than 100 are waiting.

Names are lower case letters, digits and `_`, at most 32.

## Building

`./build.sh` writes both versions to `dist/`. `core/` is the code they share, joined into
one file in name order. `builds/` is what differs between them, and `addon/` is copied into
both.

To release, change `VERSION`, commit, and push a tag such as `v0.2.0`. The Workshop version
is uploaded by hand from `dist/workshop`.

## License

[PolyForm Shield 1.0.0](LICENSE). The GitHub version includes GWSockets, which is under the
[MIT License](third-party/GWSockets-LICENSE).
