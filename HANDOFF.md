# HANDOFF — Notetake / notetaked

過去の経緯・commit・テスト件数は`git log -p HANDOFF.md`と`git log`にある。このファイルは現在の状態だけを書く。全体像と使い方は`README.md`（Watchを常用する時の注意もそこ）。

## 現在の状態（2026-11-27）

### 配置と署名
- **Mac**: `/Applications/Notetake.app`は`main`の現行コードの版（2026-11-27 23:11に`make install-app`）。appとdaemonは自己署名identity`Notetake Local Signing`で署名している（`Authority=Notetake Local Signing`）。`main`の`make verify`は2026-11-27に通過（743テスト）
  - 自己署名にした理由: appを署名していたApple Development証明書がOCSPで失効し（2026-11-20）、`backgroundtaskmanagementd`が`Trust evaluate failure`でログイン時自動起動の登録を拒否した（「Operation not permitted」）。keychainのApple Development証明書は3本とも失効している。`security find-identity -v`は失効を反映せず有効と表示するので当てにしない
  - 作り方: login keychainに自己署名のコード署名証明書（10年）を作り、codeSignに限って信頼する（信頼しないと`codesign`が`errSecInternalComponent`）。新しいMacでは`scripts/create-local-signing-identity.sh`。mac targetは`Apps/project.yml`でManual署名、daemonは`Makefile`の`MAC_SIGN_IDENTITY`。identityが無いと`make daemon`は失敗する（ad-hocへ落とすと、ビルドごとにcdhashが変わりTCCの許可が毎回外れるため）
- **iPhone 16e**: `7b5597f`相当（2026-10-18に入れた）。その後の`524abfb`（最終受信・文字の経過秒を日付時刻で表示する変更）は入れた記録が無い
- **Apple Watch Series 8**: `d9bf139`相当（2026-10-18に入れた。現行のWatchコードと同じ）
- **iPhone / Watchは今は再署名できない**: 使える署名証明書が無く、入れ直すにはXcodeへのアカウントログインが要る（下の「user決定」）。無料Personal Teamなので1端末3 appまで、iCloud entitlementも使えない

### Macで動いているもの（現行機能の要点）
- 取り込みは`capture-daemon`（生音声をOS tmpへ書く）と`serve`（確定・出力・制御）の2process。収録の停止・区切りの後に、生音声全体を一括で文字起こし・話者分離して`final.md`と`speakers.json`を作る（収録中の発話に話者は付けない）
- `serve`が落ちたら、appが間隔を伸ばしながら（1→2→4→…最大30秒）諦めず再起動し、メニューとライブパネルに「serveを起動 / 再起動」がある。serveの起動・終了・stderrは`~/Library/Logs/Notetake/serve.log`（1MBで`serve.log.1`へ退避）
- 常時インジケーター: ライブパネルとiPhoneアプリに音量グラフと状態を常に出す（ゼロ音声3秒・開始の猶予5秒・文字が出ない30秒・daemon無応答15秒は初期値）
- エラー表示: アイコン（`exclamationmark.triangle` / `waveform`）+ メニュー1行 + ライブパネルの赤い帯。**エラーの状態が回復したら消える**（`ErrorBook`、keyごと）。操作を断ったエラーは10秒の一時表示、収録を止めると収録の処理のエラーは消える。`再開待ち`が10秒続くと`capture.<source>.retrying`のエラーになる。spec: `docs/superpowers/specs/2026-11-19-error-indicator-design.md`（末尾の実装で決めたことが正）
- 入力機器: 常に`--input-device`を渡し、保存値が無ければ`BuiltInMicrophoneDevice`。Continuity Capture（`ccwd` / `ccwl`）の機器は選択肢と自動追随から除く。OSの既定への追随はしない（AirPodsはパネルで選んだ時だけ）。pin先が切れたら録音を止めずOS既定へ落ち、表示も「既定」に戻る（前回のpinは覚えない）
- マイクの取り込みは入力だけのAUHALで行う。`AVAudioEngine`は出力機器と組になるため、既定の入力が出力（AirPods）と違うと`start`が`-10868`で失敗するか、成功しても音声が届かなかった。作り直す契機: 既定の入力・機器の一覧・サンプルレートの変化、開始失敗、音声が5秒届かない時（`CaptureStall`）
- system音声はScreenCaptureKitで取る（macOS 27ではCoreAudio Process Tapだと音質が劣化した）。音を出すprocessが無い間も無音のbufferが届き続ける。Screen Recording TCC許可が要る
- ペアリングはMacのメニュー「iPhoneとペアリング」のQRをiPhoneで読む（既存のBonjour + TLS PSKの接続は変えていない。QRはコードの伝達手段）
- Macが収録していない時間に届いたWatch / iPhoneのsegは`orphans.jsonl`（保存先）に残る（失われない）。収録として取り込むかはissue #23で保留
- Watchの背面受信: Watchが小片を閉じるたびに`sendMessage`の合図でiPhoneを起こす。手首を下げるとWatchは`isReachable`がfalseになり合図が届かないため、iPhoneの「Watch受信モード」（無音再生で背面に生き続ける、12時間で自動off）を常用する

