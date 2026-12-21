local api = vim.api

--- @class ClassView
--- @field _windowId integer|nil
--- @field _attachBuffer integer|nil
--- @field _enter boolean
--- @field _config table
--- @field _closeEvent fun()|nil
--- @field _bindedView ClassView|nil 绑定的视图
local ClassView = {
    _windowId = nil,
    _attachBuffer = nil,
    _enter = false,
    _config = {},
    _closeEvent = nil,
    _stop_update = false,
    _bindedView = nil, -- 新增：保存绑定的视图引用
}

ClassView.__index = ClassView

--- @param createBuf boolean
--- @return ClassView
function ClassView:New(createBuf)
    local obj = { _config = {} }
    setmetatable(obj, self) -- 设置元表，使对象继承类的方法
    -- 初始化对象的属性
    if createBuf then
        obj._attachBuffer = api.nvim_create_buf(false, true)
    end
    return obj
end

local function command_desc(desc)
    return "[LspUI]: " .. desc
end

-- 修改 window 绑定的 buffer
--- @param newBuffer integer
--- @return ClassView
function ClassView:SwitchBuffer(newBuffer)
    self._attachBuffer = newBuffer
    if not self:Valid() then
        return self
    end
    api.nvim_win_set_buf(self._windowId, self._attachBuffer)
    return self
end

--- private function, not use
--- @return ClassView
--- @private
function ClassView:update()
    if (not self:Valid()) or self._stop_update then
        return self
    end
    api.nvim_win_set_config(self._windowId, self._config)
    return self
end

--- @return ClassView
function ClassView:Render()
    if not self:Valid() and self:BufValid() then
        self._windowId =
            api.nvim_open_win(self._attachBuffer, self._enter, self._config)
    end
    return self
end

--- @param relative "cursor"|"editor"|"laststatus"|"mouse"|"tabline"|"win"|nil
--- @return ClassView
function ClassView:Relative(relative)
    self._config.relative = relative
    self:update()
    return self
end

-- destroy window
--- @return ClassView
function ClassView:Destroy()
    if not self:Valid() then
        return self
    end

    local win_id = self._windowId
    local close_event = self._closeEvent
    local binded = self._bindedView

    self._windowId = nil
    self._attachBuffer = nil
    self._bindedView = nil

    if close_event then
        pcall(close_event)
    end

    if binded then
        binded._bindedView = nil
        if binded:Valid() then
            binded:Destroy()
        end
    end

    if win_id and api.nvim_win_is_valid(win_id) then
        pcall(api.nvim_win_close, win_id, true)
    end

    return self
end

-- whether the view is valid
--- @return boolean
function ClassView:Valid()
    if not self._windowId then
        return false
    end
    return api.nvim_win_is_valid(self._windowId)
end

-- whether buffer is valid
--- @return boolean
function ClassView:BufValid()
    if not self._attachBuffer then
        return false
    end
    return api.nvim_buf_is_valid(self._attachBuffer)
end

--- @param callback fun()
--- @return ClassView
function ClassView:CloseEvent(callback)
    self._closeEvent = callback
    return self
end

--- @param title string
--- @param pos "left"|"center"|"right"
--- @return ClassView
function ClassView:Title(title, pos)
    self._config.title = title
    self._config.title_pos = pos
    self:update()
    return self
end

--- @param footer string
--- @param pos "left"|"center"|"right"
--- @return ClassView
function ClassView:Footer(footer, pos)
    self._config.footer = footer
    self._config.footer_pos = pos
    self:update()
    return self
end

--- @param focusable boolean
--- @return ClassView
function ClassView:Focusable(focusable)
    self._config.focusable = focusable
    self:update()
    return self
end

--- @param width integer|nil
--- @param height integer|nil
--- @return ClassView
function ClassView:Size(width, height)
    if width then
        if width < 1 then
            width = 1
        end
        self._config.width = width
    end
    if height then
        if height < 1 then
            height = 1
        end
        self._config.height = height
    end
    self:update()
    return self
end

--- @param row number
--- @param col number
--- @return ClassView
function ClassView:Pos(row, col)
    self._config.row = row
    self._config.col = col
    if not self:Valid() then
        return self
    end
    self:update()
    return self
end

