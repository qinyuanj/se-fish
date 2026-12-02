# 0046 保留 busted 离线测试体系，不接入官方 Studio 运行时测试框架

**Status**: superseded（2026-12-02，由 [ADR-0047](0047-adopt-studio-runtime-test-framework.md) 取代；原 accepted 2026-11-29）

本仓保留 `busted` 离线测试车道与 `tests/probes/` 加 `verify-se-fish` 的验证分工。我们既不从 `busted` 迁移，也不并行接入 `.dsh/skills/eggy-se-lua-test-automation/references/test-framework.md` 给出的 SE Studio 运行时测试框架。现有离线测试、CI 门禁与验收缺口均不需要第二套测试框架，强行接入反而会破坏三端出货树隔离与四项现有门禁。

## 背景与实测事实

- 技能 `.dsh/skills/eggy-se-lua-test-automation` 提供的参考框架包含 `framework.lua`（348 行）、`runner.lua`（110 行）、`fixtures.lua`（61 行）与自测文件 `framework_test.lua`（143 行）。该框架强依赖编辑器试玩 VM 的 `game:GetService("RunService")`、`RunService:IsStudio()`、`Task` 与 `RemoteEvent.New`，假定无 `io`、`os`、`package`，用于没有离线测试环境的地图项目。该技能文档也写明，工程已有等价能力时优先复用，不并行安装第二套框架。
- 本仓已建立完整的离线 Lua 5.4 `busted` 体系，包含 208 个测试文件（`tests/native` 113 个，`tests/native/spec` 70 个，`tests/native/guards` 21 个，`tests/native/slow` 4 个）与 31 个共享夹具。[.busted](../../.busted) 通过 `auto-insulate` 承担跨文件隔离，[tools/test.lua](../../tools/test.lua) 承担 8 路并行分片。
- CI 与质量工具强绑定 `busted`。[.github/workflows/test.yml](../../.github/workflows/test.yml) 的唯一必过检查 `full` 运行在无编辑器的 `windows-latest` 上，依赖预构建的 Lua 5.4.6 与 Busted 2.3.0-1。[uml-quality.json](../../uml-quality.json) 的变异测试参数写死 `--busted-task fast`，`crapper` 读取 `.busted` 的 `default` 任务。
- 运行 [tools/acceptance.lua](../../tools/acceptance.lua) 统计全部 525 条验收条款，得到以下分布。
  - A 级已取证 106 条，未取证 242 条。
  - B 级已取证 50 条，未取证 71 条。
  - C 级已取证 38 条，阻塞 18 条。
  - `tests/probes/` 下 30 个运行时脚本当前独占贡献的已取证条款数为 0 条，已取证的 156 条 A 级与 B 级条款全部已由 `tests/native/spec/` 覆盖。
- 全部 331 条缺口中，94.6% 属于离线 A 级和 B 级，按 [证据分级](../acceptance/evidence-levels.md) 应在 `tests/native/spec/` 用 `busted` 补齐。其余 18 条阻塞全部属于 C 级，需要核对贴地、遮挡、手感、多窗口交互与截图。`.dsh/skills/eggy-se-lua-test-automation/references/testing-guide.md` 也明确运行时断言不提供帧级物理精度，不能替代截图验收。

可用下面两条命令在仓库根目录复现上述行数与条款统计。

```powershell
Get-ChildItem -Path tests -Recurse -File | Group-Object { $_.DirectoryName.Replace((Get-Location).Path + '\', '') } | Select-Object Name, Count
lua -e "local a=require('tools.acceptance'); local m=a.scan('.'); local r=a.infer(m,'.'); local c={}; local p=0; for _,sh in ipairs(m.shards) do for _,cl in ipairs(sh.clauses) do local k=cl.level..':'..r.status[cl.id]; c[k]=(c[k] or 0)+1; local hp,hs=false,false; for _,path in ipairs(r.paths[cl.id] or {}) do if path:find('tests/probes',1,true) then hp=true end; if path:find('tests/native/spec',1,true) then hs=true end end; if hp and not hs then p=p+1 end end end; for k,v in pairs(c) do print(k,v) end; print('probe_only',p)"
```

