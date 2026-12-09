# Hatoba RPG Sample

マップと会話だけの小さな RPG。App Store の審査で試してもらうゲームで、App Store の画像もこれで撮る。タイトル画面を出さずに町のマップから始まり、ミオが話しかけて選択肢を出す。データ・画像・プラグインはすべて自作で CC0 (`LICENSE.txt`)。

ここにはゲームの中身だけを置く。エンジン (`index.html`・`js/main.js`・`js/rpg_*.js`・`js/libs`) は、RPG Maker MV のコアスクリプト (MIT) の決めた版から組み立てる。

```sh
OUT=<作業用フォルダ>/hatoba-rpg-sample
git clone -q https://github.com/rpgtkoolmv/corescript.git /tmp/mvcore && git -C /tmp/mvcore checkout -q 182e314
(cd Samples/HatobaRPGSample/tools && python3 build.py "$OUT" en /tmp/mvcore)
```

- `tools/build.py` は中身 (data・img・プラグイン・フォントの指定) を書き出す。3 つ目の引数にコアスクリプトの clone を渡すと、エンジンも組み立てて遊べるフォルダにする (`rpg_*.js` はコアスクリプトの `concat.js` と同じ順につなぐ。npm は使わない)。このフォルダの中身は `python3 build.py .. en` で作ったもの。
- 2 つ目の引数を `ja` にすると、会話と用語が日本語になる (翻訳の確かめに使う)。
- 絵は `tools/art.py` がコードで描く (16 ドットを 3 倍にしたドット絵)。タイルは B タイルだけを使う。
- フォントは Mac のヒラギノ (`fonts/gamefont.css` の `local()`)。フォントのファイルは置かない。
- `js/plugins/SampleBoot.js` は画面を 1104x624 にし、タイトルを飛ばしてマップから始める。
- 効果音・BGM は無い (システムの音の名前は空)。
