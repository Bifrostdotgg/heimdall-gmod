-- "heimdall" in the server console, and the start of it all.

local core = Heimdall.core

local STATES = {
    none = "not set up",
    connecting = "connecting",
    waiting = "not connected",
    online = "connected",
}

local commands = {}

function commands.setup(code)
    if not code then
        return core.log("Usage: heimdall setup CODE. The Heimdall dashboard gives the code, under Garry's Mod.")
    end
    core.log("Setting up...")
    core.post("/api/gmod/claim", { code = code }, function(status, answer)
        local data = answer.data
        if status ~= 200 or not istable(data) then
            return core.log("Setup failed: %s", core.reason(status, answer))
        end
        core.saveServer({ guildId = data.guildId, serverId = data.serverId, token = data.token })
        core.log("This server is now \"%s\" on Heimdall.", tostring(data.serverName))
        core.reconnect()
    end, { unsigned = true })
end

function commands.status()
    core.log("Version %s (%s), %s.", core.version, core.build == "github" and "GitHub" or "Steam Workshop",
        STATES[core.state])
    local transport = core.transport()
    if transport == "websocket" then
        core.log("Using a WebSocket.")
    elseif transport == "polling" then
        core.log("Using long polling. %s", core.hasSocketModule
            and ("A WebSocket did not get through: " .. tostring(core.socketError))
            or "The GWSockets module is not installed.")
    end
    if core.lastError then core.log("Last problem: %s", core.lastError) end
end

-- Runs what addons do on HeimdallReady again, so a change to one shows up without a restart.
function commands.addons()
    core.ready()
    local found = core.registered()
    for _, panel in ipairs(found.panels) do core.log("Panel: %s (%s)", panel.key, panel.label) end
    for _, event in ipairs(found.events) do
        core.log("Event: %s (%s) with %s", event.key, event.label,
            #event.fields > 0 and table.concat(event.fields, ", ") or "no fields")
    end
    if #found.panels + #found.events == 0 then core.log("No addon has registered anything.") end
end

function commands.reconnect()
    if not core.server then return core.log("This server is not set up yet.") end
    core.reconnect()
end

function commands.forget()
    core.saveServer(nil)
    core.reconnect()
    core.log("This server's key was deleted. Remove the server on the dashboard as well.")
end

local function onOrOff(name, now, set)
    return function(typed)
        typed = string.lower(typed or "")
        if typed ~= "on" and typed ~= "off" then
            return core.log("Usage: heimdall %s on, or heimdall %s off. It is %s now.", name, name, now() and "on" or "off")
        end
        set(typed == "on")
    end
end

commands.console = onOrOff("console", function() return core.switches.console end, function(on)
    if on and not core.server then return core.log("This server is not set up yet.") end
    core.setSwitch("console", on)
    core.log(on and "Staff with the \"Send Console Commands\" permission on the Heimdall dashboard can now run any command here."
        or "The Heimdall dashboard cannot run commands here any more.")
end)

-- For an owner who locked themselves out. It wins over the dashboard until it is on again.
commands.whitelist = onOrOff("whitelist", core.isLinkedOnly, function(on)
    core.setSwitch("joinOff", not on)
    if not on then return core.log("Everyone can join, whatever the dashboard says. To undo this: heimdall whitelist on") end
    core.log(core.settings.linkedOnly and "Only linked members can join."
        or "The dashboard decides who can join. Everyone can right now.")
end)

concommand.Add("heimdall", function(ply, _, args)
    -- The console only: a setup code decides which Discord server sees the chat here.
    if IsValid(ply) then
        return ply:PrintMessage(HUD_PRINTCONSOLE, "Run this in the server's own console.\n")
    end
    local command = commands[string.lower(args[1] or "")]
    if command then return command(args[2]) end
    core.log("Commands: heimdall setup CODE, heimdall status, heimdall addons, heimdall reconnect, heimdall forget, "
        .. "heimdall whitelist on/off, heimdall console on/off")
end, function(_, typed)
    typed = string.lower(string.Trim(typed))
    local found = {}
    for name in SortedPairs(commands) do
        if string.StartsWith(name, typed) then found[#found + 1] = "heimdall " .. name end
    end
    return found
end)

-- HTTP does not work until the server has started ticking.
timer.Create("heimdall.start", 1, 1, function()
    core.ready()
    if core.loadServer() then return core.reconnect() end
    core.log("Not set up yet. Get a code on the Heimdall dashboard, under Garry's Mod, and run: heimdall setup CODE")
end)
