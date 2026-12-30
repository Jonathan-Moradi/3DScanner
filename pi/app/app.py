"""3D Scanner app. Open http://3DScanner.local:8080 on a phone or a PC in the same network.

The screens are here. The camera, the FPGA and the scans are in scanner.py, the scan itself is in scan.py."""
import html, json, math, subprocess
from pathlib import Path
from urllib.parse import quote
from fastapi import Request, Response
from nicegui import app, run, ui
import numpy as np
import trimesh
from scanner import FILE_TYPES, NAMES, Scanner

HERE = Path(__file__).resolve().parent
s = Scanner()
app.add_static_files('/web', HERE / 'web')
app.on_shutdown(s.camera.stop)
NO_STORE = {'Cache-Control': 'no-store'}


# ---------- pictures and files ----------

def picture(data, missing=404):
    return Response(data, media_type='image/jpeg', headers=NO_STORE) if data else Response(status_code=missing)


@app.get('/live.jpg')
def live_picture():
    return picture(s.camera.look(), 503)


@app.get('/live.json')
def live_advice():
    if not s.camera.found and not s.camera.look():
        return {'ok': False, 'text': 'Camera not found. Check its cable, then restart the Pi.', 'outline': ''}
    return s.camera.view


@app.post('/photo/{slot}')
async def receive_photo(slot: str, request: Request):
    n = int(slot) if slot in ('0', '1', '2', '3') else s.next_empty()
    if n is None:
        return Response('All 4 photos are there already. Tap one to replace it.', 409)
    problem = await run.io_bound(s.add_photo, n, await request.body())
    return Response(problem, 400) if problem else Response('ok')


@app.get('/photo/{n}/{kind}.jpg')
def photo_picture(n: int, kind: str):
    p = s.photos[n] if 0 <= n < 4 else None
    if p is None or p.status == 'empty':
        return Response(status_code=404)
    return picture(s.close_up(n) if kind == 'close' else p.file.read_bytes())


@app.get('/photo/{n}/outline')
def photo_outline(n: int):
    return s.outline(n) if 0 <= n < 4 else []


@app.post('/photo/{n}/{action}')
async def pen(n: int, action: str, request: Request):
    """snap: pull a traced line onto the edge. use: save the outline."""
    data = await request.json()
    outline, line = ([[float(x), float(y)] for x, y in data.get(k, [])][:5000] for k in ('outline', 'line'))
    if not 0 <= n < 4:
        return Response(status_code=404)
    if action == 'snap':
        return await run.io_bound(s.snap, n, outline, line)
    good = action == 'use' and await run.io_bound(s.set_outline, n, outline)
    return Response(status_code=200 if good else 422)


@app.get('/saved/{name}/photo.jpg')
def saved_photo(name: str):
    folder = s.folder(name)
    file = folder and s.first_photo(folder)
    return picture(file.read_bytes() if file else None)


@app.get('/saved/{name}/model.{kind}')
def saved_model(name: str, kind: str):
    folder = s.folder(name)
    if not folder or kind not in FILE_TYPES:
        return Response(status_code=404)
    head = {'Content-Disposition': f"attachment; filename*=UTF-8''{quote(name)}.{kind}"} | NO_STORE
    return Response(s.export(folder, kind), media_type='application/octet-stream', headers=head)


# ---------- building blocks ----------

def page(title):
    ui.page_title(title)
    ui.add_head_html('<link rel="stylesheet" href="/web/style.css?8"><script src="/web/app.js?9"></script>')


def tag(kind, text='', classes=''):
    e = ui.element(kind).classes(classes)
    if text:
        with e:
            ui.html(html.escape(text), sanitize=False, tag='span')
    return e


def div(classes=''):
    return ui.element('div').classes(classes)


def raw(code, classes=''):
    return ui.html(code, sanitize=False).classes(classes)


def button(text, action, kind=''):
    return ui.button(text, on_click=action, color=None).props('unelevated no-caps').classes(f'b {kind}')


def go(path):
    return lambda: ui.navigate.to(path)


