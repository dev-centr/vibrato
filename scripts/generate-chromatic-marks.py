"""Reproducible generator for Vibrato chromatic-aberration cascading sine-wave marks.

Preserves the exact parametric formula for both:
  - 2-band Cyan/Magenta additive screen blend (`cm` — 3 flattened regions)
  - 3-band RGB Prism additive screen blend (`rgb` — 5 flattened regions)

Generates into `app/assets/icons/chromatic/` WITHOUT touching any live/history icons:
  - `<slug>-canonical-blend.svg`  (minimal 2- or 3-band source using mix-blend-mode: screen)
  - `<slug>-composited.svg`       (flattened non-overlapping regions for universal rendering / .ico / DUI)
  - `<slug>-glyph-composited.svg` (isolated transparent glyph without rounded tile)

Usage:
  python scripts/generate-chromatic-marks.py
  python scripts/generate-chromatic-marks.py --render --out-dir <dir>
"""
from __future__ import annotations

import argparse
import base64
import math
import subprocess
from dataclasses import dataclass
from pathlib import Path
from typing import List, Tuple

REPO_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_SVG_DIR = REPO_ROOT / "app" / "assets" / "icons" / "chromatic"
CURRENT_MARK = REPO_ROOT / "app" / "assets" / "icons" / "vibrato-mark.svg"
DEFAULT_INKSCAPE = r"C:\Program Files\Inkscape\bin\inkscape.com"


@dataclass(frozen=True)
class VariantSpec:
    slug: str
    label: str
    subtitle: str
    periods: float          # total cosine periods across width; theta in [-periods*pi, +periods*pi]
    palette: str            # "cm" or "rgb"
    y0: float = 128.0
    amp: float = 96.0
    x_left: float = 20.0
    x_right: float = 236.0
    env_power: float = 0.0  # 0.0 => uniform E(u)=1; >0 => E(u)=cos(pi*u/2)^env_power
    samples: int = 320
    basis: str = "cos"      # "cos" (trough-centered) or "sin" (zero-crossing start/end)


