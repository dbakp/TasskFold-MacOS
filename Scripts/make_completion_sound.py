"""Generates Taskfold's completion sounds: a soft two-note sine pluck (original, no samples).

    make_completion_sound.py [out.wav]          the 240 ms completion pling (complete.wav)
    make_completion_sound.py --ring [out.wav]   the 380 ms ring-closes cue (complete-ring.wav): the same pluck, two notes a fifth apart
"""
import math, struct, sys, wave

RATE = 44100
def note(freq, start, length, amp, decay=18):
    out = []
    for i in range(int(length * RATE)):
        t = i / RATE
        env = (min(1.0, t / 0.004)) * math.exp(-t * decay)          # 4 ms attack, fast decay
        s = math.sin(2 * math.pi * freq * t) + 0.25 * math.sin(2 * math.pi * freq * 2 * t)  # warm 2nd harmonic
        out.append((start + i, amp * env * s / 1.25))
    return out

args = [a for a in sys.argv[1:] if a != "--ring"]
ring = "--ring" in sys.argv[1:]
if ring:
    # E6 then B6, a perfect fifth up (1318.5 Hz x 1.5), the second note left to ring a little longer. 380 ms in all.
    length = 0.38
    notes = note(1318.5, 0, 0.20, 0.30) + note(1977.75, int(0.09 * RATE), 0.29, 0.26, decay=13)
else:
    length = 0.24
    notes = note(1318.5, 0, 0.16, 0.30) + note(1760.0, int(0.055 * RATE), 0.185, 0.26)   # E6 then A6
buf = [0.0] * int(length * RATE)
for idx, v in notes:
    if idx < len(buf): buf[idx] += v
tail = int(0.02 * RATE)
for i in range(tail): buf[-tail + i] *= 1 - i / tail                 # click-free end
with wave.open(args[0] if args else ("complete-ring.wav" if ring else "complete.wav"), "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE)
    w.writeframes(b"".join(struct.pack("<h", int(max(-1, min(1, s)) * 32767)) for s in buf))