def rows(items):
    raw('<dl class="list">' + ''.join(f'<div><dt>{html.escape(str(a))}</dt><dd>{html.escape(str(b))}</dd></div>'
                                      for a, b in items) + '</dl>')


def ring(part, inside, px=200, pieces=4):
    """The viewfinder ring: yellow for what is done."""
    gap, cap, code = (7, 'round', '') if pieces < 9 else (2.5, 'butt', '')
    for i in range(pieces):
        a, b = (math.radians(x) for x in (i * 360 / pieces - 90 + gap, (i + 1) * 360 / pieces - 90 - gap))
        p = [f'{90 + 79 * f(x):.1f}' for x in (a, b) for f in (math.cos, math.sin)]
        on = i < round(part * pieces)
        code += (f'<path d="M{p[0]} {p[1]} A79 79 0 0 1 {p[2]} {p[3]}" fill="none" stroke-width="10" '
                 f'stroke-linecap="{cap}" stroke="{"#ffc247" if on else "#ffffff"}" '
                 f'stroke-opacity="{1 if on else .35}"/>')
    return (f'<div class="dial" style="width:{px}px;height:{px}px"><svg viewBox="0 0 180 180" aria-hidden="true">'
            f'{code}</svg>{inside}</div>')


def block(n, half, color='#8b959e'):
    """The object from above. White is the part that the camera sees: a side is a strip, a corner is a triangle."""
    h, w, t = half, round(half * .25), round(half * .8)
    lit = (f'M{-h} {h - w}H{h}V{h}H{-h}Z', f'M{h} {h - t}V{h}H{h - t}Z',
           f'M{h - w} {-h}H{h}V{h}H{h - w}Z', f'M{h - t} {-h}H{h}V{t - h}Z')[n]
    shape = f'<rect x="{-h}" y="{-h}" width="{2 * h}" height="{2 * h}" rx="6"'
    return (f'<clipPath id="block{n}{h}">{shape}/></clipPath>{shape} fill="{color}"/>'
            f'<path d="{lit}" fill="#fff" clip-path="url(#block{n}{h})"/>'
            f'<text y="{h * .3:.0f}" text-anchor="middle" font-size="{h * .53:.0f}" font-weight="800" '
            'fill="#0e1012">Front</text>')


def plan(now):
    """View from above: the object, and where to stand for each photo."""
    code = (f'<g transform="translate(110 90)">{block(now, 32)}</g><path d="M110 176 A86 86 0 0 0 171 29" '
            'fill="none" stroke="#fff" stroke-opacity=".5" stroke-width="2" stroke-dasharray="4 6"/>')
    for i, a in enumerate((90, 45, 0, -45)):
        x, y = 110 + 86 * math.cos(math.radians(a)), 90 + 86 * math.sin(math.radians(a))
        done = s.photos[i].status != 'empty'
        code += (f'<circle cx="{x:.0f}" cy="{y:.0f}" r="{15 if i == now else 12}" stroke-width="3" '
                 f'fill="{"#ffc247" if i == now else "#fff" if done else "#1a1e22"}" '
                 f'stroke="{"#ffc247" if i == now else "#fff"}"/><text x="{x:.0f}" y="{y + 5:.0f}" font-size="13" '
                 f'text-anchor="middle" font-weight="800" fill="{"#0e1012" if i == now or done else "#fff"}">{i + 1}</text>')
    return (f'<svg viewBox="40 8 180 186" role="img" aria-label="View from above. Stand at number {now + 1}." '
            f'style="width:100%;max-width:250px;display:block;margin:auto">{code}</svg>')