VARIANTS: Tuple[VariantSpec, ...] = (
    VariantSpec(
        slug="01-v-0p75-cm",
        label="01 · 0.75p V (Cyan/Magenta)",
        subtitle="Preserved · flared serif tips, 2.43x white core",
        periods=0.75,
        palette="cm",
        x_left=22.0,
        x_right=234.0,
        amp=96.0,
        env_power=0.0,
        samples=240,
    ),
    VariantSpec(
        slug="02-v-0p75-rgb-prism",
        label="02 · 0.75p V (RGB Prism)",
        subtitle="Preserved favorite · 3-band optical prism",
        periods=0.75,
        palette="rgb",
        x_left=22.0,
        x_right=234.0,
        amp=96.0,
        env_power=0.0,
        samples=240,
    ),
    VariantSpec(
        slug="05-cursive-v-1p5-rgb",
        label="05 · 1.5p Cursive V (RGB Prism)",
        subtitle="Exact y=0 ends & interior zeros · full arches",
        periods=1.5,
        palette="rgb",
        x_left=16.0,
        x_right=240.0,
        amp=96.0,
        env_power=0.0,
        samples=320,
    ),
    VariantSpec(
        slug="06-cursive-v-1p5-cm",
        label="06 · 1.5p Cursive V (Cyan/Magenta)",
        subtitle="1.5p cursive-V geometry · simpler C/M palette",
        periods=1.5,
        palette="cm",
        x_left=16.0,
        x_right=240.0,
        amp=96.0,
        env_power=0.0,
        samples=320,
    ),
    VariantSpec(
        slug="07-cursive-v-2p5-rgb",
        label="07 · 2.5p Harmonic Cursive V (RGB)",
        subtitle="Uniform 2.5p · exact y=0 outer pinch points",
        periods=2.5,
        palette="rgb",
        x_left=16.0,
        x_right=240.0,
        amp=94.0,
        env_power=0.0,
        samples=400,
    ),
    VariantSpec(
        slug="08-cursive-v-2p5-enveloped-rgb",
        label="08 · 2.5p Enveloped Cursive V (RGB)",
        subtitle="E(u) = cos(pi*u/2)^0.55 · center-weighted V",
        periods=2.5,
        palette="rgb",
        x_left=16.0,
        x_right=240.0,
        amp=100.0,
        env_power=0.55,
        samples=400,
    ),
    VariantSpec(
        slug="09-cursive-v-2p0-enveloped-rgb",
        label="09 · 2.0p Enveloped Cursive V (RGB)",
        subtitle="E(u) = cos(pi*u/2)^0.75 · sweeping even-p V",
        periods=2.0,
        palette="rgb",
        x_left=16.0,
        x_right=240.0,
        amp=100.0,
        env_power=0.75,
        samples=360,
    ),
    VariantSpec(
        slug="10-cursive-v-1p25-rgb",
        label="10 · 1.25p Cursive V (RGB Prism)",
        subtitle="Exact canonical span · E(u)=cos(pi*u/2)^0.25 tips",
        periods=1.25,
        palette="rgb",
        x_left=16.0,
        x_right=240.0,
        amp=100.0,
        env_power=0.25,
        samples=320,
    ),
    VariantSpec(
        slug="11-v-1p0-cos-rgb",
        label="11 · 1.00p V (360° cos · RGB)",
        subtitle="Exact 1 period · [-π, +π] · crest→trough→crest",
        periods=1.0,
        palette="rgb",
        x_left=18.0,
        x_right=238.0,
        amp=96.0,
        env_power=0.0,
        samples=320,
        basis="cos",
    ),
    VariantSpec(
        slug="12-v-1p0-cos-cm",
        label="12 · 1.00p V (360° cos · C/M)",
        subtitle="Exact 1 period · [-π, +π] · Cyan/Magenta",
        periods=1.0,
        palette="cm",
        x_left=18.0,
        x_right=238.0,
        amp=96.0,
        env_power=0.0,
        samples=320,
        basis="cos",
    ),
    VariantSpec(
        slug="13-sine-1p0-rgb",
        label="13 · 1.00p Sine (360° sin · RGB)",
        subtitle="Exact 1 period · [0, 2π] · y=0→crest→y=0→trough→y=0",
        periods=1.0,
        palette="rgb",
        x_left=18.0,
        x_right=238.0,
        amp=96.0,
        env_power=0.0,
        samples=320,
        basis="sin",
    ),
)


def sample_wave(spec: VariantSpec) -> Tuple[List[float], List[float]]:
    """Sample x and enveloped basis value across [x_left, x_right]."""
    xs: List[float] = []
    ss: List[float] = []
    n = spec.samples
    for i in range(n + 1):
        t = i / n
        u = 2.0 * t - 1.0  # [-1, +1]
        x = spec.x_left + (spec.x_right - spec.x_left) * t
        env = 1.0
        if spec.env_power > 0.0:
            env = max(0.0, math.cos(0.5 * math.pi * u)) ** spec.env_power
        if spec.basis == "sin":
            theta = t * 2.0 * math.pi * spec.periods
            val = math.sin(theta)
        else:
            theta = u * math.pi * spec.periods
            val = math.cos(theta)
        xs.append(x)
        ss.append(env * val)
    return xs, ss


def ribbon_path(xs: List[float], s_vals: List[float], y0: float, a_hi: float, a_lo: float) -> str:
    """Closed SVG path filled between y0 + a_hi*s(x) and y0 + a_lo*s(x)."""
    upper = [(x, y0 + a_hi * s) for x, s in zip(xs, s_vals)]
    lower = [(x, y0 + a_lo * s) for x, s in reversed(list(zip(xs, s_vals)))]
    parts = [f"M{upper[0][0]:.3f} {upper[0][1]:.3f}"]
    for x, y in upper[1:]:
        parts.append(f"L{x:.3f} {y:.3f}")
    for x, y in lower:
        parts.append(f"L{x:.3f} {y:.3f}")
    parts.append("Z")
    return " ".join(parts)


