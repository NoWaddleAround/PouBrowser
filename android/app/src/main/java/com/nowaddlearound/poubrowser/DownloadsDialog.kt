package com.nowaddlearound.poubrowser

import android.app.Activity
import android.app.AlertDialog
import android.app.DownloadManager
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.text.format.Formatter
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.BaseAdapter
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ListView
import android.widget.ProgressBar
import android.widget.Toast

internal class DownloadsDialog(
    private val activity: Activity,
    private val downloads: MediaDownloads,
    val isPrivate: Boolean,
    private val resume: (MediaDownloads.Item) -> Boolean,
) {
    private val main = Handler(Looper.getMainLooper())
    private var items = downloads.items(isPrivate)
    private var lastRows: List<Pair<DownloadState, DownloadProgress?>> = emptyList()
    private var dialog: AlertDialog? = null
    private var itemDialog: AlertDialog? = null
    private val rows = Rows()
    private val update = object : Runnable {
        override fun run() {
            if (dialog?.isShowing != true || activity.isDestroyed) return
            refresh()
            main.postDelayed(this, 350)
        }
    }

    fun show() {
        val list = ListView(activity).apply {
            adapter = rows
            setOnItemClickListener { _, _, index, _ ->
                items.getOrNull(index)?.let { item ->
                    if (item.state == DownloadState.COMPLETE) open(item) else actions(item)
                }
            }
            setOnItemLongClickListener { _, _, index, _ ->
                val item = items.getOrNull(index) ?: return@setOnItemLongClickListener false
                actions(item)
                true
            }
        }
        val empty = activity.label(L("Noch keine Downloads", "No downloads yet"), 15f, R.color.muted).apply {
            gravity = Gravity.CENTER
            minimumHeight = activity.dp(104)
        }
        val content = FrameLayout(activity).apply {
            addView(list, FrameLayout.LayoutParams(-1, -2))
            addView(empty, FrameLayout.LayoutParams(-1, -2))
        }
        list.emptyView = empty
        dialog = AlertDialog.Builder(activity)
            .setTitle(if (isPrivate) L("Private Downloads", "Private downloads") else L("Downloads", "Downloads"))
            .setView(content)
            .setNeutralButton(L("Systemordner", "System Downloads")) { _, _ ->
                runCatching { activity.startActivity(Intent(DownloadManager.ACTION_VIEW_DOWNLOADS)) }
                    .onFailure { toast(L("Keine Downloads-App auf diesem Gerät", "No downloads app on this device")) }
            }
            .setPositiveButton(L("Fertig", "Done"), null)
            .setOnDismissListener { main.removeCallbacks(update) }
            .create().also(::showWindow)
        update.run()
    }

    fun dismiss() {
        main.removeCallbacks(update)
        itemDialog?.dismiss()
        itemDialog = null
        dialog?.dismiss()
        dialog = null
    }

    private fun refresh() {
        val updated = downloads.items(isPrivate)
        val state = updated.map { it.state to it.transfer?.progress }
        if (items == updated && lastRows == state) return
        items = updated
        lastRows = state
        rows.notifyDataSetChanged()
    }

    private fun actions(item: MediaDownloads.Item) {
        val actions = mutableListOf<Pair<String, () -> Unit>>()
        when (item.state) {
            DownloadState.RUNNING, DownloadState.PROCESSING -> {
                if (item.transfer?.canPause == true) actions += L("Pausieren", "Pause") to { item.transfer?.pause(); Unit }
                actions += L("Download abbrechen", "Cancel download") to { item.transfer?.cancel(); Unit }
            }
            DownloadState.COMPLETE, DownloadState.PAUSED, DownloadState.FAILED, DownloadState.CANCELLED -> {
                if (item.canRetry) {
                    val title = if (item.hasPartial) L("Fortsetzen", "Resume") else L("Erneut versuchen", "Retry")
                    actions += title to {
                        if (!resume(item)) toast(L("Download kann gerade nicht fortgesetzt werden.", "The download could not be resumed."))
                    }
                }
                actions += L("Aus Liste entfernen", "Remove from list") to { downloads.removeFromList(item) }
            }
            else -> return
        }
        val labels = actions.map { it.first }.toTypedArray()
        itemDialog = AlertDialog.Builder(activity).setTitle(item.name).setItems(labels) { _, index ->
            actions[index].second()
            refresh()
        }.setNegativeButton(L("Schließen", "Close"), null).create().also(::showWindow)
    }

    private fun open(item: MediaDownloads.Item) {
        val file = item.file ?: return
        val uri = downloads.contentUri(file)
        val opened = uri != null && runCatching {
            activity.contentResolver.openFileDescriptor(uri, "r")?.use { }
                ?: error("File unavailable")
            activity.startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(uri, file.mime)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
        }.isSuccess
        if (opened) dismiss() else toast(L("Datei lässt sich nicht öffnen.", "Could not open the file."))
    }

    private fun toast(text: String) = Toast.makeText(activity, text, Toast.LENGTH_SHORT).show()

    private fun showWindow(window: AlertDialog) {
        if (isPrivate) window.window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        window.show()
    }

    private inner class Rows : BaseAdapter() {
        override fun getCount() = items.size
        override fun getItem(position: Int) = items[position]
        override fun getItemId(position: Int) = position.toLong()

        override fun getView(position: Int, convertView: View?, parent: ViewGroup): View {
            val row = (convertView as? Row) ?: Row()
            row.bind(getItem(position))
            return row
        }
    }

    private inner class Row : LinearLayout(activity) {
        private val name = activity.label("", 16f).apply {
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        private val status = activity.label("", 13f, R.color.muted)
        private val progress = ProgressBar(activity, null, android.R.attr.progressBarStyleHorizontal).apply {
            max = 100
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }

        init {
            orientation = VERTICAL
            setPadding(activity.dp(18), activity.dp(10), activity.dp(18), activity.dp(10))
            addView(name)
            addView(status)
            addView(progress, LayoutParams(-1, activity.dp(8)))
        }

        fun bind(item: MediaDownloads.Item) {
            name.text = item.name
            val amount = item.transfer?.progress ?: DownloadProgress()
            val transferred = Formatter.formatFileSize(activity, amount.bytes)
            status.text = when (item.state) {
                DownloadState.RUNNING -> if (amount.total > 0) {
                    val total = Formatter.formatFileSize(activity, amount.total)
                    "$transferred / $total · " + L("Tippen für Optionen", "Tap for options")
                } else "$transferred · " + L("Tippen für Optionen", "Tap for options")
                DownloadState.PROCESSING -> L("Tonspur wird verarbeitet · Tippen zum Abbrechen", "Processing audio · Tap to cancel")
                DownloadState.PUBLISHING -> L("Wird gespeichert …", "Saving …")
                DownloadState.CANCELLING -> L("Wird abgebrochen …", "Cancelling …")
                DownloadState.PAUSING -> L("Wird pausiert …", "Pausing …")
                DownloadState.PAUSED -> L("Pausiert · Tippen zum Fortsetzen", "Paused · Tap to resume")
                DownloadState.CANCELLED -> L("Abgebrochen", "Cancelled")
                DownloadState.FAILED -> if (item.audioUnavailable) L("Keine AAC-Tonspur", "No AAC audio track") else L("Fehlgeschlagen", "Failed")
                DownloadState.COMPLETE -> L("Gespeichert · Tippen zum Öffnen", "Saved · Tap to open")
            }
            progress.visibility = if (item.state == DownloadState.RUNNING) VISIBLE else GONE
            progress.isIndeterminate = amount.total <= 0
            if (amount.total > 0) progress.progress = ((amount.bytes.toDouble() / amount.total) * 100).toInt().coerceIn(0, 100)
        }
    }
}
