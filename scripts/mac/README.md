# macOS Mozc インストール・管理スクリプト

`scripts/mac/mozc_install.sh` は、macOS 上で `mozc-custom` のビルド／取得・インストール・反映・検証・アンインストールを一貫して行うためのシェルスクリプト CLI です。

- macOS 標準の Zsh（`/bin/zsh`）および macOS 標準ツールのみで動作（ホストへの Python 導入不要）
- ローカルビルド時の upstream 補助スクリプト（`update_deps.py` / `build_qt.py`）は、`src/MODULE.bazel` に定義された Bazel の hermetic Python toolchain（`@rules_python//python/bin:python`）経由で自動実行
- `root`（`sudo ./scripts/mac/mozc_install.sh ...`）での直接実行は禁止（必要な特権コマンドのみ内部で `sudo` を呼び出します）

## 使い方

### 環境診断（`doctor`）

```bash
./scripts/mac/mozc_install.sh doctor
./scripts/mac/mozc_install.sh doctor --mode build
./scripts/mac/mozc_install.sh doctor --mode ci
```

### インストール（`install`）

#### 1. ローカルビルドしてインストール（デフォルト）

`update_deps.py --nondk` により Android NDK の取得をスキップし、デフォルトではホスト CPU 単体（`--arch host`）で Qt および Mozc をビルドします。既存の `src/third_party/qt` がターゲットアーキテクチャを満たす場合や `MOZC_QT_PATH` が設定されている場合は Qt ビルドを再利用してスキップします。

```bash
# ホストアーキテクチャでビルド＆インストール
./scripts/mac/mozc_install.sh install

# Universal Binary をビルドしてクリーン再インストール
./scripts/mac/mozc_install.sh install --arch universal --clean

# Qt を強制再ビルド
./scripts/mac/mozc_install.sh install --rebuild-qt

# 実行予定コマンドの確認のみ（システム変更なし）
./scripts/mac/mozc_install.sh install --dry-run
```

#### 2. GitHub Actions（`macos.yaml`）の成果物からインストール

`macos.yaml` は push では起動しません。成果物が必要なときは、対象ブランチを push してから手動で実行し、成功を待ってからインストールしてください。

```bash
# 対象ブランチの CI を手動で実行
gh workflow run macos.yaml --ref <BRANCH>

# 現在の Git ブランチの最新成功 run から自動選択してインストール
./scripts/mac/mozc_install.sh install --from-ci

# ブランチや run ID、artifact 名を指定
./scripts/mac/mozc_install.sh install --from-ci --branch master
./scripts/mac/mozc_install.sh install --from-ci --run-id 123456789
./scripts/mac/mozc_install.sh install --from-ci --run-id 123456789 --artifact Mozc_universal_binary.pkg
```

#### 3. 既存のローカル `.pkg` からインストール

```bash
./scripts/mac/mozc_install.sh install --pkg path/to/Mozc.pkg
```

### 健全性検証（`verify`）

配置済みファイル、アーキテクチャ（`lipo -archs`）、コード署名（`codesign --verify --deep --strict`）、バージョン（`Info.plist`）、LaunchAgents のロード状態を検証します。

```bash
./scripts/mac/mozc_install.sh verify
```

### アンインストール（`uninstall`）

LaunchAgents の停止・関連プロセス終了のうえシステム配置物とパッケージレシートを削除します。ユーザー辞書・設定・ログはデフォルトで保持されます。

```bash
# システム配置物のみ削除（ユーザーデータは保持）
./scripts/mac/mozc_install.sh uninstall

# ユーザーデータも削除（確認プロンプトあり。-y/--yes でスキップ）
./scripts/mac/mozc_install.sh uninstall --purge-user-data

# 実行予定コマンドの確認のみ
./scripts/mac/mozc_install.sh uninstall --dry-run
```

### ユニットテスト

```bash
./scripts/mac/mozc_install_test.sh
```

## オプション一覧

| サブコマンド | オプション | 説明 |
| --- | --- | --- |
| `install` | `--arch host\|arm64\|x86_64\|universal` | ローカルビルドの対象アーキテクチャ（既定: `host`） |
| `install` | `--rebuild-qt` | 既存の `src/third_party/qt` を再利用せず Qt を再ビルド |
| `install` | `--from-ci` | GitHub Actions（`macos.yaml`）の成功済み `.pkg` を取得 |
| `install` | `--branch <BRANCH>` | `--from-ci` 時の対象ブランチ（既定: 現在の Git ブランチ） |
| `install` | `--run-id <ID>` | `--from-ci` 時の GitHub Actions Run ID を指定 |
| `install` | `--artifact <NAME>` | `--from-ci` 時の artifact 名を明示指定 |
| `install` | `--pkg <PATH>` | 既存のローカル `.pkg` ファイルを指定 |
| `install` | `--clean` | インストール前に既存システム配置物を削除（ユーザーデータ保持） |
| `install` | `--dry-run` | 実行予定のコマンド・手順のみ表示 |
| `install` | `-y`, `--yes` | 確認プロンプトをスキップ |
| `uninstall` | `--purge-user-data` | ユーザーデータ（Application Support / Logs / Preferences）も削除 |
| `uninstall` | `--dry-run` | 実行予定のコマンド・手順のみ表示 |
| `uninstall` | `-y`, `--yes` | 確認プロンプトをスキップ |
| `verify` | （なし） | インストール済み Mozc の健全性チェック |
| `doctor` | `--mode all\|build\|ci` | 前提ツール・環境の診断範囲（既定: `all`） |

## 注意事項

- 初回導入時や macOS の InputMethodKit キャッシュの影響でメニューバーに Mozc が即時反映されない場合は、一度 macOS からログアウトして再ログインしてください。
- CI 成果物の一時展開にはプロジェクト内の `tmp/mac-install-<run_id>/` を使用し、処理終了時（エラー時含む）に自動で削除します。
