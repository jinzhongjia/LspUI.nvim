-- lua/LspUI/interface.lua (新文件，提供简洁的公共接口)
local ClassController = require("LspUI.layer.controller")

local M = {}

---@param method_name string 方法名称（参考 ClassLsp.methods 的 key）
---@param bufnr integer 缓冲区号
---@param params lsp.TextDocumentPositionParams LSP请求参数
function M.go(method_name, bufnr, params)
    local controller = ClassController.GetInstance()
    if controller then
        controller:Go(method_name, bufnr, params)
    end
end

---@param bufnr integer
---@param params lsp.TextDocumentPositionParams
function M.definition(bufnr, params)
    M.go("definition", bufnr, params)
end

---@param bufnr integer
---@param params lsp.TextDocumentPositionParams
function M.type_definition(bufnr, params)
    M.go("type_definition", bufnr, params)
end

---@param bufnr integer
---@param params lsp.TextDocumentPositionParams
function M.declaration(bufnr, params)
    M.go("declaration", bufnr, params)
end

---@param bufnr integer
---@param params lsp.TextDocumentPositionParams
function M.reference(bufnr, params)
    M.go("reference", bufnr, params)
end

---@param bufnr integer
---@param params lsp.TextDocumentPositionParams
function M.implementation(bufnr, params)
    M.go("implementation", bufnr, params)
end

--- 关闭所有视图并销毁控制器实例
function M.close_all()
    local controller = ClassController.GetInstance(false)
    if controller and controller:IsActive() then
        controller:ActionQuit()
    end
    ClassController.ResetInstance()
end

return M
