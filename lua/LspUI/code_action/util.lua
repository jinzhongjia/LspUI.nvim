local api, fn = vim.api, vim.fn
local ClassLsp = require("LspUI.layer.lsp")
local ClassView = require("LspUI.layer.view")
local config = require("LspUI.config")
local notify = require("LspUI.layer.notify")
local tools = require("LspUI.layer.tools")

--- @alias action_tuple LspUIActionTuple 兼容旧名（统一定义在 LspUI.layer.lsp）

local M = {}

-- get all valid clients for code action
--- @param buffer_id integer
--- @return vim.lsp.Client[]|nil clients array or nil
function M.get_clients(buffer_id)
    return ClassLsp:GetCodeActionClients(buffer_id)
end

-- make range params
--- @param buffer_id integer
--- @param offset_encoding string
--- @return lsp.CodeActionParams params
--- @return boolean is_visual
function M.get_range_params(buffer_id, offset_encoding)
    local client = { offset_encoding = offset_encoding }
    return ClassLsp:MakeCodeActionParams(buffer_id, client)
end

-- get action tuples
--- @param clients vim.lsp.Client[]
--- @param params lsp.CodeActionParams
--- @param buffer_id integer
--- @param is_visual boolean
--- @param callback fun(action_tuples: LspUIActionTuple[])
function M.get_action_tuples(clients, params, buffer_id, is_visual, callback)
    local options = {
        is_visual = is_visual,
        skip_registered = false,
        skip_gitsigns = false,
    }

    ClassLsp:RequestCodeActions(buffer_id, params, callback, options)
end

-- choice action tuple
--- @param action_tuple action_tuple
local function choice_action_tuple(action_tuple)
    -- menu 弹出期间源 buffer 可能被外部 wipe（git stash pop / :bwipe 等）
    if
        action_tuple.buffer_id
        and not api.nvim_buf_is_valid(action_tuple.buffer_id)
    then
        notify.Warn("buffer was closed before code action could be applied")
        return
    end

    local success, err = ClassLsp:ExecCodeAction(action_tuple)
    if not success then
        notify.Warn(err)
    end
end

--- @param view ClassView
--- @param action_tuples action_tuple[]
local function keybinding_autocmd(view, action_tuples)
    -- keybind
    view:KeyMap("n", config.options.code_action.key_binding.next, function()
        local win_id = view:GetWinID()
        if not win_id or not api.nvim_win_is_valid(win_id) then
            return
        end
        local lnum = api.nvim_win_get_cursor(win_id)[1]
        if lnum == #action_tuples then
            api.nvim_win_set_cursor(win_id, { 1, 1 })
            return
        end

        api.nvim_win_set_cursor(win_id, { lnum + 1, 1 })
    end, "go to next action")

    view:KeyMap("n", config.options.code_action.key_binding.prev, function()
        local win_id = view:GetWinID()
        if not win_id or not api.nvim_win_is_valid(win_id) then
            return
        end
        local lnum = api.nvim_win_get_cursor(win_id)[1]
        if lnum == 1 then
            api.nvim_win_set_cursor(win_id, { #action_tuples, 1 })
            return
        end

        api.nvim_win_set_cursor(win_id, { lnum - 1, 1 })
    end, "go to prev action")

    view:KeyMap("n", config.options.code_action.key_binding.quit, function()
        view:Destroy()
    end, "quit code_action")

    view:KeyMap("n", config.options.code_action.key_binding.exec, function()
        local win_id = view:GetWinID()
        if not win_id or not api.nvim_win_is_valid(win_id) then
            return
        end
        local action_tuple_index = api.nvim_win_get_cursor(win_id)[1]
        local action_tuple = action_tuples[action_tuple_index]
        if not action_tuple then
            notify.Warn("invalid code action selection")
            return
        end
        view:Destroy()
        choice_action_tuple(action_tuple)
    end, "execute a code action")

    -- number keys exec action
    for action_tuple_index, action_tuple in ipairs(action_tuples) do
        -- stylua: ignore
        local desc = string.format("exec action with number key [%d]", action_tuple_index)
        view:KeyMap("n", tostring(action_tuple_index), function()
            view:Destroy()
            choice_action_tuple(action_tuple)
        end, desc)
    end

    view:BufAutoCmd("CursorMoved", nil, function()
        local win_id = view:GetWinID()
        if not win_id or not api.nvim_win_is_valid(win_id) then
            return
        end
        local cursor = api.nvim_win_get_cursor(win_id)
        if cursor[2] ~= 1 then
            api.nvim_win_set_cursor(win_id, { cursor[1], 1 })
        end
    end, "lock the cursor")

    view:BufAutoCmd("WinLeave", nil, function()
        view:Destroy()
    end, "code action auto close window when focus leave")
end

-- render the menu for the code actions
--- @param action_tuples action_tuple[]
function M.render(action_tuples)
    if vim.tbl_isempty(action_tuples) then
        notify.Info("no code action!")
        return
    end

    local contents = {}
    local title = "code_action"
    local max_width = fn.strdisplaywidth(title) + 2

    for index, action_tuple in ipairs(action_tuples) do
        local action_title = ""
        if action_tuple.action.title then
            local clean_title = action_tuple.action.title:gsub("[\r\n]+", " ")
            action_title = string.format("[%d] %s", index, clean_title)
            --- @type integer
            local action_title_len = fn.strdisplaywidth(action_title)
            max_width = math.max(max_width, action_title_len)
        end
        table.insert(contents, action_title)
    end

    local width =
        math.min(max_width + 1, math.max(10, tools.get_max_width() - 4))
    -- max height should be 10, TODO: maybe this number should be set by user
    local height = #contents > 10 and 10 or #contents

    local view = ClassView
        :New(true)
        :BufContent(0, -1, contents)
        :BufOption("filetype", "LspUI-code_action")
        :BufOption("modifiable", false)
        :BufOption("bufhidden", "wipe")
        :Size(width, height)
        :Enter(true)
        :Anchor("NW")
        :Border(config.options.code_action.border)
        :Focusable(true)
        :Relative("cursor")
        :Pos(1, 1)
        :Style("minimal")
        :Title(title, "right")
        -- render
        :Render()
        :Winhl("Normal:Normal")
        :Winbl(config.options.code_action.transparency)

    ---@diagnostic disable-next-line: param-type-mismatch
    keybinding_autocmd(view, action_tuples)
end

return M
