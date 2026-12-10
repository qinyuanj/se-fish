# 钓鱼怎么这么危险啊喂！

蛋仔派对世界版（SE）地图 Lua 源码。

- 目录：`client/`（视图 `client/views/`、状态 `client/store/`、UI token `client/ui/`）、`common/`（规则 `common/rules/`、配置 `common/cfg/`、上游包 `common/packages/`）、`server/`（玩法 `server/gameplay/`、宿主 `server/host/`、运行时 `server/runtime/`）。`data/` 只读；`common/packages/spoke*` 严禁修改。
- 验证命令：`lua tools/cli.lua test fast`、`lua tools/cli.lua test guards`、`lua tools/cli.lua test full --jobs 8`、`lua tools/cli.lua size`、`lua tools/cli.lua emmylua`、`lua tools/cli.lua naming --check`。
- 不可自动化底线：服务端入口须校验客户端输入（含 `Number.IsFiniteNumber`）；玩家离场与视图卸载须成对清理资源与连接；可重入入口须幂等。
- 语言：思考、回复、注释与文档使用中文；代码标识符、文件名与命令保留英文。

## Agent skills

### Issue tracker

Issue 跟踪于 `qinyuanj/se-fish` 的 GitHub Issues，使用 `gh` CLI 操作。详见 `docs/agents/issue-tracker.md`。

### Triage labels

使用五个默认的规范 triage 标签。详见 `docs/agents/triage-labels.md`。

### Domain docs

采用 single-context 布局：根目录 `GLOSSARY.md` 与 `docs/adr/`。详见 `docs/agents/domain.md`。
