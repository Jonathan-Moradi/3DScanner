"""3D scan of any object: photos in, 3D model out. The Pi finds the outlines, the FPGA builds the model.

Run:  ~/tools/bin/python ~/scanner/scan.py PHOTO_FOLDER "NAME" WIDTH DEPTH HEIGHT     (sizes in cm, roughly)

The size is a rough guess: half a cm wrong is fine, the photos correct it.
Photos are used in name order and must go around the object in equal steps over half a turn:
4 photos = front, right corner, right side, back corner. Needs scan_test.py and isnet-general-use.onnx
in the same folder. Results are saved in scans/NAME."""
import argparse, json, math, os, shutil, sys, time
from pathlib import Path
import cv2
import numpy as np
import onnxruntime
from skimage import measure
import scan_test as link

HOME = Path(__file__).resolve().parent
SCANS = HOME / 'scans'
SCALE = 0.9                                  # frame pixels per half voxel, same as in the simulation
FULL, STIFF = .2, 4                          # camera fit: prefer a full model, and the size you typed
K, J, I = (2 * a.ravel() - 63 for a in np.indices((64, 64, 64)))


# ---------- 1. Outlines (Pi) ----------

class OutlineFinder:
    """Ready-made AI model (ISNet) that separates the main object from any background."""
    MODEL, SIZE, MEAN, SPREAD = 'isnet-general-use.onnx', 1024, .5, 1

    def __init__(self):
        self.net = onnxruntime.InferenceSession(str(HOME / self.MODEL), providers=['CPUExecutionProvider'])
        self.input = self.net.get_inputs()[0].name

    def find(self, img):
        """Look at the whole photo. If the outline runs off the edge (it caught the table or a stand),
        zoom in on the middle and look again."""
        h, w = img.shape[:2]
        if (np.ptp(img.astype(int), axis=2).max() == 0) and ((img < 30) | (img > 225)).mean() > .98:
            return (img[:, :, 0] > 127).astype(np.uint8)         # already a black and white outline
        first = None
        for part in (1, .7, .5, .35):
            a, b = int(h * part), int(w * part)
            y, x = (h - a) // 2, (w - b) // 2
            mask = self.look(img[y:y + a, x:x + b])
            if mask is None:
                continue
            full = np.zeros((h, w), np.uint8)
            full[y:y + a, x:x + b] = mask
            first = full if first is None else first
            left, top, wide, tall = cv2.boundingRect(mask)
            if left and top and left + wide < b and top + tall < a and max(wide, tall) > .15 * max(h, w):
                return full
        return first

    def look(self, img):
        x = cv2.resize(cv2.cvtColor(img, cv2.COLOR_BGR2RGB), (self.SIZE, self.SIZE), interpolation=cv2.INTER_AREA)
        x = ((x / max(x.max(), 1) - self.MEAN) / self.SPREAD).astype(np.float32).transpose(2, 0, 1)[None]
        y = self.net.run(None, {self.input: x})[0][0, 0]
        y = (y - y.min()) / max(y.max() - y.min(), 1e-6)
        mask = (cv2.resize(y, img.shape[1::-1]) > .5).astype(np.uint8)
        n, labels, stats, centers = cv2.connectedComponentsWithStats(mask)
        if n < 2:
            return None
        h, w = mask.shape                    # keep the big shape closest to the middle
        away = np.hypot((centers[1:, 0] - w / 2) / w, (centers[1:, 1] - h / 2) / h)
        best = 1 + (stats[1:, cv2.CC_STAT_AREA] * np.exp(-4 * away)).argmax()
        edges, _ = cv2.findContours((labels == best).astype(np.uint8), cv2.RETR_EXTERNAL,
                                    cv2.CHAIN_APPROX_NONE)
        return cv2.drawContours(np.zeros((h, w), np.uint8), edges, -1, 1, cv2.FILLED)


class QuickOutline(OutlineFinder):
    """A small, fast version (U2-Net) for the live camera view."""
    MODEL, SIZE, MEAN, SPREAD = 'u2netp.onnx', 320, (.485, .456, .406), (.229, .224, .225)


