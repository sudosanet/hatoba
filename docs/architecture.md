# Hatoba の構成

ゲームの起動を「**どこから読むか (パッケージ)** × **何のエンジンか**」で分け、どちらもレジストリに登録して使う。
エンジンが作った `LaunchPlan` を `WebGame` (WebKit の `WebPage`) が動かす。
`Tests/HatobaKitTests/LaunchContractTests.swift` がダミーの形式とエンジンで、フォルダから起動計画まで通す。

```
フォルダ (ファイル選択 / ドロップ / Finder・Dock)
 └─ GameLauncher.resolve(folder:)
     ├─ GameLocator          最大 2 段下まで幅優先で探す。最初に見つかった段だけを返す
     │   └─ PackageOpenerRegistry → [OpenedPackage]   (kind, fs: GameFileSystem, source, hostDirectory)
     └─ EngineRegistry.resolve → ResolvedGame          (全パッケージ × 全エンジンで detect し、信頼度が最大のもの)
 ResolvedGame.preflight()               → [PreflightIssue]   (起動前チェックのシート)
 ResolvedGame.makeLaunchPlan(context:)  → LaunchPlan
 WebGame(plan:backup:translation:) → delegate を設定 → load()   (MainActor)
```

翻訳 (02-spec.md の 14 章): シムの `translate/` がゲームの文章を `fetch('/__translate')` で送り、`SchemeHandler` が `GameTranslating` (アプリでは `TranslationService` → `PlamoTranslator`) の途中経過を 1 行ずつ返す。画像の文字 (試験的。MV/MZ のピクチャ・Tyrano の data/image) は、シムの `translate/images.ts` が画像を `/__translate/image` に送り、`GameTranslating.translateImage` (`ImageText` が macOS の Vision で読んで段落ごとに訳す。`TranslationService` はディスクにも残す) の結果を、シムが画像に描き直す。

画像の拡大 (02-spec.md 6.2。試験的): シムの `upscale.ts` が MV/MZ の描く解像度を上げ、読み込んだ大きな画像を `/__upscale/image` に送り、`ImageUpscaler` (swift-waifu2x-coreai) が返した 2 倍の画像を、MV/MZ はテクスチャの画素に (`resolution` を 2 にして大きさは変えない)、Tyrano は CSS の `image-set(… 2x)` で差し替える。設定は App の `Upscale` が `GameUpscale` にまとめて `WebGame` に渡す。

## 契約 (`Packages/HatobaKit/Sources/HatobaKit/Contracts/`)

| 型 | 役割 |
|---|---|
| `VirtualPath` | 正規化済みの仮想パス。ルートの外を表現できない |
| `GameFileSystem` | 読み取り専用の仮想 FS (Sendable、スレッドセーフ)。全実装に `GameFileSystemContract` を当てる |
| `NameMatching` / `PathIndex` | 名前の照合 (完全一致 → NFC → 大文字小文字無視)。アーカイブ系 FS が共有する |
| `SubtreeFileSystem` | FS の部分木をルートとして見せる |
| `OverlayFileSystem` | 元の FS に、`WritePolicy` の書き込み先 (実ディスク) を重ねて見せる |
| `PackageOpener` / `PackageOpenerRegistry` / `OpenedPackage` | 梱包形式 |
| `GameLocator` / `GameLauncher` | フォルダ → パッケージ → 検出結果。段ごとにエンジン検出できたかで止まる (素のフォルダの opener はどのフォルダでも返してよい) |
| `SaveBackup` | 上書き・削除前の退避のプロトコル。FSBridge が呼ぶ。実装は `Serving/FileSaveBackup.swift` |
| `GameEngine` / `EngineRegistry` / `Detection` / `PreflightIssue` | エンジン |
| `LaunchPlan` / `WritePolicy` | 起動計画。`WebGame` はエンジンを知らない |
| `WebRuntimeProfile` / `ShimHost` / `ProcessEmulation` | WebGame 用の設定。`host` で再現する実行環境 (NW.js / Electron) を選ぶ |
| `FSWireOp` / `BridgeMessage` | JS ↔ ネイティブ ([contracts/bridge.md](contracts/bridge.md)) |

## 実装の置き場所

| ディレクトリ | 中身 |
|---|---|
| `HatobaKit/Engines/` | `NWjsRPGMaker` (MV/MZ)、`TyranoScript` |
| `HatobaKit/Packages/` | `DirectoryFS` (`www` を指定されたら親の `package.json` の場所をルートにする)、`ZipFS` (exe 末尾 zip)、`AsarFS`、`EnigmaVBFS` |
| `HatobaKit/Upscale/` | `ImageUpscaler` (waifu2x で 2 倍にしてキャッシュする。アプリで 1 つ)。`Waifu2xModels/` はモデル 5 つ (約 5.5 MB、swift-waifu2x-coreai 0.2.0 のリリースの zip の中身) で、アプリに入れる |
| `HatobaKit/Translation/` | `TranslationService` (待ち列・キャッシュ・履歴。`GameTranslating` の実装)、`TranslationModelFiles` (モデルの置き場所・ダウンロード・ライセンスの全文) |
| `HatobaKit/Serving/` | `GameFileServer` (VFS + Range + MIME)、`FSBridge` (`Vectors/fs.json` に合格すること)、`NativeBridge` (crypto)、`FileSaveBackup` (`SaveBackup` の実装、20 世代) |
| `HatobaWeb/` | `WebGame` (翻訳するなら `GameTranslation` を受ける)、`SchemeHandler` (`/__translate` を 1 行 1 JSON で流す。`/__translate/image` は画像の文字を読んで訳す。`/__upscale/image` は画像を 2 倍にする)、`BridgeRouter`、`shim/` (`translate/` に MV/MZ・データベース・Tyrano の置き換え、`upscale.ts` に画像の拡大) (TypeScript。ビルドプラグイン `Plugins/ShimBundler` が `shim.js` にする) |
| `App/` | `HatobaApp` (シーン)、`GameCommands` (ゲーム・表示・開発のメニュー)、`WelcomeWindow` (ようこそ画面・フォルダ選択)、`GameStarter` (フォルダ → 検出 → 起動前チェック → 起動計画 → WebGame)、`GameView` (ウィンドウ・`GameSession` が BridgeMessage とメニューの操作を受ける)、`SettingsView`、`TranslationSettings` (翻訳の設定・モデルのダウンロードと同意・アプリで 1 つの `TranslationService`)、`ToolWindows` (同梱テキスト・ログ)、`Localizable.xcstrings` |