### 実機で確認済み
- 2026-11-27 23:11〜23:13: 署名の切り替え後、`backgroundtaskmanagementd`の判定が`[enabled, allowed, notified]`で信頼の失敗が出ない。メニューに「エラーあり」が出ない。収録`2026-11-27_231313`でmic（MacBook Proのマイク）とsystemの両方が文字起こしされた
- 2026-11-20: serveを`kill -9`で5回続けて落とすとアイコンが警告になり、ライブパネルに赤い帯1本（要約と、灰色の英語の詳細）が出て、serveが戻るとすべて消えた / 平常時の収録（開始→`say`→区切り→`say`→停止）の間、「エラーあり」は一度も出なかった
- 2026-10-23: serveの自動再起動（`kill -9`で1秒後に戻る、連続で落とすと待ちが1→30秒で頭打ち）、`serve.log`の記録、`serveを再起動`が固まったserve（`SIGSTOP`）も強制終了して起動し直すこと
- 2026-10-18: Watch受信モード（ζ）で、手首を下げたままでもWatchの発話が約15〜18秒でMacの収録に`platform: watchos / source: watch`として入る / 蓋を閉じると内蔵micはちょうど`-120.0 dBFS`のゼロ音声になり（機器は残る）、開けると約10秒で戻る / 蓋を閉じてもsystem音声（ScreenCaptureKit）は取れ、iPhoneの発話も届き続ける。運用: 蓋を閉じる収録はiPhoneで声を録り、Macの収録も続ける（system音声と、iPhoneが切れた時の保険）
- 2026-10-17: 内蔵マイクを既定にした経路で収録中にOSの既定をiPhoneのマイクへ替えても、segの`input.name`は内蔵のまま音声が続く
- 2026-10-18: Watchを手首を下げ・ロックのまま約60分録音（G1）して、小片180個・欠番0・転送失敗0

## 環境と注意

