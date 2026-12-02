// A controller's buttons drawn as icons, not named (the owner, 2026-12-02: "anywhere you reference controller
// controls, can you use icons of the buttons instead of text?"). An Xbox pad's layout, as the game's xinput maps are.
// glyph('a') or glyphs('rb+y') give inline SVG for v-html; colours are the palette's tokens, so they theme with it.
// (One copy here for the menu, one in modules/apps/earthRally for the HUD and the cards: tests/test_ui_tokens.py
// keeps them the same.)
const BOX = 'viewBox="0 0 24 24" width="1.5em" height="1.5em" style="vertical-align:-0.4em;flex:none"'
const DISC = '<circle cx="12" cy="12" r="11" style="fill:var(--er-panel-2);stroke:var(--er-faint);stroke-width:1.2"/>'
const INK = 'fill:var(--er-ink)'
const face = (letter, colour) => `${DISC}<text x="12" y="16.6" text-anchor="middle" ` +
  `style="fill:var(${colour});font:800 13px 'Noto Sans',sans-serif">${letter}</text>`
const SHAPES = {
  a: face('A', '--er-faster'),
  b: face('B', '--er-slower'),
  x: face('X', '--er-tarmac'),
  y: face('Y', '--er-flag'),
  // View: two windows, one over the other
  view: `${DISC}<rect x="6.5" y="8" width="7.5" height="6" rx="1" style="fill:none;stroke:var(--er-ink);stroke-width:1.4"/>` +
    `<rect x="10" y="10.5" width="7.5" height="6" rx="1" style="${INK};stroke:var(--er-panel-2);stroke-width:1"/>`,
  // Menu (Start): three lines
  menu: `${DISC}<path d="M7 8.5h10M7 12h10M7 15.5h10" style="stroke:var(--er-ink);stroke-width:1.6;stroke-linecap:round"/>`,
  // the bumpers
  rb: `<path d="M2 17V10c0-2.5 2-4.5 4.5-4.5h11c2.5 0 4.5 2 4.5 4.5v7z" style="fill:var(--er-panel-2);stroke:var(--er-faint);stroke-width:1.2"/>` +
    `<text x="12" y="15.4" text-anchor="middle" style="${INK};font:800 8.5px 'Noto Sans',sans-serif">RB</text>`,
  lb: `<path d="M2 17V10c0-2.5 2-4.5 4.5-4.5h11c2.5 0 4.5 2 4.5 4.5v7z" style="fill:var(--er-panel-2);stroke:var(--er-faint);stroke-width:1.2"/>` +
    `<text x="12" y="15.4" text-anchor="middle" style="${INK};font:800 8.5px 'Noto Sans',sans-serif">LB</text>`,
  // the d-pad, its right arm lit
  dright: `<path d="M9 2h6v7h7v6h-7v7H9v-7H2V9h7z" style="fill:var(--er-panel-2);stroke:var(--er-faint);stroke-width:1.2;stroke-linejoin:round"/>` +
    `<path d="M15.5 9.5h6v5h-6z" style="${INK}"/>`,
}
export function glyph(name) {
  const s = SHAPES[String(name || '').toLowerCase()]
  return s ? `<svg ${BOX} role="img" aria-label="${name}">${s}</svg>` : ''
}
// 'rb+y': each button, a small plus between
export function glyphs(combo) {
  return String(combo || '').split('+').map(glyph).filter(Boolean)
    .join('<span style="margin:0 0.15em;opacity:0.7">+</span>')
}
