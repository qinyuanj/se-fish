---@meta server.packages.official_ai_feature.behavior_runtime
-- 生物 AI 包运行态公开契约声明（仅类型）。

---@class OfficialAIFeatureBehaviorRuntime
local BehaviorRuntime = {}

---读取单位运行态，未初始化返回 nil
---@param unit Unit 目标单位
---@return table? 运行态
function BehaviorRuntime.getState(unit) end

return BehaviorRuntime
