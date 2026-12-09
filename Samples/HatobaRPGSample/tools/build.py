# python3 build.py <出力先> <ja|en> [corescript]
# 自作素材の小さな MV のゲームの中身 (data・img・プラグイン・フォントの指定) を書く。
# RPG Maker MV のコアスクリプト (https://github.com/rpgtkoolmv/corescript、MIT) の clone を渡すと、
# エンジン (index.html・js) も組み立てて、そのまま遊べるフォルダにする。
import json, random, shutil, sys, pathlib
from png import Img
from art import *

dst, lang = pathlib.Path(sys.argv[1]).resolve(), sys.argv[2]
for d in ['data','img/tilesets','img/characters','img/system','js/plugins','fonts']:
    (dst/d).mkdir(parents=True, exist_ok=True)
T = {'en': 'Hatoba RPG Sample', 'ja': 'Hatoba RPG サンプル'}[lang]
if len(sys.argv) > 3:
    core = pathlib.Path(sys.argv[3])
    for name in ['rpg_core','rpg_managers','rpg_objects','rpg_scenes','rpg_sprites','rpg_windows']:  # concat.js と同じ
        order = json.loads((core/f'{name}.json').read_text())
        (dst/'js'/f'{name}.js').write_text('\n'.join((core/f).read_text() for f in order))
    shutil.copytree(core/'js/libs', dst/'js/libs', dirs_exist_ok=True)
    shutil.copy(core/'js/main.js', dst/'js/main.js')
    shutil.copy(core/'template/index.html', dst/'index.html')
# フォントは Mac のヒラギノを使う (Hatoba は Mac だけで動くので、フォントのファイルを持たない)
(dst/'fonts/gamefont.css').write_text('@font-face {\n    font-family: GameFont;\n    src: local("HiraginoSans-W4"), local("Hiragino Sans");\n}\n')
(dst/'package.json').write_text(json.dumps({'name':'hatoba-rpg-sample','main':'index.html','window':{'title':T,'width':1104,'height':624,'position':'center'}}, indent=1) + '\n')

