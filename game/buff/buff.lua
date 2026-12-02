-- buff 实例基类：字段、钩子默认实现、计时器与移除
-- pulse 计时器先于 time 计时器创建：同刻到期时先跑 on_pulse（y3.timer 同刻按注册顺序回调）

---@class Buff
---@field id integer
---@field name string
---@field owner Unit
---@field source Unit
---@field def Buff.Def
---@field stack integer
---@field time? number 本实例的持续时间（options.time 覆盖 def.time）
---@field pulse? number 本实例的周期（options.pulse 覆盖 def.pulse）
---@field removed boolean
---@field timer_pulse? CloudTimer
---@field timer_time? CloudTimer
---@field [string] any
local M = Class 'Buff'

local Manager = require 'y3.game.buff.manager'

local next_id = 0

---@param def Buff.Def
---@param owner Unit
---@param source? Unit
---@param options? table
function M:__init(def, owner, source, options)
    next_id = next_id + 1

    self.id = next_id
    self.name = def.name
    self.def = def
    self.owner = owner
    self.source = source or owner
    self.stack = 1
    self.removed = false

    self.time = options and options.time or def.time
    self.pulse = options and options.pulse or def.pulse

    if options then
        for key, value in pairs(options) do
            if key ~= 'source' and key ~= 'time' and key ~= 'pulse' then
                self[key] = value
            end
        end
    end

    if self.pulse then
        self.timer_pulse = y3.timer.loop(self.pulse, function ()
            xpcall(self.on_pulse, log.error, self)
        end)
    end

    if self.time then
        self.timer_time = y3.timer.wait(self.time, function ()
            self:remove()
        end)
    end
end

function M:on_create() end

---@param new_buff? Buff
function M:on_remove(new_buff) end

function M:on_pulse() end

---@param new_buff Buff
function M:on_duplicate(new_buff) end

---@param delta integer
function M:on_stack(delta) end

---是否仍存活
---@return boolean
function M:is_valid()
    return not self.removed
end

---标记待下发；仅 to_client 的 buff 参与合并窗口
---@package
function M:mark_dirty()
    if self.def.to_client then
        Manager.mark_dirty(self)
    end
end

---剩余秒数；无限返回 nil
---@return number?
function M:get_remaining()
    if self.timer_time then
        return self.timer_time:get_remaining_time()
    end
    return nil
end

---设置剩余时间：nil 变无限，<= 0 立即移除
---@param sec number?
function M:set_remaining(sec)
    if self.removed then
        return
    end

    if sec == nil then
        if self.timer_time then
            self.timer_time:remove()
            self.timer_time = nil
        end
        self:mark_dirty()
        return
    end

    if sec <= 0 then
        self:remove()
        return
    end

    if self.timer_time then
        self.timer_time:set_remaining_time(sec)
    else
        self.timer_time = y3.timer.wait(sec, function ()
            self:remove()
        end)
    end
    self:mark_dirty()
end

---加层（缺省 1），clamp 到 max_stack，返回实际层数
---@param count? integer
---@return integer
function M:add_stack(count)
    if self.removed then
        return 0
    end

    local delta = math.min(count or 1, (self.def.max_stack or 1) - self.stack)
    if delta < 0 then
        delta = 0
    end
    if delta > 0 then
        self.stack = self.stack + delta
        self:mark_dirty()
    end

    xpcall(self.on_stack, log.error, self, delta)
    return delta
end

---移除自身；new_buff 仅在「被同名新 buff 顶替」时传入
---@param new_buff? Buff
function M:remove(new_buff)
    if self.removed then
        return
    end
    self.removed = true

    self:cancel_timers()
    self:mark_dirty()

    local manager = self.owner and self.owner._buff_manager
    local buffs = manager and manager.buffs
    if buffs then
        for i = #buffs, 1, -1 do
            if buffs[i] == self then
                table.remove(buffs, i)
                break
            end
        end
    end

    xpcall(self.on_remove, log.error, self, new_buff)
end

---构造后未上场就被丢弃：只停计时器，不触发 on_remove
---@package
function M:discard()
    if self.removed then
        return
    end
    self.removed = true
    self:cancel_timers()
end

---@package
function M:cancel_timers()
    if self.timer_pulse then
        self.timer_pulse:remove()
        self.timer_pulse = nil
    end
    if self.timer_time then
        self.timer_time:remove()
        self.timer_time = nil
    end
end

---客户端下发用的快照（仅 to_client 的 buff 会被取用）
---@return table
function M:get_sync_data()
    return {
        uid = self.owner.uid,
        id = self.id,
        name = self.name,
        stack = self.stack,
        remaining = self:get_remaining(),
        time = self.time,
    }
end

return M