def make_tile_svg(title: str, desc: str, body_svg: str, size: int = 256) -> str:
    rx = round(size * 11 / 48, 2)
    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {size} {size}" width="{size}" height="{size}" role="img" aria-label="{title}">
  <title>{title}</title>
  <desc>{desc}</desc>
  <defs>
    <linearGradient id="tile" x1="0" y1="0" x2="{size}" y2="{size}" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#1e293b"/>
      <stop offset="1" stop-color="#0f172a"/>
    </linearGradient>
    <clipPath id="tileClip">
      <rect width="{size}" height="{size}" rx="{rx}" ry="{rx}"/>
    </clipPath>
  </defs>
  <rect width="{size}" height="{size}" rx="{rx}" ry="{rx}" fill="url(#tile)"/>
  <rect x="2" y="2" width="{size-4}" height="{size-4}" rx="{rx-2:.2f}" ry="{rx-2:.2f}" fill="none" stroke="#334155" stroke-width="2" stroke-opacity="0.65"/>
  <g clip-path="url(#tileClip)">
{body_svg}
  </g>
</svg>
"""


def make_glyph_svg(title: str, desc: str, body_svg: str, size: int = 256) -> str:
    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {size} {size}" width="{size}" height="{size}" role="img" aria-label="{title}">
  <title>{title}</title>
  <desc>{desc}</desc>
{body_svg}
</svg>
"""


def build_variant_svgs(spec: VariantSpec) -> Tuple[str, str, str]:
    xs, ss = sample_wave(spec)
    y0, A = spec.y0, spec.amp
    desc_base = (
        f"{spec.label} — periods={spec.periods}, env_power={spec.env_power}, "
        f"palette={spec.palette}, y0={y0}, A={A}"
    )

    if spec.palette == "cm":
        # 2-band additive Cyan/Magenta screen blend -> 3 regions (white core = 2.43x each fringe)
        c_band = ribbon_path(xs, ss, y0, 1.00 * A, 0.52 * A)
        m_band = ribbon_path(xs, ss, y0, 0.86 * A, 0.38 * A)
        blend_body = f"""    <g style="isolation: isolate">
      <path d="{c_band}" fill="#00F0FF" style="mix-blend-mode: screen"/>
      <path d="{m_band}" fill="#FF1AE0" style="mix-blend-mode: screen"/>
    </g>"""

        r_inner = ribbon_path(xs, ss, y0, 0.52 * A, 0.38 * A)
        r_core = ribbon_path(xs, ss, y0, 0.86 * A, 0.52 * A)
        r_outer = ribbon_path(xs, ss, y0, 1.00 * A, 0.86 * A)
        comp_body = f"""    <path d="{r_inner}" fill="#FF2AD4"/>
    <path d="{r_core}" fill="#FFFFFF"/>
    <path d="{r_outer}" fill="#00F0FF"/>"""
    elif spec.palette == "rgb":
        # 3-band additive RGB optical prism -> 5 flattened regions (white core = 0.32A)
        b_band = ribbon_path(xs, ss, y0, 1.00 * A, 0.54 * A)
        g_band = ribbon_path(xs, ss, y0, 0.93 * A, 0.47 * A)
        r_band = ribbon_path(xs, ss, y0, 0.86 * A, 0.40 * A)
        blend_body = f"""    <g style="isolation: isolate">
      <path d="{r_band}" fill="#FF1E2D" style="mix-blend-mode: screen"/>
      <path d="{g_band}" fill="#14FF72" style="mix-blend-mode: screen"/>
      <path d="{b_band}" fill="#1A8CFF" style="mix-blend-mode: screen"/>
    </g>"""

        p_r = ribbon_path(xs, ss, y0, 0.47 * A, 0.40 * A)
        p_y = ribbon_path(xs, ss, y0, 0.54 * A, 0.47 * A)
        p_w = ribbon_path(xs, ss, y0, 0.86 * A, 0.54 * A)
        p_c = ribbon_path(xs, ss, y0, 0.93 * A, 0.86 * A)
        p_b = ribbon_path(xs, ss, y0, 1.00 * A, 0.93 * A)
        comp_body = f"""    <path d="{p_r}" fill="#FF2E3B"/>
    <path d="{p_y}" fill="#FFE45E"/>
    <path d="{p_w}" fill="#FFFFFF"/>
    <path d="{p_c}" fill="#22EEFF"/>
    <path d="{p_b}" fill="#2D7BFF"/>"""
    else:
        raise ValueError(f"Unknown palette: {spec.palette}")

    return (
        make_tile_svg(spec.label, desc_base + " (canonical screen blend)", blend_body),
        make_tile_svg(spec.label, desc_base + " (composited flat)", comp_body),
        make_glyph_svg(spec.label, desc_base + " (isolated glyph)", comp_body),
    )


