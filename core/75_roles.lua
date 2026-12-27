-- Role sync: reports which group each player is in, and puts players in the group
-- the bot says. What goes with what is decided by the bot.

local core = Heimdall.core

local DEFAULT_GROUP = "user"
-- Compared rather than hooked: every admin mod announces a change in its own way,
-- and all of them set the player's group.
local EVERY_SECONDS = 2
-- Admin mods read a player's group from a database after they join. Someone who still
-- has none may only be waiting for it, so they are reported later.
local SETTLE_SECONDS, SETTLE_WITHOUT_GROUP_SECONDS = 3, 20

-- For each player: when they were first seen, and the group last reported.
local seenAt, reported = {}, {}

local function same(a, b)
    return string.lower(a) == string.lower(b)
end

local function settled(ply)
    local wait = same(ply:GetUserGroup(), DEFAULT_GROUP) and SETTLE_WITHOUT_GROUP_SECONDS or SETTLE_SECONDS
    return seenAt[ply] and SysTime() - seenAt[ply] >= wait
end

local function report(players)
    if core.state ~= "online" or not core.settings.roleSync then return end
    local list = {}
    for _, ply in ipairs(players) do
        if IsValid(ply) and settled(ply) then
            local ref = core.playerRef(ply)
            ref.group = ply:GetUserGroup()
            -- The first since they joined.
            ref.joined = reported[ply] == nil
            reported[ply] = ref.group
            list[#list + 1] = ref
        end
    end
    if #list > 0 then core.send("roles.report", { players = list }) end
end

timer.Create("heimdall.roles", EVERY_SECONDS, 0, function()
    local changed = {}
    for _, ply in ipairs(core.players()) do
        seenAt[ply] = seenAt[ply] or SysTime()
        if reported[ply] ~= ply:GetUserGroup() then changed[#changed + 1] = ply end
    end
    if #changed > 0 then report(changed) end
end)

hook.Add("PlayerDisconnected", "heimdall.roles", function(ply)
    seenAt[ply], reported[ply] = nil, nil
end)

-- Changes made while the connection was down are not known to the bot, so on
-- connecting everyone is reported.
hook.Add("HeimdallConnected", "heimdall.roles", function()
    timer.Simple(0, function() report(core.players()) end)
end)

core.on["roles.check"] = function(payload)
    if not istable(payload.steamIds) then return report(core.players()) end
    local players = {}
    for _, steamId in ipairs(payload.steamIds) do
        players[#players + 1] = core.playerBySteamId(steamId)
    end
    report(players)
end

-- ── Setting a group ────────────────────────────────────────────────────────

local function setWithULib(ply, group)
    local ucl = ULib.ucl
    local id = ucl.getUserRegisteredID(ply) or ply:SteamID()
    if same(group, DEFAULT_GROUP) then return ucl.removeUser(id) end
    -- It keeps what this player was allowed or denied on their own.
    local user = ucl.users[id] or {}
    ucl.addUser(id, user.allow, user.deny, group)
end

-- Group names are typed on the dashboard, and admin mods care about capitals.
-- Returns nil for a group the admin mod does not have.
local function asKnown(group)
    if same(group, DEFAULT_GROUP) then return DEFAULT_GROUP end
    local known = core.groups()
    for _, name in ipairs(known) do
        if same(name, group) then return name end
    end
    -- Without an admin mod to ask, any group can be set.
    return #known == 0 and group or nil
end

local function setGroup(ply, group)
    if ULib and ULib.ucl then return setWithULib(ply, group) end
    if sam and sam.player and sam.player.set_rank then return sam.player.set_rank(ply, group) end
    -- Others listen to this, and save it.
    if CAMI and CAMI.SignalUserGroupChanged then
        CAMI.SignalUserGroupChanged(ply, ply:GetUserGroup(), group, "Heimdall")
    end
    if not same(ply:GetUserGroup(), group) then ply:SetUserGroup(group) end
end

core.on["roles.set"] = function(payload)
    local ply = core.playerBySteamId(payload.steamId)
    local from, to = payload.from, payload.to
    if not ply or not isstring(from) or not isstring(to) or to == "" then return end
    -- Changed since the bot last heard, so it has to decide again.
    if not same(ply:GetUserGroup(), from) then return report({ ply }) end

    local group = asKnown(to)
    if not group then
        return core.log("%s should be in the group \"%s\" by their Discord roles, but it does not exist here.",
            ply:Nick(), to)
    end
    core.try("Setting a group", setGroup, ply, group)
    -- Some admin mods save first and set the group after.
    timer.Simple(1, function()
        if not IsValid(ply) then return end
        if same(ply:GetUserGroup(), to) then
            core.log("%s is now in the group \"%s\", from their Discord roles.", ply:Nick(), to)
            report({ ply })
        else
            core.log("Could not put %s in the group \"%s\".", ply:Nick(), to)
        end
    end)
end

-- The groups to choose from on the dashboard.
function core.groups()
    local found = {}
    if CAMI and CAMI.GetUsergroups then
        for name in pairs(CAMI.GetUsergroups()) do found[name] = true end
    end
    if ULib and ULib.ucl then
        for name in pairs(ULib.ucl.groups or {}) do found[name] = true end
    end
    found[DEFAULT_GROUP] = nil
    return table.GetKeys(found)
end
