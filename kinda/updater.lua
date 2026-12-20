-- Kinda updater: "Check for updates" looks at the latest GitHub release of Kinda,
-- and if it's newer, downloads its zip and installs it in place of this copy.
-- KOReader then restarts to load it. Nothing runs in the background: it only
-- checks when you ask.
--
-- A release must have a .zip asset whose top folder is "kinda.koplugin/".
local Device = require("device")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local T = require("ffi/util").template
local logger = require("logger")

local M = {}

M.REPO = "RodrickRK/kinda.koplugin"

local function api_url()
    -- a hidden override, for testing against a local server
    return G_reader_settings:readSetting("kinda_update_url")
        or ("https://api.github.com/repos/" .. M.REPO .. "/releases/latest")
end

local function plugin_dir()
    local src = debug.getinfo(1, "S").source or ""
    src = src:gsub("^@", "")
    return src:match("^(.*)/kinda/updater%.lua$")
end

function M.current_version()
    local dir = plugin_dir()
    local ok, meta = pcall(dofile, dir and (dir .. "/_meta.lua") or "")
    return ok and type(meta) == "table" and meta.version or "0"
end

local function parse(v)
    local t = {}
    for n in tostring(v or ""):gsub("^[vV]", ""):gmatch("%d+") do t[#t + 1] = tonumber(n) end
    return t
end

function M.is_newer(remote, here)
    local a, b = parse(remote), parse(here)
    for i = 1, math.max(#a, #b) do
        local x, y = a[i] or 0, b[i] or 0
        if x ~= y then return x > y end
    end
    return false
end

local function info(text, timeout)
    local InfoMessage = require("ui/widget/infomessage")
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout })
end

-- GET a URL, following redirects by hand (GitHub sends downloads to another host).
-- With sink_file, the body is written there; otherwise it's returned as a string.
local function fetch_once(url, sink_file, block_timeout, total_timeout)
    local http = require("socket.http")
    local ltn12 = require("ltn12")
    local socket = require("socket")
    local socketutil = require("socketutil")
    socketutil:set_timeout(block_timeout or 15, total_timeout or 120)
    local ok, code, headers, body
    for _ = 1, 5 do
        local parts = {}
        local sink
        local fh
        if sink_file then
            fh = io.open(sink_file, "wb")
            if not fh then socketutil:reset_timeout(); return nil, "can't write " .. sink_file end
            sink = ltn12.sink.file(fh)
        else
            sink = ltn12.sink.table(parts)
        end
        ok, code, headers = pcall(function()
            return socket.skip(1, http.request{
                url = url, method = "GET", sink = sink, redirect = false,
                headers = { ["User-Agent"] = "KOReader-Kinda", ["Accept"] = "application/vnd.github+json" },
            })
        end)
        if fh then pcall(fh.close, fh) end
        logger.dbg("Kinda updater: GET", url:match("^https?://[^/]+"), ok, code)
        if not ok then socketutil:reset_timeout(); return nil, tostring(code) end
        if (code == 301 or code == 302 or code == 303 or code == 307 or code == 308) and headers and headers.location then
            url = headers.location
        else
            body = table.concat(parts)
            break
        end
    end
    socketutil:reset_timeout()
    if code ~= 200 then return nil, "HTTP " .. tostring(code) end
    return body or true
end

-- A connection can fail while Wi-Fi is still coming up or another plugin is
-- mid-request ("Operation already in progress", timeouts): try again a couple of times.
local function fetch(url, sink_file)
    local body, err
    for attempt = 1, 3 do
        body, err = fetch_once(url, sink_file)
        if body then return body end
        if err and err:match("^HTTP %d+$") then break end -- a real answer from the server: don't retry
        logger.warn("Kinda updater: attempt", attempt, "failed:", err)
        if attempt < 3 then require("socket").sleep(1) end
    end
    if err and not err:match("^HTTP %d+$") then
        err = err:gsub("^HTTP ", "")
        err = T(_("couldn't connect (%1). Check Wi-Fi and try again."), err)
    end
    return nil, err
end

