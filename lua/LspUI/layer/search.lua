-- 搜索/过滤功能模块
local api = vim.api

local M = {}

---@class SearchState
---@field enabled boolean 是否启用搜索模式
---@field pattern string 当前搜索模式
---@field matches table<integer, boolean> 匹配的行号映射
---@field match_count integer 匹配数量
---@field total_count integer 总行数
---@field current_index integer 当前匹配索引
---@field namespace integer 高亮命名空间

--- 创建搜索状态
---@return SearchState
function M.new_state()
    return {
        enabled = false,
        pattern = "",
        matches = {},
        match_count = 0,
        total_count = 0,
        current_index = 0,
        namespace = api.nvim_create_namespace("LspUI_Search"),
    }
end

--- 清除搜索高亮
---@param bufnr integer
---@param state SearchState
function M.clear_highlights(bufnr, state)
    if api.nvim_buf_is_valid(bufnr) then
        api.nvim_buf_clear_namespace(bufnr, state.namespace, 0, -1)
    end
end

--- 将模式中的普通字符转为小写，但保留 `%x` 转义序列（如 `%S`/`%D`/`%W`）
---@param pattern string
---@return string
local function lowercase_pattern(pattern)
    local out = {}
    local i = 1
    local len = #pattern
    while i <= len do
        local ch = pattern:sub(i, i)
        if ch == "%" and pattern:sub(i + 1, i + 1) == "b" and i + 3 <= len then
            -- `%bxy`: x and y are literal delimiters, lowered like ordinary
            -- characters (the subject line is lowered too)
            table.insert(out, "%b" .. pattern:sub(i + 2, i + 3):lower())
            i = i + 4
        elseif ch == "%" and i < len then
            table.insert(out, pattern:sub(i, i + 1))
            i = i + 2
        else
            table.insert(out, ch:lower())
            i = i + 1
        end
    end
    return table.concat(out)
end

--- 检查一行是否匹配搜索模式
--- 支持 Lua 模式匹配（类似正则表达式）
---@param line string
---@param pattern string
---@param ignore_case boolean
---@return boolean, integer?, integer? 是否匹配，起始位置，结束位置
local function line_matches(line, pattern, ignore_case)
    if pattern == "" then
        return true, nil, nil
    end

    local search_line = ignore_case and line:lower() or line
    local search_pattern = ignore_case and lowercase_pattern(pattern) or pattern

    -- 使用 Lua 模式匹配（正则表达式），使用 pcall 捕获无效模式
    local ok, start_pos, end_pos = pcall(function()
        return search_line:find(search_pattern, 1, false) -- false = 使用模式匹配
    end)

    if ok and start_pos then
        return true, start_pos - 1, end_pos -- 转换为0-based索引
    end

    return false, nil, nil
end

--- 更新搜索匹配并高亮
---@param bufnr integer
---@param state SearchState
---@param ignore_case boolean 是否忽略大小写匹配
---@return nil
function M.update_matches(bufnr, state, ignore_case)
    if not api.nvim_buf_is_valid(bufnr) then
        return
    end

    -- 清除旧的高亮
    M.clear_highlights(bufnr, state)

    -- 重置匹配信息
    state.matches = {}
    state.match_count = 0

    -- 如果搜索模式为空，所有行都匹配
    if state.pattern == "" then
        local line_count = api.nvim_buf_line_count(bufnr)
        for i = 0, line_count - 1 do
            state.matches[i] = true
        end
        state.match_count = line_count
        state.total_count = line_count
        return
    end

    -- 获取所有行
    local lines = api.nvim_buf_get_lines(bufnr, 0, -1, false)
    state.total_count = #lines

    -- 检查每一行
    for line_idx, line in ipairs(lines) do
        local lnum = line_idx - 1 -- 转换为0-based索引
        local matches, start_col, end_col =
            line_matches(line, state.pattern, ignore_case)

        if matches then
            state.matches[lnum] = true
            state.match_count = state.match_count + 1

            -- 高亮匹配的文本
            if start_col and end_col then
                vim.hl.range(
                    bufnr,
                    state.namespace,
                    "Search",
                    { lnum, start_col },
                    { lnum, end_col }
                )
            end
        end
    end
end

--- 获取下一个匹配的行号
---@param state SearchState
---@param current_line integer 当前行号(0-based)
---@return integer? 下一个匹配的行号，如果没有则返回nil
function M.next_match(state, current_line)
    if state.match_count == 0 then
        return nil
    end

    -- 从当前行之后查找
    for line = current_line + 1, state.total_count - 1 do
        if state.matches[line] then
            return line
        end
    end

    -- 循环到开头
    for line = 0, current_line do
        if state.matches[line] then
            return line
        end
    end

    return nil
end

--- 获取上一个匹配的行号
---@param state SearchState
---@param current_line integer 当前行号(0-based)
---@return integer? 上一个匹配的行号，如果没有则返回nil
function M.prev_match(state, current_line)
    if state.match_count == 0 then
        return nil
    end

    -- 从当前行之前查找
    for line = current_line - 1, 0, -1 do
        if state.matches[line] then
            return line
        end
    end

    -- 循环到末尾
    for line = state.total_count - 1, current_line, -1 do
        if state.matches[line] then
            return line
        end
    end

    return nil
end

--- 获取搜索状态字符串
---@param state SearchState
---@param virtual_scroll_info { loaded: integer, total: integer }? 虚拟滚动场景下已加载/总匹配数
---@return string
function M.get_status_line(state, virtual_scroll_info)
    if not state.enabled then
        return ""
    end

    if state.pattern == "" then
        return " [Search: (empty)] "
    end

    if state.match_count == 0 then
        return string.format(" [Search: '%s' - No matches] ", state.pattern)
    end

    -- 虚拟滚动搜索过滤模式
    if virtual_scroll_info and virtual_scroll_info.total > 0 then
        return string.format(
            " [Search: '%s' - %d/%d matches] (%d/%d files loaded) ",
            state.pattern,
            state.match_count,
            state.total_count,
            virtual_scroll_info.loaded,
            virtual_scroll_info.total
        )
    end

    return string.format(
        " [Search: '%s' - %d/%d matches] ",
        state.pattern,
        state.match_count,
        state.total_count
    )
end

--- 进入搜索模式（使用 Lua 模式匹配，类似正则表达式）
--- Lua 模式语法：https://www.lua.org/manual/5.1/manual.html#5.4.1
--- 常用模式：. (任意字符) * (0或多个) + (1或多个) ? (可选) [] (字符类) 等
---@param bufnr integer
---@param state SearchState
---@param on_change fun(state: SearchState)? 搜索模式变化时的回调
---@param on_exit fun(state: SearchState)? 退出搜索时的回调
function M.enter_search_mode(bufnr, state, on_change, on_exit)
    if not api.nvim_buf_is_valid(bufnr) then
        return
    end

    state.enabled = true
    state.pattern = ""

    -- 创建输入提示（支持 Lua 模式匹配）
    vim.ui.input({
        prompt = "Search (pattern): ",
        default = state.pattern,
    }, function(input)
        if input then
            state.pattern = input
            M.update_matches(bufnr, state, true)

            if on_change then
                on_change(state)
            end
        else
            -- 用户取消了输入
            state.enabled = false
            M.clear_highlights(bufnr, state)

            if on_exit then
                on_exit(state)
            end
        end
    end)
end

--- 清除搜索
---@param bufnr integer
---@param state SearchState
function M.clear_search(bufnr, state)
    state.enabled = false
    state.pattern = ""
    state.matches = {}
    state.match_count = 0
    state.current_index = 0
    M.clear_highlights(bufnr, state)
end

return M
