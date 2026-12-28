const $ = selector => document.querySelector(selector)
const all = selector => [...document.querySelectorAll(selector)]
const pages = all('main section')
const links = all('nav a')
const dialog = $('dialog')
const media = $('#media')
const reduce = matchMedia('(prefers-reduced-motion: reduce)')
const sound = $('#sound')
const tap = new Audio('assets/tap.wav')
tap.volume = .38
const toggle = $('#toggle')
let current = 0
let lastChange = -1000
let feature = 0
let teaser = 1
let mode = 0
let checkedRelease = false
const cycle = (i, count) => (i + count) % count

const rail = links.map((link, i) => {
  const a = document.createElement('a')
  a.href = link.hash
  a.title = link.textContent
  a.setAttribute('aria-label', link.textContent)
  a.innerHTML = '<small>0' + (i + 1) + '</small>'
  $('aside').append(a)
  return a
})

function menu(open) {
  document.body.classList.toggle('menu-open', open)
  toggle.setAttribute('aria-expanded', open)
  toggle.setAttribute('aria-label', open ? '关闭导航' : '打开导航')
  toggle.querySelector('use').setAttribute('href', open ? '#cross' : '#menu')
  $('main').inert = open
  $('#scroll').inert = open
}
const menuOpen = () => toggle.getAttribute('aria-expanded') === 'true'
toggle.onclick = () => menu(!menuOpen())
window.addEventListener('resize', () => {
  if (menuOpen() && toggle.offsetWidth === 0) menu(false)
})
document.addEventListener('click', event => {
  if (menuOpen() && !event.target.closest('#toggle') && !event.target.closest('.tools')) menu(false)
  if (!event.target.closest('a,button,summary')) return
  if (sound.getAttribute('aria-pressed') === 'true') {
    tap.currentTime = 0
    tap.play().catch(() => {})
  }
})
sound.onclick = () => {
  const on = sound.getAttribute('aria-pressed') !== 'true'
  sound.setAttribute('aria-pressed', on)
  sound.title = on ? '关闭交互音效' : '开启交互音效'
  sound.setAttribute('aria-label', sound.title)
}

function route() {
  if (dialog.open) dialog.close()
  menu(false)
  current = Math.max(0, links.findIndex(a => a.hash === location.hash))
  document.body.dataset.page = pages[current].id
  pages.forEach((page, i) => {
    page.inert = current !== i
    page.classList.toggle('active', current === i)
    page.classList.toggle('past', i < current)
    for (const a of [links[i], rail[i]]) a.setAttribute('aria-current', i === current ? 'page' : 'false')
  })
  const scroll = $('#scroll')
  const end = current === pages.length - 1
  if (end && !checkedRelease) {
    checkedRelease = true
    latest().catch(() => {})
  }
  scroll.href = end ? '#home' : links[current + 1].hash
  scroll.setAttribute('aria-label', end ? '返回首页' : '下一屏')
  scroll.querySelector('span').textContent = end ? 'BACK TO TOP' : 'SCROLL DOWN'
  lastChange = performance.now()
}
function step(by) {
  if (links[current + by]) location.hash = links[current + by].hash
}
window.addEventListener('hashchange', route)

