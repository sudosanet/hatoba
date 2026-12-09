# JS ↔ ネイティブの通信の取り決め (ワイヤプロトコル)

対応するコード: `Packages/HatobaKit/Sources/HatobaKit/Contracts/Bridge.swift` (`FSWireOp`・`BridgeMessage`・`bridgeErrorHeader`)。
テストベクタ: `Packages/HatobaKit/Tests/HatobaKitTests/Vectors/` (`fs.json`、`messages.json`)。`fs.json` は FSBridgeTests、`messages.json` は HatobaKitTests と HatobaWebTests が読む。
実装: `Packages/HatobaKit/Sources/HatobaWeb/` (`SchemeHandler`・`BridgeRouter`・`WebGame`・`shim/`)。

経路は 3 つある。

| 経路 | 用途 | 方式 |
|---|---|---|
| 配信 | ゲームのファイル | `GET hatoba://<gameID>/<仮想パス>` |
| 同期 | 結果が必要な Node API (`fs`、`crypto` のハッシュ) | 同期 XHR で `hatoba://<gameID>/__fs/<op>`、`/__native/<op>` |
| 非同期 | 通知・ウィンドウ操作 | `webkit.messageHandlers.hatoba.postMessage(JSON.stringify(<BridgeMessage>))` |

## 1. URL と仮想パス

- ホストは `gameID` (パッケージの実パスの SHA-256 先頭 16 桁、英小文字と数字)。別のホストへの要求は 404。
- 仮想パスの `/` はアプリルート (`package.json` の場所)。`VirtualPath` で正規化し、ルートの外を指すもの (`/../x`) は拒否する。
- 名前の照合は「完全一致 → NFC → 大文字小文字無視」(`NameMatching`)。

## 2. 配信 (GET)

- 200 + `Content-Type` (拡張子の表で決める) + `Accept-Ranges: bytes`。
- `Range: bytes=a-b` / `bytes=a-` / `bytes=-n` に 206 + `Content-Range` で応える。数字以外 (`+1` など) を含む Range、範囲外の Range は無視して全体を返す。
- 終わりの無い `bytes=a-` は最大 4 MiB (`GameFileServer.openRangeLimit`) までを 206 で返す (動画・音声の要素は続きを Range で取りに来る)。Range の無い要求は切らない (MV は音声を XHR で丸ごと読む)。
- 読めた量が stat の大きさと合わない (壊れたアーカイブなど) ときは 206 を作らず 500。
- 見つからなければ 404 (本文なし)。
- すべての経路で応答 (または失敗) を返す。読み込みが止められて stream が終わったら、I/O の Task を cancel する。

## 3. 同期: `/__fs/<op>?p=<仮想パス>`

`p` は `encodeURIComponent` した仮想パス。JS 側は `path.resolve` (cwd は `/`) で絶対パスにしてから送る。
`p` が無ければ `EINVAL`、ルートの外を指せば `EACCES`。

- メソッドの表どおりに受け付ける。書き込み系 (`FSWireOp.isMutating`) を POST 以外で送ったら `EACCES`。

| op | メソッド | 追加の引数 | 成功時の応答 (200) |
|---|---|---|---|
| `exists` | GET | | 本文 `1` / `0` (存在しないのはエラーではない) |
| `read` | GET | | ファイルの内容 (`application/octet-stream`)。JS 側はバイナリなら `overrideMimeType('text/plain; charset=x-user-defined')` で受ける |
| `stat` | GET | | `{"size": <bytes>, "dir": <bool>, "mtime": <エポックミリ秒>}` |
| `readdir` | GET | | 名前の JSON 配列 (NFC、名前順、`.DS_Store` を除く) |
| `write` | POST | 本文 = 書き込む内容 (文字列または Uint8Array) | 空。途中のディレクトリは作る。一時ファイル経由で置き換える |
| `mkdir` | POST | (`recursive=1` は受け付けるが、常に途中も作る) | 空 |
| `unlink` | POST | | 空。ファイルとディレクトリの両方に使う (`rmdirSync` もこれ)。ディレクトリは空のときだけ消す (空でなければ `ENOTEMPTY`) |
| `rename` | POST | `to=<仮想パス>` | 空。移動先に既存のファイルがあれば置き換える。移動先がディレクトリなら `EISDIR` |

