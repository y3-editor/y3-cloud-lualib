-- 单位位置：寻路段采样上报与惰性插值
-- 通知 Unit.Pos.Report（客户端 reporter → 云）：{ seq, start?, move?, stop? }

---@class Unit
local M = Class 'Unit'

-- 选取器持有单位空间索引，位置写入时同步过去
local index = require 'y3.game.unit.unit_select'

-- 客户端上报速度校验：上报速度超过速度上限即判为非法采样
-- 上限由外部通过 y3.unit.set_speed_limit_provider 提供（容差自己乘进去），不设置时不做速度校验

-- 计算速度时的采样余量（毫秒）：容忍上报与引擎帧的错位，避免边界落在帧上把正常移动判成超速
local SPEED_WINDOW_MS = 100

-- 采样过期阈值（毫秒）：客户端重开（.rr / 重载游戏）后不会再上报，长于该值没有新采样即视为已停止，
-- 否则云端会一直认为单位在寻路
local STALE_MOVING_MS = 1000

---@type table<integer, true>
local warned_speed = {}

---@type fun(unit: Unit): number??
local speed_limit_provider

---@type fun(unit: Unit, speed: number, limit: number)?
local speed_violation

---启用后云脚本会监控单位移动速度是否合法，但也意味着所有的传送功能也得由云脚本发起。
---你需要在回调中传入一个合法的移动速度（考虑到网络延迟可以略大一些）。
---当发生异常移速时会尝试将单位拉回（当然作弊者可以屏蔽掉拉回）。
---@param callback fun(unit: Unit): number?? 返回该单位的速度上限（单位/秒，容差自行乘入），返回 nil 表示该单位不校验
function y3.unit.set_speed_limit_provider(callback)
    speed_limit_provider = callback
end

---注册移速异常回调：每次异常都会调用一次，可以用来做记录；回调里抛错只记日志
---@param callback? fun(unit: Unit, speed: number, limit: number)
function y3.unit.on_speed_violation(callback)
    speed_violation = callback
end

-- 移速属性对应的速度上限容差：上报采样与引擎帧错位、网络延迟都要留余量
local MOVE_SPEED_TOLERANCE = 1.2

---@type string?
local move_speed_attr

---把移速属性接到速度校验与位置刷新上：上限取属性值，属性变化时自动刷新位置基准
---@param name string 移速属性名（需已 attr_define）
---@param tolerance? number 上限容差倍数，缺省 1.2
function y3.unit.set_move_speed_attr(name, tolerance)
    move_speed_attr = name
    local factor = tolerance or MOVE_SPEED_TOLERANCE
    y3.unit.set_speed_limit_provider(function (unit)
        return unit:attr_get(name) * factor
    end)
    for _, unit in pairs(y3.unit.all()) do
        unit:watch_move_speed()
    end
end

---监听移速属性变化并刷新位置基准；同一单位只挂一次
---@param inst? Attribute.Instance 缺省用该单位自己的属性实例
function M:watch_move_speed(inst)
    if not move_speed_attr or self._move_speed_watch == move_speed_attr then
        return
    end
    self._move_speed_watch = move_speed_attr
    local target = inst or self:attr()
    target:event(move_speed_attr, function ()
        self:update_pos()
    end)
end

---记录当前位置与时间：唯一的位置写入点，同时作为速度校验的基准
---@param x number
---@param y number
---@param now? integer 毫秒，缺省用 y3.timer.clock()
function M:set_pos(x, y, now)
    local new_pos = { x = x, y = y, t = now or y3.timer.clock() }
    self.last_pos = self.current_pos or new_pos
    self.current_pos = new_pos
    self._pos_cache = nil
    index.update_index(self, x, y)
end

---客户端上报速度（单位/秒），无基准或时间差为 0 时返回 nil
---@param x number
---@param y number
---@param now integer
---@return number?
function M:get_client_speed(x, y, now)
    local last = self.last_pos
    if not last then
        return nil
    end
    local dt = (now + SPEED_WINDOW_MS - last.t) / 1000
    if dt <= 0 then
        return nil
    end
    local dx, dy = x - last.x, y - last.y
    return math.sqrt(dx * dx + dy * dy) / dt
end

---校验上报位置：合法则更新基准，不合法退回上一个位置
---@param x number
---@param y number
---@param now integer
---@return boolean
function M:accept_pos(x, y, now)
    local limit = speed_limit_provider and speed_limit_provider(self)
    if not limit then
        self:set_pos(x, y, now)
        return true
    end

    local speed = self:get_client_speed(x, y, now)
    if speed == nil then
        self:set_pos(x, y, now)
        return true
    end

    if speed > limit then
        if not warned_speed[self.uid] then
            warned_speed[self.uid] = true
            log.warn('y3.unit.pos: report rejected, uid={} speed={%.1f} limit={%.1f}' % {
                tostring(self.uid), speed, limit
            })
        end
        if speed_violation then
            xpcall(speed_violation, log.error, self, speed, limit)
        end
        self:teleport(y3.point(self.current_pos.x, self.current_pos.y))
        return false
    end

    self:set_pos(x, y, now)
    return true