# ---- タイルセット B (768x768) ----
sheet = Img(768,768)
FLAGS = [0]*8192; FLAGS[0] = 0x10
def put(tid, img, flag):
    x = (tid % 8 + (tid // 128) * 8) * 48; y = ((tid % 128) // 8) * 48
    sheet.blit(img, x, y, 3); FLAGS[tid] = flag
GRASS = [1,2,3]
for i, t in enumerate(GRASS): put(t, grass(i+1), 0)
put(4, flowers(1), 0); put(5, flowers(2), 0)
for m in range(16):
    mask = [(m >> i) & 1 for i in range(4)]
    put(6+m, edged(path_px, mask, grass(9), 2, None), 0)
    put(22+m, edged(water_px, mask, grass(7), 3, PAL['c']), 0x0f)
tr = tree(); top = Img(16,16); bot = Img(16,16)
for y in range(16):
    for x in range(16): top.set(x,y,tr.get(x,y)); bot.set(x,y,tr.get(x,y+16))
put(38, top, 0x10); put(39, bot, 0x0f)
hs = house()
for i in range(9):
    part = Img(16,16)
    for y in range(16):
        for x in range(16): part.set(x,y,hs.get((i%3)*16+x,(i//3)*16+y))
    put(40+i, part, 0x0f)
put(49, fence(), 0x0f); put(50, sign(), 0x0f); put(51, rock(), 0x0f); put(52, bush(), 0x0f)
sheet.save(dst/'img/tilesets/Hatoba_B.png')

# ---- マップ (23x13 = 画面 1 枚) ----
W, Hh = 23, 13
L = [[0]*(W*Hh) for _ in range(6)]
rnd = random.Random(3)
def at(z, x, y, t): L[z][y*W+x] = t
for y in range(Hh):
    for x in range(W): at(0, x, y, rnd.choice(GRASS + [1, 1]))
path = {(3,4),(3,5)} | {(x,6) for x in range(3,23)} | {(11,y) for y in range(6,13)}
pond = {(x,y) for x in range(16,21) for y in range(2,5)} | {(17,5),(18,5),(19,5)}
def kind(cells, base):
    for x, y in cells:
        m = sum(((nx, ny) in cells or not (0 <= nx < W and 0 <= ny < Hh)) << i
                for i, (nx, ny) in enumerate([(x,y-1),(x+1,y),(x,y+1),(x-1,y)]))
        at(0, x, y, base + m)
kind(path, 6); kind(pond, 22)
for i in range(9): at(1, 2 + i%3, 1 + i//3, 40+i)
for x, y in [(7,1),(9,2),(13,1),(14,3),(22,2),(1,6),(0,9),(6,9),(15,9),(21,8),(22,11),(8,11)]:
    at(1, x, y, 39); at(2, x, y-1, 38)
for x in range(5, 10): at(1, x, 5, 49)
for x, y in [(6,3),(10,4),(12,9),(4,8),(19,7),(14,11),(2,11),(17,10)]: at(1, x, y, rnd.choice([4,5]))
at(1, 15, 7, 50); at(1, 21, 6, 52); at(1, 13, 4, 51); at(1, 0, 4, 52); at(1, 9, 8, 52)

def page(image, lst, trigger=0, move=0, cond=None):
    c = {'actorId':1,'actorValid':False,'itemId':1,'itemValid':False,'selfSwitchCh':'A','selfSwitchValid':False,
         'switch1Id':1,'switch1Valid':False,'switch2Id':1,'switch2Valid':False,'variableId':1,'variableValid':False,'variableValue':0}
    if cond: c.update(cond)
    return {'conditions':c,'directionFix':False,'image':{'characterIndex':0,'characterName':image[0],'direction':image[1],'pattern':1,'tileId':0},
            'list':lst + [{'code':0,'indent':0,'parameters':[]}],'moveFrequency':3,
            'moveRoute':{'list':[{'code':0,'parameters':[]}],'repeat':True,'skippable':False,'wait':False},
            'moveSpeed':3,'moveType':move,'priorityType':1,'stepAnime':False,'through':False,'trigger':trigger,'walkAnime':True}
def text(name, lines, ind=0):  # MV には名前の枠が無いので、1 行目に色を付けて出す
    return [{'code':101,'indent':ind,'parameters':['',0,0,2]}] + [{'code':401,'indent':ind,'parameters':[l]} for l in ['\\C[6]' + name + '\\C[0]'] + lines]

S = {
 'en': {'mio':'Mio','hello':['Good morning, Ren!','The boat to the island leaves at noon.'],'ask':['Where do you want to go first?'],
        'choices':['To the harbor','Into the forest','Around town'],
        'after':[['The harbor it is. Let\'s go!'],['The forest? Stay on the path.'],['Then let\'s buy bread first.']],
        'again':['See you at the harbor at noon!'],'old':'Old Sailor','oldline':['The sea is calm today.','Good weather for a trip.'],
        'actors':['Ren','Aki'],'class':'Traveler'},
 'ja': {'mio':'ミオ','hello':['おはよう、レン！','島へ行く船は、お昼に出るよ。'],'ask':['最初にどこへ行く？'],
        'choices':['港へ行く','森を抜ける','町を歩く'],
        'after':[['じゃあ港だね。行こう！'],['森？ 道からそれないでね。'],['なら、先にパンを買おう。']],
        'again':['お昼に港でね！'],'old':'船乗りのじいさん','oldline':['今日の海はおだやかじゃ。','旅にはいい日和じゃよ。'],
        'actors':['レン','アキ'],'class':'旅人'},
}[lang]
ch = [{'code':102,'indent':0,'parameters':[S['choices'],-1,0,2,0]}]
for i, a in enumerate(S['after']):
    ch += [{'code':402,'indent':0,'parameters':[i,S['choices'][i]]}] + text(S['mio'], a, 1) + [{'code':0,'indent':1,'parameters':[]}]
ch += [{'code':404,'indent':0,'parameters':[]}]
face_up = [{'code':205,'indent':0,'parameters':[-1,{'list':[{'code':19},{'code':0}],'repeat':False,'skippable':False,'wait':True}]}]
events = [None,
 {'id':1,'name':'Mio','note':'','x':11,'y':4,'pages':[
   page(('$Mio',2), face_up + text(S['mio'], S['hello']) + text(S['mio'], S['ask']) + ch +
        [{'code':123,'indent':0,'parameters':['A',0]}], trigger=3),
   page(('$Mio',2), text(S['mio'], S['again']), cond={'selfSwitchValid':True})]},
 {'id':2,'name':'Sailor','note':'','x':18,'y':7,'pages':[page(('$Sailor',4), text(S['old'], S['oldline']), move=1)]},
 {'id':3,'name':'Cat','note':'','x':7,'y':7,'pages':[page(('$Cat',2), [], move=1)]},
]
mp = {'autoplayBgm':False,'autoplayBgs':False,'battleback1Name':'','battleback2Name':'','bgm':{'name':'','pan':0,'pitch':100,'volume':90},
      'bgs':{'name':'','pan':0,'pitch':100,'volume':90},'disableDashing':False,'displayName':'','encounterList':[],'encounterStep':30,
      'height':Hh,'note':'','parallaxLoopX':False,'parallaxLoopY':False,'parallaxName':'','parallaxShow':True,'parallaxSx':0,'parallaxSy':0,
      'scrollType':0,'specifyBattleback':False,'tilesetId':1,'width':W,'data':sum(L, []),'events':events}

# ---- キャラ ----
character(['#7a4a2a','#4a8ae8','#2f62b8','#3a3a5a']).save(dst/'img/characters/$Ren.png')
character(['#2a2a3a','#e85a5a','#b83a3a','#3a3a5a']).save(dst/'img/characters/$Aki.png')
character(['#ff9a3a','#ff6fa0','#d0487a','#f0f0f0']).save(dst/'img/characters/$Mio.png')
character(['#d8d8e0','#3a6ac8','#f0f0f0','#4a4a6a']).save(dst/'img/characters/$Sailor.png')
cat = Img(144,192)
CAT = ['................','................','................','................','..k.k...........','.kokok..........',
       '.kooookkkkkkk...','.kokoko.ooooook.','.koooookoooooook','..kkkkoooooooook','.....koooooooook','.....koookkooook',
       '.....kook..kook.','.....kkk....kkk.','................','................']
from png import grid
cg = grid(CAT, PAL)
for row, flip in [(0,False),(1,False),(2,True),(3,False)]:
    for f in range(3): cat.blit(cg, f*48, row*48 + (f == 1), 3, flip)
cat.save(dst/'img/characters/$Cat.png')

window_skin().save(dst/'img/system/Window.png')
for n, w, h in [('IconSet',512,640),('Balloon',384,720),('Shadow1',48,48),('Shadow2',82,38),('Damage',48,48),('States',768,960),
                ('Weapons1',576,384),('Weapons2',576,384),('Weapons3',576,384),('ButtonSet',528,96),('GameOver',48,48)]:
    Img(w,h).save(dst/f'img/system/{n}.png')

# ---- データ ----
def dump(name, v): (dst/'data'/f'{name}.json').write_text(json.dumps(v, ensure_ascii=False))
sound = lambda: {'name':'','pan':0,'pitch':100,'volume':90}
dump('Actors', [None] + [{'id':i+1,'battlerName':'','characterIndex':0,'characterName':['$Ren','$Aki'][i],'classId':1,'equips':[0,0,0,0,0],
     'faceIndex':0,'faceName':'','traits':[],'initialLevel':1,'maxLevel':99,'name':n,'nickname':'','note':'','profile':''} for i, n in enumerate(S['actors'])])
dump('Classes', [None, {'id':1,'expParams':[30,20,30,30],'traits':[],'learnings':[],'name':S['class'],'note':'',
     'params':[[0]+[b + l*s for l in range(1,100)] for b, s in [(100,20),(20,5),(10,2),(10,2),(10,2),(10,2),(10,2),(10,2)]]}])
for n in ['Animations','Armors','CommonEvents','Enemies','Items','Skills','States','Troops','Weapons']: dump(n, [None])
dump('Tilesets', [None, {'id':1,'flags':FLAGS,'mode':1,'name':'Hatoba','note':'','tilesetNames':['','','','','','Hatoba_B','','','']}])
dump('MapInfos', [None, {'id':1,'expanded':False,'name':'Town','order':1,'parentId':0,'scrollX':0,'scrollY':0}])
dump('Map001', mp)
terms = {
 'en': (['Level','Lv','HP','HP','MP','MP','TP','TP','EXP','EXP'],
        ['Fight','Escape','Attack','Guard','Item','Skill','Equip','Status','Formation','Save','Game End','Options','Weapon','Armor','Key Item','Equip','Optimize','Clear','New Game','Continue','','To Title','Cancel','','Buy','Sell'],
        ['Max HP','Max MP','Attack','Defense','M.Attack','M.Defense','Agility','Luck','Hit','Evasion']),
 'ja': (['レベル','Lv','HP','HP','MP','MP','TP','TP','経験値','EXP'],
        ['戦う','逃げる','攻撃','防御','アイテム','スキル','装備','ステータス','並び替え','セーブ','ゲーム終了','オプション','武器','防具','大事なもの','装備','最強装備','全て外す','ニューゲーム','コンティニュー','','タイトルへ','やめる','','購入する','売却する'],
        ['最大HP','最大MP','攻撃力','防御力','魔法力','魔法防御','敏捷性','運','命中率','回避率']),
}[lang]
msgs = ['alwaysDash','commandRemember','touchUI','bgmVolume','bgsVolume','meVolume','seVolume','possession','expTotal','expNext','saveMessage',
        'loadMessage','file','autosave','partyName','emerge','preemptive','surprise','escapeStart','escapeFailure','victory','defeat','obtainExp',
        'obtainGold','obtainItem','levelUp','obtainSkill','useItem','criticalToEnemy','criticalToActor','actorDamage','actorRecovery','actorGain',
        'actorLoss','actorDrain','actorNoDamage','actorNoHit','enemyDamage','enemyRecovery','enemyGain','enemyLoss','enemyDrain','enemyNoDamage',
        'enemyNoHit','evasion','magicEvasion','magicReflection','counterAttack','substitute','buffAdd','debuffAdd','buffRemove','actionFailure']
vehicle = lambda i: {'bgm':sound(),'characterIndex':i,'characterName':'','startMapId':0,'startX':0,'startY':0}
dump('System', {
 'airship':vehicle(3),'boat':vehicle(0),'ship':vehicle(1),'armorTypes':['',''],'attackMotions':[{'type':0,'weaponImageId':0}],
 'battleBgm':sound(),'battleback1Name':'','battleback2Name':'','battlerHue':0,'battlerName':'','battleSystem':0,'currencyUnit':'G',
 'defeatMe':sound(),'editMapId':1,'elements':['',''],'equipTypes':['','','','',''],'gameTitle':T,'gameoverMe':sound(),
 'itemCategories':[True,True,True,True],'locale':'en_US' if lang == 'en' else 'ja_JP','magicSkills':[],'menuCommands':[True]*6,
 'optAutosave':False,'optDisplayTp':True,'optDrawTitle':True,'optExtraExp':False,'optFloorDeath':False,'optFollowers':True,
 'optKeyItemsNumber':False,'optSideView':False,'optSlipDeath':False,'optTransparent':False,'optSplashScreen':False,'partyMembers':[1,2],
 'skillTypes':[''],'sounds':[sound() for _ in range(24)],'startMapId':1,'startX':11,'startY':6,'switches':['']*21,
 'terms':{'basic':terms[0],'commands':terms[1],'params':terms[2],'messages':{m:'' for m in msgs}},
 'testBattlers':[],'testTroopId':0,'title1Name':'','title2Name':'','titleBgm':sound(),'titleCommandWindow':{'background':0,'offsetX':0,'offsetY':0},
 'variables':['']*21,'versionId':1,'victoryMe':sound(),'weaponTypes':[''],'windowTone':[0,0,0,0],'tileSize':48,
 'hasEncryptedImages':False,'hasEncryptedAudio':False})

(dst/'js/plugins/SampleBoot.js').write_text('''//=============================================================================
// SampleBoot.js
//=============================================================================
/*:
 * @plugindesc 画面を 1104x624 にし、タイトルを出さずにマップから始める。
 */
SceneManager._screenWidth = SceneManager._boxWidth = 1104;
SceneManager._screenHeight = SceneManager._boxHeight = 624;
Scene_Boot.prototype.start = function() {
    Scene_Base.prototype.start.call(this);
    this.checkPlayerLocation();
    DataManager.setupNewGame();
    SceneManager.goto(Scene_Map);
    this.updateDocumentTitle();
};
''')
(dst/'js/plugins.js').write_text('var $plugins =\n[\n{"name":"SampleBoot","status":true,"description":"","parameters":{}}\n];\n')
print('built', dst)
