local M = {}

-- this is public notify message prefix
local _notify_public_message = "[LspUI]: "

--- @param message string
--- @param level integer
local function notify(message, level)
    local text = _notify_public_message .. message
    if vim.in_fast_event() then
        vim.schedule(function()
            vim.notify(text, level)
        end)
        return
    end
    vim.notify(text, level)
end

-- Error notify
--- @param message string
M.Error = function(message)
    notify(message, vim.log.levels.ERROR)
end

-- Info notify
--- @param message string
M.Info = function(message)
    notify(message, vim.log.levels.INFO)
end

-- Warn notify
--- @param message string
M.Warn = function(message)
    notify(message, vim.log.levels.WARN)
end

return M
