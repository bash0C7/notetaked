# HANDOFF — Notetake / notetaked

過去の経緯・commit・テスト件数は`git log -p HANDOFF.md`と`git log`にある。このファイルは現在の状態だけを書く。全体像と使い方は`README.md`（Watchを常用する時の注意もそこ）。iPhone / Watchの状態と注意は`docs/ios-watch.md`。

## 現在の状態（2026-11-27）

### 配置と署名
- **Mac**: `/Applications/Notetake.app`は`main`の現行コードの版（2026-11-27 23:11に`make install-app`）。appとdaemonは自己署名identity`Notetake Local Signing`で署名している（`Authority=Notetake Local Signing`）。`main`の`make verify`は2026-11-27に通過（743テスト）
  - 自己署名にした理由: appを署名していたApple Development証明書がOCSPで失効し（2026-11-20）、`backgroundtaskmanagementd`が`Trust evaluate failure`でログイン時自動起動の登録を拒否した（「Operation not permitted」）。keychainのApple Development証明書は3本とも失効している。`security find-identity -v`は失効を反映せず有効と表示するので当てにしない
  - 作り方: login keychainに自己署名のコード署名証明書（10年）を作り、codeSignに限って信頼する（信頼しないと`codesign`が`errSecInternalComponent`）。新しいMacでは`scripts/create-local-signing-identity.sh`。mac targetは`Apps/project.yml`でManual署名、daemonは`Makefile`の`MAC_SIGN_IDENTITY`。identityが無いと`make daemon`は失敗する（ad-hocへ落とすと、ビルドごとにcdhashが変わりTCCの許可が毎回外れるため）

### iPhone / Watch
- iPhone 16eは`7b5597f`相当、Apple Watch Series 8は`d9bf139`相当（ともに2026-10-18に入れた）。再署名にXcodeへのアカウントログインが要る（userは当面しない決定）
- 詳細と入れ替えの注意は`docs/ios-watch.md`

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

### 実機で確認済み
- 2026-11-27 23:11〜23:13: 署名の切り替え後、`backgroundtaskmanagementd`の判定が`[enabled, allowed, notified]`で信頼の失敗が出ない。メニューに「エラーあり」が出ない。収録`2026-11-27_231313`でmic（MacBook Proのマイク）とsystemの両方が文字起こしされた
- 2026-11-20: serveを`kill -9`で5回続けて落とすとアイコンが警告になり、ライブパネルに赤い帯1本（要約と、灰色の英語の詳細）が出て、serveが戻るとすべて消えた / 平常時の収録（開始→`say`→区切り→`say`→停止）の間、「エラーあり」は一度も出なかった
- 2026-10-23: serveの自動再起動（`kill -9`で1秒後に戻る、連続で落とすと待ちが1→30秒で頭打ち）、`serve.log`の記録、`serveを再起動`が固まったserve（`SIGSTOP`）も強制終了して起動し直すこと
- 2026-10-18: 蓋を閉じると内蔵micはちょうど`-120.0 dBFS`のゼロ音声になり（機器は残る）、開けると約10秒で戻る / 蓋を閉じてもsystem音声（ScreenCaptureKit）は取れ、iPhoneの発話も届き続ける。運用: 蓋を閉じる収録はiPhoneで声を録り、Macの収録も続ける（system音声と、iPhoneが切れた時の保険）
- 2026-10-17: 内蔵マイクを既定にした経路で収録中にOSの既定をiPhoneのマイクへ替えても、segの`input.name`は内蔵のまま音声が続く

## 環境と注意

