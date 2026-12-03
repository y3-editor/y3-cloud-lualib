-- 云脚本配置：y3.config
-- debug 按运行环境推断，业务可在入口加载后按需覆盖

---@class Y3Config
local M = {
    --- 是否允许调试能力（执行客户端下发的代码等），仅编辑器测试环境放行
    debug = y3.game.is_editor_test(),
}

return M
