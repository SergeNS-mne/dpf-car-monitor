"""Звуки оповещения DPF Monitor: громкие, короткие, хорошо различимые в машине.

Запуск: python3 -I make_sounds.py <папка>   → tone_triple.wav, tone_chime.wav, tone_alarm.wav
Только стандартная библиотека. 44,1 кГц, 16 бит, моно.
"""
import math
import struct
import sys
import wave
from pathlib import Path

RATE = 44100
PEAK = 0.92


def tone(freqs, dur, decay=None, harmonics=(1.0, 0.35, 0.15)):
    """Нота: сумма гармоник, мягкие края (без щелчков), при decay — затухание колокольчика."""
    n = int(RATE * dur)
    out = []
    for i in range(n):
        t = i / RATE
        env = min(1.0, i / (0.006 * RATE), (n - i) / (0.012 * RATE))
        if decay:
            env *= math.exp(-t / decay)
        s = 0.0
        for f in freqs:
            for k, a in enumerate(harmonics, start=1):
                s += a * math.sin(2 * math.pi * f * k * t)
        out.append(env * s)
    return out


def silence(dur):
    return [0.0] * int(RATE * dur)


def save(path, samples):
    m = max(abs(x) for x in samples) or 1.0
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(b"".join(struct.pack("<h", int(PEAK * 32767 * x / m)) for x in samples))


def main():
    out = Path(sys.argv[1] if len(sys.argv) > 1 else ".")
    out.mkdir(parents=True, exist_ok=True)

    # 1. Тройной сигнал: три коротких высоких «бип», пауза, ещё три. ~1,3 с.
    beep = tone([1320], 0.13)
    group = beep + silence(0.07) + beep + silence(0.07) + beep
    save(out / "tone_triple.wav", group + silence(0.25) + group + silence(0.05))

    # 2. Колокольчик: восходящее трезвучие до–ми–соль (6-я октава) с затуханием. ~1,6 с.
    chime = []
    for f in (1047, 1319, 1568):
        chime += tone([f], 0.32, decay=0.35, harmonics=(1.0, 0.5, 0.25, 0.12))
    chime += tone([1568, 2093], 0.6, decay=0.45, harmonics=(1.0, 0.4, 0.15))
    save(out / "tone_chime.wav", chime)

    # 3. Тревога: чередование 880/660 Гц, 6 полутактов по 0,2 с. ~1,3 с.
    alarm = []
    for i in range(6):
        alarm += tone([880 if i % 2 == 0 else 660], 0.2, harmonics=(1.0, 0.45, 0.25, 0.1))
    save(out / "tone_alarm.wav", alarm + silence(0.05))

    for p in sorted(out.glob("tone_*.wav")):
        with wave.open(str(p)) as w:
            print(f"{p.name}: {w.getnframes() / w.getframerate():.2f} с")


if __name__ == "__main__":
    main()
