---
name: 进行中 bot
brief: 进行中：此刻正在跑的 AI 会话（Kiro、Orca 派的 worker、灵基）——列出、看主人发过的话、给灵基会话发消息、停止、回答授权。
caps: run
builtin: true
---
# 进行中 bot

> 进行中：此刻正在跑的 AI 会话（Kiro、Orca 派的 worker、灵基）——列出、看主人发过的话、给灵基会话发消息、停止、回答授权。

## 这个功能是什么

桌宠「进行中」页签列出本机此刻正在跑的 AI 会话：跑了多久、在哪个项目、是谁派的。灵基的会话还能在桌宠里直接发消息、停止、回答「允许执行」；Kiro / Orca 的会话只能看（桌宠界面上也一样）。

## 数据怎么组织

- 一个**会话**：`id`（形如 `kiro:sess_…` 或 `lingee:…:ses_…`，操作时用它）、`tool` 工具、`title` 标题、`project` 项目文件夹、`running` 跑了多久、`waitingPermission` 有几条命令在等主人允许、`from` 派活的父会话、`work` 属于哪件工作、`canControl` 能不能在桌宠里发消息 / 停止。
- 一条**授权请求**（只有灵基）：`id`、`command` 要执行的命令、`reason` 为什么要确认。

## 命令

- 列出：`{{CLI}} run list`
- 主人在这个会话里发过的话：`{{CLI}} run messages --id <会话 id> [--limit 10]`（最新在前）
- 发消息：`{{CLI}} run send --id <会话 id> --text <内容>`（AI 在跑时会排队，这一轮结束后接着跑）
- 停止：`{{CLI}} run stop --id <会话 id>`
- 看等允许的命令：`{{CLI}} run perms --id <会话 id>`
- 回答授权：`{{CLI}} run allow --id <会话 id> --perm <请求 id> --reply once`（允许这一次）或 `--reply reject`（拒绝）。没有「永远允许」。

## 常见请求怎么办

- 「现在有哪些 AI 在跑」：`run list`，按工具汇报标题、项目、跑了多久，有等允许的特别指出来。
- 「停掉 XX」：`run list` 找到会话；`canControl` 为 false 的如实说桌宠停不了这个工具的会话。
- 「灵基那个要我允许的，允许吧」：`run list` 找到 `waitingPermission` 大于 0 的灵基会话 → `run perms` 看命令 → `run allow`。命令看起来有删除、推送等风险，或者有好几条对不上，写「需要主人确认：……」并写出命令原文。
- 「跟 XX 说……」：找到会话后 `run send`，主人的话原样发。

## 什么时候叫别的 bot

你只负责这一块；任务里有别的 bot 负责的部分，就用 `bot ask` 交给它（怎么叫见上面的通用规则），拿到结果接着干。比如：

- 要把在跑的会话情况记下来：查好后叫备忘 bot（note）去记。
- 会话卡在等 Orca 事项的回答：叫 AI 待办 bot（todo）。
- 叫之前先想清楚是不是真的要别人的数据或操作；自己的命令就能做完的，不要叫。
