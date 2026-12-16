---
name: daily-arch-push
description: 向 Daily Arch（日拱）英语学习 App 推送学习内容：每日一句（一卒 / brief）、带 CEFR 等级的短文（日读 / article）、分节的场景学习项目（实战 / scene，例如系统设计面试、机场登机）。当用户说「推到日拱」「推到 Daily Arch」、要求生成每日英语学习内容、或要把某个主题做成英语学习项目时使用。
---

# 向 Daily Arch 推送学习内容

Daily Arch 是一个英语学习 App。它自己不生产内容，内容由你通过 HTTP API 写入。你推送的内容只有令牌的主人能看到。例外：用管理员令牌推的是广播，这台服务器上的所有用户都能看到（返回值里 `scope` 是 `broadcast`），`notify` 也会通知到所有人。

学习者的母语是中文，目标是学英语。所以：**英文是学习对象，中文是讲解语言**。要学的词、句、段落用英文，解释、提示、背景用中文。

## 准备

需要两个环境变量，缺任何一个就先问用户，不要猜：

- `DAILY_ARCH_URL`：服务地址，例如 `https://arch.example.com`
- `DAILY_ARCH_TOKEN`：访问令牌，以 `da_` 开头

不要把令牌打印到对话或日志里。

## 选哪种内容

| 用户想要 | 用 | 接口 |
|---|---|---|
| 一句话、一条金句、一个表达 | 一卒 | `POST /v1/push/brief` |
| 一篇短文、一条新闻、一个知识点的讲解 | 日读 | `POST /v1/push/article` |
| 把一个主题系统地学一遍，分多个环节 | 实战 | `POST /v1/push/scene` |

推实战之前先用 `GET /v1/push/scenes` 看一遍已有的项目，避免重复，见「实战」一节。

所有请求都带 `Authorization: Bearer $DAILY_ARCH_TOKEN` 和 `Content-Type: application/json`。

## 通用规则

1. **先校验再推送**。把同样的请求体发到 `POST /v1/push/validate?kind=brief|article|scene`，它不入库。通过时返回 `200 {"kind":"scene","valid":true}`；不通过时返回 `400` 和错误列表，格式见「错误处理」。通过了再正式推。
   请求体长的时候（实战项目都是）先写进文件，用 `--data-binary @文件` 发送，不要内联在命令里：
   ```bash
   curl -sS -X POST "$DAILY_ARCH_URL/v1/push/validate?kind=scene" \
     -H "Authorization: Bearer $DAILY_ARCH_TOKEN" -H "Content-Type: application/json" \
     --data-binary @scene.json
   ```
2. **`external_id` 必填**，由你自己定，同一内容保持不变（例如 `2026-12-07-url-shortener`）。重复推同一个 `external_id` 是更新，不会产生重复内容。失败重试时务必用同一个值。
   `external_id` 不同就是不同的内容：同一天推两条 `external_id` 不同的一卒，用户会看到两条，后一条不会替换前一条。
3. **`level` 用 CEFR 六级**：`A1` `A2` `B1` `B2` `C1` `C2`。日读和实战必填，一卒可选。判断标准见下文。
4. **只用纯文本和受限 Markdown**（加粗、列表、行内代码）。不要放 HTML、图片、外链资源，会被去掉或拒绝。
5. **不要照搬受版权保护的文章**。读了新闻或文章后，用你自己的话重写成适合学习者等级的短文，并在 `source` 里注明出处名称和链接。
6. **定时发布**：`publish_at` 填带时区的 ISO 8601 时间（例如 `2026-12-07T07:00:00+08:00`）则到点发布；不填立即发布。内容算哪一天，按发布时间在用户所在时区的日期算，用户没说时区就按北京时间。实战项目不支持 `publish_at`，推上去立刻可见。
7. **`notify`**：是否在内容到达时通知用户，默认 `true`，一卒、日读、实战都接受这个字段。一次推很多条时，只给最重要的一条设 `true`。
8. **用户的明确要求优先于这里的建议**。用户说「分 3 节」「100 词以内」，就照用户说的做，即使和配方、建议长度不一样。服务端会拒绝的硬性限制（必填字段、长度上限、块的数量）除外。

## 一卒（brief）

```bash
curl -sS -X POST "$DAILY_ARCH_URL/v1/push/brief" \
  -H "Authorization: Bearer $DAILY_ARCH_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{
    "external_id": "2026-12-07-brief",
    "text": "A pawn moves one square at a time, and still crosses the board.",
    "zh": "卒子一次只走一格，却照样走到了对岸。",
    "level": "A2",
    "source": { "name": "My Agent" }
  }'
```

