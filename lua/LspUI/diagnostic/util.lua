local api, fn = vim.api, vim.fn
local ClassView = require("LspUI.layer.view")
local config = require("LspUI.config")
local diag_lib = require("LspUI.lib.diagnostic")
local notify = require("LspUI.layer.notify")
local tools = require("LspUI.layer.tools")

local M = {}

local autocmd_group = "Lspui_diagnostic"
local ns_id = api.nvim_create_namespace("LspUI-diagnostic")

--- @type ClassView|nil
local diagnostic_view

--- All diagnostics in current buffer (sorted by position)
--- @type vim.Diagnostic[]
local all_diagnostics = {}

--- Current diagnostic index (1-based)
--- @type integer
local current_index = 0

--- Current buffer id
--- @type integer
local current_buffer = 0

local function ensure_diagnostic_view()
    if diagnostic_view and diagnostic_view:Valid() then
        return diagnostic_view, false
    end

    diagnostic_view = ClassView:New(true)
    return diagnostic_view, true
end

local function clean_autocmds()
    pcall(api.nvim_del_augroup_by_name, autocmd_group)
end

--- @param bufnr integer
--- @param severity_filter? vim.diagnostic.SeverityFilter
--- @return vim.Diagnostic[]
local function get_all_diagnostics(bufnr, severity_filter)
    local diagnostics = vim.diagnostic.get(bufnr, {
        severity = severity_filter,
    })
    return diag_lib.sort_diagnostics(diagnostics)
end

--- @class LspUI_DiagnosticRenderOpts
--- @field show_source boolean?
--- @field show_code boolean?
--- @field show_related_info boolean?
--- @field max_width number 占屏幕宽度的比例上限（0..1）
--- @field severity vim.diagnostic.SeverityFilter?

--- @param diagnostic vim.Diagnostic
--- @param index integer 当前 diagnostic 在已排序列表中的 1-based 索引
--- @param total integer 总数
--- @param opts LspUI_DiagnosticRenderOpts
--- @return ClassView? view 渲染失败返回 nil
--- @return boolean? is_new view 是否新建（用于决定 Render 还是 ShowView）
local function render_diagnostic(diagnostic, index, total, opts)
    local view, is_new = ensure_diagnostic_view()
    local buf_id = view:GetBufID()

    if not buf_id then
        notify.Warn("diagnostic: failed to get buffer id")
        return nil, nil
    end

    local lines, highlights = diag_lib.format_diagnostic(diagnostic, opts)

    local max_width = 0
    for _, line in ipairs(lines) do
        max_width = math.max(max_width, fn.strdisplaywidth(line))
    end

    local max_allowed_width =
        math.max(1, math.floor(tools.get_max_width() * opts.max_width))
    local width = math.max(1, math.min(max_width, max_allowed_width))

    local footer = ""
    if opts.show_source and diagnostic.source then
        footer = diag_lib.clean_string(diagnostic.source)
        local footer_width = fn.strdisplaywidth(footer) + 4
        if footer_width > width then
            width = math.min(footer_width, max_allowed_width)
        end
    end

    api.nvim_buf_clear_namespace(buf_id, ns_id, 0, -1)

    view:BufOption("modifiable", true)
        :BufOption("bufhidden", "wipe")
        :BufOption("filetype", "LspUI-diagnostic")

    api.nvim_buf_set_lines(buf_id, 0, -1, false, lines)
    view:BufOption("modifiable", false)

    for _, hl in ipairs(highlights) do
        local hl_group = diag_lib.severity_to_highlight(hl.severity)
        vim.hl.range(
            buf_id,
            ns_id,
            hl_group,
            { hl.lnum, hl.col },
            { hl.lnum, hl.end_col }
        )
    end

    local height = tools.compute_height_for_windows(lines, width)
    height =
        math.min(math.max(1, height), math.max(1, tools.get_max_height() - 4))

    local title = total > 1
            and string.format("diagnostic [%d/%d]", index, total)
        or "diagnostic"

    view:Updates(function()
        view:Size(width, height)
            :Enter(false)
            :Anchor("NW")
            :Border(config.options.diagnostic.border)
            :Focusable(true)
            :Relative("cursor")
            :Pos(1, 1)
            :Style("minimal")
            :Title(title, "right")
            :Footer(footer, "right")
    end)

    return view, is_new
