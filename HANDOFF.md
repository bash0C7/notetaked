# HANDOFF — Notetake / notetaked

## 状態（2026-11-27）— mac appとdaemonを自己署名identity`Notetake Local Signing`で署名する（`main`で`make verify`通過: 743テスト）。`/Applications`はこの版（2026-11-27 23:11に`make install-app`）

- **発端**: 2026-11-24、メニューに「ログイン時自動起動の登録に失敗しました: Operation not permitted」。`backgroundtaskmanagementd`のログに`Trust evaluate failure: [leaf Revocation4]`。appを署名したApple Development証明書（SHA-1 `4EAF4305…`）がOCSPで`revoked`（2026-11-20 21:50 JST、理由`superseded`）。keychainのApple Development証明書は3本とも失効。`security find-identity -v`は失効をすぐには反映せず、有効と表示していた
- **user決定**: Xcodeへのアカウントログインはしない。iPhone / Watchは最近使っていないので後回しにし、mac appを安定して使えることを優先する
- **やったこと**: login keychainに自己署名のコード署名証明書`Notetake Local Signing`（SHA-1 `F89C430D…`、10年）を作り、codeSignに限って信頼した（信頼しないと`codesign`が`errSecInternalComponent`）。新しいMacでは`scripts/create-local-signing-identity.sh`で作る。mac targetは`Apps/project.yml`でManual署名、daemonは`Makefile`の`MAC_SIGN_IDENTITY`。identityが無ければ`make daemon`は失敗する（ad-hocへ落とさない）
- **実機で確認済み（2026-11-27 23:11、`make install-app`後）**: `/Applications/Notetake.app`とdaemonの`Authority=Notetake Local Signing`。`backgroundtaskmanagementd`の判定が`[enabled, allowed, notified]`になり、信頼の失敗は出ない。メニューに「エラーあり」が出ない
- **実機で確認済み（2026-11-27 23:13、署名の切り替え後）**: 収録`2026-11-27_231313`でmic（MacBook Proのマイク）とsystemの両方が文字起こしされた
- **未確認**: 再ログイン後に実際に自動起動するか
- **iPhone / Watch**: 署名に使える証明書が無い。入れ直すにはXcodeへのアカウントログインが要る

## 状態（2026-11-20）— エラー表示をアイコン + ライブパネルにし、回復したら消す（branch `error-indicator`、`main`へmerge済み `cb2ab11`。merge後の`main`で`make verify`通過: 743テスト）。`/Applications`は`ff5e35d`の版（2026-11-20に`make install-app`）

- **発端**: メニューの赤字（`10:01 system: 生音声を書けません: … No space left on device`）が長い英語の1行で読めず、ディスクの空きが戻っても消えなかった
- **user決定**: エラーはアイコンで示し、詳細はライブパネル。**エラーの状態が回復したら消す（全エラー）**。操作を断ったエラー（`収録していません`など）は10秒の一時表示。収録を止めたら、その収録の処理のエラー（ライブの文字起こし・収録の記録）は消す。serveのエラーはkeyごとの日本語の要約を出し、英語の原文は詳細に回す。serveが落ちている間の帯は1本にまとめる。実機で全ケースは確かめず、**回復の対応はコードとテストで保証する**
- **作り（`make verify`通過: 733テスト・Swift警告0・iOS/watchOSコンパイル）**:
  - Core: `ErrorBook`（keyごと、最初の時刻を保つ、serveの再起動で消したkeyが60秒以内に戻れば時刻を引き継ぐ、一時表示は10秒）/ `AppErrorRules`（eventからErrorBookへの規則、serveの帯へのまとめ）/ `ServeOperation`・`ServeErrorReporter`（serveの操作とkey・日本語の要約・停止で消す操作、エラー中の時だけ`resolved`を送る）/ `ServeMessage`（keyの無い日本語の文言）
  - capture: 失敗を種類ごと（生音声・開けない・時刻情報・16kHz変換）に持ち、それぞれ自分の成功で消す（`CaptureStatus.lastError`）。1回きりの通知（既定入力へ戻った等）は時刻付き（`notice_at_ms`）で運び、serveが一時表示として送る。時刻情報の書き込みに失敗したらanchorを書き直す
  - 収録中にcaptureの情報が無いstatusは「分からない」としてエラーを消さない。capture-daemonの無応答・切り替え待ち（`captureDaemon`）もアイコンの警告に数える
  - app: アイコン（`exclamationmark.triangle` / `waveform`）・メニューの1行「エラーあり — ライブパネルで確認」・ライブパネルの赤い帯（要約（HH:mmから）・灰色の詳細）。ENOSPCは「ディスクの空きがありません」
- **テストで固定していないこと**: ServeSession・AppModelの呼び出し箇所（どの操作として報告するか、回復・停止での解消・通知の送出をどこで呼ぶか）、整形とログイン項目の回復（AppModelにだけある）。ServeSessionを組み立てるテストが無いため、Opusの全体reviewと修正後のreviewで目視確認した
- **既知の挙動・見送り**: 確定を諦めた収録が生音声ごと残っている間は、確定し直すまでアイコンが警告のまま / serveが動いていない間（初回起動・出力先未設定を含む）もアイコンは警告 / 置き換えたserveのeventはエラー以外も捨てる / 手動の確定し直しの失敗はserveの再起動で消える / 1秒以内に別の通知が2件出ると先の1件を失う
- **実機で確認済み（2026-11-20 00:29〜00:45、`make install-app`後、userの了承あり。`5fd8ac1`の版）**: 平常時は`waveform` / serveを`kill -9`で5回続けて落とすと`exclamationmark.triangle`とメニューの「エラーあり — ライブパネルで確認」、ライブパネルに赤い帯1本（1行目「serveが動いていません（signal 9）。14秒後に再起動します」、2行目に灰色で「daemonが予期せず終了しました (signal 9)」）/ serveが戻るとすべて消えた
- **正常系を実機で確認済み（2026-11-20 08:53〜08:54、`31996c0`の版）**: 収録開始→`say`→区切り→`say`→停止→20秒、の間メニューに「エラーあり」は一度も出ず、mic・systemとも取り込み中、発話は2本の収録それぞれに入った（`2026-11-20_085319` / `_085344`。テスト用の収録は、08:49・08:52の分と合わせてuserの了承で削除済み）。**直前の08:49の試行ではsystem音声がTCC拒否で「再開待ち」のまま、アイコンは警告にならなかった**（「再開待ち」をエラーに数えていなかった → userの了承で、再開待ちが10秒続いたら`capture.<source>.retrying`のエラーにし、取り込みに戻れば消すよう直した。判定はCoreでテスト済み、実機では未確認）。`tccutil reset ScreenCapture io.github.bash0c7.notetake`の後に収録開始でダイアログを出し、userが許可（macOSがappを起動し直した）
- **実機で未確認**: `31996c0`の版の画面（install後にserveを5回落としたが、画面がロック中で撮影が真っ黒。復帰後のメニューはエラーの行が無く平常）/ ErrorBookの帯（capture・serveのkey付き・一時表示）の見た目 / ディスク満杯からの回復（実機で再現していない）
- spec: `docs/superpowers/specs/2026-11-19-error-indicator-design.md`（末尾に実装で決めたこと）、plan: `docs/superpowers/plans/2026-11-19-error-indicator.md`（git管理外。planのTask 5の記述は古く、specの追記が正）、ledger: `.superpowers/sdd/2026-11-19-error-indicator/progress.md`

## 状態（2026-10-23 朝）— serveが落ちたまま戻らない問題の修正（branch `serve-recovery`）。`make verify`通過、実機で確認済み

- **事象**: 2026-10-22 21:39にserveが落ち、app（3日稼働）は再起動せず、約1時間45分気づかなかった（capture-daemonは収録を続けていたが文字にならない）。最初に落ちた理由は**不明**（stderrの行き先が無く、crash reportも無い）
- **原因（コードから確認）**: `scheduleRestart`が60秒に5回で諦め、再試行の契機は「serveの終了」だけ。heartbeat監視は`daemonRunning == true`の時だけ働くため、一度諦めると誰も再起動しない。上限に達したことが実際に起きたかは未確認
- **直したこと（`make verify`通過: 668テスト・警告0・iOS/watchOSコンパイル）**: ①再起動を諦めず、1→2→4→…最大30秒の間隔で予約し続ける（serveが30秒以上生きたら数え直す。`ServeRestartPolicy`） ②5秒の監視がserve不在も拾う ③serveの起動・終了（code / signal / 生存秒）・stderrを`~/Library/Logs/Notetake/serve.log`へ追記（1MBで`serve.log.1`へ退避） ④serve不在の間、ライブパネルのStatusAreaに赤い帯、メニューに赤い文言 ⑤メニューとライブパネルに`serveを起動` / `serveを再起動`（実行中のserveと、このappのbundleの孤児serveを`SIGKILL`して起動し直す。`quit`は送らないので収録は引き継ぐ）
- **実機で確認済み（2026-10-23 09:00〜09:05、入れ替え後、収録中）**: `kill -9`で落とすと1秒後に自動で戻る / 連続で落とすと待ち時間が1→2→4→8→16→30秒（頭打ち）になる / serve不在の間、ライブパネルに赤い帯「serveが動いていません（signal 9）。N秒後に再起動します」が出る / `serve.log`に起動・終了（signal・生存秒）・stderrが残る / `serveを再起動`が、正常なserveも、`SIGSTOP`で固まったserveも強制終了して起動し直す / 自動再起動の待機中に`serveを起動`で即起動する。いずれもcapture-daemonは落ちず、17:15の収録は続いた
- **未確認**: 孤児のserve（このappのclientが持たないprocess）の`SIGKILL` / serve不在の間はパネルが「セッション開始」を押せる状態になり、文字の一覧が消える（既存の`handleExit`の挙動で、復帰後は収録を引き継ぐ。押した時の挙動は未確認）。`/Applications`のNotetake.appは2026-10-23 00:03に`make install-app`で入れ替え済み（userの了承あり）。入れ替え直後に新serveが17:15の収録を引き継ぎ（`resumed 2026-10-22_171512`）、`serve.log`が書かれることは確認した。**起動の3秒後にsignal 9で終了し、すぐ起動し直された記録が1回あり、誰が止めたかは未調査**（appの起動直後の再起動処理が疑わしいが未確認）
- **最初に落ちた理由を調べる**: 入れ替えた後は`serve.log`に終了理由が残る。次に落ちたらまずそこを見る
- plan: `docs/superpowers/plans/2026-10-22-serve-recovery.md`（git管理外）

## 状態（2026-10-18 夜）— Watch継続収録はPR #24で`main`へmerge済み（merge commit `588e751`）。Mac・iPhone・Watchへ入れ替え済み。実機の結果とζの採用は下記（最優先で読む）

- **merge済み**: PR #24で`main`へmerge。`watch-continuous`・`watch-1a-obs-outbox-color`とstream別のbranch・worktreeはローカルもoriginも削除済み。`docs/superpowers/`と`.superpowers/sdd/`はgit管理外なので消さない。userは「いったん区切り。このまま使い続けたい」とした（2026-10-18）
- **保留**: M-unit（Macが収録していない時間のWatch / iPhoneのsegを収録として取り込むか）は**issue #23**。現状はorphans.jsonlに残る。userが電池の測定・中断・2時間・8時間の試験は「日頃の利用から、また問い合わせる」とした（Watchの電池は約30分で10%減を見たが、画面の点灯を含みうる）
- **使い続ける時の注意**: iPhoneの「Watch受信モード」を入にしておく（12時間で自動off。1日1回、前面で入れ直す。切れると手首を下げている間はiPhoneを起こせない）/ タイマー・通話・Siriなどの中断でWatchの収録が止まると手動で開始し直す / iPhoneのmic収録中はζの無音再生が止まり、終わると再開する
- **コミット**: contracts `7cd9c5d` → C(Mac) `eaa19a7` → A(Watch) `dfab9c1` → B(iPhone) `771cf57`・`b505e08` → 統合reviewの修正 `d9bf139`(A)・`ad597c7`(B) → 再接続の逐次化 `0670790`・ζ `7b5597f`。`make verify`は通過（Core 660テスト・Swift警告ゼロ・iOS/watchOSコンパイル）
- **背面受信の方式（2026-10-18採択、α'）**: iPhoneが背面でWatchの小片を処理しない原因は、`transferFile`がiPhone appを起こさないこと。Watchが小片を閉じるたびに`sendMessage`の合図（`WatchWakeMessage`）を送ってiPhoneを背面で起こし、iPhoneは`didReceiveMessage`でbackground taskを取って受信→文字起こし→Mac送信まで済ませる（`PeerClient`は起きたら即再接続）。Watchが背面で`isReachable`をtrueにできない時だけ、iPhoneが無音再生で生き続けるζ（B Task 7c）を入れる。Macで文字起こし（β）とWatch→Mac直送は採らない。根拠: `docs/superpowers/specs/2026-10-18-watch-relay-research.md`
- **実装した範囲**: contracts全部 / A: 合図とisReachableの記録、小片の永続と起動時の再送、待ち行列の上限、最後の小片の`is_final`、10時間の自動停止、止まった通知（dead-man）、Watchの最小の表示 / B: 受け取り箱の耐久化と回収、受信列の直列化（AsyncGate）、台帳、Watch状態の組み立てと表示とMacへの`watch_status`、起こされた時のbackground task、背面で止まる前の状態送信 / C: 終端の連鎖を断つ、`PeerRecordingRouter`（純粋な型。serveへ未配線）、`watch_status`の受信とWatch行。review（Sonnet / Opus）で、データ消失・競合の欠陥を計15件以上直した
- **未着手・保留**: ①**C Task 3（serveの振り分け）・Task 4（救済）= M-unit。userの了承待ち**（設計書§0④「orphansに留める」と§8のM-unitが食い違う。了承が無い間は今の動き＝orphans） ②A Task 7（T-tune: 小片の長さの計測）は実機計測 ③B Task 7c（ζ）は実機gateのR1が不合格の時だけ ④C Task 7（β）はR4が不合格の時だけ
- **実機の結果（2026-10-18 21:30〜22:25、Mac・iPhone・Watchに入れて測定）**:
  - **R1 不合格**: 手首を下げた録音中のWatchは`isReachable`がfalse（最初の小片だけtrue）。合図（`sendMessage`）は手首を上げた時などだけ届き、背面のiPhoneは約6分間起こされず、小片が受け取り箱に溜まった（小片18個）
  - **R2 良好**: 合図が届いた時は、ロック中・背面のiPhoneが起き、溜まっていた小片をまとめて処理した（1回の起床で数個〜十数個）
  - **R5 初版は不合格→修正で改善**: 初版は背面起床中の十数秒でMacへ再接続できなかった（探索中・接続中のまま止まった試行を作り直さず、接続に時間制限も無かった）。逐次化した再接続（直接接続3秒→browse、TCP時間制限5秒、前面化でも再接続、つなぎ中のtask保持は`finishAll`できる間だけ）で、背面でも接続できた（所要65ms）
  - **ζ（Watch受信モード）が有効**: ζを入れた22:19以降、手首を下げたままでも約20秒ごとに受信が続き（受け取り箱の溜まり0、欠番0）、Watchの発話が約15〜18秒でMacの収録に`platform: watchos / source: watch`として入った。**ζを常用の既定にする方向**
  - **Watchの割り込み**: userのタイマーで21:42:42にWatchの収録が`interruption_began`→`halted`（記録は`halted`、再開は手動）
  - **電池**: Watchが21:55の65%から22:24の55%（約30分で10%。画面を点けた時間を含みうる）。iPhone側の消費は未測定。ζの1時間あたりの電池（目標3%/時以下）はuserが着けて測る必要がある
  - **未検証のまま**: R3（20秒ごとの起こしを1時間）/ R4（背面でSpeechAnalyzerが確定結果を出すか。ζの版で発話は確定して届いているが、語の切れ方は未評価）/ R6 / R7（無音再生の1時間・中断からの再開・電池）/ R8 / 中断（通話・Siri・AirPods・アラーム）でMacのWatch行がalertになるまで / 2時間・8時間
