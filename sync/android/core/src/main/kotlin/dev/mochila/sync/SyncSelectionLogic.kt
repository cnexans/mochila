package dev.mochila.sync

/**
 * Tree rules of «Qué sincronizar», twin of Apple's `SyncSelectionLogic` (MochilaSyncUI/SyncUIModel.swift): a folder or
 * board covers its subtree; unticking a document inside a selected folder narrows the folder to its ticked documents;
 * nested selections count once.
 */
object SyncSelectionLogic {
    data class Entry(val item: SyncSelectionItem, val depth: Int)

    /** Items in tree order (parents before children, siblings in the given order), with their depth. */
    fun ordered(items: List<SyncSelectionItem>): List<Entry> {
        val ids = items.map { it.id }.toSet()
        val out = mutableListOf<Entry>()
        val seen = mutableSetOf<WireUuid>()
        fun visit(parent: WireUuid?, depth: Int) {
            for (item in items) {
                val here = item.parent == parent || (parent == null && item.parent != null && item.parent !in ids)
                if (!here || !seen.add(item.id)) continue
                out += Entry(item, depth)
                visit(item.id, depth + 1)
            }
        }
        visit(null, 0)
        // A parent cycle (never produced by the adapters) would hide its items: show them at the top level instead.
        for (item in items) if (seen.add(item.id)) { out += Entry(item, 0); visit(item.id, 1) }
        return out
    }

    /** As Apple: the direct children first, then each child's subtree (a parent cycle is cut). */
    fun descendants(id: WireUuid, items: List<SyncSelectionItem>): List<SyncSelectionItem> {
        val seen = mutableSetOf(id)
        fun visit(parent: WireUuid): List<SyncSelectionItem> {
            val children = items.filter { it.parent == parent && seen.add(it.id) }
            return children + children.flatMap { visit(it.id) }
        }
        return visit(id)
    }

    fun ancestors(id: WireUuid, items: List<SyncSelectionItem>): List<SyncSelectionItem> {
        val byId = items.associateBy { it.id }
        return generateSequence(byId[id]?.parent?.let { byId[it] }) { p -> p.parent?.let { byId[it] } }.take(64).toList()
    }

    /** The items whose `selected` must flip when the user toggles [id]. */
    fun toggles(id: WireUuid, items: List<SyncSelectionItem>): List<WireUuid> {
        val item = items.firstOrNull { it.id == id } ?: return emptyList()
        val target = !item.selected
        val flips = mutableListOf(id)
        flips += descendants(id, items).filter { it.selected != target }.map { it.id }
        if (!target) flips += ancestors(id, items).filter { it.selected }.map { it.id }
        return flips
    }

    fun allSelected(items: List<SyncSelectionItem>): Boolean = items.isNotEmpty() && items.all { it.selected }

    /** «Seleccionar todo»: select everything, or clear everything when all is selected. */
    fun togglesForAll(items: List<SyncSelectionItem>): List<WireUuid> {
        val target = !allSelected(items)
        return items.filter { it.selected != target }.map { it.id }
    }

    /** Selected items not covered by a selected ancestor (what the scope sentence and a grant name). */
    fun roots(items: List<SyncSelectionItem>): List<SyncSelectionItem> =
        items.filter { s -> s.selected && ancestors(s.id, items).none { it.selected } }
}
