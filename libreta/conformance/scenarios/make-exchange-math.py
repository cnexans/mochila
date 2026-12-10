#!/usr/bin/env python3
"""Writes exchange_math.json (review round 3): cached math SVG budgets on import and on store.

A text box's cached formulas whose SVG exceeds the parsing budget (nesting deeper than 512, more than 100 000
elements or 1 000 000 path commands) are dropped when the element is imported or stored, so they are typeset again or
shown as TeX; SVGs within budget are kept verbatim, including ones with thousands of close tags that match nothing
(parsed in linear time). Run once; the output is committed.
"""
import json, os

ok = '<svg viewBox="0 -750 500 1000"><path d="M0 0L100 0L100 100Z"/></svg>'
deep = '<svg viewBox="0 0 10 10">' + '<g>' * 600 + '<path d="M0 0L1 1"/>' + '</g>' * 600 + '</svg>'
unmatched = '<svg viewBox="0 0 10 10">' + '<g>' * 100 + '</h>' * 5000 + '<path d="M0 0L1 1"/>' + '</g>' * 100 + '</svg>'
many = '<svg viewBox="0 0 10 10">' + '<g/>' * 100_001 + '</svg>'


def math(tex, svg):
    return {"tex": tex, "display": False, "svg": svg, "width": 7, "height": 10.5, "depth": 3.5}


def text(markdown, entries):
    return {"frame": {"x": 40, "y": 40, "w": 300, "h": 40}, "markdown": markdown, "mode": "markdown", "font": "system",
            "size": 14, "color": "#1C1C1EFF", "align": "left", "math": entries}


archive = {
    "format": "libreta", "version": 1,
    "notebook": {"id": "nbmath22222222aa", "title": "Fórmulas", "cover": {"design": "none", "color": "#000000"},
                 "defaultPaper": {"template": "blank", "color": "white", "size": "a4", "orientation": "portrait"},
                 "createdAt": 0, "updatedAt": 0},
    "pages": [{"id": "pgmath22222222aa", "sortKey": "a0",
               "paper": {"template": "blank", "color": "white", "size": "a4", "orientation": "portrait"},
               "background": None, "bookmarked": False, "createdAt": 0, "updatedAt": 0}],
    "elements": [{"id": "etmath22222222aa", "pageId": "pgmath22222222aa", "kind": "text", "zKey": "a0",
                  "data": text("$a$ $b$ $c$ $d$", [math("a", ok), math("b", deep), math("c", unmatched), math("d", many)]),
                  "createdAt": 0, "updatedAt": 0}],
    "assets": [],
}

steps = [
    {"do": "importArchive", "json": archive, "as": "nb",
     "note": "the deep and the 100 001-element SVGs are dropped; the one with 5000 unmatched close tags is kept"},
    {"do": "pages", "notebook": "@nb"},
    {"do": "elements", "page": "@nb/1"},
    {"do": "addElements", "page": "@nb/1", "elements": [{"kind": "text", "data": text("$x$ $y$", [math("x", deep), math("y", ok)])}],
     "note": "storing an element drops over-budget formulas too"},
    {"do": "exportNotebook", "notebook": "@nb"},
]

out = {"description": "Cached math SVG budgets (review round 3): over-budget SVGs are dropped on import and on store; "
                      "SVGs with many unmatched close tags parse in linear time and are kept.",
       "steps": steps}
here = os.path.dirname(os.path.abspath(__file__))
with open(os.path.join(here, "exchange_math.json"), "w") as f:
    json.dump(out, f, ensure_ascii=False, indent=1)
    f.write("\n")
