# Notetake / notetaked

ツール名（daemon / ツール全体）は`notetaked`、読みは「のたてけでぃー」（ローマ字読み）。語源はnotetake（速記）+ daemonの`d`。

Macのメニューバーappとdaemonで会議音声（マイク + システム音声）をリアルタイムに文字起こしし、iPhone / Apple Watchで拾った音声も同じ収録に統合してMarkdownの議事録にする。全てローカルで動く（Speech / Foundation Models）。

## 構成

| 部品 | 場所 | 役割 |
|---|---|---|
| `notetaked` | `Sources/notetaked` | daemon（CLI）。`capture-daemon`でマイクとsystem音声を生音声として書き、`serve`で収録の開始・停止・区切り、ライブの文字起こし、iPhone / Watchからの受信、`final.md`の生成を行う。ほかに`polish`（Foundation Modelsで`<prefix>.polished.md`を作る）、`render`（`<prefix>.timed.jsonl`から`final.md`を作り直す）、`transcribe`（音声ファイル1本の文字起こし）、`finalize`（生音声ディレクトリを一括で文字起こしと話者分離。serveが内部で呼ぶ） |
| `NotetakeCore` | `Sources/NotetakeCore` | 共有ロジック。生音声の形式と時刻の基準点 / Segment / Reconciler / LocationLabel / DirectionEstimator / PeerMessageなど |
| Notetake.app | `Apps/Notetake` | メニューバーapp。capture-daemonとserveを子processとして起動・監視・再起動・終了し、メニューにsourceごとの取り込みの状態を出す。ライブパネル（本文・操作ボタン・入力デバイス選択）、設定Window、ペアリングのQR window、「収録の話者」windowを持つ |
| NotetakeMobile | `Apps/NotetakeMobile` | iPhone app。Bonjour + TLS PSKでMacへ接続し、マイク（iPhone 16eは空間音声FOAで方位付き）の文字起こしをsegとして送る。Watchからの小片を中継する |
| NotetakeWatch | `Apps/NotetakeWatch` | Watch app。手首を下げても録れ続け、20秒のAAC小片を`WCSession.transferFile`でiPhoneへ送り、小片ごとに`sendMessage`の合図でiPhoneを起こす。表示は最小（色の点と1行と触覚） |

出力（設定「保存先」。未設定の間は収録を始められない）: `<prefix>.live.txt` / `.timed.jsonl`（全record）/ `.final.md`（`HH:mm:ss **話者**（場所）: 本文`）/ `.polished.md`、`orphans.jsonl`。収録中の発話には話者を付けず、micは自分の名前、systemは「リモート」と表示する。収録の停止または区切りの後に、その収録の生音声全体を一括で文字起こしと話者分離（確定）し、話者付きの`.final.md`と`<prefix>.speakers.json`（話者ごとの名前と発話秒数）を書く。話者の名前はメニューの「収録の話者」windowで付け、人数を指定して確定し直せる。生音声は`$TMPDIR/notetake-capture/<prefix>/`（`<source>.pcm`は16kHz monoのFloat32、`<source>.meta.jsonl`は時刻の基準点と入力機器、`session.json`）に置き、削除はOSに任せる。

## 必要なもの

- macOS 26.0以降（Apple Silicon、Apple Intelligence有効なMacで`polish`が動く）、Xcode、xcodegen
- 初回はネット: `swift package --disable-keychain --disable-netrc resolve`（FluidAudioのbinaryTarget）、ja-JP音声モデル
- mac appとdaemonの署名: 新しいMacでは最初に`scripts/create-local-signing-identity.sh`で自己署名identity「Notetake Local Signing」を作る（パスワードのダイアログが出る）
- iPhone（iOS 26.0以降）/ Watch（watchOS 26.0以降）は実機のみ。署名は`Apps/project.yml`のAutomatic + Teamで、Xcodeへのアカウントログインが要る

## ビルドと検証

```bash
make verify   # 検証ゲート: swift build（警告ゼロ）→ swift test → make app → iOS（Watch app同梱）のコンパイル。最終行 verify: OK
make test     # Swiftの全テスト
make daemon   # .build/release/notetakedをリリースビルドして「Notetake Local Signing」で署名（identityが無ければ失敗）
make project  # Apps/Notetake.xcodeprojをxcodegenで生成
make app      # daemon同梱のNotetake.appをビルドし、「Notetake Local Signing」で署名
make install-app  # /Applications/Notetake.appへ配置し、旧appを終了して新appを起動・正常性確認
make register-login-item # install-app後、ログイン時起動がenabled, allowedで登録されたことを検証
make clean    # .buildと生成済みXcodeプロジェクトを削除
```

`make register-login-item`はログイン時起動を有効にしたい時の決定論的な入口である。配置済みappを再ビルドして置き換え、旧インスタンスを終了してから新しいappを起動する。app起動時の`SMAppService`登録後、`sfltool dumpbtm`で`io.github.bash0c7.notetake`が`enabled, allowed`であることまで確認する。失敗時は非0で終了する。`make install-app`も同じ再配置・再起動・起動正常性確認を行うが、ログイン時起動の登録状態まで必須にする時は前者を使う。

