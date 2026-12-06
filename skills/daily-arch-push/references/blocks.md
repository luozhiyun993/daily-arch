# 实战项目格式与内容块

## 项目

```json
{
  "schema": 1,
  "external_id": "sd-url-shortener",
  "track": { "key": "system-design", "title": "系统设计" },
  "title": "Design a URL Shortener",
  "title_zh": "设计一个短链服务",
  "summary": "学完之后，你能用英语讲清楚短链服务的需求、架构和关键取舍。",
  "level": "B2",
  "minutes": 20,
  "sections": []
}
```

| 字段 | 必填 | 说明 |
|---|---|---|
| `schema` | 是 | 固定填 `1` |
| `external_id` | 是 | 幂等键。重推同一个值会整体覆盖这个项目 |
| `track` | 是 | 栏目。`key` 是小写英文加连字符；`title` 是显示名。`key` 相同的项目在 App 里归到同一个栏目，没有这个 `key` 时自动出现新栏目。常用的栏目见下面 |
| `title` | 是 | 英文标题 |
| `title_zh` | 是 | 中文标题 |
| `summary` | 是 | 一句中文：学完能做到什么 |
| `level` | 是 | CEFR 等级 |
| `minutes` | 否 | 预计总用时 |
| `sections` | 是 | 1 到 12 节 |

整个项目的 JSON 不超过 200 KB。

**栏目用哪个 `key`**：没有接口能列出已有的栏目，所以优先用下面这些约定好的，`title` 也照抄，这样你推的项目会和已有的排在一起。都不合适再自己起一个。

| `key` | `title` |
|---|---|
| `system-design` | 系统设计 |
| `interview` | 面试 |
| `work` | 职场 |
| `travel` | 旅行 |
| `daily-life` | 日常生活 |
| `study` | 学习 |

**哪些规则是服务端强制的**：这份文档里表格标了「必填」的字段、长度和数量的上限、枚举值（`level`、`style`、`practice`、`direction`）、`cells` 数量等于列数、对话里有且只有一个学习者角色、连线引用的节点必须存在，这些不满足会被拒绝（`400`，`issues` 里有路径）。其余写着「建议」「要」的是写好内容的要求，服务端不检查，但不照做学习效果会打折扣。图标名不在表里时不会被拒绝，App 显示一个默认图标。

## 节

```json
{
  "key": "clarify",
  "title": "Clarify Requirements",
  "subtitle": "先问清楚规模和功能",
  "icon": "question",
  "minutes": 3,
  "blocks": []
}
```

| 字段 | 必填 | 说明 |
|---|---|---|
| `key` | 是 | 项目内唯一的小写英文标识。更新项目时保持不变，用户的完成进度靠它对应 |
| `title` | 是 | 节标题，中英文都可以，按这个场景里人们实际的叫法来 |
| `subtitle` | 否 | 一句中文说明 |
| `icon` | 否 | 见下方图标表 |
| `minutes` | 否 | 这一节的时间预算 |
| `blocks` | 是 | 1 到 8 个内容块 |

图标名：`book` `chat` `question` `blocks` `magnifier` `mic` `target` `list` `chart` `code` `lightbulb` `flag` `star` `plane` `ticket` `suitcase` `hotel` `food` `map` `briefcase`。

## 内容块的共同字段

每个块都有：

| 字段 | 必填 | 说明 |
|---|---|---|
| `type` | 是 | 12 种之一 |
| `title` | 否 | 块的小标题，如「常用英文问题」 |
| `fallback` | 否 | 纯文本。旧版 App 不认识这个块时显示它 |

带条目的块，每块最多 30 个条目。下文的「文本对」指 `{ "en": "...", "zh": "..." }`，`zh` 一般可省略，但要学的句子应该带上。

## 1. `vocab` 词汇

```json
{
  "type": "vocab",
  "items": [
    {
      "term": "cardinality",
      "ipa": "/ˌkɑːrdɪˈnæləti/",
      "pos": "n.",
      "meaning": "基数",
      "collocation": "high-cardinality metrics",
      "example": { "en": "High cardinality increases memory usage.", "zh": "高基数会增加内存占用。" }
    }
  ]
}
```

`term` 和 `meaning` 必填。`ipa` 没把握就不填，App 会查词典补上。`collocation` 是最常见的搭配，很值得给。

## 2. `phrases` 句子

```json
{
  "type": "phrases",
  "title": "今天可以练习的表达",
  "items": [
    { "tag": "描述解耦", "en": "We use a queue to decouple ingestion from storage.", "zh": "我们用队列把接入和存储解耦。" }
  ]
}
```

`en` 必填。`tag` 是这句话的用途，用它把句子按功能归类。

## 3. `dialogue` 对话

```json
{
  "type": "dialogue",
  "context": "值机柜台",
  "roles": [
    { "id": "agent", "name": "Agent" },
    { "id": "you", "name": "You", "learner": true }
  ],
  "turns": [
    { "role": "agent", "en": "May I see your passport, please?", "zh": "请出示您的护照。" },
    { "role": "you", "en": "Here you are.", "zh": "给您。", "hint": "把护照递给对方" }
  ]
}
```

