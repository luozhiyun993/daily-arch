"""生成 KokoroKit/Sources/KokoroKit/Resources/extra_{us,gb}.json：misaki 词典里没有的词的发音。

来源有三处：
1. tech_words.txt 里的技术词，词典没有的，用 misaki 自带的 espeak 兜底念一遍；
2. 一种口音的词典有、另一种没有的词，同样用 espeak 补上；
3. OVERRIDES：espeak 念错的专有名词，手工写的发音（美音，英音由它换算）。

App 里不带 espeak（GPL），所以把它的结果提前算好存成词表。
需要：pip install "misaki[en]"，系统里装了 espeak-ng。用法：python make_extras.py <输出目录>
"""
import json, os, sys, importlib.resources
from misaki import data, en, espeak
from misaki.token import MToken

OVERRIDES = {
    "airbnb": "ˌɛɹbˌiənbˈi", "chatgpt": "ʧˈætʤˌipˌitˈi", "gmail": "ʤˈimˌAl", "gpus": "ʤˌipˌijˈuz", "cpus": "sˌipˌijˈuz",
    "graphql": "ɡɹˈæfkjˌuˈɛl", "iaas": "ˈIæs", "paas": "pˈæs", "saas": "sˈæs", "idempotency": "ˌIdɛmpˈOtᵊnsi",
    "idempotence": "ˌIdɛmpˈOtᵊns", "json": "ʤˈAsən", "llms": "ˌɛlˌɛlˈɛmz", "macos": "mˌækˌOˈɛs", "memoize": "mˈɛmOˌIz",
    "memoized": "mˈɛmOˌIzd", "memoization": "mˌɛmOᵻzˈAʃən", "mlops": "ˌɛmˈɛlɑps", "devops": "dˈɛvɑps",
    "mongodb": "mˈɑŋɡOdˌibˈi", "nextjs": "nˈɛkstʤˌAˈɛs", "nodejs": "nˈOdʤˌAˈɛs", "reactjs": "ɹiˈæktʤˌAˈɛs",
    "vuejs": "vjˈuʤˌAˈɛs", "oauth": "ˈOˌɔθ", "onnx": "ˈɑnɪks", "openai": "ˌOpᵊnˌAˈI", "openid": "ˌOpᵊnˌIdˈi",
    "postgres": "pˈOstɡɹɛs", "postgresql": "pˈOstɡɹɛskjˌuˈɛl", "rabbitmq": "ɹˈæbɪtˌɛmkjˈu", "redis": "ɹˈɛdɪs",
    "sqlite": "ˌɛskjˌuˈɛlˌIt", "mysql": "mˌIˌɛskjˌuˈɛl", "swiftui": "swˈɪftjˌuˈI", "xcode": "ˈɛkskˌOd", "enum": "ˈinʌm",
    "enums": "ˈinʌmz", "debounce": "dibˈWns", "debounced": "dibˈWnst", "kubectl": "kjˈubkəntɹˌOl",
    "llamaindex": "lˈɑməˌɪndɛks", "coroutine": "kˈOɹutˌin", "coroutines": "kˈOɹutˌinz", "goroutine": "ɡˈOɹutˌin",
    "goroutines": "ɡˈOɹutˌinz", "crontab": "kɹˈɑntæb", "pinterest": "pˈɪntɹəst", "ethereum": "ɪθˈɪɹiəm",
    "keras": "kˈɛɹəs", "jira": "ʤˈɪɹə", "rerender": "ɹiɹˈɛndəɹ", "rerendering": "ɹiɹˈɛndəɹɪŋ", "reranker": "ɹiɹˈæŋkəɹ",
    "rerank": "ɹiɹˈæŋk", "reranking": "ɹiɹˈæŋkɪŋ", "requeue": "ɹikjˈu", "resync": "ɹisˈɪŋk", "reskill": "ɹiskˈɪl",
    "fastapi": "fˌæstˌApˌiˈI", "backends": "bˈækˌɛndz", "replicaset": "ɹˈɛplɪkəsˌɛt", "wechat": "wˈiʧæt",
    "scikit": "sˈIkɪt", "numpy": "nˈʌmpI", "cuda": "kˈudə", "vite": "vˈit", "retried": "ɹitɹˈId", "retries": "ɹitɹˈIz",
    "kubernetes": "kˌubəɹnˈɛTiz", "nginx": "ˈɛnʤɪnˌɛks", "github": "ɡˈɪthˌʌb", "wifi": "wˈIfˌI", "youtube": "jˈutˌub",
}

def to_british(ps):
    """手写的美音发音换成英音的音素写法：r 不卷舌，元音符号换一套。只用在上面这几十个词上。"""
    for a, b in (("T", "t"), ("ɾ", "t"), ("ᵻ", "ɪ"), ("əɹ", "ə"), ("ɑɹ", "ɑː"), ("ɔɹ", "ɔː"), ("ɜɹ", "ɜː"), ("ɛɹ", "ɛə"),
                 ("ɪɹi", "ɪəɹi"), ("O", "Q"), ("æ", "a"), ("ɑ", "ɒ"), ("ɒː", "ɑː"), ("u", "uː")):
        ps = ps.replace(a, b)
    out = ""
    for i, c in enumerate(ps):
        out += c
        if c == "i" and (i + 1 < len(ps) or ps[i - 1] in "ˈˌ"):  # 词尾不带重音的 i 是短的，其余是长音
            out += "ː"
    return out

def main(out_dir):
    here = os.path.dirname(os.path.abspath(__file__))
    words = sorted(set(open(os.path.join(here, "tech_words.txt"), encoding="utf-8").read().split()) | set(OVERRIDES))
    lexicons = {n: json.load(importlib.resources.open_text(data, n + ".json")) for n in ("us_gold", "us_silver", "gb_gold", "gb_silver")}
    keys = {a: set(lexicons[a + "_gold"]) | set(lexicons[a + "_silver"]) for a in ("us", "gb")}
    plain = lambda s: {w for w in s if w.isalpha() and w.isascii() and w == w.lower() and len(w) > 2}
    for accent, other in (("us", "gb"), ("gb", "us")):
        british = accent == "gb"
        lexicon = en.Lexicon(british)
        fallback = espeak.EspeakFallback(british=british)
        vocab = en.GB_VOCAB if british else en.US_VOCAB
        out, technical = {}, 0
        for word in words + sorted(plain(keys[other]) - keys[accent]):
            if word in OVERRIDES:
                ps = to_british(OVERRIDES[word]) if british else OVERRIDES[word].replace("T", "ɾ")
            elif lexicon.get_word(word, "NN", None, en.TokenContext())[0] is not None:
                continue
            else:
                token = MToken(text=word, tag="NN", whitespace="", _=MToken.Underscore(is_head=True, num_flags="", prespace=False))
                ps, _ = fallback(token)
            assert not (word in OVERRIDES and any(c not in vocab for c in ps)), (word, ps)
            if not ps or any(c not in vocab for c in ps):
                continue
            out[word] = ps
            technical += word in words
        path = os.path.join(out_dir, f"extra_{accent}.json")
        json.dump(out, open(path, "w", encoding="utf-8"), ensure_ascii=False, separators=(",", ":"), sort_keys=True)
        print(accent, len(out), "个词，其中技术词", technical)

if __name__ == "__main__":
    main(sys.argv[1])