- **user の収録中は、`make install-app`・iPhone / Watchへのinstall・入力音量の変更・appとdaemonの停止をしない**（収録の持続が最優先）。入れ替えはuserの了承を得てから
- **入れ替えの順序は Mac → iPhone → Watch**。iPhoneはWatchと同じか新しい版にする。旧Macは新しい`watch_status`を「malformed peer line」としてstderrに出すので、Macを先に
- **iPhoneを更新する前に、旧版のiPhoneを前面にして受け取り箱を空にする**。旧版は新Watchの合図でも背面で起き、背面ではTranscriberを作れず小片を削除しうる。旧版のiPhoneは`kind: obs`のファイルを小片として読んで削除し、Watchは転送成功として自分の側も消すため記録が全部失われる。更新後は`Documents/watch-inbox`の`failed/`に`.m4a`が入っていないか確かめる
- **署名の切り替えが入るとTCC（マイク / システム音声 / Screen Recording）の再許可が出る**。userが画面の前にいる時に行う。`tccutil reset Microphone|AudioCapture|ScreenCapture io.github.bash0c7.notetake`でリセットできる。appが子processで起動したdaemonの許可は親app（Notetake.app）に帰属する
- **`make daemon`の署名が終わる前にbinaryを起動しない**: amfidが署名を無効と判定し、Gatekeeperがbinaryをゴミ箱へ移す。ビルド完了後に起動する
- **ビルドは必ずMakefile経由**。`Makefile`は`PATH`を`/usr/bin`系とhomebrewに固定している（`~/.swiftly/bin`先頭だとXcode 27のSDKと合わないSwiftで`swift build`が落ちるため）
- **ファイルを足した後、iPhoneのbuildが「cannot find type」で落ちる時は`make project`**（`Apps/Notetake.xcodeproj`を作り直す。生成物でgit管理外）
- **`make verify`と実機向けのxcodebuildを並行させない**。収録中だと特に、メモリ不足でbackground taskが落ちる（issue #9）。`device` skillは`.build/DerivedData-device`を使い、`make verify`のDerivedDataと分けている。コンパイルの真偽は`make verify`だけが決める（reviewerが通ると見たものが落ちた例が3回: `#Preview`の型検査の内部エラー、`@MainActor`クラスのstaticの非隔離参照、`@Sendable`クロージャが捕まえる生ポインタ）
- **zshでは`log`が組み込みと衝突する**ので`/usr/bin/log`を使う
- **前面の`sleep`はClaude Codeで使えない**。待ちを含む確認はscriptを`run_in_background`で走らせ、終了の知らせを待つ
- **`docs/superpowers/`と`.superpowers/sdd/`はgit管理外**（`~/.config/git/ignore`と`.gitignore`）。spec・planはそこにしか無いので消さない。worktreeには無いので、planは元のcheckoutの絶対pathで読む
- **`swift package resolve`はkeychain照会で落ちる**ので`swift package --disable-keychain --disable-netrc resolve`。binaryTarget（FluidAudio）の取得にネットが要る。ja-JP音声モデルは取得済み
- **Bash sandboxでは**git push・`gh`の資格情報が読めない（sandboxを無効にして実行。`~/.gitconfig`が読めない時は`GIT_CONFIG_GLOBAL=/dev/null`）。`make verify`はDerivedDataにpackageが無い初回だけsandbox内で止まりうる（sandbox外で実行）
- **音を出す実機テストは避ける**（イヤホンへ流れ続けるため）。確定の検証は`.claude/skills/daemon-realtest/scripts/silent-finalize.py`で生音声を作ってserveで確定させる。`say`をスピーカーから出してもmicは約-60 dBFSで認識されない
- **`MacBook`の蓋を閉じている間は内蔵micがゼロ音声になる**ので、赤の「音声がゼロです」にはならず蓋の情報表示になる（判定は単体テスト済み）
- **mac appの起動は`open /Applications/Notetake.app`**（binary直起動はUIが壊れる）。自動操作は`.claude/skills/mac-app`（メニュー項目の文字列に依存。メニューの文言を変えるときはskillも直す。メニューは「収録開始」、ライブパネルは「セッション開始」で食い違ったまま）
- 開発機はApple M4 Pro。Foundation Models（`polish`）はApple Intelligence有効なMacで動き、sessionあたり4096 token（`--max-characters`でchunkを小さくできる）
- 使われなくなった状態ファイル（`~/Library/Application Support/Notetake/state/`の`capture-command.json`・`capture-event.json`・`capture.heartbeat`・`current-session.json`と`.tmp-`を含む一時ファイル）はどのprocessも読まない。手で消してよい
- 内蔵マイク+スピーカーで`--source both`収録すると、スピーカーの音をマイクが拾い、system音声とほぼ同じ内容がmic側にも別発話として二重に載る。同一Mac上のmic / system segは統合しない設計（`Reconciler`の同一deviceは統合しないガード）で、アプリ内`polish`も要約しない設計のため解消しない。**アプリ側で重複排除しない**（userの判断、2026-09-16）。回避: ヘッドホン（AirPods等）をマイクにする、または`final.md`を外部の汎用AIへ渡して整形してもらう

## user決定（今も有効）

- **Xcodeへのアカウントログインはしない**（2026-11-27）。iPhone / Watchは最近使っていないので後回しにし、mac appを安定して使えることを優先する
- 人の声での話者分離の検証は行わない。人数が合わなければ`--speakers N`で確定し直す
- 方位の軸校正（issue #2）はしない（2026-10-09）。iPhoneのFOA方位は4方向に分かれず、校正は不要と判断
- `HKWorkoutSession`は使わない。ヘルスケアの`signal-layer`は破棄（PR #20 close）。個人開発署名のまま
- iPhone 13 Proは対象外（FOAの`input.spatial`がfalse）
- Watchの電池・中断・2時間・8時間の試験は「日頃の利用から、また問い合わせる」（2026-10-18）。userは「いったん区切り。このまま使い続けたい」とした
- M-unit（issue #23）は、日頃の利用でorphansに残る量と、収録として読みたい場面を見てから決める。それまでは今の動き（orphans）のまま
- ライブパネルの入力デバイス選択は、設定Windowでなくライブパネルだけに置く

## 未確認・既知の問題

