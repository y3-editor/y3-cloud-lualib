-- 请求 / 应答 / 通知 / 广播：y3.client.rpc
-- 报文 = base64(y3.seri)；上行收引擎带引号的字符串（脱引号），下行发 JSON 字符串字面量
-- 超长报文按窗口预算切成 `#<组><序号><总片数>|` 头部的 ASCII 分片，收端重组后走同一套解码

---@class Client.Rpc
local M = {
    timeout = 30,
}

local EVENT = '$Y3Cloud'

-- 官方限制：事件名最长 32 字节，单条消息最长 10240 字节
local MAX_EVENT_BYTES = 32

-- 每 100ms 最多发出的字节数；单条消息超过它就切片
local SEND_LIMIT = 5120
local SEND_WINDOW_MS = 100

-- 分片组的收齐超时，超时后丢弃半截报文；与请求超时保持一致，避免长报文被提前丢组
local CHUNK_TIMEOUT_MS = 30000

if #EVENT > MAX_EVENT_BYTES then
    log.warn('y3.client.rpc: event name too long, bytes=' .. #EVENT)
end

---@alias PlayerRef integer|{ get_id: fun(self: any): integer }

local seq = 0

---@type table<integer, { callback: fun(suc: boolean, data: any, err: string?)?, timer_id: integer? }>
local pending = {}

---@type table<string, fun(player: Player, data: any): any, string?>
local handlers = {}

-- 下行是房间级广播，role_id 只作消息携带的目标玩家；本地模拟服务把 0 当成「广播全房间」，
-- 线上（QA）不投递 0 且会吞掉同批后续下行，所以广播统一用 -1（无具体玩家）。
-- 客户端侧收到时事件参数 player 为 nil。
local BROADCAST_ROLE_ID = -1

---@return integer
local function next_id()
    seq = seq + 1
    if seq > 0x7FFFFFFF then
        seq = 1
    end
    return seq
end

-- 分片组 id：同一窗口内可能有多条超限报文，靠它区分各自的片
local chunk_gid = 0

---@return integer
local function next_chunk_gid()
    chunk_gid = chunk_gid % 255 + 1
    return chunk_gid
end

---@param player PlayerRef
---@return integer?
local function to_role_id(player)
    if type(player) == 'number' then
        return player
    end
    if type(player) == 'table' and player.get_id then
        return player:get_id()
    end
    return nil
end

---@param payload table
---@return string?
local function pack_payload(payload)
    local ok, text = pcall(y3.seri.encode, payload)
    if not ok then
        log.warn('y3.client.rpc: encode failed, ' .. tostring(text))
        return nil
    end
    return y3.base64.encode(text)
end

---@param raw string
---@return table?
local function decode_text(raw)
    -- 引擎会把上行内容再 json.encode 一次，其中的 '/' 被转义成 '\/'，还原后才能解 base64
    raw = raw:gsub('\\/', '/')
    local text = y3.base64.decode(raw)
    if text == nil then
        log.warn('y3.client.rpc: base64 decode failed, len=' .. #raw .. ', head=' .. raw:sub(1, 80))
        return nil
    end

    local ok, payload = pcall(y3.seri.decode, text)
    if not ok or type(payload) ~= 'table' then
        log.warn('y3.client.rpc: decode failed, ' .. tostring(payload))
        return nil
    end
    return payload
end

-- 分片头：'#' .. 2 位 hex(组 id) .. 2 位 hex(序号) .. 2 位 hex(总片数) .. '|'
-- 头部全是可打印 ASCII，base64 字母表不含 '#' 与 '|'，按首字符即可判定
local HEAD_MARK = '#'
local HEAD_SEP = '|'
local HEAD_BYTES = 8
local MAX_PARTS = 255

---@class Client.Rpc.Group
---@field total integer
---@field parts table<integer, string>
---@field received integer 已连续收到的最大序号
---@field at number

---@type table<integer, Client.Rpc.Group>
local groups = {}

---收齐的分片组逐个拼接；flush 保证同组连续发送，正常情况不会有多组并行
---@param raw string
---@return string?
---@return boolean pending 是否只是分片未收齐（不是错误）
local function feed_chunk(raw)
    local now = y3.timer.clock()

    -- 顺手清掉超时未收齐的组，避免半截报文长期驻留
    for gid, g in pairs(groups) do
        if now - g.at > CHUNK_TIMEOUT_MS then
            groups[gid] = nil
            log.warn('y3.client.rpc: chunk group timeout, gid=' .. gid)
        end
    end

    local gid = tonumber(raw:sub(2, 3), 16)
    local index = tonumber(raw:sub(4, 5), 16)
    local total = tonumber(raw:sub(6, 7), 16)
    if not gid or not index or not total or total < 1 or total > MAX_PARTS
        or index < 1 or index > total then
        groups[gid or 0] = nil
        return nil, false
    end

    local body = raw:sub(HEAD_BYTES + 1)

    if index == 1 then
        if total == 1 then
            groups[gid] = nil
            return body, false
        end
        groups[gid] = { total = total, parts = { body }, received = 1, at = now }
        return nil, true
    end

    local g = groups[gid]
    if not g then
        return nil, true
    end
    if g.total ~= total or index ~= g.received + 1 then
        groups[gid] = nil
        log.warn('y3.client.rpc: chunk dropped, gid=' .. gid .. ', index=' .. index)
        return nil, false
    end

    g.parts[index] = body
    g.received = index
    g.at = now
    if index == total then
        groups[gid] = nil
        return table.concat(g.parts, '', 1, total), false
    end
    return nil, true
end

---喂入一条原始报文（已脱引号）
---@param raw string
---@return table?
---@return boolean pending
local function unpack_payload(raw)
    raw = raw:gsub('\\/', '/')
    if #raw > HEAD_BYTES and raw:sub(1, 1) == HEAD_MARK and raw:sub(HEAD_BYTES, HEAD_BYTES) == HEAD_SEP then
        local text, pending = feed_chunk(raw)
        if text == nil then
            return nil, pending
        end
        raw = text
    end
    return decode_text(raw), false
end

--[[
下行统一走队列 + 主线程发送，原因有两个：

1. 线上引擎在协程内调 MsSendMlEvent 会丢包（本地 exe 已修，线上未修）。dispatch 把
   handler 与 respond 都放在 y3.await.call（协程）里，于是握手后连续发出的几条应答
   会整批丢失——表现为 $Player.GetAll / $Unit.GetAll 请求超时，而每秒一条的 $Develop.Stats
   正常。实测同 tick 连发 4 条，客户端只收到第 1 条。
2. 所有下行按时间窗口限速（每 SEND_WINDOW_MS 毫秒最多 SEND_LIMIT 字节）。

做法：send 只入队，主线程的 timer 每 100ms 给满一次预算并尽量多发；单条超预算的报文
就地切片，本轮发不完的片留到下一轮，因此同组保持连续、不会与其他报文交错。
]]

---@class Client.Rpc.Send
---@field role_id integer
---@field body? string 线上字节串（不含引号）；分片后置空
---@field method string?
---@field parts? string[] 切好的分片（首次 flush 时生成）
---@field part_index? integer 已发出的片数
---@field on_sent? fun(ok: boolean, err: string?)

---@type Client.Rpc.Send[]
local send_queue = {}

---@param item Client.Rpc.Send
---@return boolean ok
local function transmit(item)
    local code = MsSendMlEvent(item.role_id, EVENT, item.body)
    if code ~= 0 then
        log.warn('y3.client.rpc: send failed, code=' .. tostring(code) .. ', method=' .. tostring(item.method))
        return false
    end
    return true
end

---把一条 base64 文本按 SEND_LIMIT 预算切成带分片头的 ASCII 片
---@param text string base64 文本
---@param gid integer
---@return string[]? parts
---@return string? err
local function split_text(text, gid)
    local budget = SEND_LIMIT - HEAD_BYTES
    if budget <= 0 then
        return nil, 'budget_too_small'
    end

    local total = math.ceil(#text / budget)
    if total > MAX_PARTS then
        return nil, 'too_many_parts'
    end

    local head_group = string.format('%02X', gid % 256)
    local head_total = string.format('%02X', total)
    local parts = {}
    for i = 1, total do
        local from = (i - 1) * budget + 1
        local to = math.min(i * budget, #text)
        parts[i] = HEAD_MARK .. head_group .. string.format('%02X', i) .. head_total
            .. HEAD_SEP .. text:sub(from, to)
    end
    return parts
end

-- 下行统一发 JSON 字符串字面量：普通报文与分片都必须带引号，计费按引号前的原文算
local function flush_send_queue()
    if not send_queue[1] then
        return
    end

    local limit = SEND_LIMIT
    while send_queue[1] and limit > 0 do
        local item = send_queue[1]
        -- 本轮是否还有进展；没进展就跳出，避免预算不足时原地打转
        local progressed = false

        if item.parts then
            -- 已在分片中：继续挤进当前预算，挤不下就留到下一轮
            ---@type string[]
            local parts = item.parts
            local total = #parts
            local sent_upto = item.part_index or 0

            for i = sent_upto + 1, total do
                local piece = parts[i] or ''
                if #piece > limit then
                    break
                end
                limit = limit - #piece
                transmit { role_id = item.role_id, body = '"' .. piece .. '"', method = item.method }
                sent_upto = i
                progressed = true
            end

            item.part_index = sent_upto
            if sent_upto >= total then
                table.remove(send_queue, 1)
                if item.on_sent then
                    xpcall(item.on_sent, log.error, true, nil)
                end
            end
        elseif #item.body > SEND_LIMIT then
            local parts, split_err = split_text(item.body, next_chunk_gid())
            if parts == nil then
                log.warn('y3.client.rpc: payload too large, method=' .. tostring(item.method)
                    .. ', bytes=' .. #item.body .. ', ' .. tostring(split_err))
                table.remove(send_queue, 1)
                if item.on_sent then
                    xpcall(item.on_sent, log.error, false, 'too_large')
                end
            else
                item.parts = parts
                item.part_index = 0
                item.body = nil
                progressed = true
            end
        elseif #item.body > limit then
            break
        else
            local body = item.body
            limit = limit - #body
            local ok = transmit { role_id = item.role_id, body = '"' .. body .. '"', method = item.method }
            table.remove(send_queue, 1)
            if item.on_sent then
                xpcall(item.on_sent, log.error, ok, ok and nil or 'send_failed')
            end
            progressed = true
        end

        -- 有分片切开算进展（下一轮继续挤），否则预算不足就退出等下一窗口
        if not progressed then
            break
        end
    end
end

-- 固定节奏驱动 flush：每个窗口给满预算，队列空时这个循环几乎零开销
y3.timer.loop(SEND_WINDOW_MS / 1000, function ()
    xpcall(flush_send_queue, log.error)
end)

---@param role_id integer
---@param payload table
---@param on_sent? fun(ok: boolean, err: string?)
---@return boolean ok
---@return string? err
local function send(role_id, payload, on_sent)
    local text = pack_payload(payload)
    if text == nil then
        return false, 'encode_failed'
    end

    -- 存原文（不含引号），flush 时统一补引号并按原文长度计费
    send_queue[#send_queue + 1] = {
        role_id = role_id,
        body = text,
        method = payload.m,
        on_sent = on_sent,
    }
    return true
end

---@param id integer
---@param err string?
---@param data any
local function settle(id, err, data)
    local entry = pending[id]
    if not entry then
        return
    end
    pending[id] = nil
    if entry.timer_id then
        Timer.cancel_timer(entry.timer_id)
    end
    if entry.callback then
        xpcall(entry.callback, log.error, err == nil, data, err)
    end
end

---@param role_id integer
---@param id integer
---@param result any
---@param err string?
local function respond(role_id, id, result, err)
    local ok, send_err = send(role_id, { i = id, d = result, e = err }, function (sent_ok, sent_err)
        if not sent_ok and sent_err == 'send_failed' then
            log.warn('y3.client.rpc: respond failed, id=' .. tostring(id))
        end
    end)
    if not ok and send_err == 'too_large' then
        send(role_id, { i = id, e = 'payload_too_large' })
    end
end

---handler 在协程内执行，可以用 y3.await 等待；有 id 表示请求，return 值作为应答
---@param role_id integer
---@param method string
---@param data any
---@param id? integer
local function dispatch(role_id, method, data, id)
    local handler = handlers[method]
    if not handler then
        log.warn('y3.client.rpc: no handler, method=' .. tostring(method))
        if id ~= nil then
            respond(role_id, id, nil, 'no_handler')
        end
        return
    end

    local player = y3.player.get(role_id)
    y3.await.call(function ()
        local ok, result, err = xpcall(handler, log.error, player, data, id)
        if id == nil then
            return
        end
        if not ok then
            respond(role_id, id, nil, tostring(result))
            return
        end
        respond(role_id, id, result, err)
    end)
end

---@param role_id integer
---@param payload table
local function on_payload(role_id, payload)
    local id = payload.i
    local method = payload.m
    local body = payload.d
    if id ~= nil and method ~= nil then        -- 请求
        dispatch(role_id, method, body, id)
    elseif id ~= nil then                      -- 应答
        settle(id, payload.e, body)
    elseif method ~= nil then                  -- 通知
        dispatch(role_id, method, body)
    end
end

---@param role_id integer
---@param evalue string 客户端发的字符串会被引擎 json.encode 一次，首尾带引号
local function on_message(role_id, evalue)
    if type(evalue) ~= 'string' or evalue:sub(1, 1) ~= '"' or evalue:sub(-1) ~= '"' then
        log.warn('y3.client.rpc: invalid message, role=' .. tostring(role_id) .. ', data=' .. tostring(evalue))
        return
    end

    local payload, pending = unpack_payload(evalue:sub(2, -2))
    if payload == nil then
        if not pending then
            log.warn('y3.client.rpc: invalid message, role=' .. tostring(role_id))
        end
        return
    end
    on_payload(role_id, payload)
end

RegisterEvent(EVENT, function (_, role_id, _, evalue)
    xpcall(on_message, log.error, role_id, evalue)
end)

---注册客户端请求 / 通知的处理函数；handler 在协程内执行，返回值作为请求应答
---@param method string
---@param callback fun(player: Player, data: any, id: integer?): any, string?
function M.register(method, callback)
    handlers[method] = callback
end

---丢弃所有等待应答的请求、未发出的报文与未收齐的分片组（会话重置用）
function M.clear_session()
    local snapshot = {}
    for id in pairs(pending) do
        snapshot[#snapshot + 1] = id
    end
    for i = 1, #snapshot do
        settle(snapshot[i], 'reset')
    end
    groups = {}
    send_queue = {}
end

---向客户端发起请求，callback(suc, data, err)
---@param player PlayerRef
---@param method string
---@param data any
---@param callback? fun(suc: boolean, data: any, err: string?)
---@return integer 请求 id
function M.request(player, method, data, callback)
    local role_id = to_role_id(player)
    if role_id == nil then
        log.warn('y3.client.rpc: invalid player, method=' .. tostring(method))
        return 0
    end

    local id = next_id()
    local entry = { callback = callback }
    pending[id] = entry
    entry.timer_id = Timer.new_timer(M.timeout * 1000, function ()
        settle(id, 'timeout')
        return false
    end)

    local ok, send_err = send(role_id, { i = id, m = method, d = data })
    if not ok then
        settle(id, send_err or 'send_failed')
    end
    return id
end

---向单个客户端发通知
---@param player PlayerRef
---@param method string
---@param data any
---@return boolean
function M.notify(player, method, data)
    local role_id = to_role_id(player)
    if role_id == nil then
        log.warn('y3.client.rpc: invalid player, method=' .. tostring(method))
        return false
    end
    return send(role_id, { m = method, d = data })
end

---向房间内所有客户端发通知：平台下行是房间级广播，一次发送即可
---@param method string
---@param data any
---@return boolean
function M.broadcast(method, data)
    return send(BROADCAST_ROLE_ID, { m = method, d = data })
end

---等待客户端应答（必须在协程中调用），返回 suc, data, err
---@async
---@param player PlayerRef
---@param method string
---@param data any
---@return boolean suc
---@return any data
---@return string? err
function M.awaitRequest(player, method, data)
    return y3.await.yield(function (resume)
        M.request(player, method, data, resume)
    end)
end

y3.client.rpc = M
