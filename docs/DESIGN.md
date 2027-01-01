# PlayCaddy UI design system

How the Desktop interface is built, and the rules a change to it has to keep. Read it with the [spotted patterns](SPOTTED-PATTERNS.md) (`SP-xx` below) before touching anything that draws.

The look is calm and editorial: covers and words first, controls second. Few lines, one accent, no permanent outlines, and no heavy toolbars in the manner of Playnite.

## One owner for every primitive

[`ui/renderer/kit.blood`](../ui/renderer/kit.blood) owns type, icons, control heights, focus rings, carets and the small controls. Screens compose them.

- A screen never writes its own control height, control radius, icon line height or caret. If the kit has no fitting primitive, add it there.
- Colours come from `ResolvedTheme.palette` and from `Look`. Use `tone(base, ink, alpha)` for tinted fills: the GPU blends translucent ones in linear light, and they come out too pale.
- Words come from `Words.say("…")`, with the key in `words.blood` and in both catalogs of `ui/locales`. The text in `words.blood` must equal the Spanish one.

## Sizes

| Token | Value | For |
|---|---|---|
| `CONTROL_H_BAR` | 36 | Every control of the top bar and the library bar, search boxes included |
| `CONTROL_H_DIALOG` | 34 | Buttons in drawers, dialogs, panels and onboarding |
| `FOCUS_RING_W` | 2 | Every focus ring |
| `CARET_W` | 1.5 | Every text caret |
| `t.radii.control` | theme | Buttons, fields, rows, tags |
| `t.radii.panel` | theme | Cards, popovers, drawers |

Round shapes (a switch, a radio, a dot) use half their own side. Nothing else has a radius in numbers.

**A control never changes width with its state.** The label of `chrome_button` and `ghost_button` reserves the wider of its regular and bold forms, as `underline_tabs` does, so choosing one never moves its neighbours under a resting pointer (SP-14). Whatever has to know the width of a bar button asks `chrome_button_width`; the menus under `Añadir` and `Sincronizar` are hit-tested with it.

**A control that opens a menu** ends in the kit's `chevron` (`ICON_CHEVRON_DOWN`), not in a `▾` typed into its name: that would be read aloud and shown in the hint.

## Icons and the optical line

An icon and the label beside it share one centre line.

| Face | Metrics | Rule |
|---|---|---|
| `FACE_ICONS` (Segoe Fluent Icons) | 1 em of ascent, no descent | `icon_font(size)`: natural line, never extra leading |
| `FACE_SYMBOL` (Segoe UI Symbol) | normal ascent and descent | Whole points over its natural 1.35 line, so the cup keeps its foot |
| `FACE_USER`, `FACE_STRONG` | normal | `type_font`; one-line labels also use `text_trim: .Cap` |

**Why icons sank.** For a run with an untrimmed `line_height`, `ui_single_line_baseline` (`pkg/ui/ui_clips.h`) shares the extra leading out by the ratio of ascent to line. For ordinary text that is nearly even. The icon font is all ascent, so all of it goes above the glyph, and the icon sinks by half of it: 5 points for a 15 point icon on a 25 point line.

- Draw icons with `icon_mark`. It puts the natural line in a box with two points of air on each side, so snapping the baseline to a pixel does not cut the glyph. The air comes from the box, never from `line_height`.
- Do not put `.Cap` on an icon. It centres the font's capital height, which says nothing about where the glyph is.
- Labels of one line go through `label_style`, which sets `.Cap`. A trimmed run never wraps, so do not use it for reading text.
- Without `.Cap`, a run in a box taller than 2.2 times its size is laid out as wrapped text, from the top. Centre a small text in a row instead of stretching its box.

## Carets

The caret touches the last letter.

- **One line:** `typed_caret_line`. The run and a 1.5 point accent bar stand side by side with no gap. A text that does not fit shows its end, where the caret is, and never wraps.
- **Several lines** (`drawer_area.blood`): the caret and the selection are placed by measuring the line up to them as one shaped run. Adding up the widths of single letters drifts with every letter, because of kerning and rounding. Those widths are only good for breaking lines and for finding the letter under the pointer.
- Never use a `│` character. It has side bearings of its own, and it wraps with the text.

