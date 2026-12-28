-- Keeps the ban list of the server's admin mod and the bot's list the same. Off until
-- it is turned on for this server on the dashboard.
--
-- What both had when they last agreed is kept, and says who changed something since:
-- a ban that only the admin mod still has is a new one if they never agreed on it, and
-- was lifted by the bot if they did. One that is missing from the admin mod is always
-- put back, because a server that lost its database must not unban everyone. Only its
-- unban command, seen as it happens, lifts a ban.

local core = Heimdall.core
local query = core.query

-- FAdmin reads its bans from a database some time after the server starts.
local SETTLE_SECONDS = 30
-- Admin mods count in minutes from their own clock.
local SAME_SECONDS = 120
-- Each change writes to the admin mod's database, so a long list is spread out.
local PER_STEP, STEP_SECONDS = 20, 0.1
local MAX_REPORTS, MAX_ASKED = 40, 100
local REPORT_GAP_SECONDS, ANSWER_SECONDS, RETRY_SECONDS = 1.5, 30, 60
-- Who the admin mod says banned someone.
local ADMIN = "Heimdall"

-- ── The admin mods ─────────────────────────────────────────────────────────

-- "STEAM_0:1:5" as a SteamID64, or nil for anything that is not a person. A list can hold
-- others that were typed wrong, which ban nobody.
local function to64(steamId)
    if not isstring(steamId) or not string.match(steamId, "^STEAM_0:[01]:%d+$") then return nil end
    local id = util.SteamIDTo64(steamId)
    return id ~= "0" and util.SteamIDFrom64(id) == steamId and id or nil
end

-- Who did something, or nil for the server's console.
local function person(name, steamId)
    local id = to64(steamId)
    if not id and isstring(name) and string.lower(name) == "console" then return nil end
    return (id or (isstring(name) and name ~= "")) and { name = isstring(name) and name or nil, steamId = id } or nil
end

local function personOf(ply)
    return IsValid(ply) and ply:IsPlayer() and person(ply:Nick(), ply:SteamID()) or nil
end

local function minutesLeft(expires)
    return expires == 0 and 0 or math.max(math.ceil((expires - os.time()) / 60), 1)
end

-- Each: bans() gives { [SteamID64] = { expires, reason, name, at, by } } where expires 0
-- is permanent, and add() and remove() change the list the way its own commands do.
local mods = {}

mods.ulx = {
    present = function() return ULib ~= nil and istable(ULib.bans) and isfunction(ULib.addBan) and isfunction(ULib.unban) end,
    read = function(ban)
        -- "Name(STEAM_0:1:5)", or "(Console)".
        local admin = isstring(ban.modified_admin) and ban.modified_admin or ban.admin
        local name, steamId = string.match(isstring(admin) and admin or "", "^(.*)%((STEAM_%d:%d:%d+)%)$")
        return {
            expires = tonumber(ban.unban) or 0, reason = ban.reason, name = ban.name,
            at = tonumber(ban.time), by = person(name, steamId),
        }
    end,
    list = function() return ULib.bans end,
    add = function(steamId, ban) ULib.addBan(steamId, minutesLeft(ban.expires), ban.reason, ban.name, ADMIN) end,
    remove = function(steamId) ULib.unban(steamId) end,
}

mods.fadmin = {
    present = function() return FAdmin ~= nil and istable(FAdmin.BANS) end,
    read = function(ban)
        return {
            expires = tonumber(ban.time) or 0, reason = ban.reason, name = ban.name,
            by = person(ban.adminname, ban.adminsteam),
        }
    end,
    list = function() return FAdmin.BANS end,
    add = function(steamId, ban)
        -- The hook saves it to FAdmin's database.
        if hook.Call("FAdmin_StoreBan", nil, steamId, ban.name, minutesLeft(ban.expires), ban.reason, ADMIN, "") == true then
            return
        end
        FAdmin.BANS[steamId] = {
            time = ban.expires, name = ban.name, reason = ban.reason, adminname = ADMIN, adminsteam = "",
        }
    end,
    remove = function(steamId)
        hook.Call("FAdmin_UnBan", nil, NULL, steamId)
        FAdmin.BANS[steamId] = nil
        RunConsoleCommand("removeid", steamId)
    end,
}

