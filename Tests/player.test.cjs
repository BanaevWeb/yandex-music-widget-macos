const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const script = fs.readFileSync(require('node:path').join(__dirname, '../Browser/player.js'), 'utf8');
const run = (action, context) =>
  vm.runInNewContext(script.trim() + '(' + JSON.stringify(action) + ')', context);
const clicks = [];
const makeButton = (key, disabled = false) => ({
  disabled, getAttribute: name => name === 'aria-label' ? 'Пауза' : null,
  click: () => clicks.push(key)
});
const buttons = {
  '[data-test-id="PAUSE_BUTTON"]': makeButton('pause'),
  '[data-test-id="NEXT_TRACK_BUTTON"]': makeButton('next'),
  '[data-test-id="PREVIOUS_TRACK_BUTTON"]': makeButton('previous')
};
const audio = { currentSrc: 'blob:demo', paused: false, currentTime: 7, duration: 80 };
const root = { querySelector: key => buttons[key], querySelectorAll: () => [] };
const context = {
  location: { protocol: 'https:', hostname: 'music.yandex.ru' },
  document: {
    querySelector: key => key === '[data-test-id="PLAYERBAR_DESKTOP"]' ? root : undefined,
    querySelectorAll: () => [audio]
  },
  navigator: {mediaSession: {playbackState: 'playing', metadata: {
    title: 'Первый', artist: 'Исполнитель', artwork: [{src:'https://avatars.yandex.net/test1'}]
  }}},
  window: {}
};
const first = JSON.parse(run('state', context));
assert.deepEqual(first, {title:'Первый', artist:'Исполнитель', artwork:'https://avatars.yandex.net/test1', playing:true, elapsed:7, duration:80});
assert.equal(run('playPause', context), 'PAUSING');
assert.equal(run('ensurePlay', context), 'AT_TARGET');
for (const action of ['next','previous']) assert.equal(run(action, context), 'OK');
assert.deepEqual(clicks, ['pause','next','previous']);
buttons['[data-test-id="NEXT_TRACK_BUTTON"]'].disabled = true;
assert.equal(run('next', context), 'NOCONTROL');
assert.equal(run('other', context), 'NOCONTROL');
context.navigator.mediaSession.metadata = {title:'Второй', artist:'Другой', artwork:[{src:'https://avatars.yandex.net/test2'}]};
context.navigator.mediaSession.playbackState = 'paused';
const second = JSON.parse(run('state', context));
assert.equal(second.title, 'Второй');
assert.equal(second.artwork, 'https://avatars.yandex.net/test2');
assert.equal(second.playing, false);
assert.equal(run('ensurePause', context), 'AT_TARGET');
context.navigator.mediaSession.metadata = null;
assert.equal(run('state', context), 'NOPLAYER');
context.window.externalAPI = {
  getCurrentTrack: () => ({title:'Старый интерфейс',artists:[{title:'Певец'}],cover:'avatars.yandex.net/%%'}),
  isPlaying: () => false
};
assert.equal(JSON.parse(run('state', context)).artwork, 'https://avatars.yandex.net/400x400');
assert.equal(run('state', {...context, location: { protocol:'https:',hostname:'music.yandex.ru.evil.test' }}), 'NOTAB');
const signedOut = {
  ...context,
  document: {
    ...context.document,
    querySelector: key => key.includes('NavbarDesktopUnauthorizedBar') ? {} : context.document.querySelector(key)
  }
};
assert.equal(run('state', signedOut), 'NEEDSLOGIN');
assert.equal(run('playPause', signedOut), 'NEEDSLOGIN');
const clicksBefore = clicks.length;
assert.equal(run('start', context), 'OK');
assert.equal(clicks.length, clicksBefore, 'Авторизация не должна ставить уже играющий трек на паузу');
console.log('PASS: метаданные, обложка, кнопки, отсутствие трека, фильтр домена, вход и возобновление.');
