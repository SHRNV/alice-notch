#!/usr/bin/env python3
"""Склеивает кадры render-docs.sh в GIF: make-demo.py <папка с кадрами> <demo.gif>.

Имя кадра — время съёмки в миллисекундах, поэтому скорость ролика совпадает с настоящей.
"""
import sys
from pathlib import Path

from PIL import Image

WIDTH = 800


def main() -> None:
    files = sorted(Path(sys.argv[1]).glob("*.png"))
    if len(files) < 2:
        sys.exit("Нет кадров для ролика")
    stamps = [int(f.stem) for f in files]
    images = []
    for f in files:
        image = Image.open(f).convert("RGB")
        images.append(image.resize((WIDTH, round(image.height * WIDTH / image.width)), Image.LANCZOS))

    # Общая палитра по нескольким кадрам: цвета не мерцают, а неизменные участки хорошо сжимаются
    picks = images[:: max(1, len(images) // 12)]
    # Радуга цветового круга занимает мало места в кадре, и без подсказки палитра её теряет
    swatch = Image.new("HSV", (WIDTH, 256))
    swatch.putdata([(x * 24 // WIDTH * 255 // 24, 150 + y // 128 * 90, 245) for y in range(256) for x in range(WIDTH)])
    swatch = swatch.convert("RGB")
    sheet = Image.new("RGB", (WIDTH, picks[0].height * len(picks) + swatch.height))
    sheet.paste(swatch, (0, sheet.height - swatch.height))
    for i, image in enumerate(picks):
        sheet.paste(image, (0, i * image.height))
    palette = sheet.quantize(colors=255, method=Image.Quantize.MAXCOVERAGE, kmeans=2)
    frames = [image.quantize(palette=palette, dither=Image.Dither.NONE) for image in images]

    durations = [max(20, b - a) for a, b in zip(stamps, stamps[1:])] + [1200]
    out = Path(sys.argv[2])
    frames[0].save(out, save_all=True, append_images=frames[1:], duration=durations, loop=0, optimize=False)
    print(f"  {out}: {len(frames)} кадров, {sum(durations) / 1000:.1f} с, {out.stat().st_size / 1e6:.1f} МБ")


if __name__ == "__main__":
    main()
