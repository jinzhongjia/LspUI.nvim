local api = vim.api
local ClassView = require("LspUI.layer.view")
local config = require("LspUI.config")

--- @class ClassMainView: ClassView
--- @field _old_winbar table 存储每个缓冲区原始的winbar设置
local ClassMainView = {}

setmetatable(ClassMainView, ClassView)
ClassMainView.__index = ClassMainView
ClassMainView._keymap_history = {}
ClassMainView._namespace = api.nvim_create_namespace("LspUI_main")

--- 创建一个新的MainView实例
--- @param createBuf boolean 是否创建新的缓冲区
--- @return ClassMainView
function ClassMainView:New(createBuf)
    --- @type ClassView
    local view = ClassView:New(createBuf)
    local obj = setmetatable(view, self)
    obj._old_winbar = {}
    obj._config = {}
    obj._keymap_history = {}

    -- 注释明确告诉类型系统这是返回ClassMainView
    --- @cast obj ClassMainView

    -- 设置MainView默认配置
    obj._config.relative = "editor"
    -- obj._config.style = ""
    obj._config.border = "rounded"

    -- 设置MainView大小为编辑器大小
    obj:Resize()
    obj:Pos(0, 0)

    return obj
end

--- 渲染MainView，调整窗口大小为编辑器当前大小
--- @return ClassMainView
function ClassMainView:Render()
    -- 设置窗口大小为编辑器当前大小
    self:Resize()

    -- 调用父类的Render方法
    ClassView.Render(self)

    -- 设置zindex为低值，确保在SubView下方
    if self:Valid() then
        api.nvim_win_set_config(self._windowId, { zindex = 50 })
    end

    return self
end

--- 设置winbar
--- @param winbar string
--- @return ClassMainView
function ClassMainView:SetWinbar(winbar)
    if not self:Valid() then
        return self
    end

    api.nvim_set_option_value("winbar", winbar, { win = self._windowId })
    return self
end

--- @param newBuffer integer
--- @return ClassMainView
function ClassMainView:SwitchBuffer(newBuffer)
    if not newBuffer or not api.nvim_buf_is_valid(newBuffer) then
        return self
    end

    -- 清除当前缓冲区的高亮
    if self:Valid() and self._attachBuffer then
        self:ClearHighlight()
    end

    -- 保存当前buffer的winbar（如果存在）
    if self:Valid() and self._attachBuffer then
        -- 查找当前buffer所有的窗口
        for _, win in ipairs(api.nvim_list_wins()) do
            if api.nvim_win_is_valid(win) and win ~= self._windowId then
                local buf = api.nvim_win_get_buf(win)
                if buf == self._attachBuffer then
                    -- 存储原始winbar
                    local original_winbar =
                        api.nvim_get_option_value("winbar", { win = win })
                    if original_winbar and original_winbar ~= "" then
                        self._old_winbar[self._attachBuffer] = original_winbar
                    end
                    break
                end
            end
        end
    end

    -- 调用父类方法切换buffer
    ClassView.SwitchBuffer(self, newBuffer)

    -- 确保缓冲区被加载
    if not api.nvim_buf_is_loaded(newBuffer) then
        vim.fn.bufload(newBuffer)
    end

    -- 触发BufRead事件确保语法高亮
    api.nvim_buf_call(newBuffer, function()
        if api.nvim_get_option_value("filetype", { buf = newBuffer }) == "" then
            vim.cmd("do BufRead")
        end
    end)

    -- 为新buffer应用之前保存的winbar设置（如果有）
    if self:Valid() and self._old_winbar[newBuffer] then
        local winbar = self._old_winbar[newBuffer]
        api.nvim_set_option_value("winbar", winbar, { win = self._windowId })
    end

    return self
end

--- 重写Destroy方法，恢复原始winbar
--- @return ClassMainView
function ClassMainView:Destroy()
    if self:Valid() and self._attachBuffer then
        -- 恢复当前buffer的原始winbar设置
        local current_buf = self._attachBuffer
        if self._old_winbar[current_buf] then
            -- 查找该buffer的所有窗口并恢复winbar
            for _, win in ipairs(api.nvim_list_wins()) do
                if api.nvim_win_is_valid(win) and win ~= self._windowId then
                    local buf = api.nvim_win_get_buf(win)
                    if buf == current_buf then
                        api.nvim_set_option_value(
                            "winbar",
                            self._old_winbar[current_buf],
                            { win = win }
                        )
                    end
                end
            end
        end

        -- 恢复当前buffer的键映射
        if self._keymap_history and self._keymap_history[current_buf] then
            ---@diagnostic disable-next-line: param-type-mismatch
            self:RestoreKeyMappings(current_buf)
        end
    end

    -- 对所有保存的键映射执行恢复
    if self._keymap_history then
        for buf_id, _ in pairs(self._keymap_history) do
            if
                api.nvim_buf_is_valid(buf_id)
                and buf_id ~= self._attachBuffer
            then
                self:RestoreKeyMappings(buf_id)
            end
        end
    end

    -- 调用父类的销毁方法
    ClassView.Destroy(self)
    return self
