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

T["jump_history module"] = new_set()

T["jump_history module"]["init does nothing when disabled"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ jump_history = { enable = false } })
        
        local jump_history = require("LspUI.jump_history")
        jump_history.init()
        
        local command = require("LspUI.command")
        command.init()
        
        local completions = vim.fn.getcompletion("LspUI history", "cmdline")
        
        return {
            has_history = vim.tbl_contains(completions, "history"),
        }
    ]])
    h.eq(false, result.has_history)
end

T["jump_history module"]["init registers command when enabled"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ jump_history = { enable = true, command_enable = true } })
        
        local command = require("LspUI.command")
        command.init()
        
        local jump_history = require("LspUI.jump_history")
        jump_history.init()
        
        local completions = vim.fn.getcompletion("LspUI hist", "cmdline")
        
        return {
            has_history = vim.tbl_contains(completions, "history"),
        }
    ]])
    h.eq(true, result.has_history)
end

T["jump_history module"]["run warns when disabled"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ jump_history = { enable = false } })
        
        local jump_history = require("LspUI.jump_history")
        
        local notifications = {}
        local original_notify = vim.notify
        vim.notify = function(msg, level)
            table.insert(notifications, { msg = msg, level = level })
        end
        
        jump_history.run()
        
        vim.notify = original_notify
        
        return {
            has_notification = #notifications > 0,
        }
    ]])
    h.eq(true, result.has_notification)
end

T["jump_history module"]["run function exists"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ jump_history = { enable = true } })
        
        local jump_history = require("LspUI.jump_history")
        jump_history.init()
        
        return type(jump_history.run)
    ]])
    h.eq("function", result)
end

T["jump_history config"] = new_set()

T["jump_history config"]["respects max_size setting"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ jump_history = { max_size = 100 } })
        
        return config.options.jump_history.max_size
    ]])
    h.eq(100, result)
end

T["jump_history config"]["respects win_max_height setting"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({ jump_history = { win_max_height = 30 } })
        
        return config.options.jump_history.win_max_height
    ]])
    h.eq(30, result)
end

T["jump_history config"]["respects smart_jumplist settings"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup({
            jump_history = {
                smart_jumplist = {
                    min_distance = 10,
                    cross_file_only = true,
                }
            }
        })
        
        return config.options.jump_history.smart_jumplist
    ]])
    h.eq(10, result.min_distance)
    h.eq(true, result.cross_file_only)
end

T["jump_history config"]["default values are correct"] = function()
    local result = child.lua([[
        local config = require("LspUI.config")
        config.setup()
        
        return {
            enable = config.options.jump_history.enable,
            max_size = config.options.jump_history.max_size,
            command_enable = config.options.jump_history.command_enable,
            win_max_height = config.options.jump_history.win_max_height,
            min_distance = config.options.jump_history.smart_jumplist.min_distance,
            cross_file_only = config.options.jump_history.smart_jumplist.cross_file_only,
        }
    ]])
    h.eq(true, result.enable)
    h.eq(50, result.max_size)
    h.eq(true, result.command_enable)
    h.eq(20, result.win_max_height)
    h.eq(5, result.min_distance)
    h.eq(false, result.cross_file_only)
end

T["jump_history layer"] = new_set()

T["jump_history layer"]["get_line_context handles loaded empty line and out-of-range disk line"] = function()
    local result = child.lua([[
        local jh = require("LspUI.layer.jump_history")

        -- Loaded buffer with an empty line 2
        local path_loaded = vim.fn.tempname() .. ".lua"
        local f1 = io.open(path_loaded, "w")
        f1:write("disk_line_1\ndisk_line_2\ndisk_line_3\n")
        f1:close()
        local buf = vim.fn.bufadd(path_loaded)
        vim.fn.bufload(buf)
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "first", "", "third" })
        local empty_ctx, empty_indent = jh.get_line_context(vim.uri_from_fname(path_loaded), 2)

        -- Unloaded 2-line file queried at line 50
        local path_short = vim.fn.tempname() .. ".lua"
        local f2 = io.open(path_short, "w")
        f2:write("only_one\nonly_two\n")
        f2:close()
        local oob_ctx, oob_indent = jh.get_line_context(vim.uri_from_fname(path_short), 50)

        vim.fn.delete(path_loaded)
        vim.fn.delete(path_short)
        return {
            empty_ctx = empty_ctx,
            empty_indent = empty_indent,
            oob_ctx = oob_ctx,
            oob_indent = oob_indent,
        }
    ]])
    h.eq("", result.empty_ctx)
    h.eq(0, result.empty_indent)
    h.eq("", result.oob_ctx)
    h.eq(0, result.oob_indent)
