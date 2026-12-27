-- Signed requests to the bot. Every request, and the opening of a WebSocket, is
-- signed with this server's key: HMAC-SHA256 over the time, method, path and body.

local core = Heimdall.core

local function fromHex(hex)
    return (string.gsub(hex, "%x%x", function(byte) return string.char(tonumber(byte, 16)) end))
end

local BLOCK = 64

local function hmac(key, message)
    if #key > BLOCK then key = fromHex(util.SHA256(key)) end
    key = key .. string.rep("\0", BLOCK - #key)
    local inner, outer = {}, {}
    for i = 1, BLOCK do
        local byte = string.byte(key, i)
        inner[i] = string.char(bit.bxor(byte, 0x36))
        outer[i] = string.char(bit.bxor(byte, 0x5c))
    end
    return util.SHA256(table.concat(outer) .. fromHex(util.SHA256(table.concat(inner) .. message)))
end
core.hmac = hmac

function core.signedHeaders(method, path, body)
    local timestamp = tostring(os.time())
    local message = table.concat({ timestamp, method, path, util.SHA256(body) }, "\n")
    return {
        ["X-Signature"] = hmac(core.server.token, message),
        ["X-Timestamp"] = timestamp,
        ["X-Server-Id"] = core.server.serverId,
    }
end

-- done(status, answer): the HTTP status and the parsed answer. Status 0 means no
-- answer came.
function core.post(path, body, done, options)
    options = options or {}
    local text = core.toJSON(body)
    local finished = false
    local function finish(status, answer)
        if finished then return end
        finished = true
        core.try("Reading an answer", done, status, answer or {})
    end
    local queued = HTTP({
        method = "POST",
        url = core.baseUrl() .. path,
        type = "application/json",
        body = text,
        headers = options.unsigned and {} or core.signedHeaders("POST", path, text),
        timeout = options.timeout or 20,
        success = function(status, answer) finish(status, core.parseJSON(answer)) end,
        failed = function() finish(0) end,
    })
    if not queued then finish(0) end
end

function core.reason(status, answer)
    -- Signatures carry the time, so a clock more than five minutes out is refused too.
    if status == 401 then
        return "the bot did not accept this server's key. Check that this machine's clock is right,"
            .. " or set the server up again with a new code"
    end
    local message = istable(answer.error) and answer.error.message
    if isstring(message) and message ~= "" then return message end
    return status == 0 and "the bot could not be reached" or ("HTTP " .. status)
end
