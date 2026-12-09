# Hatoba

[English](README.en.md) | 日本語

Windows 向けの HTML5 ゲームを、フォルダを開くだけで Mac で遊べるアプリです。

サイト: https://hatoba.sudosan.net/ja/ (遊べるゲーム・プライバシーポリシー・サポート)

![RPG のマップで会話している画面](docs/images/screenshot-1.png)

## できること

- ゲームのフォルダを**開くだけで遊べます**。ウィンドウにドロップするか、「開く」で選んでください。1 つの exe にまとめられたゲームも、そのまま開けます。
- ゲームの文章を **Mac の中で翻訳します**。訳すのは Mac の中だけなので、文章をどこにも送りません。翻訳モデル (PLaMo 3 Translate 0.8B) は、設定から一度ダウンロードすれば使えます。
- 画面を大きくしても**くっきり表示します**。拡大方式は Bilinear・Nearest Neighbor・Integer Scaling から選べます。WebGL のゲームは Retina の解像度で描き、大きな画像を waifu2x で 2 倍にすることもできます (試験的)。
- 知らないゲームも**安心して遊べます**。許可しない限り、ゲームはネットにつながらず、フォルダも書き換えません。書き換えを許可したときも、上書きの前にバックアップします。ゲームが外部のコマンドを実行しようとしたときは、いつも止めます。

![原文と、日本語に訳した同じ場面](docs/images/screenshot-3.png)

![同じドット絵を Bilinear と Nearest Neighbor で拡大した比較](docs/images/screenshot-4.png)

## 動作環境

macOS 27 以降で動きます。

## ビルド

Xcode 27.2 で `Hatoba.xcodeproj` を開き、Hatoba スキームをビルドします。コマンドでのビルドとテストは [docs/development.md](docs/development.md) にあります。

```sh
(cd Packages/HatobaKit/Sources/HatobaWeb/shim && npm install)
(cd Packages/HatobaKit && swift test)
```

仕様は [docs/02-spec.md](docs/02-spec.md)、構成は [docs/architecture.md](docs/architecture.md) にあります。

## ライセンス

Hatoba は [Apache License 2.0](LICENSE) で公開しています。使っているソフトウェアとモデルのライセンスは [NOTICE](NOTICE) にまとめています。

翻訳モデル (PLaMo 3 Translate) はアプリに含まれていません。ダウンロードの前に PLaMo Community License への同意をお願いしています。
