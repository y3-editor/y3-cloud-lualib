-- 云端逻辑单位：创建 / 移除 / 属性变更按 100ms 合并广播，移动命令当场单独下发
-- 方法 Unit.GetAll：客户端拉全量；通知 Unit.Sync：{ create, remove, attribute, command }

---@class Unit.Data
---@field key integer 物编单位 key（py.UnitKey）
---@field x number
---@field y number
---@field face? number
---@field owner? integer 归属玩家 role_id
---@field buffs? table[] to_client buff 快照（仅全量拉取时带）
---@field skills? table[] to_client 技能快照（仅全量拉取时带）

---@class Unit: CustomEvent, GCHost
---@field _buff_manager? BuffManager
---@field _skill_manager? SkillManager
---@field dead? boolean
local M = Class 'Unit'
Extends('Unit', 'CustomEvent')
Extends('Unit', 'GCHost')

-- 选取器持有单位空间索引，单位移除 / 会话重置时同步摘除
local index = require 'y3.game.unit.unit_select'

---@type integer
M.uid = 0

-- 合并窗口（秒）
local FLUSH_INTERVAL = 0.1

-- 新建单位的默认移速；属性本身由业务在 config.lua 里 attr_define
local DEFAULT_MOVE_SPEED = 500

local seq = 0

---@type table<integer, Unit>
local cache = {}

---@type table<integer, Unit>
local created = {}

---@type table<integer, true>
local removed = {}

local BuffManager = require 'y3.game.buff.manager'
local SkillManager = require 'y3.game.skill.manager'

local function flush()
    local create_list = created
    local remove_list = removed
    created = {}
    removed = {}

    local attribute = y3.unit.attr_drain()

    local buff_set, buff_remove = {}, {}
    for _ = 1, BuffManager.dirty_size() do
        local buff = BuffManager.take_dirty()
        if buff then
            local manager = buff.owner and buff.owner._buff_manager
            if manager then
                manager:collect_one(buff, buff_set, buff_remove)
            end
        end
    end

    local skill_set, skill_remove = {}, {}
    for _ = 1, SkillManager.dirty_size() do
        local skill = SkillManager.take_dirty()
        if skill then
            local manager = skill.owner and skill.owner._skill_manager
            if manager then
                manager:collect_one(skill, skill_set, skill_remove)
            end
        end
    end

    if not next(create_list) and not next(remove_list) and not next(attribute)
       and #buff_set == 0 and #buff_remove == 0
       and #skill_set == 0 and #skill_remove == 0 then
        return
    end

    local payload = {}
    for uid, unit in pairs(create_list) do
        payload[uid] = unit:get_sync_data()
    end

    local body = {
        create = payload,
        remove = remove_list,
        attribute = attribute,
    }
    if #buff_set > 0 or #buff_remove > 0 then
        body.buff = {
            set = buff_set,
            remove = buff_remove,
        }
    end
    if #skill_set > 0 or #skill_remove > 0 then
        body.skill = {
            set = skill_set,
            remove = skill_remove,
        }
    end

    y3.client.rpc.broadcast('$Unit.Sync', body)
end

---@param uid integer
---@param data Unit.Data
function M:__init(uid, data)
    self.uid = uid
    self.data = data
    self:set_pos(data.x, data.y)
end

---移除这个单位
function M:remove()
    self:mark_moving(false)

    local manager = self._buff_manager
    if manager then
        manager:clear()
    end

    local skill_manager = self._skill_manager
    if skill_manager then
        skill_manager:clear()
    end

    index.remove_index(self)
    cache[self.uid] = nil
    created[self.uid] = nil
    removed[self.uid] = true
end

---命令当场下发
---@param command table<string, any>
function M:push_command(command)
    if created[self.uid] then
        -- 单位还没同步给客户端，先补发创建，否则命令没有接收者
        flush()
    end
    y3.client.rpc.broadcast('$Unit.Sync', { command = { [self.uid] = command } })
end

---客户端表现所需的单位数据（位置取当前值）
---@return Unit.Data
function M:get_sync_data()
    local x, y = self:get_xy()
    return {
        key = self.data.key,
        x = x,
        y = y,
        face = self.data.face,
        owner = self.data.owner,
    }
end

---下达移动命令：客户端驱动 Y3 寻路，位置仍以客户端上报为准
---@param point Point 目标点
function M:move_to(point)
    local x, y = point:get_x(), point:get_y()
    self.target_pos = { x = x, y = y }
    self:mark_moving(true)
    self:push_command({ move_to = { x = x, y = y } })
end

---直接改位置，不经过寻路
---@param point Point 目标点
function M:teleport(point)
    local x, y = point:get_x(), point:get_y()
    self.target_pos = nil
    self:mark_moving(false)
    self:set_pos(x, y)
    self:push_command({ teleport = { x = x, y = y } })
end

---停步：落点用当前最优位置
function M:stop()
    local x, y = self:get_xy()
    self.target_pos = nil
    self:mark_moving(false)
    self:set_pos(x, y)
    self:push_command({ stop = true })
