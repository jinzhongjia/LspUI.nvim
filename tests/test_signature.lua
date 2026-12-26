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

T["signature util"] = new_set()

T["signature util"]["render sanitizes multiline labels and clamps row on 1-line buffer"] = function()
    local result = child.lua([[
        require("LspUI.config").setup({ signature = { enable = true } })
        local util = require("LspUI.signature.util")
        local buf = vim.api.nvim_get_current_buf()
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "foo()" })

        local ok = pcall(util.render, {
            activeSignature = 0,
            activeParameter = 0,
            signatures = {
                {
                    label = "foo(a: string,\nb: number)",
                    parameters = {
                        { label = "a: string,\nb: number" },
                    },
                },
            },
        }, buf, vim.api.nvim_get_current_win(), "mock", "utf-16")

        local ns = vim.api.nvim_create_namespace("LspUI_signature")
        local marks = vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
        local text = marks[1] and marks[1][4].virt_text[1][1] or ""

        return {
            ok = ok,
            count = #marks,
            has_newline = text:find("[\r\n]") ~= nil,
            text = text,
        }
    ]])

    h.eq(true, result.ok)
    h.eq(1, result.count)
    h.eq(false, result.has_newline)
    h.expect_match("a: string, b: number", result.text)
end

T["signature util"]["LspDetach keeps signature active while another client remains"] = function()
    local result = child.lua([[
        require("LspUI.config").setup({ signature = { enable = true } })
        local util = require("LspUI.signature.util")
        local buf = vim.api.nvim_get_current_buf()
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "foo(1)" })

        local attached_clients = { { id = 1 }, { id = 2 } }
        local orig_get_clients = vim.lsp.get_clients
        vim.lsp.get_clients = function()
            return attached_clients
        end

        util.autocmd()
        vim.api.nvim_exec_autocmds("LspAttach", {
            buffer = buf,
            data = { client_id = 1 },
        })
        util.render({
            activeSignature = 0,
            activeParameter = 0,
            signatures = {
                {
                    label = "foo(x)",
                    parameters = { { label = "x" } },
                },
            },
        }, buf, vim.api.nvim_get_current_win(), "mock", "utf-16")

        local before = util.status_line() ~= nil

        -- Detach client 1 while client 2 is still attached
        vim.api.nvim_exec_autocmds("LspDetach", {
            buffer = buf,
            data = { client_id = 1 },
        })
        local after_first_detach = util.status_line() ~= nil

        -- Detach the last remaining client (2)
        attached_clients = { { id = 2 } }
        vim.api.nvim_exec_autocmds("LspDetach", {
            buffer = buf,
            data = { client_id = 2 },
        })
        local after_last_detach = util.status_line() ~= nil

        util.deautocmd()
        local second_deautocmd_ok = pcall(util.deautocmd)
        local group_exists = pcall(vim.api.nvim_get_autocmds, { group = "Lspui_signature" })

        vim.lsp.get_clients = orig_get_clients

        return {
            before = before,
            after_first_detach = after_first_detach,
            after_last_detach = after_last_detach,
            second_deautocmd_ok = second_deautocmd_ok,
            group_exists = group_exists,
        }
    ]])

    h.eq(true, result.before)
    h.eq(true, result.after_first_detach)
    h.eq(false, result.after_last_detach)
    h.eq(true, result.second_deautocmd_ok)
    h.eq(false, result.group_exists)
end

return T
