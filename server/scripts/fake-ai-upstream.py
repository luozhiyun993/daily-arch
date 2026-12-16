#!/usr/bin/env python3
"""假的 AI 上游，给 App 的界面测试用（testAskAboutSelection、testTranslatesSelection、
testReviseMyAnswerAndAddToNotebook）。兼容 OpenAI 的 /chat/completions，回答是固定的。

    python3 server/scripts/fake-ai-upstream.py 18081 [收到的请求记到哪个文件]

然后让服务端的 DA_AI_BASE_URL 指向 http://127.0.0.1:18081，DA_AI_API_KEY 随便填。

- 最后一问（合并后的最后一行）里有 FAIL：回 402，App 显示余额不足。
- 最后一问里有 SLOW：一秒吐一小段，用来测「停止」。
- 翻译请求：把要翻的内容原样带回来，前面加「【译】」。
- 「改我的回答」（消息里有「我用英文写了下面这段话」）：回一行以「> 」开头的改写和几条说明。
  用户写的话里有 PARAGRAPHS 时回两段改写，只有第一段带「> 」（真的模型常这样），用来测第二段也认得出来。
- 其余：第一问回一段讲 which 的话，追问回一句带 That is why 的话。
"""
import json, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

FIRST = "这里的 **which** 引出一个非限制性定语从句，指代前面整句话。\n- 前半句说写入是幂等的。\n- 后半句说结果：正因为如此，重试才是安全的"
FOLLOW = "可以换成两句话：The write is idempotent. That is why retries are safe."
REVISE = ("> We can generate keys from a counter and encode them in base 62, so collisions never happen.\n\n"
          "- `make keys` → **generate keys**：技术语境里说「生成」更常用 generate。\n"
          "- `encode it by base 62` → **encode them in base 62**：keys 是复数；encode in 是固定搭配。\n"
          "- `will not have collision` → **collisions never happen**：collision 可数，这里用复数。")
REVISE_TWO = ("> We can generate keys from a counter.\n\n"
              "Storms can be terrifying, and I remember a news story. A man held his car down.\n\n"
              "- The stone is very crazy → Storms can be terrifying：stone 是「石头」，你想说的是 storm。\n"
              "- I remember a news → I remember a news story：news 不可数，不能加 a。")

class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
        msgs = body.get("messages", [])
        system = msgs[0]["content"] if msgs else ""
        last = msgs[-1]["content"] if msgs else ""
        if len(sys.argv) > 2:
            with open(sys.argv[2], "a") as f:
                f.write(json.dumps(msgs, ensure_ascii=False) + "\n")
        final = last.strip().split("\n")[-1]
        if "FAIL" in final:
            raw = json.dumps({"error": {"message": "Insufficient Balance"}}).encode()
            self.send_response(402); self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw))); self.end_headers(); self.wfile.write(raw); return
        users = [m for m in msgs if m["role"] == "user"]
        if "翻译" in system and "要翻译的内容" in last:
            answer = "【译】" + last.split("要翻译的内容：\n<<<\n", 1)[1].rsplit("\n>>>", 1)[0]
        elif "我用英文写了下面这段话" in last:
            answer = REVISE_TWO if "PARAGRAPHS" in last else REVISE
        elif len(users) > 1:
            answer = FOLLOW
        else:
            answer = FIRST
        slow = "SLOW" in final
        self.send_response(200); self.send_header("Content-Type", "text/event-stream")
        self.send_header("Connection", "close"); self.end_headers()
        step = 4
        try:
            for i in range(0, len(answer), step):
                chunk = {"choices": [{"delta": {"content": answer[i:i + step]}}]}
                self.wfile.write(b"data: " + json.dumps(chunk).encode() + b"\n\n"); self.wfile.flush()
                time.sleep(1.0 if slow else 0.03)
            if (body.get("stream_options") or {}).get("include_usage"):
                usage = {"prompt_tokens": sum(len(m["content"]) for m in msgs) // 2, "completion_tokens": len(answer)}
                self.wfile.write(("data: " + json.dumps({"choices": [], "usage": usage}) + "\n\n").encode())
            self.wfile.write(b"data: [DONE]\n\n"); self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            pass
        self.close_connection = True

ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