def guide(n, source, px=108):
    """Small view from above: where the camera is, and which part of the object it sees."""
    camera = source == 'camera'
    turn = 45 * n if camera else 0                       # at the scanner the object turns, with a phone you walk
    away = 74 if camera else 80
    spot = [(away * math.cos(math.radians(q)), away * math.sin(math.radians(q))) for q in (90, 45, 0, -45)]
    x, y = spot[0 if camera else n]
    dots = '' if camera else ''.join(f'<circle cx="{a:.0f}" cy="{b:.0f}" r="5" fill="#79848d"/>'
                                     for i, (a, b) in enumerate(spot) if i != n)
    return (f'<svg class="guide" viewBox="{"-56 -52 112 142" if camera else "-38 -78 138 176"}" role="img" '
            f'aria-label="View from above: the camera sees the {NAMES[n].lower()}" '
            f'style="height:{px}px;width:{px * (.79 if camera else .78):.0f}px">{dots}'
            f'<g transform="rotate({turn})">{block(n, 35)}</g>'
            f'<g transform="translate({x:.0f} {y:.0f}) rotate({0 if camera else -45 * n}) scale(1.2)" fill="#ffc247">'
            '<rect x="-13" y="-6" width="26" height="17" rx="4"/><rect x="-6" y="-12" width="12" height="8"/></g></svg>')


def picker(slot, camera, classes, inside=''):
    """A photo button. The phone opens its own camera or gallery."""
    more = 'capture="environment"' if camera else 'multiple'
    label = 'Take photo' if camera else 'Pick photos'
    return (f'<label class="{classes}">{inside}<input type="file" accept="image/*" {more} aria-label="{label}" '
            f'data-slot="{slot}" onchange="sendPhotos(this)"></label>')


def watch(draw, extra=lambda: None):
    """Draw again whenever something changes in the scanner, on every open phone and PC."""
    seen = [None]

    def look():
        now = s.change, s.build['part'], extra()
        if now != seen[0]:
            seen[0] = now
            draw.refresh()
    ui.timer(.4, look)


def thumbs(now, pick):
    with div('four'):
        for p in s.photos:
            with tag('button', classes=f'slot {"now" if p.n == now else ""}').on('click', lambda n=p.n: pick(n)) \
                    .props(f'type=button aria-label="Photo {p.n + 1}, {NAMES[p.n]}"'):
                raw(f'<img src="/photo/{p.n}/close.jpg?{p.version}" alt="">' if p.status != 'empty' else str(p.n + 1),
                    'thumb')
                tag('span', NAMES[p.n])


def middle(file):
    """The center of a model and how far away the camera should be."""
    box = trimesh.load(file).bounds
    return box.mean(0).tolist(), float(np.linalg.norm(box[1] - box[0]))


def size_text():
    return ' × '.join(f'{x:g}' for x in s.size) + ' cm'


# ---------- screens ----------

@ui.page('/')
def home():
    page('3D Scanner')

    @ui.refreshable
    def draw():
        ready = s.fpga and s.camera.found
        with div('page narrow wide'):
            tag('h2', '3D Scanner')
            with div('split'):
                raw(ring(1 if ready else (1 + s.fpga + s.camera.found) / 4,
                         '<span style="font-size:25px;font-weight:800;line-height:1.15">'
                         f'{"Scanner<br>ready" if ready else "Not<br>ready"}</span>', 210), 'row justify-center')
                with div('side'):
                    rows([('Raspberry Pi', 'On'), ('FPGA', 'Ready' if s.fpga else 'Not found'),
                          ('Camera', 'Ready' if s.camera.found else 'Not found'), ('Turntable', 'Not connected')])
                    if not s.fpga:
                        tag('div', 'FPGA not found. Check its power and wires. You can still add photos.', 'ask')
                    elif not s.camera.found:
                        tag('div', 'Camera not found. Check its cable, then restart the Pi. Phone photos still work.', 'ask')
                    if s.free_gb() < 1:
                        tag('div', 'Less than 1 GB is free. Please delete old scans.', 'ask')
                    div('grow')
                    if s.build['running']:
                        button('See the build', go('/build'), 'main big')
                    elif s.name:
                        button(f'Continue {s.name}', go('/check' if s.count() == 4 else f'/{s.source}'), 'main big')
                    button('New scan', go('/new'), 'big' if s.name else 'main big')
                    with div('half'):
                        button('Past scans', go('/past'))
                        button('Settings', go('/settings'))
    draw()
    watch(draw)


