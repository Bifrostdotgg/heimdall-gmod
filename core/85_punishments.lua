-- Bans, mutes, kicks and warnings. The bot decides who has one. This keeps a copy of
-- the bans and mutes in the server's own database, so they also hold while the bot
-- cannot be reached, and applies them.

local core = Heimdall.core

local PULL_SECONDS = 300
-- The bot allows 150 a minute.
local PAGE_GAP_SECONDS = 0.5
local ANSWER_SECONDS = 30
-- After no answer or a database error. The last one repeats.
local RETRY_SECONDS = { 5, 15, 60 }
-- One that ran out is kept this long, in case this server's clock was only wrong.
local KEEP_SECONDS = 86400
-- A player who just joined is still loading and would miss a line in chat.
local READ_SECONDS = 12
local TELL_SECONDS = 3
-- ULib runs hooks in order of priority. The game itself ignores this.
local FIRST = HOOK_HIGH

-- ── The copy ───────────────────────────────────────────────────────────────

-- "?" is replaced by the next value. Returns rows, or nil for none, and whether it worked.
function core.query(text, ...)
    local values, n = { ... }, 0
    text = string.gsub(text, "%?", function()
        n = n + 1
        local value = values[n]
        return isnumber(value) and string.format("%d", value) or sql.SQLStr(value)
    end)
    local rows = sql.Query(text)
    if rows == false then
        core.log("The database failed: %s", sql.LastError())
        return nil, false
    end
    return rows, true
end
local query = core.query

query([[CREATE TABLE IF NOT EXISTS heimdall_punishments (
    id TEXT PRIMARY KEY, steamid TEXT NOT NULL, type TEXT NOT NULL, name TEXT NOT NULL, reason TEXT NOT NULL,
    code TEXT NOT NULL, expires INTEGER NOT NULL, round INTEGER NOT NULL)]])
query("CREATE INDEX IF NOT EXISTS heimdall_punishments_player ON heimdall_punishments (steamid)")
query("CREATE TABLE IF NOT EXISTS heimdall_punishments_sync (one INTEGER PRIMARY KEY, cursor TEXT NOT NULL, round INTEGER NOT NULL, appeals TEXT NOT NULL)")

-- Where this server is in the bot's list. A new round begins when the bot sends the
-- whole list again; what is left of the round before goes once it is complete.
local place = query("SELECT cursor, round, appeals FROM heimdall_punishments_sync WHERE one = 1")
local cursor = place and place[1].cursor or ""
local round = place and tonumber(place[1].round) or 0
-- Where a banned player can appeal. The code of the ban goes after it. "" for nowhere.
local appeals = place and place[1].appeals or ""

-- What a player has of one kind: { reason, expires, code }, where 0 never expires. The
-- longest, when there are more.
function core.punishment(steamId, kind)
    local rows = query([[SELECT reason, expires, code FROM heimdall_punishments
        WHERE steamid = ? AND type = ? AND (expires = 0 OR expires > ?)
        ORDER BY expires = 0 DESC, expires DESC LIMIT 1]], steamId, kind, os.time())
    return rows and { reason = rows[1].reason, expires = tonumber(rows[1].expires), code = rows[1].code } or nil
end

-- Every ban in force, by SteamID64. The longest, when a player has more.
function core.bans()
    local bans = {}
    for _, row in ipairs(query([[SELECT id, steamid, name, reason, expires FROM heimdall_punishments
        WHERE type = 'ban' AND (expires = 0 OR expires > ?) ORDER BY expires = 0, expires]], os.time()) or {}) do
        bans[row.steamid] = { id = row.id, name = row.name, reason = row.reason, expires = tonumber(row.expires) }
    end
    return bans
end

-- For a player who was unbanned in game: the bot hears of it next, and may be offline.
function core.forgetBan(steamId)
    query("DELETE FROM heimdall_punishments WHERE steamid = ? AND type = 'ban'", steamId)
