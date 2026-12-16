package com.nowaddlearound.poubrowser

import android.app.AlertDialog
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Typeface
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.AbsListView
import android.widget.ArrayAdapter
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.ListView
import android.widget.ScrollView
import android.widget.Spinner
import android.widget.Switch
import android.widget.Button
import android.widget.TextView
import android.widget.Toast

internal object DevTools {
    /** The source as a script-free page with numbered lines, as on iOS (`SourceView.html`). */
    fun sourceHtml(text: String): String {
        val lines = text.split("\n").joinToString("") {
            "<span>" + it.replace("&", "&amp;").replace("<", "&lt;") + "</span>"
        }
        return """<!doctype html><html><head><meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <style>
            :root { color-scheme: light dark; }
            body { margin: 0; font: 12px/1.5 monospace; }
            pre { margin: 0; padding: 8px 12px 48px 0; counter-reset: line; white-space: pre-wrap; word-break: break-all; }
            span { display: block; padding-left: 5.5em; text-indent: -4.5em; }
            span::before { counter-increment: line; content: counter(line); display: inline-block; width: 4em;
                           margin-right: .5em; text-align: right; color: gray; user-select: none; }
            </style></head><body><pre>$lines</pre></body></html>"""
    }

    /** The guessed request type (`TrackerBlocker.typeOf`) in words. */
    fun typeName(type: Int) = when (type) {
        FilterEngine.SCRIPT -> "script"
        FilterEngine.IMAGE -> "image"
        FilterEngine.CSS -> "css"
        FilterEngine.XHR -> "xhr"
        FilterEngine.FRAME -> "frame"
        FilterEngine.MEDIA -> "media"
        FilterEngine.FONT -> "font"
        FilterEngine.DOCUMENT -> "document"
        else -> "–"
    }
}

/** Developer tools for the front tab. */
internal class DevToolsPanel(context: Context, private val session: BrowserSession, private val close: () -> Unit) : LinearLayout(context) {
    private enum class Pane { ELEMENTS, CONSOLE, NETWORK, PERFORMANCE, STORAGE, SOURCE }
    private data class StorageAction(val snapshot: InspectorStorage, val area: String, val title: String, val key: String? = null)
    private class Row(val text: String, val color: Int, val background: Int = 0, val bold: Boolean = false,
                      val node: Int? = null, val toggleStyles: Boolean = false, val storage: StorageAction? = null,
                      val storagePage: Int? = null)

