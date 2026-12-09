# Hatoba の開発

仕様は [02-spec.md](02-spec.md)、構成は [architecture.md](architecture.md)。

## 1. 守るルール

- **元のゲームフォルダを変更しない。** 検証は作業用フォルダの複製かシンボリックリンクで行う。アプリが元のフォルダを書くのは、ユーザーが設定 (⌘,) の「ファイルの書き換えを許可」をオンにしたときだけ (上書き前に退避する)。
- **ゲームをテストモードで起動しない。** `nw.App.argv`・`process.argv`・URL のクエリに `test` を入れない。AudioStreaming / OggOnly プラグインはテストモードのとき `child_process` で `find . -name "*.m4a" -delete` を実行する。
- **`child_process` は常に無効。**
- **WebKit の非公開 API (SPI、KVC での設定変更を含む) を使わない。**
- **ウィンドウを最前面 (`.floating`) に固定しない。**
- **ゲームのアセットを走査しない。** ネットワークドライブでは極端に遅くなる。読むのは目印ファイルだけ。
- 自動判定で拒否された操作 (ダウンロードした実行ファイルの実行、quarantine 属性の削除など) を回避しない。必要ならユーザーに聞く。
- コミットのメールアドレスは GitHub の no-reply にする (個人のアドレスでは push が拒否される)。

## 2. 環境構築とビルド

```sh
git clone https://github.com/sudosanet/hatoba.git && cd hatoba
git config user.email "$(gh api user --jq .id)+sudosanet@users.noreply.github.com"
brew install node   # Xcode の GUI は nvm などの node を見つけられないので Homebrew で入れる
(cd Packages/HatobaKit/Sources/HatobaWeb/shim && npm install)   # コマンドで swift test するときに要る (Xcode はスキームの pre-action が行う)
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer   # xcode-select が CLT を指している場合
(cd Packages/HatobaKit && swift test)
xcodebuild -project Hatoba.xcodeproj -scheme Hatoba -configuration Debug \
  -derivedDataPath build/DerivedData -skipPackagePluginValidation build
```

- Xcode でそのまま開いてビルドしてもよい (初回にビルドプラグイン `ShimBundler` の信頼を聞かれる)。
- 確認した環境: Xcode 27.2、Swift 6.4.2、macOS 27.2 (Apple Silicon)。
- ログは `Logger` (subsystem `net.sudosan.hatoba`)。`log stream --level debug --predicate 'subsystem == "net.sudosan.hatoba"'` か Xcode のコンソールで見る。アプリの「開発 > ログを表示」でも見られる。

## 3. テスト

`cd Packages/HatobaKit && swift test`。Swift Testing だけで、JS のテストファイルは置かない (シムはページの中で式を評価して `#expect` で比べる)。

外のファイルやサーバーを使うテストは、環境変数を設定したときだけ動く。実際のゲームを使うテストは置かない。

| 環境変数 | テスト | 中身 |
|---|---|---|
| `HATOBA_EVB_SAMPLES` | EnigmaVBTests | evbunpack の `tests` フォルダ (`--filter EnigmaVBTests/evbunpackSamples`) |
| `HATOBA_NETWORK_TESTS=1` | NetworkTests | 本物のサーバーへの通信 |
| `HATOBA_CASE_SENSITIVE_DIR` | PackagesTests | 大文字小文字を区別するボリューム上のフォルダ |
| `HATOBA_PLAMO_MODELS` | TranslationServiceTests | 翻訳モデルのフォルダ (リリースの zip を展開したもの。`.aimodel` と `tokenizer.jsonl`)。本物の翻訳器で訳し、キャッシュに入ること |
| `HATOBA_UPSCALE_GAMES` | RealUpscaleTests (`swift test -c release` で流す。Debug の waifu2x は 30 倍ほど遅く、待ちの上限 32 枚にかかって断られる) | MV/MZ のゲームの**コピー**と、その `img/pictures` の画像 (幅か高さが 200 以上) の名前を `フォルダ#名前` で、`;` で区切って並べる。オンでは描く解像度が上がり、テクスチャが 2 倍の画素になって大きさが変わらないこと。オフでは何も変わらないこと。待つ設定でも止まらないこと |
| `HATOBA_UPSCALE_TYRANO` | RealUpscaleTests | ティラノの公式サンプルの**コピー** (`data/bgimage/room.jpg` と `data/fgimage/chara/yamato/happy.png` を使う)。背景と立ち絵が CSS で 2 倍の画像になり、大きさとレイヤーの HTML が変わらないこと |
| `HATOBA_TRANSLATE_TYRANO` | RealTranslationTests | ティラノのゲーム (公式のサンプルなど) の**コピー**。テストのシナリオを流し、本文・名前・glink が訳文に置き換わること |
| `HATOBA_TRANSLATE_RPG` | RealTranslationTests | サンプル (`Samples/HatobaSample`) を `ja` で組み立てたものの**コピー**。色を付けた名前だけの 1 行目が、名前の行のまま訳されること |

