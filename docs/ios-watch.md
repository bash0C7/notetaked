# iPhone / Watch — 状態と注意

iPhoneとWatchに関わる状態・注意・未確認をここに置く。Mac側の状態は`HANDOFF.md`、使い方とWatchを常用する時の注意は`README.md`。過去の経緯は`git log`にある。

## 配置と署名

- **iPhone 16e**: `7b5597f`相当（2026-10-18に入れた）。その後の`524abfb`（最終受信・文字の経過秒を日付時刻で表示する変更）は入れた記録が無い
- **Apple Watch Series 8**: `d9bf139`相当（2026-10-18に入れた）。`d9bf139`以降にWatchとShared（`Apps/NotetakeWatch` / `Apps/Shared`）を変えたcommitは無く、現行のWatchコードと同じ
- **今は再署名できない**: 使える署名証明書が無く、入れ直すにはXcodeへのアカウントログインが要る。userはログインしない（2026-11-27）。無料Personal Teamなので1端末3 appまで、iCloud entitlementも使えない
- **対象機はiPhone 16eだけ**: iPhone 13 Proは`input.spatial`がfalseでFOAの方位経路を実行できないため対象外。`.claude/skills/device/SKILL.md`に書いてあり、scriptsの端末idも16eとWatchだけ

## 入れ替えの注意

- 収録中は入れ替えない。userの了承を得てから行う
- **順序はMac → iPhone → Watch**。iPhoneはWatchと同じか新しい版にする。旧Macは新しい`watch_status`を「malformed peer line」としてstderrに出す（`PeerListener`）ので、Macを先に入れる
- **iPhoneを更新する前に、旧版のiPhoneを前面にして受け取り箱を空にする**
  - 旧版は新Watchの合図でも背面で起き、背面ではTranscriberを作れず小片を削除しうる
  - 旧版は`kind: obs`のファイルを小片として読んで削除し、Watchは転送成功として自分の側も消すため、記録が全部失われる
  - 更新後は`Documents/watch-inbox`の`failed/`に`.m4a`が入っていないか確かめる
- iPhoneのbuildが「cannot find type」で落ちる時は`make project`（`Apps/Notetake.xcodeproj`を作り直す。生成物でgit管理外）
- 手順は`.claude/skills/device`（`scripts/install.sh iphone` / `install.sh watch`）。実機向けのxcodebuildは`.build/DerivedData-device`を使い、`make verify`と並行させない

## Watchの背面受信

- Watchが小片を閉じるたびに`sendMessage`の合図でiPhoneを起こす
- 手首を下げるとWatchは`isReachable`がfalseになり合図が届かない。iPhoneの「Watch受信モード」（無音再生で背面に生き続ける）を常用する。12時間で自動offになるので、1日1回iPhoneアプリを前面にして入れ直す
- iPhoneのmic収録中は無音再生が止まり、終わると再開する
- 通話・Siri・タイマーなどの中断でWatchの収録が止まると、自動では再開しないので手動で開始し直す

## 実機で確認済み

- 2026-10-18: Watch受信モードで、手首を下げたままでもWatchの発話が約15〜18秒でMacの収録に`platform: watchos / source: watch`として入る
- 2026-10-18: Watchを手首を下げ・ロックのまま約60分録音（G1）して、小片180個・欠番0・転送失敗0

## 実機で未確認（Watch継続収録）

- R3（20秒ごとの起こしを1時間）/ R4（背面でSpeechAnalyzerが確定結果を出すか。発話は確定して届いているが語の切れ方は未評価）/ R6 / R7（無音再生の1時間・中断からの再開・電池）/ R8
- 中断（通話・Siri・AirPods・アラーム）でMacのWatch行がalertになるまで
- 2時間・8時間の連続
- ζの1時間あたりの電池（目標3%/時以下。userが着けて測る必要がある）
- 参考値: Watchは約30分で10%減った（画面の点灯を含みうる）。userのタイマーでWatchの収録が`halted`になり、再開は手動だった

## user決定

- Watchの電池・中断・2時間・8時間の試験は「日頃の利用から、また問い合わせる」（2026-10-18）。userは「いったん区切り。このまま使い続けたい」とした
- 方位の軸校正（issue #2）はしない（2026-10-09）。iPhoneのFOA方位は4方向に分かれず、校正は不要と判断
- `HKWorkoutSession`は使わない。ヘルスケアの`signal-layer`は破棄（PR #20 close）。個人開発署名のまま

## 既知の挙動・見送り

- 台帳への「処理済み」はfeed時点で記録するため、背面でappが落とされると末尾の数秒の文字が戻らない（音声は`finish`成功まで受け取り箱に残すが、再feedはしない）
- `auto_stopped`はiPhone・Macに出ない（specどおり）
- 1aが受け取り箱に残したsidecar無しの`.m4a`は、新しいiPhoneが`failed/`へ移し7日後に消す
- `PeerClient`: 再接続の`.ready`で`state = .connected`にしてから`await resendPending()`するため、その待ちの間に`enqueue`が新しいsegを先に送りうる。Macの`handleSeg`は`seq > cursor`しか受けず、古いsegを捨ててackを返すので、iPhoneのoutboxは古いsegを再送しない（`Apps/NotetakeMobile/PeerClient.swift`の`.ready`と`enqueue`、`Sources/notetaked/Pipeline/ServeSession.swift`の`handleSeg`）
- Watchの`tapQueue`の記録（深さ）は、feedTaskが1秒に1回だけ書く。feedTaskが詰まっている間は記録が飛ぶ。`lagMS`は`depth * bufferMS`の推定値（detailは`est:depth*bufferMS`）
- Watchのobs（記録ファイル）の`transferFinished` / `transferFailed`は、metadataにsession・indexが無いため両方nilで記録される
- WatchObsLogの`resendLeftovers`は、file名からmetadataを復元できない`.jsonl`を送らずdiskに残す
- Watchの`interruptionNotification` / `mediaServicesWereResetNotification`は`init`で1回購読し、解除しない
- 録音を止めた後のdrain中に`ChunkWriter`の書き込みが失敗しても記録されない（`writeFailed`が`currentSessionID == session`で弾く）
- iPhoneの`Recorder`の音量通知の間引きは`Date`で測る（単調な時計ではない）
- iPhone側の話者分離・埋め込み送信は無い。Watchのownerを`WCSession.applicationContext`で同期する経路も無い（UserDefaultsのみ）
- iPhoneの`hello`は`connectPeer`でだけ作る。ownerの名前を変えても、再接続かappの再起動まで`hello`のownerは変わらない（segの`owner`は今の設定値が入る）

## 次にやること

- **T-tune**（Watchの小片の長さの計測）は実機計測なので未着手
- userの日頃の利用から、Watchの電池・中断・2時間・8時間の連続の問い合わせを受ける
- iPhone / Watchを入れ直す必要が出た時は、Xcodeへのアカウントログインが要る（userは当面しない決定）。順序と受け取り箱の注意は上の「入れ替えの注意」

## 参照

- Watch継続収録: `docs/superpowers/specs/2026-10-18-watch-continuous-recording-design.md`、背面受信の方式の根拠は`2026-10-18-watch-relay-research.md`（いずれもgit未追跡）
- M-unit（Macが収録していない時間のsegを収録として取り込むか）: issue #23。plan `docs/superpowers/plans/2026-10-18-watch-mac.md`（git未追跡）
