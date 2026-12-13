#!/usr/bin/env python3
"""Writes the receive corpus (docs/SPEC.md «Receiving notes from Lecturas», LR1–LR8):

- archives/lecturas-a.libreta     key K, 2 sheets (s1, s2): text + ink, s2 with an image (pixel.png)
- archives/lecturas-b.libreta     key K, 3 sheets: s1 unchanged (known key), s2 changed (new key), s3 new
- archives/lecturas-page.libreta  key K, «Enviar página actual»: one page over page 2 of pdf/files/latin.pdf
- archives/lecturas-other.libreta key K2 (another book), 1 sheet, empty append.title (→ notebook.title)
- scenarios/receive.json          the steps (both cores run them; expected output recorded from Swift)

The archives are what Lecturas' writer produces (canonical `.libreta`, format 1, plus `append`), written here by
hand so Libreta's corpus does not depend on Lecturas. Malformed `append` objects are inline (`json`) in the
scenario. Run from anywhere; the output is committed and reviewed (never regenerated to make a runner pass).
"""
import base64, copy, hashlib, json, os

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))


def canonical(v):
    return json.dumps(v, ensure_ascii=False, sort_keys=True, separators=(",", ":"))


def read(rel):
    with open(os.path.join(ROOT, rel), "rb") as f:
        return f.read()


PNG = read("assets/pixel.png")
PDF = read("pdf/files/latin.pdf")
PNG_ID = hashlib.sha256(PNG).hexdigest()
PDF_ID = hashlib.sha256(PDF).hexdigest()

K = "lecturas-book:9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"
K2 = "lecturas-book:60303ae22b998861bce3b28f33eec1be758a213c86c93c076dbe9f558c11c752"
TITLE = "Notas — Física universitaria, vol. 2"
T0 = 1797000000000

# Ink from archives/basic.libreta (a recorded fountain-pen stroke).
INK = next(e["stroke"] for e in json.loads(read("archives/basic.libreta"))["elements"] if e["kind"] == "stroke")

PAPER = {"color": "white", "height": 842, "margin": False, "orientation": "portrait", "size": "custom",
         "template": "blank", "width": 595}
PDF_PAPER = {"color": "white", "height": 841.89, "margin": False, "orientation": "portrait", "size": "custom",
             "template": "blank", "width": 595.28}


def text(markdown, x, y, w, h, size=16, color="#1C1C1EFF"):
    return {"align": "left", "color": color, "font": "system", "frame": {"h": h, "w": w, "x": x, "y": y},
            "markdown": markdown, "math": [], "mode": "plain", "size": size}


def reference(label):
    return text(label, 12, 6, 300, 16, size=9, color="#6B6863FF")


class Archive:
    def __init__(self, notebook_id, title, key, append_title, cover):
        self.nb = {"cover": cover, "createdAt": T0, "defaultPaper": PAPER, "id": notebook_id, "title": title,
                   "updatedAt": T0 + 50}
        self.key, self.append_title = key, append_title
        self.pages, self.elements, self.assets, self.items = [], [], [], []

    def page(self, pid, sort_key, item_key, background=None, paper=PAPER):
        self.pages.append({"background": background, "bookmarked": False, "createdAt": T0 + len(self.pages) + 1,
                           "id": pid, "paper": paper, "sortKey": sort_key, "updatedAt": T0 + 20 + len(self.pages)})
        self.items.append({"key": item_key, "pageId": pid})
        return pid

    def element(self, eid, pid, z, kind, data, stroke=None):
        e = {"createdAt": T0 + 30, "data": data, "id": eid, "kind": kind, "pageId": pid, "updatedAt": T0 + 31, "zKey": z}
        if stroke:
            e["stroke"] = stroke
        self.elements.append(e)

    def asset(self, data, mime):
        aid = hashlib.sha256(data).hexdigest()
        if all(a["id"] != aid for a in self.assets):
            self.assets.append({"data": base64.b64encode(data).decode(), "id": aid, "mime": mime})

    def json(self, **overrides):
        root = {"append": {"items": self.items, "notebookKey": self.key, "source": "Lecturas", "title": self.append_title},
                "assets": self.assets, "elements": self.elements, "format": "libreta", "notebook": self.nb,
                "pages": self.pages, "version": 1}
        root = copy.deepcopy(root)
        for k, v in overrides.items():
            if v is None:
                root["append"].pop(k, None)
            else:
                root["append"][k] = v
        return root

    def write(self, name):
        with open(os.path.join(ROOT, "archives", name), "w", encoding="utf-8") as f:
            f.write(canonical(self.json()))


COVER = {"color": "#2E4A7D", "design": "classic-blue", "showTitle": True}

