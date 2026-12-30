// Shows the alerts the PC sends, and opens the right chat when one is tapped.
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('push', event => {
  const data = event.data ? event.data.json() : {};
  // iOS requires every push to show a notification
  event.waitUntil(self.registration.showNotification(data.title || 'Onyx',
    {body: data.body || '', icon: '/icon.png?v=onyx', tag: data.chat || 'onyx', data: {chat: data.chat}}));
});

self.addEventListener('notificationclick', event => {
  event.notification.close();
  const chat = event.notification.data && event.notification.data.chat;
  event.waitUntil(clients.matchAll({type: 'window', includeUncontrolled: true}).then(open => {
    if (!open.length) return clients.openWindow(chat ? '/?chat=' + encodeURIComponent(chat) : '/');
    if (chat) open[0].postMessage({chat});
    return open[0].focus();
  }));
});