end

---移动速度变化后把位置基准截断到当前时刻；不经过速度校验，减速时不会被判超速拉回
---@param now? integer 毫秒，缺省用 y3.timer.clock()
function M:update_pos(now)
    if not self.current_pos then
        return
    end
    now = now or y3.timer.clock()
    local x, y = self:get_xy(now)
    self:set_pos(x, y, now)
end

---@param is_moving boolean
function M:mark_moving(is_moving)
    self._is_moving = is_moving
    self._pos_cache = nil
    if not is_moving then
        self.last_pos = self.current_pos
        warned_speed[self.uid] = nil
    end
end

---@return boolean
function M:is_moving()
    return self._is_moving == true
end

---@param player Player
---@param data any
local function on_report(player, data)
    local now = y3.timer.clock()

    local start_list = data.start
    if start_list then
        -- start 只是"开始寻路"的信号，起点用云端当前（= 上次结束）位置，并把基准时间刷新到 now
        for _, uid in ipairs(start_list) do
            local unit = y3.unit.get(uid)
            if unit then
                unit:mark_moving(true)
                unit:get_xy(now)
            end
        end
    end

    local move_list = data.move
    if move_list then
        for uid, pos in pairs(move_list) do
            local unit = y3.unit.get(uid)
            if unit then
                unit:accept_pos(pos.x, pos.y, now)
            end
        end
    end

    local stop_list = data.stop
    if stop_list then
        for uid, pos in pairs(stop_list) do
            local unit = y3.unit.get(uid)
            if unit then
                unit:accept_pos(pos.x, pos.y, now)
                unit:mark_moving(false)
            end
        end
    end
end

y3.client.rpc.register('$Unit.Pos.Report', on_report)

---当前最优位置：移动中在 last_pos → current_pos 之间插值，静止用 current_pos
---@param now? integer 毫秒时刻，缺省用 y3.timer.clock()
---@return Point
function M:get_pos(now)
    local x, y = self:get_xy(now)
    return y3.point(x, y)
end

---当前最优位置的坐标（性能敏感处用这个，免去建对象）
---@param now? integer 毫秒时刻，缺省用 y3.timer.clock()
---@return number x
---@return number y
function M:get_xy(now)
    now = now or y3.timer.clock()

    local cur = self.current_pos
    if not cur then
        return self.data.x, self.data.y
    end

    -- 长时间没有新采样：客户端可能已重开，寻路状态不可信，落定为停步
    if self._is_moving and now - cur.t > STALE_MOVING_MS then
        self:mark_moving(false)
    end

    local cache = self._pos_cache
    if cache then
        return cache.x, cache.y
    end

    local x, y = cur.x, cur.y
    local last = self.last_pos
    if self._is_moving and last and now > last.t and now < cur.t then
        local span = cur.t - last.t
        local k = span > 0 and (now - last.t) / span or 1
        x = last.x + (cur.x - last.x) * k
        y = last.y + (cur.y - last.y) * k
    end

    self._pos_cache = { x = x, y = y }
    return x, y
end

-- 调试绘制：勾选了「显示单位位置」的玩家
local DEBUG_INTERVAL = 0.2

---@type table<integer, true>
local debug_viewers = {}

---@type table<integer, { x: number, y: number, face: number }>
local debug_last = {}

local debug_need_full = false

local function debug_flush()
    if not next(debug_viewers) then
        return
    end

    local units = {}
    for uid, unit in pairs(y3.unit.all()) do
        local x, y = unit:get_xy()
        local face = unit.data.face or 0
        local last = debug_last[uid]
        if debug_need_full or not last or last.x ~= x or last.y ~= y or last.face ~= face then
            units[uid] = { x = x, y = y, face = face }
            debug_last[uid] = { x = x, y = y, face = face }
        end
    end
    debug_need_full = false

    if next(units) then
        y3.client.rpc.broadcast('$Unit.Pos.Debug', { units = units })
    end
end

y3.timer.loop(DEBUG_INTERVAL, debug_flush)

y3.client.rpc.register('$Unit.DebugPos', function (player, data)
    local enable = type(data) == 'table' and data.enable
    if enable then
        debug_viewers[player:get_id()] = true
        debug_need_full = true
    else
        debug_viewers[player:get_id()] = nil
    end
end)

---清空位置会话状态（会话重置用）
function y3.unit.clear_pos()
    warned_speed = {}
    debug_viewers = {}
    debug_last = {}
    debug_need_full = false
end