有且只有一个角色 `learner: true`。练习时这个角色的台词先隐藏，只显示 `hint`（中文提示该说什么），所以学习者的每句台词都要给 `hint`。服务端不检查 `hint` 有没有；没有的话，练习时那一句只剩一个遮挡块，学习者不知道该说什么。

## 4. `qa` 一个问题，多个答案

用于「同一个问题有不同思路 / 不同情况有不同答法」。

```json
{
  "type": "qa",
  "question": { "zh": "如何处理每秒 10 万个数据点的写入？", "en": "How do we handle 100,000 data points per second?" },
  "answers": [
    {
      "label": "Batch ingestion",
      "zh": "把多个数据点攒成一批再写，减少网络请求和写入开销。",
      "say": [
        { "en": "We can batch incoming data points to reduce network overhead.", "zh": "我们可以批量处理数据点来减少网络开销。" }
      ]
    },
    {
      "label": "Buffering with a queue",
      "zh": "用消息队列削峰，接入和存储各自扩展。",
      "say": [ { "en": "A queue lets us absorb traffic spikes.", "zh": "队列可以吸收流量突增。" } ]
    }
  ],
  "takeaway": { "en": "Batch, buffer, then partition.", "zh": "先批量，再缓冲，然后分区。" }
}
```

`question` 的 `zh` 和 `en` 至少给一个。每个答案：`label` 必填，`zh` 是讲解，`say` 是把这个思路说出口的英文句子（1 到 4 句）。

## 5. `passage` 成段文字

```json
{
  "type": "passage",
  "title": "2 分钟回答模板",
  "practice": "retell",
  "paragraphs": [
    { "label": "Opening", "en": "First, I'd like to clarify the expected write rate and the retention period.", "zh": "首先，我想确认预期的写入速率和保留周期。" }
  ]
}
```

`practice`：`read`（通读，默认）、`recite`（分段遮挡背诵）、`retell`（只显示每段的 `label`，自己复述）。用 `retell` 时每段都要有 `label`。

## 6. `outline` 有序要点

```json
{
  "type": "outline",
  "title": "假设需求",
  "ordered": false,
  "items": [
    { "title": "10,000 instances", "zh": "一万个服务实例" },
    { "title": "Kafka", "detail": "Buffers data and decouples producers from consumers.", "zh": "缓冲数据，解耦生产者和消费者" }
  ]
}
```

流程、清单、回答框架、组件职责都用它。`ordered: true` 时显示编号。

## 7. `compare` 对比

```json
{
  "type": "compare",
  "columns": ["Metrics", "Logs", "Traces"],
  "rows": [
    { "label": "适合", "cells": ["聚合、趋势、告警", "具体事件和上下文", "分布式请求链路"] }
  ],
  "conclusion": { "en": "Use logs or traces for per-user debugging, not metric labels.", "zh": "排查单个用户的问题用日志或链路，不要放进指标标签。" }
}
```

2 到 4 列。每行的 `cells` 数量必须等于列数。

## 8. `diagram` 图

```json
{
  "type": "diagram",
  "direction": "down",
  "nodes": [
    { "id": "c", "label": "Collectors", "sub": "Agents / Apps" },
    { "id": "i", "label": "Ingestion Service" },
    { "id": "q", "label": "Message Queue" }
  ],
  "edges": [
    { "from": "c", "to": "i", "label": "push" },
    { "from": "i", "to": "q" }
  ]
}
```

**不要用字符画画图**，手机上会错位。给出节点和连线，App 自己排版。最多 16 个节点。`direction` 是 `down` 或 `right`。

节点按流程的先后顺序写，App 按这个顺序从上到下（或从左到右）排。可以有回头的线来表示循环，比如模型把工具调用交给执行环境、执行环境再把结果交回模型：两条线会并排画，各带各的标签。标签要短，两三个词以内。

## 9. `code` 代码或数据示例

```json
{ "type": "code", "lang": "text", "caption": "一条带标签的指标", "text": "http_requests_total{service=\"payment\", region=\"us-east\"}" }
```

只用于真正的代码、配置、数据样例。每行尽量不超过 40 个字符。

## 10. `facts` 关键数字

```json
{
  "type": "facts",
  "items": [
    { "value": "100,000 / s", "label": "data points per second", "note": "10,000 × 100 ÷ 10" }
  ]
}
```

最多 4 个。用于数量级估算、关键结论。

## 11. `note` 讲解

```json
{ "type": "note", "style": "key", "text": "**High cardinality** 会产生大量时间序列，增加内存、索引和查询成本。" }
```

`style`：`info`（默认）、`tip`（技巧）、`key`（重点）、`warning`（常见错误）。`text` 支持加粗、列表、行内代码。讲解用中文，夹带的英文术语保留原文。

## 12. `checklist` 自查清单

```json
{
  "type": "checklist",
  "title": "学完你应该能用英语讲清楚",
  "items": [
    { "en": "How do we handle high-throughput ingestion?", "zh": "如何处理高吞吐写入？" }
  ]
}
```

放在最后一节的末尾，3 到 5 条。