--- @param border "none"|"single"|"double"|"rounded"|"solid"|"shadow"|string[]
--- @return ClassView
function ClassView:Border(border)
    if type(border) == "table" then
        assert(#border == 8, "border length must be 8")
    end
    self._config.border = border
    self:update()
    return self
end

--- @param hide boolean
--- @return ClassView
function ClassView:Hide(hide)
    self._config.hide = hide
    self:update()
    return self
end

--- @param  style "minimal"
--- @return ClassView
function ClassView:Style(style)
    self._config.style = style
    self:update()
    return self
end

--- @param anchor "NW"|"NE"|"SW"|"SE"
--- @return ClassView
function ClassView:Anchor(anchor)
    self._config.anchor = anchor
    self:update()
    return self
end

--- @return integer|nil
function ClassView:GetBufID()
    return self._attachBuffer
end

--- @return integer|nil
function ClassView:GetWinID()
    return self._windowId
end

--- @param enter boolean
--- @return ClassView
function ClassView:Enter(enter)
    self._enter = enter
    return self
end

--- @param winhl string
--- @return ClassView
function ClassView:Winhl(winhl)
    if not self:Valid() then
        return self
    end
    api.nvim_set_option_value("winhl", winhl, { win = self._windowId })
    return self
end

--- @param winbl number
--- @return ClassView
function ClassView:Winbl(winbl)
    if not self:Valid() then
        return self
    end
    api.nvim_set_option_value("winbl", winbl, { win = self._windowId })
    return self
end

--- @param callback fun()
--- @return ClassView
function ClassView:Call(callback)
    if not self:Valid() then
        return self
    end
    api.nvim_win_call(self._windowId, callback)
    return self
end

--- @param name string
--- @param value any
--- @return ClassView
function ClassView:Option(name, value)
    if not self:Valid() then
        return self
    end
    api.nvim_set_option_value(name, value, { win = self._windowId })
    return self
end

--- @param name string
--- @param value any
--- @return ClassView
function ClassView:BufOption(name, value)
    if not self:BufValid() then
        return self
    end
    api.nvim_set_option_value(name, value, { buf = self._attachBuffer })
    return self
end

--- @return ClassView
function ClassView:Focus()
    if not self:Valid() then
        return self
    end
    api.nvim_set_current_win(self._windowId)
    return self
end

--- 固定窗口绑定的 buffer
--- @return ClassView
function ClassView:PinBuffer()
    if not self:Valid() then
        return self
    end
    api.nvim_set_option_value("winfixbuf", true, { win = self._windowId })
    return self
end

--- 解除窗口绑定的 buffer 固定
--- @return ClassView
function ClassView:UnPinBuffer()
    if not self:Valid() then
        return self
    end
    api.nvim_set_option_value("winfixbuf", false, { win = self._windowId })
    return self
end

-- 将回调里面的更新操作压缩为依次执行
--- @param cb fun()
--- @return ClassView
function ClassView:Updates(cb)
    self._stop_update = true
    local ok, err = pcall(cb)
    self._stop_update = false
    if not ok then
        error(err)
    end
    self:update()
    return self
end

--- @param start integer
--- @param end_ integer
--- @param content string[]
--- @return ClassView
function ClassView:BufContent(start, end_, content)
    if not self:BufValid() then
        return self
    end
    api.nvim_buf_set_lines(self._attachBuffer, start, end_, true, content)
    return self
end

--- @param cb fun()
--- @return ClassView
function ClassView:BufCall(cb)
    if not self:BufValid() then
        return self
    end

    api.nvim_buf_call(self._attachBuffer, cb)
    return self
end

--- @param mode string
--- @param key string
--- @param cb fun()
--- @param desc string
--- @return ClassView
function ClassView:KeyMap(mode, key, cb, desc)
    if not self:BufValid() then
        return self
    end
    vim.keymap.set(mode, key, cb, {
        buffer = self._attachBuffer,
        nowait = true,
        silent = true,
        desc = command_desc(desc),
    })
    return self
end

--- @param event string|string[]
--- @param group string|integer|nil
--- @param cb fun()
--- @param desc string
--- @return ClassView
function ClassView:BufAutoCmd(event, group, cb, desc)
    if not self:BufValid() then
        return self
    end

    api.nvim_create_autocmd(event, {
        group = group,
        buffer = self._attachBuffer,
        callback = cb,
        desc = command_desc(desc),
    })
    return self
end

-- 添加一个新方法用于绑定视图
--- @param view ClassView 要绑定的视图
--- @return ClassView
function ClassView:BindView(view)
    if not view then
        return self
    end

    -- 建立双向绑定关系（Destroy 会直接处理 _bindedView，避免多层闭包嵌套）
    self._bindedView = view
    view._bindedView = self

    return self
end

--- 隐藏视图（不销毁）
--- @return ClassView
function ClassView:HideView()
    if self:Valid() then
        api.nvim_win_hide(self._windowId)
    end
    return self
end

--- 显示视图（如果已经隐藏）
--- @return ClassView
function ClassView:ShowView()
    -- 如果窗口有效，检查是否被隐藏
    if self:Valid() then
        local win_config = api.nvim_win_get_config(self._windowId)
        if win_config.hide then
            -- 取消隐藏
            api.nvim_win_set_config(self._windowId, { hide = false })
        end
        return self
    end

    -- 窗口无效，尝试重新创建
    if self:BufValid() then
        -- 使用保存的配置重新创建窗口
        self._windowId =
            api.nvim_open_win(self._attachBuffer, self._enter, self._config)
    end

    return self
end

-- 添加到 ClassView
--- 保存当前窗口配置
--- @return ClassView
function ClassView:SaveCurrentConfig()
    if self:Valid() then
        -- 获取当前窗口配置并保存
        local current_config = api.nvim_win_get_config(self._windowId)
        -- 只保存我们需要的属性
        for k, v in pairs(current_config) do
            if type(v) ~= "function" and k ~= "id" and k ~= "win" then
                self._config[k] = v
            end
        end
    end
    return self
end

--- 设置窗口的 z-index
--- @param zindex integer z-index值
--- @return ClassView
function ClassView:SetZIndex(zindex)
    if self:Valid() then
        api.nvim_win_set_config(self._windowId, { zindex = zindex })
    end
    return self
end

return ClassView