| 字段 | 必填 | 说明 |
|---|---|---|
| `external_id` | 是 | 幂等键 |
| `text` | 是 | 英文，最多 500 字符，建议一句话 |
| `zh` | 否 | 中文意思，强烈建议带上 |
| `level` | 否 | CEFR 等级 |
| `source` | 否 | `{ "name", "url" }` |
| `publish_at`、`notify` | 否 | 见通用规则 |

## 日读（article）

```json
{
  "external_id": "2026-12-07-url-shortener",
  "category": "tech",
  "level": "B1",
  "title": "How a URL shortener keeps its keys unique",
  "body": "A URL shortener maps a long address to a short key. ...",
  "zh": "短链服务把一个长地址映射成一个短键。……",
  "glossary": [
    { "term": "idempotent", "meaning": "幂等的", "example": "The write API must be idempotent." }
  ],
  "source": { "name": "My Agent", "url": null }
}
```

| 字段 | 必填 | 说明 |
|---|---|---|
| `external_id` | 是 | 幂等键 |
| `category` | 是 | 内置栏目：`world` `politics` `economy` `business` `tech` `ai` `science` `health` `culture` `sports` `life` `climate`；也可以填自定义的小写英文标识 |
| `level` | 是 | CEFR 等级 |
| `title` | 是 | 英文标题 |
| `body` | 是 | 英文正文，最多 20,000 字符。段落之间空一行 |
| `zh` | 否 | 全文中文翻译，段落数与 `body` 一致 |
| `glossary` | 否 | 重点词：`term`、`meaning`，可带 `example` |
| `source` | 否 | 出处 |

建议长度：一篇日读是「每天能读完」的量，150 到 500 词。

## CEFR 等级怎么判断

按学习者读这段内容需要的水平来标，不是按话题的专业程度。

| 等级 | 特征 | 建议句长 |
|---|---|---|
| A1 | 最基础的日常词，现在时，单句 | 8 词以内 |
| A2 | 日常话题，简单过去时和将来时，用 and / but / because 连接 | 12 词以内 |
| B1 | 熟悉话题的连贯短文，有从句，偶尔出现需要查的词 | 15 词左右 |
| B2 | 抽象或专业话题，论证清楚，复合句常见，词汇面较宽 | 20 词左右 |
| C1 | 长而复杂的文本，含蓄的表达，习语，学术或专业文体 | 不限 |
| C2 | 母语者水平的任何文本，细微的语气和风格差异 | 不限 |

用户没指定等级时，先问一次并记住；问不到就用 `B1`。专业话题（如系统设计）的术语本身不抬高等级，把术语放进 `glossary` 或 `vocab` 块即可。

## 实战（scene）

一个实战项目由若干**节**组成，每节由若干**内容块**组成。App 认识 12 种内容块，你自由组合它们来表达不同的教学场景。

写之前必须读：

- `references/blocks.md`：项目格式和 12 种内容块的字段定义。
- `references/recipes.md`：系统设计、旅行等场景该分哪几节、每节用哪些块；以及怎样为新场景设计结构。
- `references/example-scene.json`：一个能通过校验的完整示例。

流程：看已有的项目 → 选配方（或按原则自己设计）→ 写出完整 JSON → 校验 → 推送。

### 先看已有的项目，不要做重复的

动手写之前，先拉一次用户现在能看到的全部实战项目：

```bash
curl -sS "$DAILY_ARCH_URL/v1/push/scenes" -H "Authorization: Bearer $DAILY_ARCH_TOKEN"
```

```json
{
  "scenes": [
    {
      "id": "355767b5-…",
      "external_id": "sd-url-shortener",
      "track": { "key": "system-design", "title": "系统设计" },
      "title": "Design a URL Shortener",
      "title_zh": "设计一个短链服务",
      "summary": "学完之后，你能用英语讲清楚短链服务的需求、架构和关键取舍。",
      "level": "B2",
      "scope": "personal",
      "mine": true,
      "sections": [ { "key": "vocab", "title": "核心词汇" }, { "key": "deep-dive", "title": "Deep Dive · Key Generation" } ],
      "updated_at": "2026-12-08T14:27:17Z"
    }
  ]
}
```

列表里是这个令牌的主人自己推的（`mine` 为 `true`，带 `external_id`）和广播给所有人的（`mine` 为 `false`，没有 `external_id`，你改不了）。只有标题这一层，不带内容；一个都没有时 `scenes` 是空数组。

拿到列表后这样用：

