local api = vim.api
local ClassLsp = require("LspUI.layer.lsp")
local ClassMainView = require("LspUI.layer.main_view")
local ClassSubView = require("LspUI.layer.sub_view")
local config = require("LspUI.config")
local jump_history = require("LspUI.layer.jump_history")
local lib_path = require("LspUI.lib.path")
local notify = require("LspUI.layer.notify")
local search = require("LspUI.layer.search")
local tools = require("LspUI.layer.tools")

-- 模块级命名空间（稳定 id，避免在热路径反复 nvim_create_namespace）
local ns_directory = api.nvim_create_namespace("LspUISubView")
local ns_path_extmarks = api.nvim_create_namespace("LspUIPathExtmarks")
local ns_source_highlight = api.nvim_create_namespace("LspUI_source_highlight")

-- 折叠图标（▼/▶ 都是 3 字节 UTF-8，可以用 nvim_buf_set_text 字节级原地替换）
local ICON_OPEN = "\u{25BC}" -- ▼
local ICON_FOLDED = "\u{25B6}" -- ▶
local ICON_BYTE_LEN = 3

--- 将光标坐标钳制到目标 buffer 的合法范围内
---@param buf integer
---@param line integer 1-based 行号
---@param col integer 0-based 列号
---@return integer, integer
local function clamp_cursor(buf, line, col)
    if not buf or not api.nvim_buf_is_valid(buf) then
        return math.max(1, line), math.max(0, col)
    end
    local line_count = math.max(1, api.nvim_buf_line_count(buf))
    local safe_line = math.min(math.max(1, line), line_count)
    local line_text = api.nvim_buf_get_lines(
        buf,
        safe_line - 1,
        safe_line,
        false
    )[1] or ""
    local safe_col = math.min(math.max(0, col), #line_text)
    return safe_line, safe_col
end

---@class LspUIVirtualScrollState
---@field enabled boolean 是否启用虚拟滚动
---@field threshold integer 触发虚拟滚动的文件数阈值
---@field chunk_size integer 每次加载的文件数
---@field load_more_threshold integer 距离底部多少行触发加载
---@field loaded_file_count integer 已加载文件数（普通模式）
---@field total_file_count integer 总文件数
---@field uri_list string[] 排序后的全部 URI（普通模式）
---@field uri_to_index table<string, integer> URI -> 索引的反向映射
---@field is_loading boolean 是否正在加载（防止重入）
---@field search_mode boolean 是否进入搜索过滤模式
---@field matched_uri_list string[] 匹配的 URI 列表（搜索过滤模式）
---@field loaded_match_count integer 已加载匹配数
---@field total_match_count integer 总匹配数

---@class LspUILineMapEntry
---@field uri string
---@field range LspUIRange? nil 表示文件标题行

---@alias LspUILineMap table<integer, LspUILineMapEntry>

---@class LspUICurrentItem
---@field uri string
---@field buffer_id integer
---@field range LspUIRange?
---@field is_file_header boolean? 当前是否停在文件标题行

---@class ClassController
---@field _lsp ClassLsp
---@field _mainView ClassMainView
---@field _subView ClassSubView
---@field _current_item LspUICurrentItem
---@field origin_win integer?
---@field _search_state SearchState
---@field _virtual_scroll LspUIVirtualScrollState
---@field _jump_history_state JumpHistoryState
---@field _original_winbar string?
---@field _line_map LspUILineMap 行号到 URI 和 range 的映射表（性能优化：O(1) 查找）
---@field _debounce_delay integer 防抖延迟（毫秒）
---@field _debounced_cursor_moved fun()? 防抖后的光标移动处理器
---@field _debounce_cleanup fun()? 防抖 timer 清理函数
---@field _current_method_name string? 当前 LSP 方法名（用于 jump history 记录）
local controller_singleton = nil

local ClassController = {
    ---@diagnostic disable-next-line: assign-type-mismatch
    _lsp = nil,
    ---@diagnostic disable-next-line: assign-type-mismatch
    _mainView = nil,
    ---@diagnostic disable-next-line: assign-type-mismatch
    _subView = nil,
    _current_item = {},
    _debounce_delay = 100, -- 100ms 的防抖延迟
    _search_state = nil, -- 搜索状态
    _jump_history_state = nil, -- 跳转历史状态
    _current_method_name = nil, -- 当前 LSP 方法名
    _virtual_scroll = nil, -- 虚拟滚动状态（在构造函数中初始化）
    _line_map = {}, -- 行号映射表（在构造函数中初始化）
}

ClassController.__index = ClassController

--- 获取全局控制器实例
--- @param create_if_missing boolean? 是否在不存在时创建实例，默认为 true
--- @return ClassController?
function ClassController.GetInstance(create_if_missing)
    if controller_singleton == nil and create_if_missing ~= false then
        controller_singleton = ClassController:New()
    end
    return controller_singleton
end

--- 重置全局控制器实例
function ClassController.ResetInstance()
    controller_singleton = nil
end

--- 判断控制器是否仍然活跃（任一视图存在即可）
--- @return boolean
function ClassController:IsActive()
    if not self then
        return false
    end
    if self._mainView and self._mainView:Valid() then
        return true
    end
    if self._subView and self._subView:Valid() then
        return true
    end
    return false
end

--- 统计总文件数和总行数
---@param data LspUIPositionWrap LSP 数据
---@return integer file_count
---@return integer total_lines 全部展开后的行数
local function count_items(data)
    local file_count = 0
    local total_lines = 0

    for _, item in pairs(data) do
        file_count = file_count + 1
        total_lines = total_lines + 1 -- 文件标题行

        if not item.fold then
            total_lines = total_lines + #item.range -- 代码行
        end
    end

    return file_count, total_lines
end

--- 收集 data 的 URI 并按字母序排序（与 SubView 渲染顺序保持一致）
---@param data table<string, any>
---@return string[]
local function sort_uris(data)
    local uris = {}
    for uri in pairs(data) do
        table.insert(uris, uri)
    end
    table.sort(uris)
    return uris
end

---@return ClassController
function ClassController:New()
    -- 每次调用都创建新实例（修复单例状态污染问题）
    local obj = {}
    setmetatable(obj, self)

    obj._lsp = ClassLsp:New()
    obj._mainView = ClassMainView:New(false)
    obj._subView = ClassSubView:New(true)
    obj._search_state = search.new_state() -- 初始化搜索状态
    obj._line_map = {} -- 初始化行号映射表

    -- 初始化跳转历史（使用配置）
    local history_config = config.options.jump_history or {}
    local max_size = history_config.max_size or 50
    obj._jump_history_state = jump_history.new_state(max_size)
    obj._jump_history_state.enabled = history_config.enable ~= false

    -- 初始化虚拟滚动状态（使用配置）
    local vs_config = config.options.virtual_scroll or {}
    obj._virtual_scroll = {
        enabled = false,
        threshold = vs_config.threshold or 500,
        chunk_size = vs_config.chunk_size or 200,
        loaded_file_count = 0,
        total_file_count = 0,
        load_more_threshold = vs_config.load_more_threshold or 50,
        uri_list = {},
        uri_to_index = {}, -- URI 到索引的反向映射（性能优化）
        is_loading = false,
        -- 搜索过滤模式
        search_mode = false, -- 是否在搜索过滤模式
        matched_uri_list = {}, -- 匹配的 URI 列表（有序）
        loaded_match_count = 0, -- 已加载的匹配数
        total_match_count = 0, -- 总匹配数
    }

    api.nvim_create_augroup("LspUI_SubView", { clear = true })

    api.nvim_create_augroup("LspUI_AutoClose", { clear = true })

    obj._debounced_cursor_moved, obj._debounce_cleanup = tools.debounce(
        function()
            if obj._subView:Valid() then
                obj:_onCursorMoved()
            end
        end,
        obj._debounce_delay
    )

    return obj
end

--- 取按字母序排序后第一个 URI 对应的 buffer_id（用于 MainView 初始 buffer）
---@private
---@return integer?
function ClassController:_firstSortedBuffer()
    local lsp_data = self._lsp:GetData()
    if not lsp_data or vim.tbl_isempty(lsp_data) then
        return nil
    end
    local uris = sort_uris(lsp_data)
    if #uris == 0 then
        return nil
    end
    return lsp_data[uris[1]].buffer_id
end

--- 限制 SubView 高度不超过屏幕高度
---@private
---@param height integer 原始高度
---@return integer 限制后的高度
function ClassController:_limitSubViewHeight(height)
    local max_height = api.nvim_get_option_value("lines", {}) - 3
    if height > max_height then
        return max_height
    end
    return height
end

---@private
---@return integer width, integer height
function ClassController:_generateSubViewContent()
    local data = self._lsp:GetData()
    local bufId = self._subView:GetBufID()

    if not bufId or not api.nvim_buf_is_valid(bufId) then
        bufId = api.nvim_create_buf(false, true)
        self._subView:SwitchBuffer(bufId)
    end

    -- 统计文件数量
    local file_count, _ = count_items(data)

    -- 判断是否需要启用虚拟滚动
    local use_virtual_scroll = file_count > self._virtual_scroll.threshold

    if use_virtual_scroll then
        return self:_generateSubViewContentVirtual(data, bufId, file_count)
    else
        return self:_generateSubViewContentFull(data, bufId)
    end
end

--- 完整渲染（小列表）
---@private
---@param data LspUIPositionWrap
---@param bufId integer
---@return integer width, integer height
function ClassController:_generateSubViewContentFull(data, bufId)
    -- 禁用虚拟滚动
    self._virtual_scroll.enabled = false

    -- 直接调用渲染函数
    return self:_renderSubViewData(data, bufId)
end

--- 虚拟渲染（大列表，分批加载）
---@private
---@param data LspUIPositionWrap
---@param bufId integer
---@param total_file_count integer
---@return integer width, integer height
function ClassController:_generateSubViewContentVirtual(
    data,
    bufId,
    total_file_count
)
    -- 启用虚拟滚动
    self._virtual_scroll.enabled = true
    self._virtual_scroll.total_file_count = total_file_count

    -- 获取有序的 URI 列表
    local uri_list = sort_uris(data)
    self._virtual_scroll.uri_list = uri_list

    -- 创建 URI 到 index 的反向映射（性能优化：O(1) 查找）
    local uri_to_index = {}
    for i, uri in ipairs(uri_list) do
        uri_to_index[uri] = i
    end
    self._virtual_scroll.uri_to_index = uri_to_index

    -- 初始只加载前 chunk_size 个文件
    local chunk_size = self._virtual_scroll.chunk_size
    local end_idx = math.min(chunk_size, total_file_count)

    -- 切片数据（保持顺序）
    local sliced_data = {}
    local ordered_uris = {}
    for i = 1, end_idx do
        local uri = uri_list[i]
        sliced_data[uri] = data[uri]
        table.insert(ordered_uris, uri)
    end

    -- 调用完整渲染函数渲染切片数据（传递有序 URI 列表）
    local width, height =
        self:_renderSubViewData(sliced_data, bufId, ordered_uris)

    -- 添加"加载更多"提示
    if end_idx < total_file_count then
        local remaining = total_file_count - end_idx
        api.nvim_set_option_value("modifiable", true, { buf = bufId })
        api.nvim_buf_set_lines(bufId, -1, -1, false, {
            "",
            string.format(
                "... (%d more files, scroll down to load)",
                remaining
            ),
        })
        api.nvim_set_option_value("modifiable", false, { buf = bufId })
        height = height + 2
    end

    self._virtual_scroll.loaded_file_count = end_idx

    return width, height
end

--- @class LspUIPathExtmark
--- @field line integer 0-indexed 行号
--- @field text string 显示文本
--- @field hl_group string 高亮组

--- 生成内容数据（共用逻辑，被渲染和追加函数调用）
---@private
---@param data LspUIPositionWrap LSP 数据
---@param start_line_offset integer 起始行偏移（用于计算行号）
---@param ordered_uris string[]? 可选的有序 URI 列表，如果提供则使用，否则自动排序
---@return string[] content 内容行
---@return integer[] hl_lines 标题行 1-indexed 行号列表
---@return LspUIPathExtmark[] extmarks 标题行末尾路径提示
---@return table<string, LspUISyntaxRegion[]> syntax_regions 按 filetype 分组的代码行 syntax 区域
---@return integer max_width 标题行的最大显示宽度
function ClassController:_generateContentForData(
    data,
    start_line_offset,
    ordered_uris
)
    local content = {}
    local hl_lines = {}
    local extmarks = {}
    local syntax_regions = {}
    local max_width = 0

    -- 只在初始渲染时清空映射表（start_line_offset == 0）
    -- 虚拟滚动追加时保留已有映射，累加新映射
    if start_line_offset == 0 then
        self._line_map = {}
    end

    -- Detect Windows platform once for path normalization
    local is_windows = vim.fn.has("win32") == 1

    local raw_cwd = vim.fn.getcwd()
    local norm_cwd = lib_path.normalize_path(raw_cwd, is_windows)

    -- 如果没有提供有序列表，则对 URI 进行排序以确保一致的顺序
    local sorted_uris = ordered_uris or sort_uris(data)

    -- 生成内容（按排序后的顺序遍历）
    for _, uri in ipairs(sorted_uris) do
        local item = data[uri]
        local file_full_name = vim.uri_to_fname(uri)
        local file_name = vim.fn.fnamemodify(file_full_name, ":t")

        local rel_path = ""
        local relative = lib_path.get_relative_path_with_norm_cwd(
            file_full_name,
            raw_cwd,
            norm_cwd,
            is_windows
        )

        if relative then
            rel_path = lib_path.format_relative_display(relative)
        else
            rel_path = lib_path.format_absolute_display(file_full_name)
        end

        local file_fmt =
            string.format(" %s %s", item.fold and "▶" or "▼", file_name)
        table.insert(content, file_fmt)
        table.insert(hl_lines, start_line_offset + #content)

        if rel_path ~= "" then
            table.insert(extmarks, {
                line = start_line_offset + #content - 1,
                text = rel_path,
                hl_group = "Comment",
            })
        end

        local file_fmt_len = api.nvim_strwidth(file_fmt)
        if file_fmt_len > max_width then
            max_width = file_fmt_len
        end

        -- 为文件标题行建立映射（range 为 nil 表示这是文件标题行）
        local title_line_num = start_line_offset + #content
        self._line_map[title_line_num] = {
            uri = uri,
            range = nil,
        }

        -- 折叠状态下不需要处理代码行（避免无谓的 bufload + 字符串操作）
        if not item.fold then
            local filetype = tools.detect_filetype(file_full_name)
            local uri_rows = {}
            for _, range in ipairs(item.range) do
                table.insert(uri_rows, range.start.line)
            end

            local lines = tools.GetUriLines(item.buffer_id, uri, uri_rows)

            if filetype ~= "" and not syntax_regions[filetype] then
                syntax_regions[filetype] = {}
            end

            for range_index, row in ipairs(uri_rows) do
                local original_line = lines[row] or ""
                local code_fmt = string.format("   %s", vim.trim(original_line))
                table.insert(content, code_fmt)

                local code_line_num = start_line_offset + #content
                if item.range[range_index] then
                    self._line_map[code_line_num] = {
                        uri = uri,
                        range = item.range[range_index],
                    }
                end

                if filetype ~= "" then
                    local leading_spaces = 0
                    if #original_line > 0 then
                        local first_non_space = original_line:find("%S")
                        if first_non_space then
                            leading_spaces = first_non_space - 1
                        else
                            leading_spaces = #original_line
                        end
                    end

                    table.insert(syntax_regions[filetype], {
                        line = start_line_offset + #content - 1,
                        col_start = 3,
                        col_end = #code_fmt,
                        source_buf = item.buffer_id,
                        source_line = row,
                        source_col_offset = leading_spaces,
                    })
                end
            end
        end
    end

    return content, hl_lines, extmarks, syntax_regions, max_width
end

--- 渲染数据到 SubView（核心渲染逻辑，被完整渲染和虚拟渲染共用）
---@private
---@param data LspUIPositionWrap LSP 数据
---@param bufId integer Buffer ID
---@param ordered_uris string[]? 可选的有序 URI 列表
---@return integer width
---@return integer height
function ClassController:_renderSubViewData(data, bufId, ordered_uris)
    -- 允许修改缓冲区
    api.nvim_set_option_value("modifiable", true, { buf = bufId })

    -- 清理旧的语法高亮，避免残留
    if self._subView then
        self._subView:ClearSyntaxHighlight()
    end

    -- 设置文件类型
    local method = self._lsp:GetMethod()
    api.nvim_set_option_value(
        "filetype",
        string.format("LspUI-%s", method.name),
        { buf = bufId }
    )

    -- 生成内容
    local content, hl_lines, extmarks, syntax_regions, max_width =
        self:_generateContentForData(data, 0, ordered_uris)

    -- 设置内容（替换整个 buffer 会清掉旧 extmarks）
    api.nvim_buf_set_lines(bufId, 0, -1, true, content)

    -- 直接复用已计算好的高亮信息，避免再次遍历 _line_map
    self:_applyGeneratedHighlights(bufId, content, 0, hl_lines, extmarks)
    self._subView:ApplySyntaxHighlight(syntax_regions)

    -- 禁止修改
    api.nvim_set_option_value("modifiable", false, { buf = bufId })

    -- 计算适当的宽度
    local res_width = max_width + 2 > 30 and 30 or max_width + 2
    local max_columns =
        math.floor(api.nvim_get_option_value("columns", {}) * 0.3)

    if max_columns > res_width then
        res_width = max_columns
    end

    return res_width, #content + 1
end

--- 把 _generateContentForData 返回的 hl_lines / extmarks 应用到 buffer
---@private
---@param bufId integer Buffer ID
---@param content string[] 当前批次生成的行（用于查 #line_content）
---@param start_line integer extmark 行号是绝对值，content 是相对的；用 start_line 做转换
---@param hl_lines integer[] 1-indexed 标题行号
---@param extmarks LspUIPathExtmark[]
function ClassController:_applyGeneratedHighlights(
    bufId,
    content,
    start_line,
    hl_lines,
    extmarks
)
    local user_priority = vim.hl.priorities.user
    for _, lnum in ipairs(hl_lines) do
        vim.hl.range(
            bufId,
            ns_directory,
            "Directory",
            { lnum - 1, 3 },
            { lnum - 1, -1 },
            { priority = user_priority }
        )
    end

    for _, mark in ipairs(extmarks) do
        local relative_line = mark.line - start_line + 1
        local line_content = content[relative_line] or ""
        api.nvim_buf_set_extmark(
            bufId,
            ns_path_extmarks,
            mark.line,
            #line_content,
            {
                virt_text = { { mark.text, mark.hl_group } },
                virt_text_pos = "eol",
            }
        )
    end
end

---@private
function ClassController:_setupSubViewKeyBindings()
    local buf = self._subView:GetBufID()
    if not buf then
        return
    end

    -- 防止重复注册 autocmd：每次重新绑定前先清理当前 buffer 下的组
    pcall(api.nvim_clear_autocmds, {
        group = "LspUI_SubView",
        buffer = buf,
    })

    local keyBindings = {
        [config.options.pos_keybind.secondary.jump] = function()
            self:ActionJump()
        end,
        [config.options.pos_keybind.secondary.jump_tab] = function()
            self:ActionJump("tabe")
        end,
        [config.options.pos_keybind.secondary.jump_split] = function()
            self:ActionJump("split")
        end,
        [config.options.pos_keybind.secondary.jump_vsplit] = function()
            self:ActionJump("vsplit")
        end,
        [config.options.pos_keybind.secondary.toggle_fold] = function()
            self:ActionToggleFold()
        end,
        [config.options.pos_keybind.secondary.next_entry] = function()
            self:ActionNextEntry()
        end,
        [config.options.pos_keybind.secondary.prev_entry] = function()
            self:ActionPrevEntry()
        end,
        [config.options.pos_keybind.secondary.quit] = function()
            self:ActionQuit()
        end,
        [config.options.pos_keybind.secondary.hide_main] = function()
            self:ActionToggleMainView()
        end,
        [config.options.pos_keybind.secondary.fold_all] = function()
            self:ActionFoldAll(true)
        end,
        [config.options.pos_keybind.secondary.expand_all] = function()
            self:ActionFoldAll(false)
        end,
        [config.options.pos_keybind.secondary.enter] = function()
            self:ActionEnterMainView()
        end,
        -- 搜索功能键绑定
        ["/"] = function()
            self:ActionSearch()
        end,
        ["n"] = function()
            self:ActionSearchNext()
        end,
        ["N"] = function()
            self:ActionSearchPrev()
        end,
        ["<ESC>"] = function()
            -- ESC 只在搜索启用时清除搜索，否则不做任何操作
            if self._search_state.enabled then
                self:ActionClearSearch()
            end
        end,
    }

    for key, callback in pairs(keyBindings) do
        vim.keymap.set("n", key, callback, {
            buffer = buf,
            nowait = true,
            silent = true,
        })
    end

    -- 设置光标移动事件
    self._subView:BufAutoCmd("CursorMoved", "LspUI_SubView", function()
        self:_debouncedCursorMoved()
    end, "跟踪光标移动")
end

---@private
function ClassController:_setupMainViewKeyBindings()
    local buf = self._mainView:GetBufID()
    if not buf then
        return
    end
    self._mainView:SaveKeyMappings(buf)

    local keyBindings = {
        [config.options.pos_keybind.main.back] = function()
            self:ActionBackToSubView()
        end,
        [config.options.pos_keybind.main.hide_secondary] = function()
            self:ActionToggleSubView()
        end,
    }

    for key, callback in pairs(keyBindings) do
        vim.keymap.set("n", key, callback, {
            buffer = buf,
            nowait = true,
            silent = true,
        })
    end
end

---@private
function ClassController:_onCursorMoved()
    local lnum = vim.fn.line(".")
    local uri, range = self:_getLspPositionByLnum(lnum)

    if not uri then
        return
    end

    -- 如果选中项没有变化，跳过后续重操作
    local prev = self._current_item
    if prev and prev.uri == uri then
        local prev_range = prev.range
        local same_range = false

        if prev_range == nil and range == nil then
            same_range = true
        elseif prev_range and range then
            same_range = prev_range.start.line == range.start.line
                and prev_range.start.character == range.start.character
                and prev_range.finish.line == range.finish.line
                and prev_range.finish.character == range.finish.character
        end

        if same_range then
            if self._virtual_scroll.enabled then
                self:_checkAndLoadMore()
            end
            return
        end
    end

    -- 设置当前项目，即使没有range（表示是文件路径行）
    self._current_item = {
        uri = uri,
        buffer_id = self._lsp:GetData()[uri].buffer_id,
        range = range,
        is_file_header = (range == nil),
    }

    -- 只有当选中了具体代码行且主视图有效时才更新主视图
    if range and self._mainView:Valid() then
        -- 获取当前缓冲区，用于后面的按键映射恢复
        local current_buf = self._mainView:GetBufID()

        -- 切换缓冲区前先暂时解除固定
        self._mainView:UnPinBuffer()

        -- 如果当前缓冲区有效，先恢复它的按键映射
        if
            current_buf
            and current_buf ~= self._lsp:GetData()[uri].buffer_id
        then
            self._mainView:RestoreKeyMappings(current_buf)
        end

        -- 切换主视图缓冲区
        local bufId = self._lsp:GetData()[uri].buffer_id
        self._mainView:SwitchBuffer(bufId)

        -- 为新缓冲区保存原始按键映射，然后设置新的按键映射
        self._mainView:SaveKeyMappings(bufId)
        self:_setupMainViewKeyBindings()

        -- 切换后重新固定
        self._mainView:PinBuffer()

        -- 设置光标位置
        local win = self._mainView:GetWinID()
        if win then
            local safe_line, safe_col =
                clamp_cursor(bufId, range.start.line + 1, range.start.character)
            api.nvim_win_set_cursor(win, { safe_line, safe_col })

            -- 居中显示
            api.nvim_win_call(win, function()
                vim.cmd("norm! zv")
                vim.cmd("norm! zz")
            end)
        end

        -- 设置高亮
        self._mainView:SetHighlight({ range })
    end

    -- 检查是否需要加载更多（虚拟滚动）
    if self._virtual_scroll.enabled then
        self:_checkAndLoadMore()
    end
end

--- 检查并加载更多内容（虚拟滚动）
---@private
function ClassController:_checkAndLoadMore()
    -- 如果已经全部加载或正在加载，跳过
    if self._virtual_scroll.is_loading then
        return
    end

    local vs = self._virtual_scroll
    if vs.search_mode then
        if vs.loaded_match_count >= vs.total_match_count then
            return
        end
    elseif vs.loaded_file_count >= vs.total_file_count then
        return
    end

    local winid = self._subView:GetWinID()
    local bufnr = self._subView:GetBufID()

    if not winid or not bufnr then
        return
    end

    -- 获取当前光标位置和总行数
    local cursor_line = api.nvim_win_get_cursor(winid)[1]
    local total_lines = api.nvim_buf_line_count(bufnr)

    -- 如果距离底部小于阈值，触发加载
    if total_lines - cursor_line < self._virtual_scroll.load_more_threshold then
        self:_loadMoreItems()
    end
end

--- 实际执行虚拟滚动追加的内部实现
--- 调用方负责保证 vs.is_loading == true，并在异常分支重置
---@private
---@param target_end_idx integer 期望加载到的索引（含）
function ClassController:_doVirtualLoad(target_end_idx)
    local vs = self._virtual_scroll
    local data = self._lsp:GetData()
    local bufnr = self._subView:GetBufID()

    if not bufnr then
        vs.is_loading = false
        return
    end

    local uri_list, start_idx, total_count
    if vs.search_mode then
        uri_list = vs.matched_uri_list
        start_idx = vs.loaded_match_count + 1
        total_count = vs.total_match_count
    else
        uri_list = vs.uri_list
        start_idx = vs.loaded_file_count + 1
        total_count = vs.total_file_count
    end

    local end_idx = math.min(target_end_idx, total_count)
    if start_idx > end_idx then
        vs.is_loading = false
        return
    end

    -- 收集要加载的 URI（保持顺序）
    local new_data = {}
    local ordered_uris = {}
    for i = start_idx, end_idx do
        local uri = uri_list[i]
        if data[uri] then
            new_data[uri] = data[uri]
            table.insert(ordered_uris, uri)
        end
    end

    -- 移除旧的"加载更多"提示行（始终是最后两行）
    api.nvim_set_option_value("modifiable", true, { buf = bufnr })
    local line_count = api.nvim_buf_line_count(bufnr)
    if line_count >= 2 then
        api.nvim_buf_set_lines(bufnr, line_count - 2, line_count, false, {})
    end

    -- 追加新内容
    local append_start_line = api.nvim_buf_line_count(bufnr)
    local width, _ = self:_appendSubViewData(
        new_data,
        bufnr,
        append_start_line,
        ordered_uris
    )

    -- 添加新的提示（如果还有更多）
    if end_idx < total_count then
        local remaining = total_count - end_idx
        local tip_text = vs.search_mode
                and string.format(
                    "... (%d more matched files, scroll down to load)",
                    remaining
                )
            or string.format(
                "... (%d more files, scroll down to load)",
                remaining
            )

        api.nvim_buf_set_lines(bufnr, -1, -1, false, { "", tip_text })
    end

    api.nvim_set_option_value("modifiable", false, { buf = bufnr })

    if vs.search_mode then
        vs.loaded_match_count = end_idx
    else
        vs.loaded_file_count = end_idx
    end
    vs.is_loading = false

    if self._search_state.enabled then
        self:_reapplySearchHighlight()
    end
    self:_updateSearchStatus()

    local total_height =
        self:_limitSubViewHeight(api.nvim_buf_line_count(bufnr))
    self._subView:Size(width, total_height)
end

--- 加载下一批（虚拟滚动滚动到底部时触发）
---@private
function ClassController:_loadMoreItems()
    if self._virtual_scroll.is_loading then
        return
    end
    self._virtual_scroll.is_loading = true

    local vs = self._virtual_scroll
    local start_idx = vs.search_mode and (vs.loaded_match_count + 1)
        or (vs.loaded_file_count + 1)
    self:_doVirtualLoad(start_idx + vs.chunk_size - 1)
end

--- 一次性加载到指定索引（用于 ToggleFold 跳到尚未加载的文件）
---@private
---@param target_index integer
function ClassController:_loadItemsUpTo(target_index)
    if self._virtual_scroll.is_loading then
        return
    end
    self._virtual_scroll.is_loading = true
    self:_doVirtualLoad(target_index)
end

--- 追加数据到 SubView（用于虚拟滚动动态加载）
---@private
---@param data LspUIPositionWrap LSP 数据
---@param bufId integer Buffer ID
---@param start_line integer 起始行号（0-indexed）
---@param ordered_uris string[]? 可选的有序 URI 列表
---@return integer width
---@return integer line_count 本次追加的内容行数（不含 "load more" 提示）
function ClassController:_appendSubViewData(
    data,
    bufId,
    start_line,
    ordered_uris
)
    -- 生成内容
    local content, hl_lines, extmarks, syntax_regions, max_width =
        self:_generateContentForData(data, start_line, ordered_uris)

    -- 追加内容
    api.nvim_buf_set_lines(bufId, start_line, start_line, false, content)

    -- 应用高亮和 extmarks（与初始渲染共用）
    self:_applyGeneratedHighlights(
        bufId,
        content,
        start_line,
        hl_lines,
        extmarks
    )
    self._subView:ApplySyntaxHighlight(syntax_regions)

    local res_width = max_width + 2 > 30 and 30 or max_width + 2
    return res_width, #content
end

--- @private
function ClassController:_debouncedCursorMoved()
    if self._debounced_cursor_moved then
        self._debounced_cursor_moved()
    elseif self._subView:Valid() then
        self:_onCursorMoved()
    end
end

--- 立即刷新光标更新，取消待处理的防抖定时器
---@private
function ClassController:_flushCursorUpdate()
    if self._debounce_cleanup then
        self._debounce_cleanup()
    end
    if self._subView:Valid() then
        self:_onCursorMoved()
    end
end

---@private
---@param lnum integer
---@return string? uri, LspUIRange? range
function ClassController:_getLspPositionByLnum(lnum)
    -- 使用行号映射表进行 O(1) 查找（性能优化）
    local mapping = self._line_map[lnum]
    if mapping then
        return mapping.uri, mapping.range
    end

    -- 如果映射表中没有找到，返回 nil（不应该发生，除非映射表未正确构建）
    return nil, nil
end

---@private
---@param uri string
---@param range LspUIRange? 当前选中的范围，用于定位折叠后光标位置
---@return integer lnum 光标应放置的行号
function ClassController:_getCursorPosForUri(uri, range)
    -- 使用行号映射表进行反向查找（性能优化：O(N) -> O(M)，M 是显示的行数）
    local fileHeaderLine = nil

    -- 遍历映射表查找匹配项
    for lnum, mapping in pairs(self._line_map) do
        if mapping.uri == uri then
            -- 如果是文件标题行（range 为 nil）
            if mapping.range == nil then
                fileHeaderLine = lnum
            end

            -- 如果指定了范围，查找匹配的范围行
            if range and mapping.range then
                if
                    mapping.range.start.line == range.start.line
                    and mapping.range.start.character
                        == range.start.character
                then
                    return lnum
                end
            end
        end
    end

    -- 如果没有指定范围或找不到匹配的范围，返回文件标题行
    if fileHeaderLine then
        return fileHeaderLine
    end

    -- 默认返回第一行
    return 1
end

---@private
---@param params lsp.TextDocumentPositionParams
---@return integer lnum SubView 中应停留的 1-indexed 行号
function ClassController:_findPositionFromParams(params)
    -- 仅在 _line_map 里反查，避免在虚拟滚动模式下越过已加载的行号
    local param_uri = params.textDocument.uri
    local param_line = params.position.line
    local param_char = params.position.character

    local file_lnum = nil
    local code_lnum = nil
    local best_diff = nil

    for lnum, mapping in pairs(self._line_map) do
        if tools.compare_uri(mapping.uri, param_uri) then
            if mapping.range == nil then
                if not file_lnum or lnum < file_lnum then
                    file_lnum = lnum
                end
            elseif mapping.range.start.line == param_line then
                local diff =
                    math.abs(mapping.range.start.character - param_char)
                if not best_diff or diff < best_diff then
                    best_diff = diff
                    code_lnum = lnum
                end
            end
        end
    end

    if code_lnum then
        return code_lnum
    end
    if file_lnum then
        return file_lnum
    end

    local method = self._lsp:GetMethod()
    if method and method.fold then
        return 1
    end
    return 2
end

-- 公开API开始

--- 发起一次 LSP 跳转/查询并打开 SubView 展示结果。
--- 单结果直接跳转、多结果走双视图。
---@param method_name string LSP 方法名（参考 ClassLsp.methods 的 key）
---@param buffer_id integer 触发请求的 buffer
---@param params lsp.TextDocumentPositionParams LSP 请求参数
---@param origin_win integer? 触发窗口；省略时取当前窗口
function ClassController:Go(method_name, buffer_id, params, origin_win)
    -- 检查现有视图状态
    local mainViewValid = self._mainView and self._mainView:Valid()

    -- 如果主视图有效，需要恢复当前缓冲区的按键映射
    if mainViewValid then
        local currentBuffer = self._mainView:GetBufID()
        if currentBuffer and api.nvim_buf_is_valid(currentBuffer) then
            self._mainView:RestoreKeyMappings(currentBuffer)
        end
    end

    -- 设置方法
    if not self._lsp:SetMethod(method_name) then
        return
    end

    -- 保存当前方法名（用于历史记录）
    self._current_method_name = method_name

    self.origin_win = origin_win or api.nvim_get_current_win()

    -- 发起LSP请求
    self._lsp:Request(buffer_id, params, function(data)
        if not data or vim.tbl_isempty(data) then
            if method_name == ClassLsp.methods.incoming_calls.name then
                notify.Info("No references found for this function/method")
            elseif method_name == ClassLsp.methods.outgoing_calls.name then
                notify.Info("No calls found from this function/method")
            else
                notify.Info(string.format("Could not find %s", method_name))
            end
            return
        end

        -- 计算结果总数和URI数量
        local total_results = 0
        local uri_count = 0
        local single_uri, single_range
        local only_uri

        -- 遍历所有URI的结果
        for uri, item in pairs(data) do
            uri_count = uri_count + 1
            only_uri = uri -- 记录URI，如果只有一个文件会用到
            total_results = total_results + #item.range

            -- 如果只有一个结果，记录它的位置信息
            if total_results == 1 and #item.range == 1 then
                single_uri = uri
                single_range = item.range[1]
            elseif total_results > 1 then
                -- 一旦发现多于一个结果，仍继续计数，我们需要得到总结果数和URI数
                single_uri = nil
                single_range = nil
            end
        end

        -- 如果只有一个结果，检查是否就是当前位置
        if total_results == 1 and single_uri and single_range then
            -- 检查是否为当前位置 (相同文件和光标在范围内)
            local current_uri = vim.uri_from_bufnr(buffer_id)
            local is_same_file = tools.compare_uri(current_uri, single_uri)

            local is_current_position = false
            if is_same_file then
                local cursor_line = params.position.line
                local cursor_char = params.position.character

                -- 优先检查选择范围，如果没有则使用完整范围
                local check_range = {
                    start = single_range.selection_start or single_range.start,
                    finish = single_range.selection_finish
                        or single_range.finish,
                }

                -- 检查光标是否在范围内
                if
                    cursor_line >= check_range.start.line
                    and cursor_line <= check_range.finish.line
                then
                    if
                        cursor_line == check_range.start.line
                        and cursor_line == check_range.finish.line
                    then
                        -- 单行范围：检查字符位置
                        is_current_position = cursor_char
                                >= check_range.start.character
                            and cursor_char <= check_range.finish.character
                    elseif cursor_line == check_range.start.line then
                        -- 起始行：光标需要在起始字符之后
                        is_current_position = cursor_char
                            >= check_range.start.character
                    elseif cursor_line == check_range.finish.line then
                        -- 结束行：光标需要在结束字符之前
                        is_current_position = cursor_char
                            <= check_range.finish.character
                    else
                        -- 中间行：光标在范围内
                        is_current_position = true
                    end
                end
            end

            if is_current_position then
                notify.Info(
                    string.format("This is the only %s position", method_name)
                )
                return
            end

            -- 准备跳转信息
            local target_pos = single_range.selection_start
                or single_range.start
            local target_line = target_pos.line + 1
            local target_col = target_pos.character
            local target_buf = vim.uri_to_bufnr(single_uri)

            -- 获取配置
            local history_config = config.options.jump_history or {}
            local smart_config = history_config.smart_jumplist or {}

            -- 切回触发窗口再跳转，避免在浮窗或侧边栏中打开文件
            if self.origin_win and api.nvim_win_is_valid(self.origin_win) then
                api.nvim_set_current_win(self.origin_win)
            end

            -- 1️⃣ 记录到原生 jumplist（智能判断）
            tools.smart_save_to_jumplist(target_buf, target_line, {
                min_distance = smart_config.min_distance or 5,
                cross_file_only = smart_config.cross_file_only or false,
            })

            -- 2️⃣ 记录到增强历史（如果启用）
            if
                self._jump_history_state and self._jump_history_state.enabled
            then
                local history_item = jump_history.create_item({
                    uri = single_uri,
                    line = target_line,
                    col = target_col,
                    buffer_id = target_buf,
                    lsp_type = method_name,
                })
                jump_history.add_item(self._jump_history_state, history_item)
            end

            -- 打开文件
            if tools.buffer_is_listed(target_buf) then
                vim.cmd(string.format("buffer %s", target_buf))
            else
                vim.cmd(
                    string.format(
                        "edit %s",
                        vim.fn.fnameescape(vim.uri_to_fname(single_uri))
                    )
                )
            end

            -- 设置光标位置 - 使用选择范围而不是整个范围
            local safe_line, safe_col = clamp_cursor(
                api.nvim_get_current_buf(),
                target_line,
                target_col
            )
            api.nvim_win_set_cursor(0, { safe_line, safe_col })

            -- 3️⃣ 确保目标位置也被记录
            tools.save_target_to_jumplist()

            vim.cmd("norm! zz")

            notify.Info(
                string.format("Jumped to the only %s location", method_name)
            )
            return
        end

        -- 如果只有一个文件但有多个结果，自动展开该文件（适用于所有方法）
        if uri_count == 1 and only_uri then
            -- 确保该URI的fold状态为false（展开）
            if data[only_uri] then
                data[only_uri].fold = false
            end
        end

        -- 清理上一次查询遗留的选中与搜索状态
        self._current_item = {}
        local sub_buf = self._subView:GetBufID()
        if self._search_state and self._search_state.enabled then
            if sub_buf then
                search.clear_search(sub_buf, self._search_state)
            else
                -- previous view was closed: its buffer is gone, state is stale
                self._search_state.enabled = false
                self._search_state.pattern = ""
                self._search_state.matches = {}
                self._search_state.match_count = 0
                self._search_state.current_index = 0
            end
        end
        if self._virtual_scroll then
            self._virtual_scroll.search_mode = false
            self._virtual_scroll.matched_uri_list = {}
            self._virtual_scroll.loaded_match_count = 0
            self._virtual_scroll.total_match_count = 0
        end

        -- 渲染视图，无论视图是否已存在
        self:RenderViews()

        -- 绑定键映射
        self:_setupSubViewKeyBindings()
        -- search state was reset above; refresh the stale winbar status
        self:_updateSearchStatus()

        -- 设置光标位置
        local win = self._subView:GetWinID()
        if win then
            api.nvim_set_current_win(win)
            local lnum = self:_findPositionFromParams(params)
            api.nvim_win_set_cursor(win, { lnum, 0 })

            -- 手动触发一次光标移动处理
            self:_onCursorMoved()
        end
    end)
end

--- 创建或更新 MainView/SubView，绑定关闭事件，设置 AutoClose
function ClassController:RenderViews()
    -- 检查视图是否存在
    local mainViewValid = self._mainView and self._mainView:Valid()
    local subViewValid = self._subView and self._subView:Valid()

    -- 如果视图已存在，先保存其状态并清理
    if mainViewValid then
        -- 解除缓冲区固定
        self._mainView:UnPinBuffer()
    end

    if subViewValid then
        local bufId = self._subView:GetBufID()
        if bufId then
            -- 既然视图存在，只需清理而不销毁
            api.nvim_buf_clear_namespace(bufId, ns_directory, 0, -1)
            api.nvim_buf_clear_namespace(bufId, ns_path_extmarks, 0, -1)
        end
    end

    -- 创建副视图或更新现有副视图
    local width, height = self:_generateSubViewContent()
    height = self:_limitSubViewHeight(height)

    self._subView:Updates(function()
        self._subView
            :Border(config.options.pos_keybind.secondary_border)
            :Style("minimal")
            :Relative("editor")
            :Size(width, height)
            :Pos(0, api.nvim_get_option_value("columns", {}) - width - 2)
            :Winbl(config.options.pos_keybind.transparency)
            :Title(self._lsp:GetMethod().name, "center")
    end)

    -- 如果副视图不存在，渲染它
    if not subViewValid then
        self._subView:Render()
        self._subView:PinBuffer()
        -- Set nowrap option to prevent text wrapping
        self._subView:Option("wrap", false)

        -- 保存原始 winbar（用于后续搜索状态更新）
        local winid = self._subView:GetWinID()
        if winid then
            self._original_winbar = vim.wo[winid].winbar or ""
        end
    end

    -- 获取第一个URI对应的缓冲区作为MainView的初始缓冲区
    local firstBuffer = self:_firstSortedBuffer()

    -- 创建或更新主视图
    if firstBuffer then
        self._mainView:SwitchBuffer(firstBuffer)

        self._mainView:Updates(function()
            self._mainView
                :Border(config.options.pos_keybind.main_border)
                :Relative("editor")
                :Resize()
                :Pos(0, 0)
                :Winbl(config.options.pos_keybind.transparency)
        end)

        -- 如果主视图不存在，渲染它
        if not mainViewValid then
            self._mainView:Render()
        end

        -- 设置主视图为固定状态
        self._mainView:PinBuffer()

        -- 设置或更新绑定关系
        self._mainView:BindView(self._subView)
        self._subView:SetZIndex(100)

        -- 初始化主视图键绑定
        self:_setupMainViewKeyBindings()
    else
        -- 如果找不到初始缓冲区，记录警告
        notify.Warn("No available buffer found to initialize main view")
    end

    -- 设置自动关闭功能
    self:SetupAutoClose()
end

-- 添加新方法用于设置自动关闭功能
function ClassController:SetupAutoClose()
    -- 清除可能已存在的自动命令
    api.nvim_clear_autocmds({ group = "LspUI_AutoClose" })

    -- 如果两个视图都不存在，则不需要设置自动命令
    if not (self._mainView:Valid() or self._subView:Valid()) then
        return
    end

    local self_ref = self

    -- 创建监控WinEnter事件的自动命令
    api.nvim_create_autocmd("WinEnter", {
        group = "LspUI_AutoClose",
        callback = function()
            -- 获取当前窗口ID
            local current_win = api.nvim_get_current_win()

            -- 获取MainView和SubView的窗口ID
            local main_win = self_ref._mainView:GetWinID()
            local sub_win = self_ref._subView:GetWinID()

            -- 检查当前窗口是否是MainView或SubView
            if current_win ~= main_win and current_win ~= sub_win then
                -- 如果不是，则销毁视图
                self_ref:ActionQuit()
                return true -- 移除自动命令
            end
        end,
        desc = tools.command_desc(
            "Auto close views when cursor enters other windows"
        ),
    })

    return self
end

---@param cmd string|nil 可选的跳转命令
function ClassController:ActionJump(cmd)
    self:_flushCursorUpdate()

    if not self._current_item.uri then
        return
    end

    -- 保存当前项目
    local item = self._current_item

    -- 如果是文件路径行（没有range），则执行折叠操作
    if not item.range then
        self:ActionToggleFold()
        return
    end

    -- 准备跳转目标信息
    local target_pos = item.range.selection_start or item.range.start
    local target_line = target_pos.line + 1
    local target_col = target_pos.character
    local target_buf = item.buffer_id

    -- 获取配置
    local history_config = config.options.jump_history or {}
    local smart_config = history_config.smart_jumplist or {}

    -- 1️⃣ 记录到原生 jumplist（智能判断）
    if self.origin_win and api.nvim_win_is_valid(self.origin_win) then
        api.nvim_win_call(self.origin_win, function()
            tools.smart_save_to_jumplist(target_buf, target_line, {
                min_distance = smart_config.min_distance or 5,
                cross_file_only = smart_config.cross_file_only or false,
            })
        end)
    end

    -- 2️⃣ 记录到增强历史（如果启用）
    if self._jump_history_state and self._jump_history_state.enabled then
        local history_item = jump_history.create_item({
            uri = item.uri,
            line = target_line,
            col = target_col,
            buffer_id = target_buf,
            lsp_type = self._current_method_name or "unknown",
        })
        jump_history.add_item(self._jump_history_state, history_item)
    end

    -- 清除高亮
    if self._mainView:Valid() then
        self._mainView:ClearHighlight()
    end

    -- 关闭视图前先解除固定
    if self._mainView:Valid() then
        self._mainView:UnPinBuffer()
    end

    -- 关闭视图
    self._subView:Destroy()

    -- 执行跳转
    if cmd then
        if cmd == "tabe" then
            vim.cmd("tab split")
        else
            vim.cmd(cmd)
        end
    end

    -- 打开文件
    if tools.buffer_is_listed(item.buffer_id) then
        vim.cmd(string.format("buffer %s", item.buffer_id))
    else
        vim.cmd(
            string.format(
                "edit %s",
                vim.fn.fnameescape(vim.uri_to_fname(item.uri))
            )
        )
    end

    -- 设置光标位置 - 使用选择范围
    local safe_line, safe_col =
        clamp_cursor(api.nvim_get_current_buf(), target_line, target_col)
    api.nvim_win_set_cursor(0, { safe_line, safe_col })

    -- 3️⃣ 确保目标位置也被记录到 jumplist
    tools.save_target_to_jumplist()

    vim.cmd("norm! zz")
end

--- 为单个 URI 生成代码行内容
---@private
---@param uri string URI
---@param item table data[uri] 的数据项
---@return string[] code_lines 格式化后的代码行文本
function ClassController:_generateCodeLinesForUri(uri, item)
    local uri_rows = {}
    for _, range in ipairs(item.range) do
        table.insert(uri_rows, range.start.line)
    end

    local lines = tools.GetUriLines(item.buffer_id, uri, uri_rows)
    local code_lines = {}

    for _, row in ipairs(uri_rows) do
        local original_line = lines[row] or ""
        local line_code = vim.trim(original_line)
        table.insert(code_lines, string.format("   %s", line_code))
    end

    return code_lines
end

--- 为单个 URI 的代码行（即将插入到 buffer 的 [header_lnum, header_lnum+#range)）
--- 构建 syntax_regions 表，仅供增量展开时使用。
---@private
---@param uri string
---@param item table data[uri]
---@param header_lnum integer 1-indexed 标题行号；新代码行 0-indexed 行号 = header_lnum + i - 1
---@return table<string, table>?  syntax_regions（或 nil 表示该 filetype 不需要 syntax）
function ClassController:_buildSyntaxRegionsForUri(uri, item, header_lnum)
    local file_full_name = vim.uri_to_fname(uri)
    local filetype = tools.detect_filetype(file_full_name)
    if filetype == "" then
        return nil
    end

    local uri_rows = {}
    for _, range in ipairs(item.range) do
        table.insert(uri_rows, range.start.line)
    end
    local source_lines = tools.GetUriLines(item.buffer_id, uri, uri_rows)

    local regions = {}
    for i, range in ipairs(item.range) do
        local source_line = range.start.line
        local original_line = source_lines[source_line] or ""
        local code_fmt = string.format("   %s", vim.trim(original_line))

        local leading_spaces = 0
        if #original_line > 0 then
            local first_non_space = original_line:find("%S")
            leading_spaces = first_non_space and (first_non_space - 1)
                or #original_line
        end

        table.insert(regions, {
            line = header_lnum + i - 1, -- 0-indexed
            col_start = 3,
            col_end = #code_fmt,
            source_buf = item.buffer_id,
            source_line = source_line,
            source_col_offset = leading_spaces,
        })
    end

    return { [filetype] = regions }
end

--- 增量折叠/展开，仅修改变化的行，避免全量重建导致的闪烁
---@private
---@param uri string 要切换折叠状态的 URI
function ClassController:_incrementalToggleFold(uri)
    local data = self._lsp:GetData()
    local bufId = self._subView:GetBufID()
    if not bufId or not api.nvim_buf_is_valid(bufId) then
        return
    end

    -- 1. 找到文件标题行
    local header_lnum = nil
    for lnum, mapping in pairs(self._line_map) do
        if mapping.uri == uri and mapping.range == nil then
            header_lnum = lnum
            break
        end
    end
    if not header_lnum then
        return
    end

    -- 2. 判断操作方向
    local is_collapsing = not data[uri].fold -- 当前未折叠，将要折叠
    local range_count = #data[uri].range

    -- 3. 修改 fold 状态
    data[uri].fold = not data[uri].fold

    -- 4. 更新 buffer 内容
    api.nvim_set_option_value("modifiable", true, { buf = bufId })

    -- 4a. 字节级原地替换标题行图标（▼↔▶ 都是 3 字节，等长替换不破坏行内 extmarks）
    local new_icon = is_collapsing and ICON_FOLDED or ICON_OPEN
    api.nvim_buf_set_text(
        bufId,
        header_lnum - 1,
        1,
        header_lnum - 1,
        1 + ICON_BYTE_LEN,
        { new_icon }
    )

    -- 4b. 增量修改 buffer 行
    if is_collapsing then
        -- 先清掉将要删除的代码行上的 syntax extmarks（含 source ns 与活跃语言的 keyword ns），
        -- 否则 nvim_buf_set_lines 删行后会留下 0 宽残留，每次 fold 累积内存。
        self._subView:ClearSyntaxRange(
            ns_source_highlight,
            header_lnum,
            header_lnum + range_count
        )

        api.nvim_buf_set_lines(
            bufId,
            header_lnum,
            header_lnum + range_count,
            true,
            {}
        )
    else
        local code_lines = self:_generateCodeLinesForUri(uri, data[uri])
        api.nvim_buf_set_lines(
            bufId,
            header_lnum,
            header_lnum,
            true,
            code_lines
        )
    end

    api.nvim_set_option_value("modifiable", false, { buf = bufId })

    -- 5. 增量更新 _line_map
    local new_line_map = {}
    local delta = is_collapsing and -range_count or range_count
    for lnum, mapping in pairs(self._line_map) do
        if is_collapsing and mapping.uri == uri and mapping.range ~= nil then
            -- 被折叠的代码行，丢弃
        elseif lnum > header_lnum then
            new_line_map[lnum + delta] = mapping
        else
            new_line_map[lnum] = mapping
        end
    end
    if not is_collapsing then
        for i, range in ipairs(data[uri].range) do
            new_line_map[header_lnum + i] = { uri = uri, range = range }
        end
    end
    self._line_map = new_line_map

    -- 6. 增量同步语法高亮 tracker + 仅对新代码行 apply syntax
    -- 验证过：Directory hl 和 Path extmark 在 set_text + 行 ins/del 下会自动 shift，无需刷新。
    -- 折叠时已在 4b 之前清掉相关 extmarks；展开时下面对新行 apply。
    -- ShiftKeywordLines 用 0-indexed 边界：collapse 时 [header_lnum, header_lnum+range_count) 是要删的 0-indexed 行；
    -- expand 时新行同样从 0-indexed header_lnum 起插入。
    self._subView:ShiftKeywordLines(header_lnum, delta)

    if not is_collapsing then
        local new_regions =
            self:_buildSyntaxRegionsForUri(uri, data[uri], header_lnum)
        if new_regions then
            self._subView:ApplySyntaxHighlight(new_regions)
        end
    end

    -- 7. 调整窗口高度
    local total_lines = api.nvim_buf_line_count(bufId)
    local height = self:_limitSubViewHeight(total_lines + 1)
    -- 保持宽度不变，仅调整高度
    local win = self._subView:GetWinID()
    if win and api.nvim_win_is_valid(win) then
        api.nvim_win_set_config(win, { height = height })
    end

    -- 8. 设置光标位置（折叠→停在标题行，展开→停在标题行）
    if win and api.nvim_win_is_valid(win) then
        api.nvim_win_set_cursor(win, { header_lnum, 0 })
        self:_onCursorMoved()
    end
end

--- 切换当前选中文件的折叠状态
function ClassController:ActionToggleFold()
    self:_flushCursorUpdate()

    if not self._current_item.uri then
        return
    end

    local uri = self._current_item.uri
    local data = self._lsp:GetData()

    if not data[uri] then
        return
    end

    -- 如果启用了虚拟滚动，需要确保该文件已加载
    if self._virtual_scroll.enabled then
        local uri_index = self._virtual_scroll.uri_to_index[uri]
        if uri_index and uri_index > self._virtual_scroll.loaded_file_count then
            self:_loadItemsUpTo(uri_index)
        end
    end

    -- 使用增量更新
    self:_incrementalToggleFold(uri)

    -- 重新应用搜索高亮
    self:_reapplySearchHighlight()
end

--- 在 _line_map 中按文件头行号排序（升序）
---@private
---@return integer[]
function ClassController:_collectHeaderLines()
    local headers = {}
    for lnum, mapping in pairs(self._line_map) do
        if mapping.range == nil then
            table.insert(headers, lnum)
        end
    end
    table.sort(headers)
    return headers
end

--- 跳转到下一个文件标题
function ClassController:ActionNextEntry()
    self:_flushCursorUpdate()

    local winid = self._subView:GetWinID()
    if not winid or not api.nvim_win_is_valid(winid) then
        return
    end

    local current_lnum = api.nvim_win_get_cursor(winid)[1]
    local headers = self:_collectHeaderLines()
    if #headers == 0 then
        return
    end

    local target
    for _, h in ipairs(headers) do
        if h > current_lnum then
            target = h
            break
        end
    end
    if not target then
        return
    end

    api.nvim_win_set_cursor(winid, { target, 0 })
    self:_onCursorMoved()
end

--- 跳转到上一个文件标题
function ClassController:ActionPrevEntry()
    self:_flushCursorUpdate()

    local winid = self._subView:GetWinID()
    if not winid or not api.nvim_win_is_valid(winid) then
        return
    end

    local current_lnum = api.nvim_win_get_cursor(winid)[1]
    local headers = self:_collectHeaderLines()
    if #headers == 0 then
        return
    end

    local target
    for _, h in ipairs(headers) do
        if h < current_lnum then
            target = h
        else
            break
        end
    end
    if not target then
        return
    end

    api.nvim_win_set_cursor(winid, { target, 0 })
    self:_onCursorMoved()
end

--- 关闭 SubView/MainView，清理 hl 与防抖 timer
function ClassController:ActionQuit()
    if self._debounce_cleanup then
        self._debounce_cleanup()
    end

    pcall(api.nvim_clear_autocmds, { group = "LspUI_AutoClose" })

    -- 先清除主视图的高亮
    if self._mainView:Valid() then
        self._mainView:ClearHighlight()
        self._mainView:UnPinBuffer()
    end

    -- 清除子视图的语法高亮
    if self._subView:Valid() then
        self._subView:ClearSyntaxHighlight()
    end

    -- 使用 Destroy 会同时销毁两个视图，因为它们是绑定的
    self._subView:Destroy()
end

--- 切换 MainView 的显示/隐藏
function ClassController:ActionToggleMainView()
    if not self._mainView:Valid() then
        local firstBuffer = self:_firstSortedBuffer()

        if firstBuffer then
            self._mainView:SwitchBuffer(firstBuffer)

            -- 更新配置
            self._mainView:Updates(function()
                self._mainView
                    :Border(config.options.pos_keybind.main_border)
                    :Relative("editor")
                    :Resize()
                    :Pos(0, 0)
                    :Winbl(config.options.pos_keybind.transparency)
            end)

            self._mainView:Render()
            self:_setupMainViewKeyBindings()

            -- 确保 z-index 正确
            if self._subView:Valid() then
                self._subView:SetZIndex(100)
            end

            -- 添加：如果当前有选中的range，恢复高亮
            if self._current_item and self._current_item.range then
                self._mainView:SetHighlight({ self._current_item.range })
            end
        end
    else
        -- 保存当前配置后隐藏
        self._mainView:SaveCurrentConfig():HideView()
    end

    -- 在函数末尾添加
end
--- 切换 SubView 的显示/隐藏
function ClassController:ActionToggleSubView()
    if not self._subView:Valid() then
        -- 先完全重新生成内容
        local width, height = self:_generateSubViewContent()
        height = self:_limitSubViewHeight(height)

        -- 更新配置
        self._subView:Updates(function()
            self._subView
                :Border(config.options.pos_keybind.secondary_border)
                :Style("minimal")
                :Relative("editor")
                :Size(width, height)
                :Pos(0, api.nvim_get_option_value("columns", {}) - width - 2)
                :Winbl(config.options.pos_keybind.transparency)
                :Title(self._lsp:GetMethod().name, "center")
        end)

        -- 渲染视图
        self._subView:Render()
        self._subView:PinBuffer()
        -- Set nowrap option to prevent text wrapping
        self._subView:Option("wrap", false)

        self._subView:SetZIndex(100)

        -- 恢复键映射
        self:_setupSubViewKeyBindings()

        -- 重新应用搜索高亮
        self:_reapplySearchHighlight()

        -- 恢复光标位置
        if self._current_item and self._current_item.uri then
            local lnum = self:_getCursorPosForUri(self._current_item.uri)
            local win = self._subView:GetWinID()
            if win then
                api.nvim_win_set_cursor(win, { lnum, 0 })
            end
        end
    else
        -- 保存当前配置后隐藏
        self._subView:SaveCurrentConfig():HideView()
    end

    self:SetupAutoClose()
end

---@param fold boolean 是否全部折叠
function ClassController:ActionFoldAll(fold)
    self:_flushCursorUpdate()

    local current_uri = self._current_item.uri
    local data = self._lsp:GetData()
    local changed = false

    -- 修改所有项目的折叠状态
    for _, item in pairs(data) do
        if item.fold ~= fold then
            item.fold = fold
            changed = true
        end
    end

    if changed then
        -- 保存视口状态
        local win = self._subView:GetWinID()
        local screen_row = 0
        if win and api.nvim_win_is_valid(win) then
            local cursor_lnum = api.nvim_win_get_cursor(win)[1]
            local wininfo = vim.fn.getwininfo(win)
            if wininfo and wininfo[1] then
                local topline = wininfo[1].topline
                screen_row = cursor_lnum - topline
            end
        end

        -- 重新渲染
        local width, height = self:_generateSubViewContent()
        height = self:_limitSubViewHeight(height)
        self._subView:Size(width, height)

        -- 重新应用搜索高亮
        self:_reapplySearchHighlight()

        -- 恢复光标 + 视口锚定（重新获取 win，因为重建可能替换了窗口）
        local lnum = self:_getCursorPosForUri(current_uri)
        win = self._subView:GetWinID()
        if win and api.nvim_win_is_valid(win) then
            local new_topline = math.max(1, lnum - screen_row)
            api.nvim_win_call(win, function()
                vim.fn.winrestview({
                    topline = new_topline,
                    lnum = lnum,
                    col = 0,
                })
            end)
            self:_onCursorMoved()
        end
    end
end

--- 焦点切到 MainView
function ClassController:ActionEnterMainView()
    if self._mainView:Valid() then
        self._mainView:Focus()
    end
end

--- 焦点切回 SubView
function ClassController:ActionBackToSubView()
    if self._subView:Valid() then
        self._subView:Focus()
    end
end

-- ============================================
-- 搜索功能
-- ============================================

--- 进入搜索模式
function ClassController:ActionSearch()
    local bufnr = self._subView:GetBufID()
    if not bufnr then
        return
    end

    local vs = self._virtual_scroll

    -- 虚拟滚动模式下搜索全部数据
    if vs.enabled then
        -- 获取当前数据
        local data = self._lsp:GetData()

        if not data then
            return
        end

        -- 进入搜索输入
        search.enter_search_mode(
            bufnr,
            self._search_state,
            -- 搜索变化回调
            function(state)
                if state.pattern and state.pattern ~= "" then
                    -- 搜索全部数据并切换到过滤模式
                    local matched_uris = self:_searchInAllData(state.pattern)

                    vs.search_mode = true
                    vs.matched_uri_list = matched_uris
                    vs.loaded_match_count = 0
                    vs.total_match_count = #matched_uris

                    -- 重新渲染 (只显示匹配的文件)
                    self:_generateSubViewContentSearchFiltered(data, bufnr)

                    -- 重新应用搜索高亮
                    self:_reapplySearchHighlight()
                end

                self:_updateSearchStatus()

                -- 跳转到第一个匹配
                if state.match_count > 0 then
                    self:ActionSearchNext()
                end
            end,
            -- 退出回调
            function(state)
                -- 退出搜索模式,恢复完整视图
                if vs.search_mode then
                    vs.search_mode = false
                    vs.matched_uri_list = {}
                    vs.loaded_match_count = 0
                    vs.total_match_count = 0

                    if self._lsp:GetData() then
                        -- 重新计算并渲染
                        vs.loaded_file_count = 0
                        local w, h = self:_generateSubViewContent()
                        h = self:_limitSubViewHeight(h)
                        self._subView:Size(w, h)
                    end
                end

                self:_updateSearchStatus()
            end
        )
    else
        -- 非虚拟滚动模式,使用原有逻辑
        search.enter_search_mode(
            bufnr,
            self._search_state,
            -- 搜索变化回调
            function(state)
                self:_updateSearchStatus()
                -- 跳转到第一个匹配
                if state.match_count > 0 then
                    self:ActionSearchNext()
                end
            end,
            -- 退出回调
            function(state)
                self:_updateSearchStatus()
            end
        )
    end
end

--- 跳转到下一个匹配
function ClassController:ActionSearchNext()
    if
        not self._search_state.enabled
        or self._search_state.match_count == 0
    then
        return
    end

    local winid = self._subView:GetWinID()
    if not winid or not api.nvim_win_is_valid(winid) then
        return
    end

    local current_line = api.nvim_win_get_cursor(winid)[1] - 1
    local next_line = search.next_match(self._search_state, current_line)

    if next_line then
        api.nvim_win_set_cursor(winid, { next_line + 1, 0 })
        api.nvim_win_call(winid, function()
            vim.cmd("norm! zz") -- 居中显示
        end)
    end
end

--- 跳转到上一个匹配
function ClassController:ActionSearchPrev()
    if
        not self._search_state.enabled
        or self._search_state.match_count == 0
    then
        return
    end

    local winid = self._subView:GetWinID()
    if not winid or not api.nvim_win_is_valid(winid) then
        return
    end

    local current_line = api.nvim_win_get_cursor(winid)[1] - 1
    local prev_line = search.prev_match(self._search_state, current_line)

    if prev_line then
        api.nvim_win_set_cursor(winid, { prev_line + 1, 0 })
        api.nvim_win_call(winid, function()
            vim.cmd("norm! zz") -- 居中显示
        end)
    end
end

--- 清除搜索
function ClassController:ActionClearSearch()
    local bufnr = self._subView:GetBufID()
    if bufnr then
        search.clear_search(bufnr, self._search_state)
        self:_updateSearchStatus()
    end
end

-- ============================================
-- 跳转历史功能
-- ============================================

--- 显示跳转历史列表
function ClassController:ActionShowHistory()
    local state = self._jump_history_state

    if not state or not state.enabled then
        notify.Info("Jump history is not enabled")
        return
    end

    -- 获取显示内容和高亮信息
    local lines, _ = jump_history.get_display_lines(state)

    -- 创建浮动窗口
    local buf = api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].filetype = "LspUIJumpHistory"

    -- 计算窗口大小（不依赖 api.nvim_list_uis()[1]，headless 下同样安全）
    local total_width = tools.get_max_width()
    local total_height = tools.get_max_height()
    -- 宽度：在小屏幕上使用 80%，但最大不超过 120 列（适合跳转历史的内容宽度）
    local width = math.max(1, math.min(math.floor(total_width * 0.8), 120))
    local max_height = config.options.jump_history.win_max_height or 20
    local height = math.max(1, math.min(#lines, max_height))

    -- 居中位置
    local win_opts = {
        relative = "editor",
        width = width,
        height = height,
        col = math.max(0, math.floor((total_width - width) / 2)),
        row = math.max(0, math.floor((total_height - height) / 2)),
        style = "minimal",
        border = "rounded",
        title = " Jump History ",
        title_pos = "center",
    }

    local win = api.nvim_open_win(buf, true, win_opts)
    vim.wo[win].winhl = "Normal:Normal,FloatBorder:FloatBorder"

    local ns = api.nvim_create_namespace("LspUIJumpHistory")
    local sep = "│"
    local sep_len = #sep

    local function refresh_history_display()
        local new_lines, new_hl_infos = jump_history.get_display_lines(state)

        api.nvim_buf_clear_namespace(buf, ns, 0, -1)
        api.nvim_buf_clear_namespace(buf, ns_source_highlight, 0, -1)

        vim.bo[buf].modifiable = true
        api.nvim_buf_set_lines(buf, 0, -1, false, new_lines)
        vim.bo[buf].modifiable = false

        -- 高亮标题行（第1行）
        if #new_lines > 0 then
            vim.hl.range(
                buf,
                ns,
                "Title",
                { 0, 0 },
                { 0, -1 },
                { priority = vim.hl.priorities.user }
            )
        end

        -- 高亮分隔线（第2行和倒数第2行）
        if #new_lines > 1 then
            vim.hl.range(
                buf,
                ns,
                "Comment",
                { 1, 0 },
                { 1, -1 },
                { priority = vim.hl.priorities.user }
            )
        end

        if #new_lines > 2 then
            vim.hl.range(
                buf,
                ns,
                "Comment",
                { #new_lines - 2, 0 },
                { #new_lines - 2, -1 },
                { priority = vim.hl.priorities.user }
            )
        end

        -- 高亮历史项
        for i = 3, #new_lines - 2 do
            local line = new_lines[i]
            if line and line ~= "" then
                -- 时间戳高亮 [HH:MM:SS]
                local time_start, time_end = line:find("%[%d%d:%d%d:%d%d%]")
                if time_start then
                    vim.hl.range(
                        buf,
                        ns,
                        "Number",
                        { i - 1, time_start - 1 },
                        { i - 1, time_end },
                        { priority = vim.hl.priorities.user }
                    )
                end

                local first_sep = line:find(sep, 1, true)
                -- LSP 类型高亮（在第一个 │ 之前）
                if first_sep and time_end then
                    vim.hl.range(
                        buf,
                        ns,
                        "Function",
                        { i - 1, time_end + 1 },
                        { i - 1, first_sep - 1 },
                        { priority = vim.hl.priorities.user }
                    )
                end

                -- 文件路径高亮（两个 │ 之间，跳过 3 字节 UTF-8 分隔符）
                if first_sep then
                    local second_sep = line:find(sep, first_sep + sep_len, true)
                    if second_sep then
                        vim.hl.range(
                            buf,
                            ns,
                            "Directory",
                            { i - 1, first_sep + sep_len - 1 },
                            { i - 1, second_sep - 1 },
                            { priority = vim.hl.priorities.user }
                        )
                    end
                end
            end
        end

        -- 应用代码上下文的语法高亮
        self:_applyHistoryCodeHighlights(buf, new_hl_infos)

        -- 高亮底部快捷键提示（最后一行）
        if #new_lines > 0 then
            local help_line = new_lines[#new_lines]
            local highlight_keys = {
                { pattern = "<CR>", hl = "Special" },
                { pattern = "d", hl = "WarningMsg" },
                { pattern = "c", hl = "ErrorMsg" },
                { pattern = "q", hl = "Special" },
            }

            for _, key_info in ipairs(highlight_keys) do
                local start_pos = 1
                while true do
                    local key_start, key_end =
                        help_line:find(key_info.pattern, start_pos, true)
                    if not key_start then
                        break
                    end

                    vim.hl.range(
                        buf,
                        ns,
                        key_info.hl,
                        { #new_lines - 1, key_start - 1 },
                        { #new_lines - 1, key_end },
                        { priority = vim.hl.priorities.user + 1 }
                    )
                    start_pos = key_end + 1
                end
            end
        end

        return new_lines
    end

    refresh_history_display()

    -- 设置光标到最新记录（第3行，跳过标题）
    if #state.items > 0 then
        api.nvim_win_set_cursor(win, { 3, 0 })
    end

    -- 绑定快捷键
    local function close_window()
        if api.nvim_win_is_valid(win) then
            api.nvim_win_close(win, true)
        end
    end

    local function jump_to_history()
        local cursor = api.nvim_win_get_cursor(win)
        local line_num = cursor[1]

        -- 获取对应的历史项索引
        local item_index = jump_history.get_item_index_from_display_line(
            line_num,
            #state.items
        )

        if item_index and state.items[item_index] then
            local item = state.items[item_index]

            -- 关闭历史窗口
            close_window()

            -- 跳转到历史位置
            local target_buf = item.buffer_id
            if not api.nvim_buf_is_valid(target_buf) then
                target_buf = vim.uri_to_bufnr(item.uri)
            end

            -- 打开文件
            if tools.buffer_is_listed(target_buf) then
                vim.cmd(string.format("buffer %s", target_buf))
            else
                vim.cmd(
                    string.format("edit %s", vim.fn.fnameescape(item.file_path))
                )
            end

            -- 设置光标位置
            local safe_line, safe_col =
                clamp_cursor(api.nvim_get_current_buf(), item.line, item.col)
            api.nvim_win_set_cursor(0, { safe_line, safe_col })
            vim.cmd("norm! zz")

            notify.Info(
                string.format(
                    "Jumped to history: %s:%d",
                    item.file_name,
                    item.line
                )
            )
        end
    end

    local function delete_history_item()
        local cursor = api.nvim_win_get_cursor(win)
        local line_num = cursor[1]

        local item_index = jump_history.get_item_index_from_display_line(
            line_num,
            #state.items
        )

        if item_index and jump_history.remove_item(state, item_index) then
            local new_lines = refresh_history_display()

            -- 调整光标位置
            local new_line = math.min(line_num, #new_lines - 2)
            if new_line < 3 then
                new_line = 3
            end
            local safe_line, safe_col = clamp_cursor(buf, new_line, 0)
            api.nvim_win_set_cursor(win, { safe_line, safe_col })

            notify.Info("History item deleted")
        end
    end

    local function clear_all_history()
        -- 确认对话框
        local confirm =
            vim.fn.confirm("Clear all jump history?", "&Yes\n&No", 2)
        if confirm == 1 then
            jump_history.clear_history(state)
            refresh_history_display()
            notify.Info("Jump history cleared")
        end
    end

    -- 键盘映射
    local opts = { noremap = true, silent = true, buffer = buf }

    vim.keymap.set("n", "<CR>", jump_to_history, opts)
    vim.keymap.set("n", "o", jump_to_history, opts)
    vim.keymap.set("n", "q", close_window, opts)
    vim.keymap.set("n", "<ESC>", close_window, opts)
    vim.keymap.set("n", "d", delete_history_item, opts)
    vim.keymap.set("n", "c", clear_all_history, opts)
    vim.keymap.set("n", "j", "j", opts)
    vim.keymap.set("n", "k", "k", opts)
    vim.keymap.set("n", "gg", "gg", opts)
    vim.keymap.set("n", "G", "G", opts)
end

--- 为跳转历史窗口应用代码语法高亮
---@private
---@param buf integer 目标 buffer ID
---@param highlight_infos JumpHistoryHighlightInfo[] 高亮信息数组
function ClassController:_applyHistoryCodeHighlights(buf, highlight_infos)
    if not highlight_infos or #highlight_infos == 0 then
        return
    end

    local source_highlight = require("LspUI.layer.source_highlight")
    local keyword_highlight = require("LspUI.layer.keyword_highlight")

    -- 按语言分组收集关键字高亮区域（用于 fallback）
    local keyword_regions = {}

    for _, info in ipairs(highlight_infos) do
        local used_treesitter = false

        -- 确保源 buffer 存在
        local source_buf = info.source_buf
        if not api.nvim_buf_is_valid(source_buf) then
            source_buf = vim.uri_to_bufnr(info.uri)
        end

        -- 尝试使用 Treesitter 高亮
        if api.nvim_buf_is_valid(source_buf) then
            -- 如果源 buffer 未加载，先尝试加载
            if not api.nvim_buf_is_loaded(source_buf) then
                pcall(vim.fn.bufload, source_buf)
            end

            if api.nvim_buf_is_loaded(source_buf) then
                -- 使用 source_col_offset 来正确映射高亮位置
                -- 因为 context 被 trim 了，需要告诉 source_highlight
                -- 源代码的实际起始列位置（即前导空格数）
                local col_offset = info.source_col_offset or 0
                used_treesitter = source_highlight.apply_highlights(
                    buf,
                    info.line,
                    info.col_start,
                    info.col_end,
                    source_buf,
                    info.source_line,
                    col_offset
                )
            end
        end

        -- 如果 Treesitter 高亮失败，使用关键字高亮作为 fallback
        if not used_treesitter and info.filetype and info.filetype ~= "" then
            if not keyword_regions[info.filetype] then
                keyword_regions[info.filetype] = {}
            end
            table.insert(keyword_regions[info.filetype], {
                { info.line, info.col_start },
                { info.line, info.col_end },
            })
        end
    end

    -- 应用关键字高亮（fallback）
    for lang, regions in pairs(keyword_regions) do
        if #regions > 0 then
            keyword_highlight.apply(buf, lang, regions)
        end
    end
end

--- 重新应用搜索高亮（在重新生成内容后调用）
---@private
function ClassController:_reapplySearchHighlight()
    if not self._search_state.enabled or self._search_state.pattern == "" then
        return
    end

    local bufnr = self._subView:GetBufID()
    if not bufnr then
        return
    end

    -- 重新应用搜索匹配和高亮
    search.update_matches(bufnr, self._search_state, true)
    self:_updateSearchStatus()
end

--- 在完整 LSP 数据中搜索匹配的文件（用于虚拟滚动场景）
---@private
---@param pattern string 搜索模式
---@return string[] matched_uris 匹配的 URI 列表（按字母序）
function ClassController:_searchInAllData(pattern)
    local data = self._lsp:GetData()
    local matched_uris = {}
    local pattern_lower = pattern:lower()

    -- 遍历所有文件
    for uri, item in pairs(data) do
        local has_match = false

        -- 检查文件名是否匹配
        local file_full_name = vim.uri_to_fname(uri)
        local file_name = vim.fn.fnamemodify(file_full_name, ":t")

        if file_name:lower():find(pattern_lower, 1, true) then
            has_match = true
        else
            -- 检查代码行是否匹配
            local uri_rows = {}
            for _, range in ipairs(item.range) do
                table.insert(uri_rows, range.start.line)
            end

            local lines = tools.GetUriLines(item.buffer_id, uri, uri_rows)

            for _, row in ipairs(uri_rows) do
                local line_code = lines[row] or ""
                if line_code:lower():find(pattern_lower, 1, true) then
                    has_match = true
                    break
                end
            end
        end

        if has_match then
            table.insert(matched_uris, uri)
        end
    end

    -- 排序保持顺序稳定
    table.sort(matched_uris)

    return matched_uris
end

--- 虚拟滚动 + 搜索过滤模式渲染
---@private
---@param data LspUIPositionWrap LSP 数据
---@param bufId integer Buffer ID
---@return integer width
---@return integer height
function ClassController:_generateSubViewContentSearchFiltered(data, bufId)
    local vs = self._virtual_scroll
    local matched_uris = vs.matched_uri_list
    local chunk_size = vs.chunk_size
    local end_idx = math.min(vs.loaded_match_count + chunk_size, #matched_uris)

    -- 如果是第一次加载，从头开始
    if vs.loaded_match_count == 0 then
        end_idx = math.min(chunk_size, #matched_uris)
    end

    -- 只渲染匹配的文件（保持顺序）
    local filtered_data = {}
    local ordered_uris = {}
    for i = 1, end_idx do
        local uri = matched_uris[i]
        if data[uri] then
            filtered_data[uri] = data[uri]
            table.insert(ordered_uris, uri)
        end
    end

    -- 渲染（传递有序 URI 列表）
    local width, height =
        self:_renderSubViewData(filtered_data, bufId, ordered_uris)

    -- 添加提示
    if end_idx < #matched_uris then
        api.nvim_set_option_value("modifiable", true, { buf = bufId })
        api.nvim_buf_set_lines(bufId, -1, -1, false, {
            "",
            string.format(
                "... (%d more matched files, scroll down to load)",
                #matched_uris - end_idx
            ),
        })
        api.nvim_set_option_value("modifiable", false, { buf = bufId })
        height = height + 2
    end

    vs.loaded_match_count = end_idx
    vs.total_match_count = #matched_uris

    return width, height
end

--- 更新搜索状态显示
function ClassController:_updateSearchStatus()
    local vs = self._virtual_scroll
    local virtual_scroll_info = nil

    -- 如果是虚拟滚动搜索过滤模式,传递信息
    if vs.enabled and vs.search_mode and vs.total_match_count > 0 then
        virtual_scroll_info = {
            loaded = vs.loaded_match_count,
            total = vs.total_match_count,
        }
    end

    local status =
        search.get_status_line(self._search_state, virtual_scroll_info)

    if not self._subView:Valid() then
        return
    end

    local winid = self._subView:GetWinID()

    -- 使用保存的原始 winbar 构建新的 winbar，而不是使用 gsub 移除
    local base_winbar = self._original_winbar or ""
    local current_winbar = base_winbar

    -- 添加新的搜索状态
    if status ~= "" then
        if current_winbar ~= "" then
            current_winbar = current_winbar .. " " .. status
        else
            current_winbar = status
        end
    end

    vim.wo[winid].winbar = current_winbar
end

return ClassController
