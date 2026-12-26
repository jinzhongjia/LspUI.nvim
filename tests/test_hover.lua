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

T["hover module"] = new_set()

T["hover module"]["init does nothing when disabled"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ hover = { enable = false } })
        
        local hover = require("LspUI.hover")
        hover.init()
        
        local command = require("LspUI.command")
        command.init()
        
        local completions = vim.fn.getcompletion("LspUI hover", "cmdline")
        
        return {
            has_hover = vim.tbl_contains(completions, "hover"),
        }
    ]])
    h.eq(false, result.has_hover)
end

T["hover module"]["init registers command when enabled"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ hover = { enable = true, command_enable = true } })
        
        local command = require("LspUI.command")
        command.init()
        
        local hover = require("LspUI.hover")
        hover.init()
        
        local completions = vim.fn.getcompletion("LspUI ho", "cmdline")
        
        return {
            has_hover = vim.tbl_contains(completions, "hover"),
        }
    ]])
    h.eq(true, result.has_hover)
end

T["hover module"]["run warns when disabled"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ hover = { enable = false } })
        
        local hover = require("LspUI.hover")
        
        local notifications = {}
        local original_notify = vim.notify
        vim.notify = function(msg, level)
            table.insert(notifications, { msg = msg, level = level })
        end
        
        hover.run()
        
        vim.notify = original_notify
        
        return {
            has_notification = #notifications > 0,
            mentions_not_enabled = notifications[1] and notifications[1].msg:find("not enabled") ~= nil,
        }
    ]])
    h.eq(true, result.has_notification)
    h.eq(true, result.mentions_not_enabled)
end

T["hover module"]["run warns when no client available"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ hover = { enable = true } })
        
        local hover = require("LspUI.hover")
        hover.init()
        
        local notifications = {}
        local original_notify = vim.notify
        vim.notify = function(msg, level)
            table.insert(notifications, { msg = msg, level = level })
        end
        
        hover.run()
        
        vim.notify = original_notify
        
        return {
            has_notification = #notifications > 0,
            mentions_client = notifications[1] and (
                notifications[1].msg:find("client") ~= nil or
                notifications[1].msg:find("hover") ~= nil
            ),
        }
    ]])
    h.eq(true, result.has_notification)
    h.eq(true, result.mentions_client)
end

T["hover module"]["deinit unregisters command"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ hover = { enable = true, command_enable = true } })
        
        local command = require("LspUI.command")
        command.init()
        
        local hover = require("LspUI.hover")
        hover.init()
        
        local before = vim.fn.getcompletion("LspUI ho", "cmdline")
        local had_command = vim.tbl_contains(before, "hover")
        
        hover.deinit()
        
        local after = vim.fn.getcompletion("LspUI ho", "cmdline")
        local has_command = vim.tbl_contains(after, "hover")
        
        return {
            had_command = had_command,
            has_command_after = has_command,
        }
    ]])
    h.eq(true, result.had_command)
    h.eq(false, result.has_command_after)
end

T["hover module"]["layer hover close cleans autocmd group"] = function()
    local result = child.lua([[
        local ClassHover = require("LspUI.layer.hover")
        local ClassView = require("LspUI.layer.view")

        local hover = ClassHover:New()
        local view = ClassView:New(true)
            :Size(20, 3)
            :Pos(1, 1)
            :Anchor("NW")
            :Relative("editor")
            :Style("minimal")
            :Render()

        hover._view = view
        local bufnr = view:GetBufID()

        hover:SetAutoCommands(bufnr)
        local group_id = hover._autocmd_group

        local before_ok = pcall(vim.api.nvim_get_autocmds, { group = group_id })

        hover:Close()

        local after_ok = pcall(vim.api.nvim_get_autocmds, { group = group_id })

        return {
            before_ok = before_ok,
            after_ok = after_ok,
            group_cleared = hover._autocmd_group == nil,
            view_closed = not view:Valid(),
        }
    ]])

    h.eq(true, result.before_ok)
    h.eq(false, result.after_ok)
    h.eq(true, result.group_cleared)
    h.eq(true, result.view_closed)
end

T["hover module"]["double init is idempotent"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ hover = { enable = true, command_enable = true } })
        
        local command = require("LspUI.command")
        command.init()
        
        local hover = require("LspUI.hover")
        hover.init()
        hover.init()
        
        local completions = vim.fn.getcompletion("LspUI ", "cmdline")
        local hover_count = 0
        for _, c in ipairs(completions) do
            if c == "hover" then
                hover_count = hover_count + 1
            end
        end
        
        return {
            count = hover_count,
        }
    ]])
    h.eq(1, result.count)