class EdgeSnap:
    """Pulls a line traced by hand onto the real edge of the object, with a ready-made AI model (MobileSAM).
    Where there is no edge close to the line, the line stays as it was drawn."""
    def __init__(self):
        self.encoder, self.decoder = (onnxruntime.InferenceSession(str(HOME / f'redraw-{part}.onnx'),
                                      providers=['CPUExecutionProvider']) for part in ('encoder', 'decoder'))
        self.photo, self.seen = None, None

    def look(self, img, photo):
        """The slow part, done once for each photo. photo = any name for it."""
        if self.photo != photo:
            h, w = img.shape[:2]
            s = 1024 / max(h, w)
            small = cv2.resize(cv2.cvtColor(img, cv2.COLOR_BGR2RGB), (round(w * s), round(h * s)))
            x = np.zeros((1024, 1024, 3), np.float32)
            x[:small.shape[0], :small.shape[1]] = (small - [123.675, 116.28, 103.53]) / [58.395, 57.12, 57.375]
            self.seen, self.photo = self.encoder.run(None, {'image': x.transpose(2, 0, 1)[None]})[0], photo

    def snap(self, img, photo, outline, line):
        """outline = the whole outline with the traced part in it, line = the traced part, both in photo pixels"""
        self.look(img, photo)
        h, w = img.shape[:2]
        s = 1024 / max(h, w)
        drawn = fill(outline, (h, w))
        x, y, wide, tall = cv2.boundingRect(drawn)
        size = max(wide, tall)
        m = .02 * size
        box = np.float32([[max(x - m, 0), max(y - m, 0), min(x + wide + m, w), min(y + tall + m, h)]]) * s
        y = cv2.resize(self.decoder.run(None, {'emb': self.seen, 'box': box})[0][0, 0], (1024, 1024))
        found = (cv2.resize(y[:round(h * s), :round(w * s)], (w, h)) > 0).astype(np.uint8)
        reach = max(4, round(REACH * size))
        away = cv2.distanceTransform(1 - cv2.morphologyEx(found, cv2.MORPH_GRADIENT, np.ones((3, 3), np.uint8)),
                                     cv2.DIST_L2, 5)
        track = []
        for a, b in zip(line[:-1], line[1:]):
            track += np.linspace(a, b, max(1, int(np.hypot(*np.subtract(a, b)) / 3)), endpoint=False).tolist()
        track = np.rint(np.clip(track + [line[-1]], 0, (w - 1, h - 1))).astype(int)
        close = (away[track[:, 1], track[:, 0]] <= reach).astype(np.uint8)
        gap = max(3, round(.12 * size / 3)) | 1          # a short miss between two snapped parts snaps too
        close = np.pad(close, gap, mode='edge')[None]
        close = cv2.morphologyEx(close, cv2.MORPH_CLOSE, np.ones((1, gap), np.uint8))[0, gap:-gap]
        near = np.zeros((h, w), np.uint8)
        for x, y in track[close > 0].tolist():
            cv2.circle(near, (x, y), round(1.4 * reach), 1, cv2.FILLED)
        return biggest(np.where(near > 0, found, drawn).astype(np.uint8))


REACH = .08                                  # how far a traced line may move, as a part of the object size


def fill(outline, shape):
    return cv2.fillPoly(np.zeros(shape, np.uint8), [np.rint(outline).astype(np.int32)], 1)


def biggest(mask):
    """The biggest shape without holes."""
    edges, _ = cv2.findContours(mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_NONE)
    out = np.zeros_like(mask)
    return cv2.drawContours(out, [max(edges, key=cv2.contourArea)], -1, 1, cv2.FILLED) if edges else out


def photo_note(mask):
    """What is wrong with this photo, or nothing."""
    x, y, w, h = cv2.boundingRect(mask)
    if x == 0 or y == 0 or x + w >= mask.shape[1] or y + h >= mask.shape[0]:
        return 'the object is cut off'
    if max(w, h) < .15 * max(mask.shape):
        return 'the object is too small, move closer'
    return ''


