-- Native Z-Library account & mirror setup UI for Kinda Store and Settings.
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local util = require("util")
local _ = require("gettext")
local T = require("ffi/util").template

local Config = require("kinda/vendor/zlibrary/config")
local Api = require("kinda/vendor/zlibrary/api")
local Discovery = require("kinda/vendor/zlibrary/discovery")

if Config.setPluginVersion then
    Config.setPluginVersion("1.0.65")
end

local M = {}

local function clear_store_cache()
    local ok, zl = pcall(require, "kinda/store/zlibrary")
    if ok and type(zl) == "table" and type(zl.clear_cache) == "function" then
        zl.clear_cache()
    end
end

local function is_connected()
    local ok, NetworkMgr = pcall(require, "ui/network/manager")
    return not ok or not NetworkMgr.isConnected or NetworkMgr:isConnected()
end

local function notify_changed(opts)
    clear_store_cache()
    local cb = type(opts) == "function" and opts or (type(opts) == "table" and opts.on_changed)
    if type(cb) == "function" then
        cb()
    else
        local ok, ui = pcall(require, "kinda/store/ui")
        if ok and type(ui) == "table" and ui.refresh_source then
            ui.refresh_source("zlibrary")
        end
    end
end

function M.status_text(reason)
    local creds = Config.getCredentials() or {}
    local sess = Config.getUserSession() or {}
    local has_session = Config.hasUserSession()

    local account_line
    if type(creds.username) == "string" and creds.username ~= "" then
        local state = has_session and _("session active") or _("sign-in pending")
        account_line = T(_("Account: %1 (%2)"), creds.username, state)
    elseif has_session then
        account_line = T(_("Account: Session tokens (ID %1)"), tostring(sess.user_id))
    else
        account_line = _("Account: Not signed in")
    end

    local base = Config.getBaseUrl(true) or Config.getBaseUrl() or ""
    local real = Config.getCacheRealUrl()
    local mirror_line
    if real and real ~= "" and real ~= base then
        mirror_line = T(_("Mirror: %1 → %2"), base, real)
    else
        mirror_line = T(_("Mirror: %1"), base ~= "" and base or _("Not configured"))
    end

    if type(reason) == "string" and reason ~= "" then
        return reason .. "\n\n" .. account_line .. "\n" .. mirror_line
    end
    return account_line .. "\n" .. mirror_line
end

function M.open_email_dialog(opts)
    local MultiInputDialog = require("ui/widget/multiinputdialog")
    local creds = Config.getCredentials() or {}
    local dlg
    dlg = MultiInputDialog:new{
        title = _("Sign in to Z-Library"),
        fields = {
            {
                description = _("Email"),
                text = creds.username or "",
                hint = "you@example.com",
            },
            {
                description = _("Password"),
                text = creds.password or "",
                hint = _("Your password"),
                text_type = "password",
            },
        },
        buttons = { {
            {
                text = _("Cancel"),
                id = "close",
                callback = function()
                    UIManager:close(dlg)
                    M.show(opts)
                end,
            },
            {
                text = _("Sign in"),
                is_enter_default = true,
                callback = function()
                    local fields = dlg:getFields()
                    local email = util.trim(fields[1] or "")
                    local password = fields[2] or ""
                    if email == "" or password == "" then
                        UIManager:show(InfoMessage:new{
                            text = _("Please enter both your email address and password."),
                            timeout = 3,
                        })
                        return
                    end
                    if not is_connected() then
                        UIManager:show(InfoMessage:new{
                            text = _("Network unavailable. Connect to Wi-Fi and try again."),
                            timeout = 3,
                        })
                        return
                    end

                    local loading = InfoMessage:new{ text = _("Signing in to Z-Library…") }
                    UIManager:show(loading)
                    UIManager:forceRePaint()
                    UIManager:scheduleIn(0.1, function()
                        local ok, res = pcall(Api.login, email, password)
                        UIManager:close(loading)
                        if ok and type(res) == "table" and res.user_id and res.user_key and not res.error then
                            UIManager:close(dlg)
                            Config.saveSetting(Config.SETTINGS_USERNAME_KEY, email)
                            Config.saveSetting(Config.SETTINGS_PASSWORD_KEY, password)
                            Config.saveUserSession(tostring(res.user_id), tostring(res.user_key))
                            UIManager:show(InfoMessage:new{ text = _("Signed in to Z-Library."), timeout = 2 })
                            notify_changed(opts)
                            return
                        end

                        local err = (ok and type(res) == "table" and res.error) or _("Sign-in failed.")
                        local msg = tostring(err)
                        if Api.isBlockedError and Api.isBlockedError(msg) then
                            msg = msg .. "\n\n" .. _("Try Auto-discover Mirror or Set Session Tokens instead.")
                        end
                        UIManager:show(InfoMessage:new{ text = msg, timeout = 5 })
                    end)
                end,
            },
        } },
    }
    UIManager:show(dlg)
    dlg:onShowKeyboard()
end