@ui.page('/new')
def new():
    page('New scan')

    def start(source):
        text = (name.value or '').strip()
        if not text:
            return note.set_text('Please give the object a name.')
        if s.taken(text):
            return check_name()
        try:
            size = [float(str(f.value).replace(',', '.')) for f in sizes]
            assert all(.3 <= x <= 200 for x in size)
        except (ValueError, AssertionError):
            return note.set_text('Please enter a width, depth and height in cm, for example 5.')
        if s.build['running']:
            return note.set_text('A model is being built right now. Please wait until it is done.')
        s.new(name.value, size, source)
        ui.navigate.to(f'/{source}')

    def check_name():
        """A taken name stays in the box in red, with free names to tap."""
        text = (name.value or '').strip()
        taken = bool(text) and s.taken(text)
        name.classes(add='bad' if taken else '', remove='' if taken else 'bad')
        name.props(f'aria-invalid={"true" if taken else "false"}')
        ideas.clear()
        problem.set_text(f'“{text}” is already taken. Try one of these:' if taken else '')
        if taken:
            with ideas:
                for idea in s.free_names(text):
                    button(idea, lambda idea=idea: use(idea))
        note.set_text('')

    def use(idea):
        name.value = idea
        ui.run_javascript(f'const e = document.getElementById("name"); e.value = {json.dumps(idea)}; e.focus()')
        check_name()

    def field(label, holder='', kind='text', changed=lambda: None):
        with tag('label', label, 'field'):
            e = ui.element('input').props(f'type={kind} placeholder="{holder}" autocomplete=off '
                                          + ('inputmode=decimal' if kind == 'text' and holder == '' else ''))
        e.value = ''
        e.on('input', lambda ev: (setattr(e, 'value', ev.args), changed()), js_handler='e => emit(e.target.value)')
        return e

    with div('page narrow wide'):
        with div('row apart'):
            tag('h1', 'New scan')
            button('Back', go('/'))
        with div('split top'):
            with div('side'):
                name = field('Name of the object', 'Solder box', changed=check_name).props('id=name aria-describedby=problem')
                problem = ui.label().classes('problem').props('id=problem role=status')
                ideas = div('row').style('gap:8px')
                with div('stack'):
                    with div('three'):
                        sizes = [field(x) for x in ('Width', 'Depth', 'Height')]
                    tag('div', 'In cm. Roughly is fine, half a cm off is no problem.', 'soft')
                note = ui.label().classes('warn')
                if s.name and s.count():
                    tag('div', f'The unfinished scan “{s.name}” will be deleted when you start.', 'warn')
            with div('side end'):
                div('grow')
                tag('h2', 'Take the 4 photos with')
                with div('half'):
                    button('This phone or PC', lambda: start('phone'), 'main big')
                    button('The scanner’s camera', lambda: start('camera'), 'big')


def slot_choice(wanted):
    """Which photo is next: the one that was tapped, or the first empty one."""
    state = {'n': wanted}

    def now():
        n = state['n']
        if n is None:
            n = s.next_empty()
        return n
    return state, now


def open_scan():
    if not s.name:
        ui.navigate.to('/new')
    return bool(s.name)


