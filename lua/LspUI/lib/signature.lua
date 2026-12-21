local M = {}

--- @class LspUI_SignatureParameter
--- @field label string
--- @field doc (string|table)?

--- @class LspUI_SignatureInfo
--- @field label string
--- @field active_parameter integer?
--- @field parameters LspUI_SignatureParameter[]?
--- @field doc string?

--- 把 LSP signatureHelp 响应转换为内部使用的 LspUI_SignatureInfo
--- @param help lsp.SignatureHelp? LSP textDocument/signatureHelp 的响应
--- @param offset_encoding string? LSP 偏移编码（默认 "utf-16"）
--- @return LspUI_SignatureInfo?
function M.build_signature_info(help, offset_encoding)
    if not help or not help.signatures or #help.signatures == 0 then
        return nil
    end

    local active_signature = (help.activeSignature or 0) + 1
    if active_signature < 1 or active_signature > #help.signatures then
        active_signature = 1
    end

    local current_signature = help.signatures[active_signature]
    local active_parameter = (help.activeParameter or 0) + 1

    local res = {
        label = current_signature.label,
        doc = type(current_signature.documentation) == "table"
                and current_signature.documentation.value
            or (current_signature.documentation or nil),
    }

    if
        not current_signature.parameters
        or #current_signature.parameters == 0
    then
        return res
    end

    if current_signature.activeParameter then
        active_parameter = current_signature.activeParameter + 1
    end

    if
        active_parameter > #current_signature.parameters
        or active_parameter < 1
    then
        active_parameter = 1
    end

    res.parameters = {}
    res.active_parameter = active_parameter
    local encoding = offset_encoding or "utf-16"

    for _, parameter in ipairs(current_signature.parameters) do
        local label
        if type(parameter.label) == "string" then
            label = parameter.label
        else
            local ok_start, start_byte = pcall(
                vim.str_byteindex,
                current_signature.label,
                encoding,
                parameter.label[1],
                false
            )
            local ok_end, end_byte = pcall(
                vim.str_byteindex,
                current_signature.label,
                encoding,
                parameter.label[2],
                false
            )
            local s_idx = ok_start and start_byte or parameter.label[1]
            local e_idx = ok_end and end_byte or parameter.label[2]
            label = string.sub(current_signature.label, s_idx + 1, e_idx)
        end

        table.insert(res.parameters, {
            label = label,
            doc = parameter.documentation,
        })
    end

    return res
end

--- @param info LspUI_SignatureInfo?
--- @return string?
function M.get_active_parameter_label(info)
    if not info or not info.parameters or not info.active_parameter then
        return nil
    end
    local param = info.parameters[info.active_parameter]
    return param and param.label or nil
end

return M
