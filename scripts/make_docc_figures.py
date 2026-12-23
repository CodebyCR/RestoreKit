#!/usr/bin/env python3
"""Draws the figures of the DocC catalog, each in a light and a dark version.

    python3 scripts/make_docc_figures.py

Writes Sources/RestoreKit/RestoreKit.docc/Resources/<name>.svg and <name>~dark.svg.
DocC picks the dark one in dark mode. Edit the drawings here, not the SVG files.
"""

from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / "Sources/RestoreKit/RestoreKit.docc/Resources"

THEMES = {
    "": {"ink": "#0b0b10", "soft": "#4a5550", "green": "#00a862", "fill": "#eafaf2"},
    "~dark": {"ink": "#e6f2ea", "soft": "#9db3a6", "green": "#2bd38a", "fill": "#0d2418"},
}

FONT = "-apple-system, BlinkMacSystemFont, Helvetica, Arial, sans-serif"


def esc(text):
    return text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


class Drawing:
    """A small SVG builder; colors are names from the theme."""

    def __init__(self, width, height, label, scale=2):
        self.width, self.height, self.label, self.scale = width, height, label, scale
        self.parts = []

    def add(self, svg):
        self.parts.append(svg)

    def box(self, x, y, w, h, text="", stroke="ink", stroke_opacity=1, fill="none", fill_opacity=1,
            dash=False, text_color="ink", size=11.5, radius=3, width=1):
        dash_attr = ' stroke-dasharray="4 3"' if dash else ""
        fill_value = "none" if fill == "none" else "{" + fill + "}"
        self.add(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{radius}" fill="{fill_value}" '
                 f'fill-opacity="{fill_opacity}" stroke="{{{stroke}}}" stroke-opacity="{stroke_opacity}" '
                 f'stroke-width="{width}"{dash_attr}/>')
        if text:
            self.text(x + w / 2, y + h / 2 + 4, text, anchor="middle", color=text_color, size=size)

    def text(self, x, y, text, anchor="start", color="ink", size=11.5, weight=None, opacity=1):
        weight_attr = f' font-weight="{weight}"' if weight else ""
        self.add(f'<text x="{x}" y="{y}" text-anchor="{anchor}" font-size="{size}" fill="{{{color}}}" '
                 f'fill-opacity="{opacity}"{weight_attr}>{esc(text)}</text>')

    def path(self, d, color="ink", opacity=1, arrow=False, dash=False, width=1, fill="none"):
        marker = f' marker-end="url(#arrow-{color})"' if arrow else ""
        dash_attr = ' stroke-dasharray="3 3"' if dash else ""
        fill_attr = "none" if fill == "none" else f"{{{fill}}}"
        self.add(f'<path d="{d}" fill="{fill_attr}" stroke="{{{color}}}" stroke-opacity="{opacity}" '
                 f'stroke-width="{width}"{dash_attr}{marker}/>')

    def render(self, theme):
        markers = "".join(
            f'<marker id="arrow-{name}" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="6" '
            f'markerHeight="6" orient="auto-start-reverse"><path d="M0 0L10 5L0 10z" fill="{{{name}}}"/></marker>'
            for name in ("ink", "green", "soft")
        )
        body = "".join(self.parts)
        svg = (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {self.width} {self.height}" '
               f'width="{self.width * self.scale}" height="{self.height * self.scale}" '
               f'font-family="{FONT}" role="img" aria-label="{esc(self.label)}">'
               f'<title>{esc(self.label)}</title><defs>{markers}</defs>{body}</svg>\n')
        for name, value in theme.items():
            svg = svg.replace("{" + name + "}", value)
        return svg


# MARK: - Use cases


def undo_redo():
    d = Drawing(340, 130, "A history of states with the cursor on the current one: undo steps to the left, "
                          "one redo step to the right; beyond the capacity the oldest drops out.")
    for i in range(4):
        d.box(14 + i * 62, 40, 52, 34, f"s{i + 1}", stroke_opacity=0.5)
    d.box(262, 40, 52, 34, "s5", stroke_opacity=0.35, dash=True)
    d.box(200, 36, 60, 42, stroke="green", fill="green", fill_opacity=0.15, radius=4, width=1.5)
    d.text(230, 100, "current", anchor="middle", color="green")
    d.path("M190 22H40", arrow=True)
    d.text(115, 16, "undo", anchor="middle")
    d.path("M266 22H306", arrow=True)
    d.text(286, 16, "redo", anchor="middle")
    d.path("M14 118H314", opacity=0.4)
    d.text(164, 113, "capacity: the oldest drops out", anchor="middle", size=11, opacity=0.7)
    return d


