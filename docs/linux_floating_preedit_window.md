# Linux フローティング変換表示（Preedit ウィンドウ）

ターミナルエミュレータ（Ptyxis / GNOME Terminal / Alacritty / WezTerm / Ghostty 等）や IDE 内蔵ターミナル（VS Code / Cursor / Antigravity 等）上で動作する TUI / CLI ツール（`agy` CLI、`claude code` 等）では、ターミナル側の描画仕様やカーソル制御により、インライン未確定文字列の文節下線・選択中ハイライトが視認しづらくなることがあります。

`mozc-custom-linux` では Fcitx5 Mozc クライアント（`src/unix/fcitx5/`）にフローティング変換表示（Preedit ウィンドウ）機能を追加し、対象アプリ上で文節境界・選択状態・カーソル位置・変換／推測候補を明確に表示します。

## 仕組み（GNOME Shell オーバーレイ＋Fcitx5 フォールバック）

- **GNOME Shell 専用オーバーレイ（`mozc-floating-preedit@mozc-custom-linux`）**:
  - GNOME 環境では、Fcitx5 Mozc プラグインから D-Bus（`org.mozc.CustomLinux.PreeditOverlay`）経由で文節・キャレット位置・候補一覧・補助テキスト・カーソル矩形を送信し、GNOME Shell 拡張がフローティング Preedit カードと候補カードを一体・非重複で描画します。
  - クライアントがインライン未確定文字列に対応している場合はインライン表示も維持し（Windows / macOS の補助オーバーレイ UX に揃えた構成）、オーバーレイ表示中は重複する Fcitx5 側 Kimpanel 候補表示を抑制します。
  - 拡張機能の配置・有効化・検証・削除は `./scripts/linux/mozc_install.sh` の `install` / `verify` / `uninstall` に統合されています（[scripts/linux/README.md](../scripts/linux/README.md) 参照）。
- **Fcitx5 標準パネルへの自動フォールバック**:
  - 非 GNOME 環境や GNOME Shell 拡張が無効な場合は、Fcitx5 標準の `InputPanel::setPreedit()` / `auxDown` / 候補リストによるフローティング表示へ自動的にフォールバックします。

## 表示内容

- **選択中の文節（`HIGHLIGHT`）**: アクセント下線＋角丸の背景ハイライト（フォールバック時は `TextFormatFlag::HighLight`）
- **未選択の文節（`UNDERLINE`）**: 細下線＋文節間のギャップによる区切り表示（フォールバック時は隣接文節間に確定文字列へ含まれない `TextFormatFlag::DontCommit` 付きスペースを挿入）
- **変換前の入力中**: UTF-8 文字位置に合わせて縦線キャレットを表示（変換中は非表示）
- **候補カードとの一体・非重複配置と縦位置の安定化**:
  - カーソル行の下側に Preedit カード、その下に補助テキスト（`[Tabキーで選択]`・`[1/9]` 等）と候補カードを非重複で縦配置します。
  - 画面下端付近では候補カード分の高さを事前に見込んで上側配置へ自動反転し、変換セッション中は候補の出入りで上下に跳ねないよう反転状態を維持します（非表示または大きな行移動でリセット）。
- **Enter なしの連続入力時の位置同期**:
  - 変換中に Enter を押さず次の文字を入力した際（確定と新規未確定入力の同時応答）は、「空 preedit → 確定文字列送信 → 次イベントループで新 preedit 送信」の 2 フェーズに分離し、クライアントから確定後のカーソル矩形が届いたタイミングでオーバーレイを表示します（通知が来ないクライアント向けの 50ms フォールバック付き）。
- **外観・ワークエリア・DPI 追従**:
  - GNOME の外観設定（`org.gnome.desktop.interface` の `color-scheme`）に応じてダーク／ライトテーマへ自動追従します。
  - トップバーやドックを除いたモニタのワークエリア内に収まるよう配置し、HiDPI / スケーリング環境にも対応しています（Ghostty の GTK4 フラクショナルスケーリング座標補正も組み込み済み）。
- **座標フォールバックと自動非表示**:
  - クライアントがカーソル座標を返せない場合はフォーカスウィンドウ（またはプライマリモニタ）の下部付近へ配置します。
  - フォーカス切替時・IME オフ時・確定／Esc キャンセル時・Fcitx5 終了時は自動で非表示になります。

## Fcitx5 ステータスエリアメニューからの切替

GNOME トップバー等のステータスエリアにある Mozc アイコン → **「Mozc の設定（Mozc Settings）」** メニュー末尾の **「フローティング変換表示（Floating Preedit Window）」** セクションから即時切替できます。

| 日本語ラベル | 英語ラベル | 動作 |
| --- | --- | --- |
| **自動（ターミナル・IDE）** | `Auto (Terminals & IDEs)` | 既定。対象アプリでのみフローティング表示 |
| **常に表示** | `Always Show` | すべてのアプリでフローティング表示 |
| **オフ** | `Off` | フローティング表示を無効化（通常のインライン表示） |
| **自動モードの対象: `<program>`** | `Auto Mode Target: <program>` | `自動` モード時のみチェック切替可能。現在フォーカス中アプリを対象へ追加／除外 |

- `自動` 以外のモードでは `自動モードの対象: <program>（自動モード時のみ）`（英語: `Auto Mode Target: <program> (Auto Mode Only)`）、アプリ名が取得できない場合は `自動モードの対象（アプリ未検出）`（英語: `Auto Mode Target (Unknown)`）と表示され、クリックしても設定は変更されません。
- `fcitx5-mozc.mo` が配置されていない環境でも、環境変数（`LANGUAGE` / `LC_ALL` / `LC_MESSAGES` / `LANG`）に応じて日本語／英語ラベルを自動選択します。
- メニューで変更した内容は設定ファイルへ即時保存され、`fcitx5 -r -d` 再起動後も維持されます。

