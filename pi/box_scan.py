"""First real scan: photos of the box -> outlines -> FPGA over SPI at 10 MHz -> box_scan.stl
Run: sudo python3 ~/box_scan.py        (needs scan_test.py in the same folder)"""
import math, sys
from pathlib import Path
import cv2
import numpy as np
from skimage import measure
import scan_test as link

HOME = Path(__file__).resolve().parent
PHOTOS = [HOME / 'photos' / f'box{n}.jpg' for n in range(4)]
STEP = 90                    # degrees the box was turned between photos (clockwise from above)
BOX_WIDTH = 50               # width of the box in the model, in voxels (the grid is 64)
SCALE = 0.9                  # same scale as in the simulation


def outline(photo):
    """Separate the box from the wall and the carton. Returns a 0/1 picture."""
    img = cv2.imread(str(photo))
    if img is None:
        sys.exit(f'Cannot open {photo}')
    h, w = img.shape[:2]
    mask = np.full((h, w), cv2.GC_BGD, np.uint8)
    mask[h * 15 // 100:h * 83 // 100, w * 12 // 100:w * 93 // 100] = cv2.GC_PR_FGD
    cv2.grabCut(img, mask, None, np.zeros((1, 65)), np.zeros((1, 65)), 6, cv2.GC_INIT_WITH_MASK)
    box = np.isin(mask, (cv2.GC_FGD, cv2.GC_PR_FGD))

    # Below the carton's edge, remove the shadow: it is darker but has the carton's color
    lab = cv2.cvtColor(cv2.GaussianBlur(img, (9, 9), 0), cv2.COLOR_BGR2LAB)[..., 1:].astype(float)
    carton = np.median(lab[h * 85 // 100:h * 92 // 100].reshape(-1, 2), axis=0)
    wall = np.median(lab[:h // 10].reshape(-1, 2), axis=0)
    sides = np.median(np.hstack([lab[:, :w // 20], lab[:, -w // 20:]]), axis=1)
    edge = np.argmax(np.hypot(*(sides - carton).T) < np.hypot(*(sides - wall).T))
    box[edge:] &= np.hypot(*(lab[edge:] - carton).transpose(2, 0, 1)) > 12

    box = cv2.morphologyEx(box.astype(np.uint8), cv2.MORPH_OPEN, np.ones((9, 9)))
    box = cv2.morphologyEx(box, cv2.MORPH_CLOSE, np.ones((25, 1)))      # fill thin gaps
    _, labels, stats, _ = cv2.connectedComponentsWithStats(box)
    box = (labels == 1 + stats[1:, cv2.CC_STAT_AREA].argmax()).astype(np.uint8)
    edges, _ = cv2.findContours(box, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_NONE)
    return cv2.drawContours(box, edges, -1, 1, cv2.FILLED)


def size(box):
    ys, xs = np.nonzero(box)
    return np.percentile(xs, .2), np.percentile(xs, 99.8), ys.min(), ys.max()


def to_frame(box, zoom):
    """Center the box and shrink it to the FPGA's 128x128 picture."""
    x0, x1, y0, y1 = size(box)
    move = np.float32([[zoom, 0, 63.5 - zoom * (x0 + x1) / 2],
                       [0, zoom, 63.5 - zoom * (y0 + y1) / 2]])
    small = cv2.warpAffine(cv2.GaussianBlur(box * 255, (0, 0), .4 / zoom), move, (128, 128))
    return (small > 100).astype(np.uint8)


def coefficients(degrees):
    """Camera numbers for a level camera and a box turned by this angle."""
    s, t = SCALE * 16384, math.radians(degrees)
    return round(s * math.cos(t)), round(-s * math.sin(t)), 0, round(-s), 0


def save_stl(voxels, path):
    grid = np.zeros(64 ** 3)
    grid[list(voxels)] = 1
    points, faces, _, _ = measure.marching_cubes(np.pad(grid.reshape(64, 64, 64), 1), .5)
    k, j, i = points.T
    t = np.stack([i, -k, j], 1)[faces]
    out = np.zeros(len(t), dtype=[('n', '<f4', 3), ('t', '<f4', (3, 3)), ('a', '<u2')])
    out['t'] = t
    path.write_bytes(bytes(80) + np.uint32(len(t)).tobytes() + out.tobytes())


def main():
    print('Finding the box in each photo...')
    boxes = [outline(p) for p in PHOTOS]
    widths = [size(b)[1] - size(b)[0] for b in boxes]
    zoom = BOX_WIDTH * 2 * SCALE / np.mean(widths)
    masks = [to_frame(b, zoom) for b in boxes]
    cv2.imwrite(str(HOME / 'photos' / 'outlines.png'),
                cv2.resize(np.hstack(masks) * 255, None, fx=3, fy=3, interpolation=cv2.INTER_NEAREST))

    packets, expected = [], set(range(64 ** 3))
    for n, m in enumerate(masks):
        c, flat = coefficients(n * STEP), m.ravel().tolist()
        packets.append(list(link.frame_packet(c, flat)))
        expected = link.carve(c, flat, expected)

    print(f'Sending {len(packets)} photos to the FPGA at 10 MHz...')
    r = link.scan(link.open_link(), 10, packets, expected, expected)
    if r['got']:
        save_stl(r['got'], HOME / 'box_scan.stl')
        i, j, k = zip(*((n % 64, n // 64 % 64, n // 4096) for n in r['got']))
        cm = 5 / BOX_WIDTH
        print('\n================ BOX SCAN ================')
        print(f"Photos used            {r['photos']}")
        print(f"Send and carve         {r['send']:.2f} s")
        print(f"Read the model         {r['read'] * 1000:.0f} ms")
        print(f"Voxels in the model    {len(r['got'])}")
        print(f"Differ from expected   {r['diff']}")
        print('Size (W x D x H)       ' + ' x '.join(f'{(max(a) - min(a) + 1) * cm:.1f}' for a in (i, k, j)) + ' cm')
        print('Saved                  box_scan.stl')
    print('PROBLEM: ' + r['problem'] if r['problem'] else 'PASSED: the FPGA carved exactly the expected model')


if __name__ == '__main__':
    main()
