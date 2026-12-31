# mozc-custom-linux

[![Linux](https://github.com/llongmane584/mozc-custom-linux/actions/workflows/linux.yaml/badge.svg)](https://github.com/llongmane584/mozc-custom-linux/actions/workflows/linux.yaml)

[google/mozc](https://github.com/google/mozc) および [llongmane584/mozc-custom](https://github.com/llongmane584/mozc-custom) / [llongmane584/mozc-custom-win](https://github.com/llongmane584/mozc-custom-win) をベースにした、Linux（Ubuntu / Fcitx5 中心）向け個人カスタマイズ用の Mozc リポジトリです。

> Mozc は [Google 日本語入力](http://www.google.com/intl/ja/ime/) に由来する OSS プロジェクトであり、Google の公式サポート対象ではありません。

## 主なカスタマイズ機能

- **境界記号正規化**: 括弧や句読点などの記号に囲まれた語句でも変換・予測履歴学習が途切れないようにします。対象記号は `~/.config/mozc/ignore_boundary_symbols.txt` で再ビルド不要にカスタマイズできます。詳細は [Configurable Boundary Symbol Normalization](docs/custom_boundary_symbols.md) を参照してください。
- **Fcitx5 Mozc クライアント統合**: [fcitx/mozc](https://github.com/fcitx/mozc) 由来の Fcitx5 クライアント（`src/unix/fcitx5/`）を取り込み、Bazel で `fcitx5-mozc.so` をビルド・CI 統合しています。
- **Fcitx5 フローティング変換表示（Preedit ウィンドウ）とステータスエリアメニュー切替**: ターミナルや IDE 内蔵ターミナル上の TUI（`agy` CLI、`claude code` 等）でも文節境界・選択状態・カーソル位置・変換候補を明確に表示します（GNOME 環境では専用 GNOME Shell オーバーレイ拡張 `mozc-floating-preedit@mozc-custom-linux` を自動利用し、非 GNOME 環境では Fcitx5 標準パネルへフォールバック）。ステータスエリアメニューおよび `~/.config/mozc/preedit_window_config.txt` からモード（`自動` / `常に表示` / `オフ`）と対象アプリを切替可能です。詳細は [Linux フローティング変換表示ガイド](docs/linux_floating_preedit_window.md) を参照してください。
- **Linux 向けインストール・管理スクリプト**: `scripts/linux/mozc_install.sh` により、環境診断（`doctor`）・ローカルビルド／CI 成果物／アーカイブからのインストール（バックアップ・原子置換・GNOME Shell 拡張導入・Fcitx5 再起動付き）・健全性検証（`verify`）・安全な復元アンインストール（`uninstall`）を一貫して行えます。詳細は [Linux Mozc インストール・管理スクリプト](scripts/linux/README.md) を参照してください。

## 主な構成・方針

- **対象環境**: Linux（Ubuntu 26.04 LTS x86_64）上の **Fcitx5** 利用を主対象としつつ、上流の Linux パッケージ（`mozc.zip`: `mozc_server`, `mozc_tool`, `mozc_renderer`, `ibus-engine-mozc`, `mozc_emacs_helper` 等）のビルド・テストを維持します。
- **既存カスタマイズ**: `mozc-custom` / `mozc-custom-win` から引き継いだ境界記号正規化などの独自機能・テストを維持します。
- **差分管理**: 上流 `google/mozc` および macOS / Windows 版との差分管理・マージコンフリクト回避のため、既存の `scripts/mac/`・`scripts/win/`・`src/mac/`・`src/win32/` は保持し、Linux 向けスクリプト・ドキュメントは独立したディレクトリへ配置していく方針です。
- **CI 運用**: ビルド・テスト・Lint はすべてローカル実行を基本とし、GitHub Actions は原則実行しません。`.github/workflows/*.yaml` はすべて手動実行（`workflow_dispatch`）のみとし、どうしてもリモート成果物取得等が必要な場合だけ最小限のジョブを手動実行する方針です。

## 前提環境（Ubuntu 26.04 LTS x86_64）

- **OS**: Ubuntu 26.04 LTS（x86_64）
- **C++ ツールチェインおよび基本ビルドツール**:
  - `build-essential`（GCC 15 / G++ / GNU `ld`）、`pkg-config`、`cmake`
- **上流 Linux パッケージ（`mozc.zip`）ビルド用開発パッケージ**:
  - `libibus-1.0-dev`
  - `qt6-base-dev`（`Qt6Core` / `Qt6Gui` / `Qt6Widgets` および `moc` / `uic` / `rcc`）
- **Fcitx5 クライアントビルド向け開発パッケージ**:
  - `fcitx5-modules-dev`、`libfcitx5core-dev`、`libfcitx5utils-dev`、`libfcitx5config-dev`
- **[Bazelisk](https://github.com/bazelbuild/bazelisk)**: `src/.bazeliskrc` で指定された Bazel バージョン（現在 `9.0.2`）を自動取得します
- **GitHub Actions 成果物を利用する場合**: [GitHub CLI (`gh`)](https://cli.github.com/)

### 依存パッケージおよび Bazelisk の導入例

```bash
# 必須開発パッケージの導入
sudo apt-get update
sudo apt-get install -y \
  build-essential \
  pkg-config \
  libibus-1.0-dev \
  qt6-base-dev \
  fcitx5-modules-dev \
  libfcitx5core-dev \
  libfcitx5utils-dev \
  libfcitx5config-dev

# Bazelisk の導入例（~/.local/bin が PATH に含まれている場合）
mkdir -p ~/.local/bin
curl -fsSL -o ~/.local/bin/bazelisk \
  https://github.com/bazelbuild/bazelisk/releases/latest/download/bazelisk-linux-amd64
chmod +x ~/.local/bin/bazelisk
```

## ローカルビルド手順（Linux）

```bash
git clone https://github.com/llongmane584/mozc-custom-linux.git
cd mozc-custom-linux/src

# 上流 Linux パッケージ（mozc.zip）のリリースビルド
bazelisk build package --config release_build

# Fcitx5 Mozc クライアント（fcitx5-mozc.so）のリリースビルド
bazelisk build //unix/fcitx5:fcitx5-mozc.so --config release_build
```

ビルドが成功すると以下の成果物が生成されます。

- `src/bazel-bin/unix/fcitx5/fcitx5-mozc.so`（Fcitx5 Mozc プラグイン。設定ファイルは `src/unix/fcitx5/mozc-addon.conf` / `src/unix/fcitx5/mozc.conf`）
- `src/bazel-bin/unix/mozc.zip`（上流 Linux パッケージ。アーカイブには主に以下のファイルが含まれます）
  - `usr/lib/mozc/mozc_server`
  - `usr/lib/mozc/mozc_tool`
  - `usr/lib/mozc/mozc_renderer`
  - `usr/lib/ibus-mozc/ibus-engine-mozc`
  - `usr/share/ibus/component/mozc.xml`
  - `usr/bin/mozc_emacs_helper` / `usr/share/emacs/site-lisp/emacs-mozc/mozc.el`
  - `usr/share/icons/mozc/...` / `usr/share/ibus-mozc/...`

### ローカルビルド時の注意点（Ubuntu 26.04 検証メモ）

- **GCC 15 + リンカの `.sframe` 問題（`--config no_sframe`）**: Ubuntu 26.04.1 LTS の標準ツールチェイン（GCC 15.2.0 + GNU `ld`）では、`--config no_sframe` なしで `bazelisk build package --config release_build` およびユニットテストが正常に完了します。GCC 15+ と LLD 19+ を組み合わせた環境で `relocation refers to a discarded section` エラーが出る場合は、`--config no_sframe` を付与してください（[docs/build_mozc_for_linux.md](docs/build_mozc_for_linux.md) 参照）。
- **Android 関連環境変数**: `ANDROID_NDK_HOME` や `ANDROID_HOME` に無効なパスが設定されていると Bazel のリポジトリ設定で失敗する場合があります。不要な Android 環境変数が設定されている場合は `ANDROID_NDK_HOME=` のように空にして実行してください（`.github/workflows/linux.yaml` 参照）。
- **Bazel バージョンとキャッシュ**: `bazelisk` は `src/.bazeliskrc` に記載された Bazel バージョン（現在 `9.0.2`）を自動取得します。開発パッケージの追加・更新後にキャッシュ不整合が起きた場合は `bazelisk clean --expunge` を実行してください。
- **ビルド時の既知の警告**: Bazel 9 + Python 3.14 / GCC 15 環境では、`rules_python` の `__init__.py` 自動生成警告、Python スクリプトの `codecs.open()` DeprecationWarning、一部コードの非推奨属性警告が出力されますが、ビルドおよびテスト結果には影響しません。

## テスト実行（Linux）

```bash
cd src

# 境界記号正規化・フローティング変換表示・レンダラー・Linux 関連ターゲットの主要テストを実行
ANDROID_NDK_HOME= bazelisk test --test_output=errors \
  //unix/base/... \
  //unix/fcitx5/... \
  //config:boundary_symbol_config_test \
  //rewriter:user_segment_history_rewriter_test \
  //prediction:user_history_predictor_test \
  //renderer:window_util_test \
  //renderer/qt:qt_build_test \
  //unix/ibus:all \
  //session:session_handler_test \
  //client:client_impl_test

# Linux インストール・管理スクリプトのユニットテスト
cd .. && ./scripts/linux/mozc_install_test.sh
```

全テストを実行する場合は上流 CI（`.github/workflows/linux.yaml`）と同様に以下を使用します。

```bash
bazelisk test ... -c dbg --build_tests_only --test_output=errors
```

## Lint チェック（ローカル実行）

`BUILD.bazel` / `MODULE.bazel` のフォーマット確認（`buildifier`）は GitHub Actions ではなくローカルで実行します。

```bash
cd src
go run github.com/bazelbuild/buildtools/buildifier@latest --mode=diff -r .
```

## GitHub Actions（原則実行しない・必要最小限のみ手動実行）

ビルド・テスト・Lint はローカル環境で完結させる方針のため、**GitHub Actions は基本的に実行しません**。全ワークフローは自動トリガーを持たず `workflow_dispatch` のみとしています。

どうしても GitHub Actions 上での成果物ビルド（`mozc.zip` / `fcitx5-mozc`）などが必要な場合のみ、最小限のジョブを手動実行してください。`linux.yaml` はデフォルトで `build` ジョブのみ実行し、重い全テスト（`test` ジョブ）は実行しません。

```bash
# 成果物ビルドのみ（run_build=true, run_tests=false）
gh workflow run linux.yaml --ref <BRANCH>

# どうしてもリモートで全テストが必要な場合のみ
gh workflow run linux.yaml --ref <BRANCH> -f run_build=false -f run_tests=true
```

## Upstream（`google/mozc`）との同期

```bash
# 初回のみ upstream リモートを追加
git remote add upstream https://github.com/google/mozc.git

# 上流の最新変更を取得して取り込む
git fetch upstream
git merge upstream/master
```

## ドキュメント

### カスタマイズ・他 OS 運用ドキュメント

- [Configurable Boundary Symbol Normalization](docs/custom_boundary_symbols.md)
- [Linux フローティング変換表示ガイド](docs/linux_floating_preedit_window.md)
- [Linux Mozc インストール・管理スクリプト](scripts/linux/README.md)
- [macOS フローティング変換表示ガイド](docs/mac_floating_preedit_window.md)
- [Windows フローティング変換表示ガイド](docs/win_floating_preedit_window.md)
- [Windows Mozc インストール・管理スクリプト](scripts/win/README.md)

### 上流ドキュメント

- [How to build Mozc for Linux](docs/build_mozc_for_linux.md)
- [How to build Mozc for macOS](docs/build_mozc_in_osx.md)
- [How to build Mozc for Windows](docs/build_mozc_in_windows.md)
- [How to build Mozc for Android](docs/build_mozc_for_android.md)
- [About Branding](docs/about_branding.md)
- [Vocabulary Policy](VOCABULARY_POLICY.md)
- [Release History](docs/release_history.md)

## License

Copyright 2010-2026 Google LLC

Google によって記述された Mozc のコードは [BSD 3-Clause License](LICENSE) のもとで公開されています。
[src/third_party](src/third_party) 配下のサードパーティコードについては各サブディレクトリの著作権表記を参照してください。また、`src/third_party` 外にも以下のサードパーティデータが含まれます。

- [src/unix/fcitx5/](src/unix/fcitx5): [fcitx/mozc](https://github.com/fcitx/mozc) 由来。ファイル単位で BSD 3-Clause License および GNU Lesser General Public License v2.1+ (LGPL-2.1-or-later / 一部ファイル表記は LGPL v2 or later) が適用されています（各ソースファイルの著作権・ライセンス表記を参照してください）
- [src/data/dictionary_oss/](src/data/dictionary_oss): 複合ライセンス（[src/data/dictionary_oss/README.txt](src/data/dictionary_oss/README.txt) を参照）
- [src/data/test/dictionary/](src/data/test/dictionary): [src/data/dictionary_oss/](src/data/dictionary_oss) と同一
- [src/data/test/stress_test/](src/data/test/stress_test): Public Domain（[src/data/test/stress_test/sentences.txt](src/data/test/stress_test/sentences.txt) のコメントを参照）
