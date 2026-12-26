-- lua/LspUI/hover/init.lua
local api = vim.api
local ClassHover = require("LspUI.layer.hover")
local command = require("LspUI.command")
local config = require("LspUI.config")
local notify = require("LspUI.layer.notify")

local M = {}

-- 是否已初始化
local is_initialized = false
local command_key = "hover"

-- hover 实例
local hover_manager

--- @return ClassHover
local function ensure_manager()
    if not hover_manager then
        hover_manager = ClassHover:New()
    end
    return hover_manager
end

-- 初始化
function M.init()
    if not config.options.hover.enable or is_initialized then
        return
    end

    is_initialized = true

    -- 创建 hover 管理器
    hover_manager = ClassHover:New()

    -- 注册命令
    if config.options.hover.command_enable then
        command.register_command(command_key, M.run, {})
    end
end

-- 反初始化
function M.deinit()
    if not is_initialized then
        return
    end

    is_initialized = false

    if hover_manager then
        hover_manager:Close()
    end

    command.unregister_command(command_key)
end

-- 运行 hover
function M.run()
    if not config.options.hover.enable then
        notify.Info("hover is not enabled!")
        return
    end

    local manager = ensure_manager()

    -- 如果 hover 已存在
    if manager:IsValid() then
        manager:EnterWithLock(function()
            manager:Focus()
            -- 设置高亮
            if manager._view then
                manager._view:Winhl("Normal:Normal")
            end
        end)
        return
    end

    -- 获取当前缓冲区
    local current_buffer = api.nvim_get_current_buf()
    local clients = manager:GetClients(current_buffer)
    if not clients or #clients < 1 then
        notify.Warn("no client supports hover!")
        return
    end

    -- 获取 hover 信息
    manager:GetHovers(clients, current_buffer, function(hover_tuples)
        -- 异步回调期间 buffer 可能已被 wipe 或已切换
        if
            not api.nvim_buf_is_valid(current_buffer)
            or api.nvim_get_current_buf() ~= current_buffer
        then
            return
        end

        if vim.tbl_isempty(hover_tuples) then
            notify.Info("no hover!")
            return
        end

        -- 渲染第一个结果
        manager:Render(hover_tuples[1], #hover_tuples, {
            transparency = config.options.hover.transparency,
        })

        -- 设置键绑定
        manager:SetKeyBindings(config.options.hover.key_binding)

        -- 设置自动命令
        manager:SetAutoCommands(current_buffer)
    end)
end

return M
