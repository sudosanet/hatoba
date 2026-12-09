# Hatoba

Windows 向けに配布された Web 技術のゲームを、フォルダのまま Mac で遊べるアプリ。

![RPG のマップで会話している画面](docs/images/screenshot-1.png)

## できること

- **フォルダを開くだけで遊べる。** ゲームのフォルダをウィンドウにドロップするか、選んで開く。exe に固められたゲームもそのまま開ける。
- **ゲームの文章を翻訳する。** 翻訳は Mac の中で行い、ゲームの文章はどこにも送らない。翻訳モデル (PLaMo 3 Translate 0.8B) は、使うときに設定から 1 回だけダウンロードする。
- **きれいに大きく表示する。** 拡大方式は Bilinear・Nearest Neighbor・Integer Scaling から選べる。Retina の解像度で描き、大きな画像を waifu2x で 2 倍にする機能もある (試験的)。
- **安全に遊べる。** ネット接続とゲームのフォルダの書き換えは、どちらも許可するまでオフ。書き換えを許可したときも、上書きする前にバックアップする。ゲームが外部のコマンドを実行しようとしても、いつも止める。

![原文と、日本語に訳した同じ場面](docs/images/screenshot-3.png)

![同じドット絵を Bilinear と Nearest Neighbor で拡大した比較](docs/images/screenshot-4.png)

## 動作環境

macOS 27 以降。

## ビルド

Xcode 27.2 で `Hatoba.xcodeproj` を開いてビルドする。コマンドでのビルドとテストは [docs/development.md](docs/development.md) を見る。

```sh
(cd Packages/HatobaKit/Sources/HatobaWeb/shim && npm install)
(cd Packages/HatobaKit && swift test)
```

仕様は [docs/02-spec.md](docs/02-spec.md)、構成は [docs/architecture.md](docs/architecture.md) にある。

## ライセンス

Hatoba は [Apache License 2.0](LICENSE) で公開している。使っているほかのソフトウェアとモデルのライセンスは [NOTICE](NOTICE) にまとめた。

翻訳モデル (PLaMo 3 Translate) はアプリに含めていない。ダウンロードする前に PLaMo Community License への同意を求める。
