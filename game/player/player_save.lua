---@class Player
local M = Class 'Player'

-- 本地模拟服务提供 C 序列化库（与 y3.seri 同格式、字节一致）；线上没有该全局，回落 y3.seri
local c_seri = serialization_c
local seri = (type(c_seri) == 'table' and c_seri.encode and c_seri.decode) and c_seri or y3.seri

---@type table<integer, table>
local saves = {}
---@type table<integer, boolean>
local loaded = {}
---@type table<integer, boolean>
local frozen = {}
---@type table<integer, boolean>
local broken = {}

---@param role_id integer
---@return boolean
local function write(role_id)
    if not loaded[role_id] or frozen[role_id] then
        return true
    end
    if broken[role_id] then
        return false
    end

    local ok, encoded = pcall(seri.encode, saves[role_id])
    if not ok then
        log.warn('save: encode failed, role=' .. tostring(role_id))
        return false
    end
    if not MsSaveScriptArchive(role_id, encoded) then
        log.warn('save: write failed, role=' .. tostring(role_id))
        return false
    end
    return true
end

---解码存档：优先二进制序列化，失败则按老版本 JSON 存档解析
---@param role_id integer
---@param raw string
---@return table?
local function decode_archive(role_id, raw)
    local ok, decoded = pcall(seri.decode, raw)
    if ok and type(decoded) == 'table' then
        return decoded
    end

    ok, decoded = pcall(y3.json.decode, raw)
    if ok and type(decoded) == 'table' then
        log.info('save: legacy json archive, role=' .. tostring(role_id))
        return decoded
    end

    return nil
end

---@param role_id integer
local function read(role_id)
    if loaded[role_id] and not frozen[role_id] then
        return
    end

    loaded[role_id] = true
    frozen[role_id] = nil
    broken[role_id] = nil

    local data = saves[role_id]
    if data then
        for k in pairs(data) do
            data[k] = nil
        end
    end

    local raw = MsGetScriptArchive(role_id)
    if raw == nil or raw == '' then
        saves[role_id] = data or {}
        return
    end

    local decoded = decode_archive(role_id, raw)
    if not decoded then
        log.warn('save: invalid archive, no write performed, role=' .. tostring(role_id))
        broken[role_id] = true
        saves[role_id] = data or {}
        return
    end

    if data then
        for k, v in pairs(decoded) do
            data[k] = v
        end
    else
        saves[role_id] = decoded
    end
end

---取该玩家的存档表，直接改字段即可；同一个玩家始终返回同一张表
---@return table
function M:get_save()
    if not loaded[self.role_id] then
        read(self.role_id)
    end
    return saves[self.role_id]
end

---该玩家的存档是否已加载完成且未损坏
---@param role_id integer
---@return boolean
function y3.player.save_ready(role_id)
    return loaded[role_id] == true and not broken[role_id]
end

---该玩家是否已退出（存档已冻结）
---@param role_id integer
---@return boolean
function y3.player.save_frozen(role_id)
    return frozen[role_id] == true
end

---写档所有未冻结的存档并清空标记
function y3.player.save_final()
    for role_id in pairs(saves) do
        write(role_id)
    end
    loaded = {}
    frozen = {}
    broken = {}
end

y3.game:event_on('玩家-加入', function (_, player)
    local role_id = player.role_id
    if frozen[role_id] then
        log.info('save: role reused, role=' .. tostring(role_id))
    end
    read(role_id)
end)

---玩家退出时落档并冻结；由 `_playerexit` 在派发「玩家-退出」之后调用
---@param role_id integer
function y3.player.save_exit(role_id)
    local result = 'skip'
    if loaded[role_id] then
        result = write(role_id) and 'ok' or 'fail'
    end
    frozen[role_id] = true
    log.info('save: player exit, role=' .. tostring(role_id) .. ', ' .. result)
end

y3.game:event_on('游戏-房间结束', function ()
    y3.player.save_final()
end)

local LOCAL_SAVE_INTERVAL = 5

if not y3.game.is_prod() then
    y3.timer.loop(LOCAL_SAVE_INTERVAL, function ()
        local i = 0
        for role_id in pairs(saves) do
            i = i + 1
            y3.timer.wait(i * 0.2, function ()
                write(role_id)
            end)
        end
    end)
end