end

T["hover config"] = new_set()

T["hover config"]["respects custom key_binding"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({
            hover = {
                key_binding = {
                    prev = "P",
                    next = "N",
                    quit = "Q",
                }
            }
        })
        
        return config.options.hover.key_binding
    ]])
    h.eq("P", result.prev)
    h.eq("N", result.next)
    h.eq("Q", result.quit)
end

T["hover config"]["respects custom border"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ hover = { border = "single" } })
        
        return config.options.hover.border
    ]])
    h.eq("single", result)
end

T["hover config"]["open_url defaults to gx"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({})
        return config.options.hover.key_binding.open_url
    ]])
    h.eq("gx", result)
end

T["hover config"]["respects custom open_url"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ hover = { key_binding = { open_url = "<cr>" } } })
        return config.options.hover.key_binding
    ]])
    h.eq("<cr>", result.open_url)
    -- 未覆盖的键仍保留默认值
    h.eq("q", result.quit)
end

T["hover config"]["respects transparency setting"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ hover = { transparency = 20 } })
        
        return config.options.hover.transparency
    ]])
    h.eq(20, result)
end

T["hover markdown"] = new_set()

T["hover markdown"]["normalizes lsp markdown like neovim native"] = function()
    local result = child.lua([[
        local ClassHover = require("LspUI.layer.hover")
        local input = vim.lsp.util.convert_input_to_markdown_lines({
            kind = "markdown",
            value = table.concat({
                "",
                "doc line",
                "",
                "",
                "",
                "---",
                "",
                "after",
                "",
                "",
            }, "\r\n"),
        })
        return ClassHover.NormalizeMarkdown(input, 5)
    ]])
    h.eq({ "doc line", "─────", "after" }, result)
end

T["hover markdown"]["render keeps filetype and restores eventignore"] = function()
    local result = child.lua([[
        require("LspUI.config").setup({})
        local ClassHover = require("LspUI.layer.hover")

        -- 用户原有的 eventignore 必须被原样还原
        vim.o.eventignore = "CursorHold"

        local buffer_id = vim.api.nvim_create_buf(false, true)
        vim.api.nvim_buf_set_lines(buffer_id, 0, -1, true, {
            "# doc",
            "see [label](https://example.com) here",
        })

        local hover = ClassHover:New()
        hover:Render({
            buffer_id = buffer_id,
            width = 40,
            height = 2,
            client = { name = "test-server" },
        }, 1, {})
        local window_id = hover._view:GetWinID()

        local out = {
            eventignore = vim.o.eventignore,
            filetype = vim.bo[buffer_id].filetype,
            ts_active = vim.treesitter.highlighter.active[buffer_id] ~= nil,
            conceallevel = vim.wo[window_id].conceallevel,
            concealcursor = vim.wo[window_id].concealcursor,
        }
        hover:Close()
        return out
    ]])

    h.eq("CursorHold", result.eventignore)
    h.eq("markdown", result.filetype)
    h.eq(true, result.ts_active)
    h.eq(2, result.conceallevel)
    h.eq("", result.concealcursor)
end

T["hover markdown"]["resolves url for every link form"] = function()
    local result = child.lua([[
        local ClassHover = require("LspUI.layer.hover")
        local lines = {
            "See [label](https://example.com/inline) here",
            "Ref: [ref text][1] and [shortcut] end",
            "Auto: <https://example.com/auto>",
            "Bare: https://example.com/bare end",
            "Mail: <foo@bar.com>",
            "plain text without any link",
            "",
            "[1]: https://example.com/ref",
            "[shortcut]: https://example.com/shortcut",
        }
        local buffer_id = vim.api.nvim_create_buf(false, true)
        vim.api.nvim_buf_set_lines(buffer_id, 0, -1, true, lines)
        vim.bo[buffer_id].filetype = "markdown"
        local window_id = vim.api.nvim_open_win(buffer_id, true, {
            relative = "editor",
            row = 1,
            col = 1,
            width = 60,
            height = 10,
            style = "minimal",
        })

        -- { 行号, 0-based 列 }
        local cursors = {
            inline_label = { 1, 6 },
            inline_url = { 1, 20 },
            full_reference = { 2, 7 },
            shortcut = { 2, 25 },
            autolink = { 3, 10 },
            bare = { 4, 10 },
            email = { 5, 8 },
            plain = { 6, 3 },
        }
        local resolved = {}
        for name, pos in pairs(cursors) do
            vim.api.nvim_win_set_cursor(window_id, { pos[1], pos[2] })
            resolved[name] = ClassHover.ResolveUrlAtCursor(buffer_id, window_id)
                or "none"
        end

        vim.api.nvim_win_close(window_id, true)
        return resolved
    ]])

    h.eq("https://example.com/inline", result.inline_label)
    h.eq("https://example.com/inline", result.inline_url)
    h.eq("https://example.com/ref", result.full_reference)
    h.eq("https://example.com/shortcut", result.shortcut)
    h.eq("https://example.com/auto", result.autolink)
    h.eq("https://example.com/bare", result.bare)
    h.eq("mailto:foo@bar.com", result.email)
    h.eq("none", result.plain)