end

--- 把全局配置投影成 render_diagnostic 需要的 opts
--- @return LspUI_DiagnosticRenderOpts
local function get_opts()
    return {
        show_source = config.options.diagnostic.show_source,
        show_code = config.options.diagnostic.show_code,
        show_related_info = config.options.diagnostic.show_related_info,
        max_width = config.options.diagnostic.max_width,
        severity = config.options.diagnostic.severity,
    }
end

--- Refresh diagnostics list for current buffer
local function refresh_diagnostics()
    local bufnr = api.nvim_get_current_buf()
    local opts = get_opts()

    if bufnr ~= current_buffer then
        current_buffer = bufnr
        all_diagnostics = get_all_diagnostics(bufnr, opts.severity)
        current_index = 0
    else
        all_diagnostics = get_all_diagnostics(bufnr, opts.severity)
        if current_index > #all_diagnostics then
            current_index = #all_diagnostics
        end
    end
end

--- Jump cursor to diagnostic position
--- @param diagnostic vim.Diagnostic
local function jump_to_diagnostic(diagnostic)
    local win = api.nvim_get_current_win()
    local buf = api.nvim_win_get_buf(win)
    local line_count = math.max(1, api.nvim_buf_line_count(buf))
    local target_line = math.min(math.max(1, diagnostic.lnum + 1), line_count)
    local line_text = api.nvim_buf_get_lines(
        buf,
        target_line - 1,
        target_line,
        false
    )[1] or ""
    local target_col = math.min(math.max(0, diagnostic.col), #line_text)
    vim.cmd("normal! m'")
    api.nvim_win_set_cursor(win, { target_line, target_col })
    vim.cmd("normal! m'")
end

--- Show and render diagnostic window
--- @param diagnostic vim.Diagnostic
--- @param index integer
--- @param total integer
local function show_diagnostic_window(diagnostic, index, total)
    local opts = get_opts()
    local view, is_new = render_diagnostic(diagnostic, index, total, opts)

    if not view then
        return
    end

    if is_new then
        view:Render()
    else
        view:ShowView()
    end

    vim.cmd.redraw()
    diagnostic_view = view

    view:Winhl("Normal:Normal")
        :Winbl(config.options.diagnostic.transparency)
        :Option("wrap", true)
        :Option("conceallevel", 2)
        :Option("concealcursor", "n")

    vim.schedule(function()
        M.autocmd(current_buffer)
    end)
end

--- Show diagnostic at current cursor position
function M.show()
    refresh_diagnostics()

    if #all_diagnostics == 0 then
        notify.Info("No diagnostics in current buffer")
        return
    end

    local cursor = api.nvim_win_get_cursor(0)
    local cursor_row = cursor[1] - 1
    local cursor_col = cursor[2]

    local found_index = diag_lib.find_diagnostic_at_cursor(
        all_diagnostics,
        cursor_row,
        cursor_col
    )

    if found_index == 0 then
        found_index =
            diag_lib.find_diagnostic_on_line(all_diagnostics, cursor_row)
    end

    if found_index == 0 then
        notify.Info("No diagnostics at current position")
        return
    end

    current_index = found_index
    clean_autocmds()

    show_diagnostic_window(
        all_diagnostics[current_index],
        current_index,
        #all_diagnostics
    )
end

--- Jump to next/prev diagnostic and show float window
--- @param action "prev"|"next"
function M.render(action)
    if action ~= "next" and action ~= "prev" then
        notify.Warn(string.format("diagnostic: unknown action '%s'", action))
        return
    end

    refresh_diagnostics()

    if #all_diagnostics == 0 then
        notify.Info("No diagnostics in current buffer")
        return
    end

    clean_autocmds()

    -- If we have a valid current_index, use it for cycling
    -- Otherwise, find starting position based on cursor
    if current_index >= 1 and current_index <= #all_diagnostics then
        -- Cycle from current index
        if action == "next" then
            current_index = current_index + 1
            if current_index > #all_diagnostics then
                current_index = 1
            end
        else
            current_index = current_index - 1
            if current_index < 1 then
                current_index = #all_diagnostics
            end
        end
    else
        local cursor = api.nvim_win_get_cursor(0)
        local cursor_row = cursor[1] - 1
        local cursor_col = cursor[2]

        if action == "next" then
            local next_index = diag_lib.find_diagnostic_at_or_after(
                all_diagnostics,
                cursor_row,
                cursor_col
            )
            if next_index == 0 then
                next_index = 1
            end
            current_index = next_index
        else
            local prev_index = diag_lib.find_diagnostic_at_or_before(
                all_diagnostics,
                cursor_row,
                cursor_col
            )
            if prev_index == 0 then
                prev_index = #all_diagnostics
            end
            current_index = prev_index
        end
    end

    local diagnostic = all_diagnostics[current_index]
    jump_to_diagnostic(diagnostic)
    show_diagnostic_window(diagnostic, current_index, #all_diagnostics)
end

--- Set up autocmds for auto-closing the diagnostic window
--- @param buffer_id integer original buffer id
function M.autocmd(buffer_id)
    clean_autocmds()

    if
        not api.nvim_buf_is_valid(buffer_id)
        or not (diagnostic_view and diagnostic_view:Valid())
    then
        return
    end

    local group = api.nvim_create_augroup(autocmd_group, { clear = true })
    local float_buffer = diagnostic_view:GetBufID()
    local win_id = diagnostic_view:GetWinID()
    local source_win = api.nvim_get_current_win()
    local cursor = api.nvim_win_get_cursor(source_win)

    api.nvim_create_autocmd("BufEnter", {
        group = group,
        callback = function()
            local cur_buf = api.nvim_get_current_buf()
            if cur_buf == float_buffer then
                return
            end
            if diagnostic_view and diagnostic_view:GetWinID() == win_id then
                diagnostic_view:Destroy()
            end
            current_index = 0
            clean_autocmds()
        end,
    })

    api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI", "InsertEnter" }, {
        buffer = buffer_id,
        group = group,
        callback = function(event)
            -- The jump's delayed CursorMoved must not close its own float.
            if
                event.event ~= "InsertEnter"
                and api.nvim_get_current_win() == source_win
            then
                local position = api.nvim_win_get_cursor(source_win)
                if position[1] == cursor[1] and position[2] == cursor[2] then
                    return
                end
            end
            if diagnostic_view and diagnostic_view:GetWinID() == win_id then
                diagnostic_view:Destroy()
            end
            current_index = 0
            clean_autocmds()
        end,
        desc = tools.command_desc("diagnostic, auto close windows"),
    })

    -- Reset when diagnostics change
    api.nvim_create_autocmd("DiagnosticChanged", {
        buffer = buffer_id,
        group = group,
        callback = function()
            current_buffer = 0
            current_index = 0
        end,
        desc = tools.command_desc("diagnostic, refresh on change"),
    })

    -- 当 buffer 被彻底 wipe 时，销毁悬空 floating，清理状态与 augroup，
    -- 防止下次 nvim 复用同一个 bufnr 时回调到陈旧绑定
    api.nvim_create_autocmd("BufWipeout", {
        buffer = buffer_id,
        group = group,
        callback = function()
            if diagnostic_view and diagnostic_view:Valid() then
                diagnostic_view:Destroy()
            end
            diagnostic_view = nil
            all_diagnostics = {}
            current_buffer = 0
            current_index = 0
            clean_autocmds()
        end,
        desc = tools.command_desc("diagnostic, cleanup on BufWipeout"),
    })
end

return M