def render_svg(inkscape: str, svg_path: Path, png_path: Path, w: int, h: int | None = None) -> None:
    subprocess.run(
        [
            inkscape,
            str(svg_path),
            "--export-type=png",
            f"--export-filename={png_path}",
            f"--export-width={w}",
            f"--export-height={h if h is not None else w}",
        ],
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )


def build_contact_sheet(inkscape: str, out_dir: Path, rows: List[Tuple[str, str, dict]]) -> Path:
    def b64(p: Path) -> str:
        return "data:image/png;base64," + base64.b64encode(p.read_bytes()).decode("ascii")

    W = 1520
    ROW_H = 224
    HEADER_H = 92
    H = HEADER_H + len(rows) * ROW_H + 30

    parts = [
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}">',
        f'<rect width="{W}" height="{H}" fill="#0B1120"/>',
        '<text x="36" y="42" fill="#F8FAFC" font-family="Segoe UI, Arial, sans-serif" font-size="24" font-weight="700">Vibrato Chromatic Cursive-V Explorations (v2)</text>',
        '<text x="36" y="66" fill="#94A3B8" font-family="Segoe UI, Arial, sans-serif" font-size="13">Preserved 00/01/02 alongside 1.5p, 2.0p, and 2.5p cursive-V sine-wave ribbons · Rendered with Inkscape CLI</text>',
        '<text x="320" y="86" fill="#64748B" font-family="Segoe UI, Arial, sans-serif" font-size="11" font-weight="600">256px (composited)</text>',
        '<text x="540" y="86" fill="#64748B" font-family="Segoe UI, Arial, sans-serif" font-size="11" font-weight="600">128px</text>',
        '<text x="712" y="86" fill="#64748B" font-family="Segoe UI, Arial, sans-serif" font-size="11" font-weight="600">48px</text>',
        '<text x="812" y="86" fill="#64748B" font-family="Segoe UI, Arial, sans-serif" font-size="11" font-weight="600">32px</text>',
        '<text x="920" y="86" fill="#64748B" font-family="Segoe UI, Arial, sans-serif" font-size="11" font-weight="600">256px (blend src)</text>',
        '<text x="1165" y="86" fill="#64748B" font-family="Segoe UI, Arial, sans-serif" font-size="11" font-weight="600">Light surface preview (128 / 48 / 32)</text>',
    ]

    for i, (label, subtitle, pngs) in enumerate(rows):
        y = HEADER_H + i * ROW_H
        parts.append(
            f'<rect x="24" y="{y + 6}" width="{W - 48}" height="{ROW_H - 12}" rx="12" fill="#111827" stroke="#1E293B" stroke-width="1"/>'
        )
        parts.append(
            f'<text x="44" y="{y + 106}" fill="#E2E8F0" font-family="Segoe UI, Arial, sans-serif" font-size="15" font-weight="600">{label}</text>'
        )
        parts.append(
            f'<text x="44" y="{y + 128}" fill="#64748B" font-family="Segoe UI, Arial, sans-serif" font-size="11">{subtitle}</text>'
        )
        parts.append(f'<image href="{b64(pngs[256])}" x="320" y="{y + 20}" width="184" height="184"/>')
        parts.append(f'<image href="{b64(pngs[128])}" x="532" y="{y + 48}" width="128" height="128"/>')
        parts.append(f'<image href="{b64(pngs[48])}" x="702" y="{y + 88}" width="48" height="48"/>')
        parts.append(f'<image href="{b64(pngs[32])}" x="804" y="{y + 96}" width="32" height="32"/>')
        if "blend_256" in pngs:
            parts.append(f'<image href="{b64(pngs["blend_256"])}" x="920" y="{y + 20}" width="184" height="184"/>')
        else:
            parts.append(f'<rect x="920" y="{y + 20}" width="184" height="184" rx="16" fill="#0F172A" stroke="#1E293B" stroke-dasharray="4 4"/>')
            parts.append(f'<text x="1012" y="{y + 116}" text-anchor="middle" fill="#475569" font-family="Segoe UI, Arial, sans-serif" font-size="12">N/A (baseline)</text>')

        parts.append(f'<rect x="1150" y="{y + 20}" width="318" height="184" rx="12" fill="#F1F5F9"/>')
        parts.append(f'<image href="{b64(pngs[128])}" x="1172" y="{y + 48}" width="128" height="128"/>')
        parts.append(f'<image href="{b64(pngs[48])}" x="1322" y="{y + 88}" width="48" height="48"/>')
        parts.append(f'<image href="{b64(pngs[32])}" x="1392" y="{y + 96}" width="32" height="32"/>')

    parts.append("</svg>")
    cs_svg = out_dir / "contact-sheet-v2-cursive-v.svg"
    cs_png = out_dir / "contact-sheet-v2-cursive-v.png"
    cs_svg.write_text("\n".join(parts), encoding="utf-8", newline="\n")
    render_svg(inkscape, cs_svg, cs_png, W, H)
    return cs_png


