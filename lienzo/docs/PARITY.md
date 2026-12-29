# Feature parity

Rule (`AGENTS.md`): a feature for people ships on Mac, iPad, Android and web in the same release. This file lists the
known gaps, found by reading the code of 0.3.0. Remove a row when its gap is closed; add one when a gap is accepted.

## Gaps

| Feature | Mac | iPad | Android | Web |
| --- | --- | --- | --- | --- |
| Tidy arrows («Ordenar flechas») | yes | yes | no (needs the router in the core) | no (needs the router in the core) |
| Arrow form (straight, curved, with vertices) and dragging its bends | yes | yes | yes | no |
| Arrow color and line style | no | no | no | yes |
| Arrow with no stored form | straight | straight | drawn curved | straight |
| Selecting several cards, «Seleccionar todo» | yes | yes | no | yes |
| Redo, forward | yes | yes | no | yes |
| Minimap, board map, zoom control | yes | yes | no | yes |
| Quick palette, search in this board only | yes | yes | no | yes |
| Export as Markdown or JSON, leaving sub-boards out | yes | yes | no | yes |
| Paste as notes, drop content from other apps | yes | yes | no | yes |
| Hardware keyboard shortcuts | yes | yes | no | yes |
| Copy or cut the content of cards | no | no | no | yes |
| «Traer al frente», moving a board to another parent | no | no | no | yes |
| Trash with everything deleted on this device | no | no | no | yes |
| Editing the URL of a link, picking the target of a reference | no | no | yes | no |
| Undoing only the agent's cards of an import | no | no | yes | no |
| Saving the image of a card | yes | yes | no | yes |

## Not possible or decided

- CLI and MCP server: Mac only. Share target: iPad and Android.
- Sync between devices: not on the web, whose library lives in the browser.
