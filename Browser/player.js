(function (command) {
  "use strict";
  if (location.protocol !== "https:" || !/^music\.yandex\.(ru|com|kz|by|uz|com\.tr)$/.test(location.hostname)) return "NOTAB";
  const first = (root, selectors) => {
    for (const selector of selectors) {
      const match = root.querySelector(selector);
      if (match) return match;
    }
  };
  const signIn = document.querySelector('[class*="NavbarDesktopUnauthorizedBar_title__"]');
  const offer = document.querySelector('button[class*="VibePageFreemiumBlock_button__"]');
  if (signIn || (offer && /^войти(?:\s|$)/i.test((offer.textContent || '').trim()))) {
    return 'NEEDSLOGIN';
  }
  const vibePlay = document.querySelector('button[class*="VibePlayerControls_playButton__"]');
  const vibeControls = vibePlay && vibePlay.closest('[class*="VibePlayerControls_"]:not(button):not(svg)');
  const root = vibeControls || first(document, [
    '[data-test-id="PLAYERBAR_DESKTOP"]', '[data-testid="PLAYERBAR_DESKTOP"]',
    '[class*="PlayerBarDesktop_root__"]', '[class*="PlayerBarDesktopWithBackgroundProgressBar_root__"]',
    '[class*="PlayerBarDesktop"]', '[data-test-id="VIBE_PLAYERBAR"]', '[class*="VibePlayerBar_root__"]', '.player-controls'
  ]);
  const media = Array.from(document.querySelectorAll("audio,video")).filter(e => e.currentSrc);
  const el = media.find(e => !e.paused) || media[0];
  const session = navigator.mediaSession;
  const meta = session && session.metadata;
  const old = window.externalAPI;
  const controls = {
    playPause: ['[class*="VibePlayerControls_playButton__"]', '[class*="PlayerControlsDesktop_playButton__"]', '.player-controls__btn_play'],
    next: ['[class*="PlayerControlsDesktop_nextButton__"]', '.player-controls__btn_next'],
    previous: ['[class*="PlayerControlsDesktop_prevButton__"]', '.player-controls__btn_prev']
  };
  const words = {
    playPause: /^(слушать|играть|воспроизвести|воспроизведение|пауза|продолжить|play|pause|resume)(?:$|[ .(])/i,
    next: /^(следующий|следующая|впер[её]д|next)(?:$|[ .(])/i,
    previous: /^(предыдущий|предыдущая|назад|previous)(?:$|[ .(])/i
  };
  const ids = {playPause: ["PLAY_BUTTON","PAUSE_BUTTON","PLAY_PAUSE_BUTTON","BUTTON_PLAY"], next: ["NEXT_BUTTON","NEXT_TRACK_BUTTON","BUTTON_NEXT"], previous: ["PREV_BUTTON","PREVIOUS_BUTTON","PREVIOUS_TRACK_BUTTON","BUTTON_PREV"]};
  function labeledButton(scope, key, selector = 'button,[role="button"]') {
    return Array.from(scope.querySelectorAll(selector)).find(e =>
      ['aria-label','title'].some(a => words[key].test((e.getAttribute(a) || '').trim())));
  }
  function button(key) {
    if (!controls[key]) return;
    if (vibePlay && key === 'playPause') return vibePlay;
    if (!root) return vibePlay && labeledButton(document, key, 'button[class*="VibePlayerControls_skipButton__"]');
    return first(root, [
      ...ids[key].flatMap(id => ['[data-test-id="' + id + '"]','[data-testid="' + id + '"]']),
      ...controls[key]
    ]) || labeledButton(root, key) || (vibePlay && key !== 'playPause' &&
      labeledButton(document, key, 'button[class*="VibePlayerControls_skipButton__"]'));
  }
  if (command !== "state") {
    const ensurePlay = command === 'start' || command === 'ensurePlay';
    const ensurePause = command === 'ensurePause';
    const action = ensurePlay || ensurePause ? 'playPause' : command;
    const b = button(action);
    const playing = session && session.playbackState !== 'none' ? session.playbackState === 'playing' :
      el ? !el.paused : /^(пауза|pause)$/i.test((b && b.getAttribute('aria-label')) || '');
    if (command === 'start' && (playing || (el && !el.paused))) return 'OK';
    if ((ensurePlay && playing) || (ensurePause && !playing)) return 'AT_TARGET';
    const result = command === 'playPause' ? (playing ? 'PAUSING' : 'STARTING') : 'OK';
    if (b && !b.disabled && b.getAttribute('aria-disabled') !== 'true') { b.click(); return result; }
    const method = {playPause:'togglePause',next:'next',previous:'prev'}[action];
    if (method && old && typeof old[method] === 'function') { old[method](); return result; }
    if (action === 'playPause' && el) {
      if (el.paused) el.play().catch(() => {});
      else el.pause();
      return result;
    }
    return "NOCONTROL";
  }
  function text(selectors) {
    const elem = root && first(root, selectors);
    return elem ? (elem.textContent || '').trim() : '';
  }
  let legacyTrack, legacyProgress;
  try { legacyTrack = old && old.getCurrentTrack && old.getCurrentTrack(); } catch (_) {}
  try { legacyProgress = old && old.getProgress && old.getProgress(); } catch (_) {}
  const title = (meta && meta.title) || (legacyTrack && legacyTrack.title) || text([
    '[data-test-id="PLAYERBAR_DESKTOP_TITLE"]','[class*="Meta_title"]',
    '[class*="TrackMeta_title"]','[class*="PlayerBarDesktop_trackTitle"]','.track__title'
  ]);
  if (!title) return 'NOPLAYER';
  const artist = (meta && meta.artist) || (legacyTrack && Array.isArray(legacyTrack.artists) &&
    legacyTrack.artists.map(a => a.title || a.name).filter(Boolean).join(', ')) ||
    text(['[data-test-id="PLAYERBAR_DESKTOP_ARTISTS"]','[class*="Meta_artists"]','[class*="TrackMeta_artists"]','.track__artists']);
  const image = root && first(root, ['[data-test-id="PLAYERBAR_DESKTOP_COVER_CONTAINER"] img','[class*="Cover"] img','img[src*="avatars"]','img']);
  const art = meta && meta.artwork && meta.artwork.length ? meta.artwork[meta.artwork.length - 1].src : '';
  let artwork = art || (image && (image.currentSrc || image.src)) || '';
  if (!artwork && legacyTrack && legacyTrack.cover) {
    let candidate = typeof legacyTrack.cover === 'string' ? legacyTrack.cover : legacyTrack.cover.uri || '';
    artwork = candidate ? (/^https?:\/\//.test(candidate) ? candidate : 'https://' + candidate.replace(/^\/\//, '')).replace(/%%/g, '400x400') : '';
  }
  let playing = session && session.playbackState === 'playing';
  if (!session || session.playbackState === 'none') {
    try {
      if (old && typeof old.isPlaying === 'function') playing = old.isPlaying();
      else playing = el ? !el.paused : /пауза|pause/i.test((button('playPause') || {getAttribute:()=>''}).getAttribute('aria-label') || '');
    } catch (_) { playing = el ? !el.paused : false; }
  }
  return JSON.stringify({title, artist, artwork, playing: !!playing,
    elapsed: el && Number.isFinite(el.currentTime) ? el.currentTime : Number(legacyProgress && legacyProgress.position) || 0,
    duration: el && Number.isFinite(el.duration) ? el.duration : Number(legacyProgress && legacyProgress.duration) || 0});
})
