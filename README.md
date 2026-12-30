# mozc-custom-win

[![Windows](https://github.com/llongmane584/mozc-custom-win/actions/workflows/windows.yaml/badge.svg)](https://github.com/llongmane584/mozc-custom-win/actions/workflows/windows.yaml)

[google/mozc](https://github.com/google/mozc) および [llongmane584/mozc-custom](https://github.com/llongmane584/mozc-custom) をベースにした、Windows 向け個人カスタマイズ用の Mozc リポジトリです。

> Mozc は [Google 日本語入力](http://www.google.com/intl/ja/ime/) に由来する OSS プロジェクトであり、Google の公式サポート対象ではありません。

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

## ローカルビルド手順（Windows x64）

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
- **日本語版 Visual Studio での警告**: 日本語ロケール環境では Bazel が `/showIncludes` の出力を解釈できずヘッダープルーニング無効の警告が出ます。ビルド自体は成功しますが、インクリメンタルビルドを高速化したい場合は Visual Studio に英語言語パックを追加して `bazelisk sync --configure` を実行してください。

## テスト実行（Windows）

```powershell
cd src

# 主要テストの実行
bazelisk test `
  //config:boundary_symbol_config_test `
  //rewriter:user_segment_history_rewriter_test `
  //renderer:window_util_test `
  //renderer/win32:win32_renderer_util_test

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

## 上流ドキュメント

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
