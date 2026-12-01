-- 单位身上的 buff 管理器：持有 buff 列表与下发差量快照；Unit 上的同名 API 全部转发到这里

---@class BuffManager
---@field owner Unit
---@field buffs Buff[]
---@field sent table<integer, { name: string, stack: integer, remaining: number? }>
local M = Class 'BuffManager'

---@param owner Unit
function M:__init(owner)
    self.owner = owner
    self.buffs = {}
    self.sent = {}
end

---施加 buff（流程见 design §4）
---@param name string
---@param options? { source?: Unit, time?: number, pulse?: number, [string]: any }
---@return Buff?
function M:add(name, options)
    local def = y3.buff.get_def(name)
    if not def then
        log.warn('y3.buff: unknown name=' .. tostring(name))
        return nil
    end

    local owner = self.owner
    if owner.dead then
        return nil
    end

    local source = options and options.source or owner
    local buffs = self.buffs
    local stackable = def.max_stack ~= nil and def.max_stack > 1

    if stackable and not def.duplicate_global then
        for i = 1, #buffs do
            local buff = buffs[i]
            if not buff.removed and buff.name == name and buff.source == source then
                buff:add_stack(1)
                return buff
            end
        end
    end

    local new = New(name) (def, owner, source, options)

    if def.duplicate_global then
        local snapshot = {}
        for i = 1, #buffs do
            local buff = buffs[i]
            if not buff.removed and buff.name == name then
                snapshot[#snapshot + 1] = buff
            end
        end

        local kept
        for i = 1, #snapshot do
            local old = snapshot[i]
            if not old.removed then
                if old.on_duplicate ~= y3.buff.base.on_duplicate then
                    xpcall(old.on_duplicate, log.error, old, new)
                elseif stackable then
                    old:add_stack(1)
                    kept = kept or old
                else
                    old:remove(new)
                end
            end
        end

        if kept then
            new:discard()
            return kept
        end
        if new.removed then
            return nil
        end
    end

    buffs[#buffs + 1] = new
    xpcall(new.on_create, log.error, new)
    return new
end

---找最近创建的同名 buff
---@param name string
---@return Buff?
function M:find(name)
    local buffs = self.buffs
    for i = #buffs, 1, -1 do
        local buff = buffs[i]
        if not buff.removed and buff.name == name then
            return buff
        end
    end
    return nil
end

---遍历 buff（快照，已移除的不会返回）
---@param name? string
---@return fun():Buff?
function M:each(name)
    local list = {}
    local buffs = self.buffs
    for i = 1, #buffs do
        local buff = buffs[i]
        if not buff.removed and (name == nil or buff.name == name) then
            list[#list + 1] = buff
        end
    end

    local i = 0
    return function ()
        while true do
            i = i + 1
            local buff = list[i]
            if not buff then
                return nil
            end
            if not buff.removed then
                return buff
            end
        end
    end
end

---移除同名 buff；only_one 为真时只移除 find 返回的那个
---@param name string
---@param only_one? boolean
function M:remove_buff(name, only_one)
    if only_one then
        local buff = self:find(name)
        if buff then
            buff:remove()
        end
        return
    end

    local list = {}
    local buffs = self.buffs
    for i = 1, #buffs do
        local buff = buffs[i]
        if not buff.removed and buff.name == name then
            list[#list + 1] = buff
        end
    end
    for i = 1, #list do
        list[i]:remove()
    end
end

---清掉 remove_when_die 的 buff（单位死亡时调用）
function M:remove_when_die()
    local snapshot = {}
    local buffs = self.buffs
    for i = 1, #buffs do
        snapshot[i] = buffs[i]
    end
    for i = 1, #snapshot do
        local buff = snapshot[i]
        if not buff.removed and buff.def.remove_when_die then
            buff:remove()
        end
    end
end

---清空全部 buff（单位移除 / 会话重置）
function M:clear()
    local snapshot = {}
    local buffs = self.buffs
    for i = 1, #buffs do
        snapshot[i] = buffs[i]
    end
    for i = 1, #snapshot do
        snapshot[i]:remove()
    end
end

---收集 to_client buff 的变化，写入本轮下发的 set / remove 列表
---@param set_list table[]
---@param remove_list table[]
function M:collect_changes(set_list, remove_list)
    local sent = self.sent
    local owner = self.owner
    local seen
    local buffs = self.buffs

    for i = 1, #buffs do
        local buff = buffs[i]
        if not buff.removed and buff.def.to_client then
            local remaining = buff.time and buff:get_remaining() or nil
            if remaining then
                -- 量化到 0.5 秒：flush 也是 0.1 秒一次，粒度太小会每个窗口都判变化
                remaining = math.floor(remaining * 2 + 0.5) / 2
                if remaining < 0 then
                    remaining = 0
                end
            end

            local prev = sent[buff.id]
            if not prev
               or prev.name ~= buff.name
               or prev.stack ~= buff.stack
               or prev.remaining ~= remaining then
                set_list[#set_list + 1] = {
                    uid = owner.uid,
                    id = buff.id,
                    name = buff.name,
                    stack = buff.stack,
                    remaining = remaining,
                    duration = buff.time,
                }
                sent[buff.id] = { name = buff.name, stack = buff.stack, remaining = remaining }
            end

            seen = seen or {}
            seen[buff.id] = true
        end
    end

    local gone
    for id in pairs(sent) do
        if not seen or not seen[id] then
            gone = gone or {}
            gone[#gone + 1] = id
        end
    end
    if gone then
        for i = 1, #gone do
            local id = gone[i]
            sent[id] = nil
            remove_list[#remove_list + 1] = { uid = owner.uid, id = id }
        end
    end
end

---to_client buff 的全量快照
---@return table[]
function M:sync_list()
    local result = {}
    local buffs = self.buffs
    for i = 1, #buffs do
        local buff = buffs[i]
        if not buff.removed and buff.def.to_client then
            local item = buff:get_sync_data()
            result[#result + 1] = {
                id = item.id,
                name = item.name,
                stack = item.stack,
                remaining = item.remaining,
                duration = item.duration,
            }
        end
    end
    return result
end

return M