## Focus

Keyboard and controller focus is a ring of `FOCUS_RING_W` in `palette.focus`, on the control itself. A control keeps its shape when it gets focus: the main button stays the main button. Its ring is moved towards the text colour when the theme's focus colour would not be seen on the accent.

Pass focus with `Spot { focus }`. Rows of the table show the ring while the library has the keyboard.

## Top bar

Fifty-six points high, from left to right: brand, search, views, `Añadir`, `Sincronizar`, activity bell. What opens a panel beside the rail is opened from the rail, never from here.

Background work never opens anything and never takes focus. It shows in three places, and **none of them moves the layout**:

1. **The bell** has a dot while something runs, waits or has failed. It is there in the lounge too.
2. **The line along the foot of the bar**, 2.5 points, fills with the progress. Without a known total it is a short still mark. An animated one would draw the window again on every frame.
3. **The status line**, a few words and a percentage, in the band under the window's own buttons. Pressing it opens the drawer. Where the bar has no such band it is left out, since over the library it would cover the controls of that bar.

With nothing going on, only the bell and the usual hairline remain.

`Chrome.activity_strip` carries this. `activity_follow` (`ui/app/drawer.blood`) fills it from the scheduler's totals and one job, and answers whether anything visible changed. Draw again only when it did.

## Rail and left dock

The rail has ten icons. At the top, the lounge, the four scopes of the library, `Explorador` and `Filtros`; at the bottom, `Temas`, `Ajustes` and full screen. All ten fit in a window 560 points high. Keep `rail_actions`, `RAIL_TOP`, `RAIL_EXPLORER` and `RAIL_FILTERS` (`ui/renderer/cinema.blood`) in step.

Only a scope is a place. `rail_lit` lights `Explorador` and `Filtros` while their panel is open, and choosing in either never goes through `select_sidebar` (SP-04). `Filtros` also has a dot while something chosen narrows the library, with the panel open or closed. It is the only mark of state in the rail.

Both panels open in **one dock** between the rail and the library, in the three views and never at the right:

- **One at a time.** The filters take the Explorer's place without changing what he keeps in settings, so a docked Explorer is there again when they close.
- **Beside or over.** The Explorer (280 points) stands beside the library from 1440. The filters (340) do so from 900, and from 1240 in Details, which also shows a list. Below that, the panel lies over the library from the rail's edge, and what it covers is shaded and closes it. The rail is never covered.
- **One width.** `dock_width` decides it, the app keeps it in `PostersView.aside`, and every layout, wheel and menu reads that. In Details only the page gives way; the list of titles keeps its width.
- **Keyboard.** Tab goes rail, open panel, games. Closing a panel gives the focus back to its icon in the rail, or to `Más` when the filters were opened from there.

The panel is a quiet editorial column: one surface (`p.surface`), one hairline at its right edge, a title in `look.value` and a plain `icon_button` to close it. It does not slide in, and it has no boxes inside boxes. The filters keep one more hairline, above the buttons at their foot.

## Invariants

- **Hover only changes paint (SP-11).** Use `hover_bg`, `hover_color`, `hover_border` and `inherit_hover`. Never `v.hover_within`, `hover_opacity` or `pressed_opacity`, and never invalidate without a change.
- **The title bar follows the top bar (SP-01).** Windows drags the window from anything in the top 56 points that `pc_gui_route_f11` (`ui/app/feedback.c`) does not list. When a control moves there, or the bar changes height, change those rects as well. Only the brand, from 56 to 144, drags.
- Linux tests measure boxes, not glyphs. Look at icon alignment, clipping and dragging on Windows.

## Not there yet

- `Evitar ▾` in `hub_picks.blood` still has a typed arrow.
- The full-screen search row (`ui/app/aura.blood`) still uses `│`, and the command palette has its own caret.
- Older screens keep some heights and radii in numbers, and icons drawn with `v.text`. Those icons are centred, but without the air of `icon_mark`. Move them when you touch them.