-- Unpack the release's kinda.koplugin/ folder into `staging`.
-- ffi/archiver only exists since KOReader 2025.10; before, use unzip
-- (KOReader's own archive viewer did the same).
local function unpack_zip(zip_path, staging)
    local ok, Archiver = pcall(require, "ffi/archiver")
    if ok and type(Archiver) == "table" and Archiver.Reader then
        local reader = Archiver.Reader:new()
        if not reader:open(zip_path) then return false, "can't open the download" end
        local list = {}
        for entry in reader:iterate() do
            list[#list + 1] = { path = entry.path, mode = entry.mode }
        end
        local files = 0
        for _, entry in ipairs(list) do
            local rel = entry.path:match("^kinda%.koplugin/(.*)$")
            if rel and rel ~= "" and not rel:find("%.%.") then
                local dest = staging .. "/" .. rel:gsub("/$", "")
                if entry.mode == "directory" then
                    require("util").makePath(dest)
                elseif entry.mode == "file" then
                    require("util").makePath(dest:match("^(.*)/[^/]+$"))
                    if not reader:extractToPath(entry.path, dest) then
                        reader:close()
                        return false, "can't unpack " .. rel
                    end
                    files = files + 1
                end
            end
        end
        reader:close()
        if files == 0 then return false, "the download isn't a Kinda release" end
        return true
    end
    local lfs = require("libs/libkoreader-lfs")
    local ffiutil = require("ffi/util")
    local tmp = staging .. ".unzip"
    if lfs.attributes(tmp, "mode") then ffiutil.purgeDir(tmp) end
    require("util").makePath(tmp)
    local function q(p) return "'" .. p:gsub("'", "'\\''") .. "'" end
    local rc = os.execute("unzip -qqo " .. q(zip_path) .. " -d " .. q(tmp))
    local moved = (rc == 0 or rc == true) and lfs.attributes(tmp .. "/kinda.koplugin", "mode") == "directory"
        and os.rename(tmp .. "/kinda.koplugin", staging)
    pcall(ffiutil.purgeDir, tmp)
    if not moved then return false, "can't unpack the download" end
    return true
end

local function install(zip_path)
    local lfs = require("libs/libkoreader-lfs")
    local ffiutil = require("ffi/util")
    local dir = plugin_dir()
    if not dir then return false, "plugin folder not found" end
    local parent = dir:match("^(.*)/[^/]+$")
    local staging = parent .. "/kinda.koplugin.new"
    if lfs.attributes(staging, "mode") then ffiutil.purgeDir(staging) end

    local okU, uerr = unpack_zip(zip_path, staging)
    if not okU then
        if lfs.attributes(staging, "mode") then pcall(ffiutil.purgeDir, staging) end
        return false, uerr
    end
    if not lfs.attributes(staging .. "/main.lua", "mode") then
        if lfs.attributes(staging, "mode") then ffiutil.purgeDir(staging) end
        return false, "the download isn't a Kinda release"
    end
    -- swap folders: current → .old, new → current, then delete .old
    local old = parent .. "/kinda.koplugin.old"
    if lfs.attributes(old, "mode") then ffiutil.purgeDir(old) end
    local ok1 = os.rename(dir, old)
    if not ok1 then return false, "can't move the old version aside" end
    local ok2 = os.rename(staging, dir)
    if not ok2 then
        os.rename(old, dir) -- put it back
        return false, "can't put the new version in place"
    end
    pcall(ffiutil.purgeDir, old)
    return true
end

local function download_and_install(release)
    local DataStorage = require("datastorage")
    local zip = DataStorage:getDataDir() .. "/cache/kinda-update.zip"
    require("util").makePath(DataStorage:getDataDir() .. "/cache")
    info(T(_("Downloading Kinda %1…"), release.version), 2)
    UIManager:scheduleIn(0.5, function()
        local ok, err = fetch(release.url, zip)
        if not ok then
            info(T(_("The download failed: %1"), err))
            return
        end
        local okI, done, ierr = pcall(install, zip)
        if not okI then done, ierr = false, tostring(done) end
        os.remove(zip)
        if not done then
            logger.warn("Kinda: update failed:", ierr)
            info(T(_("Couldn't install the update: %1\nYour current version is unchanged."), ierr))
            return
        end
        -- KOReader's own restart prompt: "Restart now" where it can restart itself,
        -- otherwise (Android) a note to close and reopen KOReader.
        if Device:canRestart() then
            UIManager:askForRestart(T(_("Kinda %1 is installed. Restart KOReader to use it."), release.version))
        else
            info(T(_("Kinda %1 is installed.\nClose and reopen KOReader to use it."), release.version))
        end
    end)
end

local function fetch_latest_release(quiet)
    local body, err
    if quiet then
        body, err = fetch_once(api_url(), nil, 5, 8)
    else
        body, err = fetch(api_url())
    end
    if not body then
        return nil, err
    end
    local JSON = require("json")
    local ok, data = pcall(JSON.decode, body)
    if not ok or type(data) ~= "table" or not data.tag_name then
        return nil, "parse"
    end
    local remote = tostring(data.tag_name):gsub("^[vV]", "")
    local url
    for _, a in ipairs(data.assets or {}) do
        if type(a.name) == "string" and a.name:lower():match("%.zip$") and a.browser_download_url then
            url = a.browser_download_url
            break
        end
    end
    return { version = remote, url = url }
end

local function show_update_prompt(release, here)
    local ConfirmBox = require("ui/widget/confirmbox")
    UIManager:show(ConfirmBox:new{
        text = T(_("Kinda %1 is available (you have %2).\nInstall it now?"), release.version, here),
        ok_text = _("Install"),
        ok_callback = function() download_and_install(release) end,
    })
end

local function check_now()
    local here = M.current_version()
    local release, err = fetch_latest_release(false)
    if not release then
        if err == "HTTP 404" then
            info(T(_("Kinda %1\nNo releases are published yet."), here))
        elseif err == "parse" then
            info(_("Couldn't read the update information."))
        else
            info(T(_("Couldn't check for updates: %1"), err or _("unknown error")))
        end
        return
    end
    if not M.is_newer(release.version, here) then
        info(T(_("Kinda %1 is up to date."), here), 3)
        return
    end
    if not release.url then
        info(T(_("Kinda %1 is out, but its release has no zip to install.\nDownload it from github.com/%2"), release.version, M.REPO))
        return
    end
    show_update_prompt(release, here)
end

local function online()
    local ok, NetworkMgr = pcall(require, "ui/network/manager")
    if not ok then return false end
    if NetworkMgr.isOnline then return NetworkMgr:isOnline() end
    return NetworkMgr.isConnected and NetworkMgr:isConnected()
end

local AUTO_CHECK_DAY = 20 * 3600
local auto_scheduled = false

local function auto_due()
    local now = os.time()
    local checked = G_reader_settings:readSetting("kinda_update_checked") or 0
    local tried = G_reader_settings:readSetting("kinda_update_tried") or 0
    return (now - checked) >= AUTO_CHECK_DAY and (now - tried) >= 3600
end

--- Quietly check once a day when Wi-Fi is already on (or connects), and prompt once per new version.
function M.maybe_check()
    if auto_scheduled or not require("kinda/settings").get("auto_update_check") or not auto_due() then
        return
    end
    auto_scheduled = true
    UIManager:scheduleIn(5, function()
        auto_scheduled = false
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance or not require("kinda/settings").get("auto_update_check")
                or not online() or not auto_due() then
            return
        end
        G_reader_settings:saveSetting("kinda_update_tried", os.time())
        local ok, release = pcall(fetch_latest_release, true)
        if not ok or not release then
            logger.dbg("Kinda updater: quiet check skipped:", release)
            return
        end
        G_reader_settings:saveSetting("kinda_update_checked", os.time())
        local here = M.current_version()
        if M.is_newer(release.version, here) and release.url
                and G_reader_settings:readSetting("kinda_update_notified") ~= release.version then
            G_reader_settings:saveSetting("kinda_update_notified", release.version)
            G_reader_settings:flush()
            show_update_prompt(release, here)
        end
    end)
end

--- Menu action: check GitHub for a newer release (asks to turn on Wi-Fi if needed).
function M.check()
    local NetworkMgr = require("ui/network/manager")
    NetworkMgr:runWhenOnline(function()
        info(_("Checking for updates…"), 2)
        -- give the screen a moment to close the menu and show the message
        -- before the (blocking) network request starts
        UIManager:scheduleIn(0.5, function()
            local ok, err = pcall(check_now)
            if not ok then
                logger.warn("Kinda: update check failed:", err)
                info(_("Couldn't check for updates."))
            end
        end)
    end)
end

return M
