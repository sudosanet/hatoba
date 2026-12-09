# Hatoba Sample

App Store の審査で試してもらうための短いノベルゲーム。シナリオと背景は自作で CC0 (`LICENSE.txt`)。

ここにはゲームの中身だけを置く。エンジン (`tyrano/`・`index.html`・`data/system/KeyConfig.js`) は、TyranoScript の公開リポジトリの決めた版から組み立てる。

```sh
OUT=<作業用フォルダ>/hatoba-sample
git clone -q https://github.com/ShikemokuMK/tyranoscript.git /tmp/tyrano && git -C /tmp/tyrano checkout -q 4868f30
mkdir -p "$OUT/data"/{image,fgimage,bgm,sound,video,others}
cp -R Samples/HatobaSample/. "$OUT/" && rm "$OUT/README.md"
cp -R /tmp/tyrano/tyrano /tmp/tyrano/index.html "$OUT/" && cp /tmp/tyrano/data/system/KeyConfig.js "$OUT/data/system/"
```

- `data/system/Config.tjs` は TyranoScript の既定から、タイトル・`projectID`・`configSave = file` (セーブを exe の隣に書く、配布版と同じ) だけを変えたもの。
- 遊び方: Enter かクリックで進み、選択肢を選ぶ。右下のメニューからセーブ・ロード。Space はメッセージ枠を隠す (TyranoScript の既定)。
