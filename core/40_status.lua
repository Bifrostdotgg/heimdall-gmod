-- What the bot shows about this server: map, gamemode, players and tick rate.

local core = Heimdall.core

local EVERY_SECONDS = 45

local ticks, measuredAt, tickrate = 0, SysTime(), nil
hook.Add("Tick", "heimdall.ticks", function() ticks = ticks + 1 end)

local function measure()
    local now = SysTime()
    -- An empty server ticks slowly on purpose, which says nothing about how it runs.
    tickrate = #player.GetAll() > 0 and ticks / (now - measuredAt) or nil
    ticks, measuredAt = 0, now
end

function core.status()
    local players = {}
    for i, ply in ipairs(core.players()) do players[i] = core.playerRef(ply) end
    return {
        map = game.GetMap(),
        gamemode = GAMEMODE and GAMEMODE.Name or engine.ActiveGamemode(),
        hostname = GetHostName(),
        maxPlayers = game.MaxPlayers(),
        tickrate = tickrate,
        targetTickrate = 1 / engine.TickInterval(),
        players = players,
    }
end

-- The first frame on every connection.
function core.identity()
    return {
        protocol = 1,
        capabilities = { "bridge@1", "link@1", "roles@1", "data@1", "punish@1", "join@1", "console@1" },
        addonVersion = core.version,
        build = core.build,
        hasSocketModule = core.hasSocketModule,
        os = system.IsWindows() and "windows" or "linux",
        arch = jit.arch,
        darkRP = DarkRP ~= nil,
        adminMod = core.adminMod(),
        status = core.status(),
        switches = core.reportedSwitches(),
    }
end

local function send()
    if core.state == "online" then core.send("status", core.status()) end
end

timer.Create("heimdall.status", EVERY_SECONDS, 0, function()
    measure()
    send()
end)

-- Several players joining together are one update.
function core.statusChanged()
    if not timer.Exists("heimdall.status.soon") then timer.Create("heimdall.status.soon", 2, 1, send) end
end
