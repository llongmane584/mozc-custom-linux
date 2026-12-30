# Windows Mozc インストール・管理スクリプト

`scripts/win/mozc_install.ps1` は、Windows 10（1809 以降）/ Windows 11（64-bit）上で `mozc-custom-win` のビルド／CI 取得・インストール・検証・アンインストールを一貫して行うための PowerShell CLI です。

- Windows PowerShell 5.1 および PowerShell 7（`pwsh`）の双方で追加モジュールなしに動作
- 既定の MSI インストール／アンインストールは進捗バー表示・対話なし（`msiexec /i ... /qb /norestart`、`/x ... /qb /norestart`）で実行し、非管理者シェルからの実行時は UAC 昇格プロンプトを自動で表示
- PowerShell の実行ポリシー（ExecutionPolicy）によりスクリプト実行が制限されている場合は、`-ExecutionPolicy Bypass` 付きで呼び出すか、`Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` を設定してください

## 使い方

以下の例では `.\scripts\win\mozc_install.ps1` を直接呼び出しています。実行ポリシーを既定のまま一時実行する場合は `powershell -ExecutionPolicy Bypass -File .\scripts\win\mozc_install.ps1 ...`（または `pwsh -File ...`）に置き換えてください。

### 環境診断（`doctor`）

```powershell
.\scripts\win\mozc_install.ps1 doctor
.\scripts\win\mozc_install.ps1 doctor -Mode build
.\scripts\win\mozc_install.ps1 doctor -Mode ci
```

Windows バージョン・開発者モード・Visual Studio 2022 / 2026（`vswhere.exe` / `BAZEL_VC`）・C++ ATL・Windows SDK・Python（3.12+ / 3.14+ 推奨表示）・`.NET`・Bazelisk・既存 `src/third_party/qt`・`gh` 認証状態を診断します。

### インストール（`install`）

#### 1. ローカルビルドしてインストール（既定）

`update_deps.py`・`build_qt.py --release --confirm_license`・`bazelisk build package --config release_build` を順に実行し、生成された `src/bazel-bin/win32/installer/Mozc64.msi` を導入します。既存の `src/third_party/qt/bin/Qt6Core.dll` がターゲットアーキテクチャと一致する場合や `MOZC_QT_PATH` が設定されている場合は Qt ビルドを再利用してスキップします。また、Bazel 実行時は `ANDROID_HOME` / `ANDROID_SDK_ROOT` / `ANDROID_NDK_HOME` を一時クリアします。

```powershell
# ホストアーキテクチャでビルド＆インストール
.\scripts\win\mozc_install.ps1 install

# x64 を明示指定してクリーン再インストール
.\scripts\win\mozc_install.ps1 install -Arch x64 -Clean

# Universal インストーラーをビルド
.\scripts\win\mozc_install.ps1 install -Arch universal

# Qt を強制再ビルド
.\scripts\win\mozc_install.ps1 install -RebuildQt

# 実行予定コマンドの確認のみ（システム変更なし）
.\scripts\win\mozc_install.ps1 install -DryRun
```

#### 2. GitHub Actions（`windows.yaml`）の成果物からインストール

`windows.yaml` は手動実行（`workflow_dispatch`）のみです。成果物が必要なときは、対象ブランチを push してから手動で実行し、成功を待ってからインストールしてください。

```powershell
# 対象ブランチの CI を手動で実行
gh workflow run windows.yaml --ref <BRANCH>

# 現在の Git ブランチの最新成功 run からホスト向け MSI を自動選択してインストール
.\scripts\win\mozc_install.ps1 install -FromCi

# ブランチ・Run ID・Artifact 名を指定
.\scripts\win\mozc_install.ps1 install -FromCi -Branch main
.\scripts\win\mozc_install.ps1 install -FromCi -RunId 123456789
.\scripts\win\mozc_install.ps1 install -FromCi -RunId 123456789 -Artifact Mozc64_universal.msi
```

