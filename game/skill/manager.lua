-- 单位身上的技能管理器：持有技能列表与下发差量快照；Unit 上的同名 API 全部转发到这里

local LinkedTable = require 'y3.tools.linked_table'

---@class SkillManager
---@field owner Unit
---@field skills Skill[]
---@field sent table<string, number> 已下发给客户端的量化剩余冷却
local M = Class 'SkillManager'

-- 模块级脏队列（点调用，非实例方法）：跨单位汇总本轮变化过的技能，
-- 冷却中的技能每个窗口重排一次，量化值变了才下发
---@type LinkedTable
local dirty = LinkedTable.create()

---把技能排入本轮待下发队列；同一窗口内重复置脏只入队一次
---@param skill Skill
function M.mark_dirty(skill)
    if not dirty:has(skill) then
        dirty:pushTail(skill)
    end
end

---本轮待处理的技能数量
---@return integer
function M.dirty_size()
    return dirty:getSize()
end

---取出一个待处理的技能
---@return Skill?
function M.take_dirty()
    local skill = dirty:getHead()
    if skill ~= nil then
        dirty:popHead()
    end
    return skill
end

---丢弃全部待处理项（会话重置）
function M.clear_dirty()
    dirty:reset()
end

---@param owner Unit
function M:__init(owner)
    self.owner = owner
    self.skills = {}
    self.sent = {}
end

---添加技能；同名已存在或定义未注册时返回失败
---@param name string
---@return Skill?
---@return string? err 'exists' | 'no_def'
function M:add(name)
    local def = y3.skill.get_def(name)
    if not def then
        log.warn('y3.skill: unknown name=' .. tostring(name))
        return nil, 'no_def'
    end

    if self:find(name) then
        return nil, 'exists'
    end

    local skill = New(name) (def, self.owner)
    self.skills[#self.skills + 1] = skill
    xpcall(skill.on_create, log.error, skill)
    if not skill.removed then
        skill:mark_dirty()
    end
    return skill
end

---找同名技能
---@param name string
---@return Skill?
function M:find(name)
    local skills = self.skills
    for i = #skills, 1, -1 do
        local skill = skills[i]
        if not skill.removed and skill.name == name then
            return skill
        end
    end
    return nil
end

---遍历技能（快照，已移除的不会返回）
---@param name? string
---@return fun():Skill?
function M:each(name)
    local list = {}
    local skills = self.skills
    for i = 1, #skills do
        local skill = skills[i]
        if not skill.removed and (name == nil or skill.name == name) then
            list[#list + 1] = skill
        end
    end

    local i = 0
    return function ()
        while true do
            i = i + 1
            local skill = list[i]
            if not skill then
                return nil
            end
            if not skill.removed then
                return skill
            end
        end
    end
end

---移除同名技能；only_one 为真时只移除 find 返回的那个
---@param name string
---@param only_one? boolean
function M:remove_skill(name, only_one)
    if only_one then
        local skill = self:find(name)
        if skill then
            skill:remove()
        end
        return
    end

    local list = {}
    local skills = self.skills
    for i = 1, #skills do
        local skill = skills[i]
        if not skill.removed and skill.name == name then
            list[#list + 1] = skill
        end
    end
    for i = 1, #list do
        list[i]:remove()
    end
end

---清空全部技能（单位移除 / 会话重置）
function M:clear()
    local snapshot = {}
    local skills = self.skills
    for i = 1, #skills do
        snapshot[i] = skills[i]
    end
    for i = 1, #snapshot do
        snapshot[i]:remove()
    end
end

---收集单个技能的变化（脏列表驱动，只处理本轮真正变化过的技能）
---@param skill Skill
---@param set_list table[]
---@param remove_list table[]
function M:collect_one(skill, set_list, remove_list)
    local sent = self.sent
    local owner = self.owner

    if skill.removed then
        -- 同窗口内同名技能被重建时以新实例为准，不补发 remove
        if sent[skill.name] ~= nil and not self:find(skill.name) then
            sent[skill.name] = nil
            -- 单位已被移除时客户端会跟着清，不再补发 remove
            if y3.unit.get(owner.uid) == owner then
                remove_list[#remove_list + 1] = { uid = owner.uid, name = skill.name }
            end
        end
        return
    end

    local remaining = skill:get_remaining()
    local quantized = math.floor(remaining * 2 + 0.5) / 2
    if sent[skill.name] == quantized then
        if remaining > 0 then
            skill:mark_dirty()
        end
        return
    end

    sent[skill.name] = quantized
    if remaining > 0 then
        skill:mark_dirty()
    end

    local def = skill.def
    set_list[#set_list + 1] = {
        uid = owner.uid,
        name = skill.name,
        target_type = def.target_type,
        cast_range = def.cast_range,
        cooldown = def.cooldown,
        remaining = quantized,
        cost = def.cost,
    }
end

---to_client 技能的全量快照
---@return table[]
function M:sync_list()
    local result = {}
    local skills = self.skills
    for i = 1, #skills do
        local skill = skills[i]
        if not skill.removed and skill.def.to_client then
            result[#result + 1] = skill:get_sync_data()
        end
    end
    return result
end

y3.client.rpc.register('$Skill.Cast', function (_, data)
    local unit = type(data) == 'table' and data.uid and y3.unit.get(data.uid)
    if not unit then
        return { ok = false, err = 'no_skill' }
    end

    local ok, detail = unit:cast_skill(data.name, data.target)
    detail.ok = ok
    return detail
end)

return M
