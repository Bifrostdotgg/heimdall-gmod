-- Heimdall, the GitHub version. It keeps itself up to date: a newer core is
-- downloaded to garrysmod/data/heimdall/core.txt and runs from the next map change
-- or restart. The core that came with this addon is always kept to fall back on.

Heimdall = Heimdall or {}

if file.Exists("autorun/server/heimdall_workshop.lua", "LUA") then
    print("[Heimdall] The Steam Workshop version is installed too, so the GitHub version is not running."
        .. " Remove one of them.")
    return
end

Heimdall.build = "github"

local CODE, META = "heimdall/core.txt", "heimdall/core.json"
local BUNDLED = "heimdall_github/core.lua"
local MAX_BYTES = 512 * 1024
-- Starts a downloaded core gets to connect before the one that came with the addon is tried.
local MAX_STARTS = 3
-- How often the other core has to connect where this one could not, before this one is
-- given up. Once can be a coincidence: the bot was down and is back.
local MAX_FALLBACKS = 2

local autoUpdate = CreateConVar("heimdall_autoupdate", "1", FCVAR_ARCHIVE,
    "Download new versions of Heimdall. 0 only says when there is one.")

-- { sha256, version, starts, works, fallbacks, bad }. `bad` is the hash of a core that did not work.
local meta = util.JSONToTable(file.Read(META, "DATA") or "") or {}

local function saveMeta()
    file.CreateDir("heimdall")
    file.Write(META, util.TableToJSON(meta))
end

local function versionOf(code)
    return string.match(code, "^%-%- heimdall%-core (%d+%.%d+%.%d+)\n")
end

local function number(version)
    local major, minor, patch = string.match(version or "", "^(%d+)%.(%d+)%.(%d+)$")
    return major and major * 1e6 + minor * 1e3 + patch or 0
end

local function run(code, name)
    local compiled = CompileString(code, name, false)
    if not isfunction(compiled) then return false, compiled end
    return xpcall(compiled, debug.traceback)
end

local function downloaded(bundledVersion)
    local code = file.Read(CODE, "DATA")
    -- Changed by hand, or cut short while it was written.
    if not code or not meta.sha256 or util.SHA256(code) ~= meta.sha256 then return nil end
    if meta.sha256 == meta.bad or number(versionOf(code)) <= number(bundledVersion) then return nil end
    return code
end

local bundled = file.Read(BUNDLED, "LUA")
local newer = downloaded(versionOf(bundled))
local fellBack = false

if newer and not meta.works and (meta.starts or 0) >= MAX_STARTS then
    -- It never connected. If the other core does, this one is to blame, and if
    -- that one does not either, it gets its chances again.
    newer, fellBack = nil, true
    meta.starts = 0
    saveMeta()
end

if newer then
    if not meta.works then
        meta.starts = (meta.starts or 0) + 1
        saveMeta()
    end
    local ok, problem = run(newer, "heimdall-core")
    if not ok then
        ErrorNoHalt("[Heimdall] Version ", tostring(meta.version), " does not start, going back: ", tostring(problem), "\n")
        meta.bad = meta.sha256
        saveMeta()
        newer = nil
    end
end
if not newer then include(BUNDLED) end

local core = Heimdall.core

function Heimdall.onConnected()
    if newer and not meta.works then
        meta.works = true
        saveMeta()
    elseif fellBack then
        fellBack = false
        meta.fallbacks = (meta.fallbacks or 0) + 1
        if meta.fallbacks >= MAX_FALLBACKS then
            meta.bad = meta.sha256
            core.log("Version %s could not connect and this one can, so it stays in use.", tostring(meta.version))
        end
        saveMeta()
    end
end

-- latest: { version, file = { url, sha256 } }, from the bot.
function Heimdall.onNewVersion(latest)
    local source = latest.file
    -- Only from a bot reached safely, because its word on the hash is what is trusted.
    local base = core.baseUrl()
    local safe = string.StartsWith(base, "https://") or string.StartsWith(base, "http://127.0.0.1")
    if not istable(source) or not isstring(source.sha256) or not isstring(source.url) or not safe then return end
    if source.sha256 == meta.bad then return end

    local ready = "Version " .. latest.version .. " is ready and runs from the next map change or restart."
    -- The hash of the file itself, because one that was damaged since has to come again.
    if source.sha256 == meta.sha256 and util.SHA256(file.Read(CODE, "DATA") or "") == source.sha256 then
        return core.setNotice(ready)
    end
    if not autoUpdate:GetBool() then
        return core.setNotice("Version " .. latest.version .. " is out. This server runs " .. core.version
            .. ". Set heimdall_autoupdate to 1 to get it.")
    end

    HTTP({
        method = "GET",
        url = source.url,
        timeout = 60,
        failed = function(reason) core.log("Could not download version %s: %s", latest.version, tostring(reason)) end,
        success = function(status, code)
            if status ~= 200 or #code > MAX_BYTES or util.SHA256(code) ~= source.sha256 then
                return core.log("The download of version %s was not right, so it is not used.", latest.version)
            end
            if versionOf(code) ~= latest.version or not isfunction(CompileString(code, "heimdall-core", false)) then
                return core.log("Version %s does not run on this server, so it is not used.", latest.version)
            end
            file.Write(CODE, code)
            meta = { sha256 = source.sha256, version = latest.version, starts = 0, works = false, bad = meta.bad }
            saveMeta()
            core.setNotice(ready)
        end,
    })
end