- **既知の残り**: 台帳への「処理済み」はfeed時点で記録するため、背面でappが落とされると末尾の数秒の文字が戻らない（音声は`finish`成功まで受け取り箱に残すが、再feedはしない）/ `auto_stopped`はiPhone・Macに出ない（specどおり）/ 1aが受け取り箱に残したsidecar無しの`.m4a`は、新しいiPhoneが`failed/`へ移し7日後に消す
- **⚠ 実機への入れ替え（userの収録が無い時だけ、userの了承を得て）**: 順序は**Mac → iPhone → Watch**。**iPhoneを更新する前に、旧版のiPhoneを前面にして受け取り箱を空にする**（旧版は新Watchの合図でも背面で起き、背面ではTranscriberを作れず小片を削除しうる。iPhoneはWatchと同じか新しい版が必須）。更新後は`Documents/watch-inbox`の`failed/`に`.m4a`が入っていないか確かめる。旧Macは`watch_status`を「malformed peer line」としてstderrに出すので、Macを先に。**2026-10-18 21:19〜22:00にMac・iPhone・Watchを入れ替え済み**（Mac: `make install-app`、iPhone・Watch: `.claude/skills/device/scripts/install.sh`。iPhoneは`make project`で`Apps/Notetake.xcodeproj`を作り直してからでないと、新しいfileが入らずbuildが落ちる）。現在のinstall: Mac・Watchは`d9bf139`相当、iPhoneは`7b5597f`
- **次**: userの日頃の利用から問い合わせを受けて、電池・中断（通話・Siri・AirPods・アラーム）・2時間・8時間の連続を確かめる。M-unitはissue #23。T-tune（小片の長さの計測）は実機計測のため未着手

## 状態（2026-10-18 朝、以前）— Watchの入力レベル表示と継続収録: phase 1a実装 + G1合格。残りを並行実行する計画を作成中（未レビュー）

