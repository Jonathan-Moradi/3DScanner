function say(text) { Quasar.Notify.create({ message: text, color: 'amber-3', textColor: 'black', position: 'top', timeout: 5000 }) }

// ---------- photos from a phone or a PC ----------
async function shrink(file) {
  try {                                    // turns the photo upright and makes it small enough to send fast
    const img = await createImageBitmap(file, { imageOrientation: 'from-image' })
    const s = Math.min(1, 1600 / Math.max(img.width, img.height)), c = document.createElement('canvas')
    c.width = Math.round(img.width * s); c.height = Math.round(img.height * s)
    c.getContext('2d').drawImage(img, 0, 0, c.width, c.height)
    return await new Promise((ok, no) => c.toBlob(b => b ? ok(b) : no(), 'image/jpeg', .92))
  } catch (e) { return file }
}
async function sendPhotos(input) {
  const files = [...input.files].sort((a, b) => a.name.localeCompare(b.name, undefined, { numeric: true }))
  const first = files.length > 1 ? 'next' : input.dataset.slot || 'next'   // several photos always go in order, whatever was tapped
  input.value = ''
  for (const [n, file] of files.slice(0, 4).entries()) {
    try {
      const r = await fetch('/photo/' + (n ? 'next' : first), { method: 'POST', body: await shrink(file) })
      if (!r.ok) return say(await r.text())
    } catch (e) { return say('The photo was not sent. Check the connection and try again.') }
  }
  if (files.length > 4) say('Only the first 4 photos were used.')
}

// ---------- live camera ----------
function liveView() {
  const img = document.getElementById('live'), line = document.getElementById('outline'), advice = document.getElementById('advice')
  if (!img || img.dataset.on) return
  img.dataset.on = 1
  const next = wait => setTimeout(() => { if (img.isConnected) img.src = '/live.jpg?' + Date.now() }, wait)
  img.onload = () => { img.style.opacity = 1; next(80) }
  img.onerror = () => { img.style.opacity = 0; next(700) }
  next(0)
  const ask = async () => {
    if (!img.isConnected) return
    try {
      const v = await (await fetch('/live.json')).json()
      line.setAttribute('points', v.outline); line.setAttribute('stroke', v.ok ? '#9fe3bb' : '#ffc247')
      if (advice.textContent !== v.text) advice.textContent = v.text
    } catch (e) { line.setAttribute('points', ''); advice.textContent = 'No connection to the scanner' }
    setTimeout(ask, 300)
  }
  ask()
}