### 実機で未確認
- **ログイン時の自動起動**: 再ログイン後に実際に自動起動するか（登録の判定は2026-11-27に`enabled, allowed`を確認済み）
- **再開待ちが10秒続くと警告にする**判定（Coreで単体テスト済み、実機では未確認。2026-11-20の試行ではsystem音声がTCC拒否で「再開待ち」のまま警告にならなかったため直した）
- エラー表示: `31996c0`以降の版のキー付きの帯・一時表示の見た目、ディスク満杯からの回復（実機で再現していない）
- serve: 孤児のserve（このappのclientが持たないprocess）の`SIGKILL` / serve不在の間にパネルの「セッション開始」を押した時の挙動（文字の一覧が消える）/ **serveが最初に落ちた理由は不明**（2026-10-22 21:39。stderrの行き先もcrash reportも無かった。次に落ちたらまず`serve.log`の終了理由を見る）/ appの起動3秒後にsignal 9でserveが終わり、すぐ起動し直された記録が1回あり、誰が止めたかは未調査
- マイク: 3時間の収録が止まった引き金（2026-10の`144154`）は再現できていない。`CaptureStall`の途絶の見張りは単体テストだけで実機では動かしていない。固定した機器の物理切断（`blueutil`）をAUHAL化の後に確かめていない / `ccwl`（無線）の値、AirPodsを選んだ後の切断（`inputReset`で内蔵へ戻る流れ）、パネルのドロップダウンを開いての目視
- 2026-10-17にmicもsystemも`-120.0 dBFS`（完全な無音）のまま録音中の表示が続いた事故は原因未確定（再ビルド前の版の署名が`Authority=(unavailable)`だった。署名との関係は未確認）。今は常時インジケーターで気づける
- 長時間のsystem音声: 最小構成（映像を使わない`width/height=2`）のScreenCaptureKitストリームが数時間持つか / 複数ディスプレイでの`SCShareableContent.current.displays.first`の妥当性
- ライブインジケーター: 蓋を閉じている最中のパネルの文言（観測不能）/ 最小化でのマイクの点 / 欠測の赤（daemonの取り込みが止まる状況）
- 確定: 停止から確定までの通しと、「収録の話者」windowでの確定の失敗・再試行の表示の実機確認が薄い。話者分離の過分割（同じ人が複数の話者に分かれる）は別の問題として残る。合成音声2人（Kyoko / Otoya）は両方「話者1」になった（原因未調査、人の声の検証はしない決定）
- Watch継続収録（2026-10-18）: R3（20秒ごとの起こしを1時間）/ R4（背面でSpeechAnalyzerが確定結果を出すか。発話は確定して届いているが語の切れ方は未評価）/ R6 / R7（無音再生の1時間・中断からの再開・電池）/ R8 / 中断（通話・Siri・AirPods・アラーム）でMacのWatch行がalertになるまで / 2時間・8時間の連続 / ζの1時間あたりの電池（目標3%/時以下。userが着けて測る必要がある）
  - 参考値: Watchは約30分で10%減った（画面の点灯を含みうる）。userのタイマーでWatchの収録が`halted`になり、再開は手動だった

### 既知の挙動・見送り
- エラー表示（`error-indicator`）:
  - 確定を諦めた収録が生音声ごと残っている間は、確定し直すまでアイコンが警告のまま
  - serveが動いていない間（初回起動・出力先未設定を含む）もアイコンは警告
  - 置き換えたserveのeventはエラー以外も捨てる
  - 手動の確定し直しの失敗はserveの再起動で消える
  - 1秒以内に別の通知が2件出ると先の1件を失う
  - テストで固定していない: `ServeSession`・`AppModel`の呼び出し箇所（どの操作として報告するか、回復・停止での解消・通知の送出）、整形とログイン項目の回復。目視のreviewのみ
- Watch / iPhone:
  - 台帳への「処理済み」はfeed時点で記録するため、背面でappが落とされると末尾の数秒の文字が戻らない（音声は`finish`成功まで受け取り箱に残すが、再feedはしない）
  - `auto_stopped`はiPhone・Macに出ない（specどおり）
  - 1aが受け取り箱に残したsidecar無しの`.m4a`は、新しいiPhoneが`failed/`へ移し7日後に消す
  - iPhoneのmic収録中はζの無音再生が止まり、終わると再開する。通話・Siri・タイマーなどの中断でWatchの収録が止まると手動で開始し直す