-- "ulx" or "fadmin". ULX goes first: DarkRP brings FAdmin along even where nobody uses it.
function core.adminMod()
    return mods.ulx.present() and "ulx" or mods.fadmin.present() and "fadmin" or nil
end

local function current()
    return mods[core.adminMod()]
end

local function inForce(expires)
    return expires == 0 or expires > os.time()
end

-- The ban a player has in the admin mod right now.
local function banOf(mod, steamId)
    local ban = mod.list()[util.SteamIDFrom64(steamId)]
    ban = istable(ban) and mod.read(ban) or nil
    return ban and inForce(ban.expires) and ban or nil
end

local function bansOf(mod)
    local bans = {}
    for steamId, ban in pairs(mod.list()) do
        local id = to64(steamId)
        local found = id and istable(ban) and mod.read(ban)
        if found and inForce(found.expires) then bans[id] = found end
    end
    return bans
end

local function same(a, b)
    return a == b or (a ~= 0 and b ~= 0 and math.abs(a - b) <= SAME_SECONDS)
end

-- ── What is kept ───────────────────────────────────────────────────────────

query([[CREATE TABLE IF NOT EXISTS heimdall_bansync_agreed (
    steamid TEXT PRIMARY KEY, id TEXT NOT NULL, expires INTEGER NOT NULL)]])
-- What happened in game and the bot has not confirmed yet, oldest first.
query([[CREATE TABLE IF NOT EXISTS heimdall_bansync_reports (
    number INTEGER PRIMARY KEY AUTOINCREMENT, steamid TEXT NOT NULL, item TEXT NOT NULL, done INTEGER NOT NULL)]])

local STATE = "bansync"
local on = core.readState(STATE).on == true
-- Until the bot sends the settings again, which it may do one at a time.
core.settings.banSync = on

local agreed, pending = {}, {}
for _, row in ipairs(query("SELECT steamid, id, expires FROM heimdall_bansync_agreed") or {}) do
    agreed[row.steamid] = { id = row.id, expires = tonumber(row.expires) }
end
-- How many reports about a player are on their way. Until the bot's list shows what
-- came of them, the lists say nothing about this player.
for _, row in ipairs(query("SELECT steamid FROM heimdall_bansync_reports") or {}) do
    pending[row.steamid] = (pending[row.steamid] or 0) + 1
end

local function agree(steamId, ban)
    local before = agreed[steamId]
    if before and before.id == ban.id and before.expires == ban.expires then return end
    agreed[steamId] = { id = ban.id, expires = ban.expires }
    query("REPLACE INTO heimdall_bansync_agreed (steamid, id, expires) VALUES (?, ?, ?)", steamId, ban.id, ban.expires)
end

local function forget(steamId)
    if not agreed[steamId] then return end
    agreed[steamId] = nil
    query("DELETE FROM heimdall_bansync_agreed WHERE steamid = ?", steamId)
end

-- Bans the bot took in without keeping them, by when they end. They stay the admin mod's own.
local refused = {}

local function clear()
    agreed, pending, refused = {}, {}, {}
    query("DELETE FROM heimdall_bansync_agreed")
    query("DELETE FROM heimdall_bansync_reports")
end

-- ── Telling the bot ────────────────────────────────────────────────────────

local waiting = false

local function flush()
    if not on or waiting or core.state ~= "online" then return end
    local rows = query("SELECT number, item FROM heimdall_bansync_reports WHERE done = 0 ORDER BY number LIMIT ?", MAX_REPORTS)
    if not rows then return end
    local items = {}
    for i, row in ipairs(rows) do items[i] = core.parseJSON(row.item) or {} end
    waiting = true
    timer.Create("heimdall.bansync.reports", ANSWER_SECONDS, 1, function()
        waiting = false
        flush()
    end)
    core.send("punish.report", { sentAt = os.time(), items = items })
