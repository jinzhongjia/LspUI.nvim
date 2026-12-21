-- lua/LspUI/type_definition/init.lua
local ClassLspFeature = require("LspUI.layer.lsp_feature")
local config = require("LspUI.config")

-- 创建功能实例
local feature = ClassLspFeature:New("type_definition", "typeDefinition")

local M = {}

-- 添加标准的init函数
function M.init()
    -- 检查模块是否启用
    if not config.options.type_definition.enable then
        return
    end

    -- 调用功能初始化（内部已按 command_enable 注册命令）
    feature:Init()
end

-- 运行函数
function M.run()
    -- 调用功能的Run方法
    feature:Run()
end

return M