- **branch** `watch-1a-obs-outbox-color`（origin に push 済み、`main` へは**未merge**。PR・mergeはuserが切り出すまでしない。userは「残りは優先順位なし、全部とっととやる。並行でできるか」と指示済み）
- **構想**: Apple Watchで会話を常時収録し、iPhoneで文字起こしする。user決定: `HKWorkoutSession`は使わない、個人開発署名、`signal-layer`（ヘルスケア）は破棄済み（PR #20 close）。Watchでも常用したい意向。**表示の新方針**: iPhoneを主（Watchの小片ごとの音量・文字起こし・最終受信・電池・止まった理由）、Watchは最小（色の点と1行と触覚。目立たない）、MacにもWatch行（M-row）
- **設計書・plan（`docs/superpowers/`はgit管理外）**: 設計書 `docs/superpowers/specs/2026-10-18-watch-continuous-recording-design.md`（§0にuserへの確認論点と既定案。userは既定案で進めてよいと了承）、phase 1a plan `docs/superpowers/plans/2026-10-18-watch-1a-obs-outbox-color.md`、SDD ledger `.superpowers/sdd/2026-10-18-watch-1a-obs-outbox-color/progress.md`（git管理外）。調査と敵対的レビューは`/private/tmp/claude-501/.../scratchpad/watch-*.md`（消えうる。要点は設計書に反映済み）
- **並行実行計画（完成・未レビュー。2026-10-18）**: `docs/superpowers/plans/2026-10-18-watch-parallel.md`（共有インターフェースは設計書§9、G1の結果と新方針は設計書§8に追記済み）。各streamのplanは同dirの`2026-10-18-watch-{contracts,app,iphone,mac}.md`。worktreeには`docs/superpowers/`が無いので、planは元のcheckoutの絶対pathで読む
  - **0 watch-contracts（5 Task）**: Core/Watchの`WatchHaltReason`・`WatchObs`・`WatchChunk`・`WatchStatusSnapshot`、Indicator/`WatchStatusJudge`、Peer/`PeerMessage`、Control/`Messages`。mergeの後は凍結（ServeSession・AppModel・StatusAreaはコンパイルを通す行だけ一時的に触る）
  - **A watch-app（7 Task）**: `Apps/NotetakeWatch/**`（WatchRecorder.swift含む）、Core/Watchの`WatchRecordingReducer`・`ChunkTelemetry`・`ChunkLevelSummary`と新規4つ、project.ymlのNotetakeWatchのblock
  - **B watch-iphone（調査のTask 0 + 9 Task）**: `Apps/NotetakeMobile/**`（WatchRelay・MobileModel・StatusArea含む）、`Apps/Shared/**`、Core/Watch/`WatchChunkSequencer`・Peer/`Outbox`と新規6つ、NotetakeMobileのblock。**Task 0（P-relayの方式の調査: iPhoneが背面でWatchの小片を処理する方法）はcontractsを待たず今すぐ走らせられる**。結論が「Macで文字起こし」なら、contractsを追加してからBのTask 7とCのTask 7を組で入れる
  - **C watch-mac（6 Task + 条件付き1）**: `Apps/Notetake/**`（AppModel・StatusArea）、`Sources/notetaked/**`、Core/Session/**・Model/Record・Peer/`SessionMatcher`と新規2つ、Notetakeのblock（M-unit: Macが収録していない時間の発話の収録への取り込みを含む）
  - **所有**: HANDOFF・docs・Makefile・.claudeはcontrollerだけ。**merge順**: contractsを最初に → A・B・Cは独立、推奨はC→A→B（旧Macはwatch_statusを1通ごとにログへ出すため、Macを先に）。**install**はuserが収録していない時だけ、iPhoneはWatchと同じか新しい版、Macはiphoneより先か同時
  - **次**: このplan群を敵対的レビュー（Opus）にかけて直してから、worktreeを切って並行実装（Sonnet実装・Haiku`make verify`・Sonnet review）。`make verify`は同時に走らせるとメモリ不足になりうる（issue #9）ので、直列化の方法をレビューで確認する
- **phase 1aの実装（`make verify`通過、Opusの最終reviewと修正後のreview済み）**: `Outbox`のseq復元（ack済みとの最大。cursorを書けてからackを進める）と`compactIfDrained`（未ackが0件かつcursorを読み直してlastAppendedSeq以上の時だけ、初回は退避コピー）/ iPhoneのack後compact / 赤黄の色を`Apps/Shared`へ / Watchの記録（`WatchObsRecord`、`WatchRecordingReducer`（深さ>0の間はstaleとしない）、`ChunkLevelSummary`/`ChunkTelemetry`、`WatchObsLog`をWatch内ファイルへ追記し15小片ごとに`transferFile`）/ Watch録音の状態遷移（中断・経路変更・書き込み失敗・scenePhaseで「止まりました」、自動再開なし、前面で途絶えれば5秒で赤、構成変更は`engine.isRunning`なら止めない）/ iPhoneは`Documents/watch-obs`へ保存 / G1用: Watchの`UIBackgroundModes: [audio]`と`.playAndRecord`（commit `0581476`）/ `FinalizeQueue`の進捗順序を決定的にする修正（既存の不安定さ）
- **実機確認（2026-10-18）**: S0 install: iPhoneとWatchへbuildして`devicectl`で入れた（Watchは`generic/platform=watchOS`でbuild→`devicectl device install app --device 4583DD30-701C-5787-8BAC-600F4F495DEA`。この識別子はCoreDeviceのidentifierで、`install.sh`のままで正しい）。**G1合格**: 手首を下げ・ロックのまま約60分（07:59:46〜08:59:28）、小片180個（index 0〜179）・欠番0・無音(-120)0・中断/構成変更/書き込み失敗0・転送失敗0・待ち行列の深さ最大6、背面約57分。obs記録（約37KB/5分）はiPhoneの`Documents/watch-obs`に届き、`devicectl device copy from --domain-type appDataContainer --domain-identifier io.github.bash0c7.notetake.ios --source Documents/watch-obs`で取り出せた。**段階A（中断なし2時間）はまだ**（1時間で止めた）。**S3の結果**: iPhoneアプリは背面だとWatchの小片を処理しない（`Inbox/com.apple.watchconnectivity`に毎分3個ずつ溜まり、前面にすると処理される）。obsも同じ時にしか届かない
- **⚠ 版を揃えること**: 旧版のiPhoneは`kind: obs`のファイルを小片として読んで削除し、Watchは転送成功として自分の側も消すため、記録が全部失われる。iPhoneはこのbranch以降の版にしておく（現在はiPhone・Watchとも入れてある）
- **実機で未検証**: 実際のoutboxで初回compactが走った後の退避コピー・次のseq・Macの受信 / 中断（通話・Siri・AirPods・アラーム）・経路変更・mediaServicesResetの実機の挙動 / 電池の推移（小片のmetadataの電池はiPhone受信後に消えるため、記録に載っていない） / **Watch由来の発話がMacの`orphans.jsonl`に届くか**（G1の録音後、iPhoneを前面にして処理させたが、確認時点で0件。文字起こしに時間がかかっている可能性。要再確認） / `activate`前の`transferFile` / AODでの表示 / 実負荷でのFinalizeQueueの進捗表示 / 2時間以上・8時間の連続（段階B）
- **次の手順**: ①並行実行計画の完成を待ち、敵対的レビュー（Opus）にかける ②ストリームごとにworktreeを切り、Sonnet実装・Haiku`make verify`・Sonnet reviewを並行で回す（`make verify`は同時に走らせるとメモリ不足になりうる。issue #9。worktreeごとに直列化するなど計画に従う） ③iPhone・Watchへのinstallは、userのMac・iPhoneの収録の合間に、userの了承を得てから ④userの装着が要る試験（段階A 2時間・中断試験・電池）はuserの都合で ⑤Watch由来の発話の到達を再確認
- **deferredのminor**: `FinalizeQueueTests`は修正前に2回不安定だった（原因は修正済み）/ `PeerClient`の再接続時の送信順で、Macのcursorが古いsegを捨てる既存の欠落 / 記録の深さは受信時のみ計測（詰まると飛ぶ）、`lagMS`は推定値（detailに`est`）/ obsの`transferFinished`/`transferFailed`にsession・indexが無い / metadata復元に失敗した`.jsonl`がdiskに残る / 通知購読の解除なし / `mediaServicesReset`後も同じengineを使い回す / 停止後にdrain中のbufferの書き込み失敗は記録されない

## 状態（2026-10-18）— 常時インジケーターは`main`へ merge 済み、実機確認も済み（最優先で読む）

- **merge 済み**: PR #21で`main`へ merge（merge commit `cf030ef`）。`live-indicator`・`builtin-default-input`・`fix-ios-pending-count`はローカルもoriginも削除済み。残るbranchは`signal-layer`（別の作業の下書きPR #20。Watchの常時録音の構想の1段目で、心拍・HRVと地点の集計。このインジケーターとは無関係）
- **目的**: 「ちゃんと音を拾っているか」を、異常の時だけでなく**常に**ライブパネル（Mac）とiPhoneアプリで見えるようにする（2026-10-17にmic・systemが約10分、完全な無音のまま気づけなかった事故が発端）。メニューバーは user が隠しているので使わない
- **設計と計画（`docs/superpowers/`は`~/.config/git/ignore`でgit管理外。消えないよう注意）**: spec `docs/superpowers/specs/2026-10-17-live-indicator-design.md`、plan `docs/superpowers/plans/2026-10-17-live-indicator-1-core.md` / `-2-mac.md` / `-3-ios.md`。SDDのledgerは`.superpowers/sdd/<plan名>/progress.md`（git管理外。deferredのminorと rulingがここにある）
- **進み具合**（実装は`superpowers:subagent-driven-development`、Sonnetが実装、Haikuが`make verify`、Sonnetがtask review、全体reviewはcontroller。各taskは`make verify`通過とreview承認の後にcontrollerがcommit）
  - plan 1（`NotetakeCore`の共有部分）: **完了**。`LevelHistory`・`LevelScale`・`IndicatorJudge`（赤・黄・正常の判定）・`Event.peerSeg`
  - plan 2（Mac）: Task 1〜7 **完了**（マイク取り込みのfile分割 / 共有の`LevelGraph` / 収録中の音量リーダー（生音声ファイルの末尾を読む） / 停止中のmicモニター（パネルが開いている間だけ） / `peerSeg`の送受信 / 蓋の状態と判定の入力 / 画面下部の`StatusArea`と、`>>`に畳まれない操作の行）。実機確認は下の「実機で確認済み」のとおり
  - plan 3（iPhone）: Task 1〜3 **完了**（`Recorder`の音量通知 / `MobileModel`の履歴と判定 / iPhoneの`StatusArea`）。実機確認は下のとおり
  - 全体reviewは**完了**（Opus）。出荷前に直すべき指摘（蓋閉じ+内蔵micの赤、開始直後の黄、欠測の古さと3秒の継続、iPhoneの準備中の停止、接続断の文言、iPhone由来の発話をMacのmic判定から除く）を直し、`make verify`（380件）とreviewを通した（commit 32fc63e）
- **インストール状態（2026-10-18）**: `/Applications`のNotetake.appと、iPhone 16eのアプリは、このインジケーター入りの版（`main`の`cf030ef`の内容と同じ）。user の収録中は、`make install-app`・iPhoneへのinstall・入力音量の変更・アプリとdaemonの停止をしない（収録の持続が最優先）
- **実機で確認済み（2026-10-18、`make install-app`とiPhone installの後）**: Macの停止中のmicモニター（パネルが開いている間、グラフと値が動く）/ 収録中のmicとsystemの音量グラフ（`say`でsystemが動く）/ ゼロ音声（macOSの入力音量を0にするとちょうど`-120.0 dBFS`になり、赤の「音声がゼロです」が出て、音量を戻すと回復する）/ パネルの赤い閉じるボタンでマイクの点が消える（Cmd+Wではウィンドウが閉じない）/ 操作の行が`>>`に畳まれない / Macのiphone行（「最終受信N秒前」「今の収録に入りました」）/ iPhoneの音量グラフと未送信件数が出る。**直した点**: 何も再生していないsystem音声の-120が赤になる誤報（systemは`zeroSilenceIsAnomaly: false`）
- **蓋を閉じた収録（2026-10-18 00:29〜00:30、約1分半、実機で確認済み）**: 内蔵micは取り込みが`recording`のまま、ちょうど`-120.0 dBFS`のゼロ音声になった（機器は一覧に残る。レビューが懸念した通り）。蓋を開けると自然に`-40 dBFS`台へ戻った。systemは元々何も再生していない`-120.0`。iPhoneの発話は蓋を閉じている間も届き続け、今の収録に入った。iPhoneの停止後は、グラフが「取り込み中ではありません」になり「未送信」が0件に戻った
- **蓋を閉じたままのsystem音声（2026-10-18 00:35〜00:38、約2分40秒、実機で確認済み）**: `say`を15秒おきに流すと、蓋を閉じていてもsystemの音量が`-21 dBFS`台に上がり、「蓋を閉じたままのシステム音声の確認です。」が`system`として文字になった（`ScreenCaptureKit`は蓋を閉じても取れる）。内蔵micは同じく`-120.0`、蓋を開けて約10秒で復帰、iPhoneの発話は届き続けた。運用の結論: 蓋を閉じる収録はiPhoneで声を録り、Mac本体の収録も続ける（system音声と、iPhoneが切れた時の保険）
- **iPhoneの開始・停止の二重start修正（`MobileModel`の`lifecycleTask`と`Recorder.isStarting`、2026-10-18）**: `make verify`通過。iPhoneで「開始→すぐ停止→すぐ開始」を繰り返した後の通常収録は、文字起こしとMacへの送信が動いた（Mac側の受信で確認）。マイクの点が消えることとエラー表示が出ないことは、userの目視（直感通り）で、私は観測していない。見送った他のminor 8件はOpusで要否を検証し、「起きにくいか表示だけの誤り」として直さないと判断した
- **実機で確かめていないもの**: 蓋を閉じている最中のライブパネルの文言（閉じている間は画面を見られず観測不可能なので対象外。蓋の情報表示になり赤にならない判定は単体テストで固定済み）/ 最小化でのマイクの点 / 欠測の赤（daemonの取り込みが止まる状況）。systemの無音は赤い文言は出ないが、グラフには実測の無音の赤い線が出る
- **deferredのminor（実機で見て直す候補）**: 停止中のモニターは「使える入力なし」の後、蓋を開けても開き直さない / `lastPeerSeg`の「今の収録に入りました」が区切り・停止の後も残る / iPhoneで準備中に停止してすぐ再開すると`recorder.start`が二重になりうる / 停止中のモニターは、起動に失敗すると同じ機器では再試行しない / 収録の開始が10秒を超えると`isStartPending`の安全網が切れてモニターとdaemonが競合しうる / `RecordingLevelReader`は縮んだ・作り直されたファイルに追従しない / `StatusArea`の判定文言が480ptで切れうる、`polishNote`に`lineLimit`無し / iPhoneの`Recorder`の間引きが`Date`（単調でない）。`AppModel`の蓋閉じ判定（内蔵mic）は近似で、単体では固定されていない
- **私が決めたこと（確認してほしい）**: worktreeを作らず同じcheckoutでbranchを切った / subagentはcommitせずcontrollerが確認後にcommitした（AGENTS.mdの指定） / 設計の細部（しきい値: ゼロ音声3秒、開始の猶予5秒、文字が出ない30秒、音ありは`-50 dBFS`より上、daemon無応答15秒）は初期値で実機で調整する / iPhoneの停止中モニターは作らない（iPhoneは取り込み中だけ表示）/ 停止中のmicモニターは「パネルが開いている間だけ」マイクを開く（userはこの案に了承済み）
- **この作業で分かった落とし穴**: reviewerが「コンパイルは通る」と判断しても、`make verify`で落ちたことが3回あった（`#Preview`の型検査の内部エラー、`@MainActor`クラスのstaticを非隔離から参照、`@Sendable`クロージャが生ポインタを捕まえる）。**コンパイルの真偽は`make verify`だけが決める**。zshでは`log`が組み込みと衝突するので`/usr/bin/log`を使う。前面の`sleep`は使えない
- **次の手順**: 急ぎのものは無い。上の「deferredのminor」は、使っていて困ったら直す（Opusで要否を検証済みで、直すと判定したiPhoneの二重startは修正済み）。「実機で確かめていないもの」は、機会があれば確かめる

## 状態（2026-10-06）

- **branch** `batch-finalize-redesign`。mainより24 commit先、未push。spec `docs/superpowers/specs/2026-10-03-batch-finalize-redesign-design.md`
- **段階1（取り込みと生音声）**: 実装済み。`daemon-realtest`の`cli-cycle.sh`で全項目PASS（実機）。`/Applications/Notetake.app`は段階2の版（`make install-app`、`47aa5ef`相当）に置き換え済み。userが使って「やれてそう」と言った段階で、不具合の報告は無い
- **段階2（確定処理）**: Task 1〜7が実装済みで、`make verify`は`47aa5ef`で通過。Task 8（README、HANDOFF、skill）が未
  - 実機で確かめた: serveの起動時の復旧が、tmpの生音声（`say -o`で作った22秒、音を出さない）を、子process経由で最後まで確定した。`running`から`finalized`まで約0.43秒。`silent-finalize.py`で再現できる
  - 直した不具合: serveのstdinの読み取りが、子のstderrの行と終了を止め、確定が124秒遅れた。`FileHandle.bytes`は読み取りを共有のキューで行う。入力ごとに専用threadで読む`LineStream`へ替えた（再現テストは`FinalizeProcessTests`）
  - 実機で未確認（私は見ていない。userは使用中）: 停止から確定までの通し、appの「収録の話者」window、確定の失敗と再試行の表示
  - 単体テストだけで見ている: 再試行、起動時の復旧、改名、話者をまとめる、確定し直し、話者の突き合わせ
  - 話者分離: 合成音声2人（Kyoko / Otoya）の発話が、どちらも「話者1」になった。原因は未調査。人の声の分離の検証は行わない（userの判断）。人数が合わなければ`--speakers N`で確定し直す
- **次の手順**: ①Task 8 ②使い捨てのbuildでappの画面を確認する（`/Applications`は触らない） ③userの使用で出たfeedbackに対応する（人の声での話者分離の検証は、userが不要と決めた）
- **検証の方法**: 音を出す実機テストは行わない（イヤホンへ流れ続けるため）。確定は`.claude/skills/daemon-realtest/scripts/silent-finalize.py`で生音声を作り、serveで確定させる。serveのeventは各行に`t`（epochミリ秒）を持つので、段階ごとの所要時間はログから読める。
- **環境**: 開発機はApple M4 Pro（48GB、macOS 27.0.1）。`make daemon`の署名が終わる前にbinaryを起動すると、amfidが署名を無効と判定し、Gatekeeperがbinaryをゴミ箱へ移して通知を出す。起動はビルドの完了後に行う。前面の`sleep`はClaude Codeで使えないため、待ちを含む確認はscriptを`run_in_background`で走らせ、終了の知らせを待つ
- **mainに残る不具合（branchの段階1で直した。mainへはまだ入れていない）**: micの音声が途切れた後の発話時刻のずれ、ディスプレイ消灯でsystem音声が再開しない、`SpeakerRegistry`の割り当て表が収録をまたぐ、appが落ちた後にcapture-daemonが残り同じ生音声へ追記して壊す
- **マイクの取り込み（AUHALへ統一）**: 既定の入力でも`AVAudioEngine`を使わず、入力だけのAUHALで取り込む。`AVAudioEngine`は出力機器と組になるため、既定の入力が出力（AirPods）と違うと、startが`-10868`で失敗するか、startが成功しても音声が届かなかった（probeで確認）。既定の入力・機器の一覧・今の機器のサンプルレートが変わった時、開始に失敗した時、音声が5秒届かない時（`CaptureStall`）に作り直す
  - 実機で確かめた（音なし）: 収録中に既定の入力をAirPodsとMacBookの間で3往復して、毎回`recording`のまま追従し、43.8秒の収録に43.8秒分の音声が録れた。固定した機器は既定の入力が変わっても動かない。固定が無ければ`fell_back_from_pinned`で既定へ追従する
  - 未確認: 3時間の収録（`144154`）が14:56に止まった引き金は再現できていない。途絶の見張りは、判定の単体テストだけで、実機では動かしていない。固定した機器の物理的な切断（`blueutil`）は、この変更の後に確かめていない
- **入力機器の方針（内蔵マイクを既定にし、iPhone連携のマイクを自動で選ばない）**（2026-10-17、branch `builtin-default-input`）: appは常に`--input-device`を渡す（保存値が無ければ`BuiltInMicrophoneDevice`）。接続種別（`kAudioDevicePropertyTransportType`）がContinuity Capture（`ccwd`、`ccwl`）の機器は、パネルの選択肢に出さず、固定が使えない時や固定なしの取り込み先からも除く。使える機器が無い時は`retrying`で理由を出す。前の版で保存したiPhone連携の固定値は、起動時に内蔵へ戻す。OSの既定への追随はやめた（AirPodsはパネルで選んだ時だけ使う）。plan: `docs/superpowers/plans/2026-10-17-builtin-default-input.md`（git管理外）
  - `make verify`通過（警告なし、swift-testing 294件）
  - 実機で確かめた: `make install-app`の後、serveに`--input-device BuiltInMicrophoneDevice`が付き、内蔵固定の経路で実音声（約-29〜-37 dBFS）が入る。収録中にOSの既定をiPhone 16eのマイクへ替えても、segの`input.name`は`MacBook Proのマイク`のまま、`mic.meta.jsonl`の`device`行は増えず、音声は続いた（確認後に内蔵へ戻した）。アプリと同じ手順の再現で、iPhone 13 Pro / 16eのマイクとも`ccwd`と引け、選択肢から除かれる
  - 未検証: `ccwl`（無線）の値、蓋を閉じて内蔵が使えない時の挙動、AirPodsを選んだ後の切断（`inputReset`で内蔵へ戻る流れ）、パネルのドロップダウンを開いての目視（閉じた状態で`MacBook Proのマイク`の表示だけ確認）、Pickerのtagが選択肢に無い場面（未接続の固定先など）
- **2026-10-17のマイク無音（原因は未確定）**: 14:47以降の収録で、micもsystemも`-120.0 dBFS`（完全な無音）になり、録音中の表示のまま文字起こしが出なかった。アプリの再起動とdaemonの作り直しでは直らず、`make install-app`の再ビルドで直った。直前の版は`codesign -dvv`で`Authority=(unavailable)`、再ビルド後は`Authority=Apple Development`で検証済み。署名の状態が悪かったことが引き金かどうかは確かめていない。取り込みの失敗が利用者へ伝わらない穴（録音中の表示のまま無音）は残っている。次: 無音の検知とパネルの音量グラフ・状態行（設計は未着手）、iPhoneアプリの「未送信1件」が居座る表示の不具合（`PeerClient`が`.ack`を処理した後に`refreshPendingCount`を呼ばない。起動し直すと0件になることを確認済み）
- **未確認（段階1）**: appでの確認（メニューの取り込みの状態、app経由のserve引き継ぎ）、ディスプレイ消灯中のsystem音声（userの判断で行っていない）、固定した入力機器が外れた時
- **使われなくなった状態ファイル**: `~/Library/Application Support/Notetake/state/`の`capture-command.json`、`capture-event.json`、`capture.heartbeat`、`current-session.json`と、`.tmp-`を含む一時ファイルは、どのprocessも読まない。手で消してよい

## 状態（2026-09-28）

- **system audio captureをCoreAudio Process TapからScreenCaptureKitへ置き換え済み・実機で音質改善を確認**。macOS 27で`AudioHardwareCreateProcessTap`+aggregate device経由の収録が明確に劣化した音質（モゴモゴ・プチプチ）になっていたが、QuickTime Player「システム音声を収録」（内部的にScreenCaptureKit）は同じ機材・同時刻で問題なく収録できることをA/Bテストで確認し、`SystemAudioCapture`（`Sources/notetaked/Audio/SystemAudioCapture.swift`）を`SCStream`+`SCStreamConfiguration.capturesAudio`ベースの実装へ全面書き換えた。新たにScreen Recording TCC許可が必要（初回起動時にシステムのプロンプトが出る）。`AudioCapture`protocolの`start`を`async throws`化（呼び出し元は`MicCapture`/`RawAudioReaderCapture`/`CaptureSessionRunner`/`CaptureStream`/`CaptureCommand`）。`make verify`通過後、実機で許可→収録→`system.raw`をafplayで再生してuserが「ばっちりクリアー」と確認済み
  - **未検証・次にやること**: 長時間収録での安定性（メモリ・CPU、映像を使わない最小構成`width/height=2`のScreenCaptureKitストリームが数時間持つか）、ディスプレイスリープ/ロック中の挙動、複数ディスプレイ環境での`SCShareableContent.current.displays.first`の妥当性
  - **systemソースのリアルタイム話者分離は再度有効化済み（同日、実機確認済み）**。ScreenCaptureKit移行前は「macOS 27のバックグラウンドNeural Engineアクセス制限で無音の少ない連続音声だとfinalが実質出なくなる」ためsystemソースのみdiarizerを無効化していたが、ScreenCaptureKit移行後の実機収録（約6分、話者3人分の会話）でfinalが途切れずseq 1〜20台まで継続し、g1/g2/g3の話者切り替えも自然に検出されることを確認したため、`ServeSession.swift`の無効化コードをrevertして戻した。真因はNeural Engine制限ではなく、Process Tap由来の劣化音声（無音の少ない連続音声＋ノイズ）だった可能性が高い。後追い（idle時）の話者分離再処理の要望は、リアルタイム分離が復活したため現時点では不要と判断（再度問題が出れば要検討）

## 状態（2026-09-25）

- **PR #19はmainへrebase merge済み（2026-09-25、merge commit `a972781`）**。followup branchと専用worktreeは削除済み。`make verify`は207テスト・全targetコンパイル・警告ゼロで通過し、Mac appの置換起動、iPhone13 Pro/iPhone16eへのinstall・起動、QRペアリングを実機で確認した。
- **残るopen issueの扱い**: #8は自然な複数人収録で第二パスが実際に補正した証拠待ち。#4はQRペアリングで手入力を解消済みだが、iCloud等による自動識別の検討を継続。#2は絶対方位校正を保留し、方位を話者推定の補助特徴量として使う設計を別branchで扱う。Apple Watchは今回の開発ツールで検出されず、再検証待ち。

- **M0〜M2完了、`main`にmerge済み**（`fa3bc8d`）。Mac単体の製品として動く（メニューバーapp + daemon、mic + system音声のリアルタイム文字起こし、`<prefix>.live.txt / .timed.jsonl / .final.md`、ライブパネル）
- **`main`にmerge済み（2026-09-14、fast-forward、PR #1）**。区切る + M3〜M6 + 段階L + 検証是正: 「区切る」機能 + M3〜M6を実装済み。Macで`swift build` / `make app`が通り、Notetake.app（新daemon同梱）が起動・userが動作OKを確認済み**（2026-09-13）。**`make verify`通過**（2026-09-13: `swift build`警告ゼロ / テスト164件 / mac app / iOS + watchOSコンパイル）。下記「Mac側で行う検証」のうちCLIで自動化できる分は合格（次々項）、人の操作が要る分は未実施
- **段階L（場所情報・対話整形）実装済み・`make verify`通過**（2026-09-13）。segの`input`/`direction`、`LocationLabel`、`DirectionEstimator`、iPhone `AVCaptureSession`+FOA、状態行/パネルの場所表示、polishの時刻無し対話出力。iPhoneの実機検証（`input.spatial`の値、方位、FOA変換のチャンネル順）は証明書再発行後。spec `docs/superpowers/specs/2026-09-13-spatial-location-polish-design.md`、plan `docs/superpowers/plans/2026-09-13-spatial-location-polish.md`。段階LのMac側検証で見つかった問題の全件・根本原因・是正はspec `docs/superpowers/specs/2026-09-13-stage-l-verification-remediation-design.md`、plan `docs/superpowers/plans/2026-09-13-stage-l-verification-remediation.md`。web側のledger（`.superpowers/sdd/2026-09-13-spatial-location-polish/`）はMacからは読めない。Mac側のledgerは`.superpowers/sdd/2026-09-13-stage-l-verification-remediation/progress.md`（git管理外）
- **Mac側CLI検証の結果（2026-09-13、`say`とsystem音声で自動実行）**: 段階1-1（rotateで2 prefix、status 4件、`rotated`ログ）合格。段階2-1〜2-3前半（`diarizer ready`、segに`speaker`（`g1`/`g2`が交互）、`<prefix>.speakers.json`、final.mdに`**g1**`/`**g2**`）合格。段階3-1（`polish: chunk 1/1`、`<prefix>.polished.md`）合格。段階4-1（`dns-sd -B _notetake._tcp`に`ゆふのMacBook Air M3`、ペアリングコードは設定Windowの値）合格。段階6-1のうち状態行（`input_name: "MacBook Airのマイク"`, `input_spatial: false`）とsystem segの`input`、final.mdの`（system）`は合格。段階6-3（`# 2026-09-13 リモート` / `# 2026-09-13 g1、g2`、時刻無し）合格
- **実機の環境（2026-09-13）**: Apple Development証明書は**再発行済み**（`security find-identity -v -p codesigning`で有効なidentity `A3F23595F28DC4E18B5063DF519E424A44778AB4`。失効した3本もkeychainに残っている）。iPhone 16e（`FE7B47C9-2CF0-5509-A52C-1C0D806CC085`、有線）へは`xcodebuild -scheme NotetakeMobile -destination 'id=<udid>' -allowProvisioningUpdates build` → `xcrun devicectl device install app --device <udid> .build/DerivedData/Build/Products/Debug-iphoneos/NotetakeMobile.app` → `xcrun devicectl device process launch --device <udid> io.github.bash0c7.notetake.ios`。無料developer profileは1端末3 appまで（Torchを削除して空けた。残りはStackchan / PicoRubyRunner）。段階6-1のmic segはuserの発話で合格（スピーカー経由の`say`は内蔵マイクで−60dBFSにしかならず認識されない）。iPhone 13 Proは対象外（user決定）
- **iPhone実機の結果（2026-09-13、iPhone 16e、Torchを削除して空きを作りインストール）**: 段階4-1〜4-4合格（Bonjour発見 → TLS PSK接続 → `hello`で`"t":"device"`（`offset_ms` 9）→ iPhone segがMacの`timed.jsonl`に入りfinal.mdで`**私**（iPhone 12時）:`）。段階6-4: **iPhone 16eは`input.spatial: true`**、FOA bufferは`4 ch, 48000 Hz, Float32, interleaved`。当初は`foaBuffer(from:)`の変換先formatが作れず（3ch以上はlayout必須）音声が届かなかったが、`foaChannels(from:)`で直接W / Y / Xを取り出す形に直して解決（是正spec項目9）。方位は平置きで話者位置を変えても0°付近に固まる → **軸の対応の校正はissue #2**（https://github.com/bash0C7/notetaked/issues/2、優先度低）。接続確認の手順: Mac側は`netstat -anv | grep <port>`（`lsof -p`はIPv6リンクローカルの接続を出さない）、iPhone側は`xcrun devicectl device process launch --console --terminate-existing --device <id> io.github.bash0c7.notetake.ios`でstderrの`peer client:` / `recorder:`行を読む
- **実機・UI検証の結果（2026-09-13夜、Macの操作はSystem Eventsで自動化: `osascript`でメニューバー項目・設定Windowの欄・パネルの話者ボタンを操作し`screencapture`で画面確認）**: 段階1-2（区切った瞬間にパネルが空になり状態行のprefixが変わる、2組のfinal.md）/ 1-3（0.05→「次の区切り」表示→23:14:19と23:17:22に自動区切り→0で表示が消える→24で復帰。欄への入力はAXの`focused`+`value`+Enterで通る。`click`+`keystroke`では入らない）/ 1-4（名前欄にfocusしたまま閉じても値が残りdaemonが新`--owner`で再起動）/ 2-3前半（パネルで`g1`→`Kyoko`、以後の行と大域`speakers.json`に反映）/ 3-2（メニュー「直前の収録を整形」→「整形完了: …polished.md」）/ 4-5（機内モード中のiPhone segが再接続後に`appended peer seg to <prefix>, final.md regenerated`で追記され、Macマイクの同じ発話と1行に統合。orphans無し）/ 4-6（iPhone再起動→再接続で`appended`は増えずcursorは6のまま。ack済みsegの強制再送は起きないため「再接続で二重化しない」の確認に留まる）/ 6-2（AirPods Pro 3を既定入力にして区切る→segの`input.name`が`ゆふAirPods Pro 3`、行が`（AirPods）`。外すと既定入力は内蔵マイクへ自動で戻り、次の区切りから`MacBook Airのマイク`）合格。2-4の参考値: 分離ありの遅延（`received_at`−`end`）は5〜16秒。2-5はスピーカー経由の`say`ではmicの認識が安定せず判定不能
- **不合格・クラッシュ（2026-09-13夜）→ 修正済み・実機で再確認済み（2026-09-14、plan `docs/superpowers/plans/2026-09-13-device-verification-fixes.md`、`make verify`通過168テスト）**: (a)は`ProfileNameAnnouncer`（global idのcapture初出時にprofile名を`SpeakerNameRecord`として流す。`rename_speaker`は`markAnnounced`で二重化を防ぐ）→ app再起動後の`say Kyoko`が`**Kyoko**（system）`。(b)はtap closureに`@Sendable`明示→Watchで録音・20秒小片→iPhone `WatchRelay`→Macに`platform: watchos / source: watch`のsegが届き、final.mdで`**私**（Watch）:`としてMacマイクと統合（停止後到着分は`appended peer seg`で追記）。(c)は`Diag.log`→console切断後にMac appを再起動（peer切断・再接続）してもiPhone appは生存。以下は当時の分析: (a) 段階2-3後半: app再起動後、同じ声は`SpeakerRegistry`で`Kyoko`と一致する（cos 0.93、`<prefix>.speakers.json`にも`name`が入る）のに行は`**g1**`。`ServeSession.handleFinal`が`registry.name(for:)`を引かず、表示名を決める`Reconciler.speakerNames`は`rename_speaker`でしか埋まらない（`startCapture`ごとに新規）。案: global id初出時にregistryに名前があれば`renameSpeaker`と同じ経路（`SpeakerNameRecord`追記→`reconciler.apply(.speakerName)`、大域保存無し）を通す (b) Watch app: 「開始」直後にクラッシュ（`NotetakeWatch-2026-09-13-233416.ips`、`EXC_BREAKPOINT`、audio threadの`RealtimeMessenger.mServiceQueue`、`closure #1 in WatchRecorder.start()`）。`AVAudioNodeTapBlock`は`@Sendable`でないため`@MainActor`クラス内のclosureがMainActor隔離と推論され、real-time threadからの呼び出しでexecutor検査に落ちる。案: `installTap`のclosureを`{ @Sendable buffer, _ in … }`と明示 (c) iPhone app: devicectlのconsoleが切れた後の`PeerClient.state.didSet`で`FileHandle.standardError.write`が`NSFileHandle`例外→`SIGABRT`（`NotetakeMobile-2026-09-13-233335.ips`）。35e3fa4で入れた診断出力（Recorder 10 / PeerClient 3 / WatchRelay 4箇所）が原因。案: `Diag.log(_:)`（`os.Logger`+`fputs(stderr)`、初回に`signal(SIGPIPE, SIG_IGN)`）へ置換。crash logの取り方: `xcrun devicectl device copy from --device <iPhone> --domain-type systemCrashLogs --source . --destination <dir>`（Watchのcrash logもiPhoneの`ProxiedDevice-*/`配下に同期される。Watchへの直接トンネルは`--console`も`copy`もタイムアウトしやすい）
- **気づき**: issue #7 / #8 / #3に転記済み
- **人の操作が要る残り**: なし（2-4・2-5はuser判断事項として残るが検証は完了扱い）
- **実機検証はuser宣言で完了（2026-09-14）。後回しの要望と気づきはissue化済み（優先順位は未定、userの指示で今は付けない）**: #3 ライブパネルのtoolbar overflow（ハンバーガー位置） / #4 ペアリングコード廃止・iCloud識別 / #5 Macセッション開始とiPhone取り込み開始の概念整理 / #6 場所ラベルは`level_dbfs`最大のsegの機器（決定済み） / #7 daemon再起動後のiPhone「接続」表示とCLOSE_WAIT / #8 分離結果の無い短い発話が所有者名に割れる / #2 方位の軸校正 / #10 `make verify`がxcodebuildのスキームレベル失敗（watchOSランタイム未導入など）を検出せず`verify: OK`を出す（別セッションからの報告、未再現） / #11 iPhone `PeerClient`が`.waiting`を無視しネットワーク変更後「接続中」のまま復帰しない。「接続中」がconnecting / connectedのどちらか読めない表示も併せて直す / #12 ツール名は`notetaked`、読みは「のたてけでぃー」（語源: notetake = 速記 + daemon）をREADMEに記載
- **issue #13 / #14 / #10 / #11 実装済み・未検証（2026-09-16、Claude Code on the web、Linux）**: このセッションはSwiftツールチェーンが無く`make verify`・実機確認ができないため、コード変更のみでMac側の検証が未実施。plan: `docs/superpowers/plans/2026-09-15-control-responsiveness-and-reliability-fixes.md`
  - #13: `CaptureStream.ingest`が`diarizer.feed`を直接awaitしていたのをchained `Task.detached`へ逃がし（`diarizerChain`）、`finishAfterFlush`でのchain完了待ち・`diarizer.flush()`それぞれに5秒の上限を設けた（`Sources/notetaked/Pipeline/CaptureStream.swift`）。stop/rotateが無期限にハングしなくなるが、issue本文の「24時間運用でのバックログ・メモリ推移」「データロス防止（プロセス分離等）」は未対応のままissueに残す。`stopCapture()`がstreams（mic/system）を順に`stop()`しているため、両方が同時にbacklogを抱えていると最悪合計約20秒待つ（並列化は未対応）。→ 24時間規模のバックログ計測はissue #9で確認した約6.5時間の安定運転で十分とし対応不要と判断（2026-09-17、user決定）。データロス防止（プロセス分離）はissue #15として切り出し済み
  - #14: `MicCapture`が`AVAudioEngineConfigurationChangeNotification`を購読しtapを張り直す（`Sources/notetaked/Audio/MicCapture.swift`）。`ServeSession.startCapture`のconsumer Taskがmicの`input`を毎回`InputDeviceProbe.current()`で取り直すよう変更（`Sources/notetaked/Pipeline/ServeSession.swift`）。issue本文の項目1（自動追随）のみ対応。項目2（明示的デバイス選択）・項目3（入力レベルのリアルタイム表示）は未対応のままissueに残す
  - #10: `Makefile`の`verify`ターゲットの各ステップに`; test ${PIPESTATUS[0]} -eq 0`を追加。ただしsubagentの自己レビューで、`.SHELLFLAGS := -eo pipefail -c`が効いていればこのチェックは元々冗長（pipefailだけで同じ行が失敗する）と判明。issue本文の症状（`make verify`のshell exit code自体が0だった）はxcodebuild自身が「error:」を出しつつ真にexit 0を返した可能性が高く、PIPESTATUSチェックだけでは再現しても検出できない。そのため`app`/`ios`両ステップのログに`^xcodebuild: error:`（issue本文のエラー文と同じprefix）が無いことを見る`XCODEBUILD_ERROR`grepを追加した（`! grep -E $(XCODEBUILD_ERROR) ...`）。再現（watchOS Simulatorランタイム未導入等）はこのセッションでは実施できず、ロジックレビューのみ
  - #11: `PeerClient`が`.waiting`を3回連続観測したら`.failed`と同様`handleDisconnect`を呼ぶようにした（`Apps/NotetakeMobile/PeerClient.swift`）。`ContentView.peerStatusText`を「接続試行中: <名前>」「接続済み: <名前>」に変えconnecting/connectedを読み分けられるようにした
  - **Mac側実機検証の結果、#13/#10 close済み（2026-09-16）**: #13は`say -v Kyoko`/`say -v Otoya`で2話者音声を再生しdiarizerに負荷をかけた状態で「区切る」約1.5秒・「収録停止」約2.2秒で反映、ハング解消を確認。ただし本文後半の追記2件（24時間規模のバックログ計測、データロス防止のプロセス分離）は未対応のままissueに残さずclose時のコメントで明記。#10はwatchOS Simulatorランタイム未導入の状態で`xcodebuild`がexit 0のまま`xcodebuild: error:`を出す状況を再現し、追加した`XCODEBUILD_ERROR`grepが`make verify`を正しく非0で止めることを確認。#14（AirPods抜き差し）・#11（Wi-Fi切替）はこのMac側セッションにiPhone実機が物理接続されておらず未検証のまま持ち越し
  - **#13の残課題を仕分け（2026-09-17、user決定）**: 24時間規模のバックログ計測は不要（issue #9で確認した約6.5時間の連続運転が安定していたため）。データロス防止（音声取り込み/認識と制御コマンド処理のプロセス分離）は気になるとのことでissue化: https://github.com/bash0C7/notetaked/issues/15
- **issue #7 / #8 / #6 / #3 / #5 実装済み・未検証、#4は検討のみ（コード変更なし）（2026-09-16、Claude Code on the web、Linux）**: このセッションはSwiftツールチェーンが無く`make verify`・実機確認ができないため、コード変更のみでMac側の検証が未実施。plan: `docs/superpowers/plans/2026-09-16-remaining-issue-fixes.md`
  - #7: `PeerListener.handleDisconnect`が`connections`から外すだけで`NWConnection.cancel()`を呼んでいなかったのを修正し、相手がFINを送った後にCLOSE_WAITが残らないようにした（`Sources/notetaked/Peer/PeerListener.swift`）。`PeerClient`には受信監視watchdogを追加（`Apps/NotetakeMobile/PeerClient.swift`）: Macが接続中60秒毎に送り続けている既存pingを含め、何か受信するたびに`lastActivityAt`を更新し、150秒（ping間隔の2.5倍）無通信なら`.failed`同様`handleDisconnect`→再browsingする。issue本文はPeerClient発のping送信を提案しているが、Macの既存pingの受信監視で同じ目的を達成する形に変えた（往復メッセージを増やさない）
  - #8: `Reconciler`で分離結果が間に合わず`speaker`が付かないsegについて、同じ`device`の直前のutteranceの`speakerID`を、時間差5秒以内なら継承するようにした（`inheritedSpeakerID`、`Sources/NotetakeCore/Reconcile/Reconciler.swift`）。継承元が無い（そのdeviceの最初の発話）か5秒を超える間隔ではownerLabelにfallbackする現状のまま
  - #6: `Utterance`に場所ラベル専用の`locationInput`/`locationPlatform`/`locationSource`/`locationDirection`/`locationLevelDBFS`を追加し、統合したsegのうち`level_dbfs`が最大のものに更新するようにした（`merge`）。既存の`input`/`platform`/`source`/`direction`（本文の勝者・confidence基準のdirection）はそのまま。`LocationLabel.text(for:)`だけを新フィールド参照に変えた（`Sources/NotetakeCore/Model/Utterance.swift`、`Sources/NotetakeCore/Reconcile/Reconciler.swift`、`Sources/NotetakeCore/Render/LocationLabel.swift`）。`Utterance`のmemberwise init変更に伴い、`MessagesTests.swift`/`PolishChunkerTests.swift`/`TranscriptRendererTests.swift`の`Utterance(...)`呼び出し箇所も追随させた
  - #3: `LivePanelView`の操作ボタン（収録開始/収録停止/区切る/整形/常に前面/全文コピー）を`.toolbar`から本文上部の横スクロール可能な行へ移し、`.toolbar`にはステータス文言だけ残した（issue本文の案2）（`Apps/Notetake/LivePanelView.swift`）
  - #5: Mac側のボタン・状態文言を「セッション開始」「セッション終了」「セッション中」「セッション無し」に、iPhone側を「取り込み開始」「取り込み中（タップで終了）」・セクション見出し「取り込み」に変え、iPhone側に「Macでセッションを開始してから使う」旨の説明文を足した（`Apps/Notetake/LivePanelView.swift`、`Apps/NotetakeMobile/ContentView.swift`）。**残課題**: `Apps/Notetake/MenuContent.swift`（メニューバーメニュー）は同じ`appModel.startRecording()`/`stopRecording()`に対して依然「収録開始」「収録停止」のままで、ライブパネルの「セッション開始」と文言が食い違う。`.claude/skills/mac-app/SKILL.md`の`ntmenu.sh`自動操作がこの文字列に依存しているため、今回は変更を見送った（変更する場合はskillの文字列も合わせて直し、Mac側で自動操作が通るか確認すること）。Macの現在prefixをiPhoneへ伝えるプロトコル変更（iPhone側に「Macのセッション: <prefix>」と出す）はスコープ外のままissueに残す
  - #4: コード変更なし。ペアリングコード方式の代替はCloudKit案・`NSUbiquitousKeyValueStore`案を比較し、後者（既存のBonjour+TLS PSK経路は残し鍵配布だけをiCloud経由にする）を推奨として`docs/superpowers/specs/2026-09-16-icloud-pairing-design.md`にまとめた。iCloudアカウント・entitlement操作の実機検証が前提のため実装はしていない
  - **Mac側実機検証の結果、#3 close済み・#5はMac側のみ確認（2026-09-16）**: #3はwindow幅480pxまで狭めてボタン行が横スクロールで使え`.toolbar`にはステータス文言のみ残ることを確認。#5はMac側のボタン・状態文言（「セッション開始/終了」「セッション無し」等）は確認したがiPhone側（「取り込み開始/中」）はiPhone実機未接続のため未検証、issueはopenのまま。#7（daemon再起動後の自動再接続・CLOSE_WAIT）、#8（短い相槌の話者分裂）、#6（場所ラベルの機器切り替え）はいずれもiPhone/AirPods等の物理操作が要り、このMac側セッションでは未検証のまま持ち越し
  - **`make verify`で1件ビルド失敗→修正・反映済み（2026-09-16、Mac実機で発見、このLinuxセッションでdiffを受け取り適用）**: `ServeSession.swift`の三項演算子がクロージャを構築する式（`source == .system ? { .system } : { InputDeviceProbe.current() }`）でswift-frontendが内部エラー（`failed to produce diagnostic for expression`）を起こしたため、if/elseで同じ`@Sendable`クロージャを組み立てる形に書き換えて回避（挙動は変えていない）。Mac側セッションのローカルcommit（`aa927ee`）は未push・別containerのため、このLinuxセッションでは同内容を別commitとして直接適用してpush
- **issue #9 実機検証済み・close（2026-09-16、Mac実機、約6.5時間の連続運転）**: `--source both`+分離あり+iPhone/Watch peer接続ありの状態で`ps`ベースのメモリ推移を長時間観測。`notetaked`（daemon）は130MB→92〜101MBの範囲で終始横ばい〜微減、増加傾向なし。Notetake.app（メニューバーapp）は205MB→228MBまで緩やかに増えたあと163MBへ大きく落ち、以後170MB前後で安定（単調増加ではなく「増えて減る」波を1回観測）。CPUは全時間帯で瞬間値のみでスパイク張り付き無し、プロセス落ちも無し。daemon側は明確に安定と言える。app側は1波のみの観測のためOSの通常のメモリ管理（未使用ページ解放）か特定イベントに連動した解放かは未切り分けで、「リークではない」とは言えるが「あらゆる条件下で安定」とまでは言い切れない。issue本文が求めた24時間運用に対しては今回の約6.5時間・1波のデータは部分的な裏付けにとどまる（再発したら再度計測・issue再オープン）
- **PR #16の実機検証、#7 #11 #5 #6 #14 close済み・#8は不発（2026-09-18〜19、Mac実機+iPhone 16e無線接続+AirPods Pro 3実機接続）**: `make verify`通過（171テスト、警告ゼロ）後に実施
  - #13（再検証）: チャンク未feedのまま開始→即停止しても偽のdiarizer backlog警告が出ないことを確認（回帰無し）
  - #8: `say`合成音声では分離処理のレース条件（短い相槌が分離結果の間に合わない状況）を意図的に再現できず、実機的な検証は不発。誤マージ・クラッシュ等の異常は無し。継承ロジック自体はユニットテストで担保済みのため、issueはopenのまま次回実際の会話で確認
  - #7 close: daemon（Notetake.app）再起動（peer listenerポートが54098→54099に変わる＝旧プロセス完全終了）から5秒以内にiPhoneが自動再接続。旧ポートにCLOSE_WAIT残留無し
  - #11 close: iPhoneのWi-Fiオフから約60秒でMac側が切断検知（メニュー表示消失、ソケットもクリーンに消滅）、Wi-Fiオンから10秒以内に自動再接続
  - #5 close: iPhone側「取り込み開始/取り込み中」表示をuser目視確認、違和感なし
  - #6 close（2026-09-19）: AirPods Pro 3実機接続。AirPods経由の発話は final.md で「（AirPods）」、内蔵マイク経由の発話は「（Mac）」と場所ラベルが正しく切り替わる。同一収録セッション内で機器を跨いでも正しく振り分けられた
  - #14 close（2026-09-19）: 収録継続中（「区切る」を挟まず）に既定入力をAirPods→内蔵マイクへ切り替えたところ、次の発話segのinput.nameが自動的に`ゆふAirPods Pro 3`→`MacBook Airのマイク`へ追随。クラッシュ・認識停止等の異常無し
  - **わかったこと**: iPhoneがロックされているとdevicectlでの起動自体が`FBSOpenApplicationErrorDomain error 7 (Locked)`で拒否され、backgroundサスペンドでwatchdog/reconnectの検証が不可能になる。無線devicectl consoleトンネルは不安定（数十秒で切れる、`connection was invalidated`／`device disconnected immediately after connecting`が散発）。実機再接続テストはiPhoneの画面ロック解除＋Wi-Fi物理操作がuser依存（devicectlにUI tap/screenshot機能が無いため）。AirPodsのBluetooth接続確立もSystem Events経由の自動化を試みたが安定せず断念、物理操作が必要
- **入力デバイス明示選択機能を実装・実機検証済み（2026-09-19、AirPods Pro 3実機）**: user発案（会話中のbrainstorming、issue番号無し）。ライブパネルに「入力デバイス」Picker（既定/特定デバイス）を追加、選択したデバイスへ固定（pin）し、pin先が切断されたら録音を止めずに自動でOS既定へフォールバック・Pickerの表示も「既定」に戻る（前回pinしていたデバイスは覚えない、user決定）。デバイス選択欄はSettings WindowでなくLivePanelViewに置く（user指定: 「デバイス選択はライブパネルのみに置いてほしい」）
  - **実装の経緯（systematic-debuggingで根本原因を特定）**: 当初`AVAudioEngine.inputNode`へ`kAudioOutputUnitProperty_CurrentDevice`を直接設定する方式で実装したが、実機（AirPods Pro 3）で(a)`installTap`時に`format.sampleRate == inputHWFormat.sampleRate`のassertionでクラッシュ（`AudioUnitSetProperty`直後は`outputFormat(forBus:)`がハードウェアformatへ未追従）、(b)クラッシュを避けても無音（`CaptureStream`の`AudioConverter`が`init`時に固定formatで構築されるため、pin適用のタイミング次第で誤formatのまま毎回黙って変換失敗）の2系統の不具合が出た。4回の修正（`reset()`→`Uninitialize`/`Initialize`→通知ガード→pin適用をinit()へ前倒し）を重ねても解決せず、Web調査で同種の問題が他の開発者の間でも「どの対策も効かない」既知の制約と判明したため、Technical Note TN2091（生のAUHAL AudioUnit、AVAudioEngineを介さない）方式へ全面的に書き換えた（`AUHALPinnedCapture`、`Sources/notetaked/Audio/MicCapture.swift`）。TN2091の正式な記述（デバイス実formatはinput scope element 1、client formatはoutput scope element 1にset）に沿って、当初の実装がoutput scopeを何もsetせずgetしていた誤りも修正。pin無し（既定入力追随、issue #14）の経路は無変更
  - **実機検証結果**: CLI（`--input-device <uid>`）・mac app（ライブパネルのPicker）の両方でAirPods pin経由の発話認識を確認（`input.uid`がAirPodsのUID、`input.name: "ゆふAirPods Pro 3"`で正しくsegに記録）。pin先切断時のフォールバックも、一時的なdebugログ（`reinstallTap`の`engine.start()`結果）を仕込んだCLIテストで`engine.start()`成功・`isRunning=true`・有効なformat取得・`.input_reset`イベント送出まで一連の流れを確認（該当debugログはcommit前に削除済み）。mac app UIでの初回確認時は新しい発話が反映されず見えたが、これは観測タイミングの問題（CLIでの再現テストでは正常動作）と判断
- **issue #15（データロス防止のプロセス分離）実装・`make verify`通過、実機検証は未実施（2026-09-19、`superpowers:subagent-driven-development`で12task自律実行、worktree `.claude/worktrees/capture-process-separation`）**: `notetaked capture-daemon`（新設・マイク/システム音声のtapのみ、軽量・常駐）と`notetaked serve`（既存、話者分離/文字起こし/出力/制御）の2プロセスに分離。生音声はOS tmp（`notetake-capture/<prefix>/`、自己記述フレーム形式、切り詰め・削除ロジック無し=削除はOS任せ）へ`capture-daemon`が追記し続け、`process`側は`RawAudioReaderCapture`（`AudioCapture`プロトコル準拠）でtail読みする。`process`はfinalな発話確定ごとに`<source>.checkpoint`（byte offset、アトミック書き込み）を更新し、再起動時はこのcheckpointから再開する（`ServeSession.resumeIfNeeded()`、`~/Library/Application Support/Notetake/state/current-session.json`の再開マーカー経由）。両プロセスは同ディレクトリ配下の固定パスへ5秒ごとに心拍ファイルを書き、メニューバーapp（`CaptureDaemonSupervisor`）が15秒無更新でハングとみなしgraceful（SIGTERM+5秒猶予）→forced（SIGKILL）で再起動する。`process`↔`capture`間の制御（セッション開始/終了・pinデバイス切断時のフォールバック通知）はsocket/FIFOではなく、checkpointと同じ「アトミックファイル書き込み＋ポーリング」パターンの`CaptureControlChannel`で行う（spec段階でstdio想定だったが、両プロセスがメニューバーappの個別の子プロセス=兄弟関係でstdio直結できないため設計変更、実装時に判明）。spec: `docs/superpowers/specs/2026-09-19-capture-process-separation-design.md`、plan: `docs/superpowers/plans/2026-09-19-capture-process-separation.md`（12task、SDD ledgerは`.superpowers/sdd/2026-09-19-capture-process-separation/progress.md`、git管理外）
  - **`make verify`結果**: 202テスト全件通過、全target警告ゼロ、`verify: OK`
  - **実機検証が必要な項目（未実施）**: (1) `notetaked serve`を`kill -9`し、メニューバーappが自動再起動、checkpointから再開して欠落が最小限であることを確認 (2) `notetaked capture-daemon`を`kill -9`し、心拍staleを検知してメニューバーappが再起動することを確認 (3) 長時間セッション（数時間）でtmp領域の増加がOSの管理範囲内であることを確認 (4) AirPods等のpinデバイス切断時、`capture-daemon`から`process`への`inputFallback`イベント伝播が新アーキテクチャ下でも既存のフォールバック挙動（入力デバイス明示選択機能、上記）と同様に動くことを確認
  - **実装中に見つかった、当初specに無かった設計判断（記録）**: `ServeSession`の`inputAt`クロージャは、pin中のmic入力メタデータをこれまでの`MicCapture.currentInputDevice()`（同一プロセス内のライブ状態）ではなく`InputDeviceProbe.current()`（OS既定入力）から取る形に後退した——`MicCapture`が`capture-daemon`プロセス側に移り、`process`側から直接参照できなくなったため。pin中とOS既定が一致する通常時は影響無いが、pin中に両者が食い違う場合、segの`input`メタデータがOS既定入力を指す可能性がある（実際の発話認識・保存された音声には影響しない、表示メタデータのみの限定的な後退として実装時に許容）
  - **最終whole-branch review（opus、19commit・87KBのdiff）で5件のCritical findingを検出、うち4件を2回のfix wave（計3 commit、各scoped re-reviewで検証済み）で修正・`make verify`再通過（202テスト・警告ゼロ）**: 個別task単位のreviewでは検出できない、プロセス跨ぎの結合不具合だった
    - **修正済み（commit `9f976e4`）**: (a) ハングした`notetaked serve`を強制終了する経路が無く復旧が完結しない不具合 — `DaemonClient.terminate()`にSIGTERM→3秒猶予→SIGKILLの昇格を追加、ハング検知経路で`client`/`daemonRunning`を明示的にクリア (b) process heartbeatの書き込み開始が`Diarizer.prepareModels`等の後で、通常起動・resume起動が誤ってハング判定され再起動ループ→恒久停止に陥る不具合 — 起動直後に同期的にheartbeatを1回書き、メニューバーapp側にdaemon起動時刻起点の30秒猶予を追加 (c) `notetaked serve`再起動のたび、前回runの`.inputFallback`イベントが再生され、pin中デバイスが何も起きていないのに恒久的に解除される不具合 — poll開始時に`lastCaptureEventSeenAt`を現在時刻へseed
    - **修正済み（commit `5c81b33`→`4763866`、2 round）**: (d) checkpointが「読み終えた位置」（reader先端、tail読みでほぼ実時間）を保存しており、話者分離・文字起こしの遅延（Aligner保留上限12秒、backlog時は無制限）ぶん常に先行していたため、crash/再起動のたびに「最後に確定した発話の終端〜checkpoint」の区間が二度と処理されず恒久的に失われていた（specの意図と正反対、この機能の存在理由そのものを損なう不具合）。修正: `RawAudioReaderCapture`に音声長ベースのring buffer（`offset(atOrBeforeAudioMS:)`）を追加し、`handleFinal`は`piece.endMS`に対応する位置をcheckpointするよう変更。round 1のreviewでring bufferの粒度がpoll batch単位だった欠陥（resume直後の一括backlog読みで同じ不具合が再現しうる）とms丸め誤差の線形driftを追加で発見・修正（round 2、frame単位のlogging＋整数sample数での累積に変更）。opusによる2回の独立reviewで、座標系の数学的根拠（`piece.endMS - originMS`と`cumulativeAudioMS`が同一の量であること）まで実コードを追って検証済み (e) resume時に`reconciler`/`seq`を無条件リセットしており、crash前のtranscript内容が`final.md`から失われていた（`timed.jsonl`には残るが描画されない）。修正: resume時に既存`timed.jsonl`を`NDJSON.decodeAll`→`Reconciler.apply`で畳み込み、`seq`を既存最大値から継続
    - **既知の残存課題（未修正・実機検証フェーズへ持ち越し、user判断待ち）**:
      1. **（Critical）pinデバイス切断後、formatの変わったframeが`RawAudioReaderCapture`で黙って永久に捨てられる** — `MicCapture`のreinstallTapは新formatで正しくtapし直すが、reader側は`init`時に決めたformatと一致しないframeを`continue`で無音扱いにし続ける。切断後その収録は音声を拾わなくなる（checkpointだけは進む）。実機でのAirPods等の抜き差しが要るため、上記(4)の実機検証と合わせて確認・対応すること
      2. **（Important）resume直後の再処理区間がReconcilerで重複除去されない** — 上記(d)の修正で「無制限の無言消失」は解消したが、`Reconciler.applySegment`のsame-device除外guard（cross-device統合専用）が同一device内の再処理utteranceを吸収しないため、crash直前の数秒〜十数秒分がfinal.mdに近い内容で二重に見える可能性がある。境界は動くが消失はしない
      3. **（Important）capture-daemon自身のcommand再生・`.error`イベント黙殺** — capture-daemonも`lastCommandSeenAt`を毎回nilから始めるため再起動時に直前commandを再生しうる（通常は収束するが特定のresume失敗と重なると停止できないphantom recordingが残り得る）。また`ServeSession.pollCaptureEvents`は`.inputFallback`以外（`.error`含む）を無視するため、capture起動失敗（TCC拒否等）はuserに伝わらず「recording: true」なのに無音、というだけになる
      4. **（Minor、複数）**: `CaptureControlChannel`の壁時計比較（NTP/手動時刻変更で影響を受けうる）、`send()`失敗時の一時ファイル残留、破損channelファイルの黙った無限停止、他にTask 2/6/9で既に記録済みの軽微項目
    - 詳細な議論・review全文の要旨・rulingはgit commit履歴（`docs(plan):`/`fix(capture):`系のcommit message）とこのHANDOFF記載を正とする。SDD ledger本体（`.superpowers/sdd/2026-09-19-capture-process-separation/progress.md`）は完了後に削除済み（git管理外・plan完了時の既定動作）
  - **PR #17作成済み**: https://github.com/bash0C7/notetaked/pull/17 （branch `worktree-capture-process-separation`、worktree`.claude/worktrees/capture-process-separation`に保持中）。mergeは実機検証完了までuserから切り出すまで話題にしない
  - **CLI駆動の実機検証、検証1〜3完了・合格（2026-09-20、`.claude/skills/daemon-realtest/SKILL.md`に沿って自律実行、worktree release binary、userの本番Notetake.appとは別binary・別directoryで並行稼働・干渉なし）**:
    - **検証1（`notetaked serve`のcrash→自動resume）合格**: capture-daemon起動→serve起動→`say`で発話→final確定確認後、serveを`kill -9`。crash直後もcapture-daemonのheartbeatは更新継続（影響なし）。crash中にも`say`で発話を追加。同じ`--output`でserveを`--start`無しで再起動→`resumeIfNeeded()`が同一prefixを自動再開（status eventで確認）。追加発話→SIGTERMで正常終了→`final.md`に**crash前後両方**のutteranceが残存、`timed.jsonl`のseqも1から継続（リセットされない）。C4修正（resume時のreconciler/final.md復元）が実機で機能することを確認。**注記**: 初回試行でcrash〜resume間隔を数分〜十数分空けてしまい、system.raw backlogが30分規模に膨らんだ結果、オンデバイスSpeech認識が実時間ペースでしか追いつかず5分待っても新規segmentが出ない事象に遭遇（バグではなくテスト設計ミスと判断、crash〜resumeを秒単位に縮めて再実行し解消）。認識文字列自体は`say`+system audio tap特有の断片化（「あ」「ち」「中」等の一文字認識）が見られたが、これはHANDOFF既知の合成音声認識精度の制約であり本feature の検証対象外
    - **検証2（`capture-daemon`のcrash→serveの耐性）合格**: 両プロセス稼働中にcapture-daemonを`kill -9`。serveは生存し続け、system.rawの成長が停止（新規音声を拾わなくなる＝想定通り）。capture-daemonを再起動すると、**serve側から何もコマンドを再送しなくても**system.rawの書き込みが自動的に再開（capture-daemon起動直後の`lastCommandSeenAt = nil`によるcommand-file再生が、既知の残存課題(3)「capture-daemon自身のcommand再生」を逆に自己修復として働かせている）。新しい発話も認識再開を確認
    - **検証3（tmp領域の増加）合格**: 検証1・2の実行中、`system.raw`が切り詰め無く線形に増加し続けることを確認（設計通り、OSのtmp管理に依存）
    - **CLI検証環境の技術メモ**: (a) worktree isolationのBash実行環境では複雑な複合コマンド（`&&`連結、長いpath中の`git`文字列を含むもの等）が「too complex to verify」で拒否される場合があるため、単純な1コマンド1操作に分割し、長いscratchpad pathはシンボリックリンクで短縮すると安定する (b) `notetaked serve`の`--control stdio`はstdinがEOFに達すると`quit`扱いで終了するため、crashテストで長時間プロセスを維持するにはstdinを閉じない工夫が要る（`tail -f /dev/null | notetaked serve ...`のように、書き込み側が閉じないパイプでstdinを繋ぐ） (c) `StdioControl`の`print()`はstdoutをファイルにリダイレクトするとフルバッファリングされ、`kill -9`で握り潰されたバッファ内容は失われる（正常終了時はflushされる）ため、events.logをリアルタイム検証の正とせず、`SessionStore`が直接`FileHandle.write`する`timed.jsonl`/`final.md`/checkpointファイルを一次情報源とすること
    - **GUI app本体でのheartbeat staleness→SIGTERM→SIGKILL昇格→自動再起動、合格（2026-09-20、user依頼不要・完全自律で実施）**: userの本番app（`io.github.bash0c7.notetake`）を一切触らず、`xcodebuild ... PRODUCT_BUNDLE_IDENTIFIER=io.github.bash0c7.notetake.realtest`で別bundle IDのthrowawayビルドを別`-derivedDataPath`（`/tmp`配下）に作成し、`defaults write io.github.bash0c7.notetake.realtest outputDirectory/ownerName`で独立したUserDefaults domainを設定してから単独起動（production appとは完全に別プロセス・別設定・別app実体）。起動した`notetaked serve`へ`kill -STOP`を送りハングを模擬（SIGTERM無視される停止状態）→ `process.heartbeat`の更新停止を確認 → 数十秒後、元PIDが消滅（SIGKILLでのみ停止中プロセスを終了できるため、これ自体がSIGKILL昇格が発生した証拠）→ 新しいPIDの`notetaked serve`が自動的に起動し、`process.heartbeat`が再び最新時刻に更新されることを確認。`AppModel`の監視ループ・`DaemonClient.terminate()`のSIGTERM→SIGKILL昇格・自動再起動が実機（実際のGUI appプロセス）で動作することを確認。終了後はtest app・throwawayビルド・独立UserDefaults domain・共有state/tmpファイルを全て削除、production appのプロセス（PID変更無し）を確認して無傷を確認済み
    - **C5（pinデバイスformat変化）、実機再現・確認済み（2026-09-20、userがAirPodsケースを開け近傍接続可能な状態にした後、以降は`blueutil`によるBluetooth接続制御のみで完全自律実行）**: 最初の試行（Built-in⇄iPhone Continuityマイクの切替）は両デバイスとも`AVAudioEngine`の`outputFormat(forBus:)`が48000Hz/1chに正規化されておりformat不一致が起きず不成立。根本原因を確認したところ、pin時は`AUHALPinnedCapture`（TN2091生AUHAL、`AVAudioEngine`を介さずデバイスの真のnative formatを使う）という別経路であることが判明。`--input-device CC-22-FE-79-98-E3:input`でAirPods Pro 3にpinして起動 → `system_profiler`で確認済みの実機ネイティブformat通り**24000Hz/1ch**でmic.rawへ書き込まれることを`dump_frames`診断ツールで確認 → `blueutil --disconnect CC:22:FE:79:98:E3`でBluetoothをソフトウェア切断（物理操作は最初の1回・case開放のみ、以降は無し）→ 期待通り`.input_reset`イベントが発火 → 切断後のframeは`dump_frames`で**48000Hz/1ch**（`AVAudioEngine`経由のfallback）に遷移していることを確認（frame 2171を境に24000Hz→48000Hz、実機・実イベントでのformat変化を直接証拠として確保）。`RawAudioReaderCapture`は`init`時に固定した24000Hzのformatのまま動作し続けるため、`guard frame.sampleRate == format.sampleRate ... else { continue }`により、fallback後に実際に取り込まれた48000Hzのframe（テスト終了時点で1648フレーム、実時間で数十秒〜1分規模の実音声）が永久にCaptureStreamへ渡らずdropされ続けることを、raw frameのformat遷移点とtimed.jsonlのsegment数（fallback前後を通じて終始0件のまま増えない）の両面から確認。`say`+AirPodsマイクの音響的ピックアップが弱く認識テキストそのものは得られなかったが、**dropの根拠は認識精度に依存しない構造的事実**（実際に書き込まれたframe数とそのformat）として確定。テスト後はAirPodsを`blueutil --connect`で再接続し元の状態に復元済み
- **issue #15、実機検証完了・PR #17をmain へno-ff merge・close済み（2026-09-20）**: 上記の実機検証（検証1〜3・SIGKILL昇格・C5）は全てClaudeが自律実行。C5（pinデバイス切断後のformat変化でframeが永久にdropされる不具合）は未修正のままissue #18として切り出し済み: https://github.com/bash0C7/notetaked/issues/18。作業用worktree（`.claude/worktrees/capture-process-separation`）・ローカル/リモートbranchは削除済み、この`HANDOFF.md`は再びmain checkout（`/Users/bash/dev/src/github.com/bash0C7/notetaked`）のもの
- **issue #18・#8・#4・#2をまとめて対応し、PR #19をmainへrebase merge（2026-09-25、`a972781`）**: followup branchと専用worktreeは削除済み。
  - **#18（pinデバイス切断後のframe drop）: 修正・実機検証済み・issue close**。原因調査（Explore subagent）→`RawAudioReaderCapture`のformatをlock保護computed propertyにし、frameのsampleRate/channelCountが変わったら再構築して処理継続（checkpoint用msは`segmentBaselineMS`でsegment境界ごとに確定コミットする方式に変更、rate変化を跨いでも単調前進）→`CaptureStream`の`converter`/`diarizerConverter`を`RebuildableAudioConverter`に変更しbuffer側のformat変化を検知して都度再構築、という設計で実装。`Tests/notetakedTests/`（新設test target）に合成テスト2件追加。**実機再検証（2026-09-20、AirPods Pro 3、blueutilソフトウェア切断、物理操作無し）**: 一時的にstderr debug出力を仕込んだreleaseバイナリで、`.build/release/notetaked capture-daemon`+`serve --input-device CC-22-FE-79-98-E3:input`をpinして起動→24000Hzでframe配信継続を確認→`blueutil --disconnect`→`format rebuilt to 48000.0Hz/1ch`イベント発火を確認→48000Hzでframe配信が途切れず継続することを確認（修正前は#18のバグによりここで配信が永久停止していた）。テスト後、debug出力は`git checkout`で元のcommit内容に復元済み（余分な差分無し）、AirPodsは`blueutil --connect`で再接続済み、production Notetake.appのprocess（PID変更無し）は無傷を確認
  - **#8（短い相槌の話者分裂）: 区切り/停止時の第二パスを実装（commit `9e88004`）。issueはopenのまま（実会話での最終確認が要る）**。user判断（2026-09-20）: 単発の実会話テストは意味が薄いとして見送り、技術設計を優先。既存の`inheritedSpeakerID`（リアルタイム・過去方向のみ、5秒以内）はライブ表示用にそのまま残し、`Reconciler.resolveFallbackSpeakers()`（新規）を区切り/停止時に呼び、speakerIDが無いutteranceを直前・直後両方向の同一device utteranceから再解決（両方一致で採用/片方のみで採用/矛盾や無しならownerLabel維持）。既存の「停止後peer seg遅延到着→final.md再生成」パターンを呼び出し経路として再利用。ユニットテスト3件（直後からの継承・矛盾時fallback・近傍無しfallback）で技術的正しさを担保。実会話での最終確認は次回自然な収録機会に持ち越し
    - **検証準備を整備（2026-09-21）**: `.claude/skills/recordings/scripts/fallback-diff.sh [prefix|latest] [dir]`を新設。実際のfinal.md（第二パス適用済み）と`notetaked render`での再生成（第二パス無し、ライブ表示相当）をdiffし、第二パスがどの行の話者ラベルを実際に変えたかを機械的に示す（final.mdは実行後に元へ復元、既存の記録に対して動作確認済み）。次回自然な収録（会議のsystem音声録音、または複数人が同じmicに入る場での録音など、単一deviceに複数話者の短い相槌が混ざる状況）が取れたら、収録後にこのscriptを流すだけで判定できる。userへの依頼事項は「いつも通り録音するだけ」（特別な操作は不要）
  - **#4（ペアリングコード方式の代替）: 「後がけmergeモード」は保留、QRコードペアリングを実装・実機検証済み（2026-09-20〜21）**。経緯: 「後がけmergeモード」spec（commit `b142c19`、`docs/superpowers/specs/2026-09-20-merge-mode-design.md`）とplan（commit `8e086de`、`docs/superpowers/plans/2026-09-20-merge-mode.md`、9task）まで作成したが、plan中の検討でuserのApple Developer Teamが**未課金（無料）**と判明し、iCloud container entitlement（planのtask 7が前提）が使えないことが確定。userが方針を見直し、issue #4の本来の要望（「ペアリングコードの手入力をやめたい」）に対してはもっと小さい変更で足りると判断し、QRコードペアリング方式へ切り替えた。「後がけmergeモード」のspec/planは実装0件（コード変更なし）のまま棚上げ、将来別の切り口（例: 手動フォルダ選択でのiCloud非依存merge）で再検討の余地を残すためファイルは削除していない
    - **QRコードペアリング（commit `d6b6a2b`）**: 既存のM5 Bonjour+TLS PSK peer接続（`PeerListener`/`PeerClient`、6桁pairing codeをPSKに使う仕組み）自体は無変更、コードの伝達手段だけをQR化した。Mac: pairing codeをSettings Windowから撤去し、menu新規項目「iPhoneとペアリング」（`Apps/Notetake/PairingQRView.swift`、window id `"pairing"`）がQRコード（`Apps/Notetake/QRCodeGenerator.swift`、CoreImageの`CIQRCodeGenerator`のみ、外部依存なし）を表示。「切断」は既存の`regeneratePairingCode()`を再利用。iPhone: `ContentView.swift`のペアリングコード欄を単一ボタン「Macとペアリング」に置き換え、押すとmodal（`Apps/NotetakeMobile/PairingSheet.swift`）が開きVisionKitの`DataScannerViewController`（`Apps/NotetakeMobile/QRScannerView.swift`、iOS 16+）でQRを読み取るか、fallbackの6桁手入力＋「次へ」ボタンで進める。「キャンセル」あり。ペアリング済みなら同じ場所が「ペアリングを解除」ボタンになる（`settings.pairingCode = ""` + 既存の`pairingCodeDidChange()`、PeerClient側の新規ロジック無し）。`Apps/project.yml`に`NSCameraUsageDescription`追加。
    - **実機検証済み（2026-09-20〜21、iPhone 16e）**: Mac側QR表示・「切断」による再生成（コード`356522`→`860971`、QR画像も再描画）はClaudeがSystem Events+screenshotで自律確認。iPhone appのbuild・install・起動・crash無しもClaudeが自律確認（devicectlにUIタップ機能が無くQRスキャン自体はできないため物理操作が必要と判断）。**userが実際にiPhoneで「Macとペアリング」→カメラでQRスキャンしペアリング成立**（メニューに「接続: iPhone」）。user feedback「ペアリングできたらQRコードはとじてほしい」を受け、`connectedPeers`の空→非空遷移で`dismiss()`する自動close機能を追加（commit `08c7759`）。この自動closeはMac appを再起動→pairing codeは変えず（既にpairing済みのiPhoneが自動再接続する）→window表示直後に再接続→window消滅、という手順でClaudeが自律検証（新規の物理スキャン操作は不要）。`make verify`通過（207テスト、警告ゼロ）
  - **#2（iPhone方位軸校正、低優先度）: 文書調査＋仮説ベースの暫定修正・実機未確認（commit `25531d4`、`31107b9`）**。第一段（文書調査、commit `25531d4`）: Apple公式文書（WWDC25 session 251等）を調査、X/Y/Zの数学的役割（前後・左右・上下）は確認できたが**iPhone実機の物理筐体でどちらが+Xかは公式文書に記載が無く**、実機データからの逆算での当てずっぽう修正は避けて保留。`DirectionEstimatorTests`に180°/270°の既知方位合成テストを追加（数式ロジック自体は0/90/180/270いずれも正しく復元することを確認）。第二段（2026-09-20、user承認: 「うまくいかなければ仕方ない、平置きだけ対応して概ね認識できるかを試そう」）: 平置き時は+X（数学上の前後軸）が画面法線（鉛直方向）を向いているという実機データからの推定に基づき、`Recorder.foaChannels(from:)`がDirectionEstimatorへ渡す3ch目をch3(X)からch2(Z)へ差し替え（3軸直交のため+Xが鉛直ならY・Zが水平面を張るはずという推論）。**平置き限定・回転方向の正負は未確認という前提で導入、実機未確認**。`make verify`通過（iOSコンパイル含め警告ゼロ）。次回iPhone実機で4方向計測すれば「軸入れ替えが機能したか」「回転方向・offsetの追加調整が要るか」が1回で判定できる（spec「検証」節に手順あり）
    - **検証手順を1回の連続収録で完結するよう具体化（2026-09-21）**: iPhone実機（iPhone 16e）には既にZ ch差し替え版がinstall済み（QRペアリング検証時のbuildに含まれる、commit `31107b9`以降）。手順: (1) Macでセッション開始（Claudeが`mac-app`skillで自律実行） (2) iPhoneを机に平置き、画面上向き、上端が基準方向（例: Macの方）を向くよう置く（user操作） (3) iPhoneで「取り込み開始」（user操作、devicectlにUIタップ機能が無いため） (4) 基準方向から`say`等で発話→「位置1」等の一言を挟みながら90°ずつ時計回りに4回回転→各姿勢で発話（停止・再開は不要、連続収録でよい） (5) iPhoneで「取り込み終了」（user操作） (6) Claudeが`timed.jsonl`のiOS segから`direction.azimuth_deg`を発話順に抽出し、4姿勢で値が分かれるか（軸入れ替えが機能）／近い値に固まるか（機能せず、issue #2にその旨記録しこれ以上の当てずっぽうな調整はしない）を判定。userの物理操作は(2)(3)(4)(5)のみ、1回の連続収録で完結
    - **iPhone 13 Proでの実機確認（2026-09-25）**: MacからiPhone由来segを13件受信し、収録・ペアリング経路は確認できた。一方で全segが`input.spatial: false`、`direction`なしだったため、この機種ではFOA方位経路を実行できない。4方向の操作結果はZ ch差し替えの合否を示さず、#2はFOA対応iPhoneでの再検証待ち。コード変更はしていない。
    - **FOA対応iPhoneでの4方向計測（2026-09-25）**: iPhone由来segを9件受信し、全件で`input.spatial: true`と`direction`を確認した。方位値は16.5°〜281.6°まで変化したが、主に約270°と約80°に集まり、4つの90度間隔のグループを示せなかった。したがってZ ch差し替えは4方向校正に合格していない。追加のch入れ替え・符号反転・offset調整は設計承認なしに行わない。
  - **次回セッションで拾うべきこと**: (a) #8は次回の自然な複数人収録後に`fallback-diff.sh`で第二パスの実証を確認 (b) #2は別branchで、非校正の方位を話者推定の補助特徴量として使う設計から始める (c) 開発ツールがApple Watchを認識した時に実機起動・収録を確認
- **Webアプリケーション版（新規構想、2026-09-19、issue未作成）**: user要件を整理
  - Googleログイン必須。データはGoogle Driveを正（source of truth）とし、ローカルはバッファ扱い（永続化不要）
  - 認可はGoogle OAuthで取得。**keychain等の複雑な秘匿保存は絶対NG**。ログインの都度取得し、セッションは可能な限り更新し続ける設計
  - フロントエンドはPicoRuby:wasmで完結させたい（サーバー側の役割を極小化する方向）
  - 任意のGoogleアカウント（Google Workspace含む）を許可するか、特定のWorkspaceドメインのみに絞るかを、**サーバー起動時の設定で固定**できるようにする
  - **次にやること**: Google OAuth（Authorization Code + PKCE、Google Identity Servicesのブラウザ完結フロー等）でトークンをメモリ上のみで扱い永続化しない実装パターン、PicoRuby wasmからのHTTPS/fetch呼び出し可否、Google Drive REST APIでのファイル読み書き範囲（scope）を先に調査すること。まだ設計・spec化前の段階

### branchに入っているもの（段階順 = 検証順）

| 段階 | 内容 | 計画doc |
|---|---|---|
| R 区切る | daemon `rotate`、パネルの開始/停止/区切る、設定「自動で区切る間隔」（既定24時間、0で無停止、app側タイマー）、`fedFrames` UInt64、`levels`時間刈り | `docs/superpowers/plans/2026-09-13-rotation.md` |
| M4 polish | `notetaked polish <timed.jsonl>`（Foundation Models、2000文字chunk、失敗chunkは原文）、`<prefix>.polished.md`、app「直前の収録を整形」/ パネル「整形」 | `docs/superpowers/plans/2026-09-13-m4-polish.md` |
| M5 iPhone | `PeerMessage`（hello/hello_ack/ping/pong/seg/ack）、`ClockOffset`、`SessionMatcher`、`Outbox`、daemon `PeerListener`（Bonjour `_notetake._tcp` + TLS PSK）、`pair_code` command / `peer` event、停止後segのfinal.md再生成、`orphans.jsonl`、Mac設定のペアリングコード、iOS app（Recorder / PeerClient / UI） | `docs/superpowers/plans/2026-09-13-m5-iphone.md` |
| M6 Watch | `WatchChunkMetadata` / `WatchChunkSequencer`、Watch app（20秒AAC小片→`transferFile`）、iPhone `WatchRelay`（小片→専用Transcriber→seg→Outbox） | `docs/superpowers/plans/2026-09-13-m6-watch.md` |
| L 場所情報 / 対話整形 | `make verify`通過。segの`input` / `direction`、`LocationLabel`、`DirectionEstimator`、iPhone `AVCaptureSession` + FOA、状態行とパネルの場所表示、polishの時刻無し対話出力 | `docs/superpowers/plans/2026-09-13-spatial-location-polish.md` |
| V 検証ゲート | `make verify`、`ChunkWriter` init / `WatchRecorder`のbuffer受け渡し / `WatchRelay`の並行性修正、`SampleClock`（iPhone側の時刻基準） | `docs/superpowers/plans/2026-09-13-stage-l-verification-remediation.md` |

## Mac側で行う検証（`main`、上から順に）

原則: **落ちたらまずテストの期待値ではなく実装を疑う（テストが仕様）**。修正はゲート（`make verify`）の結果を全件受け取ってから行い、1件ずつ潰さない。段階ごとに`git commit`（trailer付き）。

### 0. 依存解決とビルド

```bash
swift package --disable-keychain --disable-netrc resolve   # 初回のみ。FluidAudio 0.15.7のbinaryTarget取得にネット必須
make verify   # swift build（警告ゼロ）→ swift test → make app → iOS + watchOSコンパイル（CODE_SIGNING_ALLOWED=NO）。最終行 verify: OK
```

`make verify`は全targetのコンパイルと全テストを機械的に見る。ログは`.build/logs/verify-*.log`。

**実機でしか分からない箇所**（コンパイルは通っている）:
- `Apps/NotetakeWatch/WatchRecorder.swift`: `AVAudioFile(forWriting:settings:commonFormat:interleaved:)`にAAC settingsでPCMを`write(from:)`できるか
- `Apps/NotetakeMobile/Recorder.swift`: FOA取り込みは実機で動作確認済み（`foaChannels(from:)`で直接抽出）。残るは方位の軸校正（issue #2）

### 1. 区切る（R）

1. CLI e2e（rotateで2つのprefixができ、各final.mdに該当発話が入る）:
   ```bash
   .claude/skills/daemon-realtest/scripts/cli-cycle.sh <出力先>      # 約2分。run_in_backgroundで走らせる
   python3 .claude/skills/daemon-realtest/scripts/cli-cycle-report.py <出力先>
   ```
2. `make app` → ライブパネルに 収録開始 / 収録停止 / 区切る / 整形。開始→`say`→区切る→`say`→停止 で保存先に2組。区切った瞬間にパネルがクリアされ状態行のprefixが変わる（userの画面確認）
3. 設定「自動で区切る間隔」に`0.05`（3分）→ 状態行に「次の区切り HH:mm」→ 3分後に自動で区切られ、さらに3分後にもう一度。`0`で「次の区切り」が消える。最後に`24`へ戻す
4. 設定Windowで名前欄にfocusしたまま閉じても値が残る

### 3. polish（M4）

1. Apple Intelligenceが有効なMacで `.build/release/notetaked polish /tmp/nt/<prefix>.timed.jsonl` → stderrに`polish: chunk 1/N`、`<prefix>.polished.md`。無効なら`Foundation Models unavailable: <reason>`で非0 exit
2. appのメニュー「直前の収録を整形」/ パネル「整形」（停止または区切り後に有効）→ メニューに「整形完了: <prefix>.polished.md」
3. 失敗chunkがあれば末尾に`> 整形に失敗したturn: N件（原文のまま）`

### 4. iPhone（M5）— 証明書は再発行済み。iPhone 16eの無料profileアプリ上限の解消が前提（「状態」参照）

1. Mac: 設定Windowに6桁ペアリングコード（「再生成」可）。app起動後にdaemonへ`pair_code`が送られ、daemonが`_notetake._tcp`をadvertiseする（`dns-sd -B _notetake._tcp`で見える）。CLI単体なら`serve --pair-code 123456`
2. iPhone: `make project` → Xcodeで`NotetakeMobile`を実機へ（`xcodebuild -scheme NotetakeMobile -destination 'id=<udid>'` + `xcrun devicectl device install app`）。初回にローカルネットワーク許可とマイク許可
3. iPhoneでコードを入力→保存 → 状態が「接続: <Mac名>」、Macのライブパネル状態行に「接続: <iPhone名>」
4. Macで収録開始 → iPhoneで開始 → userが発話 → Macのtimed.jsonlに`"platform":"ios"`のsegと`"t":"device"`（`offset_ms`はping/pongの推定）。final.mdでmic/iPhoneの同一発話が統合される（Reconcilerの±1秒・Dice 0.5）
5. 遅延反映: iPhoneを機内モードで収録→Mac側停止→機内モード解除 → 未ack segが再送され、該当収録の`timed.jsonl`に追記・`final.md`再生成（`log: appended peer seg to <prefix>, final.md regenerated`）。どの収録にも入らない場合は`<output>/orphans.jsonl`
6. 冪等: Macの`~/Library/Application Support/Notetake/received/<device>.cursor`。iPhoneを再起動して同じsegを再送しても二重に入らない
7. iPhone側の話者分離（埋め込み送信）は未実装（specのM5後半）。収録中の話者分離は段階1で取り除いた。iPhoneの発話の話者の扱いは、段階2の計画で決める

### 5. Watch（M6）

1. `NotetakeWatch`を実機へ。前面で開始 → 20秒ごとに`chunks/<session>-<index>.m4a`が`transferFile`される（未転送数がUIに出る）
2. iPhone側`WatchRelay`が受信 → 専用Transcriber → `"platform":"watchos","source":"watch"`のseg → Outbox → Mac。Watchの録音停止後60秒で該当streamを`finish()`
3. Macのfinal.mdでWatch由来segがmic/iPhoneと統合される（source優先度 system > mic > watch）
4. 未確認事項: watchOSの`inputNode`のフォーマットとAAC書き出し、`WCSession`の背景転送、`AVAudioFile(forReading:)`でのAAC→PCM（`processingFormat`）

### 6. 場所情報 / 対話整形（L）

1. Mac: 収録開始→発話→停止。`timed.jsonl` の seg に `"input":{"name":"MacBook Airのマイク","uid":"BuiltInMicrophoneDevice","spatial":false}`、final.md の行が `**話者**（Mac）:`。パネル状態行に `入力: MacBook Airのマイク（空間: 非対応）`
2. AirPods Pro 3 を接続して既定入力にし「区切る」→ 新しいprefixのsegが `"name":"ゆふAirPods Pro 3"`、行が `（AirPods）`
3. `notetaked polish <prefix>.timed.jsonl` → 先頭 `# yyyy-MM-dd 参加者`、行に時刻無し
4. iPhone: `input.spatial` は iPhone 16e で true（確認済み）。方位の軸校正は issue #2（平置きで上端側 → `≈ 0`、右側 → `≈ 90` になるまで）

