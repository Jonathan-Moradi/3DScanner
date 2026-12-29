"""Milestone B on real hardware: 18 mug photos over SPI, model read back and checked.
Runs once at each speed and ends with a run report."""
import mmap, os, time
import spidev

SPEEDS = (5, 10)             # MHz
VIEWS = 18
CU = CV = 1040384            # 63.5 in Q14
COEFFS = [                   # a1, a2, b1, b2, b3 for each view
    (14746, 0, 0, -14243, 3816), (13856, -5043, 1305, -14243, 3586),
    (11296, -9478, 2453, -14243, 2924), (7373, -12770, 3305, -14243, 1908),
    (2561, -14522, 3758, -14243, 663), (-2561, -14522, 3758, -14243, -663),
    (-7373, -12770, 3305, -14243, -1908), (-11296, -9478, 2453, -14243, -2924),
    (-13856, -5043, 1305, -14243, -3586), (-14746, 0, 0, -14243, -3816),
    (-13856, 5043, -1305, -14243, -3586), (-11296, 9478, -2453, -14243, -2924),
    (-7373, 12770, -3305, -14243, -1908), (-2561, 14522, -3758, -14243, -663),
    (2561, 14522, -3758, -14243, 663), (7373, 12770, -3305, -14243, 1908),
    (11296, 9478, -2453, -14243, 2924), (13856, 5043, -1305, -14243, 3586)]


def in_mug(x, y, z):
    bx = x + 0.14
    d = (bx - 0.63) ** 2 + (y + 0.02) ** 2
    return ((bx * bx + z * z <= 0.2116 and -0.78 <= y <= 0.66) or
            (0.0225 <= d <= 0.0841 and -0.09 <= z <= 0.09 and bx > 0.36))


def project(c, i, j, k):
    x, y, z = 2 * i - 63, 2 * j - 63, 2 * k - 63
    return ((CU + c[0] * x + c[1] * z + 8192) >> 14,
            (CV + c[2] * x + c[3] * y + c[4] * z + 8192) >> 14)


def make_mask(c, points):
    mask = bytearray(16384)
    for u, v in {project(c, *p) for p in points}:
        for vv in range(max(v - 1, 0), min(v + 2, 128)):
            for uu in range(max(u - 1, 0), min(u + 2, 128)):
                mask[vv * 128 + uu] = 1
    return mask


def frame_packet(c, mask):
    head = b''.join(n.to_bytes(3, 'big', signed=True) for n in c)
    head += CU.to_bytes(4, 'big') + CV.to_bytes(4, 'big')
    pixels = b''.join(b'\xdc\x78\x3c' if m else b'\x14\x18\x1e' for m in mask)
    return b'\x01' + head + pixels


