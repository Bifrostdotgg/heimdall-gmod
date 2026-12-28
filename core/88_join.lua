-- Only linked members can join. The game wants an answer while the player is still
-- connecting, so this server keeps its own list of who is linked, in its database, and
-- a few unused codes to give to someone who is not. The list also holds while the bot
-- cannot be reached.

local core = Heimdall.core
local query = core.query

local STATE = "join"
-- One player at a time changes in between. This is for a change that got lost.
local READ_AGAIN_SECONDS = 3600
local PAGE_GAP_SECONDS = 0.5
local ANSWER_SECONDS = 60
-- After no answer. The last one repeats.
local RETRY_SECONDS = { 15, 60, 300 }
-- How long the bot keeps a code, less a moment for it to get there.
local CODE_SECONDS = 590
local FEW_CODES = 5
local CHECK_SECONDS = 2
-- Steam confirms who someone is some seconds after they join.
local GIVE_UP_SECONDS = 180
local ASK_AGAIN_SECONDS = 45

query([[CREATE TABLE IF NOT EXISTS heimdall_join (
    steamid TEXT PRIMARY KEY, ok INTEGER NOT NULL, expires INTEGER NOT NULL, round INTEGER NOT NULL)]])
-- Who was given which code here, and at which address. Addresses are never sent to the bot.
query([[CREATE TABLE IF NOT EXISTS heimdall_join_codes (
    steamid TEXT NOT NULL, code TEXT NOT NULL, ip TEXT NOT NULL, given INTEGER NOT NULL, PRIMARY KEY (steamid, code))]])

-- { role, readAt, round, discordName, roleName }. `role` is the one the list was made for.
-- There is no list yet without it.
local list = core.readState(STATE)
-- Kept, for a server that starts while the bot is offline.
core.settings.linkedOnly = list.linkedOnly == true
core.settings.joinInvite = isstring(list.invite) and list.invite or ""
core.settings.joinRole = isstring(list.wanted) and list.wanted or ""

local function save() core.writeState(STATE, list) end

function core.isLinkedOnly()
    return core.settings.linkedOnly and not core.switches.joinOff
end

-- Until the first list is complete nobody would be on it, so everyone can join.
function core.isJoinReady()
    return list.role ~= nil
end

-- ── Who can join ───────────────────────────────────────────────────────────

local spare = {}
local asked = 0

local function askForCodes()
    if core.state ~= "online" or not core.isLinkedOnly() or #spare > FEW_CODES or SysTime() - asked < 5 then return end
    asked = SysTime()
    core.send("join.codes", {})
end