end

T["jump_history layer"]["truncates long UTF-8 context safely"] = function()
    local result = child.lua([[
        local jh = require("LspUI.layer.jump_history")
        local long_text = string.rep("中文代码", 30)
        local item = jh.create_item({
            uri = "file:///tmp/utf8.lua",
            line = 1,
            col = 0,
            lsp_type = "definition",
            context = long_text,
        })
        -- Test format_item truncation on an untruncated context directly
        local raw_item = vim.deepcopy(item)
        raw_item.context = long_text
        local formatted, _, _, actual_code_len = jh.format_item(raw_item, 1)
        local prefix = item.context:sub(1, actual_code_len)
        return {
            ends_ellipsis = item.context:sub(-3) == "...",
            char_len = vim.fn.strchars(item.context),
            valid_prefix = prefix .. "..." == item.context,
            formatted_has_ellipsis = formatted:sub(-3) == "...",
        }
    ]])
    h.eq(true, result.ends_ellipsis)
    h.eq(true, result.char_len <= 60)
    h.eq(true, result.valid_prefix)
    h.eq(true, result.formatted_has_ellipsis)
end

T["jump_history layer"]["ActionShowHistory highlights past separator and refreshes on delete"] = function()
    local result = child.lua([[
        require("LspUI.config").setup()
        local jh = require("LspUI.layer.jump_history")
        local ctl = require("LspUI.layer.controller"):New()

        local function get_keymap_cb(buf, mode, lhs)
            for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, mode)) do
                if map.lhs == lhs then
                    return map.callback
                end
            end
            return nil
        end

        jh.add_item(ctl._jump_history_state, jh.create_item({
            uri = "file:///tmp/one.lua",
            line = 1,
            col = 0,
            lsp_type = "definition",
            context = "local a = 1",
        }))
        jh.add_item(ctl._jump_history_state, jh.create_item({
            uri = "file:///tmp/two.lua",
            line = 2,
            col = 0,
            lsp_type = "reference",
            context = "local b = 2",
        }))

        ctl:ActionShowHistory()
        local win = vim.api.nvim_get_current_win()
        local buf = vim.api.nvim_win_get_buf(win)
        local ns = vim.api.nvim_create_namespace("LspUIJumpHistory")

        local line3 = vim.api.nvim_buf_get_lines(buf, 2, 3, false)[1]
        local sep = "│"
        local first_sep = line3:find(sep, 1, true)
        local marks_before = vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
        local dir_col_ok = false
        for _, m in ipairs(marks_before) do
            if m[2] == 2 and m[4].hl_group == "Directory" then
                dir_col_ok = m[3] == (first_sep + #sep - 1)
            end
        end

        -- Delete item at line 3 (newest item)
        get_keymap_cb(buf, "n", "d")()
        local remaining = #ctl._jump_history_state.items
        local marks_after = vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })

        -- Close with q
        get_keymap_cb(buf, "n", "q")()
        local closed = not vim.api.nvim_win_is_valid(win)

        return {
            dir_col_ok = dir_col_ok,
            remaining = remaining,
            marks_after_count = #marks_after,
            closed = closed,
        }
    ]])
    h.eq(true, result.dir_col_ok)
    h.eq(1, result.remaining)
    h.eq(true, result.marks_after_count > 0)
    h.eq(true, result.closed)
end

return T
