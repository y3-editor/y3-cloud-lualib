---@meta

-- 云脚本运行环境类型声明。仅供 IDE 补全 / 静态检查，运行时不要 require 本文件。
-- 新增 API 调用后顺手补声明；完整签名以官方《云脚本参考项目》的 meta.lua / ms_api.lua 为准。

--- 本局玩家 ID 序列
---@class PlayerGuids: userdata
---@field [integer] integer

--- 注册事件
---@param event_name string 事件名（自定义事件名不要以 _ 开头，该前缀是系统事件）
---@param callback function 回调函数
---@return integer 事件唯一 id
---@type fun(event_name: "_roomloaded", callback: fun(event_idx: integer, role_id: integer, event_name: string, player_guids: PlayerGuids)) : integer
function RegisterEvent(event_name, callback) end
---@type fun(event_name: "_roomover", callback: fun(event_idx: integer, role_id: integer, event_name: string, reason: string)): integer
function RegisterEvent(event_name, callback) end
---@type fun(event_name: "_playerexit", callback: fun(event_idx: integer, role_id: integer, event_name: string, reason: string)): integer
function RegisterEvent(event_name, callback) end
---@type fun(event_name: "_playerleave", callback: fun(event_idx: integer, role_id: integer, event_name: string, reason: string)): integer
function RegisterEvent(event_name, callback) end
--- 玩家存档加载完成、该玩家的云脚本数据可用时触发；附加参数是 JSON 字符串 {"plat_aid":"<用户唯一ID>"}
---@type fun(event_name: "_playerjoin", callback: fun(event_idx: integer, role_id: integer, event_name: string, extra: string)): integer
function RegisterEvent(event_name, callback) end
---@type fun(event_name: "_item_info_changed", callback: fun(event_idx: integer, role_id: integer, event_name: string, store_id: integer, before_cnt: integer, after_cnt: integer)): integer
function RegisterEvent(event_name, callback) end
---@type fun(event_name: "_obtain_item_notify", callback: fun(event_idx: integer, role_id: integer, event_name: string, store_id: integer, before_cnt: integer, after_cnt: integer)): integer
function RegisterEvent(event_name, callback) end
---@type fun(event_name: "_consume_item_notify", callback: fun(event_idx: integer, role_id: integer, event_name: string, store_id: integer, before_cnt: integer, after_cnt: integer)): integer
function RegisterEvent(event_name, callback) end
---@type fun(event_name: "_localmodeloaded", callback: fun(event_idx: integer, role_id: integer, event_name: string)): integer
function RegisterEvent(event_name, callback) end
--- 客户端到云脚本的上行自定义事件：evalue 为字符串，单条上限 10 KB
---@type fun(event_name: string, callback: fun(event_idx: integer, role_id: integer, event_name: string, evalue: string)): integer
function RegisterEvent(event_name, callback) end

--- 注销事件
---@param event_idx integer 事件唯一 id
---@type fun(event_idx: integer)
function UnRegisterEvent(event_idx) end

--- 尝试消耗道具（扣减异步生效，结果以 _item_info_changed / _consume_item_notify 为准）
---@param role_id integer 玩家角色 id
---@param item_store_id integer 道具 id（对应编辑器）
---@param cnt integer 数量（正整数）
---@return integer 错误码，0 表示成功（取值见 `MlRoomErrorCode`）
function MsTryConsumeItem(role_id, item_store_id, cnt) end

--- 获取玩家名字
---@param role_id integer 玩家角色 id
---@return string|nil 玩家名字，玩家或房间不存在时返回 nil
function MsGetPlayerName(role_id) end

--- 获取地图等级
---@mock_diff 本地模拟服务恒返回 1，不反映真实地图等级
---@param role_id integer 玩家角色 id
---@return integer|nil 地图等级，玩家或房间不存在时返回 nil
function MsGetPlayerMapLevel(role_id) end