// ---------- the pen: trace a part of the outline, or all of it ----------
async function pen(n, w, h) {
  const $ = id => document.getElementById(id), pad = $('pen'), lens = $('lens'), text = $('pentext')
  const far = (a, b) => Math.hypot(a[0] - b[0], a[1] - b[1])
  const path = (a, closed) => a.length ? 'M' + a.map(p => p[0].toFixed(1) + ' ' + p[1].toFixed(1)).join('L') + (closed ? 'Z' : '') : ''
  const length = a => a.slice(1).reduce((sum, p, i) => sum + far(p, a[i]), 0)
  let outline = [], history = [], line = null, busy = false, changed = false, snap = true
  try { snap = localStorage.getItem('snap') !== 'off' } catch (e) { }
  const help = () => (outline.length ? 'Trace the part that is wrong, or draw all the way around the object. ' : 'Draw all the way around the object. ') +
    (snap ? 'Roughly is fine, it snaps to the edge.' : 'Snap is off: your line stays exactly as you draw it, so you can also cut parts off.')
  const area = a => Math.abs(a.reduce((sum, p, i) => { const q = a[(i + 1) % a.length]; return sum + p[0] * q[1] - q[0] * p[1] }, 0)) / 2
  let view = { x: 0, y: 0, w: w }                              // the part of the photo on the screen
  const fingers = new Map(); let pinch = null

  const dense = a => {                                         // points close together, so any spot can be an end
    const out = [], step = Math.max(w, h) / 400
    a.forEach((p, i) => { const q = a[(i + 1) % a.length], k = Math.max(1, Math.round(far(p, q) / step)); for (let t = 0; t < k; t++) out.push([p[0] + (q[0] - p[0]) * t / k, p[1] + (q[1] - p[1]) * t / k]) })
    return out
  }
  const scale = () => { const r = pad.getBoundingClientRect(); return Math.max(view.w / r.width, view.w * h / w / r.height) }
  const at = e => { const p = new DOMPoint(e.clientX, e.clientY).matrixTransform(pad.getScreenCTM().inverse()); return [Math.min(w, Math.max(0, p.x)), Math.min(h, Math.max(0, p.y))] }
  const draw = () => {
    pad.setAttribute('viewBox', `${view.x} ${view.y} ${view.w} ${view.w * h / w}`)
    $('penline').setAttribute('d', path(outline, true)); $('pennew').setAttribute('d', line ? path(line) : '')
    const k = scale(); $('penline').style.strokeWidth = 3 * k; $('pennew').style.strokeWidth = 3 * k
    $('penundo').disabled = !history.length || busy; $('penuse').disabled = !changed || busy
  }
  const zoom = (by, c) => {                                    // c stays where it is on the screen
    const to = Math.min(w, Math.max(w / 12, view.w / by)), k = to / view.w
    view.x = Math.min(w - to, Math.max(0, c[0] - (c[0] - view.x) * k)); view.y = Math.min((w - to) * h / w, Math.max(0, c[1] - (c[1] - view.y) * k)); view.w = to; draw()
  }
  const middle = () => [view.x + view.w / 2, view.y + view.w * h / w / 2]
  const magnify = e => {                                       // the finger hides the line, so show it in a corner
    lens.style.display = e && e.pointerType === 'touch' ? 'block' : 'none'
    if (lens.style.display === 'none') return
    const p = at(e), r = pad.getBoundingClientRect(), k = scale() * 28
    lens.setAttribute('viewBox', `${p[0] - k} ${p[1] - k} ${2 * k} ${2 * k}`)
    lens.classList.toggle('right', e.clientX < r.left + r.width / 2)
    const dot = $('lensdot'); dot.setAttribute('cx', p[0]); dot.setAttribute('cy', p[1]); dot.setAttribute('r', k / 14)
  }

  const first = outline => {                                   // open close to the object
    if (!outline.length) return
    const xs = outline.map(p => p[0]), ys = outline.map(p => p[1]), l = Math.min(...xs), r = Math.max(...xs), t = Math.min(...ys), b = Math.max(...ys)
    const to = Math.min(w, 1.6 * Math.max(r - l, (b - t) * w / h))
    view = { x: Math.min(w - to, Math.max(0, (l + r - to) / 2)), y: Math.min((w - to) * h / w, Math.max(0, (t + b - to * h / w) / 2)), w: to }
  }

  async function finish(done) {
    const k = scale(), near = p => outline.reduce((best, q, i) => far(p, q) < best[1] ? [i, far(p, q)] : best, [0, 1e9])
    const size = length(done), a = near(done[0]), b = near(done[done.length - 1]), old = outline
    if (size < 12 * k) return
    let next
    if (far(done[0], done[done.length - 1]) < 32 * k && size > 200 * k) next = done
    else if (outline.length && a[1] < 32 * k && b[1] < 32 * k) {
      const go = (i, j) => i <= j ? outline.slice(i, j + 1) : outline.slice(i).concat(outline.slice(0, j + 1))
      const one = go(a[0], b[0]), two = go(b[0], a[0])
      const p = done.concat(two), q = one.concat([...done].reverse())   // two ways to close it: the bigger one is the object
      next = area(p) > area(q) ? p : q
    } else { text.textContent = outline.length ? 'Start and end on the yellow line, or draw all the way around the object.' : 'Draw all the way around the object.'; return }
    history.push(old); outline = dense(next); changed = true
    if (!snap) { text.textContent = 'Done, exactly as you drew it.'; draw(); return }
    busy = true
    text.textContent = 'Snapping to the edge'; text.className = 'busy'; draw()
    try {
      const r = await fetch(`/photo/${n}/snap`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ outline: next, line: next === done ? [...done, done[0]] : done }) })
      const s = r.ok ? await r.json() : []
      if (s.length > 2) { history.push(outline); outline = dense(s) }
      text.textContent = s.length > 2 ? 'Snapped to the edge. Undo brings back your own line.' : 'Your line is used as you drew it.'
    } catch (e) { text.textContent = 'No connection to the scanner, so your line is used as you drew it.' }
    text.className = ''; busy = false; draw()
  }

  pad.onpointerdown = e => {
    e.preventDefault(); pad.setPointerCapture(e.pointerId); fingers.set(e.pointerId, e)
    if (fingers.size === 2) { line = null; magnify(); pinch = null; draw() }
    else if (fingers.size === 1 && !busy && e.button === 0) { line = [at(e)]; magnify(e); draw() }
  }
  pad.onpointermove = e => {
    if (!fingers.has(e.pointerId)) return
    fingers.set(e.pointerId, e)
    if (fingers.size === 2) {
      const [a, b] = [...fingers.values()], gap = Math.hypot(a.clientX - b.clientX, a.clientY - b.clientY)
      const mid = at({ clientX: (a.clientX + b.clientX) / 2, clientY: (a.clientY + b.clientY) / 2 })
      if (pinch) {
        view.x = Math.min(w - view.w, Math.max(0, view.x + pinch.mid[0] - mid[0])); view.y = Math.min((w - view.w) * h / w, Math.max(0, view.y + pinch.mid[1] - mid[1]))
        zoom(gap / pinch.gap, pinch.mid); pinch.gap = gap
      } else pinch = { gap, mid }
      return
    }
    if (!line) return
    for (const m of e.getCoalescedEvents?.().length ? e.getCoalescedEvents() : [e]) { const p = at(m); if (far(p, line[line.length - 1]) > 2 * scale()) line.push(p) }
    magnify(e); draw()
  }
  const up = e => {
    const last = fingers.size === 1; fingers.delete(e.pointerId); magnify()
    if (!last) return
    pinch = null; const done = line; line = null; draw()
    if (done && done.length > 2 && e.type === 'pointerup') finish(done)
  }
  pad.onpointerup = up; pad.onpointercancel = up
  pad.addEventListener('wheel', e => { e.preventDefault(); zoom(e.deltaY < 0 ? 1.2 : 1 / 1.2, at(e)) }, { passive: false })
  $('penmore').onclick = () => zoom(1.5, middle()); $('penless').onclick = () => zoom(1 / 1.5, middle())
  $('penundo').onclick = () => { if (!history.length || busy) return; outline = history.pop(); changed = history.length > 0; text.textContent = 'Undone.'; draw() }
  const showSnap = () => { $('pensnap').setAttribute('aria-pressed', snap); text.textContent = help() }
  $('pensnap').onclick = () => { if (busy) return; snap = !snap; try { localStorage.setItem('snap', snap ? 'on' : 'off') } catch (e) { } showSnap() }
  $('penuse').onclick = async () => {
    try {
      const r = await fetch(`/photo/${n}/use`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ outline }) })
      if (r.ok) location.href = '/check'; else say('This outline is too small. Please trace it again.')
    } catch (e) { say('No connection to the scanner. Try again.') }
  }
  onresize = draw
  try { outline = dense(await (await fetch(`/photo/${n}/outline`)).json()) } catch (e) { outline = [] }
  showSnap()
  first(outline); draw()
}
