# Issue 跟踪：GitHub

本仓库的 issue 与 spec 均保存在 GitHub Issues 中。所有操作均使用 `gh` CLI。

## 约定

- **创建 issue**：`gh issue create --title "..." --body "..."`。多行正文使用 heredoc。
- **读取 issue**：`gh issue view <number> --json number,title,body,labels,comments`。
- **列出 issue**：`gh issue list --state open --json number,title,body,labels,comments --jq '[.[] | {number, title, body, labels: [.labels[].name], comments: [.comments[].body]}]'`，并按需添加 `--label` 与 `--state` 过滤条件。
- **将 issue 设为父 issue 的子项**：`gh issue create --parent <parent> ...`，或之后执行 `gh issue edit <parent> --add-sub-issue <child>`（`gh` 2.94+）。旧版 `gh`：`gh api --method POST repos/<owner>/<repo>/issues/<parent>/sub_issues -F sub_issue_id=<child-db-id>`（数据库 id，见下方 **阻塞关系**）。无法使用子 issue 时，在子 issue 正文顶部写入 `Part of #<parent>`。
- **阻塞关系**：使用 GitHub **原生 issue 依赖关系**，这是规范且可在 UI 中查看的表示方式。通过 `gh issue create --blocked-by <n>,<n> ...` 或 `gh issue edit <child> --add-blocked-by <blocker>` 添加依赖（`gh` 2.94+）。旧版 `gh`：`gh api --method POST repos/<owner>/<repo>/issues/<child>/dependencies/blocked_by -F issue_id=<blocker-db-id>`，其中 `<blocker-db-id>` 是阻塞方的数值**数据库 id**（通过 `gh api repos/<owner>/<repo>/issues/<n> --jq .id` 获取，不是 `#number` 或 `node_id`）。无法使用依赖关系时，在子 issue 正文顶部写入 `Blocked by: #<n>, #<n>`。所有阻塞项均关闭后，ticket 才解除阻塞。
- **统计未关闭的阻塞项**：`gh api repos/<owner>/<repo>/issues/<n> --jq .issue_dependencies_summary.blocked_by`（仅统计未关闭的阻塞项；0 表示可以开始）。`gh issue view <n> --json blockedBy` 也会列出已关闭的阻塞项，因此需要过滤：`--jq '[.blockedBy.nodes[] | select(.state == "OPEN")] | length'`。
- **评论 issue**：`gh issue comment <number> --body "..."`。
- **添加 / 移除标签**：`gh issue edit <number> --add-label "..."` / `--remove-label "..."`。
- **关闭**：先通过 `gh issue comment <number> --body "..."` 发布说明，再执行 `gh issue close <number>`。对于已关闭的 issue，`gh issue close --comment` 会丢弃评论，但仍以状态码 0 退出。

通过 `git remote -v` 推断仓库；在 clone 内运行时，`gh` 会自动完成此操作。

仅在用户自己的仓库中创建 issue。除非用户拥有 `mattpocock/skills`（这些技能的来源仓库），否则不要向其中创建 issue。在 fork 中，`gh` 可能默认指向上游父仓库，因此每个会话首次执行 `gh issue create` 前，应通过 `gh repo view --json nameWithOwner` 检查目标；如果不是用户的仓库，应向用户确认。

## 将 Pull Request 作为 triage 来源

**将 PR 作为请求来源：否。** _（如果本仓库将外部 PR 视为功能请求，则改为 `yes`；`/triage` 会读取此标志。）_

设为 `yes` 时，PR 使用与 issue 相同的标签和状态，并改用对应的 `gh pr` 命令：

- **读取 PR**：先执行 `gh pr view <number>`，再执行 `gh pr view <number> --comments`（在非 TTY 环境中，`--comments` 只输出评论，不输出正文）；通过 `gh pr diff <number>` 查看 diff。
- **列出需要 triage 的外部 PR**：`gh api --paginate 'repos/{owner}/{repo}/pulls?state=open' --jq '.[] | select(.author_association | IN("OWNER","MEMBER","COLLABORATOR") | not) | {number, title, author: .user.login, author_association, labels: [.labels[].name]}'`。
- **评论 / 添加标签 / 关闭**：`gh pr comment`、`gh pr edit --add-label`/`--remove-label`、`gh pr close`。

GitHub 的 issue 与 PR 共用编号空间，因此单独的 `#42` 可能指向任意一种：先通过 `gh pr view 42` 解析，失败后改用 `gh issue view 42`。

## 当技能要求“发布到 issue tracker”时

创建一个 GitHub issue。

## 当技能要求“获取相关 ticket”时

按照上方 **读取 issue** 的方式读取。

## Wayfinding 操作

供 `/wayfinder` 使用。**map** 是单个 issue，其**子** issue 是 ticket。

- **Map**：一个带有 `wayfinder:map` 标签的 issue，正文保存 Notes / Decisions-so-far / Fog。使用 `gh issue create --label wayfinder:map` 创建。
- **子 ticket**：通过 GitHub 子 issue 关联到 map 的 issue（见 **将 issue 设为父 issue 的子项**）。无法使用子 issue 时，将子项加入 map 正文的任务列表，并在子 issue 正文顶部写入 `Part of #<map>`。标签为 `wayfinder:<type>`（`research`/`prototype`/`grilling`/`task`）。认领后，将 ticket 指派给负责推进的开发者。
- **阻塞关系**：见 **约定** 中的 **阻塞关系**。
- **Frontier 查询**：列出 map 的未关闭子项（`gh issue list --state open`，范围限定为 map 的子 issue / 任务列表），排除仍有未关闭阻塞项（见 **统计未关闭的阻塞项**，或未关闭 issue 的 `Blocked by` 行）或已有 assignee 的项；按 map 中的顺序选择第一项。
- **认领**：`gh issue edit <n> --add-assignee @me`，作为会话的首次写操作。
- **解决**：先执行 `gh issue comment <n> --body "<answer>"`，再执行 `gh issue close <n>`，最后向 map 的 Decisions-so-far 追加上下文指针（gist + 链接）。