function M.open_tokens_dialog(opts)
    local MultiInputDialog = require("ui/widget/multiinputdialog")
    local sess = Config.getUserSession() or {}
    local dlg
    dlg = MultiInputDialog:new{
        title = _("Z-Library Session Tokens"),
        fields = {
            {
                description = _("User ID (remix_userid cookie)"),
                text = sess.user_id and tostring(sess.user_id) or "",
                hint = "12345678",
            },
            {
                description = _("User Key (remix_userkey cookie)"),
                text = sess.user_key and tostring(sess.user_key) or "",
                hint = _("Session key"),
            },
        },
        buttons = { {
            {
                text = _("Cancel"),
                id = "close",
                callback = function()
                    UIManager:close(dlg)
                    M.show(opts)
                end,
            },
            {
                text = _("Save"),
                is_enter_default = true,
                callback = function()
                    local fields = dlg:getFields()
                    local uid = util.trim(fields[1] or "")
                    local ukey = util.trim(fields[2] or "")
                    if uid == "" or ukey == "" then
                        UIManager:show(InfoMessage:new{
                            text = _("Both User ID and User Key are required."),
                            timeout = 3,
                        })
                        return
                    end
                    UIManager:close(dlg)
                    Config.saveUserSession(uid, ukey)
                    UIManager:show(InfoMessage:new{ text = _("Session tokens saved."), timeout = 2 })
                    notify_changed(opts)
                end,
            },
        } },
    }
    UIManager:show(dlg)
    dlg:onShowKeyboard()
end

function M.open_mirror_dialog(opts)
    local InputDialog = require("ui/widget/inputdialog")
    local current = Config.getBaseUrl(true) or Config.getBaseUrl() or ""
    local dlg
    dlg = InputDialog:new{
        title = _("Z-Library Mirror URL"),
        input = current,
        input_hint = "https://z-lib.gd",
        buttons = { {
            {
                text = _("Cancel"),
                id = "close",
                callback = function()
                    UIManager:close(dlg)
                    M.show(opts)
                end,
            },
            {
                text = _("Save"),
                is_enter_default = true,
                callback = function()
                    local url = util.trim(dlg:getInputText() or "")
                    local ok, err = Config.setAndValidateBaseUrl(url)
                    if not ok then
                        UIManager:show(InfoMessage:new{
                            text = err or _("Invalid mirror URL."),
                            timeout = 4,
                        })
                        return
                    end
                    UIManager:close(dlg)
                    clear_store_cache()
                    local cb = type(opts) == "function" and opts or (type(opts) == "table" and opts.on_changed)
                    if type(cb) == "function" then cb() end
                    UIManager:show(InfoMessage:new{
                        text = T(_("Mirror set to %1"), Config.getBaseUrl() or url),
                        timeout = 2,
                    })
                    M.show(opts)
                end,
            },
        } },
    }
    UIManager:show(dlg)
    dlg:onShowKeyboard()
end

function M.open_discovery(opts)
    if not is_connected() then
        UIManager:show(InfoMessage:new{
            text = _("Network unavailable. Connect to Wi-Fi and try again."),
            timeout = 3,
        })
        return
    end
    local FM = require("apps/filemanager/filemanager")
    local ReaderUI = require("apps/reader/readerui")
    local ctx = {
        ui = FM.instance or ReaderUI.instance,
        discover_channel = nil,
    }
    function ctx:autoDiscoverAndSetBaseUrl(is_interactive, retry_callback)
        Discovery.run(self, is_interactive, retry_callback)
    end
    clear_store_cache()
    ctx:autoDiscoverAndSetBaseUrl(true)
end

function M.confirm_signout(opts)
    local ConfirmBox = require("ui/widget/confirmbox")
    UIManager:show(ConfirmBox:new{
        text = _("Sign out of Z-Library and remove saved credentials and session tokens from this device?"),
        ok_text = _("Sign out"),
        ok_callback = function()
            Config.clearCredentials()
            UIManager:show(InfoMessage:new{ text = _("Signed out of Z-Library."), timeout = 2 })
            notify_changed(opts)
        end,
        cancel_callback = function()
            M.show(opts)
        end,
    })
end

function M.show(opts)
    local ButtonDialog = require("ui/widget/buttondialog")
    local reason = type(opts) == "table" and opts.reason or nil
    local creds = Config.getCredentials() or {}
    local has_email = type(creds.username) == "string" and creds.username ~= ""
    local signed_in = Config.hasCredentials()

    local dlg
    local buttons = {
        { {
            text = has_email and _("Update Email & Password") or _("Sign in with Email & Password"),
            callback = function()
                UIManager:close(dlg)
                M.open_email_dialog(opts)
            end,
        } },
        { {
            text = _("Set Session Tokens (userId / userKey)"),
            callback = function()
                UIManager:close(dlg)
                M.open_tokens_dialog(opts)
            end,
        } },
        { {
            text = _("Set Mirror URL"),
            callback = function()
                UIManager:close(dlg)
                M.open_mirror_dialog(opts)
            end,
        } },
        { {
            text = _("Auto-discover Mirror"),
            callback = function()
                UIManager:close(dlg)
                M.open_discovery(opts)
            end,
        } },
    }
    if signed_in then
        buttons[#buttons + 1] = { {
            text = _("Sign out"),
            callback = function()
                UIManager:close(dlg)
                M.confirm_signout(opts)
            end,
        } }
    end
    buttons[#buttons + 1] = { {
        text = _("Close"),
        callback = function()
            UIManager:close(dlg)
        end,
    } }

    dlg = ButtonDialog:new{
        title = _("Z-Library account") .. "\n\n" .. M.status_text(reason),
        buttons = buttons,
    }
    UIManager:show(dlg)
end

function M.prompt_signin(on_done)
    M.show({
        reason = _("Sign in required for search, downloads, and personal lists."),
        on_changed = on_done,
    })
end

return M