    private var pane = Pane.CONSOLE
    private var shownTab: BrowserSession.Tab? = null
    private var shownInspector: ElementInspector? = null
    private var shownDocument: Any? = null
    private var shownFrameRevision: Int? = null
    private var shownVersion = -1
    private var stylesExpanded = false
    private var destroyed = false
    private var storageDialog: AlertDialog? = null
    private var storageConfirmation: AlertDialog? = null
    private var editingStorage: StorageAction? = null
    private var storageRead = 0
    /** After the user's own input the console jumps to its end, wherever it was scrolled. */
    private var toEnd = false
    private val rows = ArrayList<Row>()
    private val paneButtons = ArrayList<TextView>()
    private val filter: EditText
    private val action = context.icon(R.drawable.ic_clear_text, L("Leeren", "Clear")) { clearOrRefresh() }
    private val edit = context.icon(R.drawable.ic_code, L("Element bearbeiten", "Edit element")) { editElement() }
    private val domMode = Spinner(context).apply {
        contentDescription = L("Suchmodus", "Search mode")
        minimumHeight = context.dp(48)
        adapter = ArrayAdapter(context, android.R.layout.simple_spinner_item, ElementInspector.SearchMode.entries.map { it.title })
            .apply { setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item) }
    }
    private val domQuery: EditText
    private val domSearch = context.icon(R.drawable.ic_search, L("DOM durchsuchen", "Search DOM")) { searchDom() }
    private val domClear = context.icon(R.drawable.ic_clear_text, L("Suche beenden", "Clear DOM search")) { clearDomSearch() }
    private val domSearchRow = LinearLayout(context)
    private var consoleFilter = DevConsole.Filter.ALL
    private var networkFilter = DevNetworkLog.Filter.ALL
    private val networkFilterButton = Button(context).apply {
        isAllCaps = false
        minHeight = context.dp(48)
        minimumHeight = context.dp(48)
        visibility = GONE
        setOnClickListener {
            val tab = session.current
            android.widget.PopupMenu(context, this).apply {
                for (option in DevNetworkLog.Filter.entries) {
                    menu.add(L(option.german, option.english)).setOnMenuItemClickListener {
                        if (!destroyed && this@DevToolsPanel.visibility == VISIBLE &&
                            pane == Pane.NETWORK && tab === session.current) {
                            networkFilter = option
                            render()
                        }
                        true
                    }
                }
                show()
            }
        }
    }
    private val consoleOptions = LinearLayout(context)
    private val logLevels = Button(context).apply {
        isAllCaps = false
        minHeight = context.dp(48)
        minimumHeight = context.dp(48)
    }
    private var logLevelDialog: AlertDialog? = null
    private val preserveLog = Switch(context).apply {
        text = L("Protokoll behalten", "Preserve log")
        minHeight = context.dp(48)
        minimumHeight = context.dp(48)
    }
    private val list = ListView(context)
    private var source = makeSource()
    private val input = LinearLayout(context)
    private val code: EditText

    /**
     * The source pane's own web view. It shares the pages' process: when that ends (a crash, or "Page unresponsive"
     * → End), a web view without this answer would take the whole app down. It is replaced instead.
     */
    private fun makeSource(): WebView = WebView(context).apply {
        settings.allowFileAccess = false
        settings.allowContentAccess = false
        webViewClient = object : WebViewClient() {
            override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                if (destroyed || view !== source) return true
                val parent = view.parent as? ViewGroup
                val index = parent?.indexOfChild(view) ?: -1
                parent?.removeView(view)
                view.destroy()
                source = makeSource().also { fresh ->
                    fresh.visibility = view.visibility
                    if (index >= 0) parent?.addView(fresh, index, FrameLayout.LayoutParams(-1, -1))
                }
                return true
            }
        }
    }

    init {
        orientation = VERTICAL
        setBackgroundColor(context.getColor(R.color.panel))
        addView(View(context).apply { setBackgroundColor(context.getColor(R.color.line)) }, LayoutParams(-1, context.dp(1)))
        addView(LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(context.dp(8), 0, context.dp(4), 0)
            addView(HorizontalScrollView(context).apply {
                isHorizontalScrollBarEnabled = false
                addView(LinearLayout(context).apply {
                    for ((value, title) in listOf(
                        Pane.ELEMENTS to L("Elemente", "Elements"), Pane.CONSOLE to L("Konsole", "Console"),
                        Pane.NETWORK to L("Netzwerk", "Network"), Pane.PERFORMANCE to "Performance",
                        Pane.STORAGE to L("Speicher", "Storage"),
                        Pane.SOURCE to L("Quelltext", "Source"),
                    )) {
                        val button = context.label(title, 14f, bold = true).center().apply {
                            setPadding(context.dp(12), 0, context.dp(12), 0)
                            minWidth = context.dp(48)
                            minimumWidth = context.dp(48)
                            minHeight = context.dp(48)
                            minimumHeight = context.dp(48)
                            setOnClickListener { show(value) }
                        }
                        paneButtons += button
                        addView(button, LayoutParams(-2, -2).apply { marginEnd = context.dp(4) })
                    }
                })
            }, LayoutParams(0, -2, 1f))
            addView(context.icon(R.drawable.ic_close, L("Entwicklertools schließen", "Close developer tools")) { close() },
                LayoutParams(context.dp(48), context.dp(48)))
        })
        filter = EditText(context).apply {
            background = context.rounded(context.getColor(R.color.field), 10)
            hint = L("Filter", "Filter")
            textSize = 14f
            setHintTextColor(context.getColor(R.color.muted))
            setTextColor(context.getColor(R.color.ink))
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            imeOptions = EditorInfo.IME_ACTION_SEARCH or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
            setSingleLine(true)
            minHeight = context.dp(48)
            minimumHeight = context.dp(48)
            setPadding(context.dp(10), 0, context.dp(10), 0)
            setOnEditorActionListener { _, _, _ ->
                if (pane == Pane.SOURCE) source.findNext(true)
                true
            }
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(text: CharSequence?, start: Int, count: Int, after: Int) = Unit
                override fun onTextChanged(text: CharSequence?, start: Int, before: Int, count: Int) = Unit
                override fun afterTextChanged(text: Editable?) {
                    if (pane == Pane.SOURCE) source.findAllAsync(text.toString()) else render()
                }
            })
        }
        addView(LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(context.dp(8), 0, context.dp(4), context.dp(2))
            addView(filter, LayoutParams(0, context.dp(48), 1f))
            addView(networkFilterButton, LayoutParams(-2, context.dp(48)))
            addView(context.icon(R.drawable.ic_inspect, L("Element untersuchen", "Inspect element")) {
                inspect()
            }, LayoutParams(context.dp(48), context.dp(48)))
            addView(edit, LayoutParams(context.dp(48), context.dp(48)))
            addView(action, LayoutParams(context.dp(48), context.dp(48)))
        })
        domQuery = EditText(context).apply {
            background = context.rounded(context.getColor(R.color.field), 10)
            hint = L("In diesem Frame suchen", "Find in this frame")
            textSize = 14f
            setHintTextColor(context.getColor(R.color.muted))
            setTextColor(context.getColor(R.color.ink))
            setSingleLine(true)
            minHeight = context.dp(48)
            minimumHeight = context.dp(48)
            setPadding(context.dp(10), 0, context.dp(10), 0)
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            imeOptions = EditorInfo.IME_ACTION_SEARCH or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
            setOnEditorActionListener { _, _, _ -> searchDom(); true }
        }
        domSearchRow.apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(context.dp(4), 0, context.dp(4), context.dp(2))
            addView(domMode, LayoutParams(-2, context.dp(48)))
            addView(domQuery, LayoutParams(0, context.dp(48), 1f))
            addView(domSearch, LayoutParams(context.dp(48), context.dp(48)))
            addView(domClear, LayoutParams(context.dp(48), context.dp(48)))
        }
        addView(domSearchRow)
        consoleOptions.apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(context.dp(8), 0, context.dp(8), 0)
            logLevels.setOnClickListener { showLogLevels() }
            addView(logLevels, LayoutParams(0, -2, 1f))
            addView(preserveLog, LayoutParams(-2, context.dp(48)))
        }
        preserveLog.setOnClickListener {
            val tab = session.current
            if (visibility == VISIBLE && pane == Pane.CONSOLE && tab === shownTab) tab.console.preservesLog = preserveLog.isChecked
            else preserveLog.isChecked = tab.console.preservesLog
        }
        addView(consoleOptions)
        list.apply {
            divider = android.graphics.drawable.ColorDrawable(context.getColor(R.color.line))
            dividerHeight = 1
            adapter = object : ArrayAdapter<Row>(context, 0, rows) {
                override fun getView(position: Int, convertView: View?, parent: ViewGroup): View {
                    val row = rows[position]
                    return ((convertView as? TextView) ?: TextView(context).apply {
                        textSize = 12f
                        setPadding(context.dp(8), context.dp(3), context.dp(8), context.dp(3))
                    }).apply {
                        text = row.text
                        typeface = if (row.bold) Typeface.DEFAULT_BOLD else Typeface.MONOSPACE
                        setTextColor(row.color)
                        setBackgroundColor(row.background)
                    }
                }
            }
            // Long press copies a line (its text can be as long as an element's HTML).
            setOnItemClickListener { _, _, position, _ ->
                val row = rows.getOrNull(position) ?: return@setOnItemClickListener
                if (row.toggleStyles) {
                    stylesExpanded = !stylesExpanded
                    render()
                } else if (row.storage != null) {
                    openStorage(row.storage)
                } else if (row.storagePage != null) {
                    shownInspector?.showStoragePage(row.storagePage)
                } else row.node?.let {
                    if (shownInspector?.snapshot?.search != null) list.setSelection(0)
                    shownInspector?.select(it)
                }
            }
            setOnItemLongClickListener { _, _, position, _ ->
                context.getSystemService(ClipboardManager::class.java)?.setPrimaryClip(ClipData.newPlainText("PouBrowser", rows[position].text))
                Toast.makeText(context, L("Kopiert", "Copied"), Toast.LENGTH_SHORT).show()
                true
            }
        }
        addView(FrameLayout(context).apply {
            addView(list, FrameLayout.LayoutParams(-1, -1))
            addView(source, FrameLayout.LayoutParams(-1, -1))
        }, LayoutParams(-1, 0, 1f))
        code = EditText(context).apply {
            background = null
            hint = L("JavaScript eingeben", "Type JavaScript")
            textSize = 13f
            typeface = Typeface.MONOSPACE
            setHintTextColor(context.getColor(R.color.muted))
            setTextColor(context.getColor(R.color.ink))
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            imeOptions = EditorInfo.IME_ACTION_GO or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
            setSingleLine(true)
            minHeight = context.dp(48)
            minimumHeight = context.dp(48)
            setOnEditorActionListener { _, _, _ ->
                val typed = text.toString()
                if (typed.isNotBlank()) {
                    toEnd = true
                    session.evaluate(typed)
                    setText("")
                }
                true
            }
        }
        input.apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(context.dp(10), 0, context.dp(8), 0)
            addView(context.label("›", 16f, R.color.accent, bold = true))
            addView(code, LayoutParams(0, context.dp(48), 1f).apply { marginStart = context.dp(6) })
        }
        addView(input, LayoutParams(-1, -2))
        show(Pane.CONSOLE)
    }

    /** Shows the front tab's lines if they changed; cheap enough to call on every page change. */
    fun update() {
        if (visibility != VISIBLE) return
        val tab = session.current
        val inspector = tab.elementInspector
        if (tab !== shownTab || inspector !== shownInspector || tab.permissionDocument !== shownDocument ||
            inspector?.frameRevision != shownFrameRevision) {
            shownDocument = tab.permissionDocument
            shownFrameRevision = inspector?.frameRevision
            domQuery.setText("")
        }
        if (tab !== shownTab || inspector !== shownInspector) {
            val switchedTab = tab !== shownTab
            if (switchedTab) {
                logLevelDialog?.dismiss()
                consoleFilter = DevConsole.Filter.ALL
                networkFilter = DevNetworkLog.Filter.ALL
                code.setText("")
            }
            dismissStorage()
            shownInspector?.show(null)
            shownInspector = inspector
            shownTab = tab
            shownVersion = -1
            inspector?.show(section())
            if (switchedTab && pane == Pane.CONSOLE && filter.text.isNotEmpty()) filter.setText("")
            if (pane == Pane.SOURCE) loadSource()
        }
        if (pane != Pane.SOURCE && tab.devVersion.get() != shownVersion) render()
    }

    private fun show(value: Pane) {
        if (pane != value) session.cancelLegacyInspection()
        if (value != Pane.CONSOLE) logLevelDialog?.dismiss()
        if (value != Pane.STORAGE) dismissStorage()
        pane = value
        shownInspector?.show(section())
        paneButtons.forEachIndexed { index, button ->
            val selected = index == value.ordinal
            button.setTextColor(context.getColor(if (selected) R.color.on_accent else R.color.accent))
            button.background = if (selected) context.rounded(context.getColor(R.color.accent), 17) else null
        }
        list.visibility = if (value == Pane.SOURCE) GONE else VISIBLE
        source.visibility = if (value == Pane.SOURCE) VISIBLE else GONE
        input.visibility = if (value == Pane.CONSOLE) VISIBLE else GONE
        consoleOptions.visibility = input.visibility
        networkFilterButton.visibility = if (value == Pane.NETWORK) VISIBLE else GONE
        edit.visibility = if (value == Pane.ELEMENTS) VISIBLE else GONE
        domSearchRow.visibility = if (value == Pane.ELEMENTS) VISIBLE else GONE
        if (value != Pane.ELEMENTS) domQuery.setText("")
        filter.hint = if (value == Pane.SOURCE) L("Im Quelltext suchen", "Find in source") else L("Filter", "Filter")
        val clearsLog = value == Pane.CONSOLE || value == Pane.NETWORK
        action.setImageResource(if (clearsLog) R.drawable.ic_clear_text else R.drawable.ic_refresh)
        action.contentDescription = if (clearsLog) L("Leeren", "Clear") else L("Neu laden", "Refresh")
        // The console follows new lines while it is scrolled to the end.
        list.transcriptMode = if (value == Pane.CONSOLE) AbsListView.TRANSCRIPT_MODE_NORMAL else AbsListView.TRANSCRIPT_MODE_DISABLED
        if (value == Pane.SOURCE) loadSource() else render()
    }

    private fun section() = when (pane) {
        Pane.ELEMENTS -> ElementInspector.Section.ELEMENTS
        Pane.STORAGE -> ElementInspector.Section.STORAGE
        Pane.PERFORMANCE -> ElementInspector.Section.PERFORMANCE
        else -> null
    }

    fun hidden() {
        dismissStorage()
        logLevelDialog?.dismiss()
        shownInspector?.show(null)
        session.cancelLegacyInspection()
        shownInspector = null
        shownTab = null
        shownDocument = null
        shownFrameRevision = null
        stylesExpanded = false
        consoleFilter = DevConsole.Filter.ALL
        networkFilter = DevNetworkLog.Filter.ALL
        source.loadData("", "text/html", "utf-8")
        code.setText("")
        filter.setText("")
        domQuery.setText("")
        rows.clear()
        (list.adapter as ArrayAdapter<*>).notifyDataSetChanged()
    }

    fun destroy() {
        destroyed = true
        dismissStorage()
        logLevelDialog?.dismiss()
        shownInspector?.show(null)
        shownInspector = null
        shownTab = null
        (source.parent as? ViewGroup)?.removeView(source)
        source.destroy()
    }

    fun inspect(contextTarget: (() -> Boolean)? = null) {
        session.cancelHidePicker()
        val inspector = shownInspector
        if (inspector == null) {
            show(Pane.CONSOLE)
            toEnd = true
            if (session.inspectElement()) return
        } else {
            show(Pane.ELEMENTS)
            if (contextTarget?.invoke() == true) return
            if (inspector.startPicker()) return
        }
        Toast.makeText(context, L("Elementauswahl braucht eine geladene Seite mit JavaScript.",
            "Element picking needs a loaded page with JavaScript."), Toast.LENGTH_SHORT).show()
    }

    fun showConsole() = show(Pane.CONSOLE)

    private fun showLogLevels() {
        if (logLevelDialog != null || destroyed || visibility != VISIBLE || pane != Pane.CONSOLE) return
        val options = DevConsole.Filter.entries
        val tab = session.current
        val dialog = AlertDialog.Builder(context)
            .setTitle(L("Meldungsstufe", "Log level"))
            .setSingleChoiceItems(options.map { L(it.german, it.english) }.toTypedArray(), consoleFilter.ordinal) { chooser, index ->
                if (!destroyed && visibility == VISIBLE && pane == Pane.CONSOLE && tab === session.current) {
                    consoleFilter = options[index]
                    render()
                }
                chooser.dismiss()
            }
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .create()
        logLevelDialog = dialog
        dialog.setOnDismissListener { if (logLevelDialog === dialog) logLevelDialog = null }
        if (tab.isPrivate) dialog.window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        dialog.show()
    }

    fun showSource() = show(Pane.SOURCE)

    private fun clearDomSearch() {
        domQuery.setText("")
        shownInspector?.refresh()
    }

    private fun searchDom() {
        if (pane != Pane.ELEMENTS || shownTab !== session.current || visibility != VISIBLE) return
        val mode = ElementInspector.SearchMode.entries.getOrNull(domMode.selectedItemPosition) ?: return
        val query = domQuery.text.toString()
        if (query.length > 512) {
            domQuery.error = L("Maximal 512 UTF-16-Codeeinheiten.", "Maximum 512 UTF-16 code units.")
            return
        }
        if (shownInspector?.search(mode, query) == true) {
            context.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(domQuery.windowToken, 0)
            domQuery.clearFocus()
            list.setSelection(0)
        }
    }

    fun stopPicking(): Boolean {
        val inspector = shownInspector
        return when {
            inspector?.picking == true -> { inspector.stopPicking(); true }
            session.current.inspecting -> { session.cancelLegacyInspection(); true }
            else -> false
        }
    }

    private fun clearOrRefresh() {
        when (pane) {
            Pane.CONSOLE -> session.clearConsole()
            Pane.SOURCE -> loadSource()
            Pane.ELEMENTS, Pane.STORAGE, Pane.PERFORMANCE -> shownInspector?.refresh()
            Pane.NETWORK -> session.clearNetworkLog()
        }
        render()
    }

    private fun loadSource() {
        source.loadData("", "text/html", "utf-8")
        val tab = session.current
        session.pageSource { text ->
            if (destroyed || session.current !== tab || pane != Pane.SOURCE || visibility != VISIBLE) return@pageSource
            source.loadDataWithBaseURL(null, DevTools.sourceHtml(text), "text/html", "utf-8", null)
            source.findAllAsync(filter.text.toString())
        }
    }

    private fun render() {
        if (pane == Pane.SOURCE) return
        editingStorage?.let { if (shownInspector?.showsStorage(it.snapshot) != true) dismissStorage() }
        val tab = session.current
        shownVersion = tab.devVersion.get()
        val query = filter.text.toString()
        fun matches(text: String) = query.isEmpty() || text.contains(query, ignoreCase = true)
        val ink = context.getColor(R.color.ink)
        val red = context.getColor(R.color.danger)
        val muted = context.getColor(R.color.muted)
        rows.clear()
        if (pane == Pane.CONSOLE) {
            val label = L(consoleFilter.german, consoleFilter.english)
            logLevels.text = label
            logLevels.contentDescription = L("Meldungsstufe. $label", "Log level. $label")
            preserveLog.isChecked = tab.console.preservesLog
            for (entry in tab.console.entries(consoleFilter)) if (matches(entry.text)) rows += when (entry.level) {
                "input" -> Row("› " + entry.text, context.getColor(R.color.accent))
                "result" -> Row("‹ " + entry.text, ink)
                "error" -> Row("✕ " + entry.text, red, 0x14E5484D)
                "warn" -> Row("⚠ " + entry.text, context.getColor(R.color.warn), 0x1AFFC107)
                "element" -> Row("◎ " + entry.text, ink)
                "debug" -> Row("  " + entry.text, muted)
                else -> Row("  " + entry.text, ink)
            }
        } else if (pane == Pane.NETWORK) {
            networkFilterButton.text = L(networkFilter.german, networkFilter.english)
            networkFilterButton.contentDescription = L("Ereignisfilter. ", "Event filter. ") + networkFilterButton.text
            val log = tab.network.snapshot()
            val entries = log.events.filter(networkFilter::includes).map { event ->
                val type = DevTools.typeName(event.type).takeUnless { it == "–" }
                    ?.let { if (event.type == FilterEngine.DOCUMENT) it else "≈ $it" }
                val metadata = listOfNotNull(event.method, type, networkEventTitle(event)).joinToString(" · ")
                val problem = when (event.kind) {
                    DevNetworkLog.Kind.REQUEST, DevNetworkLog.Kind.REDIRECT -> false
                    DevNetworkLog.Kind.NAVIGATION_RESPONSE -> (event.code ?: 0) >= 400
                    else -> true
                }
                Row("$metadata\n${event.url}", if (problem) red else ink)
            }.filter { matches(it.text) }
            rows += Row(L("Netzwerkereignisse (${entries.size})", "Network events (${entries.size})"), muted, bold = true)
            rows += Row(L("Neueste zuerst. Antworten erscheinen, soweit WebView sie meldet.",
                "Newest first. Responses appear when WebView reports them."), muted)
            if (log.limited) rows += Row(L("Das Protokoll behält die letzten ${DevNetworkLog.LIMIT} Ereignisse.",
                "The log keeps the latest ${DevNetworkLog.LIMIT} events."), muted)
            rows.addAll(entries)
        } else {
            renderInspector(::matches, ink, muted)
        }
        (list.adapter as ArrayAdapter<*>).notifyDataSetChanged()
        if (toEnd && pane == Pane.CONSOLE) list.setSelection(rows.lastIndex)
        toEnd = false
    }

    private fun networkEventTitle(event: DevNetworkLog.Event): String = when (event.kind) {
        DevNetworkLog.Kind.REQUEST -> L("Anfrage beobachtet", "Request observed")
        DevNetworkLog.Kind.REDIRECT -> L("Weiterleitungsziel", "Redirect target")
        DevNetworkLog.Kind.NAVIGATION_RESPONSE -> "Navigation · HTTP ${event.code}"
        DevNetworkLog.Kind.HTTP_ERROR -> L("HTTP ${event.code} · Fehlerereignis", "HTTP ${event.code} · Error event")
        DevNetworkLog.Kind.LOAD_ERROR -> {
            val reason = when (event.code) {
                WebViewClient.ERROR_HOST_LOOKUP -> L("Host nicht gefunden", "Host not found")
                WebViewClient.ERROR_CONNECT -> L("Verbindung fehlgeschlagen", "Connection failed")
                WebViewClient.ERROR_TIMEOUT -> L("Zeitüberschreitung", "Timed out")
                WebViewClient.ERROR_FAILED_SSL_HANDSHAKE -> L("TLS-Verbindung fehlgeschlagen", "TLS connection failed")
                else -> L("Ladefehler", "Load error")
            }
            "$reason (${event.code})"
        }
        DevNetworkLog.Kind.TLS_ERROR -> L("Zertifikatsfehler (${event.code})", "Certificate error (${event.code})")
        DevNetworkLog.Kind.BLOCKED_SITE -> L("Blockiert · Websitesperre", "Blocked · Site rule")
        DevNetworkLog.Kind.BLOCKED_FILTER -> L("Blockiert · Filterliste", "Blocked · Filter list")
        DevNetworkLog.Kind.BLOCKED_FORM -> L("Blockiert · Formularweiterleitung", "Blocked · Form redirect")
        DevNetworkLog.Kind.BLOCKED_NAVIGATION -> L("Blockiert · Seitennavigation", "Blocked · Page navigation")
        DevNetworkLog.Kind.BLOCKED_CALENDAR -> L("Blockiert · Kalenderdatei", "Blocked · Calendar file")
        DevNetworkLog.Kind.BLOCKED_SAFE_BROWSING -> L("Blockiert · Safe Browsing", "Blocked · Safe Browsing")
    }

    private fun renderInspector(matches: (String) -> Boolean, ink: Int, muted: Int) {
        val inspector = shownInspector
        domClear.visibility = if (inspector?.snapshot?.search != null) VISIBLE else GONE
        domSearch.isEnabled = pane == Pane.ELEMENTS && inspector?.canSearch == true
        edit.isEnabled = pane == Pane.ELEMENTS && inspector?.snapshot?.detail != null && !inspector.picking
        when {
            inspector == null -> rows += Row(L("Für diese Ansicht ist ein neueres Android System WebView nötig.",
                "This pane needs a newer Android System WebView."), muted)
            session.current.webView?.settings?.javaScriptEnabled == false -> rows += Row(L("JavaScript ist auf dieser Seite aus.",
                "JavaScript is off on this site."), muted)
            inspector.unavailable -> rows += Row(L("Ansicht nicht verfügbar. Aktualisiere sie erneut.",
                "View unavailable. Refresh to try again."), muted)
        }
        if (pane == Pane.PERFORMANCE) {
            val timing = inspector?.performance
            if (timing != null) {
                renderPerformance(timing, matches, ink, muted)
            } else if (inspector != null && !inspector.unavailable && session.current.webView?.settings?.javaScriptEnabled == true) {
                rows += Row(L("Noch keine Messwerte für dieses Dokument.", "No measurements for this document yet."), muted)
            }
            return
        }
        fun group(title: String, values: List<String>) {
            rows += Row("$title (${values.size})", muted, bold = true)
            values.filter(matches).mapTo(rows) { Row(it, ink) }
        }
        if (pane == Pane.STORAGE) {
            val storage = inspector?.storage ?: return
            rows += Row(storage.origin.address, muted)
            fun editableGroup(title: String, area: String, names: List<String>) {
                rows += Row("$title (${names.size})", muted, bold = true)
                rows += Row(L("Eintrag hinzufügen …", "Add Entry …"), ink, storage = StorageAction(storage, area, title))
                for (key in names.filter(matches)) {
                    rows += Row(displayKey(key), ink, storage = StorageAction(storage, area, title, key))
                }
            }
            editableGroup("Local Storage", "local", storage.local)
            editableGroup("Session Storage", "session", storage.session)
            if (storage.omitted > 0) rows += Row(L("${storage.omitted} Einträge können nicht angezeigt werden.",
                "${storage.omitted} entries cannot be displayed."), muted)
            val offset = inspector.storageOffset
            if (offset > 0) rows += Row(L("Vorherige Einträge", "Previous Entries"), ink, storagePage = offset - 100)
            if (storage.more) rows += Row(L("Weitere Einträge", "More Entries"), ink, storagePage = offset + 100)
            group("IndexedDB", storage.databases)
            fun removableGroup(title: String, area: String, values: List<String>, available: Boolean) {
                rows += Row("$title (${values.size})", muted, bold = true)
                if (!available) rows += Row(L("Für dieses Dokument nicht verfügbar.", "Unavailable for this document."), muted)
                for (value in values.filter(matches)) {
                    rows += Row(resourceLabel(value), ink, storage = StorageAction(storage, area, title, value))
                }
            }
            removableGroup("Cache Storage", "cache", storage.caches, storage.cacheAvailable)
            removableGroup("Service Workers", "worker", storage.workers, storage.workerAvailable)
            return
        }
        if (inspector?.picking == true) rows += Row(L("Element auf der Seite antippen …", "Tap an element on the page …"), muted)
        val snapshot = inspector?.snapshot ?: return
        val detail = snapshot.detail
        val search = snapshot.search
        if (search != null) {
            val count = snapshot.rows.size
            val summary = when (search) {
                ElementSnapshot.SearchStatus.INVALID -> L("Ungültiger Suchausdruck.", "Invalid search expression.")
                ElementSnapshot.SearchStatus.LIMITED -> L("Treffer: $count (Teilansicht)", "Matches: $count (partial)")
                ElementSnapshot.SearchStatus.COMPLETE -> L("Treffer: $count", "Matches: $count")
            }
            rows += Row(summary, muted, bold = true)
        }
        if (detail != null) {
            rows += Row(detail.html, ink)
            if (detail.box.size == 4) {
                val (width, height, x, y) = detail.box
                rows += Row("${width} × ${height} px  ·  x $x  ·  y $y", muted)
            }
            if (search == null) renderStyles(detail.styles, matches, ink, muted)
        }
        if (search == null) rows += Row(L("DOM-Baum", "DOM tree"), muted, bold = true)
        for (node in snapshot.rows) if (search != null || matches(node.label)) {
            rows += Row("  ".repeat(node.depth.coerceAtMost(20)) + node.label, ink,
                if (node.id == detail?.id) 0x222680ff else 0, node = node.id)
        }
        if (detail != null) {
            if (search != null) renderStyles(detail.styles, matches, ink, muted)
            fun properties(title: String, values: List<ElementProperty>) = group(title, values.map { "${it.name}: ${it.value}" })
            properties(L("Attribute", "Attributes"), detail.attributes)
            properties("Layout", detail.layout)
            properties(L("Barrierefreiheit", "Accessibility"), detail.accessibility)
            properties(L("Berechnete CSS-Werte", "Computed styles"), detail.computed)
        }
    }

    private fun renderPerformance(
        timing: InspectorPerformance, matches: (String) -> Boolean, ink: Int, muted: Int,
    ) {
        rows += Row(L("Navigation im Hauptdokument", "Main document navigation"), muted, bold = true)
        val metrics = listOf(
            L("Erstes Antwortbyte ab Anfrage", "First response byte from request") to timing.firstByte,
            L("Erster sichtbarer Seiteninhalt", "First contentful paint") to timing.firstContentfulPaint,
            "DOMContentLoaded" to timing.contentReady,
            L("Load-Ereignis abgeschlossen", "Load event completed") to timing.load,
        )
        for ((label, time) in metrics) rows += Row("$label   ${time?.let { "$it ms" } ?: "–"}", ink)
        val resources = timing.resources.map { entry ->
            val details = listOfNotNull(
                "${entry.duration} ms",
                "+${entry.start} ms",
                entry.initiator.takeIf { it.isNotEmpty() },
                entry.status?.let { "HTTP $it" },
                entry.bytes?.let { "$it B" },
                entry.protocol.takeIf { it.isNotEmpty() },
            ).joinToString(" · ")
            "$details\n${entry.url}"
        }.filter(matches)
        rows += Row(L("Ressourcen nach Dauer (${resources.size})", "Resources by duration (${resources.size})"), muted, bold = true)
        rows += Row(L("Status und Übertragungsgröße erscheinen, wenn WebView sie meldet.",
            "Status and transfer size appear when WebView exposes them."), muted)
        if (timing.limited) rows += Row(L("Bis zu 100 der langsamsten Ressourcen aus den letzten 2.000 Messungen.",
            "Up to 100 of the slowest resources from the latest 2,000 measurements."), muted)
        resources.mapTo(rows) { Row(it, ink) }
    }

    private fun displayKey(key: String) = key.ifEmpty { L("Leerer Schlüssel", "Empty Key") }

    private fun resourceLabel(name: String): String {
        if (name.isEmpty()) return L("Ohne Namen", "Unnamed")
        val visible = buildString {
            for (char in name) {
                when {
                    char == '\\' -> append("\\\\")
                    char.isISOControl() || Character.getType(char) == Character.FORMAT.toInt() ->
                        append("\\u{${char.code.toString(16)}}")
                    else -> append(char)
                }
            }
        }
        return "„$visible“"
    }

    private fun openStorage(selection: StorageAction) {
        val inspector = shownInspector ?: return
        if (pane != Pane.STORAGE || !inspector.showsStorage(selection.snapshot)) return
        if (selection.area == "cache" || selection.area == "worker") {
            confirmResourceRemoval(selection, inspector)
            return
        }
        val request = ++storageRead
        if (selection.key == null) {
            storageEditor(selection, inspector, null)
        } else {
            inspector.readStorageItem(selection.snapshot, selection.area, selection.key) { item ->
                if (request != storageRead || visibility != VISIBLE || shownInspector !== inspector ||
                    !inspector.showsStorage(selection.snapshot)) return@readStorageItem
                if (item != null) storageEditor(selection, inspector, item)
                else Toast.makeText(context, L("Eintrag nicht mehr verfügbar.", "This entry is no longer available."), Toast.LENGTH_SHORT).show()
            }
        }
    }

    private fun confirmResourceRemoval(selection: StorageAction, inspector: ElementInspector) {
        val name = selection.key ?: return
        val tab = shownTab ?: return
        dismissStorage()
        val cache = selection.area == "cache"
        val title = if (cache) L("Diesen Cache löschen?", "Delete This Cache?")
                    else L("Diesen Service Worker abmelden?", "Unregister This Service Worker?")
        val dialog = AlertDialog.Builder(context).setTitle(title)
            .setMessage("${selection.snapshot.origin.address}\n${resourceLabel(name)}")
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .setPositiveButton(if (cache) L("Löschen", "Delete") else L("Abmelden", "Unregister")) { _, _ ->
                if (visibility != VISIBLE || session.current !== tab || shownInspector !== inspector ||
                    !inspector.showsStorage(selection.snapshot)) return@setPositiveButton
                inspector.removeStorageResource(selection.snapshot, selection.area, name) { result ->
                    if (visibility != VISIBLE || session.current !== tab || shownInspector !== inspector ||
                        !inspector.showsStorage(selection.snapshot)) return@removeStorageResource
                    val message = when (result) {
                        "removed" -> if (cache) L("Cache gelöscht.", "Cache deleted.") else L("Abmeldung angefordert.", "Unregistration requested.")
                        "missing" -> L("Eintrag nicht mehr verfügbar.", "This entry is no longer available.")
                        else -> L("Eintrag konnte nicht entfernt werden.", "The entry could not be removed.")
                    }
                    Toast.makeText(context, message, Toast.LENGTH_SHORT).show()
                    inspector.refresh()
                }
            }.create()
        if (tab.isPrivate) dialog.window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        storageConfirmation = dialog
        editingStorage = selection
        dialog.setOnDismissListener {
            if (storageConfirmation === dialog) {
                storageConfirmation = null
                editingStorage = null
            }
        }
        dialog.show()
    }

    private fun dismissStorage() {
        storageRead += 1
        storageConfirmation?.dismiss()
        storageConfirmation = null
        storageDialog?.dismiss()
        storageDialog = null
        editingStorage = null
    }

    private fun storageEditor(selection: StorageAction, inspector: ElementInspector, item: InspectorStorageItem?) {
        dismissStorage()
        val oversized = item != null && item.value == null
        fun field(title: String, initial: String, multiline: Boolean) = EditText(context).apply {
            hint = title
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS or
                (if (multiline) InputType.TYPE_TEXT_FLAG_MULTI_LINE else 0)
            imeOptions = EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
            isSaveEnabled = false
            typeface = Typeface.MONOSPACE
            minHeight = context.dp(48)
            minimumHeight = context.dp(48)
            if (multiline) minLines = 4 else setSingleLine()
            setText(initial)
        }
        val name = field(L("Schlüssel", "Key"), "", false)
        val value = field(L("Wert", "Value"), item?.value.orEmpty(), true)
        val status = context.label(if (oversized) L("Dieser Wert kann im Editor nicht angezeigt werden.",
            "This value cannot be displayed in the editor.") else "", 14f)
        val content = LinearLayout(context).apply {
            orientation = VERTICAL
            setPadding(context.dp(20), 0, context.dp(20), 0)
            addView(context.label(selection.snapshot.origin.address, 14f))
            if (selection.key == null) addView(name) else addView(context.label(displayKey(selection.key), 14f))
            if (!oversized) addView(value)
            addView(status)
        }
        val dialog = AlertDialog.Builder(context).setTitle(selection.title)
            .setView(ScrollView(context).apply { addView(content) })
            .setNegativeButton(L("Schließen", "Close"), null)
            .apply { if (!oversized) setPositiveButton(L("Sichern", "Save"), null) }
            .apply { if (selection.key != null) setNeutralButton(L("Löschen …", "Delete …"), null) }.create()
        if (session.current.isPrivate) dialog.window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        storageDialog = dialog
        editingStorage = selection
        dialog.setOnDismissListener {
            if (storageDialog === dialog) { storageDialog = null; editingStorage = null }
        }
        dialog.show()
        val save = dialog.getButton(AlertDialog.BUTTON_POSITIVE)
        val delete = dialog.getButton(AlertDialog.BUTTON_NEUTRAL)
        fun submit(replacement: String?) {
            if (shownInspector !== inspector || !inspector.showsStorage(selection.snapshot)) return dismissStorage()
            val key = selection.key ?: name.text.toString()
            if (key.length > 1024) { name.error = L("Schlüssel ist zu lang.", "The key is too long."); return }
            if ((replacement?.length ?: 0) > 32768) { value.error = L("Wert ist zu lang.", "The value is too long."); return }
            save?.isEnabled = false
            delete?.isEnabled = false
            inspector.setStorageItem(selection.snapshot, selection.area, key, item?.revision, replacement) { result ->
                if (storageDialog !== dialog || !inspector.showsStorage(selection.snapshot)) return@setStorageItem
                when (result) {
                    "saved" -> { dismissStorage(); inspector.refresh() }
                    "changed" -> status.text = L("Der Schlüssel oder Wert wurde inzwischen geändert. Öffne den Eintrag erneut.",
                        "The key or value changed. Reopen the entry.")
                    else -> status.text = L("Änderung konnte nicht gespeichert werden.", "The change could not be saved.")
                }
                save?.isEnabled = true
                delete?.isEnabled = true
            }
        }
        save?.setOnClickListener { submit(value.text.toString()) }
        delete?.setOnClickListener {
            val confirmation = AlertDialog.Builder(context).setTitle(L("Diesen Speichereintrag löschen?", "Delete This Storage Entry?"))
                .setPositiveButton(L("Löschen", "Delete")) { _, _ -> submit(null) }
                .setNegativeButton(L("Abbrechen", "Cancel"), null).create()
            if (session.current.isPrivate) confirmation.window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
            storageConfirmation = confirmation
            confirmation.setOnDismissListener { if (storageConfirmation === confirmation) storageConfirmation = null }
            confirmation.show()
        }
    }

    private fun renderStyles(styles: ElementStyles, matches: (String) -> Boolean, ink: Int, muted: Int) {
        val label = if (stylesExpanded) L("CSS-Regeln ausblenden", "Hide CSS rules") else L("CSS-Regeln anzeigen", "Show CSS rules")
        rows += Row("$label (${styles.rules.size})", context.getColor(R.color.accent), bold = true, toggleStyles = true)
        if (!stylesExpanded) return
        if (styles.limited) rows += Row(L("Einige CSS-Regeln sind hier nicht verfügbar.", "Some CSS rules are unavailable here."), muted)
        for (rule in styles.rules) {
            val title = rule.selector.ifEmpty { L("Inline-Stil", "Inline style") }
            val declarations = if (matches(title) || matches(rule.source)) rule.declarations else rule.declarations.filter(matches)
            if (declarations.isEmpty()) continue
            rows += Row(title, ink, bold = true)
            if (rule.source.isNotEmpty()) rows += Row(rule.source, muted)
            declarations.mapTo(rows) { Row(it, ink) }
        }
    }

    private fun editElement() {
        val inspector = shownInspector ?: return
        val snapshot = inspector.snapshot ?: return
        val kinds = arrayOf(L("CSS-Eigenschaft", "CSS property"), L("Attribut", "Attribute"), "HTML")
        AlertDialog.Builder(context).setTitle(L("Element bearbeiten", "Edit element")).setItems(kinds) { _, choice ->
            if (choice == 2) {
                inspector.readHTML(snapshot) { html ->
                    if (shownInspector !== inspector || snapshot !== inspector.snapshot) return@readHTML
                    if (html != null) editFields(inspector, snapshot, kinds[choice], "html", html)
                    else Toast.makeText(context, L("HTML ist zu groß oder nicht verfügbar.", "HTML is too large or unavailable."),
                        Toast.LENGTH_SHORT).show()
                }
            } else {
                editFields(inspector, snapshot, kinds[choice], if (choice == 0) "style" else "attribute")
            }
        }.show()
    }

    private fun editFields(inspector: ElementInspector, snapshot: ElementSnapshot, title: String, kind: String, html: String? = null) {
        val name = EditText(context).apply {
            hint = L("Name", "Name")
            minHeight = context.dp(48)
            minimumHeight = context.dp(48)
            setSingleLine()
        }
        val value = EditText(context).apply {
            hint = L("Wert", "Value")
            minHeight = context.dp(48)
            minimumHeight = context.dp(48)
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
            imeOptions = EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
            if (html != null) setText(html)
        }
        val fields = LinearLayout(context).apply {
            orientation = VERTICAL
            setPadding(context.dp(20), 0, context.dp(20), 0)
            if (html == null) addView(name)
            addView(value)
        }
        AlertDialog.Builder(context).setTitle(title).setView(android.widget.ScrollView(context).apply { addView(fields) })
            .setPositiveButton(L("Anwenden", "Apply")) { _, _ ->
                if (shownInspector === inspector && (html == null || value.text.toString() != html)) {
                    inspector.edit(snapshot, kind, name.text.toString().trim(), value.text.toString())
                }
            }
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .show()
    }
}