## 申し送り（Mac必須・user作業を含む）

- **署名**: Apple Development証明書は再発行済み（失効した3本もkeychainに残る。有効なidentityは`security find-identity -v -p codesigning`で確認）。iOS / watchOS / mac appは`Apps/project.yml`のbase設定（`Automatic` + Team `SM5792D355`）で署名する。daemonは`Makefile`の`DAEMON_IDENTITY`がkeychainから失効していないApple Development identityを選び、見つからない時だけad-hoc署名になる。署名が変わるとTCC（マイク / システム音声 / Screen Recording）の再許可ダイアログが出るため、証明書の作り直しやad-hocからの切替を伴う`make app` / `make install-app`は**userが画面の前にいる時に**行う
- **TCC**: ad-hoc署名でrebuildすると再許可が要る可能性（未確認）。appが子processで起動したdaemonのマイク／システム音声許可は親app（Notetake.app）に帰属。`tccutil reset Microphone/AudioCapture io.github.bash0c7.notetake`でリセット可
- **`swift package resolve`のbinaryTarget取得はkeychain照会で落ちる**（`Failed to find credentials for 'https://github.com' in keychain: status -128`）。`swift package --disable-keychain --disable-netrc resolve`で回避。Bash sandbox内ではgit cloneが途中で止まるためsandbox外で実行
- **ネットワークが要る初回処理**: `swift package resolve`のbinaryTarget（GitHub releases）、ja-JP音声モデル（済み）。オフライン化（モデルのapp同梱）は未対応
- **Foundation Models**: Apple Intelligence有効なM3 Mac。sessionあたり4096 token。`--max-characters`でchunkを小さくできる
- **iPhone / Watch**: 実機はuserの操作（発話・機内モード・Watch画面操作）が必要。Claudeは`xcodebuild` / `devicectl`でインストール・起動し、Mac側のtimed.jsonl / final.mdを確認する
- **PRの粒度**: PR #19はmainへ取り込み済み。以後の#2方位推論は、既存機能の検証待ちとは分離した専用branchで扱う。

