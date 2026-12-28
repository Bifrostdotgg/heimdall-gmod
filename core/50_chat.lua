-- Chat between the game and Discord.

local core = Heimdall.core

local MAX_LINE = 1000
local MAX_WAITING = 100
-- Lines said while the connection was down for a moment still go out.
local MAX_AGE_SECONDS = 30
-- Where admin mods and other addons keep their commands. "@" is ULX's admin chat.
local COMMAND_PREFIXES = { ["!"] = true, ["/"] = true, ["@"] = true }

local lines, events = {}, {}

local function add(list, item)
    if not core.server then return end
    if #list >= MAX_WAITING then table.remove(list, 1) end
    list[#list + 1] = { at = SysTime(), item = item }
end

local function take(list)
    local items = {}
    for _, waiting in ipairs(list) do
        if SysTime() - waiting.at <= MAX_AGE_SECONDS then items[#items + 1] = waiting.item end
    end
    table.Empty(list)
    return items
end

local function flush()
    if core.state ~= "online" then return end
    if #lines > 0 then
        local items = take(lines)
        if #items > 0 then core.send("bridge.chat", { lines = items }) end
    end
    if #events > 0 then
        local items = take(events)
        if #items > 0 then core.send("bridge.event", { events = items }) end
    end
end
timer.Create("heimdall.chat", 0.25, 0, flush)

local function relay(ply, text)
    text = string.Trim(text or "")
    if text == "" or not core.isPlayer(ply) or core.isTextMuted(ply) then return end
    local line = core.playerRef(ply)
    line.msg = string.sub(text, 1, MAX_LINE)
    add(lines, line)
end

-- ── Out of the game ────────────────────────────────────────────────────────

-- Whether the game hides this line from anyone: gamemodes do that for chat between
-- nearby players, and for the dead talking among themselves.
local function everyoneSees(speaker, text)
    for _, listener in ipairs(player.GetAll()) do
        if listener ~= speaker and not listener:IsBot()
            and hook.Run("PlayerCanSeePlayersChat", text, false, listener, speaker) == false then
            return false
        end
    end
    return true
end

-- Fired after every addon has had its say, with the final text, and not at all for
-- a line that was blocked.
gameevent.Listen("player_say")
hook.Add("player_say", "heimdall.chat", function(data)
    if DarkRP or data.teamonly == true or data.teamonly == 1 then return end
    if COMMAND_PREFIXES[string.sub(data.text, 1, 1)] then return end
    local ply = Player(data.userid)
    if not IsValid(ply) then return end
    if not core.settings.relayLocalChat and not everyoneSees(ply, data.text) then return end
    relay(ply, data.text)
end)

-- DarkRP does its own chat. What everyone can read is out of character: "//",
-- "/a" and "/ooc". Ordinary chat only reaches players standing nearby.
local OUT_OF_CHARACTER = { ["/"] = true, ["a"] = true, ["ooc"] = true }

hook.Add("onChatCommand", "heimdall.chat", function(ply, command, text, result)
    -- An empty result means DarkRP refused it, for example because OOC is off.
    if not OUT_OF_CHARACTER[command] or not isstring(text) or not result or result[1] == "" then return end
    relay(ply, text)
end)

hook.Add("PostPlayerSay", "heimdall.chat", function(ply, text, teamOnly)
    if not DarkRP or teamOnly or not core.settings.relayLocalChat then return end
    if not isstring(text) or COMMAND_PREFIXES[string.sub(text, 1, 1)] then return end
    relay(ply, text)
end)

-- ── Joins, leaves and deaths ───────────────────────────────────────────────

-- A map change disconnects nobody but starts everything again, so who was here is
-- kept: they are not "joining" when they come back.
local RETURN_SECONDS = 300
local returning = {}

local function event(kind, ref, detail)
    add(events, { kind = kind, steamId = ref.steamId, name = ref.name, detail = detail })
end

local before = core.readState("players")
if isnumber(before.at) and os.time() - before.at < RETURN_SECONDS and istable(before.players) then
    for _, ref in ipairs(before.players) do returning[ref.steamId] = ref end
    timer.Create("heimdall.returning", RETURN_SECONDS, 1, function()
        for _, ref in pairs(returning) do event("leave", ref) end
        returning = {}
    end)
end
core.writeState("players", {})

hook.Add("ShutDown", "heimdall.players", function()
    local players = {}
    for i, ply in ipairs(core.players()) do players[i] = core.playerRef(ply) end
    -- Those who have not come back yet since the last map change.
    for _, ref in pairs(returning) do players[#players + 1] = ref end
    core.writeState("players", { at = os.time(), players = players })
end)

hook.Add("PlayerInitialSpawn", "heimdall.players", function(ply)
    if not core.isPlayer(ply) then return end
    local ref = core.playerRef(ply)
    if returning[ref.steamId] then
        returning[ref.steamId] = nil
    else
        event("join", ref)
    end
    core.statusChanged()
end)

hook.Add("PlayerDisconnected", "heimdall.players", function(ply)
    if not core.isPlayer(ply) then return end
    event("leave", core.playerRef(ply))
    core.statusChanged()
end)

local function weaponName(attacker, inflictor)
    local weapon = inflictor
    if weapon == attacker or not IsValid(weapon) then weapon = attacker:GetActiveWeapon() end
    if not IsValid(weapon) then return nil end
    local name = weapon.GetPrintName and weapon:GetPrintName() or weapon.PrintName
    -- An untranslated name, such as "#HL2_Pistol", only means something to the game.
    if not isstring(name) or name == "" or string.sub(name, 1, 1) == "#" then return nil end
    return name
end

hook.Add("PlayerDeath", "heimdall.players", function(victim, inflictor, attacker)
    if not core.isPlayer(victim) then return end
    local name, detail = victim:Nick(), nil
    if attacker == victim then
        detail = name .. " died by their own hand"
    elseif IsValid(attacker) and attacker:IsPlayer() then
        local weapon = weaponName(attacker, inflictor)
        detail = name .. " was killed by " .. attacker:Nick() .. (weapon and (" with " .. weapon) or "")
    else
        detail = name .. " died"
    end
    event("death", core.playerRef(victim), detail)
end)

-- ── Into the game ──────────────────────────────────────────────────────────

util.AddNetworkString("heimdall_chat")

-- A line is coloured pieces: "\1RRGGBB" and the text that follows it.
function core.tell(line, ply)
    net.Start("heimdall_chat")
    net.WriteString(line)
    if ply then net.Send(ply) else net.Broadcast() end
end

core.on.tell = function(payload)
    local ply = core.playerBySteamId(payload.steamId)
    if ply and isstring(payload.text) then core.tell(payload.text, ply) end
end

core.on["bridge.discord"] = function(payload)
    if not istable(payload.messages) then return end
    for _, message in ipairs(payload.messages) do
        if isstring(message.text) then
            core.tell(message.text)
            MsgN((string.gsub(message.text, "\1%x%x%x%x%x%x", "")))
        end
    end
end