def _mini_wave_guide_svg(spec: VariantSpec, gx: float, gy: float, gw: float, gh: float) -> str:
    """Small inline SVG diagram with dashed y=0 midline, wave curve, and zero-crossing dots."""
    mid = gy + gh * 0.5
    amp = gh * 0.36
    n = 80
    pts = []
    zeros = []
    prev_v = None
    prev_x = None
    for i in range(n + 1):
        t = i / n
        u = 2.0 * t - 1.0
        x = gx + gw * t
        env = max(0.0, math.cos(0.5 * math.pi * u)) ** spec.env_power if spec.env_power > 0.0 else 1.0
        if spec.basis == "sin":
            v = env * math.sin(t * 2.0 * math.pi * spec.periods)
        else:
            v = env * math.cos(u * math.pi * spec.periods)
        y = mid + amp * v
        pts.append(f"{x:.1f},{y:.1f}")
        if abs(v) < 0.025 and (not zeros or x - zeros[-1] > 8.0):
            zeros.append(x)
        elif prev_v is not None and prev_v * v < 0.0:
            zx = prev_x + (x - prev_x) * (abs(prev_v) / (abs(prev_v) + abs(v)))
            if not zeros or zx - zeros[-1] > 8.0:
                zeros.append(zx)
        prev_v = v
        prev_x = x
    out = [
        f'<rect x="{gx:.1f}" y="{gy:.1f}" width="{gw:.1f}" height="{gh:.1f}" rx="6" fill="#0B1120" stroke="#1E293B"/>',
        f'<line x1="{gx + 4:.1f}" y1="{mid:.1f}" x2="{gx + gw - 4:.1f}" y2="{mid:.1f}" stroke="#475569" stroke-width="1" stroke-dasharray="3 3"/>',
        f'<polyline fill="none" stroke="#38BDF8" stroke-width="1.8" stroke-linejoin="round" points="{" ".join(pts)}"/>',
    ]
    for zx in zeros:
        out.append(f'<circle cx="{zx:.1f}" cy="{mid:.1f}" r="2.6" fill="#FDE047" stroke="#0B1120" stroke-width="0.8"/>')
    return "\n".join(out)