end

-- When the bot confirmed each report. Its list shows it from the next read on.
local confirmedAt = {}

core.on["punish.reported"] = function(payload)
    if not waiting or not istable(payload.keys) then return end
    waiting = false
    local ids = istable(payload.bans) and payload.bans or {}
    local confirmed = {}
    for _, key in ipairs(payload.keys) do confirmed[key] = true end
    local any = false
    sql.Begin()
    for _, row in ipairs(query("SELECT number, item FROM heimdall_bansync_reports WHERE done = 0 ORDER BY number LIMIT ?", MAX_REPORTS) or {}) do
        local item = core.parseJSON(row.item)
        if not item or confirmed[item.key] then
            any = true
            confirmedAt[row.number] = SysTime()
            query("UPDATE heimdall_bansync_reports SET done = 1 WHERE number = ?", row.number)
            if item and item.kind == "ban" then
                -- From here on both know it, so when it is gone from the bot's list it was lifted.
                local expires, id = item.expiresAt or 0, ids[item.key]
                refused[item.steamId] = not id and expires or nil
                if id then agree(item.steamId, { id = id, expires = expires }) end
            end
        end
    end
    sql.Commit()
    if any then core.pullPunishments() end
    timer.Create("heimdall.bansync.reports", any and REPORT_GAP_SECONDS or RETRY_SECONDS, 1, flush)
end

local function report(steamId, item)
    -- The key lets the bot recognise one that it already has.
    item.key = string.format("%d-%d", os.time(), math.random(1, 2 ^ 31 - 1))
    item.steamId = steamId
    item.at = math.min(item.at or os.time(), os.time())
    pending[steamId] = (pending[steamId] or 0) + 1
    query("INSERT INTO heimdall_bansync_reports (steamid, item, done) VALUES (?, ?, 0)", steamId, core.toJSON(item))
    if not waiting then timer.Create("heimdall.bansync.reports", 0.5, 1, flush) end
end

local function banItem(ban)
    return {
        kind = "ban", name = ban.name, reason = isstring(ban.reason) and string.sub(ban.reason, 1, 400) or nil,
        at = ban.at, by = ban.by, found = ban.found,
        expiresAt = ban.expires ~= 0 and ban.expires or nil,
    }
end

-- Reports that the list we just read can be trusted to include.
local function settle(readSince)
    for _, row in ipairs(query("SELECT number, steamid FROM heimdall_bansync_reports WHERE done = 1") or {}) do
        if (confirmedAt[row.number] or 0) < readSince then
            confirmedAt[row.number] = nil
            pending[row.steamid] = (pending[row.steamid] or 1) > 1 and pending[row.steamid] - 1 or nil
            query("DELETE FROM heimdall_bansync_reports WHERE number = ?", row.number)
        end
    end
end

-- ── Comparing ──────────────────────────────────────────────────────────────