const features = [
  ['white', '实时查看网络状态', '分别查看校园账号、Wi-Fi 和公网状态。实时上下行曲线和多站点检测结果，在同一页就能看清。'],
  ['pin', '回看最近 900 轮检测', '本次运行最多保留 900 轮检测。点击「上次失败」，回到异常发生时，查看各站响应耗时和当时网速。'],
  ['brief', '查看每次断网的经过', '打开异常明细，查看断网时刻、恢复耗时和当时的监测模式。记录仍在回放范围内时，可直接跳回那一轮。'],
  ['select', '启动游戏自动切换模式', '从 Steam 游戏库选择已安装的游戏，勾选要监测的进程。游戏启动时自动切换模式，退出后恢复原设置。'],
  ['indigo', '让界面跟随系统明暗', '选择浅色、深色或跟随系统。还可以自定义主题色、卡片圆角、紧凑布局和本地壁纸。']
]
function appear(el) {
  if (!reduce.matches) el.animate([{ opacity: .15, transform: 'translateY(9px)' }, { opacity: 1, transform: 'none' }], {duration:350,easing:'ease-out'})
}
const buttons = all('.feature-list button')
function showFeature(i) {
  feature = cycle(i, features.length)
  const [file, , description] = features[feature]
  buttons.forEach((button,k) => button.setAttribute('aria-pressed', k === feature))
  $('#shot').src = 'assets/' + file + '.webp'
  $('#shot').alt = buttons[feature].lastChild.textContent + '界面'
  $('#description').textContent = description
  appear($('.showcase'))
}
buttons.forEach((button,i) => button.onclick = () => showFeature(i))
function preview(by) {
  teaser = cycle(teaser + by, features.length)
  const [file,title] = features[teaser]
  $('#peek img').src = 'assets/' + file + '.webp'
  $('#peek b').textContent = title
  appear($('#peek'))
}
$('#peek').onclick = () => showFeature(teaser)
all('[data-shift]').forEach(b => b.onclick = () => preview(Number(b.dataset.shift)))

const modes = [
  '<small>19:31:40</small><b>↓ 6.92 MB/s</b><em>↑ 3.36 MB/s</em>',
  '<b>网络已中断</b><small>断网于 19:31:38</small><b>00:01</b>',
  '<b>网络已恢复</b><small>断网时长</small><b>00:02</b>',
  '<small>已切换至</small><b>游戏模式</b>'
]
const states = all('.states button')
function showIsland(i) {
  mode = cycle(i, modes.length)
  states.forEach((b,k) => b.setAttribute('aria-pressed', k === mode))
  const island = $('.capsule')
  island.dataset.mode = mode
  island.innerHTML = modes[mode]
  for (const el of island.children) appear(el)
}
states.forEach((button,i) => button.onclick = () => showIsland(i))
function change(by) {
  if (!current) preview(by)
  if (current === 1) showFeature(feature + by)
  if (current === 2) showIsland(mode + by)
}
const questions = all('details')
for (const item of questions) {
  item.addEventListener('toggle', () => {
    if (!item.open) return
    for (const other of questions) if (other !== item) other.open = false
    const box = $('.questions')
    const offset = item.getBoundingClientRect().top - box.getBoundingClientRect().top
    if (offset < 0 || offset + item.offsetHeight > box.clientHeight) box.scrollTop += offset
  })
}

$('.film').onclick = () => {
  const video = document.createElement('video')
  video.controls = true
  video.playsInline = true
  video.poster = 'assets/film.webp'
  video.src = 'assets/autolink.mp4'
  media.replaceChildren(video)
  dialog.showModal()
  video.play().catch(() => {})
}
$('.capture').onclick = () => {
  const img = new Image()
  img.src = $('#shot').src
  img.alt = $('#shot').alt
  media.replaceChildren(img)
  dialog.showModal()
}
$('#close').onclick = () => dialog.close()
dialog.onclick = e => { if (e.target === dialog) dialog.close() }
dialog.onclose = () => {
  const video = media.querySelector('video')
  if (video) {
    video.pause()
    video.removeAttribute('src')
    video.load()
  }
  media.replaceChildren()
}
window.addEventListener('keydown', e => {
  if (dialog.open || e.ctrlKey || e.metaKey || e.altKey) return
  if (menuOpen()) {
    if (e.key === 'Escape') { menu(false); toggle.focus() }
    return
  }
  switch (e.key) {
    case 'ArrowDown': case 'PageDown': step(1); break
    case 'ArrowUp': case 'PageUp': step(-1); break
    case 'ArrowRight': change(1); break
    case 'ArrowLeft': change(-1); break
    case 'Home': location.hash = 'home'; break
    case 'End': location.hash = 'download'; break
    default: return
  }
  e.preventDefault()
})

