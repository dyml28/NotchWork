# NotchWork（个人工作台）

macOS 桌面悬浮桌宠 AI 助手：桌面上一只可以拖动的小龙，点它弹出面板，集中查看和处理同时开着的各个 AI 对话和日常事务。

## 主要功能

面板分几个页签：

- **助手**：一句话交代事情。两层：总管判断归谁，交给负责的 bot 去做，做完汇报。bot 名单不写死：`assistant/helpers/` 里每个说明文件就是一个 bot（文件头写名字、一句话职责、能用的能力即 notchctl 命令组；自带的 AI 待办、备忘、对话、进行中、动作标为内置），放一个文件就多一个 bot。bot 之间能用 `notchctl bot ask` 互相叫：最多 3 层，不能叫回调用链上已有的 bot，被叫的最多做 10 分钟，点「停止」整条链一起停；聊天里显示成嵌套卡片。
- **AI 待办**：Orca 里「需要你」决定的事项，可以在面板里直接选答案回复。
- **备忘**：随手记录，支持图片。
- **对话**：Kiro、Orca、灵基等工具里登记的 AI 对话，按工作分组，显示谁在等谁、下一步；附带待测清单和主题卡片。卡片上能直接回复（Kiro、Orca、灵基、Kiro Crew）；顶上「＋ Kiro Crew」能在 Kiro Crew 后台新开会话，过程和结果在桌宠里看，之后能接着说（需要本机装了并开着 Kiro Crew，走它自带的 `kirocrew chat --headless`）。
- **动作**：存下来的一键动作（固定脚本或交给 AI 的提示词），可带参数。

「进行中」页签（本机此刻在跑的 AI 会话）目前隐藏了入口，进行中的会话数只看小龙尾尖的绿色圆点（没有就不显示）；代码和读取都保留，`notchctl run` 照常可用，`NotchModel.runningTabVisible` 改回 `true` 即可恢复页签。

## AI 运行环境和外部工具

只支持下面这六种（Gemini CLI、OpenCode、Qwen Code、Cursor CLI 已移除），都是选填，装哪个用哪个：

| 运行环境 | 命令 | 后台一次性问答 | 「助手」页签（ACP） | 一键安装 |
|---|---|---|---|---|
| Kiro | `kiro-cli` | ✓ | ✓ | 官方脚本 |
| 灵基 | `lingee-cli`（找不到时用灵基客户端自带的 `lingeebuild`） | ✓ | ✓ | npm |
| Orca | Orca.app 自带的 `orca` | —（AI 待办、回复 Orca 对话用） | — | 只给官网链接 |
| Claude Code | `claude` | ✓ | — | 官方脚本 |
| Codex | `codex` | ✓ | — | npm |
| ZCode | ZCode.app 自带 | ✓ | — | 只给官网链接 |

- **设置 → 默认 AI**：一键动作、新建动作的判断、找可固化流程、每晚整合、主题卡片都用它；默认是本机第一个装了的（按 Kiro、灵基、Claude Code、Codex、ZCode 的顺序）。以前选过已移除的工具（默认 AI 或助手页签的切换），自动换成剩下能用的第一个。一个都没装时各处提示到设置里安装。回复 Kiro 对话固定用 Kiro。
- **能不能用**：装了但没登录、模型不可用、账号停用的，设置里显示「已装，不可用」并写原因，可「重新检测」。检测在后台做、结果缓存 12 小时（`Health.swift`），弹窗只读结果。
- **弹窗只显示能用的**：点小龙弹出的面板里（如「助手」页签的切换），只列本机已经装好、而且能用的 AI，不放安装、更新按钮；一个都没装时提示一句，并给「打开设置 → 外部工具」的入口。在设置里装好后，弹窗里马上出现。
- **设置 → 外部工具**（客户端窗口的设置页，完整支持列表只在这里）：列出上面这些，显示是否已装、版本、位置；没装的「一键安装」，装了的「更新」，过程和输出显示在面板里，失败时给原因和可复制的手动命令。npm 包按本机 npm 自己的配置装（下载源、全局目录都不改），没有 npm 时只提示先装 Node。
- **Orca**：设置里显示是否装了、版本、位置（`/Applications/Orca.app/Contents/Resources/bin/orca`），没装只给官网链接；没装时 AI 待办页签顶上提示「本机没装 Orca」并给下载链接，回复 Orca 对话失败时写明没装。
- 只读的问答各家用自己的只读方式（Kiro 工具名单、Claude `--allowedTools`、Codex `read-only` 沙盒、ZCode `plan`）。
- 找命令统一走常见安装目录 + 登录 shell 的 PATH（`Runtimes.swift` 的 `ToolFinder`）。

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

`install.sh` 用 `sign.sh` 签名：第一次会在 `~/Library/Application Support/NotchWork/` 生成一个本机自用的签名证书（单独的钥匙串，不动登录钥匙串），以后每次都用它。这样重装后系统还认得是同一个程序，「访问文稿」的权限点过一次就不再问。换成这种签名后的第一次启动还会问一次。启动时如果系统在问权限，小龙会先出来，旁边提示「小龙在等你点允许」，点完再加载数据。

## 测试

```sh
python3 tests/test_worktrack.py   # 登记脚本
python3 tests/test_hub.py         # 后台入口和 notchctl（无界面）
python3 tests/test_runtimes.py    # 外部工具和 AI 运行环境（假命令，不联网）
python3 tests/test_runtimes.py --install --real --acp   # 另装到临时目录、真跑一次问答、ACP 握手
```
