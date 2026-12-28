-- Settings from the dashboard, and news of a newer version.

local core = Heimdall.core

-- The bot sends every setting on connecting, and after that only what changed.
local function apply(settings)
    if not istable(settings) then return end
    for name, value in pairs(core.settings) do
        if type(settings[name]) == type(value) then core.settings[name] = settings[name] end
    end
    core.announce("HeimdallSettings")
end
core.on.settings = apply

-- Tells server owners in game. Set by whichever build found out: the GitHub build
-- once a newer version is ready to run, the Workshop build when one is out.
core.notice = nil

local function tellOwner(ply)
    if core.notice and IsValid(ply) and ply:IsSuperAdmin() then
        core.tell("\0015865F2[Heimdall] \001FFFFFF" .. core.notice, ply)
    end
end

function core.setNotice(text)
    if core.notice == text then return end
    core.notice = text
    core.log("%s", text)
    for _, ply in ipairs(player.GetAll()) do tellOwner(ply) end
end

hook.Add("PlayerInitialSpawn", "heimdall.notice", function(ply)
    if core.notice then timer.Simple(10, function() tellOwner(ply) end) end
end)

core.listen("HeimdallConnected", function(payload)
    apply(payload.settings)
    local latest = payload.latest
    if not istable(latest) or not core.isNewer(latest.version, core.version) then return end
    if Heimdall.onNewVersion then
        core.try("Updating", Heimdall.onNewVersion, latest)
    else
        core.setNotice("Version " .. latest.version .. " is out. This server runs " .. core.version
            .. ". Update the addon from the Steam Workshop and restart the server.")
    end
end)
