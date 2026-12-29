# mozc-custom

[![macOS](https://github.com/llongmane584/mozc-custom/actions/workflows/macos.yaml/badge.svg)](https://github.com/llongmane584/mozc-custom/actions/workflows/macos.yaml)

[google/mozc](https://github.com/google/mozc) をベースにした、個人カスタマイズ用の Mozc リポジトリです。主な利用・メンテナンス対象は macOS です。

> Mozc は [Google 日本語入力](http://www.google.com/intl/ja/ime/) に由来する OSS プロジェクトであり、Google の公式サポート対象ではありません。

## 主な構成・方針

- `scripts/mac/`: macOS 向けのビルド・CI 取得・インストール・検証・アンインストールを一貫実行するシェルスクリプト CLI（`mozc_install.sh`）とユニットテスト（`mozc_install_test.sh`）
  - macOS 標準の Zsh（`/bin/zsh`）と標準ツールのみで動作（ホスト環境への Python 導入不要）
  - ローカルビルド時は Android NDK の取得をスキップし、デフォルトでホスト CPU 単体ビルドと既存 Qt の再利用を実施
  - upstream 補助スクリプト（`update_deps.py` / `build_qt.py`）は `src/MODULE.bazel` の Bazel hermetic Python 経由で自動実行
- 上流 `google/mozc` とのマージコンフリクトを避けるため、独自スクリプト・ドキュメントは `scripts/mac/` に独立配置しています。

## 前提環境（macOS）

- **OS**: macOS 12.0 以降（arm64 / x86_64）
- **ローカルビルドして導入する場合**:
  - [Xcode.app](https://apps.apple.com/us/app/xcode/id497799835) 16.0 以降（Command Line Tools のみは不可）
  - [Bazelisk](https://github.com/bazelbuild/bazelisk)（`brew install bazelisk`）
  - [CMake](https://cmake.org/) 3.18.4 以降（`brew install cmake`）
  - ホスト側への Python インストールは不要
- **GitHub Actions 成果物から導入する場合**:
  - [GitHub CLI (`gh`)](https://cli.github.com/)（`brew install gh` のうえ `gh auth login` 済み）

事前に環境診断コマンドで前提ツールの状態を確認できます。

```bash
./scripts/mac/mozc_install.sh doctor
```

## インストール手順（macOS）

> `sudo ./scripts/mac/mozc_install.sh ...` のように `root` で直接実行しないでください。必要な特権コマンド（`installer` 等）のみスクリプト内部で `sudo` を呼び出します。

### 1. ローカルビルドしてインストール（デフォルト）

```bash
git clone https://github.com/llongmane584/mozc-custom.git
cd mozc-custom

# ホスト CPU アーキテクチャでビルド＆インストール
./scripts/mac/mozc_install.sh install
```

よく使うオプション:

```bash
# 既存のシステム配置物を削除してからクリーン再インストール（ユーザー辞書・設定は保持）
./scripts/mac/mozc_install.sh install --clean

# Universal Binary（arm64 + x86_64）をビルドしてインストール
./scripts/mac/mozc_install.sh install --arch universal

# 実行予定コマンドの確認のみ（システム変更なし）
./scripts/mac/mozc_install.sh install --dry-run
```

### 2. GitHub Actions（`macos.yaml`）の成果物からインストール

`macos.yaml` は push では起動しません。成果物が必要なときは、対象ブランチを push してから手動で実行し、成功を待ってからインストールしてください。

```bash
# 対象ブランチの CI を手動で実行
gh workflow run macos.yaml --ref <BRANCH>

# 現在の Git ブランチの最新成功 run からホスト向け .pkg を自動取得してインストール
./scripts/mac/mozc_install.sh install --from-ci

# ブランチや Run ID を明示指定
./scripts/mac/mozc_install.sh install --from-ci --branch master
./scripts/mac/mozc_install.sh install --from-ci --run-id <RUN_ID>
```

### 3. 既存のローカル `.pkg` からインストール

```bash
./scripts/mac/mozc_install.sh install --pkg path/to/Mozc.pkg
```

> 初回導入時や macOS の InputMethodKit キャッシュの影響でメニューバーに Mozc が即時反映されない場合は、一度 macOS からログアウトして再ログインしてください。

## 管理・検証・アンインストール

```bash
# 前提ツール・環境診断（--mode all | build | ci）
./scripts/mac/mozc_install.sh doctor

# 配置ファイル・アーキテクチャ・コード署名・バージョン・LaunchAgents を検証
./scripts/mac/mozc_install.sh verify

# アンインストール（ユーザー辞書・設定・ログはデフォルトで保持）
./scripts/mac/mozc_install.sh uninstall

# ユーザーデータも含めて完全削除（確認プロンプトあり）
./scripts/mac/mozc_install.sh uninstall --purge-user-data

# インストールスクリプトのユニットテスト実行
./scripts/mac/mozc_install_test.sh
```

全オプションの詳細は [scripts/mac/README.md](scripts/mac/README.md) を参照してください。

## Upstream（`google/mozc`）との同期

```bash
# 初回のみ upstream リモートを追加
git remote add upstream https://github.com/google/mozc.git

# 上流の最新変更を取得して取り込む
git fetch upstream
git merge upstream/master
```

## 上流ドキュメント

- [How to build Mozc for macOS](docs/build_mozc_in_osx.md)
- [How to build Mozc for Linux](docs/build_mozc_for_linux.md)
- [How to build Mozc for Windows](docs/build_mozc_in_windows.md)
- [How to build Mozc for Android](docs/build_mozc_for_android.md)
- [About Branding](docs/about_branding.md)
- [Vocabulary Policy](VOCABULARY_POLICY.md)
- [Release History](docs/release_history.md)

## License

Copyright 2010-2026 Google LLC

Google によって記述された Mozc のコードは [BSD 3-Clause License](LICENSE) のもとで公開されています。
[src/third_party](src/third_party) 配下のサードパーティコードについては各サブディレクトリの著作権表記を参照してください。また、`src/third_party` 外にも以下のサードパーティデータが含まれます。

- [src/data/dictionary_oss/](src/data/dictionary_oss): 複合ライセンス（[src/data/dictionary_oss/README.txt](src/data/dictionary_oss/README.txt) を参照）
- [src/data/test/dictionary/](src/data/test/dictionary): [src/data/dictionary_oss/](src/data/dictionary_oss) と同一
- [src/data/test/stress_test/](src/data/test/stress_test): Public Domain（[src/data/test/stress_test/sentences.txt](src/data/test/stress_test/sentences.txt) のコメントを参照）