core.on["join.codes"] = function(payload)
    if not istable(payload.codes) then return end
    spare = {}
    for _, code in ipairs(payload.codes) do
        if isstring(code) then spare[#spare + 1] = code end
    end
end

local function rowOf(steamId)
    local rows = query("SELECT ok, expires FROM heimdall_join WHERE steamid = ? AND (expires = 0 OR expires > ?)",
        steamId, os.time())
    return rows and { ok = tonumber(rows[1].ok) == 1, pass = tonumber(rows[1].expires) > 0 } or nil
end

local function address(text)
    return (string.gsub(text or "", ":%d+$", ""))
end

local function isPrivate(ip)
    local a, b = string.match(ip, "^(%d+)%.(%d+)%.%d+%.%d+$")
    a, b = tonumber(a), tonumber(b)
    return not a or a == 10 or a == 127 or (a == 192 and b == 168) or (a == 172 and b >= 16 and b <= 31)
        or (a == 100 and b >= 64 and b <= 127)
end

-- The code this player was given a moment ago, or a new one. Nil when there is none.
local function codeFor(steamId, ip)
    local rows = query("SELECT code FROM heimdall_join_codes WHERE steamid = ? AND ip = ? AND given > ? ORDER BY given DESC LIMIT 1",
        steamId, ip, os.time() - CODE_SECONDS)
    local code = rows and rows[1].code or table.remove(spare)
    if not code then return nil end
    -- Given again now: the bot counts its ten minutes from the last time it hears of it.
    query("REPLACE INTO heimdall_join_codes (steamid, code, ip, given) VALUES (?, ?, ?, ?)", steamId, code, ip, os.time())
    return code
end

local function discord()
    local name = isstring(list.discordName) and list.discordName ~= "" and (list.discordName .. " Discord server") or "Discord server"
    return "the " .. name .. (core.settings.joinInvite ~= "" and (" (" .. core.settings.joinInvite .. ")") or "")
end

local function refusal(steamId, name, ip)
    local row = rowOf(steamId)
    if row and row.ok then return nil end
    local online = core.state == "online"
    local role = isstring(list.roleName) and list.roleName ~= "" and list.roleName or nil
    -- Every time, the bot looks again too, in case this list is behind.
    if row and not row.pass then
        if online then core.send("join.refused", { steamId = steamId, name = name }) end
        return "This Steam account is linked, but its Discord account "
            .. (role and ("needs the role \"" .. role .. "\" in ") or "is not in ") .. discord() .. "."
    end
    local code = online and codeFor(steamId, ip) or nil
    if online then core.send("join.refused", { steamId = steamId, name = name, code = code }) end
    askForCodes()
    if core.keyRefused then
        core.log("The bot does not accept this server's key, so nobody new can link. To let everyone join: heimdall whitelist off")
    end
    return "Only linked members" .. (role and (" with the role \"" .. role .. "\"") or "")
        .. " can join this server.\n\n" .. (code
        and ("To link this Steam account, join " .. discord() .. "\nand type this there within 10 minutes:\n\n/gmod link " .. code
            .. "\n\nThen connect again.")
        or ("Linking is not possible right now. Join " .. discord() .. " and try again in a few minutes."))
end

hook.Add("CheckPassword", "heimdall.join", function(steamId, ip, _, _, name)
    if not core.isLinkedOnly() or not core.isJoinReady() then return end
    -- A banned player is told about the ban.
    if core.punishment(steamId, "ban") then return end
    local message = refusal(steamId, string.gsub(isstring(name) and name or "", "%c", ""), address(ip))
    if message then
        core.log("%s (%s) was turned away: not linked, or without the role.", tostring(name), steamId)
        return false, message
    end
end)

-- ── A player who used the code ─────────────────────────────────────────────

-- They were let in on the word of their game. The bot links them once Steam has
-- confirmed who they are, and if they came from the address that got the very code
-- that was used: anyone can ask for one under someone else's Steam ID.
local waiting = {}
-- When the bot was last told of a player. Again, if it does not answer.
local told = {}

local function finish(ply)
    local steamId = ply:SteamID64()
    local ip = address(ply:IPAddress())
    -- An address that everyone behind it shares says nothing about who this is.
    local rows = not isPrivate(ip) and query("SELECT code FROM heimdall_join_codes WHERE steamid = ? AND ip = ? ORDER BY given DESC LIMIT 20",
        steamId, ip) or {}
    local here = core.playerRef(ply)
    here.codes = {}
    for i, row in ipairs(rows) do here.codes[i] = row.code end
    core.whenReady(ply, function() core.send("join.here", here) end)
end

core.on["join.done"] = function(payload)
    local ply = core.playerBySteamId(payload.steamId)
    if ply then waiting[ply], told[ply] = nil, nil end
end

local function checkWaiting()
    for ply, since in pairs(waiting) do
        local confirmed = IsValid(ply) and ply:IsFullyAuthenticated()
        if not IsValid(ply) or (not confirmed and SysTime() - since > GIVE_UP_SECONDS) then
            waiting[ply], told[ply] = nil, nil
        elseif confirmed and core.state == "online" and SysTime() - (told[ply] or -ASK_AGAIN_SECONDS) >= ASK_AGAIN_SECONDS then
            told[ply] = SysTime()
            finish(ply)
        end
    end
    if next(waiting) == nil then timer.Remove("heimdall.join.waiting") end
end

hook.Add("PlayerInitialSpawn", "heimdall.join", function(ply)
    if not core.isPlayer(ply) then return end
    local row = rowOf(ply:SteamID64())
    if not row or not row.pass then return end
    waiting[ply] = SysTime()
    timer.Create("heimdall.join.waiting", CHECK_SECONDS, 0, checkWaiting)
end)

-- ── Keeping up with the bot ────────────────────────────────────────────────

-- The page that was asked for, or nil.
local wanted = nil
local round, failures = 0, 0
local readFrom

local function store(row, newRound)
    if not isstring(row.steamId) then return true end
    if row.forget == true then
        local _, ok = query("DELETE FROM heimdall_join WHERE steamid = ?", row.steamId)
        return ok
    end
    local _, ok = query("REPLACE INTO heimdall_join (steamid, ok, expires, round) VALUES (?, ?, ?, ?)",
        row.steamId, row.ok == true and 1 or 0, tonumber(row["until"]) or 0, newRound)
    return ok
end

local function retry()
    failures = math.min(failures + 1, #RETRY_SECONDS)
    local after = wanted or ""
    wanted = nil
    timer.Create("heimdall.join.next", RETRY_SECONDS[failures], 1, function() readFrom(after) end)
end

function readFrom(after)
    if core.state ~= "online" or not core.settings.linkedOnly then
        wanted = nil
        return
    end
    wanted = after
    timer.Create("heimdall.join.answer", ANSWER_SECONDS, 1, retry)
    core.send("join.pull", { after = after })
end

local function readAll()
    askForCodes()
    round = (tonumber(list.round) or 0) + 1
    failures = 0
    timer.Remove("heimdall.join.next")
    readFrom("")
end

core.on["join.page"] = function(payload)
    if wanted == nil or payload.after ~= wanted or not istable(payload.rows) then return end
    -- Made for the role that was chosen before.
    if payload.role ~= core.settings.joinRole then return end
    timer.Remove("heimdall.join.answer")
    sql.Begin()
    local ok = true
    for _, row in ipairs(payload.rows) do ok = ok and store(row, round) end
    if ok and not payload.next then
        _, ok = query("DELETE FROM heimdall_join WHERE round < ?", round)
        query("DELETE FROM heimdall_join_codes WHERE given < ?", os.time() - 2 * 86400)
    end
    if not ok then
        sql.Query("ROLLBACK")
        return retry()
    end
    sql.Commit()
    failures = 0
    if isstring(payload.next) then
        wanted = nil
        return timer.Create("heimdall.join.next", PAGE_GAP_SECONDS, 1, function() readFrom(payload.next) end)
    end
    wanted = nil
    if not list.role then core.log("Only linked members can join from now on.") end
    list.role, list.round, list.readAt = core.settings.joinRole, round, os.time()
    list.discordName, list.roleName = payload.discordName, payload.roleName
    save()
    core.reportSwitches()
end

core.on["join.set"] = function(payload)
    -- In the newest round, so the end of a list being read now does not remove it.
    store(payload, math.max(round, tonumber(list.round) or 0))
end

-- Reads the list if there is none for these settings, or it is old.
local function keepUp()
    if core.state ~= "online" or not core.settings.linkedOnly then return end
    askForCodes()
    if wanted ~= nil or timer.Exists("heimdall.join.next") then return end
    local age = os.time() - (tonumber(list.readAt) or 0)
    if list.role ~= core.settings.joinRole or age < 0 or age > READ_AGAIN_SECONDS then readAll() end
end
timer.Create("heimdall.join", 60, 0, keepUp)

core.listen("HeimdallSettings", function()
    local now = core.settings
    if list.linkedOnly ~= now.linkedOnly or list.invite ~= now.joinInvite or list.wanted ~= now.joinRole then
        local roleChanged = list.wanted ~= now.joinRole
        list.linkedOnly, list.invite, list.wanted = now.linkedOnly, now.joinInvite, now.joinRole
        -- Off: the bot says nothing about changes meanwhile, so what is here gets old.
        if not now.linkedOnly then list.role = nil end
        save()
        core.reportSwitches()
        if roleChanged and now.linkedOnly and core.state == "online" then return readAll() end
    end
    keepUp()
end)

core.listen("HeimdallConnected", function()
    -- What was asked on the connection before is not coming.
    wanted, spare, asked = nil, {}, 0
    timer.Remove("heimdall.join.answer")
    timer.Remove("heimdall.join.next")
    -- Whatever changed while this server was away. The list it has counts until then.
    timer.Simple(0, function()
        if core.state == "online" and core.settings.linkedOnly and wanted == nil then readAll() end
    end)
end)

-- Removed on the dashboard. Nobody could be linked any more, so everyone can join.
local function removed()
    if not core.settings.linkedOnly then return end
    core.settings.linkedOnly = false
    core.log("This server was removed on the Heimdall dashboard, so everyone can join.")
    core.announce("HeimdallSettings")
end
core.listen("HeimdallServerRemoved", removed)
core.on.removed = function(_, frame)
    removed()
    core.send("removed.ok", {}, frame.id)
end

core.listen("HeimdallServerChanged", function()
    query("DELETE FROM heimdall_join")
    query("DELETE FROM heimdall_join_codes")
    list, spare = {}, {}
    core.settings.linkedOnly, core.settings.joinRole, core.settings.joinInvite = false, "", ""
    save()
end)
