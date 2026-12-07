#!/usr/bin/env python3
"""Compares the browser's picture of the icons with the app's.

The ink of every icon has to be in the same place, with the same shape:
the app draws the paths of the web, so its picture and the browser's have to
be the same drawing. The antialiasing is not compared (it is not the same
code), only where the ink is.
"""

import sys

from PIL import Image


def ink(box, side):
    """The mask of the ink of a square: where the drawing is."""
    gray = box.convert("L")
    data = gray.load()
    mask = []
    for y in range(side):
        for x in range(side):
            mask.append(data[x, y] < 128)
    return mask


def bounds(mask, side):
    """The box the ink fills."""
    min_x = min_y = side
    max_x = max_y = -1
    for y in range(side):
        for x in range(side):
            if mask[y * side + x]:
                min_x = min(min_x, x)
                min_y = min(min_y, y)
                max_x = max(max_x, x)
                max_y = max(max_y, y)
    if max_x < 0:
        return None
    return (min_x, min_y, max_x, max_y)


def main():
    if len(sys.argv) < 6:
        print("usage: compare.py <browser.png> <app.png> <names.txt> <cell> <cols>")
        return 2
    browser = Image.open(sys.argv[1])
    app = Image.open(sys.argv[2])
    names = [n for n in open(sys.argv[3]).read().split("\n") if n]
    cell = int(sys.argv[4])
    cols = int(sys.argv[5])

    if browser.size != app.size:
        print(f"the pictures are not the same size: {browser.size} and {app.size}")
        return 1

    worst = []
    failures = 0
    for index, name in enumerate(names):
        col = index % cols
        row = index // cols
        box = (col * cell, row * cell, col * cell + cell, row * cell + cell)
        a = ink(browser.crop(box), cell)
        b = ink(app.crop(box), cell)
        both = sum(1 for i in range(cell * cell) if a[i] and b[i])
        either = sum(1 for i in range(cell * cell) if a[i] or b[i])
        score = 1.0 if either == 0 else both / either
        ba = bounds(a, cell)
        bb = bounds(b, cell)
        delta = 0
        if ba is not None and bb is not None:
            delta = max(abs(ba[0] - bb[0]), abs(ba[1] - bb[1]),
                        abs(ba[2] - bb[2]), abs(ba[3] - bb[3]))
        elif ba is not None or bb is not None:
            delta = 999
        worst.append((score, name, delta))
        if score < 0.9 or delta > 2:
            failures += 1
            print(f"{name}: ink {score:.3f}, box off by {delta}")

    worst.sort()
    print("worst: " + ", ".join(f"{n} {s:.3f}" for s, n, _ in worst[:5]))
    if failures == 0:
        print(f"fa-parity: {len(names)} icons, the same drawing")
        return 0
    print(f"fa-parity: {failures} icons differ")
    return 1


if __name__ == "__main__":
    sys.exit(main())
