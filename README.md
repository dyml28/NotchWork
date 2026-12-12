# NotchWork（个人工作台）

macOS 桌面悬浮桌宠 AI 助手：桌面上一只可以拖动的小龙，点它弹出面板，集中查看和处理同时开着的各个 AI 对话和日常事务。

## 主要功能

面板分几个页签：

- **助手**：一句话交代事情，由总管分派给各功能的小助手去做（说明文件在 `assistant/helpers/`）。
- **AI 待办**：Orca 里「需要你」决定的事项，可以在面板里直接选答案回复。
- **备忘**：随手记录，支持图片。
- **对话**：Kiro、Orca、灵基等工具里登记的 AI 对话，按工作分组，显示谁在等谁、下一步；附带待测清单和主题卡片。
- **动作**：存下来的一键动作（固定脚本或交给 AI 的提示词），可带参数。
- **云之家**：未读消息的 AI 总结和 @我 提醒。

「进行中」页签（本机此刻在跑的 AI 会话）目前隐藏了入口，进行中的会话数只看小龙尾尖的绿色圆点（没有就不显示）；代码和读取都保留，`notchctl run` 照常可用，`NotchModel.runningTabVisible` 改回 `true` 即可恢复页签。

配套命令行：

- `worktrack.py`：对话登记和问题库，各 AI 工具按全局规则调用，桌宠读同一个数据文件。
- `notchctl`：在命令行读写桌宠里的数据（桌宠需开着）。
- `actions_digest.py`：从历史对话里整理素材，给「找可固化的流程」用。
- `rules/rule-template.md`：写进各 AI 工具全局规则的「对话跟进」模板。

## 构建和运行

需要 macOS 14 及以上、Swift 5.9 及以上（Xcode 命令行工具）。

```sh
# 调试运行
cd App && swift run

# 编译 release 版，装到 ~/Applications/个人工作台.app，
# 并把命令行和规则模板放到 ~/Documents/个人工作台/bin
./install.sh
```

运行数据（对话登记、备忘等）存在 `~/Documents/个人工作台`，不在仓库里。

## 测试

```sh
python3 tests/test_worktrack.py   # 登记脚本
python3 tests/test_hub.py         # 后台入口和 notchctl（无界面）
```