def background():
    d = Drawing(340, 130, "Timeline: leaving the foreground saves to the file; the next launch, after the system "
                          "ended the app, restores from it.")
    d.path("M20 50H326", opacity=0.5)
    for i, (label, x) in enumerate([("active", 30), ("inactive", 100), ("background", 180),
                                    ("ended", 255), ("launch", 318)]):
        fill = "none" if i == 3 else "{ink}"
        d.add(f'<circle cx="{x}" cy="50" r="6" fill="{fill}" stroke="{{ink}}"/>')
        d.text(x, 32, label, anchor="middle")
    d.add('<path d="M150 92h30l8 8v22h-38z" fill="{green}" fill-opacity="0.15" stroke="{green}"/>')
    d.text(169, 116, ".json", anchor="middle", color="green", size=10.5)
    d.path("M100 58L146 98", arrow=True)
    d.path("M180 58L170 88", arrow=True)
    d.path("M192 106C260 106 310 90 316 62", color="green", width=1.5, arrow=True)
    d.text(20, 112, "save, atomically", size=11, opacity=0.75)
    d.text(262, 118, "restore", color="green", size=11)
    return d


def checkpoints():
    d = Drawing(340, 130, "The history moves on to the right and old steps fade; a named checkpoint above stays, "
                          "snapshots below are taken automatically.")
    for i in range(7):
        d.box(14 + i * 46, 52, 38, 26, stroke_opacity=0.2 if i < 2 else 0.6, dash=i < 2)
    d.path("M33 52V28", color="green", width=1.5)
    d.add('<circle cx="33" cy="24" r="5" fill="{green}"/>')
    d.text(44, 28, "checkpoint \u201cOriginal\u201d stays", color="green")
    for i in (3, 5):
        d.path(f"M{33 + i * 46} 78V98", dash=True)
        d.add(f'<rect x="{27 + i * 46}" y="98" width="12" height="12" fill="{{ink}}" fill-opacity="0.5"/>')
    d.text(14, 124, "snapshots: every n steps or minutes, the oldest drops out", size=11, opacity=0.75)
    return d


def ab_comparison():
    d = Drawing(340, 130, "Two slots A and B, each with its own history; a switch changes the active slot, "
                          "copying is an undo step in the target.")
    for row, name in enumerate("AB"):
        d.text(14, 46 + row * 50, name, size=13, weight=600)
        for i in range(4):
            active = row == 0 and i == 3
            d.box(36 + i * 44, 28 + row * 50, 36, 28, stroke="green" if active else "ink",
                  stroke_opacity=1 if active else 0.55, fill="green" if active else "none", fill_opacity=0.18)
    d.add('<rect x="232" y="44" width="46" height="26" rx="13" fill="{green}" fill-opacity="0.18" stroke="{green}"/>')
    d.add('<circle cx="246" cy="57" r="9" fill="{green}"/>')
    d.text(286, 52, "toggle()")
    d.text(286, 67, "no undo step", size=11, opacity=0.75)
    d.path("M210 60C226 70 226 80 210 92", dash=True, arrow=True)
    d.text(14, 124, "copyActive(to:) can be undone in B, A stays as it is", size=11, opacity=0.75)
    return d


def save_games():
    d = Drawing(340, 130, "Four slots, three with a saved game; the active index points at slot 2, the only one "
                          "with a machine.")
    for i, (label, filled) in enumerate([("0 easy", True), ("1 medium", False), ("2 hard", True),
                                         ("3 expert", True)]):
        x = 14 + i * 80
        d.box(x, 40, 58, 46, stroke_opacity=0.7 if filled else 0.35, dash=not filled)
        if filled:
            for j in (1, 2):
                d.path(f"M{x + 12 + j * 11} 48v30M{x + 12} {48 + j * 10}h33", opacity=0.5)
            d.add(f'<rect x="{x + 12}" y="48" width="33" height="30" fill="none" stroke="{{ink}}"/>')
        else:
            d.text(x + 29, 67, "empty", anchor="middle", size=11, opacity=0.6)
        d.text(x + 29, 104, label, anchor="middle")
    d.path("M203 10V34", color="green", width=1.5, arrow=True)
    d.text(210, 20, "activeIndex \u00b7 live", color="green")
    d.text(14, 124, "Only the slot being played has a machine.", size=11, opacity=0.75)
    return d


