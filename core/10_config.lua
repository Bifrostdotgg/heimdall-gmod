-- Where Heimdall is, and which server this is. The key is in
-- garrysmod/data/heimdall/server.json, which is never sent to players.

local core = Heimdall.core

local DIR = "heimdall"
local SERVER_FILE = DIR .. "/server.json"

file.CreateDir(DIR)

local urlVar = CreateConVar("heimdall_url", "https://api.bifrost.gg", FCVAR_PROTECTED,
    "Address of the Heimdall API. Only change this when asked to.")

function core.baseUrl()
    return (string.gsub(string.Trim(urlVar:GetString()), "/+$", ""))
end

-- { guildId, serverId, token }, or nil before setup.
core.server = nil

local function valid(server)
    return istable(server) and isstring(server.guildId) and isstring(server.serverId) and isstring(server.token)
end

function core.loadServer()
    local server = core.parseJSON(file.Read(SERVER_FILE, "DATA"))
    core.server = valid(server) and server or nil
    return core.server
end

function core.saveServer(server)
    local before = core.server
    core.server = server
    if before and not (server and server.guildId == before.guildId) then core.announce("HeimdallServerChanged") end
    if server then
        file.Write(SERVER_FILE, core.toJSON(server))
    else
        file.Delete(SERVER_FILE)
    end
end

function core.readState(name)
    return core.parseJSON(file.Read(DIR .. "/" .. name .. ".json", "DATA")) or {}
end

function core.writeState(name, value)
    file.Write(DIR .. "/" .. name .. ".json", core.toJSON(value))
end
