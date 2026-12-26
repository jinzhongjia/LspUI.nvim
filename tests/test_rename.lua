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

T["rename module"] = new_set()

T["rename module"]["init does nothing when disabled"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ rename = { enable = false } })
        
        local rename = require("LspUI.rename")
        rename.init()
        
        local command = require("LspUI.command")
        command.init()
        
        local completions = vim.fn.getcompletion("LspUI rename", "cmdline")
        
        return {
            has_rename = vim.tbl_contains(completions, "rename"),
        }
    ]])
    h.eq(false, result.has_rename)
end

T["rename module"]["init registers command when enabled"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ rename = { enable = true, command_enable = true } })
        
        local command = require("LspUI.command")
        command.init()
        
        local rename = require("LspUI.rename")
        rename.init()
        
        local completions = vim.fn.getcompletion("LspUI re", "cmdline")
        
        return {
            has_rename = vim.tbl_contains(completions, "rename"),
        }
    ]])
    h.eq(true, result.has_rename)
end

T["rename module"]["run warns when disabled"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ rename = { enable = false } })
        
        local rename = require("LspUI.rename")
        
        local notifications = {}
        local original_notify = vim.notify
        vim.notify = function(msg, level)
            table.insert(notifications, { msg = msg, level = level })
        end
        
        rename.run()
        
        vim.notify = original_notify
        
        return {
            has_notification = #notifications > 0,
            mentions_not_enabled = notifications[1] and notifications[1].msg:find("not enabled") ~= nil,
        }
    ]])
    h.eq(true, result.has_notification)
    h.eq(true, result.mentions_not_enabled)
end

T["rename module"]["run warns when no client available"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ rename = { enable = true } })
        
        local rename = require("LspUI.rename")
        rename.init()
        
        local notifications = {}
        local original_notify = vim.notify
        vim.notify = function(msg, level)
            table.insert(notifications, { msg = msg, level = level })
        end
        
        rename.run()
        
        vim.notify = original_notify
        
        return {
            has_notification = #notifications > 0,
            mentions_client = notifications[1] and (
                notifications[1].msg:find("client") ~= nil or
                notifications[1].msg:find("No clients") ~= nil
            ),
        }
    ]])
    h.eq(true, result.has_notification)
    h.eq(true, result.mentions_client)
end

T["rename module"]["double init is idempotent"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ rename = { enable = true, command_enable = true } })
        
        local command = require("LspUI.command")
        command.init()
        
        local rename = require("LspUI.rename")
        rename.init()
        rename.init()
        
        local completions = vim.fn.getcompletion("LspUI ", "cmdline")
        local rename_count = 0
        for _, c in ipairs(completions) do
            if c == "rename" then
                rename_count = rename_count + 1
            end
        end
        
        return {
            count = rename_count,
        }
    ]])
    h.eq(1, result.count)
end

T["rename util"] = new_set()

T["rename util"]["done validates buffer"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup()
        
        local util = require("LspUI.rename.util")
        
        local notifications = {}
        local original_notify = vim.notify
        vim.notify = function(msg, level)
            table.insert(notifications, { msg = msg, level = level })
        end
        
        util.done({}, 999999, 0, "test")
        
        vim.notify = original_notify
        
        return {
            has_notification = #notifications > 0,
            is_error = notifications[1] and notifications[1].level == vim.log.levels.ERROR,
        }
    ]])
    h.eq(true, result.has_notification)
    h.eq(true, result.is_error)
end

T["rename config"] = new_set()

T["rename config"]["respects auto_select setting"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ rename = { auto_select = false } })
        
        return config.options.rename.auto_select
    ]])
    h.eq(false, result)
end

T["rename config"]["respects fixed_width setting"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ rename = { fixed_width = true, width = 50 } })
        
        return {
            fixed_width = config.options.rename.fixed_width,
            width = config.options.rename.width,
        }
    ]])
    h.eq(true, result.fixed_width)
    h.eq(50, result.width)
end

T["rename config"]["respects custom key_binding"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({
            rename = {
                key_binding = {
                    exec = "<C-s>",
                    quit = "<C-c>",
                }
            }
        })
        
        return config.options.rename.key_binding
    ]])
    h.eq("<C-s>", result.exec)
    h.eq("<C-c>", result.quit)
end

