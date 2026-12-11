#!/bin/bash
# 計測用の音声fixtureを作る。`say`は必ず-oでファイルへ出し、スピーカーから流さない。
# soxは入れていない環境があるため、無音はperlでWAVヘッダーを書いて作る。
# 複数話者の会話（`conv-*.wav`と正解の話者区間`conv-*.rttm`）は末尾でpython3が組み立てる。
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

# --- 複数話者の会話（話者分離の評価用） ---
# このMacで`say -v '?'`に出る日本語の声（Eddy / Flo / Reed / ...）は、実際にはKyokoと同じ音声しか出さない
# （同じ文で全声のAIFFのmd5が一致する）。そのため声は`[[pbas]]`（声の高さ）・`-r`（話速）と、
# 出来た音声のsample rateを読み替える再変換（高さと声道の長さが同時に変わる）で変えて、話者を作る。
# 正解の話者区間は、各発話をafconvertで16kHz monoにしたファイルの実際のsample数から作る。
# 発話の前後の無音（閾値0.5%以下）は、区間に入れないよう30msだけ残して削る。
export OUT WORK
python3 -I - <<'PY'
import os, struct, subprocess, wave

OUT, WORK = os.environ["OUT"], os.environ["WORK"]
RATE = 16000
# 話者の型: (pbas, 再変換の比率, say -r)。pbasがNoneならKyokoの既定の高さ
VOICES = {
    "f1": (None, 1.00, 190), "m1": (25, 0.84, 170), "f2": (55, 1.14, 210), "m2": (35, 0.92, 185),
    "f3": (45, 1.06, 200), "m3": (20, 0.78, 160), "f4": (None, 0.95, 225),
}

# 会話ごとの発話。(話者, 型, 直前の無音ms, 文)。話者の間は重ならない
CONVERSATIONS = {
    "conv-2-alternate": [
        ("A", "f1", 400, "おはようございます。昨日の打ち合わせの議事録は、もう確認していただけましたか。"),
        ("B", "m1", 350, "はい、先ほど読みました。決まったことが整理されていて、とても分かりやすかったです。"),
        ("A", "f1", 300, "ありがとうございます。それで、来週の発表の準備なんですが、資料の担当を決めたいと思っています。"),
        ("B", "m1", 450, "そうですね。私は全体の構成を考えますので、データの集計をお願いできますか。"),
        ("A", "f1", 300, "分かりました。金曜日までに、表とグラフを作って共有します。"),
        ("B", "m1", 400, "助かります。文字起こしの精度の比較も、入れておきたいですね。"),
        ("A", "f1", 350, "それなら、改修の前と後で、同じ音声を使って数字を出しましょう。"),
        ("B", "m1", 300, "いいですね。数字が揃えば、説得力のある説明になると思います。"),
        ("A", "f1", 500, "では、今日の午後にもう一度集まって、進み具合を確認しましょうか。"),
        ("B", "m1", 350, "はい、三時に会議室で大丈夫です。よろしくお願いします。"),
    ],
    "conv-2-long": [
        ("C", "f2", 400, "今回の改修について、最初から順番に説明しますね。まず、これまでは録音した音声を、そのまま一人の話者としてまとめてしまうことが多くて、会議の記録を読んでも、誰が何を言ったのか分からないという問題がありました。そこで、収録の後にもう一度、音声の全体を解析して、話者ごとの区間を求め直す仕組みを入れました。この仕組みでは、声の特徴を数字に直して、近いものを同じ人として集めていきます。"),
        ("D", "m3", 300, "はい。"),
        ("C", "f2", 250, "ただ、同じ人でも、声の調子が変わると、別の人として数えてしまうことがあるんです。"),
        ("D", "m3", 300, "なるほど。それは困りますね。"),
        ("C", "f2", 300, "そうなんです。だから、合成した音声で会話を作って、正解の区間と比べて、誤りの割合を測ります。"),
        ("D", "m3", 350, "どうやって確かめるんですか。"),
        ("C", "f2", 300, "同じ音声を何度でも測れるので、設定を変えるたびに、数字で良し悪しを比べられます。"),
        ("D", "m3", 300, "よく分かりました。"),
    ],
    "conv-3-backchannel": [
        ("A", "f1", 400, "今日は、新しい機能の進み具合について、順番に報告をお願いします。"),
        ("B", "m1", 350, "はい。私の担当の画面は、先週の時点で七割ほど出来ています。残りは、エラーが出た時の表示です。"),
        ("A", "f1", 250, "なるほど。"),
        ("C", "f2", 300, "私の方は、保存の仕組みを直しています。途中で止まっても、それまでの結果が残るようにしました。"),
        ("B", "m1", 250, "それは助かります。"),
        ("A", "f1", 250, "そうですね。"),
        ("C", "f2", 350, "ただ、実機での確認がまだなので、来週に試す予定です。"),
        ("A", "f1", 300, "はい、分かりました。では、実機の確認は、金曜日までにお願いします。"),
        ("B", "m1", 250, "了解です。"),
        ("C", "f2", 250, "はい。"),
        ("A", "f1", 400, "ありがとうございます。他に、困っていることはありますか。"),
        ("B", "m1", 300, "特にありません。"),
        ("C", "f2", 300, "私もありません。"),
    ],
    "conv-4-meeting": [
        ("A", "f1", 400, "それでは、定例の会議を始めます。今日の議題は、新しい文字起こしの仕組みの評価結果です。"),
        ("B", "m1", 350, "では、私から報告します。同じ音声で測ったところ、文字の誤りは、改修の前より、およそ二割減りました。"),
        ("C", "f2", 400, "その二割は、どの音声で測った値ですか。"),
        ("B", "m1", 300, "合成した音声と、実際に収録した会議の音声の、両方です。"),
        ("D", "m2", 400, "実際の会議の音声では、話者の分離も確認しましたか。"),
        ("B", "m1", 300, "いいえ、そこはまだです。次の週に確認します。"),
        ("A", "f1", 350, "分かりました。では、確認の担当は、田中さんにお願いします。"),
        ("D", "m2", 350, "はい、引き受けます。結果は、木曜日までにまとめます。"),
        ("C", "f2", 400, "私は、評価の表を整えて、共有の場所に置いておきます。"),
        ("A", "f1", 300, "お願いします。他に、決めておくことはありますか。"),
        ("B", "m1", 350, "次の会議は、来週の同じ時間でいかがでしょうか。"),
        ("D", "m2", 300, "大丈夫です。"),
        ("C", "f2", 250, "私も大丈夫です。"),
        ("A", "f1", 350, "では、今日はここまでにします。ありがとうございました。"),
    ],
    # 調整に使わず、検証だけに使う会話。他の会話で使っていない声の型と文を使う
    "conv-3-holdout": [
        ("A", "f3", 400, "お疲れさまです。先週お願いした、会議の録音の整理は、進んでいますか。"),
        ("B", "m3", 350, "はい、半分ほど終わりました。残りは、今週の末までに片付けます。"),
        ("A", "f3", 250, "助かります。"),
        ("C", "f4", 400, "少し、よろしいでしょうか。録音の中に、小さな声で話している人がいて、聞き取りにくいところがあります。"),
        ("B", "m3", 300, "そこは、音量を上げて、もう一度聞いてみましょう。"),
        ("C", "f4", 300, "ありがとうございます。それから、聞き取れなかった部分は、前後の話の流れから、補っておきますね。"),
        ("A", "f3", 250, "はい。"),
        ("B", "m3", 350, "ただ、推測で書いた部分には、印を付けておいてください。後で、本人に確かめられるようにしたいので。"),
        ("C", "f4", 300, "分かりました。そうします。"),
        ("A", "f3", 400, "では、整理が終わったら、まとめて共有してください。よろしくお願いします。"),
        ("B", "m3", 250, "了解です。"),
        ("C", "f4", 250, "はい、承知しました。"),
    ],
}