def close_up(img, mask, color=(0, 220, 0)):
    """The object with its outline, for the check picture."""
    x, y, w, h = cv2.boundingRect(mask)
    m = max(w, h) // 5
    edges, _ = cv2.findContours(mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_NONE)
    img = cv2.drawContours(img.copy(), edges, -1, color, max(2, h // 120))
    return img[max(y - m, 0):y + h + m, max(x - m, 0):x + w + m]


def fit_notes(frames, coeffs, count):
    """Photos whose outline does not fit the other photos."""
    return [f'{part:.0%} of the outline does not fit the other photos' if part > .08 else ''
            for part in mismatch(frames, coeffs)[:count]]


# ---------- 2. Find how the camera was held and prepare the pictures for the FPGA (Pi) ----------

def coefficients(turn, tilt):
    """Object turned by `turn` degrees, camera looking down by `tilt` degrees."""
    s, a, e = SCALE * 16384, math.radians(turn), math.radians(tilt)
    return tuple(round(s * n) for n in (math.cos(a), -math.sin(a), math.sin(e) * math.sin(a),
                                        -math.cos(e), math.sin(e) * math.cos(a)))


def project(c, keep=slice(None)):
    """The same calculation as the FPGA: which pixel each voxel lands on."""
    return ((link.CU + c[0] * I[keep] + c[1] * K[keep] + 8192) >> 14,
            (link.CV + c[2] * I[keep] + c[3] * J[keep] + c[4] * K[keep] + 8192) >> 14)


def carve(frames, coeffs):
    keep = np.arange(64 ** 3)
    for f, c in zip(frames, coeffs):
        u, v = project(c, keep)
        ok = (u >= 0) & (u < 128) & (v >= 0) & (v < 128)
        ok[ok] = f[v[ok], u[ok]] > 0
        keep = keep[ok]
    return keep


def mismatch(frames, coeffs):
    """For each picture: the part of its outline that the other pictures do not allow."""
    keep, out = carve(frames, coeffs), []
    for f, c in zip(frames, coeffs):
        u, v = project(c, keep)
        seen = np.zeros((128, 128), np.uint8)
        seen[v, u] = 1
        seen = cv2.dilate(seen, np.ones((3, 3), np.uint8))
        out.append(((f > 0) & (seen == 0)).sum() / max((f > 0).sum(), 1))
    return out


class CameraFit:
    """Tries camera positions on a small 32x32x32 block until all the outlines agree with each other."""
    PAD, SIZE = 8, 80

    def __init__(self, masks, angles, size):
        self.angles, self.small, self.boxes = angles, [], []
        width, depth, height = self.typed = np.array(size, float)
        self.slack = np.maximum(.7, .15 * self.typed)    # how wrong the typed size may be, in cm
        self.block = [(2 * a.ravel() - 31) / 64 for a in np.indices((32, 32, 32))]
        start = []
        for m, a in zip(masks, angles):
            x, y, w, h = cv2.boundingRect(m)
            s = 64 / max(w, h)
            move = np.float32([[s, 0, self.PAD - s * x], [0, s, self.PAD - s * y]])
            soft = cv2.GaussianBlur(m * 255, (0, 0), max(.4 / s, .1))
            self.small.append(cv2.warpAffine(soft, move, (self.SIZE, self.SIZE)) > 127)
            self.boxes.append((x, y, s))
            a = math.radians(a)
            start.append((s * w / math.hypot(width * math.cos(a), depth * math.sin(a)),
                          self.PAD + (s * w - 1) / 2, self.PAD + (s * h - 1) / 2, 0))
        self.sure = np.isin(angles, (0, 90))             # their scale is known from the width and depth
        self.wide = np.array([m.any(0).sum() for m in self.small], float)
        self.start = np.array(start, float)              # per photo: pixels per cm, center x, center y, extra turn

    def across(self, size):
        a = np.radians(self.angles)
        return np.hypot(size[0] * np.cos(a), size[1] * np.sin(a))

    def error(self, tilt, cam, size):
        i, j, k = self.block[2] * size[0], self.block[1] * size[2], self.block[0] * size[1]
        e, keep, pixels = math.radians(tilt), np.ones(32 ** 3, bool), []
        for m, a, (zoom, cx, cy, extra) in zip(self.small, self.angles, cam):
            a = math.radians(a + extra)
            c, s = math.cos(a), math.sin(a)
            u = np.rint(zoom * (c * i - s * k) + cx).astype(int)
            v = np.rint(zoom * (math.sin(e) * (s * i + c * k) - math.cos(e) * j) + cy).astype(int)
            inside = (u >= 0) & (u < self.SIZE) & (v >= 0) & (v < self.SIZE)
            inside[inside] = m[v[inside], u[inside]]
            keep &= inside
            pixels.append((u, v))
        total = -FULL * keep.mean()                      # among equal answers prefer the fullest model
        total += 4e-4 * tilt + STIFF * (((cam[:, 0] * self.across(size) / self.wide - 1) * self.sure) ** 2).sum()
        total += .5 * ((size / self.typed - 1) ** 2).sum()
        total += 3e-4 * np.mean(cam[:, 3] ** 2)           # stay near the planned angles unless the photos disagree
        for m, (u, v), (zoom, *_) in zip(self.small, pixels, cam):
            seen = np.zeros((self.SIZE, self.SIZE), np.uint8)
            seen[v[keep], u[keep]] = 1
            r = 2 * math.ceil(max(size) / 32 * zoom / 2) + 1
            total += (m & (cv2.dilate(seen, np.ones((r, r), np.uint8)) == 0)).sum() / m.sum()
        return total

    def improve(self, tilt, cam, size, steps):
        best = self.error(tilt, cam, size)
        for step in steps:
            for _ in range(3):
                before = best
                for n in range(-3, len(cam)):            # -3..-1: depth, height, width. 0 and up: the photos
                    moves = [2, 1, 0] + [3] * (n >= 0 and not self.sure[n]) if n >= 0 else [0]
                    for part in moves:
                        for sign in (1, -1):
                            while True:
                                new_cam, new_size = cam.copy(), size.copy()
                                if n < 0:
                                    new_size[n] += sign * step * .15 * self.slack[n]
                                    if abs(new_size[n] - self.typed[n]) > self.slack[n]:
                                        break
                                    new_cam[:, 0] *= self.across(size) / self.across(new_size)
                                else:
                                    new_cam[n, part] += sign * step * (cam[n, 0] / 40, 1, 1, 3)[part]
                                    if abs(new_cam[n, 3]) > 15:
                                        break
                                new = self.error(tilt, new_cam, new_size)
                                if new > best - 1e-6:
                                    break
                                best, cam, size = new, new_cam, new_size
                if before - best < 1e-3:
                    break
        return best, tilt, cam, size

    def run(self, progress=lambda part: None):
        tries = []
        for t in range(0, 61, 10):
            tries.append(self.improve(t, self.start, self.typed, (3, 1.5)))
            progress(len(tries) / 12)
        for d in (5, 2.5):
            best = min(tries, key=lambda t: t[0])
            tries += [self.improve(t, *best[2:], (1.5,)) for t in (best[1] - d, best[1] + d) if t >= 0]
            progress(len(tries) / 12)
        best = min(tries, key=lambda t: t[0])
        return self.improve(*best[1:], (1.5, .7))


def prepare(masks, angles, size, progress=lambda part: None):
    """Returns the pictures and coefficients for the FPGA, the voxels per cm and the camera tilt."""
    fit = CameraFit(masks, angles, size)
    _, tilt, cam, size = fit.run(progress)
    reach = 0
    for m, (x, y, s), (zoom, cx, cy, _) in zip(masks, fit.boxes, cam):
        w, h = cv2.boundingRect(m)[2:]
        ends = fit.PAD - cx, fit.PAD + s * w - cx, fit.PAD - cy, fit.PAD + s * h - cy
        reach = max(reach, max(map(abs, ends)) / zoom)
    voxels_per_cm = min(60 / max(size), 62 / (2 * SCALE * reach))
    px = 2 * SCALE * voxels_per_cm                       # frame pixels per cm
    frames = []
    for m, (x, y, s), (zoom, cx, cy, _) in zip(masks, fit.boxes, cam):
        z = px * s / zoom
        move = np.float32([[z, 0, 63.5 + px / zoom * (fit.PAD - cx) - z * x],
                           [0, z, 63.5 + px / zoom * (fit.PAD - cy) - z * y]])
        soft = cv2.GaussianBlur(m * 255, (0, 0), max(.4 / z, .1))
        frames.append((cv2.warpAffine(soft, move, (128, 128)) > 100).astype(np.uint8))
    coeffs = [coefficients(a + c[3], tilt) for a, c in zip(angles, cam)]
    v, u = np.abs(np.indices((128, 128)) - 63.5) / px * 2
    for wide, turn in ((size[0], 0), (size[1], 90)):     # the block to start from
        frames.append(((u <= wide * 1.05) & (v <= size[2] * 1.03)).astype(np.uint8))
        coeffs.append(coefficients(turn, 0))
    return frames, coeffs, voxels_per_cm, tilt


# ---------- 3. Results ----------

def save_stl(voxels, path, mm):
    grid = np.zeros(64 ** 3)
    grid[list(voxels)] = 1
    points, faces, _, _ = measure.marching_cubes(np.pad(grid.reshape(64, 64, 64), 1), .5)
    k, j, i = points.T * mm
    t = np.stack([i, -k, j], 1)[faces]
    out = np.zeros(len(t), dtype=[('n', '<f4', 3), ('t', '<f4', (3, 3)), ('a', '<u2')])
    out['t'] = t
    side = np.cross(t[:, 1] - t[:, 0], t[:, 2] - t[:, 0])
    out['n'] = side / np.maximum(np.linalg.norm(side, axis=1, keepdims=True), 1e-9)
    path.write_bytes(bytes(80) + np.uint32(len(t)).tobytes() + out.tobytes())


def build(frames, coeffs, spi=None, before_photo=lambda n: None):
    """Send the pictures to the FPGA and read the model back. before_photo can stop the build."""
    expected = set(carve(frames, coeffs).tolist())

    def packets():
        for n, (c, f) in enumerate(zip(coeffs, frames)):
            before_photo(n)
            yield list(link.frame_packet(c, f.ravel().tolist()))
    r = link.scan(spi or link.open_link(), 10, packets(), expected, expected)
    if not r['got'] and not r['problem']:
        r['problem'] = 'nothing is left of the model, the photos do not fit together'
    return r


def report(name, r, photos, tilt, voxels_per_cm):
    size = [(max(c) - min(c) + 1) / voxels_per_cm
            for c in zip(*((n % 64, n // 4096, n // 64 % 64) for n in r['got']))]
    return {'Name': name, 'Photos used': photos, 'Camera tilt': f'{tilt:.0f} degrees',
            'Building the model': f"{r['send']:.2f} s (FPGA)", 'Reading the model': f"{r['read'] * 1000:.0f} ms",
            'Voxels': len(r['got']), 'Differ from expected': r['diff'],
            'Size (W x D x H)': ' x '.join(f'{s:.1f}' for s in size) + ' cm'}


def clean_name(name):
    return ''.join(ch if ch.isalnum() or ch in ' -_' else '_' for ch in name).strip() or 'scan'


def main():
    p = argparse.ArgumentParser(description='3D scan of any object from 4 to 36 photos')
    p.add_argument('photos', type=Path)
    p.add_argument('name')
    p.add_argument('size', type=float, nargs=3, metavar=('WIDTH', 'DEPTH', 'HEIGHT'))
    p.add_argument('--step', type=float, help='degrees between photos (default: half a turn / number of photos)')
    p.add_argument('--yes', action='store_true', help='do not ask about doubtful photos')
    a = p.parse_args()

    files = sorted(f for f in a.photos.glob('*') if f.suffix.lower() in ('.jpg', '.jpeg', '.png'))
    if not 4 <= len(files) <= 36:
        sys.exit(f'Found {len(files)} photos in {a.photos}. I need 4 to 36.')
    if min(a.size) <= 0:
        sys.exit('Width, depth and height must be more than 0')
    step = a.step or 180 / len(files)
    angles = [n * step for n in range(len(files))]
    final, folder = SCANS / clean_name(a.name), SCANS / '.working'
    shutil.rmtree(folder, ignore_errors=True)
    (folder / 'photos').mkdir(parents=True)

    print(f'{len(files)} photos of "{a.name}". Finding the outlines...')
    finder, masks, notes, checks = OutlineFinder(), [], [], []
    start = time.time()
    for f in files:
        shutil.copy(f, folder / 'photos')
        img = cv2.imread(str(f))
        mask = finder.find(img) if img is not None else None
        if mask is None:
            sys.exit(f'{f.name}: no object found. Please retake this photo.')
        masks.append(mask)
        notes.append(photo_note(mask))
        crop = close_up(img, mask)
        s = 300 / max(crop.shape[:2])
        crop = cv2.resize(crop, None, fx=s, fy=s, interpolation=cv2.INTER_AREA)
        tile = np.zeros((300, 300, 3), np.uint8)
        tile[:crop.shape[0], :crop.shape[1]] = crop
        checks.append(tile)
    seconds = time.time() - start

    print('Working out how the camera was held...')
    frames, coeffs, voxels_per_cm, tilt = prepare(masks, angles, a.size)
    notes = [note or fit for note, fit in zip(notes, fit_notes(frames, coeffs, len(files)))]
    print(f'  The camera looked down by about {tilt:.0f} degrees')
    for f, note in zip(files, notes):
        print(f'  {f.name}: ' + (f'CHECK, {note}' if note else 'good'))
    while len(checks) % 6:
        checks.append(np.zeros((300, 300, 3), np.uint8))
    cv2.imwrite(str(folder / 'outlines.jpg'),
                np.vstack([np.hstack(checks[n:n + 6]) for n in range(0, len(checks), 6)]))
    if any(notes) and not a.yes:
        shutil.copy(folder / 'outlines.jpg', SCANS / 'check.jpg')
        print(f'Look at {SCANS}/check.jpg')
        if input('Build the model anyway? (y/n) ').strip().lower() != 'y':
            sys.exit('Stopped. Retake the photos marked CHECK and run again.')

    print('The FPGA is building the model at 10 MHz...')
    r = build(frames, coeffs)
    if r['got']:
        save_stl(r['got'], folder / 'model.stl', 10 / voxels_per_cm)
        result = report(a.name, r, len(files), tilt, voxels_per_cm)
        result |= {'Finding the outlines': f'{seconds:.1f} s (Pi)', 'Photos to check': sum(map(bool, notes)),
                   'Saved in': str(final)}
        (folder / 'report.json').write_text(json.dumps(result, indent=2))
        shutil.rmtree(final, ignore_errors=True)         # a new scan with the same name replaces the old one
        folder.rename(final)
        print('\n================ 3D SCAN ================')
        for name, value in result.items():
            print(f'{name:<23}{value}')
    print('PROBLEM: ' + r['problem'] if r['problem'] else 'PASSED')


def clean_up():
    """Leave no half-finished scan behind, and give the files back to the normal user after sudo."""
    scans = SCANS
    shutil.rmtree(scans / '.working', ignore_errors=True)
    if 'SUDO_UID' in os.environ and scans.exists():
        for f in [scans, *scans.rglob('*')]:
            os.chown(f, int(os.environ['SUDO_UID']), int(os.environ['SUDO_GID']))


if __name__ == '__main__':
    try:
        main()
    finally:
        clean_up()