end

---取该单位的 buff 管理器（首次访问时创建）
---@return BuffManager
function M:buff_manager()
    local manager = self._buff_manager
    if not manager then
        manager = New 'BuffManager' (self)
        self._buff_manager = manager
    end
    return manager
end

---施加 buff
---@param name string
---@param options? { source?: Unit, time?: number, pulse?: number, [string]: any }
---@return Buff?
function M:add_buff(name, options)
    return self:buff_manager():add(name, options)
end

---找最近创建的同名 buff
---@param name string
---@return Buff?
function M:find_buff(name)
    return self:buff_manager():find(name)
end

---遍历 buff（快照，已移除的不会返回）
---@param name? string
---@return fun():Buff?
function M:each_buff(name)
    return self:buff_manager():each(name)
end

---移除同名 buff；only_one 为真时只移除 find_buff 返回的那个
---@param name string
---@param only_one? boolean
function M:remove_buff(name, only_one)
    self:buff_manager():remove_buff(name, only_one)
end

---标记死亡：清理 remove_when_die 的 buff 并派发「单位-死亡」；不自动移除单位
---@param source? Unit
function M:kill_by(source)
    if self.dead then
        return
    end
    self.dead = true

    self:buff_manager():remove_when_die()

    y3.game:event_notify('单位-死亡', self, source)
end

---to_client buff 的全量快照
---@return table[]
function M:get_buff_sync_list()
    local manager = self._buff_manager
    if not manager then
        return {}
    end
    return manager:sync_list()
end

y3.timer.loop(FLUSH_INTERVAL, flush)

---取该单位的技能管理器（首次访问时创建）
---@return SkillManager
function M:skill_manager()
    local manager = self._skill_manager
    if not manager then
        manager = New 'SkillManager' (self)
        self._skill_manager = manager
    end
    return manager
end

---添加技能；同名已存在或定义未注册时返回失败
---@param name string
---@return Skill?
---@return string? err 'exists' | 'no_def'
function M:add_skill(name)
    return self:skill_manager():add(name)
end

---找同名技能
---@param name string
---@return Skill?
function M:find_skill(name)
    return self:skill_manager():find(name)
end

---遍历技能（快照，已移除的不会返回）
---@param name? string
---@return fun():Skill?
function M:each_skill(name)
    return self:skill_manager():each(name)
end

---移除同名技能；only_one 为真时只移除 find_skill 返回的那个
---@param name string
---@param only_one? boolean
function M:remove_skill(name, only_one)
    self:skill_manager():remove_skill(name, only_one)
end

---施法：校验通过后扣资源、起冷却并执行 on_cast
---@param name string
---@param target? { x: number, y: number } | { uid: integer } | Unit
---@return boolean ok
---@return table detail
function M:cast_skill(name, target)
    local skill = self:find_skill(name)
    if not skill then
        return false, { err = 'no_skill' }
    end
    return skill:cast(target)
end

---to_client 技能的全量快照
---@return table[]
function M:get_skill_sync_list()
    local manager = self._skill_manager
    if not manager then
        return {}
    end
    return manager:sync_list()
end

y3.client.rpc.register('$Unit.GetAll', function ()
    local units = {}
    for uid, unit in pairs(cache) do
        local data = unit:get_sync_data()
        data.buffs = unit:get_buff_sync_list()
        data.skills = unit:get_skill_sync_list()
        units[uid] = data
    end
    return {
        units = units,
        attribute = y3.unit.attr_all(),
    }
end)

---创建云端逻辑单位
---@param key integer 物编单位 key（py.UnitKey）
---@param point Point 出生点
---@param face? number 朝向
---@param owner? integer 归属玩家 role_id
---@return Unit
function y3.unit.create(key, point, face, owner)
    seq = seq + 1
    local unit = New 'Unit' (seq, {
        key = key,
        x = point:get_x(),
        y = point:get_y(),
        face = face,
        owner = owner,
    })
    cache[unit.uid] = unit
    created[unit.uid] = unit
    removed[unit.uid] = nil
    unit:attr_set('移动速度', DEFAULT_MOVE_SPEED)
    return unit
end

---@param uid integer
---@return Unit?
function y3.unit.get(uid)
    return cache[uid]
end

---@return table<integer, Unit>
function y3.unit.all()
    return cache
end

---清空所有单位（会话重置用，不下发 remove）
function y3.unit.clear()
    for _, unit in pairs(cache) do
        unit:mark_moving(false)

        local manager = unit._buff_manager
        if manager then
            manager:clear()
        end

        local skill_manager = unit._skill_manager
        if skill_manager then
            skill_manager:clear()
        end
    end
    cache = {}
    created = {}
    removed = {}
    index.clear_index()
    -- 会话重置时客户端同步重置，积压的脏标记一并丢弃
    BuffManager.clear_dirty()
    SkillManager.clear_dirty()
end
