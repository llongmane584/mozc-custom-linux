# Linux Mozc インストール・管理スクリプト

`scripts/linux/mozc_install.sh` は、Linux（Ubuntu / Fcitx5 中心）上で `mozc-custom-linux` の環境診断・ビルド／取得・インストール・反映・検証・アンインストールを一貫して行うための Bash CLI です。

- Ubuntu 標準の `bash` および標準コマンドのみで動作（Python や追加ランタイム不要）
- `root`（`sudo ./scripts/linux/mozc_install.sh ...`）での直接実行は禁止（システム領域の書き込み・復元時のみ内部で `sudo` を呼び出します）
- 既存のシステムファイル（Ubuntu の `fcitx5-mozc` / `mozc-server` 等）を初回インストール時に `/var/lib/mozc-custom-linux/backup/` へバックアップし、同一ディレクトリ内の一時ファイル経由の原子置換（`install` + `mv -f`）で配置、`uninstall` で元のシステム状態へ安全に復元可能

## 使い方

### 環境診断（`doctor`）

OS・アーキテクチャ・デスクトップセッション・Fcitx5 ランタイム・IM 環境変数・ローカルビルド前提（`bazelisk` / C++ コンパイラ / `pkg-config` / Fcitx5・Qt6・IBus 開発パッケージ）・CI 取得前提（`gh` / `gh auth status` / `unzip`）を診断します。

```bash
./scripts/linux/mozc_install.sh doctor
./scripts/linux/mozc_install.sh doctor --mode build
./scripts/linux/mozc_install.sh doctor --mode ci
```

### インストール（`install`）

#### 1. ローカルビルドしてインストール（既定）

Bazel 実行時は `ANDROID_HOME` / `ANDROID_SDK_ROOT` / `ANDROID_NDK_HOME` を環境変数と `--repo_env` の双方で自動クリアします。既定ターゲットは `--target fcitx5`（`mozc_server`, `mozc_tool`, `fcitx5-mozc.so`, `addon/mozc.conf`, `inputmethod/mozc.conf`、および GNOME 環境ではフローティング変換表示用の GNOME Shell 拡張 `mozc-floating-preedit@mozc-custom-linux`）です。

```bash
# Fcitx5 向けターゲットをローカルビルドしてインストール（既定）
./scripts/linux/mozc_install.sh install

# 上流 Linux パッケージ（mozc.zip）＋ Fcitx5 をまとめてビルド＆インストール
./scripts/linux/mozc_install.sh install --target package

# IBus 向けターゲットのみビルド＆インストール
./scripts/linux/mozc_install.sh install --target ibus

# GCC 15+ / LLD 19+ での .sframe リンカエラー回避を有効化してビルド
./scripts/linux/mozc_install.sh install --no-sframe

# 実行予定コマンドと配置計画の確認のみ（システム変更なし）
./scripts/linux/mozc_install.sh install --dry-run

# 確認プロンプトおよび Fcitx5 再起動をスキップしてインストール
./scripts/linux/mozc_install.sh install --yes --no-restart
```

#### 2. GitHub Actions（`linux.yaml`）の成果物からインストール

`linux.yaml` は手動実行（`workflow_dispatch`）のみです。リモート CI 成果物を利用したい場合は、対象ブランチを push してから手動実行し、成功を待ってから実行してください。

```bash
# 対象ブランチのビルドジョブを手動実行
gh workflow run linux.yaml --ref <BRANCH>

# 現在の Git ブランチの最新成功 run から取得してインストール
./scripts/linux/mozc_install.sh install --from-ci

# ブランチ・Run ID・Artifact 名を指定
./scripts/linux/mozc_install.sh install --from-ci --branch main
./scripts/linux/mozc_install.sh install --from-ci --run-id 123456789
./scripts/linux/mozc_install.sh install --from-ci --run-id 123456789 --artifact mozc.zip,fcitx5-mozc
```

#### 3. 既存のローカルアーカイブ（`.zip` またはディレクトリ）からインストール

```bash
# ビルド済みの mozc.zip から導入（mozc.zip 内の tmp/icons.zip は自動で無視されます）
./scripts/linux/mozc_install.sh install --archive src/bazel-bin/unix/mozc.zip

# ビルド済み成果物をまとめたディレクトリから導入（usr/・bazel-bin・フラット配置を自動判別）
./scripts/linux/mozc_install.sh install --archive /path/to/artifacts-dir
```

### 健全性検証（`verify`）

カスタム導入マニフェスト（`/var/lib/mozc-custom-linux/metadata.env`・`manifest.tsv`）と SHA-256 整合性、必須バイナリ・共有ライブラリ・設定ファイルの存在・権限・タイムスタンプ、`ldd` の依存解決、`fcitx5-mozc.so` の `fcitx_addon_factory_instance` シンボル、Fcitx5 アドオン設定および `fcitx5-remote -m mozc` による認識状態、関連プロセス状態を検証します。

```bash
./scripts/linux/mozc_install.sh verify
./scripts/linux/mozc_install.sh verify --target package
./scripts/linux/mozc_install.sh verify --target ibus
```