def build_period_ladder(inkscape: str, out_dir: Path) -> Path:
    """Compare 0.75p, exact 1.00p (cos & sin), 1.25p, and 1.50p with inline zero-crossing guides."""
    def b64(p: Path) -> str:
        return "data:image/png;base64," + base64.b64encode(p.read_bytes()).decode("ascii")

    by_slug = {v.slug: v for v in VARIANTS}
    ladder = [
        ("02-v-0p75-rgb-prism", "02 · 0.75p cos (270°)", "θ ∈ [−3π/4, +3π/4] · smaller than 1 full period"),
        ("11-v-1p0-cos-rgb", "11 · 1.00p cos (360° · RGB)", "θ ∈ [−π, +π] · EXACT 1 period · crest→trough→crest"),
        ("12-v-1p0-cos-cm", "12 · 1.00p cos (360° · C/M)", "θ ∈ [−π, +π] · EXACT 1 period · Cyan/Magenta"),
        ("13-sine-1p0-rgb", "13 · 1.00p sin (360° · RGB)", "θ ∈ [0, 2π] · EXACT 1 period · classic S-sine"),
        ("10-cursive-v-1p25-rgb", "10 · 1.25p cos (450° · RGB)", "θ ∈ [−5π/4, +5π/4] · canonical Vibrato span"),
        ("05-cursive-v-1p5-rgb", "05 · 1.50p cos (540° · RGB)", "θ ∈ [−3π/2, +3π/2] · 3 half-periods · y=0 ends"),
    ]

    W = 1480
    ROW_H = 216
    HEADER_H = 92
    H = HEADER_H + len(ladder) * ROW_H + 30
    parts = [
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}">',
        f'<rect width="{W}" height="{H}" fill="#0B1120"/>',
        '<text x="36" y="42" fill="#F8FAFC" font-family="Segoe UI, Arial, sans-serif" font-size="24" font-weight="700">Vibrato Period Ladder · What Exact 1.00 Period (360°) Looks Like</text>',
        '<text x="36" y="66" fill="#94A3B8" font-family="Segoe UI, Arial, sans-serif" font-size="13">Blue curve = basis function · Dashed line = y=0 midline · Yellow dots = exact pinch points (s(θ)=0) · Rendered with Inkscape CLI</text>',
        '<text x="360" y="86" fill="#64748B" font-family="Segoe UI, Arial, sans-serif" font-size="11" font-weight="600">256px (composited)</text>',
        '<text x="580" y="86" fill="#64748B" font-family="Segoe UI, Arial, sans-serif" font-size="11" font-weight="600">128px</text>',
        '<text x="745" y="86" fill="#64748B" font-family="Segoe UI, Arial, sans-serif" font-size="11" font-weight="600">48px</text>',
        '<text x="840" y="86" fill="#64748B" font-family="Segoe UI, Arial, sans-serif" font-size="11" font-weight="600">32px</text>',
        '<text x="955" y="86" fill="#64748B" font-family="Segoe UI, Arial, sans-serif" font-size="11" font-weight="600">256px (blend src)</text>',
        '<text x="1195" y="86" fill="#64748B" font-family="Segoe UI, Arial, sans-serif" font-size="11" font-weight="600">Light surface (128 / 48 / 32)</text>',
    ]

    for i, (slug, title, subtitle) in enumerate(ladder):
        spec = by_slug[slug]
        y = HEADER_H + i * ROW_H
        is_one = slug in ("11-v-1p0-cos-rgb", "12-v-1p0-cos-cm", "13-sine-1p0-rgb")
        stroke = "#38BDF8" if is_one else "#1E293B"
        sw = "1.5" if is_one else "1"
        parts.append(f'<rect x="24" y="{y + 6}" width="{W - 48}" height="{ROW_H - 12}" rx="12" fill="#111827" stroke="{stroke}" stroke-width="{sw}"/>')
        parts.append(f'<text x="44" y="{y + 48}" fill="{"#7DD3FC" if is_one else "#E2E8F0"}" font-family="Segoe UI, Arial, sans-serif" font-size="15" font-weight="600">{title}</text>')
        parts.append(f'<text x="44" y="{y + 70}" fill="#94A3B8" font-family="Segoe UI, Arial, sans-serif" font-size="11">{subtitle}</text>')
        parts.append(_mini_wave_guide_svg(spec, 44, y + 88, 280, 96))

        parts.append(f'<image href="{b64(out_dir / f"{slug}-comp-256.png")}" x="360" y="{y + 18}" width="180" height="180"/>')
        parts.append(f'<image href="{b64(out_dir / f"{slug}-comp-128.png")}" x="570" y="{y + 44}" width="128" height="128"/>')
        parts.append(f'<image href="{b64(out_dir / f"{slug}-comp-48.png")}" x="735" y="{y + 84}" width="48" height="48"/>')
        parts.append(f'<image href="{b64(out_dir / f"{slug}-comp-32.png")}" x="832" y="{y + 92}" width="32" height="32"/>')
        parts.append(f'<image href="{b64(out_dir / f"{slug}-blend-256.png")}" x="948" y="{y + 18}" width="180" height="180"/>')

        parts.append(f'<rect x="1175" y="{y + 18}" width="256" height="180" rx="12" fill="#F1F5F9"/>')
        parts.append(f'<image href="{b64(out_dir / f"{slug}-comp-128.png")}" x="1192" y="{y + 44}" width="128" height="128"/>')
        parts.append(f'<image href="{b64(out_dir / f"{slug}-comp-48.png")}" x="1332" y="{y + 84}" width="48" height="48"/>')
        parts.append(f'<image href="{b64(out_dir / f"{slug}-comp-32.png")}" x="1388" y="{y + 92}" width="32" height="32"/>')

    parts.append("</svg>")
    out_svg = out_dir / "contact-sheet-v3-period-ladder.svg"
    out_png = out_dir / "contact-sheet-v3-period-ladder.png"
    out_svg.write_text("\n".join(parts), encoding="utf-8", newline="\n")
    render_svg(inkscape, out_svg, out_png, W, H)
    return out_png