## 設計上の割り切り・既知の未実装

- **daemonの状況表示・監視・起動終了はメニューバーapp（Notetake.app）が司る**（user方針、2026-09-14）。現状: `AppModel.ensureDaemon()`が子processとして起動し設定変更で再起動、`DaemonClient`の`terminationHandler`で落ちたら再起動（60秒に複数回落ちる場合は抑止）、app終了時に`quit`を送って待つ、`log` / `error` / `peer`イベントをメニューに表示。issue #7（peer生存検知）もこの枠で扱う。CLI単体の`serve`は検証用

- 区切り（`rotate`）は中間の停止statusを出さないため、録音中に変えた設定（名前・保存先）の`restartPending`再起動は次の明示的な停止まで持ち越す
- `DaemonClient`: stdout chunkごとのTask hopがFIFO前提 → AsyncStreamで直列化（未対応）
- **内蔵マイク+内蔵/外部スピーカーで`--source both`を使う場合、スピーカーの音をマイクが拾ってしまい（音響的な回り込み）、system音声とほぼ同じ内容がmic側にも別発話として二重に載る（2026-09-16、user確認・意図的に未対応のまま残す判断）**。`Reconciler.bestCandidateIndex`は`!utterance.devices.contains(seg.device)`（同一`device`同士は統合しない。`sameDeviceNeverMerges`テストが担保するdevice内自己重複防止のためのガード）を条件にしており、Macの`--source both`ではmic segとsystem segが同じ`device` idを持つため、テキストが似ていてもこのガードで弾かれ統合対象にならない。既定のアプリ内`polish`（Foundation Models、`Sources/notetaked/Polish/Polisher.swift`）はこの重複を解消しない設計: instructionsに「要約しない」「本文turnと同じ件数・同じ順で返す」と明記しており、`PolishChunker.turns`も連続する同一speakerラベルのutteranceしか結合しない（mic側とsystem側は通常ownerラベルが違うため結合対象にすら入らない）ため、重複はpolish後もそのまま残る可能性が高い。**回避策として、アプリ側の重複排除は実装せず、`final.md`を外部の汎用AI（ChatGPT/Claude等）へコピペして「読みやすい議事録にして」と整形依頼する運用に委ねる方針とした**（外部AIへの一般的な整形依頼はpolishのような「同じ件数で返す」制約が無いため、隣接する類似内容の行を自然にまとめてくれる想定。ただしmic側とsystem側で話者ラベルが違うため、話者取り違えのリスクは残る）。ヘッドホン使用（AirPods等）で物理的に回り込みを断つのが最も確実な回避策で、これは既に対応済み（#14の入力デバイス追随修正により接続するだけで機能する）。アプリ側のReconciler修正（同一device+テキスト類似の統合除外）は行わない判断
- iPhone側の話者分離・埋め込み送信、Watchのownerを`WCSession.applicationContext`で同期、`hello`のowner名変更の即時反映は未実装

