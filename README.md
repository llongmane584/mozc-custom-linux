# mozc-custom-win

[![Windows](https://github.com/llongmane584/mozc-custom-win/actions/workflows/windows.yaml/badge.svg)](https://github.com/llongmane584/mozc-custom-win/actions/workflows/windows.yaml)

[google/mozc](https://github.com/google/mozc) および [llongmane584/mozc-custom](https://github.com/llongmane584/mozc-custom) をベースにした、Windows 向け個人カスタマイズ用の Mozc リポジトリです。

> Mozc は [Google 日本語入力](http://www.google.com/intl/ja/ime/) に由来する OSS プロジェクトであり、Google の公式サポート対象ではありません。

## 主なカスタマイズ機能

- **フローティング変換表示（Preedit ウィンドウ）**: Windows Terminal や IDE 内蔵ターミナル上の TUI / CLI ツールでも文節境界・選択中ハイライト・入力中キャレットを視認できるよう、補助オーバーレイを表示します。タスクバーの IME 右クリックメニューから即時切替（`自動` / `常に表示` / `オフ` / 現在アプリの対象トグル）でき、AppContainer 環境でも永続化されます。詳細は [Windows フローティング変換表示ガイド](docs/win_floating_preedit_window.md) を参照してください。
- **境界記号正規化**: 括弧や句読点などの記号に囲まれた語句でも変換・予測履歴学習が途切れないようにします。対象記号は `%USERPROFILE%\AppData\LocalLow\Mozc\ignore_boundary_symbols.txt` で再ビルド不要にカスタマイズできます。詳細は [Configurable Boundary Symbol Normalization](docs/custom_boundary_symbols.md) を参照してください。
- **Windows 管理スクリプト**: 環境診断・ビルド・CI 成果物取得・インストール・健全性検証・アンインストールを一貫して行う PowerShell CLI を提供しています。詳細は [Windows Mozc インストール・管理スクリプト](scripts/win/README.md) を参照してください。

## 主な構成・方針

- **対象環境**: Windows 10 / 11（64-bit x64）向け `Mozc64.msi` のビルド・検証・導入を主対象とします（ARM64 クロスビルドは既定対象外）。
- **既存カスタマイズ**: `mozc-custom` から引き継いだ境界記号正規化などの独自機能・テストを維持します。
- **差分管理**: 上流 `google/mozc` および `mozc-custom` との差分管理・マージコンフリクト回避のため、`scripts/mac/` や `src/mac/` などの既存ファイルは保持し、Windows 向けスクリプト・ドキュメントは独立したディレクトリへ配置していく方針です。
- **CI 運用**: `.github/workflows/*.yaml` はすべて手動実行（`workflow_dispatch`）のみとしています。

## 前提環境（Windows x64）

- **OS**: Windows 10 / 11（64-bit x64）
- **Windows 開発者モード**: 有効化が必要（`src/.bazelrc` の `--windows_enable_symlinks` を非管理者シェルで動作させるため）
- **Visual Studio 2022** または **Visual Studio Build Tools 2026**（v18）の以下コンポーネント:
  - Windows 11 SDK
  - MSVC C++ x64/x86 ビルドツール（最新）
  - **C++ ATL**（x86 および x64、`Microsoft.VisualStudio.Component.VC.ATL`）
  - CMake（Visual Studio 同梱版で可）
- **Python 3.12 以降**（**3.14 以降推奨**: `update_deps.py` で LLVM の Zstandard 版約 276 MB を利用でき、`.tar.xz` 版約 901 MB より高速に展開できます）
- **`.NET 6` 以降**（`dotnet` コマンド）
- **[Bazelisk](https://github.com/bazelbuild/bazelisk)**（`winget install --id Bazel.Bazelisk` 等）
- **GitHub Actions 成果物を利用する場合**: [GitHub CLI (`gh`)](https://cli.github.com/)

## インストール・管理（推奨: 管理スクリプト）

Windows 10（1809 以降）/ Windows 11（64-bit x64）では、`scripts/win/mozc_install.ps1` で環境診断・ビルド／CI 取得・インストール・検証・アンインストールを一括実行できます。

```powershell
# 前提環境の診断
.\scripts\win\mozc_install.ps1 doctor

# ローカルビルドしてインストール（既存の Qt が一致する場合は再利用）
.\scripts\win\mozc_install.ps1 install

# GitHub Actions の最新成功ビルドからインストール
.\scripts\win\mozc_install.ps1 install -FromCi

# 導入状態の健全性チェック
.\scripts\win\mozc_install.ps1 verify

# アンインストール（既定でユーザー辞書・設定は保持）
.\scripts\win\mozc_install.ps1 uninstall
```

詳細なオプションは [scripts/win/README.md](scripts/win/README.md) を参照してください。

## ローカルビルド手順（手動実行・Windows x64）

```powershell
git clone https://github.com/llongmane584/mozc-custom-win.git
cd mozc-custom-win\src

# 1. ビルド依存（Qt ソース / LLVM / MSYS2 / Ninja / .NET tools）の取得
python build_tools/update_deps.py

# 2. Qt 6.9.1 リリースビルド
python build_tools/build_qt.py --release --confirm_license

# 3. Mozc64.msi のリリースビルド
bazelisk build package --config release_build
```

ビルドが成功すると `src/bazel-bin/win32/installer/Mozc64.msi` が生成されます。インストールは以下で起動できます。

```powershell
python build_tools/open.py bazel-bin/win32/installer/Mozc64.msi
```

### ローカルビルド時の注意点

- **Visual Studio Build Tools 2026 の自動検出**: `src/bazel/bazel_wrapper/bazel.bat` が `python build_tools/vs_util.py` 経由で `BAZEL_VC` を自動設定します（VS 2022 があれば優先、なければ VS 2026 を検出）。PATH 上で `python` コマンドが実行できることを確認してください。自動検出できない場合のみ `BAZEL_VC` を明示設定してください。
- **C++ ATL の不足**: Build Tools の既定ワークロードでは C++ ATL が入らない場合があります。未導入の場合は Visual Studio Installer で `Microsoft.VisualStudio.Component.VC.ATL` を追加してください。
- **Windows 開発者モード**: 無効のままだと Bazel のシンボリックリンク作成で権限エラーになります。「設定」→「システム」→「開発者向け」→「開発者モード」をオンにしてください。
- **Android 関連環境変数**: `ANDROID_NDK_HOME` 等に無効なパスが設定されている場合は空にしてビルドしてください（`.github/workflows/windows.yaml` 参照）。
- **Bazelisk の PATH 反映**: `winget install --id Bazel.Bazelisk` 直後は現在のシェルへ PATH が反映されない場合があります。新しいターミナルを開き直してから実行してください。
- **日本語版 Visual Studio での警告**: 日本語ロケール環境では Bazel が `/showIncludes` の出力を解釈できずヘッダープルーニング無効の警告が出ます。ビルド自体は成功しますが、インクリメンタルビルドを高速化したい場合は Visual Studio に英語言語パックを追加して `bazelisk sync --configure` を実行してください。

## テスト実行（Windows）

```powershell
# 管理スクリプトの PowerShell ユニットテスト
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\win\mozc_install.Tests.ps1

cd src

# 主要テストの実行（境界記号正規化・フローティング変換表示・TSF メニュー）
bazelisk test `
  //config:boundary_symbol_config_test `
  //rewriter:user_segment_history_rewriter_test `
  //win32/base:preedit_window_config_test `
  //renderer:window_util_test `
  //renderer/win32:preedit_layout_test `
  //renderer/win32:win32_renderer_util_test `
  //win32/tip:tip_preedit_window_util_test `
  //win32/tip:tip_lang_bar_test `
  //session:session_handler_test `
  //client:client_impl_test

# nowin タグ付きテストを明示実行する場合
bazelisk test //prediction:user_history_predictor_test `
  --build_tag_filters= --test_tag_filters=
```

> `//prediction:user_history_predictor_test` は上流 `src/prediction/BUILD.bazel` で `tags = ["nowin"]` が付与されているため、Windows 上で明示検証する場合はタグフィルタを解除して実行します。

## GitHub Actions（手動実行）

すべてのワークフローは `workflow_dispatch` のみで起動します。CI ビルドが必要な場合は対象ブランチを push したうえで手動実行してください。

```powershell
gh workflow run windows.yaml --ref <BRANCH>
```

## Upstream（`google/mozc`）との同期

```powershell
# 初回のみ upstream リモートを追加
git remote add upstream https://github.com/google/mozc.git

# 上流の最新変更を取得して取り込む
git fetch upstream
git merge upstream/master
```

## ドキュメント

### カスタマイズ・Windows 運用ドキュメント

- [Windows フローティング変換表示ガイド](docs/win_floating_preedit_window.md)
- [Configurable Boundary Symbol Normalization](docs/custom_boundary_symbols.md)
- [Windows Mozc インストール・管理スクリプト](scripts/win/README.md)
- [macOS フローティング変換表示ガイド](docs/mac_floating_preedit_window.md)

### 上流ドキュメント

- [How to build Mozc for Windows](docs/build_mozc_in_windows.md)
- [How to build Mozc for macOS](docs/build_mozc_in_osx.md)
- [How to build Mozc for Linux](docs/build_mozc_for_linux.md)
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