@ui.page('/phone')
def phone(slot: int | None = None):
    page('Photos')
    if not open_scan():
        return
    state, now = slot_choice(slot if slot in range(4) else None)
    seen = {'versions': [p.version for p in s.photos], 'full': s.count() == 4}

    def pick(n):
        state['n'] = n
        draw.refresh()

    @ui.refreshable
    def draw():
        with div('page narrow wide').style('gap:16px'):
            with div('row apart'):
                tag('h2', s.name)
                button('Home', go('/'))
            n = now()
            with div('split top'):
                with div('box stack').style('text-align:center'):
                    if n is None:
                        tag('h1', 'All 4 photos are in')
                        tag('div', 'Tap a photo to replace it, or check them.', 'soft')
                    else:
                        raw(plan(n))
                        tag('h1', NAMES[n])
                        tag('div', f'Photo {n + 1} of 4. Stand at the yellow dot, facing the object straight on. '
                                   'About half a meter away with 2x zoom is best.', 'soft')
                with div('side'):
                    thumbs(n, pick)
                    div('grow')
                    if n is None:
                        button('Check the photos', go('/check'), 'main big')
                    else:
                        with div('snap'):
                            raw(picker(n, False, 'b', '<span class="touch">Gallery</span><span class="mouse">Pick photos</span>'), 'stack')
                            raw(ring(s.count() / 4, picker(n, True, 'shot'), 140))
                            button('Undo', lambda: undo()).set_visibility(s.count() > 0)

    def undo():
        last = [p.n for p in s.photos if p.status != 'empty'][-1]
        s.remove(last)
        state['n'] = None

    def arrived():
        """A new photo moves on to the next position. All 4 there: check them."""
        for p in s.photos:
            if p.status == 'waiting' and p.version != seen['versions'][p.n]:
                state['n'] = None
            seen['versions'][p.n] = p.version
        if s.count() == 4 and state['n'] is None and not seen['full']:
            seen['full'] = True
            ui.navigate.to('/check')
        elif s.count() < 4:
            seen['full'] = False
        return state['n'], s.count()

    if slot in range(4):
        seen['full'] = False
    draw()
    watch(draw, arrived)


@ui.page('/camera')
def camera(slot: int | None = None):
    page('Photos')
    if not open_scan():
        return
    state, now = slot_choice(slot if slot in range(4) else None)
    turn = ('Put the front toward the camera', 'Turn it so the right corner faces the camera',
            'Turn it so the right side faces the camera', 'Turn it so the back corner faces the camera')

    async def shoot():
        n, jpeg = now(), s.camera.look()
        if n is None:
            return
        if not jpeg:
            return ui.notify('The camera is not running yet.', position='top')
        problem = await run.io_bound(s.add_photo, n, jpeg)
        if problem:
            return ui.notify(problem, position='top')
        state['n'] = None
        if s.next_empty() is None:
            ui.navigate.to('/check')
        else:
            draw.refresh()

    with div('live'):
        with div('view'):
            raw('<img id="live" alt="Live view of the camera" style="opacity:0"><svg viewBox="0 0 820 616" '
                'aria-hidden="true"><polygon id="outline" fill="none" stroke-width="4" stroke="#ffc247"/></svg>')
            with div('over').style('top:16px'):
                with div('chip'):
                    tag('h2', s.name)
                    tag('div', size_text())
                button('Home', go('/')).style('background:rgba(14,16,18,.84)')
            corner = div('chip corner')
            raw('<div class="chip advice" id="advice" role="status">Starting the camera...</div>')

        @ui.refreshable
        def draw():
            n = now()
            corner.clear()
            with corner:
                raw(guide(3 if n is None else n, 'camera', 116))
            with div('bar'):
                with div():
                    tag('div', f'Photo {n + 1} of 4' if n is not None else 'All 4 photos are in') \
                        .style('font-size:26px;font-weight:800;line-height:1.2')
                    tag('div', turn[n] if n is not None else 'Check them, then build the model', 'soft')
                with raw(ring(s.count() / 4, '', 150)):
                    pass
                with div('row').style('justify-content:flex-end'):
                    button('Use my phone', go('/phone'))
                    button('Check photos', go('/check'), 'main' if s.count() == 4 else '')
            ui.run_javascript(f'document.getElementById("shoot").disabled = {str(n is None).lower()}')
        draw()
        shutter = tag('button', classes='shot').props('id=shoot type=button aria-label="Take photo"') \
            .on('click', shoot)
        shutter.style('position:absolute;width:93px;height:93px')
    ui.add_css('#shoot{z-index:2}')
    ui.run_javascript('''liveView()
        const place = () => { const r = document.querySelector('.bar .dial svg'), b = document.getElementById('shoot')
            if (!b) return; if (r) { const q = r.getBoundingClientRect(), d = q.width * .62
            b.style.width = b.style.height = d + 'px'; b.style.left = q.left + (q.width - d) / 2 + 'px'
            b.style.top = q.top + (q.height - d) / 2 + 'px' } requestAnimationFrame(place) }
        place()''')
    watch(draw)


