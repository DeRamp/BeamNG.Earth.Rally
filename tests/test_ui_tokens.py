#!/usr/bin/env python3
"""The UI's one palette (docs/mockups-ui-revamp): every root that draws Earth Rally (the menu page, the pause tab,
the HUD, the results card) carries the same design-token block, and no style block colours anything outside it
with a hex code of its own. A new colour goes into the tokens, in all four roots, not into one component."""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
UI = ROOT / 'mod' / 'earth_rally' / 'ui'
ROOTS = {
    'ui-vue/mods/earthRally/EarthRally.vue': '.er-page {',
    'ui-vue/mods/earthRally/EarthRallyTab.vue': '.er-tab {',
    'modules/apps/earthRally/app.earthRallyHud.vue': '.er-hud {',
    'modules/apps/earthRally/app.earthRallyResults.vue': '.er-results {',
}
# near-blacks used for shades and drop shadows, not palette colours
ALLOWED = {'#000', '#222', '#2a2219'}
TOKEN = re.compile(r'^\s*(--er-[a-z0-9-]+): (#[0-9a-f]{3,6});$', re.M)


def tokens_of(text, sel):
    style = text[text.index('<style'):]
    body = style[style.index(sel):]
    body = body[:body.index('}')]
    return TOKEN.findall(body)


def main():
    failed = 0

    def check(ok, what):
        nonlocal failed
        print(('ok    ' if ok else 'FAIL  ') + what)
        if not ok:
            failed += 1

    blocks = {rel: tokens_of((UI / rel).read_text(encoding='utf-8'), sel) for rel, sel in ROOTS.items()}
    first = next(iter(blocks.values()))
    check(len(first) >= 15, f'the token block is there ({len(first)} tokens)')
    for rel, toks in blocks.items():
        check(toks == first, f'{rel}: same tokens as the menu page')

    names = {n for n, _ in first}
    for f in sorted(list((UI / 'ui-vue/mods/earthRally').glob('*.vue')) +
                    list((UI / 'modules/apps/earthRally').glob('*.vue'))):
        text = f.read_text(encoding='utf-8')
        styles = ''.join(re.findall(r'<style[^>]*>(.*?)</style>', text, re.S))
        # (the token definitions are taken out of the four roots only: a component defining a colour token of its own
        #  is a colour outside the palette, and is caught as one)
        if any(f == UI / rel for rel in ROOTS):
            styles = TOKEN.sub('', styles)
        stray = sorted({h.lower() for h in re.findall(r'#[0-9a-fA-F]{6}\b|#[0-9a-fA-F]{3}\b(?![0-9a-fA-F])', styles)}
                       - ALLOWED)
        check(not stray, f'{f.name}: no colours outside the tokens' + (f' ({", ".join(stray)})' if stray else ''))
        used = set(re.findall(r'var\((--er-[a-z0-9-]+)\)', styles))
        unknown = sorted(u for u in used if u not in names and u not in ('--er-dash',))
        check(not unknown, f'{f.name}: every token it uses is defined' + (f' ({", ".join(unknown)})' if unknown else ''))
    # the controller's button icons: one module, a copy beside the menu and one beside the HUD, kept the same, its
    # colours the palette's tokens
    g1 = (UI / 'ui-vue/mods/earthRally/padGlyph.js').read_text(encoding='utf-8')
    g2 = (UI / 'modules/apps/earthRally/padGlyph.js').read_text(encoding='utf-8')
    check(g1 == g2, 'padGlyph.js: the menu\'s and the HUD\'s copies are the same')
    gu = sorted(u for u in set(re.findall(r'var\((--er-[a-z0-9-]+)\)', g1)) if u not in names)
    check(not gu and not re.search(r'#[0-9a-fA-F]{3,6}\b', g1),
          'padGlyph.js: only the palette\'s tokens' + (f' ({", ".join(gu)})' if gu else ''))
    print(f'{failed} failed' if failed else 'all ok')
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
