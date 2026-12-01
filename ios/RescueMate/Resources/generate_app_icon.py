#!/usr/bin/env python3
"""Generate the 1024x1024 RescueMate Eclipse app icon (dark disc, pink corona, no text).

Ports the same ellipse SDF, 4-octave FBM plasma corona, ember rim, inset glow,
and filmic shoulder used by `Eclipse.metal`. Produces an opaque sRGB PNG for
`Assets.xcassets/AppIcon.appiconset/AppIcon.png`.
"""

from pathlib import Path
import numpy as np
from PIL import Image

SIZE = 1024
PINK = np.array([1.0, 0.0, 92.0 / 255.0], dtype=np.float32)
EMBER = np.array([1.0, 158.0 / 255.0, 199.0 / 255.0], dtype=np.float32)
WHITE_HOT = np.array([1.0, 0.93, 0.96], dtype=np.float32)
VIOLET = np.array([82.0 / 255.0, 5.0 / 255.0, 107.0 / 255.0], dtype=np.float32)


def hash2d(px: np.ndarray, py: np.ndarray) -> np.ndarray:
    x = np.mod(px * 123.34, 1.0)
    y = np.mod(py * 456.21, 1.0)
    dot = x * (x + 45.32) + y * (y + 45.32)
    x = x + dot
    y = y + dot
    return np.mod(x * y, 1.0)


def value_noise(px: np.ndarray, py: np.ndarray) -> np.ndarray:
    ix = np.floor(px)
    iy = np.floor(py)
    fx = px - ix
    fy = py - iy
    ux = fx * fx * (3.0 - 2.0 * fx)
    uy = fy * fy * (3.0 - 2.0 * fy)

    a = hash2d(ix, iy)
    b = hash2d(ix + 1.0, iy)
    c = hash2d(ix, iy + 1.0)
    d = hash2d(ix + 1.0, iy + 1.0)

    ab = a + (b - a) * ux
    cd = c + (d - c) * ux
    return ab + (cd - ab) * uy


def fbm(px: np.ndarray, py: np.ndarray, octaves: int = 4) -> np.ndarray:
    val = np.zeros_like(px, dtype=np.float32)
    amp = np.float32(0.5)
    x = px.astype(np.float32, copy=True)
    y = py.astype(np.float32, copy=True)
    for _ in range(octaves):
        val += amp * value_noise(x, y)
        nx = (0.8 * x - 0.6 * y) * 2.03 + 11.7
        ny = (0.6 * x + 0.8 * y) * 2.03 + 11.7
        x, y = nx, ny
        amp *= np.float32(0.5)
    return val


def smoothstep(edge0: float, edge1: float, x: np.ndarray) -> np.ndarray:
    t = np.clip((x - edge0) / (edge1 - edge0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def render_icon() -> Image.Image:
    coords = np.linspace(0.0, SIZE - 1.0, SIZE, dtype=np.float32)
    gx, gy = np.meshgrid(coords, coords)

    center = np.float32(SIZE * 0.5)
    radius = np.float32(SIZE * 0.255)

    px = gx - center
    py = gy - center
    dist = np.sqrt(px * px + py * py + 1e-6)
    d = dist - radius

    qx = px / radius
    qy = py / radius
    dir_x = px / dist
    dir_y = py / dist

    inside = smoothstep(2.5, -2.5, d)
    outside_mask = 1.0 - inside
    outside = np.maximum(d, 0.0)

    # Smooth radial outer vignette so the corona fades organically to pure #000000 before icon edges.
    radial_norm = dist / (SIZE * 0.5)
    edge_fade = 1.0 - smoothstep(0.70, 0.98, radial_norm)

    # Subtle violet nebula whisper in deep space.
    neb_x = gx * 0.0024 + 4.1
    neb_y = gy * 0.0024 + 2.3
    neb = fbm(neb_x + fbm(neb_x * 1.7, neb_y * 1.7, octaves=3), neb_y, octaves=3)
    neb_pow = np.power(np.clip(neb, 0.0, 1.0), 3.6) * 0.14 * outside_mask * edge_fade

    # Plasma corona texture anchored to the same radial flow as Eclipse.metal.
    t = np.float32(1.45)
    sx = qx * 1.75 - dir_x * t
    sy = qy * 1.75 - dir_y * t
    n1 = fbm(sx * 1.9 + 3.1, sy * 1.9 + 1.7, octaves=5)
    n2 = fbm(sx * 4.2 - 0.7, sy * 4.2 + 0.4, octaves=4)

    # Corona width calibrated for 1024px so the halo reads crisply from 29pt to 1024px.
    scale_w = np.float32(SIZE * 0.072)
    w = scale_w * (0.55 + n1 * 1.05)

    # Upper-right celestial light lean for realistic astronomical depth.
    lean_angle = np.float32(-0.78)
    lean = 0.5 + 0.5 * (dir_x * np.cos(lean_angle) + dir_y * np.sin(lean_angle))
    bright = 0.90 + 0.34 * lean

    halo = np.exp(-outside / w) * (0.48 + 0.62 * n2) * outside_mask * edge_fade
    halo2 = np.exp(-outside / (w * 2.1)) * 0.18 * outside_mask * edge_fade
    rim = np.exp(-np.abs(d) / (SIZE * 0.0046))
    rim_core = np.exp(-np.abs(d) / (SIZE * 0.0018))
    rim_glow = np.exp(-np.abs(d) / (SIZE * 0.020)) * 0.88
    inset = np.exp(np.minimum(d, 0.0) / (SIZE * 0.042)) * inside * 0.48

    col = np.zeros((SIZE, SIZE, 3), dtype=np.float32)

    # Nebula
    neb_color = (1.0 - neb[..., None]) * VIOLET + neb[..., None] * PINK
    col += neb_color * neb_pow[..., None]

    # Corona layers
    corona = (
        PINK * (halo + halo2 + rim_glow + inset)[..., None]
        + EMBER * (rim * 1.15)[..., None]
        + WHITE_HOT * (rim_core * 0.65 * (0.75 + 0.5 * lean))[..., None]
    ) * bright[..., None]

    col += corona

    # Filmic shoulder matching Eclipse.metal.
    col = col / (1.0 + col * 0.18)
    col = np.clip(col, 0.0, 1.0)

    # sRGB encoding is already perceptual in shader space; quantize cleanly.
    rgb = np.round(col * 255.0).astype(np.uint8)
    return Image.fromarray(rgb)


def main() -> None:
    resources_dir = Path(__file__).resolve().parent
    out_path = resources_dir / "Assets.xcassets" / "AppIcon.appiconset" / "AppIcon.png"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    image = render_icon()
    image.save(out_path, format="PNG", optimize=True)
    print(f"Wrote {out_path} ({image.size[0]}x{image.size[1]}, mode={image.mode})")


if __name__ == "__main__":
    main()
