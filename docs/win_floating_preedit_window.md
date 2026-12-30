# Windows フローティング変換表示（Preedit ウィンドウ）

Windows Terminal や IDE 内蔵ターミナル上で動作する TUI / CLI ツール（`agy` CLI、`claude code` 等）では、ターミナル側の描画仕様やカーソル制御により、インライン未確定文字列の文節下線・選択中ハイライトが視認しづらくなることがあります。

`mozc-custom-win` では `mozc_renderer.exe` にフローティング未確定文字列（Preedit）ウィンドウを追加し、インライン入力を維持したまま補助オーバーレイとして文節境界・選択状態・カーソル位置を明確に表示します。

## 表示内容

- **選択中の文節（`HIGHLIGHT`）**: 太いアクセント下線＋角丸の背景ハイライト
- **未選択の文節（`UNDERLINE`）**: 細下線＋文節間のギャップによる区切り表示
- **変換前の入力中**: カーソル位置に縦線キャレットを表示
- **長文の水平スクロール**: 最大幅（96 DPI 基準で 720px、DPI に応じてスケール）を超えた場合、選択中文節やキャレットが視認範囲内に収まるよう自動スクロール
- **外観・DPI 追従**: Windows のアプリテーマ（ダーク／ライト）へ自動追従し、Windows 11 では角丸（`DWMWCP_ROUNDSMALL`）を適用。マルチモニタ異 DPI 環境でも表示先モニタの DPI に追従
- **非重複配置・自動反転**: カーソル行および変換候補ウィンドウと重ならないよう上下（縦書き時は左右）に隣接配置し、画面下端付近では上側へ自動反転
- **座標フォールバック**: クライアントがカーソル座標を返せない場合は対象ウィンドウ（または前面ウィンドウ）の下部付近へ配置
- **自動非表示**: フォーカス切替時・IME オフ時・未確定文字列が空のときは自動で非表示

## タスクバー IME メニューからの切替

タスクバーの Mozc アイコン（`あ` / `A`）を右クリックして表示されるメニュー最下部の **「フローティング変換表示（Floating Preedit Window）」** セクションから即時切替できます。

- **自動（ターミナル・IDE）**（既定）: 対象アプリでのみ自動表示
- **常に表示**: すべてのアプリで表示
- **オフ**: 無効化
- **自動モードの対象: `<exe名>`**: `自動` モード選択時のみ有効。現在フォーカス中のアプリを自動モードの対象へ追加／除外（チェック表示で対象状態を表現）

> [!NOTE]
> Windows Terminal などの AppContainer プロセス上からメニューを切り替えた場合でも、`mozc_server` 経由の IPC フォールバックにより設定ファイルへ保存され、アプリや Windows の再起動後も設定が維持されます。

## 既定の対象アプリ（自動モード）

実行ファイル名の大文字・小文字を区別せず判定します。

- **ターミナル / コンソール（14 種）**: `windowsterminal.exe`, `wezterm-gui.exe`, `wezterm.exe`, `alacritty.exe`, `ghostty.exe`, `pwsh.exe`, `powershell.exe`, `cmd.exe`, `conhost.exe`, `mintty.exe`, `hyper.exe`, `tabby.exe`, `rio.exe`, `warp.exe`
- **IDE / 統合ターミナル（7 種）**: `code.exe`, `code - insiders.exe`, `cursor.exe`, `windsurf.exe`, `antigravity.exe`, `studio64.exe`, `zed.exe`

## 設定ファイルによるカスタマイズ

設定は Mozc のユーザープロファイルディレクトリ配下のテキストファイルに保存されます。

- **設定ファイルパス**: `%USERPROFILE%\AppData\LocalLow\Mozc\preedit_window_config.txt`

### 書式

```ini
# 空行および '#' / ';' で始まる行はコメントとして無視されます
mode=auto
additional=myterminal.exe
excluded=powershell.exe
```

- `mode`: `auto`（既定） / `always` / `off`（不明な値は `auto` として扱われます）
- `additional`: 自動モードで追加対象にする実行ファイル名（複数行指定可）
- `excluded`: 自動モードから除外する実行ファイル名（複数行指定可）
- フルパスが記載されている場合もファイル名部分のみを抽出・小文字化して判定します
- 自動モードでの評価優先順位は **`excluded` > `additional` > 既定の対象アプリ** です

### PowerShell からの操作例

```powershell
$configPath = Join-Path $env:USERPROFILE 'AppData\LocalLow\Mozc\preedit_window_config.txt'

# 現在の設定を確認
Get-Content $configPath -ErrorAction SilentlyContinue

# 自動モード + 対象追加・除外を設定
@"
mode=auto
additional=myterminal.exe
excluded=cmd.exe
"@ | Set-Content -Path $configPath -Encoding UTF8

# 設定を既定へリセット
Remove-Item $configPath -ErrorAction SilentlyContinue
```

> [!TIP]
> 設定ファイルを手動で新規作成した場合、AppContainer プロセス（Windows Terminal 等）から読み取るには `ALL APPLICATION PACKAGES` の読み取り権限が必要です。通常はタスクバー IME メニューから一度設定を切り替えることで、権限付与とファイル作成が自動で行われます。
