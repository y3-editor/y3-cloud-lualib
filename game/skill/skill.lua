-- 技能实例基类：冷却状态、施法校验链与结算

---@class Skill.CastContext
---@field skill Skill
---@field unit Unit 施法单位
---@field owner? Player 施法单位的归属玩家
---@field name string
---@field target? { x: number, y: number } | Unit 归一化后的目标

---@class Skill
---@field name string
---@field owner Unit
---@field def Skill.Def
---@field ready_at? number 冷却结束的逻辑时刻（毫秒）；空 = 已就绪
---@field removed boolean
local M = Class 'Skill'

local Manager = require 'y3.game.skill.manager'

-- 施法距离缓冲（单位）：客户端按本地位置判定、云端按上报插值出的权威位置判定，边界处会差出采样误差
local CAST_RANGE_BUFFER = 200

---@param def Skill.Def
---@param owner Unit
function M:__init(def, owner)
    self.name = def.name
    self.def = def
    self.owner = owner
    self.removed = false
end

function M:on_create() end

---业务门禁，返回 false 拒绝施法
---@param ctx Skill.CastContext
---@return boolean? ok
---@return string? reason
function M:on_check(ctx)
    return true
end

---校验通过、资源已扣、冷却已起之后调用
---@param ctx Skill.CastContext
function M:on_cast(ctx) end

---是否仍存活
---@return boolean
function M:is_valid()
    return not self.removed
end

---标记待下发；仅 to_client 的技能参与合并窗口
function M:mark_dirty()
    if self.def.to_client then
        Manager.mark_dirty(self)
    end
end

---冷却总时长（秒）
---@return number
function M:get_cooldown()
    return self.def.cooldown
end

---剩余冷却秒数，就绪时为 0
---@return number
function M:get_remaining()
    local ready_at = self.ready_at
    if not ready_at then
        return 0
    end
    local left = (ready_at - y3.timer.clock()) / 1000
    if left <= 0 then
        return 0
    end
    return left
end

---设置剩余冷却；<= 0 立即就绪
---@param sec number
function M:set_remaining(sec)
    if self.removed then
        return
    end
    if sec > 0 then
        self.ready_at = y3.timer.clock() + sec * 1000
    else
        self.ready_at = nil
    end
    self:mark_dirty()
end

---是否就绪
---@return boolean
function M:is_ready()
    return self:get_remaining() <= 0
end

---移除自身
function M:remove()
    if self.removed then
        return
    end
    self.removed = true
    self:mark_dirty()

    local manager = self.owner and self.owner._skill_manager
    local skills = manager and manager.skills
    if skills then
        for i = #skills, 1, -1 do
            if skills[i] == self then
                table.remove(skills, i)
                break
            end
        end
    end
end

---施法单位的归属玩家；没有归属时为空
---@param unit Unit
---@return Player?
local function get_player(unit)
    local role_id = unit.data.owner
    if not role_id then
        return nil
    end
    return y3.player.get(role_id)
end

---施法：单位存活 -> 冷却 -> 目标合法性 -> 距离 -> 资源 -> 业务门禁
---@param target? { x: number, y: number } | { uid: integer } | Unit
---@return boolean ok
---@return table detail 成功 `{ remaining = 剩余冷却 }`，失败 `{ err = 原因码, ... }`
function M:cast(target)
    local owner = self.owner
    if owner.dead then
        return false, { err = 'dead' }
    end
    if self.removed then
        return false, { err = 'no_skill' }
    end

    local remaining = self:get_remaining()
    if remaining > 0 then
        return false, { err = 'cooldown', remaining = remaining }
    end

    local def = self.def
    local target_type = def.target_type
    ---@type { x: number, y: number } | Unit?
    local normalized
    if target_type == 'point' then
        if type(target) ~= 'table' or type(target.x) ~= 'number' or type(target.y) ~= 'number' then
            return false, { err = target == nil and 'no_target' or 'bad_target' }
        end
        normalized = { x = target.x, y = target.y }
    elseif target_type == 'unit' then
        if target == nil then
            return false, { err = 'no_target' }
        end
        ---@type Unit?
        local target_unit
        if IsInstanceOf(target, 'Unit') then
            ---@cast target Unit
            target_unit = target
        elseif type(target) == 'table' and target.uid then
            target_unit = y3.unit.get(target.uid)
        end
        if not target_unit or y3.unit.get(target_unit.uid) ~= target_unit then
            return false, { err = 'bad_target' }
        end
        normalized = target_unit
    end

    local cast_range = def.cast_range
    if normalized and cast_range and cast_range > 0 then
        local tx, ty
        if IsInstanceOf(normalized, 'Unit') then
            tx, ty = normalized:get_xy()
        else
            tx, ty = normalized.x, normalized.y
        end
        local x, y = owner:get_xy()
        local dx, dy = tx - x, ty - y
        local distance = math.sqrt(dx * dx + dy * dy)
        if distance > cast_range + CAST_RANGE_BUFFER then
            return false, { err = 'range', distance = distance, cast_range = cast_range }
        end
    end

    local player = get_player(owner)
    local cost = def.cost
    ---@type Unit | Player?
    local payer = owner
    if def.cost_from == 'player' then
        payer = player
    end
    if cost then
        for name, need in y3.util.sortPairs(cost) do
            local have = payer and payer:attr_get(name) or 0
            if have < need then
                return false, { err = 'cost', name = name, need = need, have = have }
            end
        end
    end

    local ctx = {
        skill = self,
        unit = owner,
        owner = player,
        name = self.name,
        target = normalized,
    }

    local checked, reason = self:on_check(ctx)
    if checked == false then
        return false, { err = 'rejected', reason = reason }
    end

    if cost and payer then
        for name, need in y3.util.sortPairs(cost) do
            payer:attr_add(name, -need)
        end
    end

    if def.cooldown > 0 then
        self.ready_at = y3.timer.clock() + def.cooldown * 1000
        self:mark_dirty()
    end

    xpcall(self.on_cast, log.error, self, ctx)

    return true, { remaining = self:get_remaining() }
end

---客户端下发用的快照（仅 to_client 的技能会被取用）
---@return table
function M:get_sync_data()
    local def = self.def
    return {
        uid = self.owner.uid,
        name = self.name,
        target_type = def.target_type,
        cast_range = def.cast_range,
        cooldown = def.cooldown,
        remaining = self:get_remaining(),
        cost = def.cost,
    }
end

return M