def windows():
    d = Drawing(340, 130, "Two windows of one app, each on its own slot of one StateSlots; both edit at the same "
                          "time, one controller saves both.")
    for i, (title, slot) in enumerate([("Window 1", 0), ("Window 2", 2)]):
        x = 14 + i * 120
        d.box(x, 10, 104, 62, stroke_opacity=0.7, radius=5)
        d.path(f"M{x} 24H{x + 104}", opacity=0.4)
        for k in range(3):
            d.add(f'<circle cx="{x + 9 + k * 8}" cy="17" r="2.2" fill="{{ink}}" fill-opacity="0.45"/>')
        d.text(x + 52, 52, f"{title} \u2192 slot {slot}", anchor="middle", size=11)
        d.path(f"M{x + 52} 72V{88 if slot == 0 else 88}", color="green", arrow=True)
    for s in range(4):
        live = s in (0, 2)
        d.box(14 + s * 58, 92, 46, 22, f"{s}", stroke="green" if live else "ink",
              stroke_opacity=1 if live else 0.35, fill="green" if live else "none", fill_opacity=0.15,
              dash=not live, text_color="green" if live else "ink")
    d.box(262, 30, 70, 40, "", stroke_opacity=0.7, radius=5)
    d.text(297, 47, "one", anchor="middle", size=11)
    d.text(297, 61, "controller", anchor="middle", size=11)
    d.path("M248 103C276 103 297 96 297 74", arrow=True)
    d.text(14, 126, "StateSlots: one machine per live slot", size=11, opacity=0.75)
    return d


def devices():
    d = Drawing(340, 130, "Two devices write the same file: slot 0 changed on the iPhone, slot 2 on the iPad; "
                          "the merged file keeps both, each slot with its later change.")
    rows = [("iPhone", ["new", "old", "old"]), ("iPad", ["old", "old", "new"])]
    for r, (name, slots) in enumerate(rows):
        y = 18 + r * 40
        d.text(14, y + 17, name, size=11.5, weight=600)
        for s, state in enumerate(slots):
            new = state == "new"
            d.box(66 + s * 40, y, 32, 26, "", stroke="green" if new else "ink", stroke_opacity=1 if new else 0.4,
                  fill="green" if new else "none", fill_opacity=0.18)
            if new:
                d.text(82 + s * 40, y + 17, "\u2605", anchor="middle", color="green", size=11)
    d.path("M196 44H232", arrow=True)
    d.text(214, 36, "merge", anchor="middle", size=11, opacity=0.8)
    d.text(238, 30, "file", size=11.5, weight=600)
    for s, star in enumerate([True, False, True]):
        d.box(238 + s * 32, 38, 26, 26, "", stroke="green" if star else "ink", stroke_opacity=1 if star else 0.4,
              fill="green" if star else "none", fill_opacity=0.18)
        if star:
            d.text(251 + s * 32, 55, "\u2605", anchor="middle", color="green", size=11)
    d.text(14, 112, "Per slot the later change (changedAt) wins.", size=11, opacity=0.75)
    d.text(14, 126, "On this device only, or in iCloud: SyncMode.", size=11, opacity=0.75)
    return d


# MARK: - Overview