end

-- ── What players are told ──────────────────────────────────────────────────

local function because(reason)
    return isstring(reason) and reason ~= "" and ("\nReason: " .. reason) or ""
end

-- "7 days", "1 hour 30 minutes". Rounded up, so a ban of a day does not begin as 23 hours.
local UNITS = { { "day", 86400 }, { "hour", 3600 }, { "minute", 60 }, { "second", 1 } }

local function timeLeft(expires)
    local left = math.max(expires - os.time(), 1)
    local step = left > 86400 and 3600 or left > 60 and 60 or 1
    -- Less a moment, as the bot's clock and this one are never quite the same.
    left = math.max(math.ceil((left - (step > 1 and 5 or 0)) / step), 1) * step
    local parts = {}
    for _, unit in ipairs(UNITS) do
        local count = math.floor(left / unit[2])
        left = left - count * unit[2]
        if count > 0 then parts[#parts + 1] = count .. " " .. unit[1] .. (count == 1 and "" or "s") end
    end
    return table.concat(parts, " ")
end

-- Short, because the player has to type it: the game closes the message with nothing to click.
local function appealLine(ban)
    if appeals == "" or ban.code == "" then return "" end
    return "\n\nAppeal this ban at:\n" .. string.gsub(appeals, "^https://", "") .. "/" .. ban.code
end

local function banMessage(ban)
    return "You are banned from this server." .. because(ban.reason)
        .. "\n" .. (ban.expires == 0 and "This ban is permanent." or ("Time left: " .. timeLeft(ban.expires)))
        .. appealLine(ban)
end

local function tell(ply, colour, text, reason)
    core.tell("\001" .. colour .. text .. (isstring(reason) and reason ~= "" and " \001FFFFFFReason: " .. reason or ""), ply)
end

-- ── Bans ───────────────────────────────────────────────────────────────────

local function kickIfBanned(ply)
    local ban = core.punishment(ply:SteamID64(), "ban")
    if ban then ply:Kick(banMessage(ban)) end
    return ban ~= nil
end

hook.Add("CheckPassword", "heimdall.punishments", function(steamId)
    local ban = core.punishment(steamId, "ban")
    if ban then return false, banMessage(ban) end
end, FIRST)

-- ── Mutes ──────────────────────────────────────────────────────────────────

local MUTES = {
    text_mute = { on = "You are muted in text chat", off = "You can use text chat again." },
    voice_mute = { on = "You are muted in voice chat", off = "You can use voice chat again." },
}
-- For each kind, the players who have it and when it ends.
local muted = { text_mute = {}, voice_mute = {} }
local spawnedAt, toldAt = {}, {}

local function isMuted(kind, ply)
    local expires = muted[kind][ply]
    return expires ~= nil and (expires == 0 or expires > os.time())
end

function core.isTextMuted(ply)
    return isMuted("text_mute", ply)
end

local function sayMuted(ply, kind, mute)
    local length = mute.expires == 0 and "." or (" for " .. timeLeft(mute.expires) .. ".")
    tell(ply, "FFB347", MUTES[kind].on .. length, mute.reason)
end

-- Runs fn when the player can read chat: at once, or when they have loaded.
function core.whenReady(ply, fn)
    local wait = READ_SECONDS - (SysTime() - (spawnedAt[ply] or 0))
    if wait <= 0 then return fn() end
    timer.Simple(wait, function() if IsValid(ply) then fn() end end)
end
local whenReady = core.whenReady

local function applyMutes(ply)
    for kind, words in pairs(MUTES) do
        local before = isMuted(kind, ply) and muted[kind][ply] or nil
        local mute = core.punishment(ply:SteamID64(), kind)
        muted[kind][ply] = mute and mute.expires or nil
        if mute and mute.expires ~= before then
            whenReady(ply, function() if isMuted(kind, ply) then sayMuted(ply, kind, mute) end end)
        elseif before and not mute then
            tell(ply, "77DD77", words.off)
        end
    end
end

local function remind(ply)
    if SysTime() - (toldAt[ply] or -TELL_SECONDS) < TELL_SECONDS then return end
    toldAt[ply] = SysTime()
    local mute = core.punishment(ply:SteamID64(), "text_mute")
    if mute then sayMuted(ply, "text_mute", mute) end
end

hook.Add("PlayerSay", "heimdall.mutes", function(ply, text)
    -- Linking is how a player gets to appeal.
    if not isMuted("text_mute", ply) or core.isLinkCommand(text) then return end
    remind(ply)
    return ""
end, FIRST)

-- DarkRP's commands also run from the console, which PlayerSay never sees. These are
-- the ones that say something to others.
local TALKING = {}
for _, command in ipairs({ "/", "a", "ooc", "advert", "broadcast", "channel", "cr", "g", "me", "pm", "radio", "w", "y" }) do
    TALKING[command] = true
end

hook.Add("canChatCommand", "heimdall.mutes", function(ply, command)
    if not isstring(command) or not TALKING[string.lower(command)] or not isMuted("text_mute", ply) then return end
    remind(ply)
    return false
end, FIRST)

-- For when another addon answered PlayerSay first.
hook.Add("PlayerCanSeePlayersChat", "heimdall.mutes", function(_, _, _, speaker)
    if isMuted("text_mute", speaker) then return false end
end, FIRST)

hook.Add("PlayerCanHearPlayersVoice", "heimdall.mutes", function(_, talker)
    if isMuted("voice_mute", talker) then return false end
end, FIRST)

-- ── Kicks and warnings ─────────────────────────────────────────────────────

core.on["punish.kick"] = function(payload, frame)
    local ply = core.playerBySteamId(payload.steamId)
    if ply then ply:Kick("You were kicked from this server." .. because(payload.reason)) end
    core.send("punish.kicked", { ok = ply ~= nil }, frame.id)
end

-- "waiting" until the player can read it, then "shown".
local warnings = {}

core.on["punish.warn"] = function(payload)
    local id, ply = payload.id, core.playerBySteamId(payload.steamId)
    if not isstring(id) then return end
    -- The bot did not hear that it was shown.
    if warnings[id] == "shown" then return core.send("punish.shown", { ids = { id } }) end
    if not ply or warnings[id] then return end
    warnings[id] = "waiting"
    timer.Simple(READ_SECONDS * 2, function() if warnings[id] == "waiting" then warnings[id] = nil end end)
    whenReady(ply, function()
        warnings[id] = "shown"
        tell(ply, "FF6961", "You have been warned by staff.", payload.reason)
        ply:PrintMessage(HUD_PRINTCENTER, "You have been warned. See the chat.")
        core.send("punish.shown", { ids = { id } })
    end)
end

-- ── Players coming and going ───────────────────────────────────────────────

local enabled = false

-- The bot sends any warnings that are waiting for them.
local function here(players)
    if not enabled or core.state ~= "online" or #players == 0 then return end
    local steamIds = {}
    for i, ply in ipairs(players) do steamIds[i] = ply:SteamID64() end
    core.send("punish.here", { steamIds = steamIds })
end

local joined = {}

hook.Add("PlayerInitialSpawn", "heimdall.punishments", function(ply)
    if not core.isPlayer(ply) then return end
    spawnedAt[ply] = SysTime()
    -- Banned while loading, or let in by another addon.
    if kickIfBanned(ply) then return end
    applyMutes(ply)
    joined[#joined + 1] = ply
    timer.Create("heimdall.punishments.here", 2, 1, function()
        local players = {}
        for _, other in ipairs(joined) do
            if IsValid(other) then players[#players + 1] = other end
        end
        joined = {}
        here(players)
    end)
end)

core.listen("HeimdallServerChanged", function()
    -- They belong to the Discord server this one was connected to.
    query("DELETE FROM heimdall_punishments")
    query("DELETE FROM heimdall_punishments_sync")
    cursor, round, appeals = "", 0, ""
    for _, ply in ipairs(core.players()) do applyMutes(ply) end
end)

hook.Add("PlayerDisconnected", "heimdall.punishments", function(ply)
    spawnedAt[ply], toldAt[ply] = nil, nil
    for _, players in pairs(muted) do players[ply] = nil end
end)

-- ── Keeping up with the bot ────────────────────────────────────────────────

local pulling, again, failures = false, false, 0
-- When the first page of what is being read now was asked for.
local began
local pull

local function retry()
    pulling = false
    failures = math.min(failures + 1, #RETRY_SECONDS)
    timer.Create("heimdall.punishments.next", RETRY_SECONDS[failures], 1, pull)
end

function pull()
    if not enabled or core.state ~= "online" then return end
    if pulling then
        again = true
        return
    end
    pulling, again, began = true, false, began or SysTime()
    timer.Create("heimdall.punishments.answer", ANSWER_SECONDS, 1, retry)
    core.send("punish.pull", { cursor = cursor })
end
core.pullPunishments = pull

local function store(payload, newRound, newAppeals)
    for _, row in ipairs(payload.rows) do
        local ok
        if row.on == true then
            _, ok = query("REPLACE INTO heimdall_punishments (id, steamid, type, name, reason, code, expires, round) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                row.id, row.steamId, row.type, row.name or "", row.reason or "", row.code or "", row.expiresAt or 0, newRound)
        else
            _, ok = query("DELETE FROM heimdall_punishments WHERE id = ?", row.id)
        end
        if not ok then return false end
    end
    if payload.more ~= true then
        -- Those that ran out long ago go as well.
        local _, ok = query("DELETE FROM heimdall_punishments WHERE round < ? OR (expires > 0 AND expires <= ?)",
            newRound, os.time() - KEEP_SECONDS)
        if not ok then return false end
    end
    local _, ok = query("REPLACE INTO heimdall_punishments_sync (one, cursor, round, appeals) VALUES (1, ?, ?, ?)",
        payload.cursor, newRound, newAppeals)
    return ok
end

core.on["punish.page"] = function(payload)
    if not pulling or not istable(payload.rows) or not isstring(payload.cursor) then return end
    pulling = false
    timer.Remove("heimdall.punishments.answer")

    -- All of it or none of it, with the place in the list, so nothing is ever skipped.
    local newRound = payload.reset == true and round + 1 or round
    -- Left out when the bot could not find out.
    local newAppeals = isstring(payload.appealAddress) and payload.appealAddress or appeals
    sql.Begin()
    if not store(payload, newRound, newAppeals) then
        sql.Query("ROLLBACK")
        return retry()
    end
    sql.Commit()
    cursor, round, appeals, failures = payload.cursor, newRound, newAppeals, 0

    local concerned = {}
    for _, row in ipairs(payload.rows) do concerned[row.steamId] = true end
    local complete = payload.more ~= true
    for _, ply in ipairs(core.players()) do
        if (complete or concerned[ply:SteamID64()]) and not kickIfBanned(ply) and complete then applyMutes(ply) end
    end

    if complete then
        local since = began
        began = nil
        core.announce("HeimdallPunishmentsRead", since)
    end
    if not complete or again then timer.Create("heimdall.punishments.next", PAGE_GAP_SECONDS, 1, pull) end
end

core.on["punish.changed"] = function() timer.Create("heimdall.punishments.changed", 0.3, 1, pull) end
timer.Create("heimdall.punishments", PULL_SECONDS, 0, pull)

core.listen("HeimdallConnected", function(payload)
    enabled = istable(payload.accepted) and table.HasValue(payload.accepted, "punish@1")
    pulling, failures, began = false, 0, nil
    pull()
    here(core.players())
end)
