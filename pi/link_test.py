"""Checks the SPI wiring: 20 photo-sized packets of random data at each speed.
Every reply byte must be the status byte; one disturbance on the wires breaks a packet."""
import mmap, os
import spidev

f = os.open('/dev/gpiomem0', os.O_RDWR | os.O_SYNC)
pads = memoryview(mmap.mmap(f, 0x30000)).cast('I')
for gpio in (8, 10, 11):                 # CS, MOSI, SCLK: 2 mA drive, slow edges
    i = (0x20004 + 4 * gpio) // 4
    pads[i] = pads[i] & ~0x31

s = spidev.SpiDev()
s.open(0, 0)
s.mode = 0
for mhz in (1, 2, 4, 5, 8, 10):
    s.max_speed_hz = mhz * 1000000
    first = s.xfer2([0x10, 0])[1]
    bad = 0
    for _ in range(20):
        r = s.xfer3([0x10] + list(os.urandom(49175)))
        bad += any((x | 2) != 0xa3 for x in r[1:])
    print(mhz, 'MHz  status', hex(first), ' bad packets', bad, 'of 20')