T["rename util"]["done handles placeholder, empty submit, valid rename, and buffer switch"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ rename = { auto_select = false } })

        local ClassLsp = require("LspUI.layer.lsp")
        local util = require("LspUI.rename.util")

        local function get_keymap_cb(buf, mode, lhs)
            for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, mode)) do
                if map.lhs:lower() == lhs:lower() then
                    return map.callback
                end
            end
            return nil
        end

        local mock_client = {
            name = "mock-rename",
            offset_encoding = "utf-16",
            server_capabilities = { renameProvider = true },
        }

        local exec_calls = {}
        local pending_cb = nil
        local orig_check = ClassLsp.CheckRenamePosition
        local orig_exec = ClassLsp.ExecuteRename

        ClassLsp.CheckRenamePosition = function(_, _, _, cb)
            pending_cb = cb
        end
        ClassLsp.ExecuteRename = function(_, _, _, params)
            table.insert(exec_calls, params.newName)
            return true
        end

        local src_buf = vim.api.nvim_get_current_buf()
        local src_win = vim.api.nvim_get_current_win()
        vim.api.nvim_buf_set_lines(src_buf, 0, -1, false, { "local old_sym = 1" })

        -- Case A: placeholder filled, empty submit blocked
        util.done({ mock_client }, src_buf, src_win, "old_sym")
        pending_cb(true, { mock_client }, nil, "from_prepare")
        local pop_win_a = vim.api.nvim_get_current_win()
        local pop_buf_a = vim.api.nvim_win_get_buf(pop_win_a)
        local line_a = vim.api.nvim_buf_get_lines(pop_buf_a, 0, 1, false)[1]
        local opts_a = {
            filetype = vim.bo[pop_buf_a].filetype,
            bufhidden = vim.bo[pop_buf_a].bufhidden,
        }
        vim.api.nvim_buf_set_lines(pop_buf_a, 0, -1, false, { "   " })
        get_keymap_cb(pop_buf_a, "n", "<CR>")()
        vim.wait(30)
        local closed_a = not vim.api.nvim_win_is_valid(pop_win_a)
        local calls_after_empty = #exec_calls

        -- Case B: valid rename executes via schedule
        util.done({ mock_client }, src_buf, src_win, "old_sym")
        pending_cb(true, { mock_client }, nil, "from_prepare")
        local pop_win_b = vim.api.nvim_get_current_win()
        local pop_buf_b = vim.api.nvim_win_get_buf(pop_win_b)
        vim.api.nvim_buf_set_lines(pop_buf_b, 0, -1, false, { "new_ident" })
        get_keymap_cb(pop_buf_b, "n", "<CR>")()
        vim.wait(100, function() return #exec_calls >= 1 end)
        local closed_b = not vim.api.nvim_win_is_valid(pop_win_b)

        -- Case C: buffer switched before async callback fires -> no float opened
        util.done({ mock_client }, src_buf, src_win, "old_sym")
        local other_buf = vim.api.nvim_create_buf(false, true)
        vim.api.nvim_set_current_buf(other_buf)
        pending_cb(true, { mock_client }, nil, "from_prepare")
        local float_count_c = 0
        for _, w in ipairs(vim.api.nvim_list_wins()) do
            if vim.api.nvim_win_get_config(w).relative ~= "" then
                float_count_c = float_count_c + 1
            end
        end

        ClassLsp.CheckRenamePosition = orig_check
        ClassLsp.ExecuteRename = orig_exec

        return {
            line_a = line_a,
            opts_a = opts_a,
            closed_a = closed_a,
            calls_after_empty = calls_after_empty,
            exec_calls = exec_calls,
            closed_b = closed_b,
            float_count_c = float_count_c,
        }
    ]])

    h.eq("from_prepare", result.line_a)
    h.eq("LspUI-rename", result.opts_a.filetype)
    h.eq("wipe", result.opts_a.bufhidden)
    h.eq(true, result.closed_a)
    h.eq(0, result.calls_after_empty)
    h.eq({ "new_ident" }, result.exec_calls)
    h.eq(true, result.closed_b)
    h.eq(0, result.float_count_c)
end

T["rename util"]["CheckRenamePosition extracts placeholder and handles failed request"] = function()
    local result = child.lua([[
        local ClassLsp = require("LspUI.layer.lsp")
        local lsp_obj = ClassLsp:New()
        local buf = vim.api.nvim_get_current_buf()
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "local foo = 1" })

        local orig_get_clients = lsp_obj.GetRenameClients

        -- Case 1: failed client request + placeholder object
        lsp_obj.GetRenameClients = function()
            return {
                {
                    name = "fail-srv",
                    server_capabilities = { renameProvider = true },
                    supports_method = function() return true end,
                    request = function() return false end,
                },
                {
                    name = "ok-srv",
                    server_capabilities = { renameProvider = true },
                    supports_method = function() return true end,
                    request = function(_, _, _, cb)
                        cb(nil, { placeholder = "sym" })
                        return true
                    end,
                },
            }
        end
        local res1 = {}
        lsp_obj:CheckRenamePosition(buf, {}, function(can, clients, _, placeholder)
            res1 = { can = can, count = #clients, placeholder = placeholder }
        end)

        -- Case 2: range-only prepareRename result
        lsp_obj.GetRenameClients = function()
            return {
                {
                    name = "range-srv",
                    server_capabilities = { renameProvider = true },
                    supports_method = function() return true end,
                    request = function(_, _, _, cb)
                        cb(nil, {
                            range = {
                                start = { line = 0, character = 6 },
                                ["end"] = { line = 0, character = 9 },
                            },
                        })
                        return true
                    end,
                },
            }
        end
        local res2 = {}
        lsp_obj:CheckRenamePosition(buf, {}, function(can, clients, _, placeholder)
            res2 = { can = can, count = #clients, placeholder = placeholder }
        end)

        -- Case 3: multibyte char before the symbol; range is UTF-16 characters
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "local é = foo" })
        lsp_obj.GetRenameClients = function()
            return {
                {
                    name = "utf16-srv",
                    offset_encoding = "utf-16",
                    server_capabilities = { renameProvider = true },
                    supports_method = function() return true end,
                    request = function(_, _, _, cb)
                        cb(nil, {
                            range = {
                                start = { line = 0, character = 10 },
                                ["end"] = { line = 0, character = 13 },
                            },
                        })
                        return true
                    end,
                },
            }
        end
        local res3 = {}
        lsp_obj:CheckRenamePosition(buf, {}, function(can, clients, _, placeholder)
            res3 = { can = can, count = #clients, placeholder = placeholder }
        end)

        lsp_obj.GetRenameClients = orig_get_clients
        return { res1 = res1, res2 = res2, res3 = res3 }
    ]])

    h.eq({ can = true, count = 1, placeholder = "sym" }, result.res1)
    h.eq({ can = true, count = 1, placeholder = "foo" }, result.res2)
    h.eq({ can = true, count = 1, placeholder = "foo" }, result.res3)
end

return T
