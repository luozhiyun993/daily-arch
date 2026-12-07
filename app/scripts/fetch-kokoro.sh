#!/bin/bash
# 把本地朗读（Kokoro）要用的大文件下载到位。这些文件不进 git：
#   KokoroAssets/                          模型、音色、发音词典（会打进 App）
#   KokoroKit/Vendor/onnxruntime.xcframework   跑模型用的 ONNX Runtime 静态库
# 每个文件下载后都按 scripts/kokoro.sha256 校验，对不上就停。已经在位且校验通过的不会重下。
#
# 用法：cd app && scripts/fetch-kokoro.sh
# 访问不了 huggingface.co 时：HF_ENDPOINT=https://hf-mirror.com scripts/fetch-kokoro.sh
set -euo pipefail
cd "$(dirname "$0")/.."

HF="${HF_ENDPOINT:-https://huggingface.co}"
# 带每个词时长输出的 Kokoro v1.0 ONNX（Apache-2.0），固定在一个版本上
MODEL_REPO="$HF/onnx-community/Kokoro-82M-v1.0-ONNX-timestamped/resolve/dd4401a9add81ac692d20e240d22ec9dda82cc29"
CONFIG_REPO="$HF/hexgrad/Kokoro-82M/resolve/main"
# misaki 0.9.4 的英语发音词典（Apache-2.0），固定在一个提交上
LEXICON_REPO="${MISAKI_RAW:-https://raw.githubusercontent.com/hexgrad/misaki/fba1236595f2d2bf21d414ba6e57d25256afada3}/misaki/data"
# ONNX Runtime 的 Apple 平台静态库。微软官方的预编译包在这里下不到，
# 用的是 sherpa-onnx 团队（k2-fsa）从官方源码编出来的版本。
# 1.31 把量化卷积提速了四倍多（同一段话 Mac 上 5.4 秒 → 1.2 秒），但上游的 1.31.0 没有发 iOS 的包，
# 所以 iOS 暂时还是 1.30.0。等上游发了新的 iOS 包：改 ORT_IOS，跑一遍脚本，把新的校验值记进 kokoro.sha256。
ORT_REPO="${ORT_RELEASE:-https://github.com/csukuangfj/onnxruntime-libs/releases/download}"
ORT_IOS=1.30.0
ORT_MAC=1.31.0

SUMS=scripts/kokoro.sha256
ASSETS=KokoroAssets
VENDOR=KokoroKit/Vendor
CACHE="${KOKORO_CACHE:-.build/kokoro-download}"
mkdir -p "$ASSETS/voices" "$ASSETS/lexicon" "$VENDOR" "$CACHE"

expected() { awk -v f="$1" '$2 == f { print $1 }' "$SUMS"; }
actual() { shasum -a 256 "$1" | awk '{ print $1 }'; }

# fetch <校验表里的名字> <下载地址> <存到哪>
fetch() {
    local name="$1" url="$2" dest="$3" want
    want="$(expected "$name")"
    if [ -z "$want" ]; then echo "校验表里没有 $name" >&2; exit 1; fi
    if [ -f "$dest" ] && [ "$(actual "$dest")" = "$want" ]; then return; fi
    echo "下载 $name"
    curl -fL --retry 3 --progress-bar -o "$dest.part" "$url"
    if [ "$(actual "$dest.part")" != "$want" ]; then
        rm -f "$dest.part"
        echo "$name 校验不通过，已删除" >&2
        exit 1
    fi
    mv "$dest.part" "$dest"
}

fetch model_quantized.onnx "$MODEL_REPO/onnx/model_quantized.onnx" "$ASSETS/model_quantized.onnx"
fetch config.json "$CONFIG_REPO/config.json" "$ASSETS/config.json"
for name in us_gold us_silver gb_gold gb_silver; do
    fetch "lexicon/$name.json" "$LEXICON_REPO/$name.json" "$ASSETS/lexicon/$name.json"
done
# 英语音色：af/am 是美音的女声/男声，bf/bm 是英音
for voice in \
    af_heart af_bella af_nicole af_aoede af_kore af_sarah af_nova af_sky af_alloy af_jessica af_river \
    am_michael am_fenrir am_puck am_echo am_eric am_liam am_onyx am_adam am_santa \
    bf_emma bf_isabella bf_alice bf_lily \
    bm_george bm_fable bm_lewis bm_daniel; do
    fetch "voices/$voice.bin" "$MODEL_REPO/voices/$voice.bin" "$ASSETS/voices/$voice.bin"
done

IOS_ZIP=onnxruntime-ios-static-xcframework-$ORT_IOS.xcframework.zip
MAC_ZIP=onnxruntime-macos-static-xcframework-$ORT_MAC.xcframework.zip
STAMP="$VENDOR/onnxruntime.xcframework/.source"
WANT_STAMP="$(expected "$IOS_ZIP") $(expected "$MAC_ZIP")"
if [ ! -f "$STAMP" ] || [ "$(cat "$STAMP")" != "$WANT_STAMP" ]; then
    fetch "$IOS_ZIP" "$ORT_REPO/v$ORT_IOS/$IOS_ZIP" "$CACHE/$IOS_ZIP"
    fetch "$MAC_ZIP" "$ORT_REPO/v$ORT_MAC/$MAC_ZIP" "$CACHE/$MAC_ZIP"
    rm -rf "$CACHE/ios" "$CACHE/mac" "$VENDOR/onnxruntime.xcframework"
    unzip -q "$CACHE/$IOS_ZIP" -d "$CACHE/ios"
    unzip -q "$CACHE/$MAC_ZIP" -d "$CACHE/mac"
    # 两个包各带一部分平台，合成一个 xcframework：iOS 真机、iOS 模拟器、macOS
    args=()
    while IFS= read -r framework; do args+=(-framework "$framework"); done \
        < <(find "$CACHE/ios" "$CACHE/mac" -name onnxruntime.framework -type d | sort)
    xcodebuild -create-xcframework "${args[@]}" -output "$VENDOR/onnxruntime.xcframework" >/dev/null
    # 上游的 macOS 包里有几个指向自己的符号链接（Versions/A/A -> A 之类），带进 App 之后签名校验过不了
    find "$VENDOR/onnxruntime.xcframework" -path '*/Versions/A/*' -type l -delete
    echo "$WANT_STAMP" > "$STAMP"
    rm -rf "$CACHE/ios" "$CACHE/mac"
fi

echo "好了：$(du -sh "$ASSETS" | awk '{ print $1 }') 的模型和词典，$(du -sh "$VENDOR" | awk '{ print $1 }') 的运行库。"
