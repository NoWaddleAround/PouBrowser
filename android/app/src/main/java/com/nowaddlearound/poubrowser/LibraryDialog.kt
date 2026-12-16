package com.nowaddlearound.poubrowser

import android.app.Activity
import android.app.AlertDialog
import android.app.Dialog
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Color
import android.text.Editable
import android.text.InputType
import android.text.TextUtils
import android.text.TextWatcher
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.widget.BaseAdapter
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ListView
import android.widget.PopupMenu
import android.widget.TextView
import android.widget.Toast
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat

internal class LibraryDialog(
    private val activity: Activity,
    private val session: BrowserSession,
    private val library: Library,
    private val iconCache: SiteIconCache,
    private val onOpenUrl: (String) -> Unit,
    private val onImportBookmarksHtml: () -> Unit,
    private val onImportChromiumBookmarks: () -> Unit,
    private val onImportChromiumHistory: () -> Unit,
    private val onExportBookmarksHtml: () -> Unit,
) {
    private sealed class RowItem {
        data class Folder(val name: String, val path: List<String>, val count: Int) : RowItem()
        data class Bookmark(val page: Page) : RowItem()
        data class Visit(val page: Page) : RowItem()
    }

    private var dialog: Dialog? = null
    private var activeTab = 0
    private var currentFolder: List<String> = emptyList()
    private var query = ""
    private var rows: List<RowItem> = emptyList()
    private val adapter = LibraryAdapter()

    private var bookmarksTabBtn: TextView? = null
    private var historyTabBtn: TextView? = null
    private var folderBar: LinearLayout? = null
    private var folderLabel: TextView? = null
    private var emptyView: TextView? = null
    private var listView: ListView? = null

    fun show(initialTab: Int = 0) {
        dismiss()
        val allowHistory = session.canViewHistory
        activeTab = if (allowHistory && initialTab == 1) 1 else 0
        currentFolder = emptyList()
        query = ""

        val root = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(activity.getColor(R.color.surface))
        }
        ViewCompat.setOnApplyWindowInsetsListener(root) { view, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.ime())
            view.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }

        // Header
        val header = LinearLayout(activity).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(activity.dp(8), activity.dp(8), activity.dp(8), activity.dp(8))
            addView(
                activity.icon(R.drawable.ic_close, L("Schließen", "Close")) { dismiss() },
                LinearLayout.LayoutParams(activity.dp(48), activity.dp(48)),
            )
            val title = if (allowHistory) L("Bibliothek", "Library") else L("Lesezeichen", "Bookmarks")
            addView(
                activity.label(title, 22f, R.color.ink, bold = true).apply {
                    setPadding(activity.dp(8), 0, 0, 0)
                },
                LinearLayout.LayoutParams(0, -2, 1f),
            )
            addView(
                activity.icon(R.drawable.ic_settings, L("Weitere Optionen", "More options")) { anchor ->
                    showOverflowMenu(anchor, allowHistory)
                },
                LinearLayout.LayoutParams(activity.dp(48), activity.dp(48)),
            )
        }
        root.addView(header, LinearLayout.LayoutParams(-1, -2))

        // Segmented tabs (hidden if history is not allowed in private/popup mode)
        if (allowHistory) {
            val segmentWrap = LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                background = activity.rounded(activity.getColor(R.color.field), 12)
                setPadding(activity.dp(4), activity.dp(4), activity.dp(4), activity.dp(4))
            }
            val bmBtn = makeSegmentButton(L("Lesezeichen", "Bookmarks")) { selectTab(0) }
            val histBtn = makeSegmentButton(L("Chronik", "History")) { selectTab(1) }
            bookmarksTabBtn = bmBtn
            historyTabBtn = histBtn
            segmentWrap.addView(bmBtn, LinearLayout.LayoutParams(0, activity.dp(48), 1f))
            segmentWrap.addView(histBtn, LinearLayout.LayoutParams(0, activity.dp(48), 1f))
            root.addView(segmentWrap, LinearLayout.LayoutParams(-1, -2).apply {
                setMargins(activity.dp(16), 0, activity.dp(16), activity.dp(10))
            })
        } else {
            bookmarksTabBtn = null
            historyTabBtn = null
        }

        // Live search bar
        val search = EditText(activity).apply {
            background = activity.rounded(activity.getColor(R.color.field), 12)
            hint = L("Suchen …", "Search …")
            textSize = 15f
            setHintTextColor(activity.getColor(R.color.muted))
            setTextColor(activity.getColor(R.color.ink))
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            imeOptions = EditorInfo.IME_ACTION_SEARCH or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
            setSingleLine(true)
            minHeight = activity.dp(48)
            minimumHeight = activity.dp(48)
            setPadding(activity.dp(16), 0, activity.dp(16), 0)
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) = Unit
                override fun afterTextChanged(s: Editable?) {
                    query = s?.toString()?.trim().orEmpty()
                    refresh()
                }
            })
        }
        root.addView(search, LinearLayout.LayoutParams(-1, -2).apply {
            setMargins(activity.dp(16), 0, activity.dp(16), activity.dp(8))
        })

        // Folder breadcrumb bar (shown when inside a bookmark folder and not searching)
        val fLabel = activity.label("", 14f, R.color.ink, bold = true).apply {
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.START
        }
        folderLabel = fLabel
        val fBar = LinearLayout(activity).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(activity.dp(8), 0, activity.dp(16), activity.dp(4))
            visibility = View.GONE
            addView(
                activity.icon(R.drawable.ic_back, L("Übergeordneter Ordner", "Parent folder")) {
                    if (currentFolder.isNotEmpty()) {
                        currentFolder = currentFolder.dropLast(1)
                        refresh()
                    }
                },
                LinearLayout.LayoutParams(activity.dp(48), activity.dp(48)),
            )
            addView(fLabel, LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = activity.dp(4) })
        }
        folderBar = fBar
        root.addView(fBar, LinearLayout.LayoutParams(-1, -2))

        // List + Empty state
        val body = FrameLayout(activity)
        val list = ListView(activity).apply {
            divider = android.graphics.drawable.ColorDrawable(activity.getColor(R.color.line))
            dividerHeight = activity.dp(1)
            clipToPadding = false
            setPadding(0, 0, 0, activity.dp(16))
            adapter = this@LibraryDialog.adapter
            setOnItemClickListener { _, _, position, _ ->
                when (val item = rows.getOrNull(position)) {
                    is RowItem.Folder -> {
                        currentFolder = item.path
                        refresh()
                    }
                    is RowItem.Bookmark -> {
                        dismiss()
                        onOpenUrl(item.page.url)
                    }
                    is RowItem.Visit -> {
                        dismiss()
                        onOpenUrl(item.page.url)
                    }
                    null -> Unit
                }
            }
        }
        listView = list

        val empty = activity.label("", 15f, R.color.muted).center().apply {
            setPadding(activity.dp(24), activity.dp(32), activity.dp(24), activity.dp(32))
            visibility = View.GONE
        }
        emptyView = empty

        body.addView(list, FrameLayout.LayoutParams(-1, -1))
        body.addView(empty, FrameLayout.LayoutParams(-1, -2, Gravity.CENTER))
        root.addView(body, LinearLayout.LayoutParams(-1, 0, 1f))

        val d = Dialog(activity, R.style.Theme_PouBrowser).apply {
            setContentView(root)
            window?.setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
            if (session.current.isPrivate) {
                window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
            }
            setOnDismissListener {
                if (dialog === this) dialog = null
            }
        }
        dialog = d
        updateSegmentStyle()
        refresh()
        d.show()
    }

    fun dismiss() {
        dialog?.dismiss()
        dialog = null
    }

    private fun makeSegmentButton(text: String, onClick: () -> Unit): TextView =
        activity.label(text, 15f, R.color.ink, bold = true).center().apply {
            minHeight = activity.dp(48)
            minimumHeight = activity.dp(48)
            isClickable = true
            isFocusable = true
            setOnClickListener { onClick() }
        }

    private fun selectTab(index: Int) {
        if (index == 1 && !session.canViewHistory) return
        if (activeTab == index) return
        activeTab = index
        updateSegmentStyle()
        refresh()
    }

    private fun updateSegmentStyle() {
        val activeBg = activity.rounded(activity.getColor(R.color.panel), 10)
        bookmarksTabBtn?.apply {
            background = if (activeTab == 0) activeBg else null
            setTextColor(activity.getColor(if (activeTab == 0) R.color.accent else R.color.muted))
        }
        historyTabBtn?.apply {
            background = if (activeTab == 1) activeBg else null
            setTextColor(activity.getColor(if (activeTab == 1) R.color.accent else R.color.muted))
        }
    }

    private fun showOverflowMenu(anchor: View, allowHistory: Boolean) {
        PopupMenu(activity, anchor).apply {
            menu.add(0, 1, 0, L("Lesezeichen importieren (HTML) …", "Import bookmarks (HTML) …"))
            menu.add(0, 2, 0, L("Chromium-Lesezeichen importieren …", "Import Chromium bookmarks …"))
            if (allowHistory) {
                menu.add(0, 3, 0, L("Chromium-Chronik importieren …", "Import Chromium history …"))
            }
            menu.add(0, 4, 0, L("Lesezeichen exportieren (HTML) …", "Export bookmarks (HTML) …")).apply {
                isEnabled = library.bookmarks.isNotEmpty() || library.bookmarkCollection.folders.isNotEmpty()
            }
            setOnMenuItemClickListener { item ->
                dismiss()
                when (item.itemId) {
                    1 -> onImportBookmarksHtml()
                    2 -> onImportChromiumBookmarks()
                    3 -> if (allowHistory) onImportChromiumHistory()
                    4 -> onExportBookmarksHtml()
                }
                true
            }
            show()
        }
    }

    private fun refresh() {
        val allowHistory = session.canViewHistory
        if (!allowHistory && activeTab == 1) activeTab = 0

        if (activeTab == 0) {
            val collection = library.bookmarkCollection
            if (!collection.containsFolder(currentFolder)) currentFolder = emptyList()
            val showFolderBar = query.isEmpty() && currentFolder.isNotEmpty()
            folderBar?.visibility = if (showFolderBar) View.VISIBLE else View.GONE
            if (showFolderBar) {
                folderLabel?.text = currentFolder.joinToString(" › ")
            }
            rows = if (query.isNotEmpty()) {
                collection.pages
                    .filter { it.matchesLibrarySearch(query) }
                    .map { RowItem.Bookmark(it) }
            } else {
                val childFolders = collection.children(currentFolder).map { name ->
                    val path = currentFolder + name
                    val count = collection.pages.count { page ->
                        page.folder.size >= path.size && path.indices.all { page.folder[it] == path[it] }
                    }
                    RowItem.Folder(name, path, count)
                }
                val pages = collection.pages
                    .filter { it.folder == currentFolder }
                    .map { RowItem.Bookmark(it) }
                childFolders + pages
            }
        } else {
            folderBar?.visibility = View.GONE
            rows = library.history
                .let { list -> if (query.isEmpty()) list else list.filter { it.matchesLibrarySearch(query) } }
                .map { RowItem.Visit(it) }
        }

        adapter.notifyDataSetChanged()
        val isEmpty = rows.isEmpty()
        listView?.visibility = if (isEmpty) View.GONE else View.VISIBLE
        emptyView?.apply {
            visibility = if (isEmpty) View.VISIBLE else View.GONE
            text = when {
                query.isNotEmpty() -> L("Keine Treffer für „$query“.", "No matches for \"$query\".")
                activeTab == 1 -> L("Noch keine Chronik.", "No history yet.")
                currentFolder.isNotEmpty() -> L("Dieser Ordner ist leer.", "This folder is empty.")
                else -> L("Noch keine Lesezeichen.", "No bookmarks yet.")
            }
        }
    }

    private fun confirmRemoveBookmark(page: Page) {
        AlertDialog.Builder(activity)
            .setTitle(L("Lesezeichen entfernen?", "Remove bookmark?"))
            .setMessage(page.title.ifBlank { page.url })
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .setPositiveButton(L("Entfernen", "Remove")) { _, _ ->
                library.removeBookmark(page.url)
                refresh()
                Toast.makeText(activity, L("Lesezeichen entfernt", "Bookmark removed"), Toast.LENGTH_SHORT).show()
            }
            .show()
    }

    private fun isNightMode(): Boolean =
        (activity.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES

    private inner class LibraryAdapter : BaseAdapter() {
        override fun getCount(): Int = rows.size
        override fun getItem(position: Int): RowItem = rows[position]
        override fun getItemId(position: Int): Long = position.toLong()

        override fun getView(position: Int, convertView: View?, parent: ViewGroup): View {
            val holder = (convertView?.tag as? RowHolder) ?: createRowHolder()
            val item = getItem(position)
            val night = isNightMode()

            when (item) {
                is RowItem.Folder -> {
                    holder.iconFrame.background = null
                    holder.iconFrame.setPadding(0, 0, 0, 0)
                    holder.icon.setImageResource(R.drawable.ic_book)
                    holder.icon.imageTintList = ColorStateList.valueOf(activity.getColor(R.color.accent))
                    holder.title.text = item.name
                    holder.subtitle.text = L("${item.count} Einträge", "${item.count} items")
                    holder.subtitle.fontFeatureSettings = "tnum"
                    holder.deleteBtn.visibility = View.GONE
                }
                is RowItem.Bookmark -> {
                    bindPage(holder, item.page, R.drawable.ic_star, night, showFolder = query.isNotEmpty())
                    holder.deleteBtn.visibility = View.VISIBLE
                    holder.deleteBtn.contentDescription = L(
                        "Lesezeichen „${item.page.title.ifBlank { item.page.url }}“ entfernen",
                        "Remove bookmark \"${item.page.title.ifBlank { item.page.url }}\"",
                    )
                    holder.deleteBtn.setOnClickListener { confirmRemoveBookmark(item.page) }
                }
                is RowItem.Visit -> {
                    bindPage(holder, item.page, R.drawable.ic_globe, night, showFolder = false)
                    holder.deleteBtn.visibility = View.VISIBLE
                    holder.deleteBtn.contentDescription = L(
                        "Eintrag „${item.page.title.ifBlank { item.page.url }}“ löschen",
                        "Delete visit \"${item.page.title.ifBlank { item.page.url }}\"",
                    )
                    holder.deleteBtn.setOnClickListener {
                        library.removeVisit(item.page.url)
                        refresh()
                        Toast.makeText(activity, L("Eintrag gelöscht", "Entry deleted"), Toast.LENGTH_SHORT).show()
                    }
                }
            }
            return holder.root
        }

        private fun bindPage(
            holder: RowHolder,
            page: Page,
            fallbackRes: Int,
            night: Boolean,
            showFolder: Boolean,
        ) {
            val bitmap = iconCache.get(page.url)
            if (bitmap != null) {
                holder.icon.imageTintList = null
                holder.icon.setImageBitmap(bitmap)
                if (night && iconCache.isDark(page.url)) {
                    holder.iconFrame.background = activity.rounded(Color.parseColor("#E8ECE8"), 4)
                    val pad = activity.dp(2)
                    holder.iconFrame.setPadding(pad, pad, pad, pad)
                } else {
                    holder.iconFrame.background = null
                    holder.iconFrame.setPadding(0, 0, 0, 0)
                }
            } else {
                holder.iconFrame.background = null
                holder.iconFrame.setPadding(0, 0, 0, 0)
                holder.icon.setImageResource(fallbackRes)
                holder.icon.imageTintList = ColorStateList.valueOf(activity.getColor(R.color.muted))
            }
            holder.title.text = page.title.ifBlank { page.url }
            val folderPrefix = if (showFolder && page.folder.isNotEmpty()) {
                page.folder.joinToString(" › ") + " · "
            } else {
                ""
            }
            holder.subtitle.text = folderPrefix + page.url
            holder.subtitle.fontFeatureSettings = null
        }

        private fun createRowHolder(): RowHolder {
            val icon = ImageView(activity).apply {
                scaleType = ImageView.ScaleType.FIT_CENTER
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            }
            val iconFrame = FrameLayout(activity).apply {
                addView(icon, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
            }
            val title = activity.label("", 15f, R.color.ink, bold = false).apply {
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
            }
            val subtitle = activity.label("", 12f, R.color.muted).apply {
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
            }
            val textCol = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                addView(title)
                addView(subtitle)
            }
            val deleteBtn = activity.icon(R.drawable.ic_close, L("Entfernen", "Remove")) {}.apply {
                imageTintList = ColorStateList.valueOf(activity.getColor(R.color.muted))
                isFocusable = false
                isFocusableInTouchMode = false
            }
            val root = LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                minimumHeight = activity.dp(56)
                setPadding(activity.dp(16), activity.dp(8), activity.dp(8), activity.dp(8))
                addView(iconFrame, LinearLayout.LayoutParams(activity.dp(28), activity.dp(28)).apply {
                    marginEnd = activity.dp(12)
                })
                addView(textCol, LinearLayout.LayoutParams(0, -2, 1f).apply {
                    marginEnd = activity.dp(4)
                })
                addView(deleteBtn, LinearLayout.LayoutParams(activity.dp(48), activity.dp(48)))
            }
            val holder = RowHolder(root, iconFrame, icon, title, subtitle, deleteBtn)
            root.tag = holder
            return holder
        }
    }

    private class RowHolder(
        val root: LinearLayout,
        val iconFrame: FrameLayout,
        val icon: ImageView,
        val title: TextView,
        val subtitle: TextView,
        val deleteBtn: View,
    )
}