## 既定の対象アプリ（自動モード）

Fcitx5 の `InputContext::program()` から取得したプログラム名（フルパスの場合はベース名抽出・小文字化）で判定します（全 41 種、`src/unix/base/preedit_window_config.cc`）。

- **ターミナルエミュレータ（24 種）**: `gnome-terminal`, `gnome-terminal-server`, `kgx`, `ptyxis`, `alacritty`, `wezterm`, `wezterm-gui`, `ghostty`, `kitty`, `foot`, `footclient`, `konsole`, `tilix`, `terminator`, `xterm`, `urxvt`, `rxvt-unicode`, `st`, `rio`, `warp-terminal`, `tabby`, `hyper`, `xfce4-terminal`, `mate-terminal`
- **IDE / 統合ターミナル付きエディタ（17 種）**: `code`, `code-insiders`, `cursor`, `windsurf`, `antigravity`, `studio`, `studio.sh`, `zed`, `zed-editor`, `idea`, `idea.sh`, `pycharm`, `pycharm.sh`, `clion`, `clion.sh`, `goland`, `goland.sh`

## 設定ファイルによるカスタマイズ

設定は Mozc のユーザー設定ディレクトリ配下のテキストファイルに保存されます。

- **設定ファイルパス**: `~/.config/mozc/preedit_window_config.txt`（`XDG_CONFIG_HOME` が設定されている場合は `$XDG_CONFIG_HOME/mozc/preedit_window_config.txt`）

### 書式

```ini
# 空行および '#' / ';' で始まる行はコメントとして無視されます
mode=auto
additional=myterminal
excluded=xterm
```

- `mode`: `auto`（既定） / `always` / `off`（不明な値は `auto` として扱われます）
- `additional`: 自動モードで追加対象にするプログラム名（複数行指定可）
- `excluded`: 自動モードから除外するプログラム名（複数行指定可）
- フルパスが記載されている場合もベース名のみを抽出・小文字化して判定します（UTF-8 BOM / CRLF 対応）
- 自動モードでの評価優先順位は **`excluded` > `additional` > 既定の対象アプリ** です（プログラム名未検出時はオフ）

### シェルからの操作例

```bash
CONFIG_PATH="${XDG_CONFIG_HOME:-$HOME/.config}/mozc/preedit_window_config.txt"

# 現在の設定を確認
cat "$CONFIG_PATH" 2>/dev/null || true

# 自動モード + 対象追加・除外を設定
mkdir -p "$(dirname "$CONFIG_PATH")"
cat <<'EOF' > "$CONFIG_PATH"
mode=auto
additional=myterminal
excluded=xterm
EOF

# 設定を既定へリセット
rm -f "$CONFIG_PATH"
```

手動で編集した設定ファイルは Fcitx5 を再起動せずに次回のフォーカス切替・変換・メニュー表示時に再読み込みされます。

## Wayland / GNOME + Fcitx5 環境での注意点・既知の制約

- **推奨 IM 環境変数**: Ubuntu / GNOME（Wayland）＋ Fcitx5 環境では `GTK_IM_MODULE=fcitx`・`QT_IM_MODULE=fcitx`・`XMODIFIERS=@im=fcitx` の設定を推奨します（`./scripts/linux/mozc_install.sh doctor` で確認可能）。
- **更新後の反映**:
  - Fcitx5 プラグイン（`fcitx5-mozc.so`）の更新は `fcitx5-remote -r` では再読み込みされないため、`fcitx5 -r -d` で再起動してください（`mozc_install.sh install` は自動実行します）。
  - GNOME Shell 拡張（`mozc-floating-preedit@mozc-custom-linux`）を Wayland セッションで初回導入または更新した場合は、GNOME Shell への読み込みに一度ログアウト・再ログインが必要になることがあります。
- **アプリ名の確認方法**: 対象アプリにフォーカスした状態でステータスエリアの Mozc メニューを開くと、`自動モードの対象: <program>` に Fcitx5 が認識している実際のプログラム名が表示されます。`additional=` / `excluded=` を手動設定する際の参考にしてください。
- **Geany（ScintillaGTK）＋ Wayland での未確定枠位置ズレ（既知の制約と回避策）**:
  - Geany のエディタ部品（ScintillaGTK）はデフォルトのウィンドウ型 IME（`SC_IME_WINDOWED`）で `GTK_WINDOW_POPUP`（`wPreedit`）に `gtk_window_move()` を使用するため、Wayland では Geany 側の未確定表示がエディタ先頭付近に固定され、確定後キャレットへ追従するフローティングパネルと離れた位置に表示されることがあります。
  - **回避策 1（XWayland で Geany を起動）**: 起動中の Geany を閉じたうえで `GDK_BACKEND=x11 geany` で起動すると、Geany 側の未確定枠もカーソルに追従します。ランチャーから常に適用する場合は以下を実行してください。
    ```bash
    mkdir -p ~/.local/share/applications
    cp /usr/share/applications/geany.desktop ~/.local/share/applications/geany.desktop
    sed -i 's|^Exec=geany %F|Exec=env GDK_BACKEND=x11 geany %F|' ~/.local/share/applications/geany.desktop
    update-desktop-database ~/.local/share/applications
    ```
  - **回避策 2**: Geany プラグイン `preedit_tweak` を導入して Scintilla をインライン変換（`SC_IME_INLINE`）へ切り替える方法もあります。
