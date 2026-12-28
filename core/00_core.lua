-- The table every other file works in, and the things all of them need.
-- The files in core/ are joined in name order into one file, core.lua.

Heimdall = Heimdall or {}

local core = {
    version = VERSION_STRING,
    -- "workshop" or "github", set by the file that loads this one.
    build = Heimdall.build,
    -- What to do with each kind of frame the bot sends: core.on[type](payload, frame)
    on = {},
    -- Set on the dashboard. joinRole is the id of a Discord role, or "".
    settings = {
        relayLocalChat = false, roleSync = false, banSync = false, kickSecondAccounts = false,
        linkedOnly = false, joinRole = "", joinInvite = "",
    },
    -- Set in this server's own console, and only reported to the bot.
    switches = { console = false, joinOff = false },
    -- Bots are left out of everything. The tests turn this on.
    includeBots = false,
}
Heimdall.core = core
Heimdall.Version = core.version

local COLOUR = Color(88, 101, 242)

function core.log(text, ...)
    if select("#", ...) > 0 then text = string.format(text, ...) end
    MsgC(COLOUR, "[Heimdall] ", color_white, text, "\n")
end

-- Runs a function that may be broken, such as another addon's.
function core.try(what, fn, ...)
    local results = { xpcall(fn, debug.traceback, ...) }
    if not results[1] then
        ErrorNoHalt("[Heimdall] ", what, " failed: ", tostring(results[2]), "\n")
        return false
    end
    return true, unpack(results, 2, table.maxn(results))
end

-- What the parts of this addon tell each other, such as "HeimdallConnected". Other addons
-- can use it as a hook, and one that breaks there must not take a part of this with it.
local listeners = {}

function core.listen(event, fn)
    listeners[event] = listeners[event] or {}
    table.insert(listeners[event], fn)
end

function core.announce(event, ...)
    for _, fn in ipairs(listeners[event] or {}) do core.try(event, fn, ...) end
    core.try(event .. " in another addon", hook.Run, event, ...)
end

function core.isPlayer(ply)
    return IsValid(ply) and ply:IsPlayer() and (core.includeBots or not ply:IsBot())
end

function core.playerBySteamId(steamId)
    for _, ply in ipairs(player.GetAll()) do
        if core.isPlayer(ply) and ply:SteamID64() == steamId then return ply end
    end
end

function core.players()
    local list = {}
    for _, ply in ipairs(player.GetAll()) do
        if core.isPlayer(ply) then list[#list + 1] = ply end
    end
    return list
end

-- A SteamID64 is always text: a number this long loses its last digits in Lua.
function core.playerRef(ply)
    return { steamId = ply:SteamID64() or "", name = ply:Nick() }
end

-- "1.10.0" is newer than "1.9.3".
function core.isNewer(a, b)
    local function parts(version)
        local major, minor, patch = string.match(version or "", "^(%d+)%.(%d+)%.(%d+)$")
        return major and { tonumber(major), tonumber(minor), tonumber(patch) }
    end
    a, b = parts(a), parts(b)
    if not a or not b then return false end
    for i = 1, 3 do
        if a[i] ~= b[i] then return a[i] > b[i] end
    end
    return false
end

-- ignoreConversions: without it a SteamID64 used as a key becomes a number.
function core.parseJSON(text)
    local value = util.JSONToTable(text or "", false, true)
    return istable(value) and value or nil
end

-- Text that is not valid UTF-8 would end a WebSocket connection.
function core.toJSON(value)
    return utf8.force(util.TableToJSON(value))
end

-- An empty server stops running timers, and with them the connection. 1 keeps
-- the server ticking slowly instead.
local function stayAwake()
    local think = GetConVar("sv_hibernate_think")
    if think and not think:GetBool() then
        RunConsoleCommand("sv_hibernate_think", "1")
        core.log("Set sv_hibernate_think to 1, so the server stays connected while it is empty.")
    end
end
stayAwake()
-- server.cfg runs after addons load, and may set it back.
hook.Add("InitPostEntity", "heimdall.awake", function() timer.Simple(5, stayAwake) end)
