local fn, api = vim.fn, vim.api
local ClassLsp = require("LspUI.layer.lsp")
local config = require("LspUI.config")
local global = require("LspUI.global")
local tools = require("LspUI.layer.tools")

local M = {}

local autogroup_name = "Lspui_lightBulb"

-- get all valid clients for lightbulb
--- @param buffer_id integer
--- @return vim.lsp.Client[]|nil clients array or nil
function M.get_clients(buffer_id)
    return ClassLsp:GetCodeActionClients(buffer_id)
end

-- render sign
--- @param buffer_id integer buffer's id
--- @param line integer the line number, and this will be set as sign id
--- @return integer? sign_identifier sign's identifier, -1 means failing
function M.render(buffer_id, line)
    if not api.nvim_buf_is_valid(buffer_id) then
        return
    end
    return fn.sign_place(
        line,
        global.lightbulb.sign_group,
        global.lightbulb.sign_name,
        buffer_id,
        {
            lnum = line,
        }
    )
end

-- clear sign
--- @param buffer_id integer? buffer's id, if nil, clear all buffers
function M.clear_render(buffer_id)
    if buffer_id then
        if not api.nvim_buf_is_valid(buffer_id) then
            return
        end
        fn.sign_unplace(global.lightbulb.sign_group, { buffer = buffer_id })
    else
        fn.sign_unplace(global.lightbulb.sign_group)
    end
end

-- register the sign
-- note: this func only can be called once!
function M.register_sign()
    fn.sign_define(
        global.lightbulb.sign_name,
        { text = config.options.lightbulb.icon }
    )
end

-- unregister the sign
function M.unregister_sign()
    if #fn.sign_getdefined(global.lightbulb.sign_name) > 0 then
        fn.sign_undefine(global.lightbulb.sign_name)
    end
end

-- this function will request all lsp clients
--- @param buffer_id integer buffer's id
--- @param callback fun(has_action: boolean) 是否有可用 code action 的回调
function M.request(buffer_id, callback)
    -- this buffer id maybe invalid
    if not api.nvim_buf_is_valid(buffer_id) then
        return
    end
    -- when switch buffer too quickly, window will be not correct
    -- maybe this problem is caused by neovim event loop
    if buffer_id ~= api.nvim_win_get_buf(api.nvim_get_current_win()) then
        return
    end

    -- 减少计算量，使用一次性回调
    local __callback = tools.exec_once(callback)

    -- 创建参数
    local params = ClassLsp:MakeCodeActionParams(buffer_id)

    -- 使用轻量级选项请求代码操作
    local options = {
        skip_lsp = false, -- 包括LSP服务器操作
        skip_registered = false, -- 包括注册的操作
        skip_gitsigns = false, -- 包括gitsigns操作
    }

    ClassLsp:RequestCodeActions(buffer_id, params, function(action_tuples)
        -- 如果发现任何代码操作，显示灯泡
        __callback(#action_tuples > 0)
    end, options)
end

--- 为指定 buffer 构造 lightbulb 的（可能防抖的）请求函数
--- @param buffer_id integer
--- @return fun() func 调用即触发一次 code_action 检查
--- @return fun()? cleanup 防抖 timer 的清理函数；未启用防抖时为 nil
local function debounce_func(buffer_id)
    local func = function()
        if
            not api.nvim_buf_is_valid(buffer_id)
            or api.nvim_get_current_buf() ~= buffer_id
            or api.nvim_get_mode().mode:match("^[iR]")
        then
            return
        end
        local request_line = api.nvim_win_get_cursor(0)[1]
        M.request(buffer_id, function(result)
            if
                not api.nvim_buf_is_valid(buffer_id)
                or api.nvim_get_current_buf() ~= buffer_id
                or api.nvim_get_mode().mode:match("^[iR]")
            then
                return
            end
            M.clear_render(buffer_id)
            if result and api.nvim_win_get_cursor(0)[1] == request_line then
                M.render(buffer_id, request_line)
            end
        end)
    end

    local debounce_time = config.options.lightbulb.debounce
    if not debounce_time then
        return func, nil
    end
    local delay = (debounce_time == true) and 250 or math.floor(debounce_time)
    return tools.debounce(func, delay)
end

-- 存储每个 buffer 的清理函数和 augroup id
--- @type table<integer, fun()>
local buffer_cleanups = {}
--- @type table<integer, integer>
local buffer_groups = {}

--- 注册全局 LspAttach 监听 + 每 buffer 的 CursorHold/InsertEnter/BufDelete/BufWipeout autocmd
function M.autocmd()
    local lightbulb_group =
        api.nvim_create_augroup(autogroup_name, { clear = true })

    local function _tmp(args)
        local current_buffer = args and args.buf or api.nvim_get_current_buf()
        if not api.nvim_buf_is_valid(current_buffer) then
            return
        end
        local group_id = api.nvim_create_augroup(
            "Lspui_lightBulb_" .. tostring(current_buffer),
            { clear = true }
        )
        buffer_groups[current_buffer] = group_id

        local new_func, cleanup = debounce_func(current_buffer)

        -- 先清理旧的 debounce timer（防止 LspAttach 多次触发导致泄漏）
        if buffer_cleanups[current_buffer] then
            buffer_cleanups[current_buffer]()
        end

        -- 保存清理函数
        if cleanup then
            buffer_cleanups[current_buffer] = cleanup
        end

        api.nvim_create_autocmd({ "CursorHold" }, {
            group = group_id,
            buffer = current_buffer,
            callback = vim.schedule_wrap(new_func),
            desc = tools.command_desc("Lightbulb update when CursorHold"),
        })

        api.nvim_create_autocmd({ "InsertEnter", "WinLeave" }, {
            group = group_id,
            buffer = current_buffer,
            callback = function()
                if buffer_cleanups[current_buffer] then
                    buffer_cleanups[current_buffer]()
                end
                M.clear_render(current_buffer)
            end,
            desc = tools.command_desc("Lightbulb update when InsertEnter"),
        })

        api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
            group = group_id,
            buffer = current_buffer,
            callback = function()
                -- 清理防抖计时器
                if buffer_cleanups[current_buffer] then
                    buffer_cleanups[current_buffer]()
                    buffer_cleanups[current_buffer] = nil
                end
                buffer_groups[current_buffer] = nil
                pcall(api.nvim_del_augroup_by_id, group_id)
            end,
            desc = tools.command_desc(
                "Lightbulb delete autocmd when BufDelete"
            ),
        })
    end

    -- here is just no cache option
    api.nvim_create_autocmd("LspAttach", {
        group = lightbulb_group,
        callback = _tmp,
        desc = tools.command_desc("Lsp attach lightbulb cmd"),
    })
end

--- 反注册：清理所有 buffer 的防抖 timer，删除所有 autogroup 并清除 sign
function M.un_autocmd()
    -- 清理所有 buffer 的防抖计时器
    for _, cleanup in pairs(buffer_cleanups) do
        if cleanup then
            cleanup()
        end
    end
    buffer_cleanups = {}

    for _, group_id in pairs(buffer_groups) do
        pcall(api.nvim_del_augroup_by_id, group_id)
    end
    buffer_groups = {}

    M.clear_render()
    pcall(api.nvim_del_augroup_by_name, autogroup_name)
end

return M
