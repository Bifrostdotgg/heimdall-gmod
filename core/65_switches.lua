-- What the owner decides in this server's own console, and nobody can change from
-- outside. The bot is told, for the dashboard to show.

local core = Heimdall.core

local STATE = "switches"

local saved = core.readState(STATE)
for name in pairs(core.switches) do core.switches[name] = saved[name] == true end

function core.setSwitch(name, on)
    core.switches[name] = on
    core.writeState(STATE, core.switches)
    core.send("switches", core.switches)
end

core.listen("HeimdallServerChanged", function()
    -- They were meant for the Discord server this one was connected to.
    for name in pairs(core.switches) do core.switches[name] = false end
    core.writeState(STATE, core.switches)
end)
