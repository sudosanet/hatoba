// Electron で配るときの入口 (Hatoba はこれを使わず index.html を開く)
const { app, BrowserWindow } = require('electron');
app.whenReady().then(() => {
  const win = new BrowserWindow({ width: 1280, height: 720, useContentSize: true });
  win.setMenu(null);
  win.loadFile('index.html');
});
app.on('window-all-closed', () => app.quit());
