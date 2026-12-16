package com.nowaddlearound.poubrowser

import android.app.AlertDialog
import android.content.ClipData
import android.content.Context
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.drawable.InsetDrawable
import android.text.Editable
import android.text.InputFilter
import android.text.InputType
import android.text.TextWatcher
import android.text.TextUtils
import android.view.Gravity
import android.view.DragEvent
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.BaseAdapter
import android.widget.FrameLayout
import android.widget.GridView
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.PopupMenu
import android.widget.Toast
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature

internal class TabOverview(
    context: Context,
    private val session: BrowserSession,
    private val onSelect: (BrowserSession.Tab) -> Unit,
    private val onClose: (BrowserSession.Tab) -> Unit,
    onNew: (String?) -> Unit,
    onReopen: () -> Unit,
    onDone: () -> Unit,
    private val iconCache: SiteIconCache? = null,
    private val onOpenTabShares: (() -> Unit)? = null,
    private val onOpenSplit: ((BrowserSession.Tab) -> Unit)? = null,
) : LinearLayout(context) {
    private val items = Cards()
    private class TabDrag(val tab: BrowserSession.Tab)
    private val header = context.label("Tabs", 32f, bold = true)
    private val reopenButton = context.actionLabel(L("Geschlossen", "Closed"), action = onReopen)
        .leadingIcon(R.drawable.ic_reopen).apply { contentDescription = L("Kürzlich geschlossene Tabs", "Recently Closed Tabs") }
    private val duplicatesButton = context.actionLabel(L("Duplikate schließen", "Close duplicates")) {
        val closedCount = session.closeDuplicateTabs()
        refresh()
        if (closedCount > 0) {
            Toast.makeText(
                context,
                L("$closedCount Duplikate geschlossen", "$closedCount duplicates closed"),
                Toast.LENGTH_SHORT,
            ).show()
        }
    }.apply {
        fontFeatureSettings = "tnum"
        visibility = GONE
    }
    private val tabSharesButton = context.actionLabel(L("Tab-Freigaben", "Tab shares")) {
        onOpenTabShares?.invoke()
    }.leadingIcon(R.drawable.ic_share).apply {
        visibility = if (onOpenTabShares != null) VISIBLE else GONE
    }
    private val utilityRow = HorizontalScrollView(context).apply {
        isHorizontalScrollBarEnabled = false
        val strip = LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(context.dp(16), 0, context.dp(16), context.dp(8))
            addView(duplicatesButton, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
                marginEnd = context.dp(8)
            })
            addView(tabSharesButton, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
                marginEnd = context.dp(8)
            })
            addView(reopenButton, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
        }
        addView(strip)
        visibility = GONE
    }
    private val grid = GridView(context)
    private val groupChips = LinearLayout(context)
    private val groupStrip = HorizontalScrollView(context).apply {
        isHorizontalScrollBarEnabled = false
        isFillViewport = false
        addView(groupChips)
    }
    private val groupOptions = context.icon(R.drawable.ic_settings, L("Gruppeneinstellungen", "Group options"), ::showGroupOptions)
    private var selectedGroup: String? = null
    private var renderedGroups = emptyList<TabGroup>()
    private var renderedSelection: String? = null
    private val groupRow = LinearLayout(context).apply {
        gravity = Gravity.CENTER_VERTICAL
        setPadding(context.dp(16), 0, context.dp(12), context.dp(4))
        addView(groupStrip, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        addView(groupOptions, LayoutParams(context.dp(48), context.dp(48)))
        visibility = GONE
    }
    /** The tabs whose title or address contain the search text, in tab order. */
    private var shown = session.tabs
    private val search = EditText(context).apply {
        background = context.rounded(context.getColor(R.color.field), 12)
        hint = L("Tabs suchen", "Search tabs")
        textSize = 15f
        setHintTextColor(context.getColor(R.color.muted))
        setTextColor(context.getColor(R.color.ink))
        inputType = InputType.TYPE_CLASS_TEXT
        imeOptions = EditorInfo.IME_ACTION_DONE or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
        setSingleLine(true)
        minHeight = context.dp(48)
        minimumHeight = context.dp(48)
        setPadding(context.dp(14), 0, context.dp(14), 0)
        setOnEditorActionListener { _, action, event ->
            val enter = event?.keyCode == android.view.KeyEvent.KEYCODE_ENTER &&
                event.action == android.view.KeyEvent.ACTION_DOWN && event.hasNoModifiers()
            val match = shown.firstOrNull()
            if ((event == null && action == EditorInfo.IME_ACTION_DONE || enter) && text.isNotBlank() && match != null) {
                onSelect(match)
                true
            } else false
        }
        addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(text: CharSequence?, start: Int, count: Int, after: Int) = Unit
            override fun onTextChanged(text: CharSequence?, start: Int, before: Int, count: Int) = Unit
            override fun afterTextChanged(text: Editable?) = filter()
        })
    }

    init {
        orientation = VERTICAL
        setBackgroundColor(context.getColor(R.color.surface))
        val top = LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(context.dp(20), context.dp(8), context.dp(16), context.dp(10))
            addView(header, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
            addView(context.actionLabel(L("Fertig", "Done"), action = onDone))
        }
        addView(top, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        addView(utilityRow, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        addView(search, LayoutParams(LayoutParams.MATCH_PARENT, context.dp(48)).apply {
            setMargins(context.dp(16), 0, context.dp(16), context.dp(10))
        })
        addView(groupRow, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))

        grid.apply {
            numColumns = if (resources.configuration.fontScale >= 1.5f) 1 else GridView.AUTO_FIT
            columnWidth = context.dp(146)
            stretchMode = GridView.STRETCH_COLUMN_WIDTH
            horizontalSpacing = context.dp(12)
            verticalSpacing = context.dp(14)
            clipToPadding = false
            setPadding(context.dp(16), context.dp(4), context.dp(16), context.dp(16))
            adapter = items
            setOnDragListener { _, event ->
                val moving = (event.localState as? TabDrag)?.tab ?: return@setOnDragListener false
                if (event.action == DragEvent.ACTION_DROP) {
                    val target = shown.getOrNull(pointToPosition(event.x.toInt(), event.y.toInt()))
                    val moved = target != null && session.moveTab(moving, target)
                    if (moved) post { refresh() }
                    moved
                } else true
            }
        }
        addView(grid, LayoutParams(LayoutParams.MATCH_PARENT, 0, 1f))

        val footer = FrameLayout(context).apply { setBackgroundColor(context.getColor(R.color.panel)) }
        val newTab = context.actionLabel(L("Neuer Tab", "New tab"), primary = true) { onNew(selectedGroup) }
            .leadingIcon(R.drawable.ic_add)
        footer.addView(newTab, FrameLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT, Gravity.CENTER).apply {
            setMargins(0, context.dp(10), 0, context.dp(10))
        })
        addView(footer, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
    }

    fun refresh(showCurrent: Boolean = false) {
        val dupCount = session.duplicateTabs().size
        duplicatesButton.visibility = if (dupCount > 0) VISIBLE else GONE
        if (dupCount > 0) {
            duplicatesButton.text = L("Duplikate schließen ($dupCount)", "Close duplicates ($dupCount)")
        }
        tabSharesButton.visibility = if (onOpenTabShares != null) VISIBLE else GONE
        reopenButton.visibility = if (session.hasClosedTabs) VISIBLE else GONE
        utilityRow.visibility =
            if (dupCount > 0 || onOpenTabShares != null || session.hasClosedTabs) VISIBLE else GONE
        if (showCurrent) selectedGroup = session.current.groupId
        if (selectedGroup != null && session.tabGroups.none { it.id == selectedGroup }) selectedGroup = null
        renderGroups()
        if (showCurrent && search.text.isNotEmpty()) search.text.clear() else filter()
        if (showCurrent) shown.indexOf(session.current).takeIf { it >= 0 }?.let(grid::setSelection)
    }

    private fun filter() {
        val text = search.text.toString().trim()
        val groups = session.tabGroups.associateBy(TabGroup::id)
        shown = session.tabs.filter { tab ->
            (selectedGroup == null || tab.groupId == selectedGroup) &&
                (text.isEmpty() || tab.label.contains(text, ignoreCase = true) ||
                    tab.address?.toString()?.contains(text, ignoreCase = true) == true ||
                    groups[tab.groupId]?.name?.contains(text, ignoreCase = true) == true)
        }
        items.notifyDataSetChanged()
    }

    private fun renderGroups() {
        val groups = session.tabGroups
        if (groups == renderedGroups && selectedGroup == renderedSelection) return
        renderedGroups = groups
        renderedSelection = selectedGroup
        groupRow.visibility = if (groups.isEmpty()) GONE else VISIBLE
        groupOptions.visibility = if (selectedGroup == null) GONE else VISIBLE
        groupChips.removeAllViews()
        addGroupChip(null, L("Alle Tabs", "All tabs"))
        for (group in groups) addGroupChip(group.id, group.name)
    }

    private fun addGroupChip(id: String?, name: String) {
        val chip = context.actionLabel(name, primary = id == selectedGroup) {
            selectedGroup = id
            refresh()
            grid.setSelection(0)
        }.apply {
            isSelected = id == selectedGroup
            maxLines = 1
            maxWidth = context.dp(220)
            ellipsize = TextUtils.TruncateAt.END
        }
        groupChips.addView(chip, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
            marginEnd = context.dp(6)
        })
    }

    private fun showGroupOptions(anchor: View) {
        val group = session.tabGroups.firstOrNull { it.id == selectedGroup } ?: return
        PopupMenu(context, anchor).apply {
            menu.add(L("Umbenennen …", "Rename …")).setOnMenuItemClickListener {
                editGroupName(L("Gruppe umbenennen", "Rename group"), group.name) { session.renameGroup(group.id, it) }
                true
            }
            menu.add(L("Gruppe auflösen", "Ungroup tabs")).setOnMenuItemClickListener {
                session.ungroup(group.id)
                refresh()
                true
            }
            show()
        }
    }

    private fun canMuteTab(tab: BrowserSession.Tab): Boolean =
        (tab === session.current && session.canToggleTabMute) ||
            (tab.webView != null && session.supportsNativeTabMute)

    private fun toggleMuteTab(tab: BrowserSession.Tab) {
        if (tab === session.current) {
            session.toggleMute()
        } else if (tab.webView != null && WebViewFeature.isFeatureSupported(WebViewFeature.MUTE_AUDIO)) {
            val next = !tab.muted
            tab.webView?.let { WebViewCompat.setAudioMuted(it, next) }
            tab.muted = next
        }
        refresh()
    }

    private fun canSplitTab(tab: BrowserSession.Tab): Boolean =
        onOpenSplit != null &&
            resources.configuration.screenWidthDp >= 600 &&
            tab !== session.current &&
            !tab.isPrivate &&
            tab.opener == null &&
            !session.current.isPrivate &&
            session.current.opener == null

    private fun showTabActions(anchor: View, tab: BrowserSession.Tab) {
        if (tab !in session.tabs || tab.opener != null) return
        PopupMenu(context, anchor).apply {
            val address = tab.address
            if (address != null) {
                menu.add(L("Neu laden", "Reload")).setOnMenuItemClickListener {
                    if (tab === session.current) {
                        session.reload()
                    } else if (tab.webView != null) {
                        tab.webView?.reload()
                    } else {
                        onSelect(tab)
                        session.reload()
                    }
                    true
                }
                menu.add(L("Bereinigten Link kopieren", "Copy clean link")).setOnMenuItemClickListener {
                    val clean = BrowserPolicy.cleanUrl(address).toString()
                    if (BrowserSession.copyLocalLink(context, clean)) {
                        Toast.makeText(context, L("Bereinigter Link kopiert", "Clean link copied"), Toast.LENGTH_SHORT).show()
                    }
                    true
                }
            }
            val awakeTitle = if (tab.keepsAwake) L("Wachhalten beenden", "Stop keeping awake")
            else L("Tab wach halten", "Keep tab awake")
            menu.add(awakeTitle).setOnMenuItemClickListener {
                tab.keepsAwake = !tab.keepsAwake
                refresh()
                true
            }
            if (canMuteTab(tab)) {
                val muteTitle = if (tab.muted) L("Ton einschalten", "Unmute tab")
                else L("Stummschalten", "Mute tab")
                menu.add(muteTitle).setOnMenuItemClickListener {
                    toggleMuteTab(tab)
                    true
                }
            }
            if (canSplitTab(tab)) {
                menu.add(L("In geteilter Ansicht öffnen", "Open in split view")).setOnMenuItemClickListener {
                    onOpenSplit?.invoke(tab)
                    true
                }
            }
            if (TabOrder.canDuplicate(tab)) {
                menu.add(L("Tab duplizieren", "Duplicate tab")).setOnMenuItemClickListener {
                    session.duplicateTab(tab)?.let(onSelect)
                    true
                }
            }
            if (TabOrder.otherTabsToClose(session.tabs, tab).isNotEmpty()) {
                menu.add(L("Andere Tabs schließen …", "Close other tabs …")).setOnMenuItemClickListener {
                    confirmCloseOtherTabs(tab)
                    true
                }
            }
            if (TabOrder.canPin(tab)) {
                val title = if (tab.isPinned) L("Tab loslösen", "Unpin tab") else L("Tab anpinnen", "Pin tab")
                menu.add(title).setOnMenuItemClickListener {
                    if (session.setPinned(tab, !tab.isPinned)) {
                        if (tab.isPinned) selectedGroup = null
                        refresh()
                    }
                    true
                }
            }
            val peers = shown.filter { it === tab || TabOrder.canMove(tab, it) }
            val index = peers.indexOf(tab)
            fun addMove(target: BrowserSession.Tab?, title: String) {
                if (target == null) return
                menu.add(title).setOnMenuItemClickListener {
                    session.moveTab(tab, target)
                    refresh()
                    true
                }
            }
            addMove(peers.getOrNull(index - 1), L("Nach vorne verschieben", "Move earlier"))
            addMove(peers.getOrNull(index + 1), L("Nach hinten verschieben", "Move later"))
            if (session.canGroup(tab)) {
                val groupMenu = menu.addSubMenu(L("Tabgruppe", "Tab group"))
                groupMenu.add(L("Neue Gruppe …", "New group …")).setOnMenuItemClickListener {
                    editGroupName(L("Neue Tabgruppe", "New tab group"), "") { session.createGroup(tab, it) }
                    true
                }
                for (group in session.tabGroups) {
                    if (group.id == tab.groupId) continue
                    groupMenu.add(group.name).setOnMenuItemClickListener {
                        session.assignGroup(tab, group.id)
                        refresh()
                        true
                    }
                }
                if (tab.groupId != null) {
                    groupMenu.add(L("Aus Gruppe entfernen", "Remove from group")).setOnMenuItemClickListener {
                        session.assignGroup(tab, null)
                        refresh()
                        true
                    }
                }
            }
            if (menu.size() > 0) show()
        }
    }

    private fun confirmCloseOtherTabs(keep: BrowserSession.Tab) {
        val targets = TabOrder.otherTabsToClose(session.tabs, keep)
        if (targets.isEmpty()) return
        AlertDialog.Builder(context)
            .setTitle(L("Andere Tabs schließen?", "Close other tabs?"))
            .setMessage(L(
                "Tabs in diesem Modus zum Schließen: ${targets.size}. Angepinnte Tabs und laufende Anmeldefenster bleiben offen.",
                "Tabs to close in this mode: ${targets.size}. Pinned tabs and active sign-in windows stay open.",
            ))
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .setPositiveButton(L("Tabs schließen", "Close tabs")) { _, _ ->
                session.closeOtherTabs(keep, targets)
                refresh()
            }
            .show()
    }

    private fun editGroupName(title: String, initial: String, save: (String) -> Boolean) {
        val field = EditText(context).apply {
            setSingleLine(true)
            hint = L("Gruppenname", "Group name")
            filters = arrayOf(InputFilter.LengthFilter(60))
            setText(initial)
        }
        val dialog = AlertDialog.Builder(context).setTitle(title).setView(field)
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .setPositiveButton(L("Speichern", "Save"), null)
            .show()
        dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
            if (save(field.text.toString())) {
                dialog.dismiss()
                refresh()
            } else {
                field.error = L("Gib einen freien Gruppennamen ein.", "Enter a unique group name.")
            }
        }
    }

    fun focusSearch() {
        selectedGroup = null
        refresh()
        search.requestFocus()
        search.selectAll()
    }

    /** The keyboard goes when the overview does. */
    fun closeKeyboard() {
        search.clearFocus()
        context.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(search.windowToken, 0)
    }

    private inner class Cards : BaseAdapter() {
        override fun getCount() = shown.size
        override fun getItem(position: Int) = shown[position]
        override fun getItemId(position: Int) = position.toLong()

        override fun getView(position: Int, convertView: View?, parent: ViewGroup): View {
            val card = convertView as? TabCard ?: TabCard(context)
            val tab = getItem(position)
            card.bind(tab, tab === session.current)
            return card
        }
    }

    private inner class TabCard(context: Context) : LinearLayout(context) {
        private val picture = ImageView(context)
        private val fallback = ImageView(context).apply {
            imageTintList = ColorStateList.valueOf(context.getColor(R.color.muted))
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        private val close = context.icon(R.drawable.ic_close, "") {}.apply {
            background = InsetDrawable(context.pressable(context.getColor(R.color.panel), 14), context.dp(10))
            imageTintList = ColorStateList.valueOf(context.getColor(R.color.ink))
        }
        private val actionsButton = context.icon(R.drawable.ic_settings, "") {}.apply {
            background = InsetDrawable(context.pressable(context.getColor(R.color.panel), 14), context.dp(10))
            imageTintList = ColorStateList.valueOf(context.getColor(R.color.ink))
        }
        private val favicon = ImageView(context).apply {
            scaleType = ImageView.ScaleType.FIT_CENTER
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        private val faviconPlate = FrameLayout(context).apply {
            addView(favicon, FrameLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
            visibility = GONE
        }
        private val title = context.label("", 15f, bold = true).apply { includeFontPadding = false }
        private val host = context.label("", 12f, R.color.muted).apply { includeFontPadding = false }
        private val selected = ImageView(context).apply {
            setImageResource(R.drawable.ic_check)
            scaleType = ImageView.ScaleType.CENTER_INSIDE
            imageTintList = ColorStateList.valueOf(context.getColor(R.color.accent))
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }

        init {
            orientation = VERTICAL
            clipToOutline = true
            isFocusable = true
            val preview = object : FrameLayout(context) {
                override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
                    val width = MeasureSpec.getSize(widthMeasureSpec)
                    super.onMeasure(widthMeasureSpec, MeasureSpec.makeMeasureSpec(width * 3 / 4, MeasureSpec.EXACTLY))
                }
            }.apply {
                setBackgroundColor(context.getColor(R.color.field))
                addView(picture, FrameLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
                addView(fallback, FrameLayout.LayoutParams(context.dp(33), context.dp(33), Gravity.CENTER))
                addView(close, FrameLayout.LayoutParams(context.dp(48), context.dp(48), Gravity.TOP or Gravity.END).apply {
                    setMargins(context.dp(5), context.dp(5), context.dp(5), 0)
                })
                addView(actionsButton, FrameLayout.LayoutParams(context.dp(48), context.dp(48), Gravity.TOP or Gravity.START).apply {
                    setMargins(context.dp(5), context.dp(5), context.dp(5), 0)
                })
            }
            picture.scaleType = ImageView.ScaleType.CENTER_CROP
            addView(preview, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))

            val footer = LinearLayout(context).apply {
                gravity = Gravity.CENTER_VERTICAL
                minimumHeight = maxOf(context.dp(58), title.lineHeight * 2 + host.lineHeight + context.dp(16))
                setPadding(context.dp(12), context.dp(8), context.dp(10), context.dp(8))
                addView(faviconPlate, LayoutParams(context.dp(22), context.dp(22)).apply {
                    marginEnd = context.dp(8)
                })
                addView(LinearLayout(context).apply {
                    orientation = VERTICAL
                    title.maxLines = 2
                    title.ellipsize = TextUtils.TruncateAt.END
                    host.maxLines = 1
                    host.ellipsize = TextUtils.TruncateAt.END
                    addView(title)
                    addView(host)
                }, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
                addView(selected, LayoutParams(context.dp(20), context.dp(24)))
            }
            addView(footer, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        }

        fun bind(tab: BrowserSession.Tab, active: Boolean) {
            val photo = tab.thumbnail()
            picture.setImageBitmap(photo)
            fallback.visibility = if (photo == null) VISIBLE else GONE
            fallback.setImageResource(when {
                tab.isPrivate -> R.drawable.ic_private
                tab.address == null -> R.drawable.ic_shield
                else -> R.drawable.ic_globe
            })
            title.text = tab.label
            val urlString = tab.address?.toString()
            val iconBitmap = if (!tab.isPrivate) iconCache?.get(urlString) else null
            if (iconBitmap != null) {
                favicon.setImageBitmap(iconBitmap)
                val night = (context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
                    Configuration.UI_MODE_NIGHT_YES
                if (night && iconCache?.isDark(urlString) == true) {
                    faviconPlate.background = context.rounded(Color.parseColor("#E8ECE8"), 4)
                    val pad = context.dp(2)
                    faviconPlate.setPadding(pad, pad, pad, pad)
                } else {
                    faviconPlate.background = null
                    faviconPlate.setPadding(0, 0, 0, 0)
                }
                faviconPlate.visibility = VISIBLE
            } else {
                faviconPlate.visibility = GONE
            }
            val group = session.tabGroups.firstOrNull { it.id == tab.groupId }
            val badges = buildList {
                if (tab.isPrivate) add(L("Privat", "Private"))
                if (tab.isPinned) add(L("Angepinnt", "Pinned"))
                if (tab.keepsAwake) add(L("Wach", "Awake"))
                if (tab.muted) add(L("Stumm", "Muted"))
            }
            val secondary = buildList {
                addAll(badges)
                if (!tab.isPrivate && !tab.isPinned) group?.name?.let(::add)
                tab.host?.takeUnless { it == tab.label }?.let(::add)
            }
            host.text = secondary.joinToString(" · ")
            host.setTextColor(context.getColor(if (tab.isPrivate) R.color.private_ink else R.color.muted))
            host.visibility = if (secondary.isEmpty()) GONE else VISIBLE
            selected.visibility = if (active) VISIBLE else GONE
            isSelected = active
            val edge = if (tab.isPrivate) R.color.private_ink else R.color.accent
            background = context.pressable(
                context.getColor(if (tab.isPrivate) R.color.private_field else R.color.panel), 16,
                context.getColor(if (active || tab.isPrivate) edge else R.color.line),
            )
            foreground = if (active) context.rounded(android.graphics.Color.TRANSPARENT, 16, context.getColor(edge), 2) else null
            contentDescription = listOf(tab.label, *secondary.toTypedArray()).joinToString(" · ")
            setOnClickListener { onSelect(tab) }
            val hasPeer = shown.any { TabOrder.canMove(tab, it) }
            if (!tab.isPrivate && hasPeer) {
                setOnLongClickListener { card ->
                    card.startDragAndDrop(ClipData.newPlainText("PouBrowser", ""), View.DragShadowBuilder(card), TabDrag(tab), 0)
                }
            } else {
                setOnLongClickListener(null)
                isLongClickable = false
            }
            close.contentDescription = L("„" + tab.label + "“ schließen", "Close “" + tab.label + "”")
            close.setOnClickListener { onClose(tab) }
            actionsButton.visibility = if (tab.opener == null) VISIBLE else GONE
            actionsButton.contentDescription = L("Tabaktionen für „${tab.label}“", "Tab actions for “${tab.label}”")
            actionsButton.setOnClickListener { showTabActions(it, tab) }
        }
    }
}
