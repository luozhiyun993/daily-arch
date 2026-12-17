# Daily Arch 服务端

Go + PostgreSQL。功能：新建用户、设备关联、用户分级（免费 / 付费）、Agent 令牌、限流和配额、三种内容（一卒 / 日读 / 实战）的写入和读取、查词典、学习数据同步。接口定义见 [设计文档第 7 节](../docs/DESIGN.md)，推送的请求体格式见 [推送 Skill](../skills/daily-arch-push/SKILL.md)。

## 跑起来

需要 Docker。

```bash
cd server
cp .env.example .env        # 改掉 DA_DB_PASSWORD 和 DA_REGISTRATION_CODE
docker compose up -d --build
curl http://127.0.0.1:8080/healthz
```

国内构建镜像慢的话，在 `.env` 里打开 `GOPROXY=https://goproxy.cn,direct`。

要让同一 Wi-Fi 下的手机连上，把 `.env` 里的 `DA_BIND` 改成 `0.0.0.0`，手机上填这台电脑的局域网地址。这样走的是明文 HTTP，只适合在自己的局域网里用；放到公网之前要在前面加 HTTPS（设计文档里计划用 Caddy，还没配）。

## 用 curl 走一遍

```bash
U=http://127.0.0.1:8080

# 1. 第一台设备：新建用户。返回设备凭证和恢复码，都只显示这一次。
curl -sS -X POST $U/v1/users -H 'Content-Type: application/json' \
  -d '{"registration_code":"<.env 里的注册口令>","device":{"name":"iPhone","platform":"ios"}}'

# 2. 设备凭证换会话令牌（24 小时有效）
curl -sS -X POST $U/v1/sessions -H 'Content-Type: application/json' \
  -d '{"device_credential":"dadev_..."}'

# 3. 给自己的 Agent 建一个访问令牌，只显示这一次
curl -sS -X POST $U/v1/tokens -H 'Authorization: Bearer dasess_...' \
  -H 'Content-Type: application/json' -d '{"name":"my agent"}'

# 4. 用访问令牌推一条一卒
curl -sS -X POST $U/v1/push/brief -H 'Authorization: Bearer da_...' \
  -H 'Content-Type: application/json' \
  -d '{"external_id":"2026-12-07-brief","text":"A pawn moves one square at a time, and still crosses the board."}'

# 4b. 看这个令牌的主人现在有哪些实战项目（自己推的和广播，只有标题）。Agent 生成新项目之前用它避开重复的主题
curl -sS $U/v1/push/scenes -H 'Authorization: Bearer da_...'

# 5. 读回今天的内容
curl -sS $U/v1/daily -H 'Authorization: Bearer dasess_...'

# 6. 就一句话向 AI 提问（要先配 DA_AI_API_KEY，见「划词提问」）。-N 让回答一段一段地打出来
curl -sSN -X POST $U/v1/ai/ask -H 'Authorization: Bearer dasess_...' \
  -H 'Content-Type: application/json' \
  -d '{"quote":"which is why retries are safe","context":"An idempotent write has the same effect no matter how many times it is sent, which is why retries are safe.","level":"B1","messages":[{"role":"user","content":"这句话的结构是怎样的？"}]}'
```

三种凭证看前缀就能分清：`dadev_` 是设备凭证（长期，存在设备钥匙串里），`dasess_` 是会话令牌（App 调接口用），`da_` 是访问令牌（Agent 推内容用）。库里只存它们的哈希。

## 词典