end

--- 调整MainView大小以适应编辑器大小变化
--- @return ClassMainView
function ClassMainView:Resize()
    local status = api.nvim_get_option_value("laststatus", {})
    local status_height = (
        status >= 2 or (status == 1 and vim.fn.winlayout()[1] ~= "leaf")
    )
            and 1
        or 0
    local width = api.nvim_get_option_value("columns", {})
    -- 从 editor 第 0 行覆盖，包含 tabline；只保留底部实际显示的 UI。
    local height = api.nvim_get_option_value("lines", {})
        - api.nvim_get_option_value("cmdheight", {})
        - status_height

    -- Size 指定内容尺寸，边框占用的格子须从外部尺寸中扣除。
    local border = self._config.border
    if type(border) == "table" and #border > 0 then
        for side = 2, 8, 2 do
            local char = border[(side - 1) % #border + 1]
            if type(char) == "table" then
                char = char[1]
            end
            if char ~= "" then
                if side == 2 or side == 6 then
                    height = height - 1
                else
                    width = width - 1
                end
            end
        end
    elseif type(border) == "string" and border ~= "none" then
        local border_size = border == "shadow" and 1 or 2
        width = width - border_size
        height = height - border_size
    end

    self:Size(width, height)
    return self
end

--- 保存当前缓冲区的按键映射
--- @param buf_id integer 缓冲区ID
--- @return ClassMainView
function ClassMainView:SaveKeyMappings(buf_id)
    if not buf_id or not api.nvim_buf_is_valid(buf_id) then
        return self
    end

    -- 仅在首次接管该 buffer 时保存映射，避免高频 maparg 开销
    if self._keymap_history[buf_id] then
        return self
    end

    local keybinds = {
        config.options.pos_keybind.main.back,
        config.options.pos_keybind.main.hide_secondary,
    }

    local saved = {}
    api.nvim_buf_call(buf_id, function()
        for _, key in ipairs(keybinds) do
            local map_info = vim.fn.maparg(key, "n", false, true)
            -- 只保存 buffer 局部映射，避免把全局映射误写回 buffer 局部映射
            if not vim.tbl_isempty(map_info) and map_info.buffer == 1 then
                saved[key] = map_info
            else
                saved[key] = false
            end
        end
    end)

    self._keymap_history[buf_id] = saved

    return self
end

--- 恢复缓冲区的键映射
--- @param buf_id integer 缓冲区ID
--- @return ClassMainView
function ClassMainView:RestoreKeyMappings(buf_id)
    if
        not buf_id
        or not api.nvim_buf_is_valid(buf_id)
        or not self._keymap_history[buf_id]
    then
        return self
    end

    local saved = self._keymap_history[buf_id]
    api.nvim_buf_call(buf_id, function()
        for key, map_info in pairs(saved) do
            -- 先删除当前 buffer 局部映射
            pcall(api.nvim_buf_del_keymap, buf_id, "n", key)

            -- 如果有原始 buffer 局部映射，则在目标 buffer 上恢复
            if type(map_info) == "table" and not vim.tbl_isempty(map_info) then
                vim.fn.mapset("n", false, map_info)
            end
        end
    end)

    -- 清理存储
    self._keymap_history[buf_id] = nil

    return self
end

--- 清除主视图中的所有高亮
--- @return ClassMainView
function ClassMainView:ClearHighlight()
    if not self:BufValid() then
        return self
    end

    api.nvim_buf_clear_namespace(self._attachBuffer, self._namespace, 0, -1)
    return self
end

--- 在主视图中高亮指定范围
--- @param ranges LspUIRange[] 要高亮的范围数组
--- @param hlGroup string? 高亮组名称，默认为 "Search"
--- @return ClassMainView
function ClassMainView:SetHighlight(ranges, hlGroup)
    if not self:BufValid() then
        return self
    end

    hlGroup = hlGroup or "Search"

    -- 先清除旧的高亮
    self:ClearHighlight()

    local line_count = api.nvim_buf_line_count(self._attachBuffer)
    if line_count == 0 then
        return self
    end

    -- 为每个范围添加高亮
    for _, range in ipairs(ranges) do
        local start_row = math.max(0, range.start.line)
        local end_row = math.min(line_count - 1, range.finish.line)
        for row = start_row, end_row do
            local start_col = 0
            local end_col = -1

            if row == range.start.line then
                start_col = math.max(0, range.start.character)
            end

            if row == range.finish.line then
                end_col = math.max(0, range.finish.character)
            end

            pcall(
                vim.hl.range,
                self._attachBuffer,
                self._namespace,
                hlGroup,
                { row, start_col },
                { row, end_col }
            )
        end
    end

    return self
end

return ClassMainView
