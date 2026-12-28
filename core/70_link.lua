-- !link: asks the bot for a code, which the player then types in Discord.

local core = Heimdall.core

local WAIT_SECONDS = 5

local command = CreateConVar("heimdall_link_command", "link", FCVAR_ARCHIVE,
    "The chat command that links a Steam account to Discord, without the ! in front.")

local askedAt = {}

local function tell(ply, text)
    core.tell("\0015865F2[Discord] \001FFFFFF" .. text, ply)
end

function core.isLinkCommand(text)
    local typed = string.lower(string.Trim(text))
    local wanted = string.lower(command:GetString())
    return wanted ~= "" and (typed == "!" .. wanted or typed == "/" .. wanted)
end

hook.Add("PlayerSay", "heimdall.link", function(ply, text)
    if not core.isLinkCommand(text) then return end
    if not core.isPlayer(ply) then return end
    if core.state ~= "online" then
        tell(ply, "Discord is not connected right now. Try again in a few minutes.")
    elseif not ply:IsFullyAuthenticated() then
        -- Until then they could be anyone who says they have this Steam ID.
        tell(ply, "Steam has not confirmed your account yet. Try again in a moment.")
    elseif SysTime() - (askedAt[ply] or -WAIT_SECONDS) >= WAIT_SECONDS then
        askedAt[ply] = SysTime()
        core.send("link.request", core.playerRef(ply))
    end
    -- Said to nobody.
    return ""
end)

hook.Add("PlayerDisconnected", "heimdall.link", function(ply) askedAt[ply] = nil end)
