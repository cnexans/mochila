// GENERATED from skill/lienzo/ by Tests/LienzoCLITests/SkillTests.swift — do not edit by hand.
// Regenerate after editing the skill: LIENZO_UPDATE_EMBEDDED_SKILL=1 swift test --filter SkillTests
// (the test fails while this file and skill/lienzo/ differ).

/// The Claude Code skill bundled in the binary so `lienzo skill install` works without the repository.
enum EmbeddedSkill {
    /// Files relative to the skill directory (`lienzo/`).
    static let files: [(path: String, contents: String)] = [
        ("SKILL.md", #"""
---
name: lienzo
description: Read, navigate and edit the user's Lienzo boards (visual maps of notes, links, images and YouTube videos with nested boards) through the `lienzo` CLI. Use when the user mentions Lienzo, a board/tablero, mind map/mapa mental, "organiza estas ideas", "haz un mapa", "ponlo en el tablero", "resume este paper/vídeo en una ficha", a weekly review/retro board, or pastes a lienzo:// link.
---

# Lienzo

Lienzo is a native macOS app of visual boards: cards (note, link, video, image, column, board, ref) placed on an
infinite canvas, connected by labeled arrows, organised in a tree of boards. The user sees your edits live,
highlighted in purple, and can undo each of your batches with one click. The `lienzo` CLI (and the `lienzo mcp`
server with the same operations) edits the same local library.

Only the Mac's library is reachable. The user's iPad and Android apps keep their own libraries, with no sync and no
CLI: boards travel as `.lienzo` files. To hand a board to them, `lienzo export <board> --format lienzo --with-children
-o <name>.lienzo` and tell the user to send the file (AirDrop, Files, mail…); a board made on a tablet or phone
arrives as a `.lienzo` file that `lienzo import <file>.lienzo` adds as a new copy (new ids, not a merge).

## Rules

1. **Read before you write.** `lienzo show <board> --format md` gives every card with its `id`, color, column and
   connections. Use `tree`, `ls`, `search` to find the board first.
2. **Always pass `--intent "<why>"`** on writes. It is shown next to the Undo button.
3. **One idea → one batch.** Use `apply` (one transaction, one undoable batch) whenever you make more than 3 changes.
   Use `--dry-run` to validate a plan first.
4. **Place new cards near related ones** (`--near <card> --dir right|below`, `"near": "$ref"` in plans). Never move,
   restyle or delete the user's cards unless asked. Use `layout --items` only on cards you created.
5. **Navigate the graph** instead of guessing: `tree`, `neighbors <ref> --depth 2`, `backlinks <ref>`, `path <a> <b>`.
   A reference shown as `↗ /Path (deleted)` (`"targetDeleted": true` in JSON) points at a deleted board or card: don't follow it.
6. **Split big boards** (> ~40 cards or several topics) into child boards (`board_new` / `add board`) and connect
   them with reference cards (`link <board> --to <target>[#card]`) instead of duplicating content.
7. **Colors:** yellow = idea, green = decision, red = risk, purple = question; default for plain notes.
8. **Short titles.** The first line of a note is its title (≤ 6 words); details go on the following lines.
   `[[Board]]` or `[[Board#Card]]` inside a note creates a wiki link. When several boards share the title, the one
   nearest the note wins (same board, child, sibling, ancestor); otherwise use a path `[[/A/B]]`. `cat`/`show` list
   links that do not resolve under `wikiIssues` (`unresolved` / `ambiguous` with candidates): fix them. Renaming a
   board or retitling a card, moving a board (`mv`) or moving a card to another board (`move --board`) rewrites the
   `[[…]]` links to it in the same batch, so you need not fix them yourself.
9. **Respect permissions.** Exit code 5 / `readonly` → do not retry, tell the user. `status: "pending"` → the board
   asks for confirmation; tell the user to accept it in the app (never `accept` it yourself, never pass `--actor user`).
   You may make a board stricter (`board permission <b> confirm`) but only the user can relax it, also by undo:
   undoing or discarding a batch that made a board stricter fails with `readonly`.
10. If you made a mistake, `lienzo undo <batch>` with the batch id from your write's output.
11. **Folders** only organize the user's sidebar: a folder holds boards and other folders and has no canvas (no
    cards). They are not part of board paths (`/Lecturas` stays `/Lecturas` inside any folder) and are addressed in
    their own namespace (`/Investigación/Papers`, id, or title) by `folder …` and `mv --folder`. A board in a folder
    has no board card; a board inside a board keeps its card on the parent. Create, move or delete folders only when
    the user asks: `folder rm` deletes every folder and board inside it (undoable as one batch).

## References

Anything that takes a board/card accepts: a path `/Research/Launch Q1` (titles from the root, case-insensitive),
an id or unique id prefix (≥ 4 chars), a unique board title, `<board>#<card title or id>`, or a deep link
`lienzo://b/<boardId>[#<cardId>]`. In plans, `"$name"` refers to something created earlier in the same plan.

## Cheat sheet

Output is JSON when piped (add `--format md|text` for humans). Errors: `{"error":{"code","message","hint"}}` on
stderr; exit 2 invalid, 3 not_found, 4 ambiguous (candidates listed), 5 readonly, 6 cycle, 7 conflict (e.g. `undo`
where everything changed later: nothing was undone). Search snippets mark matches as `⟦term⟧`.

```bash
lienzo boards                                   # all boards, tree order, card counts (+ folderId of top-level boards)
lienzo folders                                  # folders, tree order: path, folderCount, boardCount
lienzo tree [/Path] [--depth 2]                 # hierarchy (text: folders first, as in the sidebar); ↗ = reference cards
lienzo show /Path --format md [--depth 1]       # read a board (outline with ids)
lienzo ls /Path                                 # cards: id, kind, title, connections, column
lienzo cat <card>                               # one card + neighbors
lienzo search "words" [--board /Path] [--kind note]
lienzo neighbors <ref> [--depth 2] [--dir in|out|both]
lienzo backlinks <ref>                          # who points here (refs, [[wiki]], parent, arrows)
lienzo path <from> <to>                         # shortest route between two cards/boards

lienzo ls /                                     # the root boards (same as `boards` depth 0)

lienzo board new "Title" [--parent /Path]       # root board, or child board + its card in the parent
lienzo board new "Title" --folder /Folder/Path  # top-level board inside a folder (no board card)
lienzo folder new "Title" [--parent /Folder]    # folder at the root or inside another folder
lienzo folder rename /Folder "New title"
lienzo folder mv /Folder --parent </Other|/>    # cycles rejected (exit 6)
lienzo folder rm /Folder                        # folder + its folders + their boards (undoable, one batch)
lienzo board rename /Path "New title"
lienzo board rm /Path                           # board + sub-boards + their cards (undoable)
lienzo board permission /Path confirm           # free | confirm | readonly (agents may only tighten)
lienzo add note /Path $'Title\nbody' [--near <card> --dir below] [--color yellow] [--element sticky] [--font-size 48] [--in <column>]
lienzo add note /Path "- [ ] task"              # checklist (text starting with '-' is fine; or: -- "- [ ] task")
printf '%s\n' '- [ ] a' '- [ ] b' | lienzo add note /Path -   # long text from stdin
lienzo add link /Path https://… [--title t]     # preview fetched: title, summary, image or site icon (PDF page 1,
                                                # arXiv metadata); YouTube → playable video card with channel
lienzo add link /Path https://… --no-fetch      # card only (URL + site); fill it later with refresh
lienzo refresh <card>                           # fetch a link/video preview again (one batch; `updated` false if
                                                # the page could not be read — the card keeps its data; an image
                                                # that fails to download keeps the stored one). A preview takes
                                                # at most ~20 s; an unreachable host fails at once. A title
                                                # typed with `edit --title` survives refresh (--title "" undoes it)
lienzo add image /Path ./figure.png             # or an http(s) URL (≤ 5 MB, ≤ 134 megapixels)
lienzo add column /Path "To do"
lienzo add board /Path "Sub-topic"              # child board
lienzo link /Path --to "/Other#Card title"      # reference card
lienzo edit <card> [--text …] [--title …] [--url …] [--element …] [--font-size n|default] [--color …] [--w …] [--h n|auto]
                                                # --url: the old preview is cleared and the new page's is fetched
                                                # in the same batch (--no-fetch: leave it empty)
lienzo move <cards…> --near <card> | --to x,y | --by dx,dy | --in <column> | --out | --board <b>
lienzo connect <from> <to> --label "causes"
lienzo disconnect <connectionId> | <from> <to>
lienzo rm <cards…>                              # card connections go too
lienzo mv <board> --parent </Path|/>            # reparent (cycles rejected); '/' = root, outside any folder
lienzo mv <board> --folder /Folder              # into a folder (top-level, its board card leaves the parent)
lienzo layout /Path --mode tree [--items …]     # grid | tree | cluster
lienzo apply /Path -f plan.json [--dry-run] [--no-fetch]  # atomic multi-op plan (see below); link previews are
                                                # fetched after the ops and land in the same batch
lienzo import notes.md --as mindmap [--parent /Path]     # markdown → connected mind map (or --as notes)
lienzo import board.lienzo [--parent /Path] [--link-from /Path]   # .lienzo archive (+ ref card on --link-from)
lienzo export /Path --format md|json|lienzo [--with-children] [-o file]
lienzo activity [--board /Path] [--since <seq>] # recent batches and changes
lienzo batches --status pending
lienzo undo <batch>                             # later work is kept; conflicts reported (exit 7 if nothing undone)
                                                # several batches on the same cards: undo the newest first
lienzo discard <batch>                          # drop one of YOUR pending batches (accept is for the user only)
lienzo watch [/Path]                            # JSON line per change, until killed
lienzo open <board|card>                        # show it to the user in the app (lienzo:// deep link)
lienzo skill install [--dir ~/.claude/skills]   # (re)install this skill
```

Global options: `--intent "…"`, `--actor <name>` (default `agent:cli`; use your agent name, e.g. `claude`),
`--format json|md|text`, `--home <dir>` — before or after the subcommand. Before `export`, `--format` only sets how
the result is reported: the file's format comes from export's own `--format` or the `-o` extension.

## Plans (`lienzo apply <board> -f plan.json`)

`{"intent": "…", "ops": [ … ]}` or a bare array. Ops run in order in ONE transaction; any error rolls back
everything and names the op (`op #3 (connect): …`). Output: `{"batch","status","refs":{"name":"id"},"created":[…]}`.

| op | fields |
| --- | --- |
| `add` | `kind` note\|link\|video\|image\|column\|board\|ref, `element` (notes), `fontSize` (free text), `text`, `title`, `url`, `path` (image), `to` (ref), `color`, `w`; placement `x`+`y` \| `near`+`dir` \| `in` (column) + `index`; `board`; `ref` (name) |
| `edit` | `id`/`ids`, `text`, `title`, `url`, `summary`, `element`, `fontSize` (`null` = default), `color`, `x`, `y`, `w`, `h`, `in` |
| `move` | `id`/`ids` + `to:[x,y]` \| `by:[dx,dy]` \| `near`(+`dir`) \| `in` \| `out:true` \| `board` |
| `connect` | `from`, `to`, `label`, `color`, `style` (solid\|dashed\|dotted), `shape` (straight\|curved\|elbow) |
| `disconnect` / `rm` | `id` (or `from`+`to`) / `id`/`ids` |
| `link` | `to` (`<board>[#card]` or `$name`) → reference card; placement fields |
| `board_new` | `title`, `parent` (default plan board, `/` = root), `ref` (also defines `$name.card`) |
| `rename_board` / `layout` | `board`, `title` / `mode`, `items` |

Without placement, cards are auto-placed without overlapping. For maps, add the nodes, connect them, then finish
with `{"op":"layout","mode":"tree","items":["$a","$b",…]}` to arrange only your cards.

## Elements (`--element`, `"element"` in plans and MCP)

A note can be drawn as something else; its text, links, connections and columns work the same. `edit --element note`
turns it back into a plain card.
- `sticky` (sticky note, yellow unless `--color`), `text` (free text without a card, good for headings).
  Free text can be any size: `--font-size` / `"fontSize"` (8–400, default 18; 36–72 for a heading). A size alone
  makes free text; without `w` the width grows with the letters so it wraps the same. The user resizes it from its
  corner. Other elements have a fixed size and refuse `fontSize`; turning free text into another element drops it.
- Shapes: `rectangle` (step), `diamond` (decision), `pill` (start/end), `ellipse`, `parallelogram` (data), `hexagon`,
  `cylinder`, `cloud`.
- Systems, with an icon: `queue`, `topic`, `database`, `cache`, `storage`, `warehouse`, `server`, `service`, `function`,
  `worker`, `container`, `scheduler`, `gateway`, `load-balancer`, `webhook`, `firewall`, `auth`, `search`, `model`,
  `monitoring`, `email`, `notification`, `payment`, `document`, `browser`, `mobile`, `user`, `cdn`, `external`.

For an architecture diagram use one element per component with a short name (`{"op":"add","element":"queue","text":
"Orders","ref":"q"}`), connect them in the direction of the data, and finish with a `tree` layout. Keep plain notes for
anything longer than a couple of lines.

## Recipes

### 1. Brainstorm → map
1. `lienzo show <board> --format md` (or create: `lienzo board new "Topic" --parent /Area --intent "brainstorm"`).
2. Cluster the ideas into 3–6 themes. One yellow note per theme, one note per idea (purple for open questions,
   red for risks), arrows theme → idea with short verb labels.
3. Write it as one plan (see `examples/brainstorm-map.json`) and `lienzo apply <board> -f plan.json --intent "…"`.
4. If a theme has > 8 ideas, make it a child board (`board_new` with `ref`, then `add` with `"board": "$theme"`).
5. Report the board path and batch id; the user can undo it in one click.

Quick alternative for an outline: write markdown headings/bullets and `lienzo import outline.md --as mindmap
--parent /Area` (each heading/bullet → note, parent → child arrows, tree layout).

### 2. Paper / video → reference sheet
1. Create a child board for the source: `board_new` titled with the short source name.
2. Add the source itself: a `link` card (YouTube links become playable video cards) or `image` for figures. The
   preview (title, authors for arXiv, first page of a PDF, og:image) is fetched for you: give `title` only to
   override it. If a link card shows only its URL (offline, blocked site), `lienzo refresh <card>` later.
3. Add a column "Key points" with one note per claim, a green note for the conclusion, red notes for limitations,
   purple notes for open questions; connect evidence → claim.
4. Link it from where it is relevant: `{"op":"link","board":"/Reading list","to":"$sheet"}`.
5. See `examples/reference-sheet.json`.

### 3. Weekly board retro
1. `lienzo activity --board <board> --since <seq>` (or `--limit 50`) to see what changed this week and by whom;
   `lienzo batches --status pending` for batches still awaiting approval.
2. `lienzo show <board> --format md --depth 1` and `lienzo backlinks <board>` to see the current state.
3. Add a column "Semana <date>" with green notes (done / decided), red (blocked / risks), purple (questions for
   next week), each referencing the cards involved with `[[Board#Card]]` or `link` ref cards.
4. See `examples/weekly-retro.json`. Do not move or recolor existing cards.

## MCP

`claude mcp add lienzo -- lienzo mcp` exposes the same operations as tools (`list_boards`, `read_board`,
`add_items`, `apply_plan`, `refresh_link`, `neighbors`, `find_path`, …); each tool call is one undoable batch recorded as
`agent:<client name>` (link previews included). `lienzo mcp --no-fetch` never fetches previews. Boards are also
resources `lienzo://board/<id>` (markdown).

"""#),
        ("examples/brainstorm-map.json", #"""
{
  "intent": "brainstorm: launch ideas as a map",
  "ops": [
    {"op": "add", "ref": "goal", "text": "Launch Q1\nGoal: 1,000 paying users", "color": "green"},

    {"op": "add", "ref": "acq", "text": "Acquisition", "color": "yellow", "near": "$goal", "dir": "right"},
    {"op": "add", "ref": "acq1", "text": "Launch on Product Hunt", "near": "$acq", "dir": "right"},
    {"op": "add", "ref": "acq2", "text": "Weekly newsletter", "near": "$acq1", "dir": "below"},
    {"op": "connect", "from": "$goal", "to": "$acq", "label": "needs"},
    {"op": "connect", "from": "$acq", "to": "$acq1"},
    {"op": "connect", "from": "$acq", "to": "$acq2"},

    {"op": "add", "ref": "prod", "text": "Product", "color": "yellow", "near": "$acq", "dir": "below"},
    {"op": "add", "ref": "prod1", "text": "Onboarding in 3 steps", "near": "$prod", "dir": "right"},
    {"op": "add", "ref": "risk", "text": "Risk: sync bugs\nBeta testers report duplicated cards", "color": "red", "near": "$prod1", "dir": "below"},
    {"op": "add", "ref": "q", "text": "Free tier or trial?", "color": "purple", "near": "$risk", "dir": "below"},
    {"op": "connect", "from": "$goal", "to": "$prod", "label": "needs"},
    {"op": "connect", "from": "$prod", "to": "$prod1"},
    {"op": "connect", "from": "$risk", "to": "$prod1", "label": "threatens"},
    {"op": "connect", "from": "$q", "to": "$goal", "label": "open question"},

    {"op": "layout", "mode": "tree", "items": ["$goal", "$acq", "$acq1", "$acq2", "$prod", "$prod1", "$risk", "$q"]}
  ]
}

"""#),
        ("examples/reference-sheet.json", #"""
{
  "intent": "reference sheet for a talk",
  "ops": [
    {"op": "board_new", "ref": "sheet", "title": "Talk - Inventing on Principle", "color": "blue"},

    {"op": "add", "board": "$sheet", "ref": "src", "kind": "video", "url": "https://www.youtube.com/watch?v=PUv66718DII",
     "title": "Bret Victor - Inventing on Principle", "x": 0, "y": 0},
    {"op": "add", "board": "$sheet", "ref": "thesis", "text": "Thesis\nCreators need an immediate connection to what they create", "color": "green", "near": "$src", "dir": "right"},

    {"op": "add", "board": "$sheet", "ref": "points", "kind": "column", "title": "Key points", "near": "$thesis", "dir": "right"},
    {"op": "add", "board": "$sheet", "ref": "p1", "in": "$points", "text": "Live coding demo\nChanging code updates the picture instantly"},
    {"op": "add", "board": "$sheet", "ref": "p2", "in": "$points", "text": "Time-travel debugging\nSee every state of the algorithm at once"},
    {"op": "add", "board": "$sheet", "ref": "p3", "in": "$points", "text": "A guiding principle\nFind a cause and fight for it"},

    {"op": "add", "board": "$sheet", "ref": "lim", "text": "Limitation\nDemos are hand-built; no general tooling shown", "color": "red", "near": "$src", "dir": "below"},
    {"op": "add", "board": "$sheet", "ref": "q", "text": "How would this apply to our editor?", "color": "purple", "near": "$lim", "dir": "right"},

    {"op": "connect", "from": "$src", "to": "$thesis", "label": "argues"},
    {"op": "connect", "from": "$thesis", "to": "$points", "label": "supported by"},
    {"op": "connect", "from": "$lim", "to": "$thesis", "label": "weakens"}
  ]
}

"""#),
        ("examples/weekly-retro.json", #"""
{
  "intent": "weekly retro: week 49",
  "ops": [
    {"op": "add", "ref": "week", "kind": "column", "title": "Week 49 retro", "color": "blue"},
    {"op": "add", "in": "$week", "ref": "done1", "text": "Done: onboarding shipped\n3 steps instead of 7", "color": "green"},
    {"op": "add", "in": "$week", "ref": "dec1", "text": "Decided: free tier with 3 boards", "color": "green"},
    {"op": "add", "in": "$week", "ref": "block1", "text": "Blocked: payment provider review\nWaiting since Tuesday", "color": "red"},
    {"op": "add", "in": "$week", "ref": "q1", "text": "Do we need a team plan for launch?", "color": "purple"},

    {"op": "add", "ref": "next", "text": "Next week\n- [ ] Follow up payment review\n- [ ] Draft pricing page\n- [ ] Interview 5 users", "color": "yellow", "near": "$week", "dir": "right"},
    {"op": "connect", "from": "$block1", "to": "$next", "label": "carry over"},
    {"op": "connect", "from": "$q1", "to": "$next", "label": "decide"}
  ]
}

"""#),
    ]
}
