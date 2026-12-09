//=============================================================================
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