def carve(c, mask, left):
    keep = set()
    for n in left:
        u, v = project(c, n % 64, (n // 64) % 64, n // 4096)
        if 0 <= u < 128 and 0 <= v < 128 and mask[v * 128 + u]:
            keep.add(n)
    return keep


def open_link():
    # Gentle pin drive (2 mA, slow edges): strong edges disturb chip select on jumper wires
    f = os.open('/dev/gpiomem0', os.O_RDWR | os.O_SYNC)
    pads = memoryview(mmap.mmap(f, 0x30000)).cast('I')
    for gpio in (8, 10, 11):
        i = (0x20004 + 4 * gpio) // 4
        pads[i] = pads[i] & ~0x31
    s = spidev.SpiDev()
    s.open(0, 0)
    s.mode = 0
    return s


class ScanError(Exception):
    pass


def wait_status(s, wanted, what, ignore_error=False):
    """Wait until the wanted value is read. Gives up on an error or after 2 seconds."""
    end = time.time() + 2
    while True:
        st = s.xfer2([0x10, 0])[1]
        if st >> 4 != 0xA:
            raise ScanError(f'no valid answer {what} (status {st:#04x})')
        if st & 2 and not ignore_error:
            raise ScanError(f'the FPGA reported an error {what} (status {st:#04x})')
        if wanted(st):
            return
        if time.time() > end:
            raise ScanError(f'timeout {what} (status {st:#04x})')


def scan(s, mhz, packets, expected, real):
    """One full scan. Returns everything the report needs."""
    s.max_speed_hz = mhz * 1_000_000
    r = dict(mhz=mhz, photos=0, problem='', got=None)
    try:
        start = time.time()
        s.xfer2([0x03])                              # START_SCAN, also clears an old error
        wait_status(s, lambda st: st == 0xA1, 'after START_SCAN', ignore_error=True)
        s.xfer2([0x02, 100, 0])                      # CONFIG: threshold 100, no invert
        for n, p in enumerate(packets):
            wait_status(s, lambda st: st & 1, f'before photo {n + 1}')
            s.xfer3(p)
            r['photos'] = n + 1
        wait_status(s, lambda st: st == 0xA1, 'after the last photo')
        r['send'] = time.time() - start
        start = time.time()
        data = s.xfer3([0x11] + [0] * 32768)[1:]
        r['read'] = time.time() - start
        wait_status(s, lambda st: st == 0xA1, 'after reading the model')
        got = {n * 8 + b for n, byte in enumerate(data) for b in range(8) if byte >> b & 1}
        r.update(got=got, diff=len(got ^ expected), lost=len(real - got))
        if r['diff']:
            r['problem'] = f"{r['diff']} voxels differ from the simulation"
    except ScanError as e:
        r['problem'] = str(e)
    return r


def draw(got):
    side = {(n % 64, (n // 64) % 64) for n in got}
    for j in range(63, -1, -2):
        line = ''.join('#' if (i, j) in side or (i, j - 1) in side else ' ' for i in range(64))
        if line.strip():
            print(line.rstrip())


def report(results, expected):
    rows = [('Result', lambda r: 'FAILED' if r['problem'] else 'PASSED'),
            ('Photos sent', lambda r: f"{r['photos']} of {VIEWS}"),
            ('Time to send and carve', lambda r: f"{r['send']:.2f} s"),
            ('Time to read the model', lambda r: f"{r['read'] * 1000:.0f} ms"),
            ('Voxels left', lambda r: len(r['got'])),
            ('Voxels expected', lambda r: len(expected)),
            ('Voxels that differ', lambda r: r['diff']),
            ('Real voxels lost', lambda r: r['lost'])]
    print('\n================ RUN REPORT ================')
    print(f"{'':<24}" + ''.join(f"{str(r['mhz']) + ' MHz':>10}" for r in results))
    for name, value in rows:
        cells = []
        for r in results:
            try:
                cells.append(str(value(r)))
            except (KeyError, TypeError):
                cells.append('-')
        print(f'{name:<24}' + ''.join(f'{c:>10}' for c in cells))
    print('--------------------------------------------')
    for r in results:
        print(f"{r['mhz']:>2} MHz: " + (f"PROBLEM: {r['problem']}" if r['problem']
                                       else 'all good, every voxel matches the simulation'))
    print('============================================')


def main():
    print('Preparing the mug and its 18 photos...')
    r = range(-32, 96)
    points = [(i, j, k) for k in r for j in r for i in r
              if in_mug((i + .5) / 32 - 1, (j + .5) / 32 - 1, (k + .5) / 32 - 1)]
    real = {k * 4096 + j * 64 + i for i, j, k in points
            if 0 <= i < 64 and 0 <= j < 64 and 0 <= k < 64}
    expected = set(range(262144))
    packets = []
    for c in COEFFS[:VIEWS]:
        mask = make_mask(c, points)
        packets.append(list(frame_packet(c, mask)))
        expected = carve(c, mask, expected)

    s = open_link()
    results = []
    for mhz in SPEEDS:
        print(f'\nScanning at {mhz} MHz, watch D4...')
        results.append(scan(s, mhz, packets, expected, real))
        print('FAILED' if results[-1]['problem'] else 'PASSED')
        time.sleep(3)                                # time to see D4 before the next scan

    good = [r for r in results if r['got']]
    if good:
        print(f"\nThe model from the {good[-1]['mhz']} MHz scan, seen from the side:")
        draw(good[-1]['got'])
    report(results, expected)


if __name__ == '__main__':
    main()
