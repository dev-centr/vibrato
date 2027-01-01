# Vibrato Chromatic-Aberration Sine-Wave Formula

Preserved parametric specification for Vibrato's cascading-amplitude chromatic sine-wave logo family. Existing live and history icons (`../vibrato-mark.svg`, `../vibrato.ico`, `../history/*`) are left untouched.

Generator: [`scripts/generate-chromatic-marks.py`](../../../../scripts/generate-chromatic-marks.py)

## Core Parametric Ribbon Formula

Normalize horizontal position $u \in [-1, 1]$ across $[x_{\text{left}}, x_{\text{right}}]$:

$$x(u) = x_{\text{left}} + \frac{u + 1}{2}\,(x_{\text{right}} - x_{\text{left}})$$

$$\theta(u) = u \cdot \pi \cdot P$$

$$E(u) = \begin{cases} 1 & p = 0 \text{ (uniform)} \\ \max\bigl(0,\ \cos(\tfrac{\pi}{2} u)\bigr)^{p} & p > 0 \text{ (center-weighted envelope)} \end{cases}$$

$$s(u) = \begin{cases} E(u)\,\cos(u \cdot \pi \cdot P) & \text{basis} = \text{cos (trough-centered)} \\ E(u)\,\sin\bigl((u + 1) \cdot \pi \cdot P\bigr) & \text{basis} = \text{sin (zero-crossing start/end)} \end{cases}$$

A filled ribbon spanning normalized amplitude interval $[k_{\text{lo}}, k_{\text{hi}}]$ is the closed region bounded by:

$$y_{\text{hi}}(u) = y_0 + k_{\text{hi}} A \cdot s(u), \qquad y_{\text{lo}}(u) = y_0 + k_{\text{lo}} A \cdot s(u)$$

Every zero-crossing of $s(u)$ — interior nodes $\theta = \pm\frac{\pi}{2}, \pm\frac{3\pi}{2}, \dots$ and outer endpoints whenever $P \in \{0.5, 1.5, 2.5, \dots\}$ or $p > 0$ — collapses $y_{\text{hi}}(u) = y_{\text{lo}}(u) = y_0$ so all overlapping chromatic bands converge to exact pinch points.

Default canvas (`viewBox="0 0 256 256"`): `y0 = 128.0`, tile `rx = 58.67` (`11/48 × 256`), tile gradient `#1e293b → #0f172a`, subtle rim `#334155` @ 65% opacity.

## Palette & Band Intervals

### 1. Cyan / Magenta (`cm` — `01` family, 2 source layers → 3 regions)

Inside `<g style="isolation: isolate">` with `mix-blend-mode: screen`:

| Source band | Interval `[k_lo, k_hi]` | Width | Color |
| --- | --- | --- | --- |
| Outer band | `[0.52, 1.00]` | `0.48` | `#00F0FF` |
| Inner band | `[0.38, 0.86]` | `0.48` | `#FF1AE0` |

Flattened non-overlapping regions (`*-composited.svg`, zero blend-mode dependency):

| Region | Interval | Width | Color |
| --- | --- | --- | --- |
| Inner fringe | `[0.38, 0.52]` | `0.14` | `#FF2AD4` |
| **White core** | **`[0.52, 0.86]`** | **`0.34` (2.43× fringe)** | **`#FFFFFF`** |
| Outer fringe | `[0.86, 1.00]` | `0.14` | `#00F0FF` |

### 2. RGB Prism (`rgb` — `02` family, 3 source layers → 5 regions)

Inside `<g style="isolation: isolate">` with `mix-blend-mode: screen`:

| Source band | Interval `[k_lo, k_hi]` | Width | Color |
| --- | --- | --- | --- |
| Red (inner) | `[0.40, 0.86]` | `0.46` | `#FF1E2D` |
| Green (mid) | `[0.47, 0.93]` | `0.46` | `#14FF72` |
| Blue (outer) | `[0.54, 1.00]` | `0.46` | `#1A8CFF` |

Flattened non-overlapping regions (`*-composited.svg`, zero blend-mode dependency):

| Region | Interval | Width | Color |
| --- | --- | --- | --- |
| Red fringe | `[0.40, 0.47]` | `0.07` | `#FF2E3B` |
| Yellow fringe | `[0.47, 0.54]` | `0.07` | `#FFE45E` |
| **White core** | **`[0.54, 0.86]`** | **`0.32` (2.29× combined edge)** | **`#FFFFFF`** |
| Cyan fringe | `[0.86, 0.93]` | `0.07` | `#22EEFF` |
| Blue fringe | `[0.93, 1.00]` | `0.07` | `#2D7BFF` |