#### 3. 既存のローカル `.msi` からインストール

```powershell
.\scripts\win\mozc_install.ps1 install -Msi .\src\bazel-bin\win32\installer\Mozc64.msi
```

### 健全性検証（`verify`）

MSI 登録情報、配置済みバイナリ（`mozc_server.exe` / `mozc_renderer.exe` / `mozc_broker.exe` / `mozc_tool.exe` / `mozc_cache_service.exe` / `mozc_tip32.dll` / `mozc_tip64*.dll`）、ファイル・MSI バージョン、TSF COM サーバー（64-bit / 32-bit）および LanguageProfile 登録、`MozcCacheService` サービス、実行中プロセスの状態を検証します。

```powershell
.\scripts\win\mozc_install.ps1 verify
```

### アンインストール（`uninstall`）

登録済みの Mozc MSI をアンインストールします。ユーザー辞書・設定（`%USERPROFILE%\AppData\LocalLow\Mozc`）は既定で保持されます。

```powershell
# Mozc 本体のみアンインストール（ユーザーデータは保持）
.\scripts\win\mozc_install.ps1 uninstall

# ユーザーデータも削除（確認プロンプトあり。-Yes / -y でスキップ）
.\scripts\win\mozc_install.ps1 uninstall -PurgeUserData

# 実行予定コマンドの確認のみ
.\scripts\win\mozc_install.ps1 uninstall -DryRun
```

### ユニットテスト

追加モジュール不要で Windows PowerShell 5.1 / PowerShell 7 の双方から実行できます。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\win\mozc_install.Tests.ps1
pwsh -NoProfile -File .\scripts\win\mozc_install.Tests.ps1
```

## オプション一覧

| サブコマンド | オプション | 説明 |
| --- | --- | --- |
| `install` | `-Arch host\|x64\|arm64\|universal` | ローカルビルドの対象アーキテクチャ（既定: `host`） |
| `install` | `-RebuildQt` | 既存の `src/third_party/qt` を再利用せず Qt を再ビルド |
| `install` | `-FromCi` | GitHub Actions（`windows.yaml`）の成功済み `.msi` を取得 |
| `install` | `-Branch <BRANCH>` | `-FromCi` 時の対象ブランチ（既定: 現在の Git ブランチ） |
| `install` | `-RunId <ID>` | `-FromCi` 時の GitHub Actions Run ID を指定 |
| `install` | `-Artifact <NAME>` | `-FromCi` 時の artifact 名を明示指定 |
| `install` | `-Msi <PATH>` | 既存のローカル `.msi` ファイルを指定 |
| `install` | `-Clean` | インストール前に既存の Mozc MSI をアンインストール（ユーザーデータ保持） |
| `install` | `-DryRun` | 実行予定のコマンド・手順のみ表示 |
| `install` | `-Yes`, `-y` | 確認プロンプトをスキップ |
| `uninstall` | `-PurgeUserData` | ユーザーデータ（`%USERPROFILE%\AppData\LocalLow\Mozc` 等）も削除 |
| `uninstall` | `-DryRun` | 実行予定のコマンド・手順のみ表示 |
| `uninstall` | `-Yes`, `-y` | 確認プロンプトをスキップ |
| `verify` | （なし） | インストール済み Mozc の健全性チェック |
| `doctor` | `-Mode all\|build\|ci` | 前提ツール・環境の診断範囲（既定: `all`） |

## 注意事項

- MSI のインストール／アンインストールが終了コード `3010` を返した場合は処理自体は成功しており、保留中のファイル更新を完了するために Windows の再起動が推奨されます。
- 初回導入直後にタスクバーの IME 一覧へ Mozc が即時反映されない場合は、一度 Windows からサインアウトしてサインインし直すか、対象アプリを再起動してください。
- CI 成果物の一時展開にはプロジェクト内の `tmp/win-install-<run_id>/` を使用し、処理終了時（エラー時含む）に自動で削除します。