@ui.page('/check')
def check():
    page('Check the photos')
    if not open_scan():
        return
    words = {'waiting': 'Finding outline', 'good': 'Good', 'empty': 'Missing', 'none': 'No outline'}

    @ui.refreshable
    def draw():
        if s.build['running'] or s.build['done']:
            return ui.navigate.to('/build')
        ask = [p for p in s.photos if p.status in ('check', 'none') and not p.keep]
        empty = [p for p in s.photos if p.status == 'empty']
        waiting = [p for p in s.photos if p.status == 'waiting']
        title = f'{["One photo needs", f"{len(ask)} photos need"][len(ask) > 1]} your decision' if ask else \
            f'{NAMES[empty[0].n]} is missing' if empty else \
            'Finding the outlines' if waiting else 'All 4 photos are ready'
        with div('page'):
            with div('row apart head'):
                with div():
                    tag('h1', title)
                    tag('div', f'{s.name}, {size_text()}. Nothing has been built yet. '
                               'Check that each line goes around the object only.', 'soft')
                button('Home', go('/'))
            with div('cards'):
                for p in s.photos:
                    doubt = p in ask
                    with div(f'card {"bad" if doubt or p in empty else ""}'):
                        raw(f'<img src="/photo/{p.n}/close.jpg?{p.version}" alt="{NAMES[p.n]} with its outline">'
                            if p.status != 'empty' else 'No photo yet', 'pic')
                        with div('text'):
                            with div('row apart head'):
                                with div():
                                    tag('strong', f'{p.n + 1}. {NAMES[p.n]}')
                                    text = 'Kept' if p.status == 'check' and p.keep \
                                        else words.get(p.status, 'Please check')
                                    tag('div', text, {'good': 'good', 'waiting': 'soft busy'}.get(p.status, 'warn'))
                                raw(guide(p.n, s.source))
                            if doubt:
                                tag('div', p.note[:1].upper() + p.note[1:] + '.', 'warn')
                            div('grow')
                            with div('row').style('gap:8px'):
                                button('Take photo' if p.status == 'empty' else 'Retake',
                                       go(f'/{s.source}?slot={p.n}'), 'main' if p in empty or doubt else '')
                                if p.status not in ('empty', 'waiting'):
                                    button('Trace outline', go(f'/outline?n={p.n}'))
                                if doubt:
                                    button('Remove', lambda n=p.n: s.remove(n))
                                if doubt and p.status == 'check':
                                    button('Keep', lambda n=p.n: s.keep(n))
            if s.build['problem']:
                tag('div', s.build['problem'], 'ask')
            if not s.fpga:
                tag('div', 'FPGA not found. Check its power and wires.', 'ask')
            div('grow')
            with div('row').style('justify-content:flex-end'):
                why = f'Decide on photo {ask[0].n + 1} to continue' if ask else 'Add the missing photo to continue' \
                    if empty else 'This takes a few seconds for each photo' if waiting else ''
                tag('span', why, 'soft')

                def build():
                    s.start_build()
                    ui.navigate.to('/build')
                button('Build 3D model', build, 'main big').set_enabled(s.can_build() and s.fpga)
    s.build['done'] = ''
    draw()
    watch(draw)