- **userの収録中は、`make install-app`・iPhone / Watchへのinstall・入力音量の変更・appとdaemonの停止をしない**（収録の持続が最優先）。入れ替えはuserの了承を得てから
- **iPhone / Watchのinstall・更新は`docs/ios-watch.md`に従う**（順序と受け取り箱の注意がある）
- **署名の切り替えが入るとTCC（マイク / システム音声 / Screen Recording）の再許可が出る**。userが画面の前にいる時に行う。`tccutil reset Microphone|AudioCapture|ScreenCapture io.github.bash0c7.notetake`でリセットできる。appが子processで起動したdaemonの許可は親app（Notetake.app）に帰属する
- **`make daemon`の署名が終わる前にbinaryを起動しない**: amfidが署名を無効と判定し、Gatekeeperがbinaryをゴミ箱へ移す。ビルド完了後に起動する
- **ビルドは必ずMakefile経由**。`Makefile`は`PATH`を`/usr/bin`系とhomebrewに固定している（`~/.swiftly/bin`先頭だとXcode 27のSDKと合わないSwiftで`swift build`が落ちるため）
- **`make verify`と実機向けのxcodebuildを並行させない**。収録中だと特に、メモリ不足でbackground taskが落ちる（issue #9）。`device` skillは`.build/DerivedData-device`を使い、`make verify`のDerivedDataと分けている。コンパイルの真偽は`make verify`だけが決める（reviewerが通ると見たものが落ちた例が3回: `#Preview`の型検査の内部エラー、`@MainActor`クラスのstaticの非隔離参照、`@Sendable`クロージャが捕まえる生ポインタ）
- **zshでは`log`が組み込みと衝突する**ので`/usr/bin/log`を使う
- **前面の`sleep`はClaude Codeで使えない**。待ちを含む確認はscriptを`run_in_background`で走らせ、終了の知らせを待つ
- **`.superpowers/`は`.gitignore`、`docs/superpowers/`は`~/.config/git/ignore`で無視される**。古いspec・plan（2026-10-03のspecまでなど）は追跡済みだが、2026-10-18以降のspec・planは未追跡でそこにしか無いので消さない。worktreeには無いので、planは元のcheckoutの絶対pathで読む
- **`swift package resolve`はkeychain照会で落ちる**ので`swift package --disable-keychain --disable-netrc resolve`。binaryTarget（FluidAudio）の取得にネットが要る。ja-JP音声モデルは取得済み
- **Bash sandboxでは**git push・`gh`の資格情報が読めない（sandboxを無効にして実行。`~/.gitconfig`が読めない時は`GIT_CONFIG_GLOBAL=/dev/null`）。`make verify`はDerivedDataにpackageが無い初回だけsandbox内で止まりうる（sandbox外で実行）
- **音を出す実機テストは避ける**（イヤホンへ流れ続けるため）。確定の検証は`.claude/skills/daemon-realtest/scripts/silent-finalize.py`で生音声を作ってserveで確定させる。`say`をスピーカーから出してもmicは約-60 dBFSで認識されない
- **`MacBook`の蓋を閉じている間は内蔵micがゼロ音声になる**ので、赤の「音声がゼロです」にはならず蓋の情報表示になる（判定は単体テスト済み）
- **mac appの起動は`open /Applications/Notetake.app`**（binary直起動はUIが壊れる）。自動操作は`.claude/skills/mac-app`（メニュー項目の文字列に依存。メニューの文言を変えるときはskillも直す）。メニューは「収録開始」「収録停止」、ライブパネルは「セッション開始」「セッション終了」で食い違ったまま（`MenuContent.swift` / `LivePanelView.swift`）
- 開発機はApple M4 Pro。Foundation Models（`polish`）はApple Intelligence有効なMacで動き、sessionあたり4096 token（`--max-characters`でchunkを小さくできる）
- 状態ファイル（`~/Library/Application Support/Notetake/state/`）で今使うのは`process.heartbeat`・`capture-desired.json`・`capture-actual.json`・`capture-daemon.lock`。`capture-command.json`・`capture-event.json`・`capture.heartbeat`・`current-session.json`と`.tmp-`を含む一時ファイルは、どのprocessも読まないので手で消してよい
- 内蔵マイク+スピーカーで`--source both`収録すると、スピーカーの音をマイクが拾い、system音声とほぼ同じ内容がmic側にも別発話として二重に載る。同一Mac上のmic / system segは統合しない設計（`Reconciler`の同一deviceは統合しないガード）で、アプリ内`polish`も要約しない設計のため解消しない。**アプリ側で重複排除しない**（userの判断、2026-09-16）。回避: ヘッドホン（AirPods等）をマイクにする、または`final.md`を外部の汎用AIへ渡して整形してもらう

## user決定（今も有効）

- **Xcodeへのアカウントログインはしない**（2026-11-27）。iPhone / Watchは最近使っていないので後回しにし、mac appを安定して使えることを優先する。iPhone / Watchに関わるほかの決定は`docs/ios-watch.md`
- 人の声での話者分離の検証は行わない。人数が合わなければ`--speakers N`で確定し直す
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
- iPhone / Watch（Watch継続収録など）の未確認は`docs/ios-watch.md`