## ドキュメント

- 設計spec（M0〜M6の全体設計、binding authority）: `docs/superpowers/specs/2026-09-12-notetake-design.md`
- 実装計画: `docs/superpowers/plans/2026-09-12-m0-m2-mac-core.md`（完了）/ `2026-09-13-rotation.md` / `2026-09-13-m3-diarization.md` / `2026-09-13-m4-polish.md` / `2026-09-13-m5-iphone.md` / `2026-09-13-m6-watch.md`（いずれも`make verify`通過・実機検証待ち）
- project instructions（モデル分担・SDDの手順・署名の注意）: `CLAUDE.md`。全体像: `README.md`。決定論的な手順のskill: `.claude/skills/`（`verify` / `mac-app` / `device` / `recordings`）

## いま動くもの（使い方）

- app: `make app` → `.build/DerivedData/Build/Products/Debug/Notetake.app`。設定Windowで保存先・自分の名前・自動で区切る間隔・ペアリングコード（UserDefaults `io.github.bash0c7.notetake` の `outputDirectory` / `ownerName` / `rotationIntervalHours` / `pairingCode`）。daemonは`serve --output <dir> --owner <name> --source both --control stdio`で起動され、起動直後に`pair_code`を受け取る
- CLI: `make daemon` → `.build/release/notetaked`。subcommand: `capture-daemon`（望む状態のファイルに従って生音声を書く）/ `serve`（stdin `{"cmd":"start"|"stop"|"rotate"|"rename_speaker"|"pair_code"|"quit"}`、stdout `{"ev":"status"|"utterance"|"volatile"|"peer"|"error"|"log"|"input_reset",...}`、`--pair-code`）/ `render <timed.jsonl>` / `polish <timed.jsonl>` / `transcribe <audio file>`
- 出力: `<prefix>.live.txt` / `.timed.jsonl` / `.final.md` / `.polished.md`、`orphans.jsonl`。生音声は`$TMPDIR/notetake-capture/<prefix>/`