# A: two sheets.
a = Archive("acmdtw5zupxzyesu", TITLE, K, TITLE, COVER)
a.page("pgsheet222222aaa", "a0", "sheet:shs1222222222aaa:1111aaaa2222bbbb")
a.element("etsheet222222a01", "pgsheet222222aaa", "a0", "text", text("Ley de Gauss: el flujo eléctrico", 36, 36, 523, 60))
a.element("etsheet222222a02", "pgsheet222222aaa", "a1", "stroke", {"color": "#1C1C1EFF", "tool": "fountain", "width": 1.4}, INK)
a.element("etsheet222222a03", "pgsheet222222aaa", "a2", "text", reference("Física universitaria, vol. 2 · p. 47"))
a.page("pgsheet222222aab", "a1", "sheet:shs2222222222aaa:3333cccc4444dddd")
a.element("etsheet222222a04", "pgsheet222222aab", "a0", "text", text("Campo de una esfera cargada", 36, 36, 523, 60))
a.element("etsheet222222a05", "pgsheet222222aab", "a1", "image",
          {"assetId": PNG_ID, "crop": None, "frame": {"h": 90, "w": 120, "x": 300, "y": 400}, "rotation": 0})
a.element("etsheet222222a06", "pgsheet222222aab", "a2", "text", reference("Física universitaria, vol. 2 · p. 52"))
a.asset(PNG, "image/png")
a.write("lecturas-a.libreta")

# B: s1 unchanged (same key), s2 changed (new hash → new key), s3 new.
b = Archive("acmdtw5zupxzyesu", TITLE, K, TITLE, COVER)
b.page("pgsheet222222aaa", "a0", "sheet:shs1222222222aaa:1111aaaa2222bbbb")
b.element("etsheet222222a01", "pgsheet222222aaa", "a0", "text", text("Ley de Gauss: el flujo eléctrico", 36, 36, 523, 60))
b.element("etsheet222222a03", "pgsheet222222aaa", "a2", "text", reference("Física universitaria, vol. 2 · p. 47"))
b.page("pgsheet222222aab", "a1", "sheet:shs2222222222aaa:5555eeee6666ffff")
b.element("etsheet222222a04", "pgsheet222222aab", "a0", "text", text("Campo de una esfera cargada (corregido)", 36, 36, 523, 60))
b.element("etsheet222222a05", "pgsheet222222aab", "a1", "image",
          {"assetId": PNG_ID, "crop": None, "frame": {"h": 90, "w": 120, "x": 300, "y": 400}, "rotation": 0})
b.element("etsheet222222a06", "pgsheet222222aab", "a2", "text", reference("Física universitaria, vol. 2 · p. 52"))
b.page("pgsheet222222aac", "a2", "sheet:shs3222222222aaa:7777aaaa8888bbbb")
b.element("etsheet222222a07", "pgsheet222222aac", "a0", "text", text("Potencial: integral de línea del campo", 36, 36, 523, 60))
b.element("etsheet222222a08", "pgsheet222222aac", "a1", "text", reference("Física universitaria, vol. 2 · p. 81"))
b.asset(PNG, "image/png")
b.write("lecturas-b.libreta")

# «Enviar página actual»: one page over a PDF page (search text indexed on receive).
p = Archive("acmdtw5zupxzyesu", TITLE, K, TITLE, COVER)
p.page("pgsend2222222aaa", "a0", "page:snd22222222222aa", {"assetId": PDF_ID, "kind": "pdf", "pageIndex": 1}, PDF_PAPER)
p.element("etsend2222222a01", "pgsend2222222aaa", "a0", "text", reference("Física universitaria, vol. 2 · p. 2"))
p.asset(PDF, "application/pdf")
p.write("lecturas-page.libreta")

# Another book: empty append.title → the notebook is named by notebook.title.
o = Archive("bcmdtw5zupxzyesu", "Notas — Cálculo", K2, "   ", {"color": "#7A2E2E", "design": "classic-red", "showTitle": True})
o.page("pgother222222aaa", "a0", "sheet:sho1222222222aaa:9999aaaa0000bbbb")
o.element("etother222222a01", "pgother222222aaa", "a0", "text", text("Límites y continuidad", 36, 36, 523, 60))
o.write("lecturas-other.libreta")


def bad(**overrides):
    return a.json(**overrides)


def bad_items(items):
    return a.json(items=items)


good_items = a.items


def with_link(link):
    """Lecturas-a as a plain export (no `append`) carrying `link`."""
    root = a.json()
    root.pop("append")
    root["link"] = link
    return root