def architecture():
    d = Drawing(1000, 470, "Use cases on the left, the type that covers each in the middle; one controller delegates "
                           "to an internal core and writes one JSON file, on the device or in iCloud.", scale=1)
    d.text(20, 22, "Use case", size=12, color="soft")
    d.text(280, 22, "Type in memory", size=12, color="soft")
    d.text(560, 22, "Controller", size=12, color="soft")
    d.text(810, 22, "Persistence", size=12, color="soft")
    d.box(540, 34, 450, 426, stroke="green", dash=True, width=1.5, radius=8)
    d.text(556, 448, "Coming back from the background: scene phase \u2192 save, launch \u2192 restore",
           color="green", size=12.5)
    cases = [("Undo and redo", 44), ("Checkpoints, snapshots", 108), ("A/B comparison", 206),
             ("Save games", 270), ("Several windows", 334)]
    for label, y in cases:
        d.box(20, y, 200, 52, stroke_opacity=0.45, radius=5)
        d.text(36, y + 31, label, size=13.5, weight=600)
        d.path(f"M220 {y + 26}H276", opacity=0.55, arrow=True)
    d.box(20, 398, 200, 52, stroke_opacity=0.45, radius=5)
    d.text(36, 429, "Several devices, processes", size=13.5, weight=600)
    d.path("M220 424C525 424 525 230 556 204", opacity=0.55, arrow=True)

    d.box(280, 44, 210, 116, fill="fill", radius=5)
    d.text(296, 70, "RestorableStateMachine", size=13.5, weight=600)
    for k, line in enumerate(["history in a ring buffer", "+ checkpoints (named)", "+ snapshots (automatic)"]):
        d.text(296, 94 + k * 20, line, size=12)
    d.box(280, 206, 210, 180, stroke="green", fill="green", fill_opacity=0.12, width=1.5, radius=5)
    d.text(296, 232, "StateSlots", size=13.5, weight=600)
    for k, line in enumerate(["a machine on first use", "unopened slots: data only", "activeIndex: slot in focus",
                              "machine(at:): any slot,", "e.g. one per window"]):
        d.text(296, 256 + k * 19, line, size=12)
    d.path("M385 206V166", dash=True, arrow=True)
    d.text(392, 190, "per live slot", size=11.5, opacity=0.75)

    d.box(560, 150, 200, 62, radius=5)
    d.text(576, 177, "RestorableController", size=13.5, weight=600)
    d.text(576, 196, "one for everything", size=12)
    d.path("M490 100C525 100 525 168 556 170", arrow=True)
    d.text(498, 90, "PersistedHistory", size=11.5)
    d.path("M490 296C525 296 525 194 556 192", arrow=True)
    d.text(498, 322, "PersistedSlots", size=11.5)
    d.text(560, 250, "One file format: a history = slot 0,", size=11.5, opacity=0.8)
    d.text(560, 266, "slots read as a history = the active slot", size=11.5, opacity=0.8)

    d.box(810, 150, 170, 70, stroke="green", fill="green", fill_opacity=0.12, width=1.5, radius=5)
    d.text(826, 176, "PersistenceCore", size=13.5, weight=600)
    d.text(826, 194, "internal", size=12)
    d.text(826, 210, "the rules in one place", size=12)
    d.box(810, 254, 170, 62, radius=5)
    d.text(826, 280, "merge per slot", size=13.5, weight=600)
    d.text(826, 298, "changedAt, later wins", size=12)
    d.path("M760 182H806", arrow=True)
    d.text(764, 174, "delegates", size=11.5)
    d.path("M895 220V250", arrow=True)
    for x, label in [(820, ".json"), (910, "iCloud")]:
        d.add(f'<path d="M{x} 350h42l14 14v34h-56z" fill="{{ink}}" fill-opacity="0.06" stroke="{{ink}}"/>')
        d.add(f'<path d="M{x + 42} 350v14h14" fill="none" stroke="{{ink}}"/>')
        d.text(x + 28, 390, label, anchor="middle", size=11.5)
    d.path("M870 316L850 346", arrow=True)
    d.path("M920 316L940 346", dash=True, arrow=True)
    d.text(940, 336, "opt-in", size=11, opacity=0.8)
    d.text(810, 425, "atomic, coordinated writes", size=11, opacity=0.8)
    for k, line in enumerate(["\u00b7 unreadable \u2192 never overwritten", "\u00b7 no save before the first restore",
                              "\u00b7 errors in lastError", "\u00b7 RestoreStrategy decides"]):
        d.text(810, 58 + k * 18, line, size=11, opacity=0.8)
    return d


FIGURES = {
    "architecture": architecture,
    "usecase-undo": undo_redo,
    "usecase-background": background,
    "usecase-checkpoints": checkpoints,
    "usecase-ab": ab_comparison,
    "usecase-savegames": save_games,
    "usecase-windows": windows,
    "usecase-devices": devices,
}

if __name__ == "__main__":
    for name, draw in FIGURES.items():
        drawing = draw()
        for suffix, theme in THEMES.items():
            (OUT / f"{name}{suffix}.svg").write_text(drawing.render(theme))
    print(f"Wrote {len(FIGURES) * len(THEMES)} files to {OUT}")
