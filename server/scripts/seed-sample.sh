#!/bin/bash
# 往服务端推一组示例内容：今天的 1 条一卒 + 2 篇日读，前六天每天 1 条一卒，再加两个实战项目。
# 方便没接 Agent 时也有东西看。
#
#   DA_URL=http://127.0.0.1:8080 DA_TOKEN=da_xxx ./scripts/seed-sample.sh
#
# 用管理员令牌推就是广播（所有人可见），用自己的令牌推就是个人内容。
# 重复执行不会产生重复内容：external_id 带着日期，同一天再推是更新。
set -euo pipefail
: "${DA_URL:?set DA_URL, e.g. http://127.0.0.1:8080}"
: "${DA_TOKEN:?set DA_TOKEN to an access token (da_...)}"
DAY=$(date +%F)

push() {
  local kind=$1 body=$2
  local out status
  out=$(curl -sS -w '\n%{http_code}' -X POST "$DA_URL/v1/push/$kind" \
    -H "Authorization: Bearer $DA_TOKEN" -H "Content-Type: application/json" -d "$body")
  status=${out##*$'\n'}
  if [ "$status" != "200" ] && [ "$status" != "201" ]; then
    echo "push $kind failed ($status): ${out%$'\n'*}" >&2
    exit 1
  fi
  echo "$kind: $status"
}

push brief '{
  "external_id": "sample-'"$DAY"'-brief",
  "text": "A pawn moves one square at a time, and still crosses the board.",
  "zh": "卒子一次只走一格，却照样走到了对岸。",
  "level": "A2",
  "source": { "name": "Daily Arch" }
}'

push article '{
  "external_id": "sample-'"$DAY"'-url-shortener",
  "category": "tech",
  "level": "B1",
  "title": "How a URL shortener keeps its keys unique",
  "body": "A URL shortener maps a long address to a short key. The hard part is not the mapping itself. It is making sure that two different links never receive the same key, even when millions of requests arrive at once.\n\nAn idempotent write means that sending the same request twice has the same effect as sending it once. If a client retries after a timeout, the service returns the existing key instead of creating a new one.\n\nMost designs choose between two approaches:\n\n- Hash the long URL and handle each collision.\n- Hand out numbers from a counter and encode them in base 62.\n\nThe first needs no shared state. The second never collides, but every server must agree on the counter.",
  "zh": "短链服务把一个长地址映射成一个短键。难的不是映射本身，而是保证两个不同的链接永远不会拿到同一个键，哪怕同时涌进来几百万个请求。\n\n幂等的写入是指：同一个请求发两次，效果和发一次一样。客户端超时重试时，服务返回已有的键，而不是再建一个新的。\n\n多数设计在两种做法里选一种：\n\n- 对长地址做哈希，并处理每一次碰撞。\n- 从计数器发号，再用 62 进制编码。\n\n第一种不需要共享状态。第二种永远不会碰撞，但每台服务器都要对计数器达成一致。",
  "glossary": [
    { "term": "idempotent", "meaning": "幂等的：同一操作做一次和做多次，结果相同", "example": "The write API must be idempotent." },
    { "term": "collision", "meaning": "碰撞：两个不同的输入得到了同一个结果" },
    { "term": "shared state", "meaning": "共享状态：多台服务器都要读写的同一份数据" }
  ],
  "source": { "name": "Daily Arch" }
}'

push article '{
  "external_id": "sample-'"$DAY"'-small-models",
  "category": "ai",
  "level": "B2",
  "title": "What small language models are good at",
  "body": "Large language models get most of the attention, but small ones are quietly doing a great deal of useful work. A small model can run on a phone or a laptop, answer in a fraction of a second, and keep private data on the device.\n\nThe trade-off is breadth. A small model knows less about the world and loses track of long instructions more easily. It performs best when the task is narrow and well defined: sorting messages, extracting dates from text, or rewriting a sentence in a different tone.\n\nMany products now combine the two. A small model handles the common cases locally, and only the hard questions are passed on to a larger model in the cloud.",
  "glossary": [
    { "term": "trade-off", "meaning": "取舍：得到一样就要放弃另一样" },
    { "term": "narrow", "meaning": "范围窄的、专门的" }
  ],
  "source": { "name": "Daily Arch" }
}'

# 前六天每天一条一卒，这样翻日期和足迹都有内容。发布时间按 DA_TZ_OFFSET（默认 +08:00）的早上 7 点。
day_ago() { date -v-"$1"d +%F 2>/dev/null || date -d "-$1 day" +%F; }
past_brief() {
  local n=$1 level=$2 text=$3 zh=$4 d
  d=$(day_ago "$n")
  push brief '{
    "external_id": "sample-'"$d"'-brief",
    "text": "'"$text"'",
    "zh": "'"$zh"'",
    "level": "'"$level"'",
    "publish_at": "'"$d"'T07:00:00'"${DA_TZ_OFFSET:-+08:00}"'",
    "notify": false,
    "source": { "name": "Daily Arch" }
  }'
}
past_brief 1 A2 "Small steps every day add up to big results." "每天一小步，积累起来就是大成果。"
past_brief 2 B1 "You do not have to be great to start, but you have to start to be great." "不必很厉害才能开始，但必须开始才能变得厉害。"
past_brief 3 A2 "Practice does not make perfect. Practice makes progress." "练习不会带来完美，练习带来进步。"
past_brief 4 B1 "The best time to plant a tree was twenty years ago. The second best time is now." "种一棵树最好的时间是二十年前，其次是现在。"
past_brief 5 B1 "Fluency comes from the sentences you actually say, not the ones you only read." "流利来自你真正说出口的句子，而不是只读过的句子。"
past_brief 6 A2 "A little progress each day is still progress." "每天进步一点点，也是进步。"

# 两个实战项目：系统设计和旅行。
HERE=$(cd "$(dirname "$0")" && pwd)
for f in "$HERE"/../samples/scene-*.json; do
  out=$(curl -sS -w '\n%{http_code}' -X POST "$DA_URL/v1/push/scene" \
    -H "Authorization: Bearer $DA_TOKEN" -H "Content-Type: application/json" --data-binary @"$f")
  status=${out##*$'\n'}
  if [ "$status" != "200" ] && [ "$status" != "201" ]; then
    echo "push scene $(basename "$f") failed ($status): ${out%$'\n'*}" >&2
    exit 1
  fi
  echo "scene $(basename "$f"): $status"
done
