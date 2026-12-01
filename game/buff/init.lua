-- buff 定义注册表：业务用 y3.buff.register 声明定义并在返回的类表上写钩子
---@type Buff
local Base = require 'y3.game.buff.buff'
---@type BuffManager
local Manager = require 'y3.game.buff.manager'

---@class Buff.API
local M = {}

---@type Buff
M.base = Base

---@type BuffManager
M.manager = Manager

---@class Buff.Def
---@field name string
---@field max_stack? integer 层数上限；不设置 = 不可叠层
---@field duplicate_global boolean
---@field time? number 持续时间（秒）；空 = 无限
---@field pulse? number 周期（秒）；空 = 不触发
---@field remove_when_die boolean
---@field to_client boolean

---@type table<string, Buff.Def>
local defs = {}

---注册 buff 定义，返回该类表（钩子定义在上面）
---@param name string
---@param options? table
---@return table
function M.register(name, options)
    options = options or {}

    ---@type Buff.Def
    local def = {
        name = name,
        max_stack = options.max_stack,
        duplicate_global = options.duplicate_global == true,
        time = options.time,
        pulse = options.pulse,
        remove_when_die = options.remove_when_die == true,
        to_client = options.to_client == true,
    }
    defs[name] = def

    local cls = Class(name)
    Extends(name, 'Buff')
    return cls
end

---@param name string
---@return Buff.Def?
function M.get_def(name)
    return defs[name]
end

return M