steps = [
    # LR1: first package → «Notas — …» created with both pages, linked to K.
    {"do": "receiveArchive", "file": "archives/lecturas-a.libreta", "as": "notas"},
    {"do": "notebook", "notebook": "@notas"},
    {"do": "pages", "notebook": "@notas"},
    {"do": "elements", "page": "@notas/2"},
    {"do": "links"},
    {"do": "assets"},
    # LR2: the same package again adds nothing.
    {"do": "receiveArchive", "file": "archives/lecturas-a.libreta"},
    {"do": "pages", "notebook": "@notas"},
    # LR3: the user adds a page, then a package with 1 known key and 2 new ones.
    {"do": "addPage", "notebook": "@notas", "as": "mine"},
    {"do": "addElements", "page": "@mine", "elements": [{"kind": "text", "data": text("Mi propia hoja", 40, 40, 300, 40)}]},
    {"do": "elements", "page": "@notas/1"},
    {"do": "receiveArchive", "file": "archives/lecturas-b.libreta"},
    {"do": "pages", "notebook": "@notas"},
    {"do": "elements", "page": "@notas/1"},
    {"do": "elements", "page": "@notas/3"},
    {"do": "elements", "page": "@notas/4"},
    {"do": "links"},
    {"do": "search", "query": "corregido"},
    # «Enviar página actual»: a PDF page; its text is searchable.
    {"do": "receiveArchive", "file": "archives/lecturas-page.libreta"},
    {"do": "search", "query": "ecuación"},
    {"do": "assets"},
    # LR4: a received page the user deleted is not re-added by a re-send of its key.
    {"do": "deletePages", "pages": ["@notas/1"]},
    {"do": "receiveArchive", "file": "archives/lecturas-a.libreta"},
    {"do": "pages", "notebook": "@notas", "includeDeleted": True},
    # LR4: linked notebook in the Papelera → a new notebook, K relinked; everything re-sent arrives again.
    {"do": "trashNotebook", "notebook": "@notas"},
    {"do": "receiveArchive", "file": "archives/lecturas-b.libreta", "as": "notas2"},
    {"do": "pages", "notebook": "@notas2"},
    {"do": "notebooks", "filter": "trash"},
    {"do": "pages", "notebook": "@notas", "includeDeleted": True},
    {"do": "links"},
    # Restoring the trashed one gives an ordinary notebook; the link stays on the new one.
    {"do": "restoreNotebook", "notebook": "@notas"},
    {"do": "receiveArchive", "file": "archives/lecturas-page.libreta"},
    {"do": "links"},
    # LR4: after «Eliminar definitivamente» the link and its records go; the next package creates a new notebook.
    {"do": "trashNotebook", "notebook": "@notas2"},
    {"do": "deleteNotebookForever", "notebook": "@notas2"},
    {"do": "links"},
    {"do": "receiveArchive", "file": "archives/lecturas-a.libreta", "as": "notas3"},
    {"do": "links"},
    # Another book, into a folder; empty append.title → notebook.title.
    {"do": "createFolder", "title": "Lecturas", "as": "carpeta"},
    {"do": "receiveArchive", "file": "archives/lecturas-other.libreta", "folder": "@carpeta", "as": "otro"},
    {"do": "notebooks", "filter": "folder", "folder": "@carpeta"},
    # Duplicating a linked notebook does not copy the link; renaming and moving keep it.
    {"do": "duplicateNotebook", "notebook": "@notas3", "as": "copia"},
    {"do": "renameNotebook", "notebook": "@notas3", "title": "Mis notas de física"},
    {"do": "moveNotebook", "notebook": "@notas3", "folder": "@carpeta"},
    {"do": "receiveArchive", "file": "archives/lecturas-b.libreta"},
    {"do": "links"},
    # LR5: export of a received notebook is a plain .libreta (no append); importArchive ignores append.
    {"do": "exportNotebook", "notebook": "@otro"},
    {"do": "importArchive", "file": "archives/lecturas-a.libreta", "as": "plano"},
    {"do": "openArchive", "file": "archives/basic.libreta", "as": "abierto"},
    {"do": "openArchive", "file": "archives/lecturas-other.libreta"},
    # Title sanitizing for a created notebook.
    {"do": "receiveArchive", "json": a.json(notebookKey="lecturas-book:titulo", title="  Notas —\n\tÓptica  ")},
    {"do": "receiveArchive", "json": a.json(notebookKey="lecturas-book:sin-titulo", title="")},
    # LR6: malformed append → invalid, nothing written.
    {"do": "receiveArchive", "json": bad(notebookKey="lecturas book")},
    {"do": "receiveArchive", "json": bad(notebookKey="k" * 201)},
    {"do": "receiveArchive", "json": bad(notebookKey="")},
    {"do": "receiveArchive", "json": bad(notebookKey=None)},
    {"do": "receiveArchive", "json": bad(title=None)},
    {"do": "receiveArchive", "json": bad(source=None)},
    {"do": "receiveArchive", "json": bad(source="")},
    {"do": "receiveArchive", "json": bad(source="L" * 65)},
    {"do": "receiveArchive", "json": bad(items=None)},
    {"do": "receiveArchive", "json": bad_items(good_items[:1])},
    {"do": "receiveArchive", "json": bad_items(list(reversed(good_items)))},
    {"do": "receiveArchive", "json": bad_items([good_items[0], {"key": "sheet:x", "pageId": "pgunknown2222aaa"}])},
    {"do": "receiveArchive", "json": bad_items([good_items[0], {"key": good_items[0]["key"], "pageId": good_items[1]["pageId"]}])},
    {"do": "receiveArchive", "json": bad_items([good_items[0], {"key": "sheet:espacio en la clave", "pageId": good_items[1]["pageId"]}])},
    {"do": "receiveArchive", "json": bad_items([good_items[0], {"key": "k" * 301, "pageId": good_items[1]["pageId"]}])},
    {"do": "receiveArchive", "json": bad_items([good_items[0], {"pageId": good_items[1]["pageId"]}])},
    {"do": "receiveArchive", "json": bad(notebookKey="lecturas-book:x", extra="ignorado", source="Lecturas 2")},
    {"do": "receiveArchive", "json": dict(a.json(), append="no")},
    {"do": "receiveArchive", "file": "archives/basic.libreta"},
    {"do": "receiveArchive", "json": dict(a.json(), version=2)},
    {"do": "links"},
    {"do": "notebooks", "sort": "name"},
] + [
    # The link travels with an export (Implementation decisions, «The link when Libreta moves to a new device»):
    # exporting the linked notebook writes `link` (its key, source and the received items of its pages).
    {"do": "exportNotebook", "notebook": "@notas3", "as": "movido"},
    # Imported while a live notebook holds the key: an unlinked copy, as before.
    {"do": "importArchive", "archive": "movido", "as": "copiaSinEnlace"},
    {"do": "links"},
    # On the «new device» (the linked notebook gone for good) the import restores the link and the received keys.
    {"do": "trashNotebook", "notebook": "@notas3"},
    {"do": "deleteNotebookForever", "notebook": "@notas3"},
    {"do": "openArchive", "archive": "movido", "as": "restaurado"},
    {"do": "links"},
    # The next delivery follows the link: what already arrived is skipped, new items grow the restored notebook.
    {"do": "receiveArchive", "file": "archives/lecturas-b.libreta"},
    {"do": "receiveArchive", "file": "archives/lecturas-page.libreta"},
    {"do": "pages", "notebook": "@restaurado"},
    # Exporting a notebook with no link writes none; a trashed target is replaced by the imported one.
    {"do": "exportNotebook", "notebook": "@copiaSinEnlace"},
    {"do": "trashNotebook", "notebook": "@restaurado"},
    {"do": "importArchive", "archive": "movido", "as": "otraVez"},
    {"do": "links"},
    # A malformed `link` makes the whole import invalid (nothing written); unknown keys inside it are ignored.
] + [
    {"do": "importArchive", "json": with_link(link)} for link in [
        "no",
        {"key": "lecturas book", "source": "Lecturas", "receivedItems": []},
        {"key": "k" * 201, "source": "Lecturas", "receivedItems": []},
        {"source": "Lecturas", "receivedItems": []},
        {"key": K, "source": "", "receivedItems": []},
        {"key": K, "source": "L" * 65, "receivedItems": []},
        {"key": K, "source": "Lecturas"},
        {"key": K, "source": "Lecturas", "receivedItems": [{"key": "sheet:x", "pageId": "pgunknown2222aaa"}]},
        {"key": K, "source": "Lecturas", "receivedItems": [{"key": "sheet espacio", "pageId": "pgsheet222222aaa"}]},
        {"key": K, "source": "Lecturas", "receivedItems": [{"pageId": "pgsheet222222aaa"}]},
        {"key": K, "source": "Lecturas", "receivedItems": [{"key": "sheet:x", "pageId": "pgsheet222222aaa"},
                                                            {"key": "sheet:x", "pageId": "pgsheet222222aab"}]},
    ]
] + [
    {"do": "importArchive", "json": with_link({"key": "lecturas-book:extra", "source": "Lecturas", "extra": 1,
                                                "receivedItems": [{"key": "sheet:x", "pageId": "pgsheet222222aab", "otra": 2}]}),
     "as": "extra"},
    {"do": "links"},
]

with open(os.path.join(ROOT, "scenarios", "receive.json"), "w", encoding="utf-8") as f:
    json.dump({"steps": steps}, f, ensure_ascii=False, indent=1)
    f.write("\n")
