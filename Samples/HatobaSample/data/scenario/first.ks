; Hatoba Sample — Hatoba の動作確認用の短いノベルゲーム (シナリオと画像は CC0)
[title name="Hatoba Sample"]

; メッセージ枠
[position layer="message0" left=80 top=460 width=1120 height=220 page=fore visible=true color="0x000000" opacity=160]
[position layer="message0" page=fore margint="40" marginl="50" marginr="60" marginb="40"]
@layopt layer=message0 visible=true
[ptext name="chara_name_area" layer="message0" color="white" size=26 x=110 y=470]
[chara_config ptext="chara_name_area"]

; 右下のメニュー (セーブ・ロードなど)
[showmenubutton]

*start
[bg storage="harbor.png" time=500]
#
Welcome to Hatoba Sample.[p]
This short story checks that a game folder plays on a Mac.[p]
Use the menu button at the bottom right to save and load at any time.[p]

*choice
#
Where do you want to go?[r]
[glink text="Walk along the pier" target="*pier" x=420 y=200 width=440 color="blue"]
[glink text="Wait for the night" target="*night" x=420 y=300 width=440 color="blue"]
[s]

*pier
#
The sea breeze is gentle, and the gulls circle above the boats.[p]
@jump target="*end"

*night
[bg storage="night.png" time=800]
#
The harbor lights come on one by one.[p]
@jump target="*end"

*end
#
Thank you for playing. Choose again, or save and load from the menu.[p]
@jump target="*choice"