1. **主题已经有了就不要再做一个**。按 `title`、`title_zh`、`summary` 和各节的标题判断，换了说法的同一个主题也算重复（「Design a URL Shortener」和「短链系统设计」是同一个）。
   - 用户只说了一个方向（「再来一个系统设计的」「推点旅行的」）：选一个列表里没有的主题。
   - 用户点名的主题已经有了：告诉用户已经有这个项目，问是更新它、换个角度做一个新的，还是换主题。不要悄悄推一个重复的。
   - 用户明确说要再做一个：照做，但要换角度或难度，并在 `title` 和 `summary` 里体现出区别。
2. **更新已有的项目**：只能更新 `mine` 为 `true` 的，用它原来的 `external_id` 重推，是整体覆盖。
3. **新项目沿用已有的栏目**：主题属于列表里已经有的栏目时，`track` 的 `key` 和 `title` 照抄，不要新起一个意思相同的栏目。
4. **新的 `external_id` 不要和列表里的撞**，否则会把那个项目覆盖掉。

这个接口不占配额。令牌没有实战权限时返回 `403`；返回 `404` 说明服务端是旧版，没有这个接口，这时直接问用户已经有哪些项目。

## 错误处理

失败响应的格式（`issues` 只有校验失败时才有）：

```json
{ "error": { "code": "validation_failed", "message": "request is invalid", "issues": [ { "path": "sections[2].blocks[0].items[3].term", "reason": "required" } ] } }
```

按 `code` 判断是哪种错误，`message` 只是给人看的说明。

| 状态码 | 含义 | 怎么办 |
|---|---|---|
| 400 | 格式错误 | 按 `issues` 里的路径逐条修正后重推 |
| 401 | 令牌无效或已吊销 | 告诉用户去 App 的「Agent 接入」页重新生成 |
| 403 | 令牌没有这类内容的权限 | 告诉用户，不要换别的接口绕过 |
| 413 | 内容超长 | 缩短或拆成多条 |
| 429 | 超过频率（`rate_limited`）或当日配额（`quota_exceeded`） | 超过频率就按响应头 `Retry-After` 等待后重试；当日配额用完就停下并告诉用户 |
| 503 | 服务端暂停了推送 | 停下并告诉用户 |
| 507 | 用户的个人内容存满了 | 告诉用户，由用户决定撤回哪些旧内容 |

配额（每天新建的条数，更新已有内容不占配额）跟用户的账户等级有关，数值由服务器定，以 `GET /v1/push/quota` 返回的为准：

- **免费账户**（`"tier": "free"`）：三类内容加在一起每天有一个总数（默认 20 条，见 `total`），每一类另有自己的上限（默认一卒 20 条，日读 20 篇，实战 5 个）。哪个先到都是 `429 quota_exceeded`。
- **付费账户**（`"tier": "paid"`）：没有每日配额，`limit` 全是 `null`。

```json
{
  "date": "2026-12-07",
  "tier": "free",
  "total": { "limit": 20, "used": 1, "remaining": 19 },
  "quota": { "brief": { "limit": 20, "used": 1, "remaining": 19 }, "article": { "limit": 20, "used": 0, "remaining": 20 }, "scene": { "limit": 5, "used": 0, "remaining": 5 } },
  "storage": { "limit": 2000, "used": 37, "remaining": 1963 },
  "resets_at": "2026-12-07T16:00:00Z"
}
```

要推的条数多于 `total.remaining` 时，先告诉用户今天只能推几条，让用户决定推哪些，不要推到一半被拒。旧版服务端没有 `tier` 和 `total` 两项。

`storage` 是这个用户个人的一卒和日读一共存了多少条，满了就是 `507`。`limit` 为 `null` 表示不限。

推送成功返回 `201`（新建）或 `200`（更新）：

```json
{ "id": "eab248d6-…", "kind": "brief", "status": "created", "scope": "personal", "external_id": "2026-12-07-brief", "publish_at": "2026-12-06T23:00:00Z", "scheduled": false }
```

`status` 是 `created` 或 `updated`。`scheduled` 为 `true` 表示还没到 `publish_at`，用户暂时看不到。实战项目的响应里没有 `publish_at` 和 `scheduled`。`id` 可用于撤回：`DELETE /v1/push/{id}`，成功返回 `204`。

## 推送前自查

- 英文自然、没有语法错误，中文解释准确。
- 等级标注和实际难度相符。
- 每个要学的词和句子都有中文。
- `external_id` 稳定且唯一。
- 实战项目：推之前看过 `GET /v1/push/scenes`，主题和已有的不重复，栏目沿用了已有的。
- 没有照搬原文，出处已注明。
