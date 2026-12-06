# 场景配方

配方是「这类场景该分哪几节、每节用哪些内容块」的经验。App 不认识配方，它只渲染你给的节和块，所以你可以调整、增删，或者为新场景自己设计。

## 设计原则（所有场景通用）

1. **从输入到输出**：先给词，再给句，再让学习者理解一段完整的东西，最后让他自己说出来。
2. **5 到 7 节，总共 15 到 25 分钟**。每节 2 到 5 个块，给每节标 `minutes`。用户指定了节数或时长就按用户的来。
3. **节标题用这个场景里的行话**。系统设计就叫 Clarify Requirements，不要翻译成「需求澄清」；机场就叫「值机柜台」。
4. **第一节是词汇**（`vocab`），8 到 15 个词，都带 `collocation`。
5. **最后一节是完整输出**：一段角色扮演对话或一段可复述的回答，加一个 `checklist`。
6. **中文讲道理，英文给说法**。每个知识点后面跟着「这句话用英语怎么说」（`phrases` 或 `qa` 的 `say`）。
7. **同一个问题有多种答法时用 `qa`**，每种答法一个 `answers` 条目，不要把它们揉成一段。
8. 一节里不要连续放三个以上同类型的块。

## 配方：系统设计面试（`track.key`: `system-design`）

适合「Design X」类题目。等级通常是 B2。

| 节 | `icon` | 分钟 | 内容块 |
|---|---|---|---|
| 核心词汇 | `book` | 3 | `vocab`（10 到 12 个术语）→ `note`（style: key，讲透今天最重要的一个概念）→ 可选 `code`（这个概念的具体例子） |
| Clarify Requirements | `question` | 3 | `phrases`（5 个澄清问题）→ `outline`（假设的需求）→ `facts`（数量级估算，`note` 字段写算式）→ `note`（style: tip） |
| High-Level Design | `blocks` | 4 | `diagram`（整体架构）→ `passage`（一段用英语讲架构的话）→ `outline`（每个组件的职责）→ `phrases`（带 `tag`：描述数据流、描述解耦、描述扩展） |
| Deep Dive 1 · 〈主题〉 | `magnifier` | 4 | `qa`（第一个难点，2 到 4 种思路）→ 可选 `code` 或 `diagram` → `qa`（第二个难点）→ `phrases` |
| Deep Dive 2 · 〈主题〉 | `magnifier` | 3 | `qa` → `compare`（方案取舍）→ `qa` → `phrases` |
| Mock Interview | `mic` | 3 | `note`（面试题原文，英文）→ `outline`（ordered，回答框架）→ `passage`（practice: retell，每段的 `label` 对应框架的一步）→ `phrases`（今天最值得掌握的 8 句）→ `checklist`（3 个核心问题） |

Deep Dive 的主题要根据题目换：短链服务是「键的生成」和「读流量」，监控系统是「写入与存储」和「基数与查询」。每个 Deep Dive 的 `qa` 问题用中文提问并附英文，答案的 `label` 用英文术语。

## 配方：旅行场景（`track.key`: `travel`）

适合机场登机、酒店入住、餐厅点餐、问路。等级通常是 A2 到 B1。

| 节 | `icon` | 分钟 | 内容块 |
|---|---|---|---|
| 核心词汇 | `book` | 3 | `vocab`（8 到 10 个词，例句用场景里真实会听到的话） |
| 流程一览 | `map` | 2 | `outline`（ordered，整个过程的步骤，如 Check-in → Security → Gate → Boarding）→ `note`（style: tip，文化或规则上的提醒） |
| 〈环节一〉，如「值机柜台」 | `ticket` | 4 | `dialogue`（标准流程）→ `phrases`（这个环节的万能句，带 `tag`） |
| 〈环节二〉，如「安检与登机口」 | `suitcase` | 4 | `dialogue` → `phrases`（听得懂就行的广播和指令，`tag` 标「听懂」） |
| 突发情况 | `lightbulb` | 4 | 每种情况一个 `qa`：航班延误、行李超重、找不到登机口。每个 `answers` 是一种应对说法，`label` 写情境（如「礼貌询问」「要求改签」） |
| 完整演练 | `mic` | 4 | `dialogue`（把前面的环节串成一段完整的角色扮演）→ `passage`（practice: recite，一段第一人称的经过叙述）→ `checklist` |

旅行场景的重点是「听懂 + 说出口」，所以对话多、讲解少。`note` 只在确有必要时用。

## 其他场景的思路

- **职场会议**（`workplace`）：词汇 → 开场与议程（`phrases`）→ 表达观点与反对（`qa`：同一立场的委婉说法和直接说法）→ 推进与总结（`phrases` + `outline`）→ 模拟会议（`dialogue`）。
- **技术分享 / 读文档**（`tech-reading`）：词汇 → 导读（`note` + `outline`）→ 原文精读（`passage`）→ 关键概念（`qa` + `code`）→ 用自己的话复述（`passage` retell + `checklist`）。
- **面试自我介绍**（`interview`）：词汇 → 结构（`outline`）→ 三个版本的回答（`qa`：30 秒 / 1 分钟 / 2 分钟）→ 追问应对（`qa`）→ 模拟（`dialogue`）。

## 为新场景设计结构

没有现成配方时，按这个顺序想：

1. 这个场景里，学习者最终要**做成什么事**？（独立办完登机 / 讲完一道设计题）把它写成 `summary` 和最后的 `checklist`。
2. 这件事在真实世界里**分哪几个阶段**？每个阶段一节，用行话命名。
3. 每个阶段是「对话为主」还是「讲解为主」？对话为主用 `dialogue` + `phrases`；讲解为主用 `note` / `diagram` / `qa` + `phrases`。
4. 哪些地方**会出岔子或有多种选择**？这些地方用 `qa`。
5. 开头加词汇节，结尾加完整输出节。
