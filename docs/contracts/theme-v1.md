# Theme Spec — Frozen v1

**Frozen v1** following Wave 1–6 implementation verification. Desktop and Fullscreen share the renderer; `details.<section>` contributions follow the resolved section order.

## 1. Declarative Package (`themes/<id>/theme.toml`)
No XAML, no executable code inside themes. Override precedence:
`Engine defaults → theme.toml → user overrides (edited live in-app) → accessibility/display constraints`.

## 2. Responsive Breakpoints & 2K@144Hz Contract
Logical viewport width breakpoints (per-monitor DPI aware from minute 1):
- `<900`: compact nav, dedicated details view
- `900–1439`: collapsible explorer, adaptive grid, optional details
- `1440–2099`: persistent explorer + grid + details (2560×1440 reference!)
- `≥2100`: expanded grid, bounded reading widths

Fluid sizing via `rem`, viewport fractions, aspect ratios (`3:4`), and `clamp()`. Preserves selection, scroll, and controller focus across resizes/DPI switches. Target frame work: **p99 ≤ 6.9 ms @ 144 Hz** (zero synchronous I/O in layout/render; stop continuous rendering when static).

## 3. Built-in Reference Themes
1. **`customnovax` (Desktop):** Dark blurred backdrop (60px ref blur, 0.70 darken), charcoal and mint palette, Segoe UI Variable (Georgia for names on the details page), rounded 3:4 covers (`169px` ref width), library banners, cover shine, playing glow, no subtitle under covers, configurable StartPage, exact 15-section default details order (`HLTB → Details → Video → Notes → Description → VNDB → SuccessStory → Screenshots → GameActivity → ReviewViewer → News → CheckDlc → GameRelations → SteamScreenshots → Web`; empty slots collapse).
2. **`aniki-remake` (Fullscreen):** Console-first controller navigation, nominal `2×9` horizontal grid adapting to width, Exo 2 + Segoe Fluent Icons, translucent glass panels (`15px` ref radius), Home Hub, game logos, delayed hover microtrailers (single active decoder, cancel on move), navigation/activation/achievement-rarity/event SFX + background OST with independent volume & mute-in-background.

### PlayCaddy styles
`appearance.brand_style` (`play-cristal` by default, `borde-rojo`, `play-incandescente`, `menta`) chooses the logo, the window icon and, only while PlayCaddy's own theme is on, the colours of both built-in themes. `BrandStyle.dress` lays them over `theme.toml` when it is resolved, so they belong to layer 2: user overrides and high contrast still win, and no theme file is written. `menta` changes nothing. With a user's theme only the logo and the icon change.