## 决定

1. 保持 `busted` 为离线单测、静态门禁、条款断言与工具链回归的唯一测试框架，不向官方 Studio 测试框架迁移。
2. 不在三端源码树建立 `common/test/`、`server/test/`、`client/test/`，也不引入 `QATestCommand` 与 `QATestReport` 测试事件通道。测试与探针代码继续留在仓库 `tests/` 目录下，不进入 `lua tools/cli.lua deploy` 镜像范围。
3. 编辑器试玩态验证继续采用 `tests/probes/` 按需注入与 `.agents/skills/verify-se-fish/` 的真实输入、日志检索与抓屏流程，证据边界服从 [证据分级](../acceptance/evidence-levels.md) 与 [ADR-0044](0044-editor-local-multiplayer-and-ai-playtest.md)。
4. 明确重开条件。只有同时满足以下两项时，才重新评估引入运行时测试协议。
   - 本仓出现超过 5 个需要服务端与客户端严格同步时序、且每次代码改动都要在编辑器试玩态高频回归的跨端 E2E 场景。
   - 现有 `tests/probes/` 单脚本注入加上 `qa-slot` 重启试玩的维护成本，高于维护一套常驻客户端执行器的成本。
   满足重开条件后，也只提取官方方案中的结构化日志格式（`BEGIN` 与 `RESULT`）和 `run`、`epoch` 握手协议，并按 [ADR-0034](0034-self-written-code-snake-case.md) 的 `snake_case` 规范落在出货树之外，不照搬三端 `*/test/` 目录骨架。

## 备选方案（拒绝）

- 用官方框架替代 `busted`。该框架强依赖编辑器试玩 VM，无法离线和在无头 CI 运行，会直接破坏 `.github/workflows/test.yml`、本地 `pre-commit`、`uml-quality.json` 变异测试与 `crapper` 覆盖率流程。
- 保留 `busted` 并把官方框架并行接入三端 `*/test/`。该方案对当前 313 条 A/B 级离线缺口和 18 条 C 级阻塞均无实质消解作用，却直接引发四项冲突。
  - `lua tools/cli.lua deploy` 整树镜像 `client/`、`common/`、`server/`，测试代码和两个测试 `RemoteEvent` 会随地图出货（见 [开发工作流](../agents/workflow.md)）。
  - [tools/arch_policy.lua](../../tools/arch_policy.lua) 强制三端每个模块归入六层分层表，未归类测试模块会直接触发 `unclassified_module`。
  - [uml-quality.json](../../uml-quality.json) 的 `sourceRoots`、`tools/cli.lua size` 与 `tools/cli.lua emmylua` 都扫描三端源码，引入后必须在多处维护豁免名单。
  - 框架全部使用 `PascalCase` 加 `ForTest` 后缀命名，直接违反 [ADR-0034](0034-self-written-code-snake-case.md) 与 `naming_guard_test.lua`。
- 保留 `busted` 并提前封装自研 Studio 运行时测试框架。当前 `tests/probes/` 独占贡献条款为 0 条，不存在高频跨端回归需求，提前抽象只会增加维护成本与新协作者定位测试入口的心智负担。

## 后果

- 三端源码树（`client/`、`common/`、`server/`）继续不包含测试目录、测试框架代码和 `QATestCommand`、`QATestReport` 事件通道，四项门禁保持零豁免。
- 验收工作保持单一路径。A 级和 B 级缺口在 `tests/native/spec/` 用 `busted` 补齐，C 级阻塞在编辑器试玩中按 `verify-se-fish` 与 [ADR-0044](0044-editor-local-multiplayer-and-ai-playtest.md) 取证。
- 后续阅读 `eggy-se-lua-test-automation` 技能时，跳过其 `common/test/`、`server/test/`、`client/test/` 接入步骤，只按需参考其日志格式与跨端握手协议设计。
