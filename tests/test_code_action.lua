local h = require("tests.helpers")
local new_set = MiniTest.new_set

local child = MiniTest.new_child_neovim()

local T = new_set({
    hooks = {
        pre_case = function()
            h.child_start(child)
        end,
        post_once = child.stop,
    },
})

T["code_action module"] = new_set()

T["code_action module"]["init does nothing when disabled"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ code_action = { enable = false } })
        
        local code_action = require("LspUI.code_action")
        code_action.init()
        
        local command = require("LspUI.command")
        command.init()
        
        local notifications = {}
        local original_notify = vim.notify
        vim.notify = function(msg, level)
            table.insert(notifications, msg)
        end
        
        vim.cmd("LspUI code_action")
        
        vim.notify = original_notify
        
        return {
            has_unknown_warning = #notifications > 0 and notifications[1]:find("Unknown") ~= nil,
        }
    ]])
    h.eq(true, result.has_unknown_warning)
end

T["code_action module"]["init registers command when enabled"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ code_action = { enable = true, command_enable = true } })
        
        local command = require("LspUI.command")
        command.init()
        
        local code_action = require("LspUI.code_action")
        code_action.init()
        
        local completions = vim.fn.getcompletion("LspUI code", "cmdline")
        
        return {
            has_code_action = vim.tbl_contains(completions, "code_action"),
        }
    ]])
    h.eq(true, result.has_code_action)
end

T["code_action module"]["run warns when no client available"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ code_action = { enable = true } })
        
        local code_action = require("LspUI.code_action")
        code_action.init()
        
        local notifications = {}
        local original_notify = vim.notify
        vim.notify = function(msg, level)
            table.insert(notifications, { msg = msg, level = level })
        end
        
        code_action.run()
        
        vim.notify = original_notify
        
        return {
            has_notification = #notifications > 0,
            is_warning = notifications[1] and notifications[1].level == vim.log.levels.WARN,
            mentions_client = notifications[1] and notifications[1].msg:find("client") ~= nil,
        }
    ]])
    h.eq(true, result.has_notification)
    h.eq(true, result.is_warning)
    h.eq(true, result.mentions_client)
end

T["code_action module"]["run warns when disabled"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ code_action = { enable = false } })
        
        local code_action = require("LspUI.code_action")
        
        local notifications = {}
        local original_notify = vim.notify
        vim.notify = function(msg, level)
            table.insert(notifications, { msg = msg, level = level })
        end
        
        code_action.run()
        
        vim.notify = original_notify
        
        return {
            has_notification = #notifications > 0,
            mentions_not_enabled = notifications[1] and notifications[1].msg:find("not enabled") ~= nil,
        }
    ]])
    h.eq(true, result.has_notification)
    h.eq(true, result.mentions_not_enabled)
end

T["code_action module"]["deinit unregisters command"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ code_action = { enable = true, command_enable = true } })
        
        local command = require("LspUI.command")
        command.init()
        
        local code_action = require("LspUI.code_action")
        code_action.init()
        
        local before = vim.fn.getcompletion("LspUI code", "cmdline")
        local had_command = vim.tbl_contains(before, "code_action")
        
        code_action.deinit()
        
        local after = vim.fn.getcompletion("LspUI code", "cmdline")
        local has_command = vim.tbl_contains(after, "code_action")
        
        return {
            had_command = had_command,
            has_command_after = has_command,
        }
    ]])
    h.eq(true, result.had_command)
    h.eq(false, result.has_command_after)
end

T["code_action module"]["double init is idempotent"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ code_action = { enable = true, command_enable = true } })
        
        local command = require("LspUI.command")
        command.init()
        
        local code_action = require("LspUI.code_action")
        code_action.init()
        code_action.init()
        
        local completions = vim.fn.getcompletion("LspUI ", "cmdline")
        local code_action_count = 0
        for _, c in ipairs(completions) do
            if c == "code_action" then
                code_action_count = code_action_count + 1
            end
        end
        
        return {
            count = code_action_count,
        }
    ]])
    h.eq(1, result.count)
end

T["code_action util"] = new_set()

