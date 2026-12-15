'use strict';
const $ = selector => document.querySelector(selector);
const $$ = selector => document.querySelectorAll(selector);
const setIcon = (control, name) => control.querySelector('use').setAttribute('href', '#' + name);
const samples = {
  change: {
    original: '<del>嗯，那个，</del>我们明天下午<del>三点，不对，</del>四点半见吧。',
    result: '我们明天下午<span><mark>四点半</mark>见吧。</span>',
    sound: 'media/change.mp3',
    note: '示例使用合成语音，网页不会打开你的麦克风。'
  },
  list: {
    original: '明天记得买牛奶，取快递，还有给妈妈打电话。',
    result: '明天记得：\n1. 买牛奶。\n2. 取快递。\n3. 给妈妈打电话。',
    sound: 'media/list.mp3',
    note: '自动分项示例来自 <a href="https://github.com/liuxiaoyusky/HushType/pull/4">PR #4</a>，按说话顺序整理成一条草稿。'
  },
  yue: {
    original: '我聽日<del>呢，</del>應該<del>係，呃，</del>冇時間過嚟。',
    result: '我<mark>聽日</mark>應該冇時間過嚟。',
    note: '保留粤语口语，用繁体字写下「聽日」和「冇」。'
  },
  mix: {
    original: '这个 project 我还没确认，<del>那个，</del>先不要发给客户。',
    result: '这个 <mark>project</mark> 我还没<span>确认，</span>先不要发给客户。',
    note: '普通话写简体，英文保留原文。请在发送前核对关键信息。'
  }
};

const nav = $('.mast');
const menu = $('.menu');
function setMenu(open) {
  nav.classList.toggle('open', open);
  menu.setAttribute('aria-expanded', String(open));
  menu.setAttribute('aria-label', open ? '收起菜单' : '展开菜单');
  menu.querySelector('path').setAttribute('d', open ? 'M5 5l14 14M19 5 5 19' : 'M3 8h18M3 16h18');
}
menu.addEventListener('click', () => setMenu(!nav.classList.contains('open')));
document.addEventListener('click', event => {
  if (nav.classList.contains('open') && !menu.contains(event.target)) setMenu(false);
});
document.addEventListener('keydown', event => {
  if (event.key === 'Escape' && nav.classList.contains('open')) {
    setMenu(false);
    menu.focus();
  }
});
nav.addEventListener('focusout', e => {
  if (nav.classList.contains('open') && e.relatedTarget && !nav.contains(e.relatedTarget)) setMenu(false);
});
const feedback = $('.feedback');
let reset;
function notify(message) {
  clearTimeout(reset);
  feedback.textContent = message;
  reset = setTimeout(() => { feedback.textContent = ''; }, 2200);
}
const sample = $('.sample');
const audio = $('#spoken-audio');
const replay = $('#replay');
const copy = $('#copy-result');
let current = 'change';
let correction, finish;
function showResult() {
  sample.classList.remove('reveal');
  void sample.offsetWidth;
  sample.classList.add('reveal');
}
function playback(playing) {
  clearTimeout(correction);
  clearTimeout(finish);
  sample.classList.remove('correcting');
  sample.classList.toggle('playing', playing);
  sample.classList.remove('reveal');
  setIcon(replay, playing ? 'pause' : 'play');
  $('#sound-label').textContent = playing ? '停止' : samples[current].sound ? '听原声' : '重播整理';
  const label = $('.examples [aria-pressed="true"]').textContent;
  replay.setAttribute('aria-label', (playing ? '停止' : '播放') + label + (samples[current].sound ? '示例原声' : '整理动画'));
  if (playing) {
    correction = setTimeout(() => sample.classList.add('correcting'), samples[current].sound ? 3660 : 820);
  }
}
function stop() {
  audio.pause();
  audio.currentTime = 0;
  playback(false);
}
audio.addEventListener('ended', () => {
  playback(false);
  showResult();
});
replay.addEventListener('click', async () => {
  if (sample.classList.contains('playing')) {
    stop();
    return;
  }
  if (!samples[current].sound) {
    playback(true);
    finish = setTimeout(() => {
      playback(false);
      showResult();
    }, 1530);
    return;
  }
  if (!audio.paused) {
    stop();
    return;
  }
  try {
    await audio.play();
    if (!audio.paused) playback(true);
  } catch (error) {
    if (error.name !== 'AbortError') notify('语音暂时无法播放，请稍后重试');
    playback(false);
  }
});
let copied;
copy.addEventListener('click', async () => {
  try {
    await navigator.clipboard.writeText($('#result').textContent);
    notify('已复制整理后的文字');
    setIcon(copy,'tick');
    clearTimeout(copied);
    copied = setTimeout(() => setIcon(copy,'copy'),2000);
  } catch {
    const selection = window.getSelection();
    selection.selectAllChildren($('#result'));
    notify('已选中文字，请用系统复制');
  }
});
$$('[data-example]').forEach(button => button.addEventListener('click', () => {
  const next = button.dataset.example;
  if (next === current) return;
  stop();
  current = next;
  $$('[data-example]').forEach(item => item.setAttribute('aria-pressed', String(item === button)));
  const example = samples[current];
  $('#original').innerHTML = example.original;
  $('#result').innerHTML = example.result;
  $('#demo-note').innerHTML = example.note;
  $('.valley').dataset.example = current;
  sample.setAttribute('lang', current === 'yue' ? 'zh-Hant' : 'zh-Hans');
  if (example.sound) audio.src = example.sound;
  setIcon(copy, 'copy');
  playback(false);
  showResult();
}));
$$('[data-option]').forEach(button => button.addEventListener('click', () => {
  $$('[data-option]').forEach(item => item.setAttribute('aria-pressed', String(item === button)));
  $$('.guide').forEach(article => { article.hidden = article.id !== button.dataset.option; });
}));

const dialog = $('#film');
$$('[data-guide], .local .text-action').forEach(link => link.addEventListener('click', () => {
  const guide = link.dataset.guide || 'local';
  $(`[data-option="${guide}"]`).click();
}));
const movie = dialog.querySelector('video');
const watch = $('#watch');
if (typeof dialog.showModal === 'function') {
  watch.addEventListener('click', event => {
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    event.preventDefault();
    stop();
    const portrait = matchMedia('(orientation: portrait)').matches;
    dialog.classList.toggle('portrait', portrait);
    movie.poster = portrait ? 'media/poster-portrait.jpg' : 'media/poster.jpg?v=prompt';
    movie.src = portrait ? watch.dataset.portrait : watch.href;
    dialog.showModal();
    movie.play().catch(() => {});
  });
  $('.close').addEventListener('click', () => dialog.close());
  dialog.addEventListener('click', event => {
    if (event.target === dialog) dialog.close();
  });
  dialog.addEventListener('close', () => {
    movie.pause();
    movie.removeAttribute('src');
    movie.load();
    watch.focus({preventScroll:true});
  });
}
document.addEventListener('visibilitychange', () => {
  if (document.hidden) {
    if (!audio.paused) stop();
    movie.pause();
  }
});
