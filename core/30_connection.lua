-- The connection to the bot. A WebSocket when the GWSockets module is installed
-- and gets through, otherwise long polling: one ordinary HTTP request is always
-- open, and the bot answers it when it has something to say. Both carry the same
-- frames: { id, type, payload }.

local core = Heimdall.core

local HANDSHAKE_SECONDS = 20
-- The bot sends a ping every 30 seconds.
local SILENT_SECONDS = 100
-- How long the bot has to answer once connected.
local ANSWER_SECONDS = 30
-- The longest wait stays under the 3 minutes after which the bot calls a server
-- offline, so servers are back in time when the bot itself was down.
local FIRST_RETRY, LAST_RETRY = 5, 120
-- After the bot refused this server, only a new setup code helps.
local REFUSED_RETRY = 600
-- How long to stay on polling before trying a WebSocket that failed again.
local FIRST_SOCKET_RETRY, LAST_SOCKET_RETRY = 300, 3600
local MAX_FRAMES_PER_SEND = 100
local MAX_WAITING_FRAMES = 500
local MAX_ATTEMPTS = 4

-- "none" (not set up), "connecting", "online" or "waiting"
core.state = "none"
core.lastError = nil

-- The connection in use: { kind, send(frame), close() }. Everything that was
-- started for an older one checks `link` against its own before acting.
local link = nil
local retrySeconds = FIRST_RETRY
local socketRetrySeconds = FIRST_SOCKET_RETRY
local socketRetryAt = 0
local lastHeard = 0
local frameId = 0

core.hasSocketModule = pcall(require, "gwsockets") and GWSockets ~= nil

function core.transport()
    return link and link.kind or nil
end

-- `answerTo` is the id of the bot's frame that this one answers.
function core.send(kind, payload, answerTo)
    if not link then return false end
    frameId = frameId + 1
    link.send({ id = answerTo or tostring(frameId), type = kind, payload = payload })
    return true
end

local function receive(frame)
    lastHeard = SysTime()
    if not istable(frame) or not isstring(frame.type) then return end
    local handler = core.on[frame.type]
    if handler then core.try("Frame " .. frame.type, handler, istable(frame.payload) and frame.payload or {}, frame) end
end

core.on.ping = function() core.send("pong", {}) end

core.on.identify_ack = function(payload)
    retrySeconds = FIRST_RETRY
    if link.kind == "websocket" then socketRetrySeconds = FIRST_SOCKET_RETRY end
    timer.Remove("heimdall.answer")
    core.state = "online"
    core.lastError = nil
    core.keyRefused = false
    core.log("Connected as \"%s\" (%s).", tostring(payload.serverName),
        link.kind == "websocket" and "WebSocket" or "long polling")
    -- The GitHub version hears it first: it decides whether this core stays.
    if Heimdall.onConnected then core.try("Connecting", Heimdall.onConnected) end
    core.announce("HeimdallConnected", payload)
end

local connect

local function drop()
    local old = link
    link = nil
    timer.Remove("heimdall.answer")
    if old then old.close() end
end

-- The connection is gone. Try again after `seconds`.
local function retry(reason, seconds)
    drop()
    if core.state == "online" or reason ~= core.lastError then
        core.log("Not connected: %s. Trying again in %d seconds.", (string.gsub(reason, "%.$", "")), math.ceil(seconds))
    end
    core.state = "waiting"
    core.lastError = reason
    timer.Create("heimdall.retry", seconds, 1, connect)
end

local function lost(reason)
    -- Spread out, so a bot that restarts does not hear from every server at once.
    local seconds = retrySeconds * math.Rand(0.8, 1.2)
    retrySeconds = math.min(retrySeconds * 2, LAST_RETRY)
    retry(reason, seconds)
end

local function use(newLink)
    local old = link
    link = newLink
    lastHeard = SysTime()
    if old then old.close() end
    core.send("identify", core.identity())
    -- Moving from polling to a WebSocket: what polling had not sent yet goes the new way.
    if old and old.unsent then
        for _, frame in ipairs(old.unsent()) do core.send(frame.type, frame.payload, frame.id) end
    end
    -- Connected but never answered relays nothing, so start over.
    timer.Create("heimdall.answer", ANSWER_SECONDS, 1, function()
        if link == newLink then lost("the bot did not answer") end
    end)
end

-- ── WebSocket ──────────────────────────────────────────────────────────────

local opening = nil

-- `failed` is called once if it never connects. Losing it later is `lost`.
local function openSocket(failed)
    local path = "/ws/gmod/" .. core.server.guildId
    local url = string.gsub(core.baseUrl(), "^http", "ws") .. path
    local socket = GWSockets.createWebSocket(url)
    -- In headers: the module drops everything after a "?" in the address.
    for name, value in pairs(core.signedHeaders("GET", path, "")) do socket:setHeader(name, value) end

    local mine = { kind = "websocket", socket = socket }
    local done = false
    opening = mine
    local problem = "the connection was refused"

    local function fail()
        if done then return end
        done = true
        if opening == mine then opening = nil end
        failed(problem)
    end
    function mine.send(frame) socket:write(core.toJSON(frame)) end
    function mine.close() socket:closeNow() end

    function socket:onConnected()
        -- Gave up waiting for it, or setup changed meanwhile.
        if done or opening ~= mine then return socket:closeNow() end
        done = true
        opening = nil
        use(mine)
    end
    function socket:onMessage(text)
        if link == mine then receive(core.parseJSON(text)) end
    end
    function socket:onError(message) problem = tostring(message) end
    function socket:onDisconnected()
        if not done then return fail() end
        if link == mine then lost("the connection was closed") end
    end
    socket:open()
    timer.Create("heimdall.handshake", HANDSHAKE_SECONDS, 1, function()
        if done then return end
        problem = "the connection timed out"
        fail()
        socket:closeNow()
    end)
