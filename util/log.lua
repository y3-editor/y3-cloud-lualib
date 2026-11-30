-- 云脚本日志封装：参数按客户端 print 的写法逐个 tostring 后用制表符拼接
-- 每个级别都返回拼好的文本；error / critical 返回带 debug.traceback 的完整文本，可直接当 xpcall 的错误处理器

---@class CloudLog
local M = {}

---@param ... any
---@return string
local function join(...)
    local strs = table.pack(...)
    for i = 1, strs.n do
        strs[i] = tostring(strs[i])
    end
    return table.concat(strs, '\t', 1, strs.n)
end

---@param ... any
---@return string
function M.trace(...)
    local message = join(...)
    Log.trace(message)
    return message
end

---@param ... any
---@return string
function M.debug(...)
    local message = join(...)
    Log.debug(message)
    return message
end

---@param ... any
---@return string
function M.info(...)
    local message = join(...)
    Log.info(message)
    return message
end

---@param ... any
---@return string
function M.warn(...)
    local message = join(...)
    Log.warn(message)
    return message
end

---@param ... any
---@return string
function M.error(...)
    local message = debug.traceback(join(...), 2)
    Log.error(message)
    return message
end

---@param ... any
---@return string
function M.critical(...)
    local message = debug.traceback(join(...), 2)
    Log.critical(message)
    return message
end

return M