---@class ItemInfo
---@field stack_cnt integer 当前堆叠数量
---@field can_use boolean 是否可使用（消耗型 true，时限型 false）
---@field expired_time integer 过期时间（Unix 秒，无过期为 -1）
---@field max_stack_cnt integer 最大堆叠数量

--- 获取玩家道具信息
---@param role_id integer 玩家角色 id
---@param goods_id integer 道具 id（对应编辑器）
---@return ItemInfo|nil 道具信息，不存在时返回 nil
function MsGetPlayerItem(role_id, goods_id) end

--- 获取玩家游玩时长（秒）
---@mock_diff 本地模拟服务恒返回 0
---@param role_id integer 玩家角色 id
---@return integer|nil 游玩时长（秒），玩家不存在时返回 nil
function MsGetPlayedTime(role_id) end

--- 获取玩家游玩次数
---@mock_diff 本地模拟服务恒返回 1
---@param role_id integer 玩家角色 id
---@return integer|nil 游玩次数，玩家不存在时返回 nil
function MsGetPlayedCount(role_id) end

--- 判断云脚本是否运行在生产环境
---@return boolean 是否为生产环境
function MsIsProdEnv() end

--- 判断云脚本是否运行在编辑器测试环境（本地模拟服务）
---@return boolean 是否为编辑器测试环境
function MsIsEditorTest() end

--- 标准 Base64 编码（标准字符表与 = 填充）；数字入参会按字符串处理
---@param value string
---@return string
function MsBase64Encode(value) end

--- 标准 Base64 解码；只接受规范填充，失败返回 nil + 错误文本，不抛错
---@param value string
---@return string|nil 解码结果
---@return string|nil 错误文本
function MsBase64Decode(value) end

--- 获取房间加载完成的时间戳（秒）
---@return integer|nil 房间加载完成时间戳（秒），房间不存在时返回 nil
function MsGetRoomLoadedTs() end

--- 获取房间当前游戏时长（秒）
---@return integer|nil 游戏时长（秒），房间不存在时返回 nil
function MsGetRoomGameTime() end

--- 获取房间当前玩家数量
---@return integer|nil 玩家数量，房间不存在时返回 nil
function MsGetRoomPlayerCount() end

---@class ScriptRunStat
---@field room_cur_last_tick_ms number 上一帧的耗时（毫秒）
---@field room_cur_max_tick_ms integer 单次 tick 最大耗时（毫秒）
---@field room_cur_script_memory integer 当前脚本内存（字节）
---@field room_cur_tick_expired_count integer tick 超时次数

--- 获取云脚本周级别的运行统计
---@return ScriptRunStat|nil 运行统计，房间不存在时返回 nil
function MsGetScriptRunStat() end

--- 获取玩家脚本存档数据（首次无存档与玩家不存在都返回 nil）
---@param role_id integer 玩家角色 id
---@return string|nil 脚本存档字符串
function MsGetScriptArchive(role_id) end

--- 保存玩家脚本存档数据（上限 1 MB）
---@param role_id integer 玩家角色 id
---@param script_save_data string 存档数据字符串
---@return boolean 是否保存成功
function MsSaveScriptArchive(role_id, script_save_data) end

--- 向玩家客户端发送自定义 ML 事件（消息仍广播给房间内所有客户端）
---@param role_id integer 目标玩家角色 id
---@param event_name string 事件名（最长 32 字节）
---@param event_msg string 事件消息内容（最长 10240 字节）
---@return integer 错误码（0 表示已入队；4 事件名超限；6 消息超限）
function MsSendMlEvent(role_id, event_name, event_msg) end

--- 结束玩家的脚本流程
---@deprecated 云服务已废弃该接口，请勿在新代码或测试中调用
---@param role_id integer 玩家角色 id
---@param reason string 结束原因（最长 128 字节）
---@return integer 错误码（0 表示成功）
function MsEnd(role_id, reason) end

---@class RedisClient
local RedisClient = {}

