-- Players whose copy of the game belongs to a banned account. With Steam's family sharing
-- several people can play one copy, so this can be a banned player's second account, or
-- their brother or sister. Admins who are playing are told, or the player is kicked if the
-- server owner turned that on.

local core = Heimdall.core

local STATE = "second_accounts"
local CHECK_SECONDS = 2
-- Steam confirms who someone is, and whose game they play, some seconds after they join.
local GIVE_UP_SECONDS = 180

-- Players Steam has not confirmed yet, and since when. The rest are in confirmed.
local waiting, confirmed = {}, {}
-- For each of these players the admins who were told, and whether the bot was.
local told, noted = {}, {}
-- Kept, for a server that starts while the bot is offline.
core.settings.kickSecondAccounts = core.readState(STATE).kick == true

local function tellAdmins(about, ownerId, ban)
    if not told[about] then
        told[about] = {}
        core.log("%s (%s) plays on a copy of the game that belongs to a banned account, %s.",
            about:Nick(), about:SteamID64(), ownerId)
    end
    local line = "\001FFB347" .. string.gsub(about:Nick(), "%c", "")
        .. "\001FFFFFF plays on a copy of the game that belongs to a banned account, " .. ownerId .. "."
        .. (ban.reason ~= "" and (" Reason of the ban: " .. ban.reason) or "")
    for _, ply in ipairs(core.players()) do
        if ply ~= about and ply:IsAdmin() and not told[about][ply] then
            told[about][ply] = true
            core.whenReady(ply, function() if IsValid(about) then core.tell(line, ply) end end)
        end
    end
end

local function check(ply)
    local ownerId = ply:OwnerSteamID64()
    if not isstring(ownerId) or ownerId == ply:SteamID64() then return end
    local ban = core.punishment(ownerId, "ban")
    if not ban then return end

    local kick = core.settings.kickSecondAccounts == true
    if core.state == "online" and (kick or not noted[ply]) then
        noted[ply] = true
        local seen = core.playerRef(ply)
        seen.ownerId, seen.kicked = ownerId, kick
        core.send("punish.second", seen)
    end
    if kick then
        -- Without the code of the ban: it shows whose ban it is, and this may be someone else.
        ply:Kick("The Steam account that owns this copy of Garry's Mod is banned from this server.")
    else
        tellAdmins(ply, ownerId, ban)
    end
end

local function checkAll()
    for ply in pairs(confirmed) do
        if IsValid(ply) then check(ply) end
    end
end

local function checkWaiting()
    local joined = false
    for ply, since in pairs(waiting) do
        if not IsValid(ply) or SysTime() - since > GIVE_UP_SECONDS then
            waiting[ply] = nil
        elseif ply:IsFullyAuthenticated() then
            waiting[ply], confirmed[ply] = nil, true
            joined = true
        end
    end
    -- Everyone, because who joined may be an admin who has not been told yet.
    if joined then checkAll() end
    if next(waiting) == nil then timer.Remove("heimdall.second") end
end

hook.Add("PlayerInitialSpawn", "heimdall.second", function(ply)
    if not core.isPlayer(ply) then return end
    waiting[ply] = SysTime()
    timer.Create("heimdall.second", CHECK_SECONDS, 0, checkWaiting)
end)

hook.Add("PlayerDisconnected", "heimdall.second", function(ply)
    waiting[ply], confirmed[ply], told[ply], noted[ply] = nil, nil, nil, nil
    for _, admins in pairs(told) do admins[ply] = nil end
end)

-- Someone may have been banned while the other account was playing.
core.listen("HeimdallPunishmentsRead", checkAll)

local saved = core.settings.kickSecondAccounts
core.listen("HeimdallSettings", function()
    local kick = core.settings.kickSecondAccounts
    if kick ~= saved then
        saved = kick
        core.writeState(STATE, { kick = kick })
    end
    checkAll()
end)

core.listen("HeimdallServerChanged", function()
    saved, core.settings.kickSecondAccounts = false, false
    core.writeState(STATE, {})
end)