@ui.page('/outline')
async def outline(n: int = 0):
    page('Trace the outline')
    if not open_scan() or n not in range(4) or s.photos[n].status == 'empty':
        return ui.navigate.to('/')
    p = s.photos[n]
    h, w = p.image().shape[:2]
    with div('page'):
        with div('row apart').style('flex-wrap:nowrap'):
            with div('row').style('gap:14px;flex-wrap:nowrap'):
                raw(guide(n, s.source, 92))
                with div():
                    tag('h1', f'Trace photo {n + 1}')
                    tag('div', NAMES[n], 'soft')
            button('Cancel', go('/check'))
        raw('<div id="pentext" role="status"></div>')
        raw(f'<div class="pen"><svg id="pen" viewBox="0 0 {w} {h}" role="img" aria-label="{NAMES[n]}, with its outline">'
            f'<g id="penphoto"><image href="/photo/{n}/whole.jpg?{p.version}" width="{w}" height="{h}"/>'
            '<path id="penline" class="yellow"/></g><path id="pennew" class="white"/></svg>'
            '<svg id="lens" aria-hidden="true"><use href="#penphoto"/><use href="#pennew"/><circle id="lensdot"/></svg>'
            '</div>')
        raw('<div class="row apart"><div class="row"><button class="b" type="button" id="penundo">Undo</button>'
            '<button class="b" type="button" id="penless" aria-label="Zoom out">−</button>'
            '<button class="b" type="button" id="penmore" aria-label="Zoom in">+</button>'
            '<button class="b switch" type="button" id="pensnap" aria-pressed="true">Snap to edge<i></i></button></div>'
            '<button class="b main" type="button" id="penuse">Use this outline</button></div>')
    ui.run_javascript(f'pen({n}, {w}, {h})')
    await ui.context.client.connected()
    await run.io_bound(s.prepare_pen, n)


@ui.page('/build')
def building():
    page('Building')

    @ui.refreshable
    def draw():
        b = s.build
        if b['done']:
            return ui.navigate.to(f"/model?name={quote(b['done'])}")
        if not b['running'] and not b['problem']:
            return ui.navigate.to('/check' if s.name else '/')
        with div('page narrow'):
            tag('h2', s.name)
            div('grow')
            if b['running']:
                raw(ring(b['part'], f'<strong style="font-size:44px">{b["part"]:.0%}</strong>', 240, 24),
                    'row justify-center')
                with div('stack').style('text-align:center'):
                    tag('h1', 'Building the model')
                    tag('div', b['text'], 'soft').props('role=status')
                div('grow')

                def stop():
                    s.cancel = True
                    ui.notify('Stopping. The photos are kept.', position='top')
                button('Stop', stop, 'big')
            else:
                tag('h1', 'The model was not built')
                tag('div', b['problem'], 'ask')
                tag('div', 'Your photos are safe.', 'soft')
                div('grow')

                def again():
                    s.start_build()
                    draw.refresh()
                button('Try again', again, 'main big')
                with div('half'):
                    button('Back to the photos', go('/check'))
                    button('Self-test', go('/settings'))
    draw()
    watch(draw)


@ui.page('/model')
def model(name: str = ''):
    page(name or 'Model')
    folder = s.folder(name)
    if not folder:
        return ui.navigate.to('/past')
    if s.build['done'] == name:
        s.build['done'] = ''
    report = json.loads((folder / 'report.json').read_text())
    link = f'/saved/{quote(name)}/model'

    def change():
        if s.reopen(name):
            ui.navigate.to('/check')
        else:
            ui.notify('This scan was not made with 4 photos, so it cannot be changed here.', position='top')

    with ui.dialog() as sure, div('box stack').style('gap:16px'):
        tag('h2', f'Delete {name}?')
        tag('div', 'The model and its photos will be gone for good.')
        with div('half'):
            button('Cancel', sure.close)
            button('Delete', lambda: (s.delete(name), ui.navigate.to('/past')), 'red')

    with div('page'):
        with div('row apart'):
            tag('h1', name)
            with div('row'):
                button('Home', go('/'))
                button('New scan', go('/new'), 'main')
        with div('result'):
            with div('stack'):
                stamp = int((folder / 'model.stl').stat().st_mtime)
                with ui.scene(background_color='#2b3238', grid=False, fps=30).classes('model') as view:
                    (x, y, z), far = middle(folder / 'model.stl')
                    view.stl(f'{link}.stl?{stamp}').move(-x, -y, -z).material('#dfe5ea')
                view.move_camera(far * .5, -far * .85, far * .5, 0, 0, 0, duration=0)
                tag('div', 'Drag to turn. Scroll or pinch to zoom.', 'soft')
            with div('stack').style('gap:20px'):
                match = report.get('Differ from expected') == 0
                rows([('Size', report['Size (W x D x H)'].replace(' x ', ' × ')), ('Photos', report['Photos used']),
                      ('Built by the FPGA in', report['Building the model'].removesuffix(' (FPGA)')),
                      ('Voxels', f"{report['Voxels']:,}"),
                      ('FPGA check', 'Every voxel correct' if match else
                       f"{report.get('Differ from expected')} voxels differ"),
                      ('Camera tilt', report.get('Camera tilt', '-'))]
                     + ([('Made', report['Made'])] if 'Made' in report else []))
                with div('stack'):
                    tag('h2', 'Download')
                    raw(''.join(f'<a class="b" style="text-decoration:none" href="{link}.{k}" download>{k.upper()}</a>'
                                for k in FILE_TYPES), 'row')
                with div('half'):
                    button('Change photos', change)
                    button('Delete', sure.open, 'red')


