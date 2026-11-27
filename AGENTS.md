# notetaked — project instructions

- 作業開始時に必ず`HANDOFF.md`を読む（現在の状態・環境の注意・次にやること）。全体像は`README.md`
- **検証ゲートは`make verify`**（全targetのビルド警告ゼロ・全テスト・mac app・iOS / watchOSコンパイル）。修正はゲートの結果を全件受け取ってから行い、1件ずつ潰さない。`make verify`を通していないものをHANDOFFで「実装済み」と書かない（「未検証」と書く）。実機でしか分からない挙動は実機で確認してから「確認済み」と書く
- 通常のビルドは必ずリポジトリの`Makefile`経由で実行する（標準は`make verify`、macOS appの配置まで行う場合は`make install-app`）。単独の`swift build`や`xcodebuild`で通常ビルドを代替しない（実機検証の指定コマンドは除く）
- **モデル分担（user指定、token効率のため）**: 全体検討・制御・統合・最終whole-branch review = controller本体（sessionのmodel）/ コード記述 = Sonnet subagent / 決定論的コマンド実行（`make verify`、xcodebuild、devicectl、gitのread系）= Haiku subagent / task review = Sonnet / 小さなfix再review = Haiku。subagent dispatch時はmodelを必ず明示する。subagentはcommitしない（gitのmutate系はcontrollerが直接行う）
- 実装はplanのtaskごとにsubagentへ委譲して進める。ledger: `.superpowers/sdd/<plan名>/progress.md`（git管理外）。spec: `docs/superpowers/specs/`、plan: `docs/superpowers/plans/`。実改修はplanをuserが承認してから
- 決定論的な作業はproject skillを使う: `verify` / `mac-app`（appの起動・メニュー・設定・話者命名の自動操作、画面撮影、既定入力の切替）/ `device`（iPhone / Watchのbuild・インストール・起動・crash log）/ `recordings`（収録結果と生音声の要約）/ `daemon-realtest`（capture-daemonとserveのCLIでの実機検証）
- 決定論的な作業で使うskillの正本はリポジトリ内の`.claude/skills/`のみ。`.agents/`はgitignore済みで、作成・参照しない。
- daemonの状況表示・監視・起動終了はメニューバーapp（Notetake.app）が司る。CLI単体の`serve`は検証用
- 署名: mac appとdaemonは、自己署名identity `Notetake Local Signing`（`scripts/create-local-signing-identity.sh`で作る。mac appは`Apps/project.yml`のManual署名、daemonは`Makefile`）で署名する。identityが無ければ`make daemon`は失敗し、ad-hocへは落とさない（cdhashが毎回変わりTCCの再許可が出るため）。失効したApple Development証明書では署名しない。iOS / watchOSは`Apps/project.yml`のAutomatic + Team（Xcodeへのアカウントログインが要る。今はログインしておらず、証明書も失効済み）のまま。署名identityを切り替えた直後はTCC（マイク / システム音声）の再許可が出るので、userが画面の前にいる時に行う（手順はHANDOFF.md）
- commit messageの末尾にCo-Authored-Byと、実行中のagentのsession trailer（Claude-Session / Codex-Session）を付ける。merge / PRのundraftはuserが切り出すまで話題にしない
- 日本語と英数字の間に空白を入れない（コード内コメント・doc・commit message本文）
- 報告は聞かれたことだけに答える。聞かれていない事実（無視設定のファイル、経緯、確認の水増し）を足さない。「確かめた」と書くのは、実際にbuild・実行・実機で確認したことだけにする
- 作業の完了は、commitしてpushし、`git status`で未commit・未pushが無いと確かめるところまで。commitを積んだまま、pushを残して報告しない