-- What to do for each player so both lists are the same: a list of { what, steamId, ban }.
--   "report"  the admin mod has a ban the bot has to hear of
--   "add"     the bot has one the admin mod needs
--   "ask"     the bot no longer has one they agreed on
--   "agree"   both have it
local function compare(mod, before)
    local ours, theirs, found = core.bans(), bansOf(mod), {}
    local function add(what, steamId, ban) found[#found + 1] = { what = what, steamId = steamId, ban = ban } end
    local function wasRefused(steamId, ban) return refused[steamId] and same(refused[steamId], ban.expires) end
    for steamId, ban in pairs(ours) do
        local other, last = theirs[steamId], before[steamId]
        if pending[steamId] then
            -- Not known yet.
        elseif not other then
            add("add", steamId, ban)
        elseif same(ban.expires, other.expires) then
            add("agree", steamId, ban)
        elseif last and same(last.expires, ban.expires) and not wasRefused(steamId, other) then
            -- Changed in the admin mod while nobody was listening, at a time nobody knows.
            other.at = nil
            add("report", steamId, other)
        else
            add("add", steamId, ban)
        end
    end
    for steamId, other in pairs(theirs) do
        local last = before[steamId]
        if not ours[steamId] and not pending[steamId] then
            if last and same(last.expires, other.expires) then
                add("ask", steamId, last)
            elseif not same(other.expires, os.time()) and not wasRefused(steamId, other) then
                other.found = true
                add("report", steamId, other)
            end
        end
    end
    for steamId in pairs(before) do
        if not ours[steamId] and not theirs[steamId] and not pending[steamId] then add("forget", steamId) end
    end
    return found
end

-- ── Making them the same ───────────────────────────────────────────────────

-- Set while this changes the admin mod's list, which announces that like any other change.
local applying = false

local function change(what, steamId, ban)
    local mod = current()
    if not mod then return end
    applying = true
    core.try("Changing the admin mod's bans", mod[what], util.SteamIDFrom64(steamId), ban)
    applying = false
end

local work, compareAgain = {}, false
local reconcile

local function doSome()
    for _ = 1, PER_STEP do
        local item = table.remove(work)
        if not item then return end
        local steamId, ban = item.steamId, item.ban
        -- Something may have happened to them since the lists were compared.
        if not pending[steamId] then
            if item.what == "add" then
                change("add", steamId, ban)
                agree(steamId, ban)
            elseif item.what == "report" then
                local mod = current()
                local now = mod and banOf(mod, steamId)
                if now and now.expires == ban.expires then report(steamId, banItem(ban)) end
            elseif item.what == "agree" then
                agree(steamId, ban)
            elseif item.what == "forget" then
                forget(steamId)
            end
        end
    end
end

local function step()
    if not on then work = {} end
    -- One write to disk instead of one for each.
    sql.Begin()
    doSome()
    sql.Commit()
    if #work > 0 then return end
    timer.Remove("heimdall.bansync.work")
    if compareAgain then reconcile() end
end

local asked = {}

function reconcile()
    local mod = current()
    if not on or not mod then return end
    compareAgain = #work > 0
    if compareAgain then return end
    local ask = {}
    for _, item in ipairs(compare(mod, agreed)) do
        if item.what ~= "ask" then
            work[#work + 1] = item
        elseif #ask < MAX_ASKED then
            ask[#ask + 1] = item.ban.id
            asked[item.ban.id] = item.steamId
        end
    end
    if #work > 0 then timer.Create("heimdall.bansync.work", STEP_SECONDS, 0, step) end
    -- Not taken from its absence alone: a list that got lost must not unban anyone.
    if #ask > 0 and core.state == "online" then core.send("punish.gone", { ids = ask }) end
end

-- Which of those bans ended, and which the bot has no record of at all.
core.on["punish.ended"] = function(payload)
    if not on or not istable(payload.ended) or not istable(payload.unknown) then return end
    local function each(ids, fn)
        for _, id in ipairs(ids) do
            local steamId = asked[id]
            asked[id] = nil
            if steamId and not pending[steamId] and agreed[steamId] and agreed[steamId].id == id then fn(steamId) end
        end
    end
    each(payload.ended, function(steamId)
        change("remove", steamId)
        forget(steamId)
    end)
    -- Then it is the admin mod's own again, and gets reported as one.
    each(payload.unknown, forget)
    if #payload.ended + #payload.unknown > 0 then timer.Create("heimdall.bansync.again", 1, 1, reconcile) end
end

-- Whether both lists have been read since the server started.
local listRead, settled = false, false

core.listen("HeimdallPunishmentsRead", function(since)
    listRead = true
    settle(since)
    if settled then reconcile() end
end)

core.listen("HeimdallConnected", function()
    waiting = false
    flush()
end)

timer.Simple(SETTLE_SECONDS, function()
    settled = true
    if listRead then reconcile() end
end)

core.listen("HeimdallSettings", function()
    local wanted = core.settings.banSync == true
    if wanted == on then return end
    on = wanted
    core.writeState(STATE, { on = on })
    -- Turning it on again later begins like the first time, with a preview.
    clear()
    if on and listRead and settled then reconcile() end
end)

core.listen("HeimdallServerChanged", function()
    on = false
    core.settings.banSync = false
    core.writeState(STATE, {})
    clear()
end)

-- The preview on the dashboard. Changes nothing.
core.on["punish.compare"] = function(_, frame)
    local mod = current()
    if not mod or not listRead or not settled then
        return core.send("punish.compared", { error = mod and "starting" or "no_admin_mod" }, frame.id)
    end
    local counts = { report = 0, add = 0, agree = 0 }
    for _, item in ipairs(compare(mod, {})) do counts[item.what] = (counts[item.what] or 0) + 1 end
    core.send("punish.compared", {
        adminMod = table.Count(bansOf(mod)), heimdall = table.Count(core.bans()),
        toHeimdall = counts.report, toAdminMod = counts.add,
    }, frame.id)
end

-- ── What staff do in game ──────────────────────────────────────────────────

local function banned(steamId, ban)
    local id = to64(steamId)
    if applying or not on or not id then return end
    local ours = core.bans()[id]
    -- Written again by something else, not changed.
    if ours and not pending[id] and same(ours.expires, ban.expires) then return end
    ban.at = os.time()
    report(id, banItem(ban))
end

local function unbanned(steamId, by)
    local id = to64(steamId)
    if applying or not on or not id then return end
    -- Admin mods also say this for someone who was not banned.
    if not pending[id] and not agreed[id] and not core.bans()[id] then return end
    report(id, { kind = "unban", by = by })
    forget(id)
    core.forgetBan(id)
end

local function kicked(steamId, name, reason, by)
    local id = to64(steamId)
    if not on or not id then return end
    -- A ban kicks as well, just before it is stored.
    timer.Simple(1, function()
        local mod = current()
        if on and mod and not banOf(mod, id) then
            report(id, { kind = "kick", name = name, reason = reason, by = by })
        end
    end)
end

hook.Add("ULibPlayerBanned", "heimdall.bansync", function(steamId, ban)
    if istable(ban) then banned(steamId, mods.ulx.read(ban)) end
end)
hook.Add("ULibPlayerUnBanned", "heimdall.bansync", function(steamId, admin)
    -- Without an admin it is ULX clearing away one that ran out, also when it was made longer
    -- since. The console is NULL.
    if admin ~= nil then unbanned(steamId, personOf(admin)) end
end)
hook.Add("ULibPlayerKicked", "heimdall.bansync", function(steamId, reason, admin)
    -- Without an admin another addon did it, for example for being away.
    if admin == nil then return end
    local ply = player.GetBySteamID(steamId)
    kicked(steamId, ply and ply:Nick(), reason, personOf(admin))
end)

hook.Add("FAdmin_StoreBan", "heimdall.bansync", function(steamId, name, minutes, reason, adminName, adminSteamId)
    if core.adminMod() ~= "fadmin" then return end
    minutes = tonumber(minutes) or 60
    banned(steamId, {
        expires = minutes == 0 and 0 or os.time() + math.ceil(minutes * 60), name = name, reason = reason,
        by = person(adminName, adminSteamId),
    })
end)
hook.Add("FAdmin_UnBan", "heimdall.bansync", function(admin, steamId)
    if core.adminMod() == "fadmin" then unbanned(steamId, personOf(admin)) end
end)
hook.Add("FAdmin_Kick", "heimdall.bansync", function(admin, ply, reason)
    if core.adminMod() == "fadmin" and IsValid(ply) then
        kicked(ply:SteamID(), ply:Nick(), reason, personOf(admin))
    end
end)