end

T["hover markdown"]["short hovers keep server names visible across switches"] = function()
    local result = child.lua([[
        require("LspUI.config").setup({})
        local hover = require("LspUI.layer.hover"):New()
        local tuples = {}
        for _, name in ipairs({ "zig-analyzer", "服务器-analyzer" }) do
            local buf = vim.api.nvim_create_buf(false, true)
            vim.api.nvim_buf_set_lines(buf, 0, -1, true, { "bool" })
            tuples[#tuples + 1] = {
                buffer_id = buf, width = 4, height = 1, client = { name = name },
            }
        end
        hover._hover_tuples = tuples
        hover:Render(tuples[1], #tuples)
        local states = {}
        local function capture()
            local cfg = vim.api.nvim_win_get_config(hover._view:GetWinID())
            states[#states + 1] = {
                footer = cfg.footer[1][1],
                fits = cfg.width >= vim.fn.strdisplaywidth(cfg.footer[1][1])
                    and cfg.width >= vim.fn.strdisplaywidth(cfg.title[1][1]),
            }
        end
        capture()
        hover:NextRender(true)
        capture()
        hover:NextRender(false)
        capture()
        hover:Close()
        return states
    ]])
    h.eq({
        { footer = "zig-analyzer", fits = true },
        { footer = "服务器-analyzer", fits = true },
        { footer = "zig-analyzer", fits = true },
    }, result)
end

T["hover module"]["run works before init without crashing"] = function()
    local result = child.lua([[
        require("LspUI.config").setup({ hover = { enable = true } })
        local hover = require("LspUI.hover")
        local ok, err = pcall(hover.run)
        return { ok = ok, err = err }
    ]])
    h.eq(true, result.ok)
end

T["hover module"]["GetHovers uses per-client encoding, skips empty, and discards stale"] = function()
    local result = child.lua([[
        require("LspUI.config").setup({})
        local ClassHover = require("LspUI.layer.hover")
        local hover = ClassHover:New()

        local pending_cbs = {}
        local client_utf8 = {
            name = "utf8-srv",
            offset_encoding = "utf-8",
            server_capabilities = { hoverProvider = true },
            request = function(self, _, params, cb)
                table.insert(pending_cbs, { name = self.name, cb = cb })
                return true
            end,
        }
        local client_empty = {
            name = "empty-srv",
            offset_encoding = "utf-16",
            server_capabilities = { hoverProvider = true },
            request = function(self, _, params, cb)
                table.insert(pending_cbs, { name = self.name, cb = cb })
                return true
            end,
        }

        local received = {}
        -- Request 1 (will become stale)
        hover:GetHovers({ client_utf8 }, 0, function(tuples)
            table.insert(received, { req = 1, count = #tuples })
        end)
        local stale_cb = pending_cbs[1].cb

        -- Request 2 (active)
        hover:GetHovers({ client_utf8, client_empty }, 0, function(tuples)
            table.insert(received, { req = 2, count = #tuples, name = tuples[1] and tuples[1].client.name })
        end)
        -- Respond to stale request 1 first
        stale_cb(nil, { contents = { kind = "markdown", value = "stale" } })
        -- Respond to active request 2
        pending_cbs[2].cb(nil, { contents = { kind = "markdown", value = "fresh" } })
        pending_cbs[3].cb(nil, { contents = { kind = "markdown", value = "   \n  " } })

        hover:Close()
        return received
    ]])
    h.eq({ { req = 2, count = 1, name = "utf8-srv" } }, result)
end

return T