function canScroll(target, dy) {
  const box = target.closest('.questions')
  return box && (dy < 0 ? box.scrollTop > 1 : box.scrollTop + box.clientHeight < box.scrollHeight - 1)
}
let delta = 0, previous = 0
window.addEventListener('wheel', e => {
  if (menuOpen() || dialog.open || e.ctrlKey || canScroll(e.target,e.deltaY) || Math.abs(e.deltaX) > Math.abs(e.deltaY)) return
  const now = performance.now()
  if (now - previous > 190 || delta * e.deltaY < 0) delta = 0
  previous = now
  if (now - lastChange < (reduce.matches ? 160 : 730)) return
  delta += e.deltaY * (e.deltaMode === 1 ? 30 : 1)
  if (Math.abs(delta) > 42) {
    step(Math.sign(delta))
    delta = 0
  }
}, {passive:true})
let start
window.addEventListener('touchstart', e => {
  const t = e.touches[0]
  start = e.touches.length === 1 ? {x:t.clientX, y:t.clientY, up:canScroll(e.target,-1), down:canScroll(e.target,1)} : null
}, {passive:true})
window.addEventListener('touchend', e => {
  if (menuOpen() || dialog.open || !start) return
  const dx = start.x - e.changedTouches[0].clientX
  const dy = start.y - e.changedTouches[0].clientY
  if (Math.abs(dx) > Math.abs(dy)) {
    if (Math.abs(dx) > 48) change(Math.sign(dx))
  } else if (Math.abs(dy) > 60 && !(dy > 0 ? start.down : start.up)) step(Math.sign(dy))
  start = null
})
window.addEventListener('pointermove', e => {
  if (e.pointerType !== 'mouse' || reduce.matches || dialog.open) return
  const scene = pages[current].querySelector('.scene')
  if (scene) scene.style.translate = (0.5-e.clientX/innerWidth)*22+'px '+(0.5-e.clientY/innerHeight)*16+'px'
})
for (const layer of all('.motes')) {
  for (let i=0; i<40; i++) {
    const dot = document.createElement('i')
    dot.style.cssText = 'left:'+ Math.random()*100 +'%;top:'+ Math.random()*100 +'%;--w:'+ (2+Math.random()*4)+'px;--speed:'+ (6+Math.random()*8)+'s;--delay:-'+ Math.random()*16+'s'
    layer.append(dot)
  }
}

// Keep the bundled release as a working fallback for offline or rate-limited visits.
async function latest() {
  const response = await fetch('https://api.github.com/repos/BLxieFox/AutoLink/releases/latest', {signal:AbortSignal.timeout(5500)})
  if (!response.ok) return
  const {tag_name:tag, assets} = await response.json()
  if (!/^v\d+\.\d+\.\d+$/.test(tag)) return
  const file = 'AutoLink-Setup-' + tag.slice(1) + '-Windows-x64.exe'
  const names = [file, 'AutoLink-Windows-x64.zip', file + '.sha256']
  const found = names.map(name => assets.find(a => a.name === name && a.state === 'uploaded' && a.size > 0))
  if (!found.every(Boolean)) return
  all('[data-version]').forEach(el => el.textContent = tag)
  const prefix = 'https://github.com/BLxieFox/AutoLink/releases/download/' + tag + '/'
  const ids = ['setup','portable','checksum']
  ids.forEach((id,i) => {
    const link = document.getElementById(id)
    link.href = prefix + names[i]
    if (i !== 2) link.querySelector('small').textContent = (found[i].size / 1048576).toFixed(1) + ' MB'
  })
}
route()
showFeature(0)
showIsland(0)
Promise.race([$('#home img').decode().catch(() => {}),new Promise(resolve => setTimeout(resolve,1500))])
  .then(() => document.body.classList.add('ready'))