def run(*cmd):
    subprocess.run(cmd, check=True)

def read_wav(path):
    with wave.open(path) as w:
        assert w.getnchannels() == 1 and w.getsampwidth() == 2
        return w.getframerate(), list(struct.unpack("<%dh" % w.getnframes(), w.readframes(w.getnframes())))

def write_wav(path, rate, samples):
    with wave.open(path, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(rate)
        w.writeframes(struct.pack("<%dh" % len(samples), *samples))

def utterance(index, voice_key, text, base):
    pbas, ratio, say_rate = VOICES[voice_key]
    spoken = (f"[[pbas {pbas}]]" if pbas is not None else "") + text
    aiff, raw, shifted = (os.path.join(WORK, f"{base}-{index}{ext}") for ext in (".aiff", ".raw.wav", ".shift.wav"))
    run("say", "-v", "Kyoko", "-r", str(say_rate), "-o", aiff, spoken)
    run("afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", aiff, raw)
    if ratio == 1.0:
        _, samples = read_wav(raw)
        return samples
    # sample rateの表記だけ変えて16kHzへ変換し直すと、再生が速く（遅く）なり、高さと声道の長さが同時に変わる
    _, samples = read_wav(raw)
    write_wav(shifted, round(RATE * ratio), samples)
    out = os.path.join(WORK, f"{base}-{index}.out.wav")
    run("afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", shifted, out)
    return read_wav(out)[1]

def trim(samples, threshold=164, margin=RATE * 30 // 1000):
    loud = [i for i, x in enumerate(samples) if abs(x) > threshold]
    if not loud:
        return samples
    return samples[max(0, loud[0] - margin): loud[-1] + 1 + margin]

for name, turns in CONVERSATIONS.items():
    mix, rttm, cursor = [], [], 0
    for index, (speaker, voice_key, gap_ms, text) in enumerate(turns):
        gap = RATE * gap_ms // 1000
        mix += [0] * gap
        cursor += gap
        samples = trim(utterance(index, voice_key, text, name))
        rttm.append((cursor / RATE, len(samples) / RATE, speaker))
        mix += samples
        cursor += len(samples)
    mix += [0] * (RATE // 2)
    write_wav(os.path.join(OUT, f"{name}.wav"), RATE, mix)
    with open(os.path.join(OUT, f"{name}.rttm"), "w") as f:
        for start, duration, speaker in rttm:
            f.write(f"SPEAKER {name} 1 {start:.3f} {duration:.3f} <NA> <NA> {speaker} <NA> <NA>\n")
    print(f"{name}: {len(mix) / RATE:.1f}s, {len(set(s for _, _, s in rttm))} speakers, {len(rttm)} turns")
PY

afinfo "$OUT"/conv-*.wav | grep -E '^File:|estimated duration'