## 環境の注意

- git push / ghはBash sandboxでは資格情報が読めない → sandboxを無効にして実行。sandbox内で`~/.gitconfig`が読めない時は`GIT_CONFIG_GLOBAL=/dev/null`（repo localにuser.name/email設定済み）
- `make verify`はxcodebuildのpackage解決を含むため、DerivedDataにpackageが無い初回はBash sandbox内で止まることがある → sandbox外で実行。2回目以降はsandbox内で通る
- system音声（ScreenCaptureKit）の特性: 音を出しているprocessが無い間も、無音のbufferが届き続ける。main時代にCoreAudio Process Tapで取っていた頃の「無い間はbufferが来ない」は当てはまらない
- ja-JP音声モデルはダウンロード済み。日本語TTS voiceはKyoko / Otoya
- 実機probe（2026-09-13）: Macに繋がる機材（内蔵マイク / AirPods Pro 3 / ContinuityのiPhone）はいずれも`isMultichannelAudioModeSupported(.firstOrderAmbisonics)`がfalse、入力1ch。空間収録はiPhone本体でのみ試せる（iPhone 16eの対応可否は実機で判定）
- **メモリ**: 収録中に`make verify`と実機向けxcodebuildを並行させると24GBでもメモリ不足になりbackground taskが落ちる。ビルドは直列に。収録中のdaemon/appのRSS推移は計測済み（issue #9、2026-09-16、約6.5時間でdaemonは92〜101MBで横ばい、appは205→228→163→170MB前後で安定。詳細は上の状態欄）
- `make app`で`.build/release/notetaked`を更新してもbundle内が古いままの場合は`Apps/project.yml`のEmbed scriptの`inputFiles`を確認（16d68b1で追加済み）
- Claude Code on the web（Linux）にはSwiftツールチェーンが無く、swift.orgもproxyで403。Swiftの実行が要る作業はMac側セッションで

## 検証コマンド

- `make verify`（ゲート。全targetのビルド警告ゼロ・全テスト・mac app・iOS + watchOSコンパイル。最終行`verify: OK`）
- `make test` / `make daemon` / `make project` / `make app`
- `swift build 2>&1 | grep -i warning`（出力なしが正常）

## GitHub

- public repo: https://github.com/bash0C7/notetaked（default `main`）
- draft PR: https://github.com/bash0C7/notetaked/pull/1（branch `claude/jolly-fermi-mi44i4`）
