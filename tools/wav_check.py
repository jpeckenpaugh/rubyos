# python3 tools/wav_check.py FILE.wav : where the sound is, its loudness and
# main pitch every half second, and silent gaps inside the sound
import sys, struct
import numpy as np
# QEMU leaves the sizes 0 when it is stopped: read the header's format, then all the rest
raw = open(sys.argv[1], 'rb').read()
ch, rate = struct.unpack('<HI', raw[22:28])
body = raw[44:len(raw) - (len(raw) - 44) % (2 * ch)]
data = np.frombuffer(body, dtype='<i2').reshape(-1, ch).astype(float)
print(f"{sys.argv[1]}: {rate} Hz, {ch} ch, {len(data)/rate:.1f} s")
mono = data.mean(axis=1)
print("left/right identical:", bool(np.array_equal(data[:, 0], data[:, -1])))
loud = np.nonzero(np.abs(mono) > 200)[0]
if len(loud) == 0:
    print("silent"); sys.exit(1)
first, last = loud[0], loud[-1]
print(f"sound from {first/rate:.2f} s to {last/rate:.2f} s, peak {np.abs(mono).max():.0f}")
# gaps: runs of 20 ms or more of near-silence between first and last
win = rate // 100
levels = [np.abs(mono[i:i+win]).max() for i in range(first, last, win)]
gaps, run = [], 0
for i, lv in enumerate(levels):
    if lv < 50: run += 1
    else:
        if run >= 2: gaps.append(((first + (i-run)*win)/rate, run*10))
        run = 0
print("silent stretches >= 20 ms inside the sound (start s, ms):", [(round(a,2), b) for a, b in gaps[:30]], "count", len(gaps))
half = rate // 2
for start in range(first, min(last, first + 16*half), half):
    seg = mono[start:start+half]
    spec = np.abs(np.fft.rfft(seg * np.hanning(len(seg))))
    freqs = np.fft.rfftfreq(len(seg), 1/rate)
    top = freqs[np.argsort(spec)[-3:][::-1]]
    print(f"  {start/rate:6.2f} s  rms {np.sqrt((seg**2).mean()):7.0f}  strongest {', '.join(f'{f:.0f}' for f in top)} Hz")
