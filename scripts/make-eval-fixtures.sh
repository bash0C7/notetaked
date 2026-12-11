#!/bin/bash
# 計測用の音声fixtureを作る。`say`は必ず-oでファイルへ出し、スピーカーから流さない。
# soxは入れていない環境があるため、無音はperlでWAVヘッダーを書いて作る。
set -euo pipefail

VOICE="${VOICE:-Kyoko}"
OUT="$(cd "$(dirname "$0")/.." && pwd)/Tests/NotetakeEngineTests/Fixtures/eval"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$OUT"

# 名前<TAB>正解の文。正解の.txtはsayへ渡した文そのもの
sentences=(
  "plain	今日は朝から天気が良く、近所の公園まで散歩に出かけました。"
  "schedule	会議は来週の火曜日、午後三時から第二会議室で行います。資料は前日までに共有してください。"
  "proper-nouns	Omarchyを入れたノートパソコンで、notetakedとFluidAudioの動作を確認しました。"
  "company-person	カルタホールディングスの田中さんと、新しい文字起こしの仕組みについて打ち合わせをしました。"
  "tech-terms	Swiftの並行処理では、アクターを使ってデータ競合を避けます。"
  "long	今朝は少し早く目が覚めたので、コーヒーを淹れてから、昨日の打ち合わせの内容を整理することにしました。まず、録音した音声を文字に起こして、誰がどの話題について話したのかを確認します。次に、決まったことと、まだ決まっていないことを分けて、それぞれの担当者と期限を書き出します。文字起こしの精度が低いと、固有名詞や数字が間違ったまま共有されてしまうため、必ず元の音声と見比べて直します。最後に、整理した内容を短くまとめて、チームのみなさんに送ります。この作業を毎回手で行うのは大変なので、できるだけ自動で正しく文字に起こせる仕組みがあると助かります。そのためにも、改修の前と後で、どれだけ文字の誤りが減ったかを、同じ音声で何度でも測れるようにしておくことが大切です。"
)

for entry in "${sentences[@]}"; do
  name="${entry%%$'\t'*}"
  text="${entry#*$'\t'}"
  say -v "$VOICE" -o "$WORK/$name.aiff" "$text"
  afconvert -f WAVE -d LEI16@16000 -c 1 "$WORK/$name.aiff" "$OUT/$name.wav"
  printf '%s' "$text" > "$OUT/$name.txt"
done

# 無音30秒（16kHz mono 16bit）。正解は空
perl -e '
  my $rate = 16000; my $seconds = 30; my $bytes = $rate * 2 * $seconds;
  print "RIFF", pack("V", 36 + $bytes), "WAVEfmt ", pack("VvvVVvv", 16, 1, 1, $rate, $rate * 2, 2, 16),
        "data", pack("V", $bytes), "\0" x $bytes;
' > "$OUT/silence.wav"
: > "$OUT/silence.txt"

afinfo "$OUT"/*.wav | grep -E '^File:|estimated duration'