初めて録音する時、または署名が変わった後はmacOSがマイク／システム音声へのアクセス許可を表示することがある。Notetake.appに許可する。

実機: `xcodebuild -scheme NotetakeMobile|NotetakeWatch -destination 'id=<udid>' -allowProvisioningUpdates build` → `xcrun devicectl device install app --device <udid> <app>`（`.claude/skills/device`）。

## 使い方

1. `make install-app`で配置して起動する（手で起動し直す時は`open /Applications/Notetake.app`。binary直起動はUIが壊れる）。設定Windowで保存先・自分の名前（既定「私」）・自動で区切る間隔（時間、既定24、0で区切らない）を決める
2. メニューの「収録開始」「収録停止」「収録を区切る」「直前の収録を整形」、ライブパネルの「セッション開始」「セッション終了」「区切る」「整形」で操作する（区切るとprefixを切り替える。整形は直前の収録を`polish`する）。メニューにsourceごとの取り込みの状態（取り込み中 / 再開待ち / 停止）が出る。system音声が止まると、capture-daemonがScreenCaptureKitのstreamを5秒ごとに作り直す。
3. iPhone: Macのメニュー「iPhoneとペアリング」のQRを、iPhoneのNotetakeの「Macとペアリング」で読む（QRが使えなければ6桁のコードを直接入力）→ 状態に「接続済み: <Mac名>」が出たら「取り込み開始」。segはMacの収録に時刻で割り当てられ、切断中の分は再接続後に送られて`final.md`が再生成される
4. Watch: Notetakeで「開始」→iPhone経由でMacへ届く（`（Watch）`行）。常用する時の注意は下の「Watchを常用する時の注意」

CLI単体: `.build/release/notetaked capture-daemon`を起動しておき、`.build/release/notetaked serve --output <dir> --owner <名前> --source both [--pair-code 123456]`（`--source`は`mic` / `system` / `both`で既定`mic`。ほかに`--locale`（既定`ja-JP`）、`--start`、`--input-device <UID>`）。stdinに`{"cmd":"start"|"stop"|"rotate"|"rename_speaker"|"merge_speakers"|"refinalize"|"pair_code"|"quit"}`を送り、stdoutに`status` / `utterance` / `volatile` / `error` / `resolved` / `log` / `peer` / `peer_seg` / `watch_status` / `input_reset` / `finalize_state` / `finalized`イベントが出る。serveは`capture-desired.json`でcapture-daemonへ取り込みを指示する。

## Watchを常用する時の注意

- **iPhoneの「Watch受信モード」を入にしておく**。手首を下げたWatchは`isReachable`がfalseになり、合図だけでは背面のiPhoneを起こせない。受信モードはiPhoneが無音を再生して背面に生き続ける。**12時間で自動的に切れる**ので、1日1回、iPhoneアプリを前面にして入れ直す。切れると、手首を下げている間の小片はiPhoneの受け取り箱に溜まり、アプリを前面にするまで文字起こしされない
- **中断で止まったら、Watchで開始し直す**。タイマー・通話・Siri・アラームなどの中断でWatchの収録が止まっても、自動では再開しない。止まったことは、Watchの通知と、iPhone・MacのWatch行の色に出る
- **iPhoneのmic収録とは同時に動かさない**。mic収録中は無音再生が止まり、収録が終わると再開する
- **Macが収録していない時間に届いたWatchの発話は、`orphans.jsonl`（保存先）に残る**。どの収録にも混ざらないが、失われない。収録として取り込むかはissue #23で保留
- **電池は未測定**。Watchで約30分に10%減った例がある（画面の点灯を含みうる）。iPhone・Watchの減りは、日頃の利用の中で見る
- **版を揃える**: iPhoneはWatchと同じか新しい版にする。入れ替えはMac → iPhone → Watchの順で、収録中は行わない。iPhoneのbuildが「cannot find type」で落ちる時は、`make project`で`Apps/Notetake.xcodeproj`を作り直す（新しいfileが入っていない）

## 既知の制限

- 内蔵マイク+スピーカーで`--source both`収録すると、スピーカーの音をマイクが拾ってしまい、system音声とほぼ同じ内容がmic側にも別発話として二重に載ることがある（同一Mac上のmic/system segは統合しない設計のため）。アプリ内`polish`もこの重複はそのまま残す（要約しない設計のため）。回避策: ヘッドホン（AirPods等）をマイクにする、または`final.md`を外部の汎用AI（ChatGPT/Claude等）へ渡して整形してもらう。詳細は`HANDOFF.md`

## ドキュメント

- `HANDOFF.md`: 現在の状態・環境の注意・次にやること（作業はここから）
- `docs/superpowers/specs/2026-10-03-batch-finalize-redesign-design.md`: 確定処理（収録後の一括の文字起こしと話者分離）の設計。他のspec / planは`docs/superpowers/`
- `.claude/skills/`: `verify`（検証ゲート）/ `mac-app`（appの起動・メニュー・設定の自動操作）/ `device`（iPhone / Watchのインストール・起動・crash log）/ `recordings`（収録結果と生音声の確認）/ `daemon-realtest`（capture-daemonとserveのCLIでの実機検証）
- 課題: GitHub issues
