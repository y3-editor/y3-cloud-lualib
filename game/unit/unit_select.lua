-- 单位选取器：接口与客户端 y3.selector 对齐（in_range / 条件过滤 / count / sort_type / pick）
-- 粗筛走 y3/tools/spatial_hash：位置只在 Unit:set_pos 写入时同步进索引，命中后再按权威坐标精过滤与排序
-- 模块返回值是索引维护接口，只给 unit_pos / unit 内部调用

local SpatialHash = require 'y3.tools.spatial_hash'

-- 格子边长取常用查询半径量级：远小于典型攻击/技能范围时单格单位过少，远大于则粗筛命中太多
local CELL_SIZE = 500

local hash = SpatialHash.create(CELL_SIZE)

---@class Unit.Selector.Index.API
local API = {}

---把单位同步到索引（未索引的单位直接插入）；由 Unit:set_pos 调用
---@param unit Unit
---@param x number
---@param y number
function API.update_index(unit, x, y)
    hash:update(unit, x, y)
end

---从索引摘除单位；由 Unit:remove / y3.unit.clear 调用
---@param unit Unit
function API.remove_index(unit)
    hash:remove(unit)
end

---清空索引（会话重置用）
function API.clear_index()
    hash:clear()
end

---@class Selector
---@field _x? number 选取中心 x（排序与粗筛都用它）
---@field _y? number 选取中心 y
---@field _radius? number
---@field _rect? { min_x: number, min_y: number, max_x: number, max_y: number }
---@field _owner? integer 归属玩家 role_id
---@field _unit_key? integer 物编单位 key
---@field _not_is? Unit
---@field _include_dead? boolean
---@field _count? integer
---@field _sort_type? integer
local M = Class 'Selector'

---@enum(key) Selector.SortType
local SORT_TYPE = {
    ['由近到远'] = 0,
    ['由远到近'] = 1,
    ['随机'] = 2,
}

-- 圆形区域；cent 传单位时取其当前坐标
---@param cent Point | Unit
---@param radius number
---@return self
function M:in_range(cent, radius)
    local x, y
    if Type(cent) == 'Unit' then
        ---@cast cent Unit
        x, y = cent:get_xy()
    else
        ---@cast cent Point
        x, y = cent:get_x(), cent:get_y()
    end
    self._x, self._y = x, y
    self._radius = radius
    return self
end

-- 矩形区域（闭区间）；排序中心取矩形中点
---@param min_x number
---@param min_y number
---@param max_x number
---@param max_y number
---@return self
function M:in_rect(min_x, min_y, max_x, max_y)
    self._rect = { min_x = min_x, min_y = min_y, max_x = max_x, max_y = max_y }
    self._x, self._y = (min_x + max_x) / 2, (min_y + max_y) / 2
    self._radius = nil
    return self
end

-- 条件 - 属于某个玩家
---@param player Player | integer 玩家对象或 role_id
---@return self
function M:of_player(player)
    if type(player) == 'number' then
        self._owner = player
    else
        ---@cast player -integer
        self._owner = player:get_id()
    end
    return self
end

-- 条件 - 是某个物编单位
---@param unit_key integer
---@return self
function M:is_unit_key(unit_key)
    self._unit_key = unit_key
    return self
end

-- 条件 - 不是某个特定的单位
---@param unit Unit
---@return self
function M:not_is(unit)
    self._not_is = unit
    return self
end

-- 选项 - 包含已死亡的单位
---@return self
function M:include_dead()
    self._include_dead = true
    return self
end

-- 选项 - 选取的数量上限
---@param count integer
---@return self
function M:count(count)
    self._count = count
    return self
end

-- 选项 - 排序方式（缺省 由近到远）；距离相同时按 uid 升序，保证结果稳定
---@param st Selector.SortType
---@return self
function M:sort_type(st)
    self._sort_type = SORT_TYPE[st] or st
    return self
end

-- 进行选取
---@return Unit[]
function M:pick()
    local x, y = self._x, self._y
    assert(x, '必须先用 in_range / in_rect 设置选取区域')
    ---@cast x number
    ---@cast y number

    local out = {}
    local n
    local rect = self._rect
    if rect then
        _, n = hash:queryRect(rect.min_x, rect.min_y, rect.max_x, rect.max_y, out)
    else
        local radius = self._radius
        ---@cast radius number
        _, n = hash:query(x, y, radius, out)
    end

    local owner = self._owner
    local unit_key = self._unit_key
    local not_is = self._not_is
    local include_dead = self._include_dead

    local list = {}
    local k = 0
    for i = 1, n do
        local unit = out[i]
        if (include_dead or not unit.dead)
            and (owner == nil or unit.data.owner == owner)
            and (unit_key == nil or unit.data.key == unit_key)
            and unit ~= not_is then
            k = k + 1
            list[k] = unit
        end
    end

    local sort_type = self._sort_type or SORT_TYPE['由近到远']
    if sort_type == SORT_TYPE['随机'] then
        for i = k, 2, -1 do
            local j = math.random(i)
            list[i], list[j] = list[j], list[i]
        end
    else
        local far_first = sort_type == SORT_TYPE['由远到近']
        local d2 = {}
        for i = 1, k do
            local ux, uy = list[i]:get_xy()
            local dx, dy = ux - x, uy - y
            d2[i] = dx * dx + dy * dy
        end
        for i = 2, k do
            local unit, dist = list[i], d2[i]
            local j = i - 1
            while j >= 1 do
                local other = list[j]
                local other_dist = d2[j]
                local before
                if dist ~= other_dist then
                    if far_first then
                        before = dist > other_dist
                    else
                        before = dist < other_dist
                    end
                else
                    before = unit.uid < other.uid
                end
                if not before then
                    break
                end
                list[j + 1], d2[j + 1] = other, other_dist
                j = j - 1
            end
            list[j + 1], d2[j + 1] = unit, dist
        end
    end

    local count = self._count
    if count and count < k then
        for i = k, count + 1, -1 do
            list[i] = nil
        end
    end
    return list
end

-- 进行遍历
function M:ipairs()
    return ipairs(self:pick())
end

---@class Selector.API
y3.selector = {}

---创建云端单位选取器
---@return Selector
function y3.selector.create()
    return New 'Selector' ()
end

return API