### 書き込みの規則
- `write`・`mkdir`・`unlink`・`rename` (`FSWireOp.isMutating`) は、`LaunchPlan.writePolicy` が許す仮想パスだけ。起動計画の規則の最後は上書き領域 (`/` 全体 → コンテナ内の `Overlays/<gameID>/`、`WritePolicy.overlayRule`) なので、実際のゲームで `EROFS` になるのは規則を持たない計画 (テストなど) だけ。読むときは、当たった規則が `Rule.shadowsBase` なら書き込み先のファイルを優先し、そうでなければ元の FS にあるパスは元を読む (上書き領域は `false`)。「ファイルの書き換えを許可」のときは、上書き領域の代わりに元のフォルダの規則か、パッケージのファイルを待機場所へ写す規則が付く (`ResolvedGame.makeLaunchPlan`)。`rename` は移動元と移動先の両方を確かめる (`to` が無い・ルートの外なら `EACCES`)。
- 判定の順: 規則の外 → `EROFS` (存在の確認より先) → 書き込み先の中のシンボリックリンクを通る → `EACCES` → 存在・種別 → SaveBackup → 実行。
- 書き込み先 (規則の実ディレクトリ) の中のシンボリックリンクは、行き先にかかわらず一律に拒否する (`EACCES`、`WritePolicy.isContained`)。読み取り・一覧でも見せない。実ディレクトリ自体とそれより上の階層はリンクでもよい (`/var` → `/private/var` など)。
- 読み取り系は `OverlayFileSystem` を通す。書き込み先に実ファイルがあればそれを、なければパッケージ内を読む。一覧は両方を合わせる。書き込み先の外を指すリンクは見せない (同じ `isContained`)。
- パッケージ側にだけあるファイル (書き込み先のパスだが実ディスクに無い) への `unlink` は、何もせずに成功を返す。`rename` は移動先へ中身を写して成功を返す (移動元はパッケージ側に残る)。どちらにも無ければ `ENOENT`。
- 既存の移動先が置き換わる前と、上書き・削除の前に SaveBackup を通す (`Rule.backsUp` の規則だけ。上書き領域は通さない)。失敗したら何もせず `EIO`。

### エラー
HTTP ステータス + ヘッダー `X-Hatoba-Error: <errno 名>` (`bridgeErrorHeader`)。本文はなし。
JS 側はステータスではなくヘッダーの有無で判定し、`e.code` にその値を入れた `Error` を投げる。
カスタムスキームの同期 XHR は 4xx を受けてもヘッダーを読める。

| errno | ステータス | 例 |
|---|---|---|
| `ENOENT` | 404 | 存在しない |
| `EACCES` | 403 | ルートの外を指すパス、書き込み先の中のリンクを通る、POST 以外での書き込み系と hash |
| `EROFS` | 403 | 書き込み規則の外への書き込み |
| `EISDIR` | 400 | ディレクトリを `read` |
| `ENOTDIR` | 400 | ファイルを `readdir` |
| `ENOTEMPTY` | 400 | 空でないディレクトリを `unlink` |
| `EINVAL` | 400 | `p` が無い、`/__native/hash` の未知の `alg`、`write` の本文が 64 MB を超える |
| `EIO` | 500 | 実ディスクでの読み書きの失敗、壊れたアーカイブ |
| `ENOSYS` | 501 | 未知の op |

## 4. 同期: `/__native/<op>`

| op | メソッド | 引数 | 応答 |
|---|---|---|---|
| `hash` | POST のみ (それ以外は `EACCES`) | `alg=sha256\|sha1\|md5\|sha384\|sha512`、本文 = 入力のバイト列 | 200、ダイジェストの生バイト列 (`application/octet-stream`)。hex / base64 への変換は JS 側 (`shim/src/node/crypto.ts`) で行う。未知の `alg` は `EINVAL` |