def main() -> None:
    ap = argparse.ArgumentParser(description="Generate Vibrato chromatic sine-wave SVG marks.")
    ap.add_argument("--svg-dir", type=Path, default=DEFAULT_SVG_DIR, help="Directory for generated SVGs")
    ap.add_argument("--render", action="store_true", help="Render PNGs and contact sheet via Inkscape")
    ap.add_argument("--ladder", action="store_true", help="Also build contact-sheet-v3-period-ladder.png")
    ap.add_argument("--out-dir", type=Path, default=None, help="Directory for rendered PNGs/contact sheet")
    ap.add_argument("--inkscape", default=DEFAULT_INKSCAPE, help="Path to inkscape.com")
    ap.add_argument("--skip-existing", action="store_true", help="Skip rendering PNGs that already exist")
    args = ap.parse_args()

    args.svg_dir.mkdir(parents=True, exist_ok=True)
    rendered_rows: List[Tuple[str, str, dict]] = []

    if args.render:
        out_dir = args.out_dir or (args.svg_dir / "renders")
        out_dir.mkdir(parents=True, exist_ok=True)
        cur_pngs = {}
        for px in (256, 128, 48, 32):
            p = out_dir / f"00-current-canonical-{px}.png"
            if not (args.skip_existing and p.exists()):
                render_svg(args.inkscape, CURRENT_MARK, p, px)
            cur_pngs[px] = p
        rendered_rows.append(("00 · Current Canonical (1.25p)", "Existing single-stroke baseline", cur_pngs))

    for spec in VARIANTS:
        blend_svg, comp_svg, glyph_svg = build_variant_svgs(spec)
        f_blend = args.svg_dir / f"{spec.slug}-canonical-blend.svg"
        f_comp = args.svg_dir / f"{spec.slug}-composited.svg"
        f_glyph = args.svg_dir / f"{spec.slug}-glyph-composited.svg"
        f_blend.write_text(blend_svg, encoding="utf-8", newline="\n")
        f_comp.write_text(comp_svg, encoding="utf-8", newline="\n")
        f_glyph.write_text(glyph_svg, encoding="utf-8", newline="\n")
        print(f"Wrote SVGs for {spec.slug}")

        if args.render:
            out_dir = args.out_dir or (args.svg_dir / "renders")
            row_pngs = {}
            for px in (256, 128, 48, 32):
                pb = out_dir / f"{spec.slug}-blend-{px}.png"
                pc = out_dir / f"{spec.slug}-comp-{px}.png"
                if not (args.skip_existing and pb.exists()):
                    render_svg(args.inkscape, f_blend, pb, px)
                if not (args.skip_existing and pc.exists()):
                    render_svg(args.inkscape, f_comp, pc, px)
                row_pngs[px] = pc
                row_pngs[f"blend_{px}"] = pb
            rendered_rows.append((spec.label, spec.subtitle, row_pngs))
            print(f"Rendered PNGs for {spec.slug}")

    if args.render:
        out_dir = args.out_dir or (args.svg_dir / "renders")
        cs_png = build_contact_sheet(args.inkscape, out_dir, rendered_rows)
        print(f"Contact sheet: {cs_png}")
        if args.ladder:
            ladder_png = build_period_ladder(args.inkscape, out_dir)
            print(f"Period ladder: {ladder_png}")


if __name__ == "__main__":
    main()
