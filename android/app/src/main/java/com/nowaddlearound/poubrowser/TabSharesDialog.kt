package com.nowaddlearound.poubrowser

import android.app.Activity
import android.app.AlertDialog
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.view.View
import android.view.ViewGroup
import android.widget.BaseAdapter
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ListView
import android.widget.TextView
import java.io.ByteArrayOutputStream
import java.util.UUID

/** Manages manual import and export of sanitized tab-share JSON files. */
class TabSharesController(
    private val activity: Activity,
    private val canShare: () -> Boolean,
    private val tabsForSharing: () -> List<String>,
    private val allowsUrl: (String) -> Boolean,
    private val profileName: () -> String,
    private val onOpenTabs: (List<String>) -> Unit,
    private val onPickImport: () -> Unit,
    private val onCreateExport: (fileName: String) -> Unit,
) {
    private val main = Handler(Looper.getMainLooper())
    private var dialog: AlertDialog? = null
    private var statusView: TextView? = null
    private var listContainer: View? = null
    private var openButton: Button? = null
    private var exportButton: Button? = null
    private var importedUrls: List<String> = emptyList()
    private var pendingExport: ByteArray? = null
    private val adapter = PreviewAdapter()

    fun show() {
        dismiss()
        importedUrls = emptyList()
        pendingExport = null

        val root = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(activity.getColor(R.color.surface))
            setPadding(activity.dp(18), activity.dp(14), activity.dp(18), activity.dp(14))
        }

        val profile = profileName().trim()
        val intro = if (profile.isEmpty()) {
            L(
                "Exportiere offene Tabs als JSON-Datei oder öffne eine Tab-Freigabe. Abfragen und Fragmente werden entfernt.",
                "Export open tabs as a JSON file or open a tab share. Queries and fragments are stripped.",
            )
        } else {
            L(
                "Profil „$profile“: Exportiere offene Tabs als JSON-Datei oder öffne eine Tab-Freigabe. Abfragen und Fragmente werden entfernt.",
                "Profile \"$profile\": Export open tabs as a JSON file or open a tab share. Queries and fragments are stripped.",
            )
        }
        root.addView(activity.label(intro, 14f, R.color.muted).apply {
            setPadding(0, 0, 0, activity.dp(12))
        })

        val importBtn = activity.actionLabel(L("Tab-Freigabe öffnen …", "Open tab share …"), primary = false) {
            onPickImport()
        }
        root.addView(importBtn, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = activity.dp(8) })

        val shareable = canShare()
        val exportBtn = activity.actionLabel(L("Offene Tabs exportieren …", "Export open tabs …"), primary = false) {
            if (!canShare()) {
                setStatus(L("Private Tabs können nicht exportiert werden.", "Private tabs cannot be exported."))
                return@actionLabel
            }
            val bytes = SharedTabFile.snapshot(tabsForSharing())
            if (bytes == null) {
                setStatus(L("Keine teilbaren Tabs offen.", "No shareable tabs open."))
                return@actionLabel
            }
            pendingExport = bytes
            onCreateExport(SharedTabFile.name(UUID.randomUUID()))
        }.apply {
            isEnabled = shareable
            alpha = if (shareable) 1f else 0.45f
        }
        exportButton = exportBtn
        root.addView(exportBtn, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = activity.dp(10) })

        val status = activity.label(
            if (shareable) "" else L("Im privaten Modus ist der Export deaktiviert.", "Export is disabled in private mode."),
            13f,
            R.color.muted,
        ).apply {
            setPadding(activity.dp(2), 0, activity.dp(2), activity.dp(8))
        }
        statusView = status
        root.addView(status)

        val listCard = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = activity.rounded(activity.getColor(R.color.panel), 14, activity.getColor(R.color.line))
            visibility = View.GONE
            val list = ListView(activity).apply {
                adapter = this@TabSharesController.adapter
                dividerHeight = activity.dp(1)
            }
            addView(list, LinearLayout.LayoutParams(-1, activity.dp(200)))
        }
        listContainer = listCard
        root.addView(listCard, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = activity.dp(12) })

        val openBtn = activity.actionLabel("", primary = true) {
            val urls = importedUrls
            if (urls.isNotEmpty()) {
                onOpenTabs(urls)
                dismiss()
            }
        }.apply {
            visibility = View.GONE
        }
        openButton = openBtn
        root.addView(openBtn, LinearLayout.LayoutParams(-1, -2))

        dialog = AlertDialog.Builder(activity)
            .setTitle(L("Tab-Freigaben", "Tab shares"))
            .setView(root)
            .setNegativeButton(L("Schließen", "Close"), null)
            .setOnDismissListener {
                dialog = null
                statusView = null
                listContainer = null
                openButton = null
                exportButton = null
                pendingExport = null
            }
            .show()
    }

    fun dismiss() {
        dialog?.dismiss()
        dialog = null
    }

    fun handleImportUri(uri: Uri) {
        setStatus(L("Tab-Freigabe wird gelesen …", "Reading tab share …"))
        val resolver = activity.applicationContext.contentResolver
        Thread {
            val decoded = runCatching {
                val raw = resolver.openInputStream(uri)?.use { readBounded(it, SharedTabFile.MAX_BYTES) }
                    ?: error("Cannot open file")
                SharedTabFile.decode(String(raw, Charsets.UTF_8)).map { it.toString() }
            }
            main.post {
                if (activity.isDestroyed) return@post
                val urls = decoded.getOrNull()
                if (urls == null) {
                    importedUrls = emptyList()
                    updatePreview()
                    setStatus(L("Datei ist keine gültige Tab-Freigabe.", "File is not a valid tab share."))
                    return@post
                }
                val allowed = urls.filter(allowsUrl)
                val blocked = urls.size - allowed.size
                importedUrls = allowed
                updatePreview()
                setStatus(
                    when {
                        allowed.isEmpty() && blocked > 0 -> L(
                            "Alle $blocked Tabs werden von der Profil-Richtlinie blockiert.",
                            "All $blocked tabs are blocked by profile policy.",
                        )
                        allowed.isEmpty() -> L("Keine Tabs in dieser Datei.", "No tabs in this file.")
                        blocked > 0 -> L(
                            "${allowed.size} Tabs bereit ($blocked blockiert).",
                            "${allowed.size} tabs ready ($blocked blocked).",
                        )
                        else -> L("${allowed.size} Tabs bereit.", "${allowed.size} tabs ready.")
                    },
                )
            }
        }.start()
    }

    fun handleExportUri(uri: Uri) {
        val bytes = pendingExport ?: if (canShare()) SharedTabFile.snapshot(tabsForSharing()) else null
        pendingExport = null
        if (bytes == null) {
            setStatus(L("Keine teilbaren Tabs offen.", "No shareable tabs open."))
            return
        }
        setStatus(L("Tab-Freigabe wird gespeichert …", "Saving tab share …"))
        val resolver = activity.applicationContext.contentResolver
        Thread {
            val ok = runCatching {
                resolver.openOutputStream(uri)?.use { out ->
                    out.write(bytes)
                    out.flush()
                } ?: error("Cannot open output")
            }.isSuccess
            main.post {
                if (activity.isDestroyed) return@post
                setStatus(
                    if (ok) L("Tab-Freigabe gespeichert.", "Tab share saved.")
                    else L("Tab-Freigabe konnte nicht gespeichert werden.", "Could not save tab share."),
                )
            }
        }.start()
    }

    private fun setStatus(text: String) {
        statusView?.text = text
    }

    private fun updatePreview() {
        adapter.notifyDataSetChanged()
        val count = importedUrls.size
        listContainer?.visibility = if (count > 0) View.VISIBLE else View.GONE
        openButton?.apply {
            visibility = if (count > 0) View.VISIBLE else View.GONE
            text = if (count == 1) L("1 Tab öffnen", "Open 1 tab") else L("$count Tabs öffnen", "Open $count tabs")
        }
    }

    private fun readBounded(input: java.io.InputStream, maxBytes: Int): ByteArray {
        val out = ByteArrayOutputStream()
        val buffer = ByteArray(8192)
        var total = 0
        while (true) {
            val read = input.read(buffer)
            if (read < 0) break
            total += read
            require(total <= maxBytes) { "Tab share file exceeds $maxBytes bytes" }
            out.write(buffer, 0, read)
        }
        return out.toByteArray()
    }

    private inner class PreviewAdapter : BaseAdapter() {
        override fun getCount() = importedUrls.size
        override fun getItem(position: Int) = importedUrls[position]
        override fun getItemId(position: Int) = position.toLong()

        override fun getView(position: Int, convertView: View?, parent: ViewGroup): View {
            val view = (convertView as? TextView) ?: activity.label("", 13f, R.color.ink).apply {
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.MIDDLE
                setPadding(activity.dp(12), activity.dp(10), activity.dp(12), activity.dp(10))
                minimumHeight = activity.dp(40)
            }
            view.text = importedUrls[position]
            return view
        }
    }
}