T["code_action util"]["render shows info when no actions"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup()
        
        local util = require("LspUI.code_action.util")
        
        local notifications = {}
        local original_notify = vim.notify
        vim.notify = function(msg, level)
            table.insert(notifications, { msg = msg, level = level })
        end
        
        util.render({})
        
        vim.notify = original_notify
        
        return {
            has_notification = #notifications > 0,
            mentions_no_action = notifications[1] and notifications[1].msg:find("no code action") ~= nil,
        }
    ]])
    h.eq(true, result.has_notification)
    h.eq(true, result.mentions_no_action)
end

T["code_action util"]["render sanitizes titles, sets buf options, and destroys before callback"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup()
        local util = require("LspUI.code_action.util")

        local function get_keymap_cb(buf, mode, lhs)
            for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, mode)) do
                if map.lhs == lhs or map.lhs:lower() == lhs:lower() then
                    return map.callback
                end
            end
            return nil
        end

        local src_win = vim.api.nvim_get_current_win()
        local events = {}
        local popup_win_1, popup_win_2

        util.render({
            {
                action = { title = "Fix\nthis\r\nissue" },
                buffer_id = 0,
                callback = function()
                    table.insert(events, {
                        id = 1,
                        popup_valid = vim.api.nvim_win_is_valid(popup_win_1),
                        back_in_src = vim.api.nvim_get_current_win() == src_win,
                    })
                end,
            },
            {
                action = { title = "Second action" },
                buffer_id = 0,
                callback = function() end,
            },
        })

        popup_win_1 = vim.api.nvim_get_current_win()
        local popup_buf_1 = vim.api.nvim_win_get_buf(popup_win_1)
        local opts = {
            filetype = vim.bo[popup_buf_1].filetype,
            modifiable = vim.bo[popup_buf_1].modifiable,
            bufhidden = vim.bo[popup_buf_1].bufhidden,
        }
        local lines = vim.api.nvim_buf_get_lines(popup_buf_1, 0, -1, false)
        local exec_cb = get_keymap_cb(popup_buf_1, "n", "<CR>")
        exec_cb()

        -- Now test number key "2"
        util.render({
            {
                action = { title = "First" },
                buffer_id = 0,
                callback = function() end,
            },
            {
                action = { title = "Second" },
                buffer_id = 0,
                callback = function()
                    table.insert(events, {
                        id = 2,
                        popup_valid = vim.api.nvim_win_is_valid(popup_win_2),
                        back_in_src = vim.api.nvim_get_current_win() == src_win,
                    })
                end,
            },
        })
        popup_win_2 = vim.api.nvim_get_current_win()
        local popup_buf_2 = vim.api.nvim_win_get_buf(popup_win_2)
        local num_cb = get_keymap_cb(popup_buf_2, "n", "2")
        num_cb()

        return {
            opts = opts,
            line1 = lines[1],
            events = events,
        }
    ]])

    h.eq("LspUI-code_action", result.opts.filetype)
    h.eq(false, result.opts.modifiable)
    h.eq("wipe", result.opts.bufhidden)
    h.eq("[1] Fix this issue", result.line1)
    h.eq({
        { id = 1, popup_valid = false, back_in_src = true },
        { id = 2, popup_valid = false, back_in_src = true },
    }, result.events)
end

T["code_action util"]["register.handle isolates broken providers"] = function()
    local result = child.lua([[
        local register = require("LspUI.code_action.register")
        register.register("test_throw", function()
            error("boom")
        end)
        register.register("test_nil", function()
            return nil
        end)
        register.register("test_ok", function()
            return { { title = "ok", action = function() end } }
        end)

        local ok, items = pcall(register.handle, "file:///tmp/a.lua", {})

        register.unregister("test_throw")
        register.unregister("test_nil")
        register.unregister("test_ok")

        return {
            ok = ok,
            count = ok and #items or -1,
            title = ok and items[1] and items[1].title or nil,
        }
    ]])

    h.eq(true, result.ok)
    h.eq(1, result.count)
    h.eq("ok", result.title)
end

