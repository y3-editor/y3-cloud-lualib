-- 技能定义注册表：业务用 y3.skill.register 声明定义并在返回的类表上写钩子
---@type Skill
local Base = require 'y3.game.skill.skill'
---@type SkillManager
local Manager = require 'y3.game.skill.manager'

---@class Skill.API
local M = {}

---@type Skill
M.base = Base

---@type SkillManager
M.manager = Manager

---@class Skill.Def
---@field name string
---@field target_type string 'none' | 'point' | 'unit'
---@field cast_range? number 施法距离；空或 <= 0 时不校验
---@field cooldown number 冷却秒数
---@field cost? table<string, number> 消耗，{ 属性名 = 数值 }
---@field cost_from string 'unit' | 'player'，决定 cost 扣单位属性还是玩家属性
---@field to_client boolean

---@type table<string, Skill.Def>
local defs = {}

---注册技能定义，返回该类表（钩子定义在上面）
---@param name string
---@param options? table
---@return table
function M.register(name, options)
    options = options or {}

    ---@type Skill.Def
    local def = {
        name = name,
        target_type = options.target_type or 'none',
        cast_range = options.cast_range,
        cooldown = options.cooldown or 0,
        cost = options.cost,
        cost_from = options.cost_from or 'unit',
        to_client = options.to_client == true,
    }
    defs[name] = def

    local cls = Class(name)
    Extends(name, 'Skill')
    return cls
end

---@param name string
---@return Skill.Def?
function M.get_def(name)
    return defs[name]
end

return M
