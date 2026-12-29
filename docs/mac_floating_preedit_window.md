# macOS フローティング変換表示（Preedit ウィンドウ）

ターミナルエミュレータや統合ターミナル上で動作する TUI / CLI ツール（`agy` CLI、`claude code` 等）では、クライアント側の描画仕様やカーソル制御により、インライン未確定文字列（`setMarkedText:`）の文節下線・選択中ハイライトが視認できないことがあります。

`mozc-custom` では `MozcRenderer` にフローティング未確定文字列（Preedit）ウィンドウを追加し、インライン入力を維持したまま補助オーバーレイとして文節境界・選択状態・カーソル位置を明確に表示します。

## 表示内容

- **選択中の文節（`HIGHLIGHT`）**: 太いアクセント下線＋背景ハイライト
- **未選択の文節（`UNDERLINE`）**: 細下線＋文節間のギャップによる区切り表示
- **変換前の入力中**: カーソル位置に縦線キャレットを表示
- **外観**: macOS のダーク／ライト外観へ自動追従。変換候補ウィンドウと重ならないよう上下に隣接配置
- **座標フォールバック**: クライアントがカーソル座標を返せない場合は前面ウィンドウ下部付近へ配置

## メニューバーからの切替

メニューバーの Mozc メニュー内の **「フローティング変換表示（Floating Preedit Window）」** セクションから即時切替できます。

- **自動（ターミナル・IDE）**（既定）: 対象アプリでのみ自動表示
- **常に表示**: すべてのアプリで表示
- **オフ**: 無効化
- **自動モードの対象: `<Bundle ID>`**: 現在フォーカス中のアプリを自動モードの対象へ追加／除外

## 既定の対象アプリ（自動モード）

- **ターミナル**: Terminal.app, iTerm2, Ghostty, WezTerm, Alacritty, Kitty, Warp, Hyper, Tabby, Rio, cmux
- **IDE / 統合ターミナル**: VS Code, VS Code Insiders, Cursor, Windsurf, Antigravity, Android Studio, Zed

## `defaults` コマンドによるカスタマイズ

設定は `NSUserDefaults`（`org.mozc.inputmethod.Japanese` ドメイン）に保存されます。

```bash
# 表示モードを変更（auto / always / off）
defaults write org.mozc.inputmethod.Japanese PreeditWindowMode -string auto

# 自動モードの対象 Bundle ID を追加
defaults write org.mozc.inputmethod.Japanese PreeditWindowAdditionalBundleIDs -array \
  "com.example.MyTerminal"

# 自動モードから除外する Bundle ID を指定
defaults write org.mozc.inputmethod.Japanese PreeditWindowExcludedBundleIDs -array \
  "com.apple.Terminal"

# 設定をリセット
defaults delete org.mozc.inputmethod.Japanese PreeditWindowMode
defaults delete org.mozc.inputmethod.Japanese PreeditWindowAdditionalBundleIDs
defaults delete org.mozc.inputmethod.Japanese PreeditWindowExcludedBundleIDs
```
