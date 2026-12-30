const { contextBridge, ipcRenderer } = require('electron');
if (location.protocol === 'file:') contextBridge.exposeInMainWorld('onyx', { use: address => ipcRenderer.invoke('use', address) });
else {
  contextBridge.exposeInMainWorld('OnyxShell', { alert: (title, words, chat) => ipcRenderer.send('alert', title, words, chat), busy: () => { } });
  ipcRenderer.on('chat', (_, chat) => { location.href = '/?chat=' + encodeURIComponent(chat); });
}