## ビルド構成

- Debug と Release のどちらもサンドボックスは有効。Debug にだけ `DebugAutomation` の自動操作が入る ([development.md](development.md) 4 章)。
- `Hatoba.xcodeproj` は `App/` をフォルダ同期で取り込む。ファイルを足してもプロジェクトの書き換えは不要。
- Release は `CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO` (デバッガ用の権限を付けない)。

## テストのファイル共有

- テストベクタの正本は `Packages/HatobaKit/Tests/HatobaKitTests/Vectors/`。HatobaWebTests は `messages.json` を `#filePath` からの相対パスで読む (`Package.swift` は変えない)。

## リポジトリ構成

```
App/                                  SwiftUI の App (上の表)、AppIcon.icon、PrivacyInfo.xcprivacy、entitlements、Localizable.xcstrings
Hatoba.xcodeproj                      App/ はフォルダ同期。スキームの pre-action で shim の npm install
Packages/HatobaKit/
  Sources/                            HatobaKit (契約・Engines・Packages・Serving)、HatobaWeb (上の表)
  Plugins/ShimBundler/                shim/ を npm run build で shim.js にしてリソースへ入れる
  Tests/                              HatobaKitTests・HatobaWebTests・HatobaTestSupport (InMemoryFileSystem・NoSaveBackup)
Samples/HatobaSample/                 テストに使うノベルのサンプル (Tyrano、CC0)
Samples/HatobaRPGSample/              App Store の審査と画像に使う RPG (MV、CC0。エンジンは MV のコアスクリプトから組み立てる)
docs/                                 仕様・構成・開発、contracts/bridge.md (ワイヤプロトコル)
.github/workflows/                    ci.yml
NOTICE、LICENSES/                     第三者の帰属表示
```

## 実装上の注意

- **公開範囲**: App が使うものだけ `public`、HatobaWeb が使うものは `package`、ほかは internal。テストは `@testable import`。
- **WebPage**:
  - `SchemeHandler` は `URLSchemeHandler` (`AsyncThrowingStream` を返す)、遷移の判定は `NavigationDeciding`、alert/confirm は `DialogPresenting` (既定の presenter は alert() で止まるので必ず渡す)。
  - 読み込みの失敗と WebContent の異常終了は `page.navigations` のエラーで受け、エラーのあとは購読し直す。
  - ページにキーを届けるには、`WebView` に `@FocusState` で `.focused` を付けて true にする。
  - フルスクリーンはページの要素フルスクリーン (`requestFullscreen`。操作の中からでないと入れない) と、ウィンドウの ⌃⌘F。
- **ウィンドウの大きさ**: 中身を固定の `frame` にするとウィンドウが追従するので、解像度が分かったら固定 → 300ms 後に柔らかい `frame` に戻す。縦横比は固定せず、余りは黒。
- **ファイル**:
  - `ReadOnlyFile` は swift-system の `FileDescriptor` (大きさは `seek` で取る)。メモリマップは使わない (読み取りの失敗が SIGBUS になる)。
  - URL のパスは `path(percentEncoded: false)`。末尾に `/` が残るので、`WritePolicy.isContained` は `pathComponents` でたどる。
  - ゲームフォルダと保存先の中のシンボリックリンクは、行き先にかかわらず見せず、書かせない。選ばれたフォルダ自体と上の階層はリンクでもよい (`GameLocator` が実パスにしてから opener へ渡し、gameID もそこから作る)。
  - Range の無い要求はファイル全体を返す (MV の WebAudio が ogg/m4a を丸ごと読む)。ZipFS の deflate は Range のたびに全体を展開する。
  - URL のパスは正しい `%XX` だけをデコードし、ほかの `%` は残す (Chrome の file:// と同じ)。
- **エンジン**:
  - MZ はコアを後から読むので、解像度のフックは `Graphics` の定義を待つ。コアを `class` に書き換えたゲームでは `window.Graphics` が無いので、グローバルの `eval` で引く。
  - MZ のセーブは「unlink `x_` → rename `x`→`x_` → write `x` → unlink `x_`」、MV は上書き。rename の移動元は退避しない。
  - Tyrano は userAgent の `TyranoErectron` で Electron 版かを判定する (`hooks.ts` が Electron 版にだけ足す)。iframe や Worker で UA を見るゲームが出たら `WebPage.customUserAgent` を使う。
- **シム**: esbuild (`--target=safari26`) と TypeScript。`npm run build` が `tsc --noEmit` で型を確かめてから束ねる。ビルドプラグインのサンドボックスはネットワークを塞ぐので、`npm install` は外で行う。xcodebuild には `-skipPackagePluginValidation` を付ける。