--- 获取地图全局存档值。无回调时只能在协程中调用。
---@overload fun(self: RedisClient, key: string, callback: fun(is_success: boolean, ret_val: any))
---@param key string
---@return boolean is_success
---@return any ret_val 成功时为存储值，失败时为错误文本
function RedisClient:Get(key) end

--- 设置地图全局存档值。无回调时只能在协程中调用。
---@overload fun(self: RedisClient, key: string, value: any, callback: fun(is_success: boolean, ret_val: any))
---@param key string
---@param value any string 或可转字符串的数字
---@return boolean is_success
---@return any ret_val
function RedisClient:Set(key, value) end

--- 将地图全局存档中的整数值递增。无回调时只能在协程中调用。
---@overload fun(self: RedisClient, key: string, increment: integer, callback: fun(is_success: boolean, ret_val: any))
---@param key string
---@param increment integer
---@return boolean is_success
---@return any ret_val
function RedisClient:IncrBy(key, increment) end

---@class Redis
redis = {}

---@return RedisClient
function redis.get_redis_client() end

---@class cjson
cjson = {}

--- 稀疏数组（最大数字键 > 长度 + 10）会整体失败，用 pcall 捕获
---@param tab table
---@return string
function cjson.encode(tab) end

--- 外部输入用 pcall 捕获，再校验结构
---@param str string
---@return table
function cjson.decode(str) end

--- 本地模拟服务注入的 C 序列化库（与 y3.seri 同格式、字节一致）；线上没有该全局，使用前判 `type`
---@class SerializationC
---@field version string
serialization_c = {}

---@param value any
---@return string
function serialization_c.encode(value) end

---@param data string
---@return any
function serialization_c.decode(data) end

---@class Log
Log = {}

---@param str string
function Log.trace(str) end

---@param str string
function Log.debug(str) end

---@param str string
function Log.info(str) end

---@param str string
function Log.warn(str) end

---@param str string
function Log.error(str) end

---@param str string
function Log.critical(str) end

---@class Timer
Timer = {}

--- 间隔必须是整数毫秒（最小 1 ms）；回调返回 true 继续、false 停止
---@param ms integer
---@param callback fun(timer_id: integer):boolean
---@return integer
function Timer.new_timer(ms, callback) end

---@param timer_id integer
function Timer.cancel_timer(timer_id) end

---@class MlRoomErrorCode 道具消耗操作错误码
---@field OK integer 操作成功（值=0）
---@field RoomNotExist integer 房间不存在（值=2）
---@field PlayerNotExist integer 玩家不存在（值=3）
---@field ItemNotExisted integer 道具不存在（值=12）
---@field ItemNotEnough integer 道具数量不足（值=13）
---@field ItemNotUse integer 道具不可使用（值=14）
MlRoomErrorCode = {
    OK = 0,
    RoomNotExist = 2,
    PlayerNotExist = 3,
    ItemNotExisted = 12,
    ItemNotEnough = 13,
    ItemNotUse = 14,
}

---@class Game: CustomEvent
---@field event_notify fun(self: Game, event_name: '游戏-初始化')
---@field event_notify fun(self: Game, event_name: '游戏-房间结束', reason: string)
---@field event_notify fun(self: Game, event_name: '玩家-加入', player: Player)
---@field event_notify fun(self: Game, event_name: '玩家-退出', player: Player, reason: string)
---@field event_notify fun(self: Game, event_name: '单位-死亡', unit: Unit, source: Unit?)
---@field event_on fun(self: Game, event_name: '游戏-初始化', callback: fun(trg: Trigger)): Trigger
---@field event_on fun(self: Game, event_name: '游戏-房间结束', callback: fun(trg: Trigger, reason: string)): Trigger
---@field event_on fun(self: Game, event_name: '玩家-加入', callback: fun(trg: Trigger, player: Player)): Trigger
---@field event_on fun(self: Game, event_name: '玩家-退出', callback: fun(trg: Trigger, player: Player, reason: string)): Trigger
---@field event_on fun(self: Game, event_name: '单位-死亡', callback: fun(trg: Trigger, unit: Unit, source: Unit?)): Trigger