## Preserved & Explored Variants

| Slug | Periods $P$ | Envelope $p$ | Palette | Role |
| --- | --- | --- | --- | --- |
| `01-v-0p75-cm` | `0.75` | `0` | `cm` | Preserved simple/brandable option |
| `02-v-0p75-rgb-prism` | `0.75` | `0` | `rgb` | Preserved favorite |
| `05-cursive-v-1p5-rgb` | `1.5` | `0` | `rgb` | Full left/right cursive-V arches, exact `y=0` endpoints & interior zeros |
| `06-cursive-v-1p5-cm` | `1.5` | `0` | `cm` | Same `1.5p` cursive-V geometry in 2-band Cyan/Magenta |
| `07-cursive-v-2p5-rgb` | `2.5` | `0` | `rgb` | Uniform 2.5p harmonic wave with exact `y=0` outer pinch points |
| `08-cursive-v-2p5-enveloped-rgb` | `2.5` | `0.55` | `rgb` | Center-weighted 2.5p cursive V tapering cleanly to `y=0` tips |
| `09-cursive-v-2p0-enveloped-rgb` | `2.0` | `0.75` | `rgb` | Even-period 2.0p wave pinched to `y=0` via cosine-bell envelope |
| `10-cursive-v-1p25-rgb` | `1.25` | `0.25` | `rgb` | Preserved alternative (`10-cursive-v-1p25-rgb.ico`) — exact canonical `00` span, tapered `y=0` tips |
| **`11-v-1p0-cos-rgb`** | **`1.00` (`cos`)** | **`0`** | **`rgb`** | **LIVE default (`../vibrato-mark.svg` tiled grid mark; `../vibrato.ico` from tile-less `../vibrato-glyph.svg`) — exact 1 period (`360°`, `[-π, +π]`)** |
| `12-v-1p0-cos-cm` | `1.00` (`cos`) | `0` | `cm` | Same exact `1.00p` trough-centered cosine in 2-band Cyan/Magenta |
| `13-sine-1p0-rgb` | `1.00` (`sin`) | `0` | `rgb` | Exact 1 period (`360°`, `[0, 2π]`): classic S-sine starting, crossing, and ending at `y=0` |

## Inkscape Press-Out

Regenerate SVGs and press out PNGs + contact sheet:

```powershell
python scripts/generate-chromatic-marks.py --render --out-dir <output-dir>
```

Single flat PNG export from a canonical blend SVG (verified RMSE `0.014`–`0.021` vs flattened paths):

```powershell
inkscape <slug>-canonical-blend.svg --export-type=png --export-width=256 --export-height=256 --export-filename=<slug>-256.png
```

Use `*-composited.svg` for `.ico` generation, cross-renderer web assets, and native D `IconGlyph` ports where blend modes aren't guaranteed.

## Lottie Animation Blueprint (`dui.lottie`)

`dui.lottie` supports animated filled Bézier paths (`sh` + `fl`) with cubic easing keyframes (without needing blend-mode compositing). Export the **flattened** non-overlapping ribbons (3 shapes for `cm`, 5 shapes for `rgb`) with matching vertex counts on every keyframe and keep all $s(u) = 0$ pinch nodes pinned stationary:

1. **Area-under-curve breathing (contract / expand):**
   - Fix `k_hi = 1.00`, oscillate `k_lo(t)` smoothly between `0.38` (lush expanded ribbon) and `0.82` (taut vibrating filament) with cubic easing (`ox=0.42, oy=0, ix=0.58, iy=1`).
   - All pinch points remain rock-solid while the negative space under the curve expands and contracts.
2. **Chromatic dispersion bloom (hover / loading / wake):**
   - Parameterize channel offset $\delta(t) \in [0, 0.07]$:
     - `Red`: `[k_lo, k_hi - 2δ]`
     - `Yellow`: `[k_lo + δ, k_lo + 2δ]`
     - `White core`: `[k_lo + 2δ, k_hi - 2δ]`
     - `Cyan`: `[k_hi - 2δ, k_hi - δ]`
     - `Blue`: `[k_hi - δ, k_hi]`
   - At $\delta = 0$ it collapses into a crisp pure-white Vibrato wave; blooming to $\delta = 0.07$ reveals the full optical RGB prism.
3. **Standing-wave pluck (activation pulse):**
   - Modulate amplitude $A(t) = A_0 \cdot \bigl(1 + 0.14\,e^{-4t}\sin(6\pi t)\bigr)$ or envelope exponent $p(t)$ over ~`900ms` so the mark rings like a plucked string and settles back into its canonical resting silhouette.