### 既知の挙動・見送り
- エラー表示（`error-indicator`）:
  - 確定を諦めた収録が生音声ごと残っている間は、確定し直すまでアイコンが警告のまま（起動時の回復が`final.<prefix>`を報告し直す）
  - serveが動いていない間（初回起動・出力先未設定を含む）もアイコンは警告（`hasError`が`serveIndicator`を数える）
  - 置き換えたserveのeventはエラー以外も捨てる（`AppModel`が`eventClient === client`でないeventを捨てる）
  - 手動の確定し直しの失敗は、確定済みの収録なら`gaveUp`として数えられないため、serveの再起動で消える
  - 1秒以内に別の通知が2件出ると先の1件を失う（`notice`はsourceごとに1件で、実状態は1秒ごとにしか書かない）
  - テストで固定していない: `ServeSession`・`AppModel`の呼び出し箇所（どの操作として報告するか、回復・停止での解消・通知の送出）、整形とログイン項目の回復。目視のreviewのみ
- ライブインジケーターのdeferredのminor（使っていて困ったら直す）:
  - 停止中のモニター（`MicLevelMonitor`）は「使える入力なし」になると、同じ固定先では`start`が何もしない。蓋を開けても開き直さず、起動に失敗しても同じ機器では再試行しない
  - `lastPeerSeg`は消す箇所が無く、「今の収録に入りました」が区切り・停止の後も残る
  - `startRecording`の`isStartPending`の安全網は10秒。収録の開始が10秒を超えると解除され、モニターとdaemonがマイクを取り合いうる
  - `RecordingLevelReader`（`PCMTailReader`）はファイルを開いたまま同じoffsetで読み進めるので、縮んだ・作り直されたファイルに追従しない
  - `StatusArea`の判定文言は`lineLimit(1)`でパネルの最小幅480ptでは切れうる。`polishNote`（`LivePanelView` / `MenuContent`）には`lineLimit`が無い
  - `AppModel`の蓋閉じ判定（内蔵mic）は近似で、単体では固定されていない（`IndicatorJudge`の判定部分は単体テスト済み）
- 区切り（`rotate`）は中間の停止statusを出さないため、録音中に変えた設定（名前・保存先）の`restartPending`再起動は、次の明示的な停止まで持ち越す（`restartPending`を適用するのは`!isRecording`のstatusだけ）
- `DaemonClient`: stdout chunkごとに`Task { @MainActor }`で`consumeStdout`を呼ぶため、順序がFIFO前提（AsyncStreamで直列化していない）

## 次にやること

急ぎのものは無い。

1. **userの日頃の利用から問い合わせを受ける**: 再ログイン後の自動起動、M-unit（issue #23）の要否。Watchの電池・中断・連続録音は`docs/ios-watch.md`
2. **iPhone / Watchを入れ直す必要が出た時**: `docs/ios-watch.md`（Xcodeへのアカウントログインが要る。userは当面しない決定）
3. **M-unitを採る場合**（issue #23）: planのTask 3（serveの振り分け）とTask 4（既存orphansの救済）。`docs/superpowers/plans/2026-10-18-watch-mac.md`（git未追跡）。採らないなら、Task 3・4は行わず今のまま（orphans）
4. **Web版の構想**（2026-09-19、issueは未作成、設計もspecも無い）: Googleログイン必須、データはGoogle Driveを正（ローカルはバッファ）、認可はGoogle OAuthでkeychain等の秘匿保存は使わずログインの都度取得、フロントはPicoRuby:wasmで完結、許可するアカウント（任意のGoogleか特定のWorkspaceドメインか）はサーバー起動時の設定で固定。まず、トークンをメモリ上のみで扱うOAuth（Authorization Code + PKCE等）、PicoRuby wasmからのHTTPS / fetch、Drive REST APIのscopeを調査する
5. 次に落ちたserveがあれば、`~/Library/Logs/Notetake/serve.log`から終了理由を見る

## 参照

- 設計spec（最初の全体設計。収録中の話者分離を前提にしていて古い部分がある）: `docs/superpowers/specs/2026-09-12-notetake-design.md`。現行の確定の設計: `2026-10-03-batch-finalize-redesign-design.md`。他は同dirの`specs/`・`plans/`（2026-10-18以降はgit未追跡）
- エラー表示: `docs/superpowers/specs/2026-11-19-error-indicator-design.md`、plan `docs/superpowers/plans/2026-11-19-error-indicator.md`（plan Task 5の記述は古く、specの追記が正。ともにgit未追跡）
- iPhone / Watch: `docs/ios-watch.md`（Watch継続収録のspecもそこから辿る）
- 課題: GitHub issues（openは#23のみ）。public repo: https://github.com/bash0C7/notetaked（default `main`）
- 検証コマンド: `make verify`（ゲート。最終行`verify: OK`）/ `make test` / `make daemon` / `make project` / `make app` / `make install-app` / `make register-login-item`