### アンインストール（`uninstall`）

`/var/lib/mozc-custom-linux/manifest.tsv` に基づき、初回導入時にバックアップした既存システムファイルを原子復元し、カスタム導入で新規作成したファイルおよび管理ディレクトリを削除します。マニフェストが存在しない場合は既存の apt パッケージを誤削除しないよう安全にスキップします。ユーザーデータ（`~/.config/mozc`, `$XDG_CONFIG_HOME/mozc`, `~/.mozc`）は既定で保持されます。

```bash
# カスタム導入分のみ復元・削除（ユーザーデータは保持）
./scripts/linux/mozc_install.sh uninstall

# ユーザーデータも削除（確認プロンプトあり。-y/--yes でスキップ）
./scripts/linux/mozc_install.sh uninstall --purge-user-data

# 実行予定の復元・削除コマンドの確認のみ
./scripts/linux/mozc_install.sh uninstall --dry-run
```

### ユニットテスト

```bash
./scripts/linux/mozc_install_test.sh
```

## オプション一覧

| サブコマンド | オプション | 説明 |
| --- | --- | --- |
| `doctor` | `--mode all\|build\|ci` | 前提ツール・環境の診断範囲（既定: `all`） |
| `install` | `--target fcitx5\|ibus\|package` | 導入対象セット（既定: `fcitx5`） |
| `install` | `--from-ci` | GitHub Actions（`linux.yaml`）の最新成功 run から成果物を取得して導入 |
| `install` | `--branch <BRANCH>` | `--from-ci` 時の対象ブランチ（既定: 現在の Git ブランチ、`--run-id` と排他） |
| `install` | `--run-id <ID>` | `--from-ci` 時の GitHub Actions Run ID（数値のみ） |
| `install` | `--artifact <NAME>` | `--from-ci` 時の artifact 名を明示指定（複数回またはカンマ区切り可） |
| `install` | `--archive <PATH>` | 既存のローカルビルド成果物（`.zip` ファイルまたはディレクトリ）から導入 |
| `install` | `--no-sframe` | ローカルビルド時に `--config no_sframe` を追加（GCC 15+ / LLD 19+ 向け） |
| `install` | `--no-restart` | `mozc_server` 停止および `fcitx5 -r -d` 再起動をスキップ |
| `install` | `--dry-run` | 実行予定のコマンド・配置計画のみ表示（システム変更なし） |
| `install` | `-y`, `--yes` | 確認プロンプトをスキップ |
| `verify` | `--target fcitx5\|ibus\|package` | 検証対象セット（既定: マニフェスト記録値、未導入時は `fcitx5`） |
| `uninstall` | `--purge-user-data` | ユーザーデータ（`~/.config/mozc`, `$XDG_CONFIG_HOME/mozc`, `~/.mozc`）も削除 |
| `uninstall` | `--no-restart` | プロセス停止および Fcitx5 再起動をスキップ |
| `uninstall` | `--dry-run` | 実行予定の復元・削除コマンドのみ表示 |
| `uninstall` | `-y`, `--yes` | 確認プロンプトをスキップ |
| 共通 | `-h`, `--help` | ヘルプメッセージを表示 |

## 注意事項

- **Fcitx5 プラグイン・GNOME Shell 拡張の再読み込み**: `fcitx5-remote -r` は設定リロードのみで `.so` を再読み込みしません。本スクリプトは GUI セッション（`DISPLAY` または `WAYLAND_DISPLAY` が設定されている環境）で `fcitx5 -r -d` を自動実行しますが、Wayland 環境で GNOME Shell 拡張（`mozc-floating-preedit@mozc-custom-linux`）を初回導入・更新した場合やセッション状態によっては、反映に一度ログアウト・再ログインが必要になる場合があります。
- **ヘッドレス / SSH 環境での実行**: GUI セッションや D-Bus に接続できない環境では、`install` 時の Fcitx5 再起動や `verify` 時の `fcitx5-remote` ライブ確認は自動でスキップ／警告表示になります。デスクトップセッションに戻ってから `fcitx5 -r -d` を実行してください。
- **Ubuntu の `apt upgrade` との兼ね合い**: 本スクリプトは `/usr/lib/mozc/*` や `/usr/lib/<multiarch>/fcitx5/fcitx5-mozc.so` を置換します。Ubuntu 側の `apt upgrade` で `fcitx5-mozc` / `mozc-server` パッケージが更新されるとカスタムバイナリが上書きされるため、`verify` で SHA-256 不一致の警告が表示された場合は再度 `install` を実行してください。
- **2 回目以降の再インストールとバックアップ保護**: `/var/lib/mozc-custom-linux/backup/` に既にバックアップがあるファイルは再インストール時に上書きされません（初回のオリジナルシステムファイルが保持されます）。
- **一時ディレクトリの自動削除**: `--from-ci` / `--archive` / `--target package` で使用する一時展開ディレクトリ（プロジェクト内の `tmp/linux-install-<run_id>/` 等）は、処理終了時（エラー時含む）に自動で削除されます。