- Enigma Virtual Box を調べるときは evbunpack を使う (`python3 -m venv /tmp/evbvenv && /tmp/evbvenv/bin/pip install aplib pefile git+https://github.com/mos9527/evbunpack`)。

## 4. Debug ビルドの自動操作

`App/DebugAutomation.swift` (Release には入らない)。スクリプトからアプリを操作して確かめるための入口。コンテナの `Application Support/Automation/` に JSON のコマンドを置くと実行し、`<名前>.out.json` に結果を書く。ゲームは `open -a <Hatoba.app> <フォルダ>` で開く (サンドボックスの許可が付く)。**元のゲームは開かず、複製か公開リポジトリの clone を使う。**

```sh
hb() {  # hb '{"op":"state"}'
  D="$HOME/Library/Containers/net.sudosan.hatoba/Data/Library/Application Support/Automation"; n="c$(date +%s%N)"
  printf '%s' "$1" > "$D/$n.tmp" && mv "$D/$n.tmp" "$D/$n.json"
  for _ in $(seq 1 120); do [ -f "$D/$n.out.json" ] && { cat "$D/$n.out.json"; rm -f "$D/$n.out.json"; return; }; sleep 0.25; done; echo timeout
}
```

| op | 引数 | 内容 |
|---|---|---|
| `state` | | ウィンドウ (ファイルを選ぶ画面なら開いた場所とメッセージ)・開いているゲーム (倍率・消音・アラート)・設定の値 |
| `activate` | | アプリとゲームのウィンドウを前に出す。ほかのアプリをユーザーが使っていると macOS は前に出さないので、メニューとキーはそのとき効かない。ゲームの操作は `js` を使う (Tyrano は `$('.layer_event_click').trigger('click')` で進む) |
| `menus` | | メニューの項目と有効・無効 (人が開いたときと同じく作り直してから読む) |
| `menu` | `path: ["ゲーム", "消音"]`、`force` | メニューを押す (日本語の表示名) |
| `key` | `key`、`mods: ["command", "shift", "option", "control"]` | キーを送る。⇧ や ⌥ 付きのメニューのショートカットは、合成したイベントでは効かない (⌘ だけなら効く) |
| `js` | `code` | 最後に開いたゲームのページで関数の本体として実行し、値を返す。alert などが出ると答えるまで返らない |
| `screenshot` | | 最後に開いたゲームを撮って PNG のパスを返す (アプリが後ろにあってもよい) |
| `answer` | `ok` | ゲームのウィンドウのアラートに答える |
| `set` | `key`、`value` | UserDefaults に書く |
| `fullscreen` / `close` | `title` | フルスクリーンの切り替え / ウィンドウを閉じる |
| `translationModel` | `action: "start" \| "cancel"` | 設定の翻訳タブと同じくモデルを落とす / 取りやめる。今の状態を返す (同意の画面は出さない) |

Hatoba の窓が隠れているとページの描画が止まり (`visibilityState` が hidden)、ゲームが進まない。確かめるときは窓を見える所に置く。

## 5. 配布

- App Store 版のアーカイブ (自動署名):
  ```sh
  umask 022   # 他のユーザーが読めないファイルがあると、App Store Connect がアップロードを断る
  xcodebuild archive -project Hatoba.xcodeproj -scheme Hatoba -configuration Release \
    -archivePath build/Hatoba-AppStore.xcarchive -allowProvisioningUpdates \
    DEVELOPMENT_TEAM=<チーム ID> CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development"
  ```
  アップロードも同じシェル (umask 022) から `xcodebuild -exportArchive` で行う。Organizer から送ると、Xcode が入れるプロファイルが umask 027 の環境では他のユーザーから読めず、App Store Connect に断られる (90255)。
  ```sh
  # ExportOptions.plist: method = app-store-connect、destination = upload、teamID、signingStyle = automatic
  xcodebuild -exportArchive -archivePath build/Hatoba-AppStore.xcarchive -exportPath build/upload \
    -exportOptionsPlist ExportOptions.plist -allowProvisioningUpdates
  ```
- `.github/workflows/ci.yml` は push ごとにテストとビルドを流す。
- App Store の審査に落ちて GitHub で配るときは、Developer ID 署名 + 公証の DMG を作るワークフローを足す。