実装は `NativeBridge` (CryptoKit。`Insecure.MD5`・`Insecure.SHA1` を含む)。

## 5. 非同期: `postMessage`

ハンドラー名は `hatoba`。値は `type` を持つオブジェクトを `JSON.stringify` した文字列。`BridgeMessage(json:)` が Codable で解析し、文字列でないものや不正なものは捨てる (nil)。知らない `type` は `.unknown` として記録だけする。

| type | フィールド | ネイティブの動作 |
|---|---|---|
| `console` | `level` (`info`/`warn`/`error`/`uncaught`/`unhandledrejection`。`console.log`・`console.debug` は送らない)、`text` | ログに書く |
| `resolution` | `width`、`height` (1〜16384、小数は切り捨て) | ウィンドウのサイズを合わせる (縦横比は表示で保つ) |
| `window.close` | | ウィンドウを閉じる (ゲームを終える。ページの `window.close()`、アプリの終了 `App.quit`・`app.quit`・`process.exit` もこれを送る。アプリ自体は終わらない) |
| `window.resize` | `width`、`height` | ウィンドウのサイズを変える |

意図して受け付けないもの: 常に最前面 (`setAlwaysOnTop`)、ウィンドウの移動 (`moveTo`)、しまう (`minimize`。SwiftUI に API が無い)。シム側で何もしない関数にする。
フルスクリーンはメッセージを使わず、シムがページの要素フルスクリーン (`requestFullscreen` / `exitFullscreen`) を呼ぶ。
タイトルもメッセージを使わず、シムが `document.title` を書く (ネイティブは `WebPage.title` を見る)。

- メインフレームのメッセージだけを受け付ける。`.unknown` は `WebGameDelegate` へ渡さない (ログに書くだけ)。
- 遷移の制限: メインフレーム (と新しいウィンドウ) が `hatoba:` と `about:` 以外へ遷移しようとしたら止める。サブフレーム (`blob:`・`data:` の iframe など) は止めない。
- 外部 URL: 止めた遷移が `http`/`https`/`mailto` なら `WebGameDelegate.webGame(_:openExternal:)` へ渡し、App が確認してから既定のアプリで開く (確認は非同期。遷移の判断は答えを待たない)。リンク・`location` のほか、`shell.openExternal` もシムが `location.assign` にしてここを通す。シムは `http`/`https`/`mailto` 以外の URL を捨てる (相対 URL や `hatoba:` だとゲームのページ自体が移ってしまうため)。`window.open` は WebPage が無視する。

## 6. 起動時の値 (document start)

ネイティブは、シムより先に次の値をページへ渡す。値は `WebRuntimeProfile` から作る。

```js
window.__hatoba = {
  entry: "/www/index.html",          // 最初に開くページ
  saveDirectory: "/www/save",        // nw.App.dataPath、os.homedir()
  manifest: { /* package.json */ },  // nw.App.manifest
  host: "nwjs",                      // 再現する実行環境: "nwjs" (MV/MZ) / "electron" (Tyrano)
  process: { mainModule: "/www/index.html", cwd: "/", execPath: "/Game.exe", platform: "darwin", env: {} },
  translate: { target: "en" },       // 翻訳するときだけ (§8)。無ければ訳さない
  upscale: { kinds: ["pictures", "titles", "backgrounds", "enemies", "characters"], wait: 1000 },
                                     // 大きな画像を AI で 2 倍にするときだけ (§9)。kinds は拡大する種類、wait は MV/MZ で待つミリ秒 (0 なら待たない)
  retina: true                       // MV/MZ を Retina の解像度で描くときだけ。upscale があればいつも
};
```

- シムの `process.argv` は常に空 ([development.md](../development.md) 1 章)。

## 7. アプリからの操作: `window.__hatobaControl`