T["code_action util"]["ClassLsp preserves lsp range, handles empty visual line, and honors skip_lsp"] = function()
    local result = child.lua([[
        require("LspUI.config").setup({ code_action = { gitsigns = false } })
        local ClassLsp = require("LspUI.layer.lsp")
        local lsp_obj = ClassLsp:New()

        -- 1. diagnostic_vim_to_lsp preserves user_data.lsp.range and defaults end_lnum/end_col
        local lsp_range = {
            start = { line = 2, character = 1 },
            ["end"] = { line = 2, character = 4 },
        }
        local converted = lsp_obj:diagnostic_vim_to_lsp({
            {
                lnum = 2,
                col = 9,
                end_lnum = 2,
                end_col = 18,
                severity = 1,
                message = "with lsp range",
                user_data = { lsp = { range = lsp_range } },
            },
            {
                lnum = 5,
                col = 3,
                severity = 2,
                message = "no end",
            },
        })

        -- 2. MakeCodeActionParams in visual line mode on empty line
        local buf = vim.api.nvim_get_current_buf()
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "" })
        local orig_get_mode = vim.api.nvim_get_mode
        vim.api.nvim_get_mode = function()
            return { mode = "V", blocking = false }
        end
        local params = lsp_obj:MakeCodeActionParams(buf, { offset_encoding = "utf-16" })
        vim.api.nvim_get_mode = orig_get_mode

        -- 3. RequestCodeActions with skip_lsp = true returns immediately even when empty
        local orig_get_clients = lsp_obj.GetCodeActionClients
        lsp_obj.GetCodeActionClients = function()
            return {
                {
                    name = "mock",
                    offset_encoding = "utf-16",
                    server_capabilities = { codeActionProvider = true },
                    request = function()
                        error("LSP request must not be sent when skip_lsp = true")
                    end,
                },
            }
        end
        local cb_called = false
        local cb_count = -1
        local ok = lsp_obj:RequestCodeActions(buf, params, function(tuples)
            cb_called = true
            cb_count = #tuples
        end, {
            skip_lsp = true,
            skip_registered = true,
            skip_gitsigns = true,
        })
        lsp_obj.GetCodeActionClients = orig_get_clients

        return {
            preserved_range = converted[1].range,
            default_end = converted[2].range["end"],
            empty_start_char = params.range.start.character,
            empty_end_char = params.range["end"].character,
            skip_ok = ok,
            cb_called = cb_called,
            cb_count = cb_count,
        }
    ]])

    h.eq({
        start = { line = 2, character = 1 },
        ["end"] = { line = 2, character = 4 },
    }, result.preserved_range)
    h.eq({ line = 5, character = 3 }, result.default_end)
    h.eq(true, result.empty_start_char >= 0)
    h.eq(true, result.empty_end_char >= 0)
    h.eq(true, result.skip_ok)
    h.eq(true, result.cb_called)
    h.eq(0, result.cb_count)
end

T["code_action util"]["diagnostic_vim_to_lsp converts byte columns to the client's offset encoding"] = function()
    local result = child.lua([[
        require("LspUI.config").setup({ code_action = { gitsigns = false } })
        local ClassLsp = require("LspUI.layer.lsp")
        local lsp_obj = ClassLsp:New()
        local buf = vim.api.nvim_get_current_buf()
        -- "é" is 2 bytes / 1 UTF-16 unit; "😀" is 4 bytes / 2 UTF-16 units / 1 UTF-32 unit
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "é😀x" })
        local diag = { {
            lnum = 0, col = 6, end_lnum = 0, end_col = 7,
            severity = 1, message = "m",
        } }
        local out = {}
        for _, enc in ipairs({ "utf-8", "utf-16", "utf-32" }) do
            local r = lsp_obj:diagnostic_vim_to_lsp(diag, enc, buf)[1].range
            out[enc] = { r.start.character, r["end"].character }
        end
        -- no buffer given: raw columns are kept
        local raw = lsp_obj:diagnostic_vim_to_lsp(diag)[1].range
        out.raw = { raw.start.character, raw["end"].character }
        return out
    ]])
    h.eq({ 6, 7 }, result["utf-8"])
    h.eq({ 3, 4 }, result["utf-16"])
    h.eq({ 2, 3 }, result["utf-32"])
    h.eq({ 6, 7 }, result.raw)
end

return T