- 2026-10-18時点で記録した小さな未解決（その後の修正で直った分があるかもしれないが、確認していない）: `PeerClient`の再接続時の送信順で、Macのcursorが古いsegを捨てる / Watchの記録の深さは受信時のみ計測（詰まると飛ぶ）、`lagMS`は推定値 / obsの`transferFinished` / `transferFailed`にsession・indexが無い / metadata復元に失敗した`.jsonl`がdiskに残る / 通知購読の解除なし / `mediaServicesReset`後も同じengineを使い回す / 停止後にdrain中のbufferの書き込み失敗は記録されない
- ライブインジケーターのdeferredのminor（使っていて困ったら直す）: 停止中のモニターは「使える入力なし」の後、蓋を開けても開き直さず、起動に失敗すると同じ機器では再試行しない / `lastPeerSeg`の「今の収録に入りました」が区切り・停止の後も残る / 収録の開始が10秒を超えると`isStartPending`の安全網が切れてモニターとdaemonが競合しうる / `RecordingLevelReader`は縮んだ・作り直されたファイルに追従しない / `StatusArea`の判定文言が480ptで切れうる、`polishNote`に`lineLimit`無し / iPhoneの`Recorder`の間引きが`Date`（単調でない）/ `AppModel`の蓋閉じ判定（内蔵mic）は近似で単体では固定されていない
- 区切り（`rotate`）は中間の停止statusを出さないため、録音中に変えた設定（名前・保存先）の`restartPending`再起動は次の明示的な停止まで持ち越す
- `DaemonClient`: stdout chunkごとのTask hopがFIFO前提（AsyncStreamで直列化は未対応）
- iPhone側の話者分離・埋め込み送信、Watchのownerを`WCSession.applicationContext`で同期、`hello`のowner名変更の即時反映は未実装
- 収録中のprocess分離（issue #15）の積み残し: capture-daemonが再起動時に直前のcommandを再生しうる / `serve`は`.inputFallback`以外のcaptureの`.error`を無視する（2026-09-19時点の記録。その後のエラー表示の作り直しで解消済みかもしれないが、確認していない） / resume直後の再処理区間が`Reconciler`で重複除去されず、crash直前の数秒が近い内容で二重に見えうる / `CaptureControlChannel`の壁時計比較・`send()`失敗時の一時ファイル残留・破損channelファイルの黙った無限停止

## 次にやること

急ぎのものは無い。

1. **userの日頃の利用から問い合わせを受ける**: Watchの電池・中断・2時間・8時間の連続、再ログイン後の自動起動、M-unit（issue #23）の要否
2. **iPhone / Watchを入れ直す必要が出た時**: Xcodeへのアカウントログインが要る（userは当面しない決定）。順序と受け取り箱の注意は上の「環境と注意」。iPhoneは`.claude/skills/device/scripts/install.sh iphone`、Watchは`install.sh watch`
3. **M-unitを採る場合**（issue #23）: planのTask 3（serveの振り分け）とTask 4（既存orphansの救済）。`docs/superpowers/plans/2026-10-18-watch-mac.md`（git管理外）。採らないなら、Task 3・4は行わず今のまま（orphans）
4. **T-tune**（Watchの小片の長さの計測）は実機計測なので未着手
5. **Web版の構想**（2026-09-19、issueは未作成、設計もspecも無い）: Googleログイン必須、データはGoogle Driveを正（ローカルはバッファ）、認可はGoogle OAuthでkeychain等の秘匿保存は使わずログインの都度取得、フロントはPicoRuby:wasmで完結、許可するアカウント（任意のGoogleか特定のWorkspaceドメインか）はサーバー起動時の設定で固定。まず、トークンをメモリ上のみで扱うOAuth（Authorization Code + PKCE等）、PicoRuby wasmからのHTTPS / fetch、Drive REST APIのscopeを調査する
6. 次に落ちたserveがあれば、`~/Library/Logs/Notetake/serve.log`から終了理由を見る

## 参照

- 設計spec（最初の全体設計。収録中の話者分離を前提にしていて古い部分がある）: `docs/superpowers/specs/2026-09-12-notetake-design.md`。現行の確定の設計: `2026-10-03-batch-finalize-redesign-design.md`。他は同dirの`specs/`・`plans/`（いずれもgit管理外）
- Watch継続収録: `docs/superpowers/specs/2026-10-18-watch-continuous-recording-design.md`、背面受信の方式の根拠は`2026-10-18-watch-relay-research.md`
- エラー表示: `docs/superpowers/specs/2026-11-19-error-indicator-design.md`、plan `docs/superpowers/plans/2026-11-19-error-indicator.md`（plan Task 5の記述は古く、specの追記が正）
- 課題: GitHub issues（open は #23 のみ）。public repo: https://github.com/bash0C7/notetaked（default `main`）
- 検証コマンド: `make verify`（ゲート。最終行`verify: OK`）/ `make test` / `make daemon` / `make project` / `make app` / `make install-app` / `make register-login-item`
