-- What other addons use: panels that answer "show this player's inventory" from
-- Discord, and events that are posted there.

local core = Heimdall.core

local MAX_PANELS, MAX_EVENTS, MAX_FIELDS, MAX_ROWS = 25, 50, 20, 25
local MAX_LABEL, MAX_VALUE = 64, 200
-- How long a panel may take. The bot gives up a little later.
local ANSWER_SECONDS = 10
-- Panels read things from the server's database, so there is a limit to how many are asked for.
local MAX_REQUESTS, REQUEST_WINDOW = 20, 10
local MAX_WAITING, MAX_PER_SEND, MAX_AGE_SECONDS = 100, 20, 60
-- Filled in for every event.
local TAKEN_FIELDS = { player = true, member = true, server = true }

local panels, eventTypes = {}, {}

local function isKey(value)
    return isstring(value) and #value <= 32 and string.match(value, "^[a-z0-9_]+$") ~= nil
end

local function text(value, longest)
    if isbool(value) then return value and "Yes" or "No" end
    return string.sub(tostring(value), 1, longest)
end

-- Says what is wrong where the other addon called from.
local function refuse(name, problem)
    ErrorNoHaltWithStack("[Heimdall] " .. name .. ": " .. problem .. "\n")
    return false
end

-- ── Registering ────────────────────────────────────────────────────────────

local function sendRegistry()
    if core.state ~= "online" then return end
    local found = core.registered()
    found.groups = core.groups()
    core.send("registry", found)
end

-- Several addons registering together are one update.
local function changed()
    timer.Create("heimdall.registry", 3, 1, sendRegistry)
end
hook.Add("HeimdallConnected", "heimdall.data", changed)

-- Groups made since are added to the choices on the dashboard.
local lastGroups = ""
timer.Create("heimdall.groups", 60, 0, function()
    local groups = core.groups()
    table.sort(groups)
    local names = table.concat(groups, "\n")
    if names ~= lastGroups then
        lastGroups = names
        changed()
    end
end)

function core.registered()
    local found = { panels = {}, events = {} }
    for key, panel in SortedPairs(panels) do
        found.panels[#found.panels + 1] = { key = key, label = panel.label }
    end
    for key, event in SortedPairs(eventTypes) do
        found.events[#found.events + 1] = { key = key, label = event.label, fields = event.fields }
    end
    return found
end

local function register(name, list, most, key, options)
    if not isKey(key) then
        return refuse(name, "the name must be lower case letters, digits and _, at most 32.")
    end
    if not istable(options) then return refuse(name, "the second argument must be a table.") end
    if not list[key] and table.Count(list) >= most then
        return refuse(name, "there can be at most " .. most .. " of these.")
    end
    return true
end

function Heimdall.RegisterData(key, options)
    if not register("RegisterData", panels, MAX_PANELS, key, options) then return false end
    if not isfunction(options.fetch) then return refuse("RegisterData", "fetch must be a function.") end
    panels[key] = { label = text(options.label or key, MAX_LABEL), fetch = options.fetch }
    changed()
    return true
end

function Heimdall.RegisterEvent(key, options)
    if not register("RegisterEvent", eventTypes, MAX_EVENTS, key, options) then return false end
    local fields = {}
    for _, field in ipairs(istable(options.fields) and options.fields or {}) do
        if not isKey(field) then
            return refuse("RegisterEvent", "a field must be lower case letters, digits and _, at most 32.")
        end
        if TAKEN_FIELDS[field] then
            return refuse("RegisterEvent", "\"" .. field .. "\" is filled in for every event. Choose another name.")
        end
        fields[#fields + 1] = field
    end
    if #fields > MAX_FIELDS then return refuse("RegisterEvent", "there can be at most " .. MAX_FIELDS .. " fields.") end
    eventTypes[key] = { label = text(options.label or key, MAX_LABEL), fields = fields }
    changed()
    return true
end

function core.ready()
    hook.Run("HeimdallReady")
end

-- ── Panels ─────────────────────────────────────────────────────────────────

local function rowsOf(value)
    if not istable(value) then return nil end
    local rows = {}
    for _, row in ipairs(value) do
        if istable(row) and row.label ~= nil and #rows < MAX_ROWS then
            rows[#rows + 1] = {
                label = text(row.label, MAX_LABEL),
                value = row.value ~= nil and text(row.value, MAX_VALUE) or "",
            }
        end
    end
    return rows
end

local windowStart, requests = 0, 0

local function tooMany()
    if SysTime() - windowStart > REQUEST_WINDOW then windowStart, requests = SysTime(), 0 end
    requests = requests + 1
    return requests > MAX_REQUESTS
end

core.on["data.fetch"] = function(payload, frame)
    local answered = false
    local function answer(result)
        if answered then return end
        answered = true
        core.send("data.result", result, frame.id)
    end

    local panel = panels[payload.panel]
    if not panel or not isstring(payload.steamId) then return answer({ error = "The server does not offer that any more." }) end
    if tooMany() then return answer({ error = "The server is busy. Try again in a few seconds." }) end

    -- done(rows), or done(nil, "why not").
    local function done(rows, problem)
        rows = rowsOf(rows)
        answer(rows and { rows = rows } or { error = text(problem or "The addon had no answer.", MAX_VALUE) })
    end
    if not core.try("Panel " .. payload.panel, panel.fetch, payload.steamId, done) then
        return answer({ error = "The addon behind it failed. The server's console says why." })
    end
    timer.Simple(ANSWER_SECONDS, function() answer({ error = "The addon behind it did not answer in time." }) end)
end

-- ── Events ─────────────────────────────────────────────────────────────────

local waiting = {}
local warnedAt = -60

function Heimdall.Emit(key, ply, values)
    local event = eventTypes[key]
    if not event then return refuse("Emit", "no event is registered as \"" .. tostring(key) .. "\".") end
    if not IsValid(ply) or not ply:IsPlayer() then return refuse("Emit", "the second argument must be a player.") end
    if not core.server or not core.isPlayer(ply) then return false end
    if #waiting >= MAX_WAITING then
        table.remove(waiting, 1)
        if core.state == "online" and SysTime() - warnedAt >= 60 then
            warnedAt = SysTime()
            core.log("Events are emitted faster than Discord takes them. Some are left out.")
        end
    end
    local item = core.playerRef(ply)
    item.event, item.fields = key, {}
    for _, field in ipairs(event.fields) do
        local value
        if istable(values) then value = values[field] end
        item.fields[field] = value ~= nil and text(value, MAX_VALUE) or ""
    end
    waiting[#waiting + 1] = { at = SysTime(), item = item }
    return true
end

timer.Create("heimdall.events", 1, 0, function()
    if #waiting == 0 or core.state ~= "online" then return end
    local items = {}
    while #waiting > 0 and #items < MAX_PER_SEND do
        local first = table.remove(waiting, 1)
        if SysTime() - first.at <= MAX_AGE_SECONDS then items[#items + 1] = first.item end
    end
    if #items > 0 then core.send("data.event", { events = items }) end
end)