メニューの操作を、ネイティブが `callJavaScript` で渡す (`WebGame.setControl`)。値は `sessionStorage` に置くので、ゲームが自分で読み直しても (MV の F5) 保つ。

| 呼び出し | 意味 |
|---|---|
| `set({ muted?: boolean, pixelated?: boolean })` | 渡したものだけ変える |
| `get()` | 今の値 |

- `muted`: 各 `AudioContext` の出口 (`destination` へ `connect` するところ) に音量 0 の GainNode を挟み、`<audio>`・`<video>` は再生のたびに `muted` にする。メディアは止めない (止めると MV の動画が終わらず、ゲームが進まない)。ゲームが自分で消音した要素は触らない。
- `pixelated`: `canvas, img, video` に `image-rendering: pixelated` を付ける (拡大方式のNearest Neighbor と Integer Scaling)。

## 8. 非同期: 翻訳 `/__translate`

ゲームの文章を訳す。同期 XHR はゲームを止めるので、`fetch` の POST で送り、応答を 1 行 1 JSON (`application/x-ndjson`) で少しずつ返す。翻訳がオフのとき (`__hatoba.translate` が無い) は、このパスもファイルとして扱う (404)。

| パス | 本文 | 応答 (1 行ずつ) |
|---|---|---|
| `/__translate` | `{ text, context?, kind? }` | 途中経過 `{ text }` (それまでの全文) を何度か、最後に `{ text, done: true }`。失敗は `{ error }` |
| `/__translate/batch` | `{ items: [{ text, context? }], kind? }` | 訳せた順に `{ i, text }` (`i` は `items` の番号)。訳せなかったものは返さない |
| `/__translate/image` | 画像の PNG (バイト列そのまま。§9 と同じく ArrayBuffer で送る) | 1 つの JSON `{ blocks: [{ lines, text }] }`。`text` は段落の訳文、`lines` は消す元の行 `{ x, y, w, h, text, background, color, size, bold, centered, room }` (画像の画素の座標)。画像の設定がオフ・読めない画像・縦か横が 8192 を超える画像は `{ blocks: [] }`。上限 16 MB。結果は `Translations/<gameID>/images-<言語>.json` に残す |

- `kind`: `message` (表示中の文、既定)・`label` (表示中の名前・選択肢。履歴に入れない) > `prefetch` (先読み) > `data` (データベース、batch の既定) の順に訳す。同じ文の要求はまとめる。
- `context`: 話し手など。同じ文でも `context` が違えば別に訳す。
- 訳す先の言語とゲームは Swift が決める (本文の `target` などは無視する)。上限は `text` 4000 字、`context` 400 字、`items` 2000 件。超えたものは訳さない。
- 訳はゲームごと・言語ごとにキャッシュする (`Application Support/Translations/<gameID>/cache-<言語>.json`)。キャッシュにあれば最後の 1 行だけ返す。
- `message`・`prefetch` の訳には、そのゲームで表示した (`message`) 直近 8 文を会話の履歴として翻訳器に渡す。

## 9. 非同期: 画像の拡大 `/__upscale/image`

大きな画像を waifu2x で 2 倍にする (02-spec.md 6.2)。`__hatoba.upscale` が無いときは、このパスもファイルとして扱う (404)。

| パス | 本文 | 応答 |
|---|---|---|
| `/__upscale/image` | 画像の PNG (バイト列そのまま。シムは `canvas.toBlob` で作って ArrayBuffer で送る。Blob のままだと本文が届かない) | 200 なら 2 倍の PNG (`image/png`)。読めない画像・縦か横が 8192 を超える画像・モデルが使えないとき・透明を除く設定で透明があるとき・32 枚待っているときは 204 (本文なし)。上限 16 MB |

- ノイズ除去の強さと透明を除くかは Swift が持つ (`GameUpscale`)。シムは送らない。
- 結果は `Application Support/Upscale/<gameID>/<ノイズ除去>/<SHA-1>.png` に残す。同じ画像を同時に頼まれたら 1 回だけ作る。
