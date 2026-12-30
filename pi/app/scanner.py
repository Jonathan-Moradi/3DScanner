"""Everything behind the app: the camera, the FPGA status, the current scan and the saved scans."""
import json, queue, select, shutil, subprocess, threading, time
import cv2
import numpy as np
import trimesh
import scan
import scan_test as link

NAMES = ('Front', 'Right corner', 'Right side', 'Back corner')
ANGLES = (0, 45, 90, 135)
CURRENT = scan.SCANS / '.current'
FILE_TYPES = ('stl', '3mf', 'obj', 'ply', 'glb')


class Stopped(link.ScanError):
    pass


class Camera:
    """Live picture from rpicam-vid. Runs only while someone is looking."""
    VIDEO = ('rpicam-vid -t 0 -n --codec mjpeg --quality 90 --flush --framerate 10 --mode 3280:2464 '
             '--roi 0.375,0.375,0.25,0.25 --width 820 --height 616 -o -').split()

    def __init__(self):
        self.jpeg, self.taken, self.wanted, self.found = None, 0, 0, False
        self.view = {'ok': False, 'text': 'Starting the camera...', 'outline': ''}
        self.process = None
        threading.Thread(target=self._stream, daemon=True).start()
        threading.Thread(target=self._advise, daemon=True).start()

    def look(self):
        self.wanted = time.time()
        return self.jpeg if time.time() - self.taken < 3 else None

    def check(self):
        """True when the camera answers."""
        if time.time() - self.taken < 3:
            self.found = True
        elif self.process is None:
            try:
                out = subprocess.run(['rpicam-hello', '--list-cameras'], capture_output=True, text=True, timeout=10)
                self.found = '0 :' in out.stdout + out.stderr
            except (OSError, subprocess.TimeoutExpired):
                self.found = False
        else:
            self.found = False
        return self.found

    def stop(self):
        if self.process:
            self.process.terminate()
            try:
                self.process.wait(3)
            except subprocess.TimeoutExpired:
                self.process.kill()
            self.process = None

    def _stream(self):
        while True:
            if time.time() - self.wanted > 10:
                time.sleep(.2)
                continue
            try:
                self.process = subprocess.Popen(self.VIDEO, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
                self._read(self.process.stdout)
            except OSError:
                pass
            self.stop()
            time.sleep(1)

    def _read(self, pipe):
        data, last = b'', time.time()
        while time.time() - self.wanted < 10 and time.time() - last < 8:
            if not select.select([pipe], [], [], 1)[0]:
                continue
            new = pipe.read1(1 << 18)
            if not new:
                return
            data += new
            whole = data.split(b'\xff\xd9\xff\xd8\xff')      # end of one picture, start of the next
            if len(whole) > 1:                           # keep the newest whole picture
                first = b'' if len(whole) == 2 else b'\xff\xd8\xff'
                self.jpeg, self.taken = first + whole[-2] + b'\xff\xd9', time.time()
                data, last = b'\xff\xd8\xff' + whole[-1], self.taken

    def _advise(self):
        outline = None
        while True:
            jpeg, taken = self.jpeg, self.taken
            if time.time() - self.wanted > 3 or time.time() - taken > 3:
                self.view = {'ok': False, 'text': 'Starting the camera...', 'outline': ''}
                time.sleep(.3)
                continue
            outline = outline or scan.QuickOutline()
            img = cv2.imdecode(np.frombuffer(jpeg, np.uint8), cv2.IMREAD_COLOR)
            if img is not None:
                self.view = placement(outline.find(img), img.shape)
            time.sleep(.1)


def placement(mask, shape):
    """Advice for placing the object, from its outline in the live picture."""
    if mask is None:
        return {'ok': False, 'text': 'No object found. Put it in the middle.', 'outline': ''}
    h, w = shape[:2]
    left, top, wide, tall = cv2.boundingRect(mask)
    edges, _ = cv2.findContours(mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    line = cv2.approxPolyDP(max(edges, key=cv2.contourArea), 2, True)
    line = ' '.join(f'{x},{y}' for x, y in line[:, 0])
    side, up = (left + wide / 2) / w - .5, (top + tall / 2) / h - .5
    cut = left <= 1 or top <= 1 or left + wide >= w - 1 or top + tall >= h - 1
    text = ''
    if wide > .92 * w or tall > .92 * h:
        text = 'Too close. Move the object back.'
    elif abs(side) > .12:
        text = f"Move the object to the {'left' if side > 0 else 'right'}."
    elif cut:
        text = 'Part of the object is outside the picture.'
    elif abs(up) > .2:
        text = f"Point the camera a little {'lower' if up > 0 else 'higher'}."
    elif max(wide / w, tall / h) < .25:
        text = 'Too far. Move the object closer.'
    return {'ok': not text, 'text': text or 'Looks good. Take the photo.', 'outline': line}


def points(edges):
    if not edges:
        return []
    line = cv2.approxPolyDP(max(edges, key=cv2.contourArea), .7, True)
    return line[:, 0].tolist()


class Photo:
    def __init__(self, n):
        self.n, self.status, self.note, self.keep, self.version = n, 'empty', '', False, 0
        self.file, self.outline = CURRENT / 'photos' / f'{n + 1}.jpg', CURRENT / 'outlines' / f'{n + 1}.png'

    def image(self):
        return cv2.imread(str(self.file))

    def mask(self):
        return (cv2.imread(str(self.outline), cv2.IMREAD_GRAYSCALE) > 127).astype(np.uint8)

    @property
    def ready(self):
        return self.status == 'good' or (self.status == 'check' and self.keep)


class Scanner:
    def __init__(self):
        scan.SCANS.mkdir(exist_ok=True)
        self.lock, self.fpga_lock = threading.RLock(), threading.Lock()
        self.jobs, self.finder, self.snapper, self.spi = queue.Queue(), None, None, None
        self.camera, self.fpga = Camera(), False
        self.build = {'running': False, 'part': 0, 'text': '', 'problem': '', 'done': ''}
        self.test, self.cancel, self.fitted = '', False, None
        self.change = 0                                  # goes up on every change, the pages watch it
        self._empty()
        self._load()
        threading.Thread(target=self._work, daemon=True).start()
        threading.Thread(target=self._watch, daemon=True).start()

    # ---------- status ----------

    def _watch(self):
        while True:
            before = self.fpga, self.camera.found
            self.camera.check()
            if self.fpga_lock.acquire(blocking=False):   # busy means that it is building, so it answers
                try:
                    self.fpga = self._link().xfer2([0x10, 0])[1] >> 4 == 0xA
                except Exception:
                    self.fpga, self.spi = False, None
                    time.sleep(20)                       # SPI itself is missing, no need to rush
                finally:
                    self.fpga_lock.release()
            if before != (self.fpga, self.camera.found):
                self.change += 1
            time.sleep(2)

    def _link(self):
        if self.spi is None:
            self.spi = link.open_link()
            self.spi.max_speed_hz = 10_000_000
        return self.spi

    @staticmethod
    def free_gb():
        return shutil.disk_usage(scan.SCANS).free / 1e9

    # ---------- the current scan ----------

    def _empty(self):
        self.name, self.size, self.source = '', [5., 5., 5.], 'phone'
        self.photos = [Photo(n) for n in range(4)]

    def _load(self):
        try:
            data = json.loads((CURRENT / 'scan.json').read_text())
        except (OSError, ValueError):
            return
        self.name, self.size, self.source = data['name'], data['size'], data['source']
        for p, old in zip(self.photos, data['photos']):
            if p.file.exists():
                p.status, p.note, p.keep = old['status'], old['note'], old['keep']
                if p.status == 'waiting' or not p.outline.exists():
                    p.status = 'waiting'
                    self.jobs.put(('outline', p.n, p.version))

    def _save(self):
        with self.lock:
            self.change += 1
            if self.name:
                CURRENT.mkdir(exist_ok=True)
                data = {'name': self.name, 'size': self.size, 'source': self.source,
                        'photos': [{'status': p.status, 'note': p.note, 'keep': p.keep} for p in self.photos]}
                (CURRENT / 'scan.json').write_text(json.dumps(data, indent=2))

    def new(self, name, size, source):
        with self.lock:
            versions = [p.version for p in self.photos]
            shutil.rmtree(CURRENT, ignore_errors=True)
            self._empty()
            for p, v in zip(self.photos, versions):
                p.version = v + 1
            self.name, self.size, self.source = scan.clean_name(name), size, source
            for folder in ('photos', 'outlines'):
                (CURRENT / folder).mkdir(parents=True)
            self.build.update(problem='', done='')
            self._save()

    def discard(self):
        with self.lock:
            shutil.rmtree(CURRENT, ignore_errors=True)
            versions = [p.version for p in self.photos]
            self._empty()
            for p, v in zip(self.photos, versions):
                p.version = v + 1
            self.change += 1

    def count(self):
        return sum(p.status != 'empty' for p in self.photos)

    def next_empty(self):
        return next((p.n for p in self.photos if p.status == 'empty'), None)

    def add_photo(self, n, data):
        """Returns what is wrong, or nothing."""
        img = cv2.imdecode(np.frombuffer(data, np.uint8), cv2.IMREAD_COLOR) if data else None
        if img is None:
            return 'This file is not a photo I can read. Use a JPEG or PNG.'
        if not self.name or self.build['running']:
            return 'There is no scan open for photos right now.'
        s = 1600 / max(img.shape[:2])
        if s < 1:
            img = cv2.resize(img, None, fx=s, fy=s, interpolation=cv2.INTER_AREA)
        with self.lock:
            p = self.photos[n]
            cv2.imwrite(str(p.file), img, [cv2.IMWRITE_JPEG_QUALITY, 95])
            p.outline.unlink(missing_ok=True)
            p.status, p.note, p.keep, p.version = 'waiting', '', False, p.version + 1
            self._forget_fit()
            self.jobs.put(('outline', n, p.version))
            self._save()

    def remove(self, n):
        with self.lock:
            p = self.photos[n]
            p.file.unlink(missing_ok=True)
            p.outline.unlink(missing_ok=True)
            p.status, p.note, p.keep, p.version = 'empty', '', False, p.version + 1
            self._forget_fit()
            self._save()

    def keep(self, n):
        self.photos[n].keep = True
        self._save()

    def outline(self, n):
        """The outline of a photo as a list of points, for the pen."""
        p = self.photos[n]
        if not p.outline.exists():
            return []
        edges, _ = cv2.findContours(p.mask(), cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_NONE)
        return points(edges)

    def prepare_pen(self, n):
        """The first look at a photo takes a few seconds, so it starts when the page opens."""
        img, name = self.photos[n].image(), (n, self.photos[n].version)
        if img is not None:
            with self.pen_lock:
                self.snapper = self.snapper or scan.EdgeSnap()
                self.snapper.look(img, name)

    def snap(self, n, outline, line):
        """Pull the traced part of an outline onto the real edge. Returns the new outline."""
        p = self.photos[n]
        img, name = p.image(), (n, p.version)
        if img is None or len(outline) < 3 or len(line) < 2:
            return []
        with self.pen_lock:
            self.snapper = self.snapper or scan.EdgeSnap()
            mask = self.snapper.snap(img, name, outline, line)
        edges, _ = cv2.findContours(mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_NONE)
        return points(edges)

    pen_lock = threading.Lock()

    def set_outline(self, n, outline):
        with self.lock:
            p = self.photos[n]
            img = p.image()
            if img is None or len(outline) < 3 or self.build['running']:
                return False
            mask = scan.biggest(scan.fill(outline, img.shape[:2]))
            if mask.sum() < 100:
                return False
            cv2.imwrite(str(p.outline), mask * 255)
            p.note = scan.photo_note(mask)
            p.status, p.keep, p.version = 'check' if p.note else 'good', False, p.version + 1
            self._forget_fit()
            self._save()
            return True

    def _forget_fit(self):
        """A changed photo makes old "does not fit" notes on the others worthless."""
        self.fitted = None
        for p in self.photos:
            if p.status == 'check' and 'fit' in p.note:
                p.status, p.note, p.keep = 'good', '', False

    def close_up(self, n):
        p = self.photos[n]
        img = p.image()
        if img is None:
            return None
        if p.outline.exists():
            color = (71, 194, 255) if p.status == 'check' else (255, 255, 255)
            img = scan.close_up(img, p.mask(), color)
        return self._jpeg(img, 700)

    @staticmethod
    def _jpeg(img, side):
        s = min(1, side / max(img.shape[:2]))
        return cv2.imencode('.jpg', cv2.resize(img, None, fx=s, fy=s, interpolation=cv2.INTER_AREA))[1].tobytes()

    # ---------- the work queue: one job at a time ----------

    def _work(self):
        while True:
            job, *args = self.jobs.get()
            try:
                {'outline': self._outline, 'build': self._build, 'test': self._self_test}[job](*args)
            except Exception as e:
                self.build.update(running=False, problem=f'Something went wrong: {e}' if job == 'build' else '')
                if job == 'outline':
                    self._result(*args, None, 'the outline failed, please retake this photo')
                if job == 'test':
                    self.test = f'FAILED: {e}'
                self.change += 1

    def _outline(self, n, version):
        p = self.photos[n]
        if p.version != version:
            return
        self.finder = self.finder or scan.OutlineFinder()
        img = p.image()
        mask = self.finder.find(img) if img is not None else None
        self._result(n, version, mask, scan.photo_note(mask) if mask is not None else 'no object found')

    def _result(self, n, version, mask, note):
        with self.lock:
            p = self.photos[n]
            if p.version != version:                     # a newer photo has arrived
                return
            if mask is not None:
                cv2.imwrite(str(p.outline), mask * 255)
            p.note, p.status, p.version = note, 'none' if mask is None else 'check' if note else 'good', version + 1
            self._save()

    def can_build(self):
        return not self.build['running'] and all(p.ready for p in self.photos)

    def start_build(self):
        with self.lock:
            if self.can_build():
                self.cancel = False
                self.build = {'running': True, 'part': 0, 'text': 'Getting ready', 'problem': '', 'done': ''}
                self.change += 1
                self.jobs.put(('build',))

    def _step(self, part, text):
        if self.cancel:
            raise Stopped('stopped')
        self.build.update(part=part, text=text)
        self.change += 1

    def _build(self):
        try:
            text = 'Working out how the camera was held'
            self._step(.02, text)
            if self.fitted is None:
                self.fitted = scan.prepare([p.mask() for p in self.photos], ANGLES, self.size,
                                           lambda part: self._step(.05 + .65 * part, text))
            frames, coeffs, voxels_per_cm, tilt = self.fitted
            doubts = False
            for p, note in zip(self.photos, scan.fit_notes(frames, coeffs, 4)):
                if note and not p.keep:
                    p.status, p.note, doubts = 'check', note, True
            if doubts:                                   # ask first, nothing is carved yet
                self.build.update(running=False, text='')
                return self._save()
            with self.fpga_lock:
                for last in (False, True):
                    r = scan.build(frames, coeffs, self._link(), lambda n: self._step(
                        .72 + .22 * n / len(frames), 'The FPGA is building the model'))
                    if not r['problem'] or r['problem'] == 'stopped' or last or r['got'] == set():
                        break
                    self._step(.7, 'A photo was lost on the way. Trying again')
            if r['problem'] or not r['got']:
                problem = {'stopped': ''}.get(r['problem'], r['problem'])
                if r['got'] is None and problem:
                    problem = f'The FPGA link is unreliable: {problem}. Check its power and wires.'
                elif r['got'] and problem:
                    problem = f'The model has mistakes: {problem}. Check the wires and run the self-test.'
                self.build.update(running=False, problem=problem)
                self.change += 1
                return
            self._step(.96, 'Saving the model')
            scan.save_stl(r['got'], CURRENT / 'model.stl', 10 / voxels_per_cm)
            result = scan.report(self.name, r, 4, tilt, voxels_per_cm)
            result['Typed size'] = ' x '.join(f'{s:g}' for s in self.size) + ' cm'
            result['Made'] = time.strftime('%d %b %Y, %H:%M')
            (CURRENT / 'report.json').write_text(json.dumps(result, indent=2))
            with self.lock:
                final, name = scan.SCANS / self.name, self.name
                shutil.rmtree(final, ignore_errors=True)
                self._save()
                CURRENT.rename(final)
                self.discard()
                self.build.update(running=False, part=1, text='Done', done=name)
        except Stopped:
            self.build.update(running=False, text='', problem='')
            self.change += 1

    def _self_test(self):
        """The simulated mug from the FPGA tests: 18 photos, every voxel must match."""
        self.test = 'Preparing 18 photos of a simulated mug...'
        self.change += 1
        r = range(-32, 96)
        points = [(i, j, k) for k in r for j in r for i in r
                  if link.in_mug((i + .5) / 32 - 1, (j + .5) / 32 - 1, (k + .5) / 32 - 1)]
        frames = [np.array(link.make_mask(c, points), np.uint8).reshape(128, 128) for c in link.COEFFS]
        self.test = 'The FPGA is building the mug...'
        self.change += 1
        with self.fpga_lock:
            r = scan.build(frames, link.COEFFS, self._link())
        self.test = f"FAILED: {r['problem']}" if r['problem'] else \
            f"PASSED: {len(r['got']):,} voxels, 0 different, {r['send']:.2f} s"
        self.change += 1

    # ---------- saved scans ----------

    @staticmethod
    def saved():
        out = []
        for f in scan.SCANS.iterdir():
            if not f.name.startswith('.') and (f / 'model.stl').exists():
                try:
                    out.append((f.stat().st_mtime, f.name, json.loads((f / 'report.json').read_text())))
                except (OSError, ValueError):
                    pass
        return [(name, report) for _, name, report in sorted(out, reverse=True)]

    @staticmethod
    def folder(name):
        """The folder of a saved scan, or nothing. Never leaves the scans folder."""
        f = scan.SCANS / name
        return f if name == scan.clean_name(name) and (f / 'model.stl').exists() else None

    def free_names(self, name):
        """Three names like this one that are not taken."""
        name = scan.clean_name(name)
        base, _, number = name.rpartition(' ')
        base, number = (base, int(number)) if base and number.isdigit() else (name, 1)
        while self.taken(f'{base} {number + 1}'):
            number += 1
        ideas = [f'{base} {number + 1}', f'{base} new', f"{base} {time.strftime('%-d %b')}",
                 f'{base} {number + 2}', f'{base} {number + 3}']
        return [x for x in ideas if not self.taken(x)][:3]

    @staticmethod
    def taken(name):
        name = scan.clean_name(name).lower()
        return any(f.name.lower() == name for f in scan.SCANS.iterdir())

    @staticmethod
    def first_photo(folder):
        return next(iter(sorted((folder / 'photos').glob('*.*'))), None)

    @staticmethod
    def export(folder, kind):
        if kind == 'stl':
            return (folder / 'model.stl').read_bytes()
        model = trimesh.load(folder / 'model.stl')
        if kind == 'glb':                                # this type is in meters with y up
            model.apply_scale(.001)
            model.apply_transform(trimesh.transformations.rotation_matrix(-np.pi / 2, (1, 0, 0)))
        data = model.export(file_type=kind)
        return data.encode() if isinstance(data, str) else data

    def reopen(self, name):
        """Copy a saved scan back to change its photos. The old model stays until the new one is done."""
        f = self.folder(name)
        files = sorted((f / 'photos').glob('*.*')) if f else []
        if len(files) != 4 or self.build['running']:
            return False
        report = json.loads((f / 'report.json').read_text())
        text = report.get('Typed size') or report['Size (W x D x H)']
        size = [float(x) for x in text.removesuffix(' cm').split(' x ')]
        self.new(name, size, 'phone')
        for p, file in zip(self.photos, files):
            self.add_photo(p.n, file.read_bytes())
            old = f / 'outlines' / f'{p.n + 1}.png'
            if old.exists():                             # keep the outline, it may be redrawn by hand
                with self.lock:
                    shutil.copy(old, p.outline)
                    p.status, p.version = 'good', p.version + 1
        self._save()
        return True

    def delete(self, name):
        if self.folder(name):
            shutil.rmtree(scan.SCANS / name)
            self.change += 1
