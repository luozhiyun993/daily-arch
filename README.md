# Daily Arch · 日拱

> 日拱一卒，功不唐捐。每天前进一点，哪怕只是一句。

一款以「小步坚持」为核心的英语学习 App，运行在 iOS 和 macOS 上，两端数据互通。

## 核心功能

1. **每日**：按日期组织的两类内容。
   - **一卒**：最短的内容，通常是一句话，显示在页面顶部卡片和桌面小组件上。
   - **日读**：按栏目分类、带 CEFR 等级（A1 到 C2）的每日推荐文章。可以朗读全文，读到的词跟着高亮，有进度条，可以按句子前后跳。朗读的声音在本机提前合成好，点了就读。
2. **实战**：按场景组织的学习项目，如「系统设计 → Design a URL Shortener」「旅行 → 机场登机」。每个项目由若干节组成，节的结构由内容决定：App 内置 12 种内容块，推送方自由组合。
3. **复盘**：记忆本 + 记忆曲线。任何正文里的词、句、段都可以加入，也可以手动录入。点词有浮窗，显示音标、发音和释义。
4. **划词提问**：读的时候划出一个词、一句话或一段短语，直接问 AI（DeepSeek）。问和答像批注一样留在原文旁边，可以追问，在两端同步。
5. **足迹**：打卡回顾，只用于回看，不催促，断了不清零。
6. **内容通过 API 写入**：运营者的广播，或用户用自己的 Agent 给自己推送定制内容。

## 目录

- [docs/DESIGN.md](docs/DESIGN.md)：设计文档
- [skills/daily-arch-push/](skills/daily-arch-push/)：给 Agent 用的推送 Skill，同时是内容格式的唯一定义
- [server/](server/)：服务端（Go + PostgreSQL），怎么跑见里面的 README
- [app/](app/)：iOS 和 macOS App（SwiftUI），怎么跑见里面的 README
- [HANDOFF.md](HANDOFF.md)：交接与待办

## 状态

设计文档里的 M0 到 M8 都已实现。服务端可以在本地用 Docker 跑，也可以不用 Docker 部署到公网服务器（自带 HTTPS，或者放在 Caddy 后面，见 [server/README.md](server/README.md)）。App 在 iOS 模拟器、iPhone 真机和 Mac 上跑过。交接和待办见 [HANDOFF.md](HANDOFF.md)。