App 里点一个词出的释义来自 [ECDICT](https://github.com/skywind3000/ECDICT)（MIT 许可，约 77 万词条）。词典数据不在仓库里（66 MB），需要自己下载后导入一次：

```bash
curl -L -o ecdict.csv https://raw.githubusercontent.com/skywind3000/ECDICT/master/ecdict.csv
docker compose exec -T server dailyarch import-dict - < ecdict.csv
```

导入大约 5 秒，重复执行是整体替换。没导入时 `/v1/dict/{word}` 返回 `503 dict_not_loaded`，App 里点词会提示查不到，其他功能不受影响。数据存在数据库的卷里，重建容器不会丢；删掉卷（`docker compose down -v`）之后要重新导入。

查词时会自动还原词形：查 `running` 找不到独立词条时回到 `run`，返回里的 `lemma` 就是原形的词条。

## 示例内容

没接 Agent 时想先看到点东西，可以推一组示例：当天的 1 条一卒和 2 篇日读、前 6 天每天 1 条一卒、2 个实战项目（`samples/` 下的两个 JSON，合起来用到了全部 12 种内容块）。

```bash
DA_URL=http://127.0.0.1:8080 DA_TOKEN=da_... ./scripts/seed-sample.sh
```

用管理员令牌推就是广播，用自己的令牌推就是个人内容。重复执行是更新，不会重复。

## 广播内容

广播对所有用户可见，只有管理员令牌能写。管理员令牌用命令创建：

```bash
docker compose exec server dailyarch admin-token -name broadcast
```

用它推送时不用写 `scope`，默认就是广播；它不受每日配额限制。

## 管理命令

```bash
docker compose exec server dailyarch admin-token -name NAME   # 创建管理员令牌
docker compose exec server dailyarch revoke-token TOKEN_ID    # 吊销任意令牌
docker compose exec server dailyarch disable-user USER_ID     # 禁用用户，加 -undo 恢复
docker compose exec server dailyarch users                    # 列出用户：ID、等级、最近活跃时间
docker compose exec server dailyarch set-tier USER_ID paid    # 把用户设成付费（paid）或免费（free）；后台里也能改
docker compose exec -T server dailyarch import-dict - < ecdict.csv   # 导入词典，见上面「词典」
```

被禁用（停用）的用户，设备凭证、会话、访问令牌都不认，接口回 `403 account_disabled`；恢复码当成不对的码。恢复（`-undo`）之后原来的设备和令牌照常能用。要暂停所有人的推送，把 `.env` 里的 `DA_WRITES_ENABLED` 设成 `false` 再 `docker compose up -d`。

## 用户分级

用户分两级：免费（`free`）和付费（`paid`）。

| | 免费 | 付费 |
|---|---|---|
| Agent 每天能新推的内容 | 一共 `DA_FREE_PUSH_PER_DAY` 条（默认 20，一卒、日读、实战加在一起），同时受每类的 `DA_QUOTA_*` 限制 | 不限 |
| 向 AI 提问、让 AI 改写 | 不能（`DA_FREE_AI=true` 可以放开） | 能，受 `DA_AI_PER_DAY` 限制 |
| 选中翻译 | 不能（`DA_FREE_TRANSLATE=true` 可以放开） | 能，受 `DA_AI_TRANSLATE_PER_DAY` 限制 |

个人内容总数（`DA_MAX_PERSONAL_ITEMS`）、令牌数、请求频率这些防滥用的上限两级都一样。

- 新用户是哪一级由 `DA_DEFAULT_TIER` 决定。**默认是 `paid`**，也就是不分级，和加这个功能之前一样：自己搭、自己用的服务器什么都不用改。
- 要对外开放的服务器：`DA_OPEN_REGISTRATION=true`（不用注册口令就能新建用户）加 `DA_DEFAULT_TIER=free`。新来的人是免费账户，花不到 AI 的钱；按地址的注册限流（`DA_REGISTER_PER_HOUR`）照常生效。
- 把某个人改成付费：让他在 App 的「我的 › 账户」里复制用户 ID 发给你，然后在后台（见下一节）里搜这个 ID，点「付费」。马上生效，他不用重新登录，Agent 的令牌也不用换。命令行也能改：`dailyarch set-tier USER_ID paid`，改回去是 `set-tier USER_ID free`。
- 升级到带分级的版本时，库里已经有的用户全部记成付费（迁移 `0005_tiers.sql`），待遇不变。
- 服务端不管收钱这件事，只记等级。
- 免费用户调提问或翻译接口返回 `403 upgrade_required`；每日总数用完返回 `429 quota_exceeded`。
- `GET /v1/server`（不用登录）返回这台服务器怎么收新用户（`open` / `code` / `closed`）和新账户的限制，App 的引导页靠它写说明；`GET /v1/account` 返回登录着的用户的 ID、等级和限制。

## 后台

浏览器打开 `服务器地址/admin`（本机是 <http://127.0.0.1:8080/admin>），填管理员令牌（`dailyarch admin-token -name dashboard` 建一个专门给后台用的）。上面三个分页：概览、用户、模型。

**概览**

- **今天**：用户数（免费、付费各多少）、今天活跃的人数、推送的条数、AI 提问和选中翻译的次数、花掉的 token，旁边是昨天的数。
- **最近 30 天**：三张图，每天的推送、AI 调用（提问和翻译）、token（输入和输出）。鼠标移上去看那一天的数；「看表格」是同样的数字列成表。

**用户**

- 每人一行，有用户 ID、设备名、推送 / 提问 / 翻译 / token、最近动静和注册时间。用量可以看今天、最近 7 天、最近 30 天；可以只看免费或付费、只看多少天没动静的或者已停用的、按 ID / 备注 / 设备名搜、点表头排序。看「今天」时，免费用户的推送写成「已用 / 上限」。
- **改等级**：点那一行的「免费」或「付费」，马上生效。
- **备注**：给用户写一行字（这个人是谁、什么时候开通的）。只有后台看得到，用户自己看不到。
- **详情**：点开一个人，看他的设备、Agent 令牌、存了多少东西、最近 30 天每天的用量。在这里可以移除某台设备、吊销某个令牌、停用或恢复、删除这个用户。
- **停用**：他的 App 连不上服务器（接口回 `403 account_disabled`，App 提示账户已停用），Agent 令牌不能再推，恢复码也用不了。服务器上的数据和 App 本机的数据都留着，点「恢复」之后照常用，不用重新登录。服务器特意不回 401：App 收到 401 会当成这台设备被移除了，清掉本机的凭证和学习数据。
- **删除**：人和他的全部数据（设备、令牌、推过的内容、学习记录、用量）一起删掉，**不能恢复**。删之前会问一句。
- **成批操作**：勾上几行（表头的框是全选眼前列出来的），可以一起改等级、停用、恢复、删除。勾选只对眼前列出来的人有效：换了筛选或搜索之后看不见的人会自动取消勾选。
- **清理不活跃的用户**：状态选「7 / 30 / 90 天以上没动静」，全选，删除。这样删的时候服务器会再核对一遍：名单取回来之后又用起来的人不删。
- 「最近动静」是 App 连上来或者他的 Agent 令牌被用过的时间，两个里取晚的。

**模型**

- 在页面上改 AI 的接口地址、模型名、API 密钥、思考开关、一次回答的上限，**保存即生效，不用改环境变量再重启**。也可以整个关掉 AI（配置留着）。
- 「测试连接」拿表单里的配置（不保存）真的问上游一句话，告诉你通没通、用了多久、上游报没报 token 用量；不通时说出原因和上游的原话。
- 保存过之后以后台的为准，环境变量里的 `DA_AI_*`（地址、模型、密钥、思考、上限、要不要报用量）不再起作用；「恢复成服务器环境变量里的配置」可以退回去。
- **密钥只进不出**：存在数据库里（`settings` 表，明文，数据库备份里会带着它），页面上只显示「存了没有」和末四位，接口不会把完整的密钥发回浏览器，日志里也没有。
- 换接口地址（协议、主机或端口变了）时必须把密钥重新填一遍：存着的密钥只会发给它原来的那个地址，拿到管理员令牌的人没法靠改地址把它骗走。
- 地址是明文 HTTP 时页面会提醒：密钥和用户提问的内容会不加密地发出去（本机地址不提醒）。

几件要知道的事：

- 页面本身谁都能打开，里面没有数据；数据接口（`/v1/admin/…`）只认管理员令牌，普通用户的 Agent 令牌和会话令牌都不行。**管理员令牌能看到全部用户、能改等级、能停用和删除用户、能改 AI 的配置（包括让服务器往它指定的地址发请求）、能推广播，别给别人。** 不用了就 `revoke-token`。
- 系统用户（管理员令牌和广播内容挂在它名下）不在用户表里，后台动不了它。
- 后台接口的限流和推送接口分开算（每个管理员令牌每分钟 240 次），不占 `DA_RATE_PER_MIN` 的额度。不是管理员的令牌打到后台接口，照旧按 `DA_RATE_PER_MIN` 限流。
- 「API 密钥」那一格不收日拱自己的令牌（`da_` 开头的）：浏览器的密码管理器有可能把登录时的管理员令牌自动填进去，这种东西不能当成密钥存下来发给上游。
- 令牌存在浏览器的那一个标签页里（`sessionStorage`），关掉标签页就没了，不写 cookie。放在公网上时要走 HTTPS。
- 页面不加载任何外部资源，内容安全策略只允许它自己的脚本和样式。
- **token 是上游在每次回答结束时报的**（请求里带 `stream_options.include_usage`）。用户中途点了停止、或者连接断了的那一次记不到，所以这个数比账单略少，看趋势和「谁用得多」够用，对账以上游的账单为准。上游不认识这个参数时设 `DA_AI_REPORT_USAGE=false`，token 就一直是 0，次数照常记。升级到这个版本之前的 token 没有记录。
- 推送只算用户的 Agent 推的，运营者自己推的广播不算。「活跃」指当天推过内容或用过 AI，光打开 App 读文章不算（服务端不按天记这个）。
- 一天从哪里算起跟配额一样，按 `DA_TZ`。

## 配置

全部通过环境变量，`docker-compose.yml` 从 `.env` 读取。

| 变量 | 默认 | 说明 |
|---|---|---|
| `DA_DATABASE_URL` | 必填 | PostgreSQL 连接地址（Compose 里自动拼好） |
| `DA_REGISTRATION_CODE` | 空 | 注册口令。为空时不允许新建用户（除非开放注册） |
| `DA_OPEN_REGISTRATION` | `false` | 设为 `true` 后不用注册口令就能新建用户 |
| `DA_DEFAULT_TIER` | `paid` | 新用户的等级：`free` 或 `paid`。见上面「用户分级」 |
| `DA_FREE_PUSH_PER_DAY` | `20` | 免费用户每天新建的内容总数，`0` 表示不限 |
| `DA_FREE_AI` / `DA_FREE_TRANSLATE` | `false` / `false` | 免费用户能不能提问、能不能用选中翻译 |
| `DA_LISTEN` | `:8080` | 监听地址 |
| `DA_TIMEZONE` | `Asia/Shanghai` | 内容属于哪一天、配额何时重置，都按它算 |
| `DA_WRITES_ENABLED` | `true` | 全局写入开关 |
| `DA_TRUST_PROXY` | `false` | 在反向代理后面时设为 `true` |
| `DA_TLS_CERT`、`DA_TLS_KEY` | 空 | 证书和私钥文件的路径。两个都设了就直接提供 HTTPS，文件更新后自动重新加载 |
| `DA_RATE_PER_MIN` | `30` | 每个访问令牌每分钟的请求数 |
| `DA_IP_RATE_PER_MIN` | `300` | 每个地址每分钟的请求数 |
| `DA_REGISTER_PER_HOUR` | `5` | 每个地址每小时的注册尝试次数 |
| `DA_QUOTA_BRIEF` / `DA_QUOTA_ARTICLE` / `DA_QUOTA_SCENE` | `20` / `20` / `5` | 免费用户每天新建的条数（每类各算各的）。付费用户没有每日配额 |
| `DA_MAX_TOKENS` | `5` | 每用户的访问令牌数 |
| `DA_MAX_PERSONAL_ITEMS` | `2000` | 每用户的个人内容条数 |
| `DA_MAX_SYNC_RECORDS` | `200000` | 每用户的学习数据条数（记忆本条目、复习记录、进度、足迹、提问加起来）。超过后同步返回 `507 storage_full` |
| `DA_AI_API_KEY` | 空 | 划词提问用的密钥。为空时这个功能关闭（`/v1/ai/ask` 返回 `503 ai_disabled`）。**这一项和下面四项 `DA_AI_BASE_URL` / `MODEL` / `REPORT_USAGE` / `THINKING`、以及 `DA_AI_MAX_TOKENS`，在后台的「模型」页保存过之后就不再起作用**，以后台的为准 |
| `DA_AI_BASE_URL` | `https://api.deepseek.com` | AI 服务的地址。任何兼容 OpenAI `/chat/completions` 的服务都行 |
| `DA_AI_MODEL` | `deepseek-flash` | 模型名 |
| `DA_AI_REPORT_USAGE` | `true` | 让上游报每次回答用了多少 token，后台的 token 数靠它。上游不认识 `stream_options` 时设为 `false` |
| `DA_AI_THINKING` | `disabled` | `disabled` / `enabled` 会在请求里带上 `thinking` 参数；`omit` 不带（换成不认识这个参数的服务时用）。`enabled` 时只有提问思考，划词翻译照样按 `disabled` 发（上游不接受、回 400 时按 `enabled` 再发一次） |
| `DA_AI_MAX_TOKENS` | `1500` | 一次回答的长度上限。DeepSeek 把思考也算在 `max_tokens` 里，所以开着思考时实际发的是这个数再加 8192（不超过 65536）；上游因此回 400（别的兼容服务的模型输出上限更小）时，按这个数再发一次。开着思考时一次回答的总时长是 6 分钟，不开是 3 分钟 |
| `DA_AI_PER_DAY` | `200` | 每用户每天能问的次数 |
| `DA_AI_PER_MIN` | `20` | 每用户每分钟能问的次数 |
| `DA_AI_TRANSLATE_PER_DAY` | `1000` | 每用户每天能翻译的次数（选中文字时的翻译，和提问分开算） |
| `DA_AI_TRANSLATE_PER_MIN` | `60` | 每用户每分钟能翻译的次数 |

`DA_REGISTER_PER_HOUR`、`DA_OPEN_REGISTRATION`、`DA_DEFAULT_TIER`、`DA_FREE_PUSH_PER_DAY`、`DA_FREE_AI`、`DA_FREE_TRANSLATE` 和 `DA_AI_API_KEY`、`DA_AI_BASE_URL`、`DA_AI_MODEL`、`DA_AI_THINKING`、`DA_AI_PER_DAY` 可以在 `.env` 里设。其余的限流和配额变量没有写进 `docker-compose.yml`，要改的话在 `server` 的 `environment` 里加一行。

本地开发跑界面测试时每次都会新建用户，5 次一小时不够用，可以在 `.env` 里把 `DA_REGISTER_PER_HOUR` 调大。放到公网之前记得去掉。

## 部署到公网服务器（不用 Docker）

适合已经跑着别的服务的机器：一个可执行文件加系统自带的 PostgreSQL，都由 systemd 管，不装 Docker，不占 80 / 443 以外别人在用的端口。`deploy/` 里是用到的文件，下面的 `SERVER_IP` 换成服务器的公网 IP。

**HTTPS**：服务端自己提供 HTTPS（设了 `DA_TLS_CERT` 和 `DA_TLS_KEY` 就是 HTTPS），证书文件被换掉后一分钟内自动用新的，不用重启。没有域名时用 Let's Encrypt 的 IP 地址证书：免费、受系统信任，但有效期只有 6 天左右，所以要有定时任务续期。续期用 [lego](https://go-acme.github.io/lego/)，验证走 80 端口（服务器防火墙要对外放行 80，平时没有程序监听，只在续期的几秒钟里有）。有域名的话把 `--domains` 换成域名、去掉 `--profile shortlived` 即可。

```bash
# 在开发机上编译（服务器连不上 GitHub / Go 代理时尤其需要）
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o dailyarch ./cmd/dailyarch
GOOS=linux GOARCH=amd64 CGO_ENABLED=0 go install github.com/go-acme/lego/v4/cmd/lego@latest   # 产物在 $(go env GOPATH)/bin/linux_amd64/lego
# 传到服务器的 /usr/local/bin/dailyarch 和 /usr/local/bin/dailyarch-lego

# 以下在服务器上（RHEL 系；PostgreSQL 16 测过）
useradd --system --home-dir /var/lib/dailyarch --create-home --shell /sbin/nologin dailyarch
dnf -y module enable postgresql:16 && dnf -y install postgresql-server
postgresql-setup --initdb && systemctl enable --now postgresql      # 默认只监听本机
sudo -u postgres createuser dailyarch
sudo -u postgres createdb -O dailyarch -E UTF8 -T template0 dailyarch

mkdir -p /etc/dailyarch/tls /var/lib/dailyarch-lego
# 把 deploy/env.example 填好放到 /etc/dailyarch/env（640，root:dailyarch）
# 把 deploy/ 里的三个 unit 放到 /etc/systemd/system/，dailyarch-cert-install 放到 /usr/local/bin/

# 第一次签证书（之后由定时任务续期）
dailyarch-lego --path /var/lib/dailyarch-lego --accept-tos --domains SERVER_IP --http --http.port :80 \
  --disable-cn run --profile shortlived --run-hook /usr/local/bin/dailyarch-cert-install

systemctl daemon-reload
systemctl enable --now dailyarch dailyarch-cert.timer
curl https://SERVER_IP:8444/healthz
```

防火墙只需要放行两个 TCP 端口：服务端口（例子里是 8444）和 80。数据库不对外。

**有域名时：放在 Caddy 后面**（现在线上就是这样）。服务只监听本机，HTTPS 和证书交给 Caddy，上面签 IP 证书、定时续期的那一套就不需要了：

```bash
# /etc/dailyarch/env：监听本机的一个端口，不设 DA_TLS_CERT / DA_TLS_KEY
DA_LISTEN=127.0.0.1:18444
DA_TRUST_PROXY=true     # 按 Caddy 传来的 X-Forwarded-For 认客户端地址

# /etc/caddy/Caddyfile
arch.example.com {
	reverse_proxy 127.0.0.1:18444
}
```

`DA_TRUST_PROXY` 一定要设：不设的话，所有请求在服务端眼里都来自 `127.0.0.1`，按地址的限流（每分钟请求数、注册次数、关联码输错的锁定）就变成所有人共用一份。划词提问的流式回答经过 Caddy 不用额外配置。

**搬数据**：`pg_dump --no-owner --no-privileges` 导出、在新机器上用 `dailyarch` 用户导入即可（从 17 导到 16 会报一行 `transaction_timeout` 不认识，可以忽略）。用户、设备凭证、词典都跟着走，所以 App 里不用重新关联，在「我的 → 服务器」里把地址改成新的就行。

**更新**：重新编译，替换 `/usr/local/bin/dailyarch`，`systemctl restart dailyarch`。表结构的改动在启动时自动执行。换之前留一份旧的可执行文件和数据库备份，回退时用得上：

```bash
runuser -u postgres -- pg_dump --exclude-table-data=dict_entries dailyarch | gzip > /var/lib/dailyarch/backup-$(date +%F).sql.gz
cp -p /usr/local/bin/dailyarch /usr/local/bin/dailyarch.prev
```

**看状态**：`systemctl status dailyarch`、`journalctl -u dailyarch -f`、`journalctl -u dailyarch-cert`（续期记录）。

## 学习数据同步

记忆本条目、复习记录、学习进度、足迹、提问（连同 AI 的回答）都由 App 在本机保存，通过 `/v1/sync` 在同一个用户的设备之间同步。服务端不理解这些数据的内容，只按「用户 + 类型 + id」存一份 JSON，冲突时留下 `updated_at` 较新的那份（时间晚于服务器当前时间的按当前时间算）。删除是打一个标记，这样别的设备也能知道。

每个用户的数据互相隔离；`DA_WRITES_ENABLED=false` 时同步的写入也会被拒绝（`503 writes_disabled`），只读的拉取不受影响。

单条记录上限 16 KB，提问（`kind` 为 `ask`）是 64 KB。旧版服务端不认识 `ask`，收到会把整批同步拒掉（`400`）；App 遇到这种情况会先把提问串留在本机、别的照常同步，等服务端更新后再补传。所以新版 App 连着旧版服务端不会坏，只是提问用不了。

## 划词提问

读文章时划出一个词、一句话或一段短语，直接问 AI。密钥只在服务端，App 把问题交给服务端，服务端加上提示词转给 DeepSeek，再把回答一段一段传回去。

- `GET /v1/ai`：这个功能开没开、今天问了几次、还能问几次。`translate` 字段里是翻译的次数和上限。
- `POST /v1/ai/translate`：App 里选中一句话或一段短语、内容又没有自带中文时用。请求体是 `{text, context, title}`，`text` 是选中的内容，`context` 是它所在的句子或段落（只用来帮 AI 理解）。返回 `{"zh": "译文"}`，不是流式的。它有自己的每日次数（`ai_usage.translations`），不占提问的额度；错误码和提问相同，另有 `ai_interrupted`（上游说到一半断了，502）。提示词在 `aiTranslatePrompt`。
- `POST /v1/ai/ask`：请求体是 `{quote, context, title, level, messages}`。`quote` 是划出的内容，`context` 是所在的段落，`messages` 是这条提问到目前为止的问答（`user` 和 `assistant` 交替，以 `user` 开头和结尾，最多 40 条）。成功时响应是 `text/event-stream`：若干条 `data: {"delta":"…"}`，最后一条 `data: {"done":true}`；回答到一半上游出错则是 `data: {"error":{…}}`：`ai_interrupted` 是上游断了，`ai_empty` 是上游说完了却没有正文（多半是思考把上限用完了），`ai_too_long` 是回答到了 `max_tokens` 被截断（已经传回去的照样有效）。上游在思考、还没有正文时，每 10 秒左右发一条 `data: {"delta":""}` 保活。App 断开连接时，对上游的请求也跟着取消。
- 错误码：`ai_disabled`（没配密钥，503）、`ai_quota_exceeded`（今天的次数用完，429）、`rate_limited`（问得太快，429）、`ai_bad_key`（密钥不对，502）、`ai_no_balance`（账户余额不足，502）、`ai_busy`（上游限流，503）、`ai_unavailable`（上游其他错误，502）。
- 次数按服务端时区的自然日算，记在 `ai_usage` 表里。上游拒绝的那次也算一次。
- 服务端不保存问答内容。问答由 App 当作学习数据同步（上一节）。
- 提示词在 `internal/api/ai.go` 的 `aiSystemPrompt`：用中文回答、结合所在的段落、按用户的等级控制难度、不要寒暄。
- App 的「改我的回答」（用户用英文写下自己的回答，让 AI 改得更地道、纠正语法）走的也是这个接口，请求格式不变：App 把用户写的话、勾选的要求和回答格式拼进最后一条 `user` 消息里。提示词里有一句说明这种情况。

模型名和 `thinking` 参数是按 2026-12 的 DeepSeek 文档写的。**还没有对着真实的 DeepSeek 调用过**，测试用的都是本地的假上游；第一次填上密钥后先问一句看看。

## 开发

```bash
# 起一个测试用的数据库
docker run -d --name da-pg-test -e POSTGRES_PASSWORD=datest -e POSTGRES_DB=dailyarch \
  -p 127.0.0.1:55432:5432 postgres:17-alpine

export DA_TEST_DATABASE_URL='postgres://postgres:datest@127.0.0.1:55432/dailyarch?sslmode=disable'
go test ./... -race

# 本地直接运行
DA_DATABASE_URL="$DA_TEST_DATABASE_URL" DA_REGISTRATION_CODE=dev go run ./cmd/dailyarch
```

没设 `DA_TEST_DATABASE_URL` 时，接口测试会被跳过，只跑不依赖数据库的单元测试。接口测试每个用例用自己的 schema，跑完删掉。

数据库迁移是 `internal/store/migrations/` 下按文件名排序的 SQL 文件，服务启动时自动执行。改表结构就加一个新文件，不要改已有的。

## 代码结构

```
cmd/dailyarch/        入口和管理命令
internal/api/         HTTP 接口：路由、认证、校验、推送、读取、词典、同步、提问、后台的数据和操作
internal/api/admin/   后台的页面（三个静态文件，编进可执行文件里，没有构建步骤）
internal/llm/         调 AI 服务的流式接口（OpenAI 兼容）
internal/store/       数据访问和迁移
internal/dict/        查词时的词形还原
internal/config/      环境变量
internal/ratelimit/   进程内限流
internal/secret/      凭证生成与哈希
internal/textutil/    文本清洗、分句、Markdown 分块
samples/              示例的实战项目
scripts/              推示例内容的脚本；给 App 界面测试用的假 AI 上游
```

## 还没做的

- 超过 180 天的个人日读自动清理。记忆本现在只记下来源的 id 和标题，不依赖原文，所以清理不会弄坏记忆本，只是还没写。
- 数据库没有定时备份。
- 付费账户只能由运营者手动开通（后台或 `set-tier`）：没有兑换码之类的自助方式，没有到期时间，服务端不管收钱。
- 后台没有按 token 算钱（各家模型价格不一样，也会变）。
- 后台只能配一个模型，全站共用：不能提问和翻译各用一个，也不能免费和付费各用一个。
- 后台不能改注册和分级的设置（开放注册、默认等级、免费额度），不能管推送的内容，不能建和吊销管理员令牌，这些还是改环境变量、用命令行。
- 删除用户只在后台有，没有对应的命令。删除没有回收站，要留后路就先停用，或者先备份数据库。
- 实战项目不支持 `publish_at`（定时发布），推上来立刻可见。
- 限流的计数在进程内存里，重启后清零；只跑一个实例时够用。
