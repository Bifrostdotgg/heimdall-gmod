-- Console commands from the dashboard. Off until the owner runs `heimdall console on`
-- in this server's own console.

local core = Heimdall.core

-- The game silently skips a line of more than about 500.
local MAX_LENGTH = 400

-- What a line would run, one name for each command in it.
local function namesIn(line)
    local names, quoted, start = {}, false, 1
    for i = 1, #line + 1 do
        local char = string.sub(line, i, i)
        if char == '"' then quoted = not quoted end
        if i > #line or (char == ";" and not quoted) then
            local name = string.match(string.sub(line, start, i - 1), '^[%s"]*([^%s";]+)')
            if name then names[#names + 1] = name end
            start = i + 1
        end
    end
    return names
end

local function run(payload)
    if not core.switches.console then return { error = "off" } end
    local line = payload.command
    if not isstring(line) or line == "" or #line > MAX_LENGTH or string.find(line, "%c") then return { error = "blocked" } end
    for _, name in ipairs(namesIn(line)) do
        if IsConCommandBlocked(name) then return { error = "blocked" } end
    end
    local by = string.gsub(tostring(payload.by), "%c", "")
    core.log("%s ran from the dashboard: %s", by, line)
    -- It raises an error for what it does not run.
    return pcall(game.ConsoleCommand, line .. "\n") and { ok = true } or { error = "blocked" }
end

core.on["console.run"] = function(payload, frame)
    core.send("console.ran", run(payload), frame.id)
end