end

local function socketFailed(problem)
    core.socketError = problem
    socketRetryAt = SysTime() + socketRetrySeconds
    socketRetrySeconds = math.min(socketRetrySeconds * 2, LAST_SOCKET_RETRY)
end

-- ── Long polling ───────────────────────────────────────────────────────────

local function tunnel(action)
    return "/api/guilds/" .. core.server.guildId .. "/gmod/tunnel/" .. action
end

local function runPolling(session, holdSeconds)
    local server = core.server
    local mine = { kind = "polling" }
    local waiting, sending, batch, ack = {}, nil, 0, 0

    local function post(action, body, done, timeout)
        body.serverId, body.session = server.serverId, session
        core.post(tunnel(action), body, function(status, answer)
            if link == mine then done(status, answer) end
        end, { timeout = timeout })
    end

    -- Calls `again` after a failure that may pass, and gives up after a few.
    local function failed(status, answer, attempt, again)
        local passing = status == 0 or status == 429 or status >= 500
        if not passing or attempt >= MAX_ATTEMPTS then return lost(core.reason(status, answer)) end
        timer.Simple(2 ^ attempt, function() if link == mine then again(attempt + 1) end end)
    end

    local function poll(attempt)
        post("poll", { ack = ack }, function(status, answer)
            local frames = status == 200 and istable(answer.data) and answer.data.frames
            if not istable(frames) then return failed(status, answer, attempt, poll) end
            lastHeard = SysTime()
            for _, item in ipairs(frames) do
                -- Sent again until the bot hears it arrived, so it may come twice.
                if link == mine and isnumber(item.n) and item.n > ack then
                    ack = item.n
                    receive(item.frame)
                end
            end
            timer.Simple(#frames > 0 and 0.5 or 0.1, function() if link == mine then poll(1) end end)
        end, holdSeconds + 15)
    end

    local function flush(attempt)
        if not sending then
            if #waiting == 0 then return end
            sending, batch = {}, batch + 1
            for i = 1, math.min(#waiting, MAX_FRAMES_PER_SEND) do sending[i] = table.remove(waiting, 1) end
        end
        post("send", { n = batch, frames = sending }, function(status, answer)
            if status ~= 200 then return failed(status, answer, attempt, flush) end
            sending = nil
        end)
    end

    function mine.send(frame)
        if #waiting >= MAX_WAITING_FRAMES then table.remove(waiting, 1) end
        waiting[#waiting + 1] = frame
    end
    function mine.unsent()
        local kept = {}
        for _, frame in ipairs(waiting) do
            -- The rest is about the server as it is now, and is sent again on connecting.
            if string.match(frame.type, "^bridge%.") or string.match(frame.type, "^data%.")
                or frame.type == "link.request" or frame.type == "join.refused" or frame.type == "join.here" then
                kept[#kept + 1] = frame
            end
        end
        return kept
    end
    function mine.close()
        timer.Remove("heimdall.send")
        -- Told once and not waited for: the bot also notices by itself.
        if core.server == server then core.post(tunnel("close"), { serverId = server.serverId, session = session }, function() end) end
    end

    use(mine)
    flush(1)
    timer.Create("heimdall.send", 1, 0, function()
        if link == mine and not sending then flush(1) end
    end)
    poll(1)
end

local function openPolling()
    local server = core.server
    core.post(tunnel("open"), { serverId = server.serverId }, function(status, answer)
        if core.server ~= server or link or opening then return end
        if status == 200 and istable(answer.data) and isstring(answer.data.session) then
            return runPolling(answer.data.session, (tonumber(answer.data.holdMs) or 25000) / 1000)
        end
        local code = istable(answer.error) and answer.error.code
        if code == "SERVER_NOT_REGISTERED" then core.announce("HeimdallServerRemoved") end
        core.keyRefused = status == 401
        if status == 401 or status == 403 then return retry(core.reason(status, answer), REFUSED_RETRY) end
        -- Neither way works, so the bot is down and the WebSocket is not to blame.
        if core.hasSocketModule then socketRetryAt, socketRetrySeconds = 0, FIRST_SOCKET_RETRY end
        lost(core.reason(status, answer))
    end)
end

-- ── Either ─────────────────────────────────────────────────────────────────

function connect()
    if not core.server then
        core.state = "none"
        return
    end
    core.state = "connecting"
    if core.hasSocketModule and SysTime() >= socketRetryAt then
        return openSocket(function(problem)
            socketFailed(problem)
            openPolling()
        end)
    end
    openPolling()
end

-- Forget the current connection and start again, for example after setup.
function core.reconnect()
    drop()
    local socket = opening
    opening = nil
    if socket then socket.close() end
    retrySeconds, socketRetrySeconds, socketRetryAt = FIRST_RETRY, FIRST_SOCKET_RETRY, 0
    timer.Remove("heimdall.retry")
    timer.Remove("heimdall.handshake")
    connect()
end

timer.Create("heimdall.watch", 15, 0, function()
    if not link then return end
    if SysTime() - lastHeard > SILENT_SECONDS then return lost("the bot went quiet") end
    -- Polling works, but a WebSocket is quicker. The bot drops the old one when it opens.
    if link.kind == "polling" and core.hasSocketModule and not opening and SysTime() >= socketRetryAt then
        openSocket(socketFailed)
    end
end)