@ui.page('/past')
def past():
    page('Past scans')
    with div('page'):
        with div('row apart'):
            tag('h1', 'Past scans')
            with div('row'):
                button('Home', go('/'))
                button('New scan', go('/new'), 'main')
        saved = s.saved()
        if not saved:
            tag('div', 'No scans yet. Your finished models will show up here.', 'soft')
        with div('cards'):
            for name, report in saved:
                size = report.get('Size (W x D x H)', '').replace(' x ', ' × ')
                with tag('a', classes='card').props(f'href="/model?name={quote(name)}"'):
                    raw(f'<img src="/saved/{quote(name)}/photo.jpg" alt="">', 'pic')
                    with div('text').style('gap:2px'):
                        tag('h2', name)
                        tag('div', size)
                        tag('div', report.get('Made', ''), 'soft')


def system(*command):
    try:
        r = subprocess.run(['sudo', '-n', *command], capture_output=True, text=True, timeout=20)
        problem = r.stderr.strip() if r.returncode else ''
    except (OSError, subprocess.TimeoutExpired) as e:
        problem = '' if isinstance(e, subprocess.TimeoutExpired) else str(e)
    if problem:
        ui.notify(f'It did not work: {problem}', position='top')


def can_sleep():
    try:
        return 'mem' in Path('/sys/power/state').read_text().split()
    except OSError:
        return False


@ui.page('/settings')
def settings():
    page('Settings')
    with ui.dialog() as off, div('box stack').style('gap:16px'):
        tag('h2', 'Shut down the Pi?')
        tag('div', 'You cannot turn it on again from away. Press its power button to start it.')
        with div('half'):
            button('Cancel', off.close)
            button('Shut down', lambda: system('systemctl', 'poweroff'), 'red')

    @ui.refreshable
    def draw():
        with div('page narrow wide'):
            with div('row apart'):
                tag('h1', 'Settings')
                button('Home', go('/'))
            with div('split top'):
                with div('box stack').style('gap:12px'):
                    tag('h2', 'Self-test')
                    tag('div', 'The FPGA builds a simulated mug from 18 photos, and every voxel is checked.', 'soft')
                    if s.test:
                        tag('div', s.test, 'good' if 'PASSED' in s.test else 'warn' if 'FAILED' in s.test else 'soft busy') \
                            .props('role=status')

                    def test():
                        s.test = 'Waiting...'
                        s.jobs.put(('test',))
                        draw.refresh()
                    button('Run the self-test', test).set_enabled(s.fpga and not s.test.endswith('...'))
                with div('box stack').style('gap:12px'):
                    tag('h2', 'Power')
                    if can_sleep():
                        tag('div', 'It wakes by itself, or when someone presses its power button.', 'soft')
                        with div('three'):
                            for hours in (1, 8, 24):
                                button(f'Sleep {hours} h', lambda h=hours: system(
                                    'rtcwake', '-m', 'mem', '-s', str(h * 3600)))
                    button('Shut down', off.open, 'red')
            rows([('SPI speed', '10 MHz'), ('Saved scans', len(s.saved())), ('Free space', f'{s.free_gb():.0f} GB')])
    draw()
    watch(draw)


ui.run(title='3D Scanner', port=8080, dark=True, reload=False, show=False, favicon='📷', reconnect_timeout=600)
