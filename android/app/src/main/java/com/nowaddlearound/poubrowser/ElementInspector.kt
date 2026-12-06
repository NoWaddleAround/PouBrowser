package com.nowaddlearound.poubrowser

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.webkit.WebView
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import org.json.JSONArray
import org.json.JSONObject

internal data class ElementRow(val id: Int, val label: String, val depth: Int)
internal data class ElementProperty(val name: String, val value: String)
internal data class ElementStyles(val rules: List<Rule>, val limited: Boolean) {
    data class Rule(val selector: String, val source: String, val declarations: List<String>)
}

internal data class ElementDetail(
    val id: Int,
    val html: String,
    val attributes: List<ElementProperty>,
    val computed: List<ElementProperty>,
    val box: List<Int>,
    val layout: List<ElementProperty>,
    val accessibility: List<ElementProperty>,
    val styles: ElementStyles,
)

internal data class ElementSnapshot(val rows: List<ElementRow>, val detail: ElementDetail?, val search: SearchStatus?) {
    enum class SearchStatus(val wireName: String) { COMPLETE("complete"), INVALID("invalid"), LIMITED("limited") }

    companion object {
        fun read(data: JSONObject): ElementSnapshot {
            val rows = data.optJSONArray("rows").objects(501).mapNotNull { row ->
                val id = row.optInt("id")
                if (id <= 0) null else ElementRow(id, row.optString("label").take(300), row.optInt("depth").coerceIn(0, 80))
            }
            val search = SearchStatus.entries.firstOrNull { it.wireName == data.optString("search") }
            return ElementSnapshot(rows, data.optJSONObject("detail")?.let(::detail), search)
        }

        fun detail(row: JSONObject): ElementDetail = ElementDetail(
            row.optInt("id"), row.optString("html").take(6000),
            properties(row, "attributes", 80), properties(row, "computed", 900),
            row.optJSONArray("box")?.let { values -> (0 until minOf(values.length(), 4)).map { values.optInt(it) } }.orEmpty(),
            properties(row, "layout", 10), properties(row, "accessibility", 10),
            styles(row.optJSONObject("styles")),
        )

        private fun styles(data: JSONObject?): ElementStyles {
            val rules = data?.optJSONArray("rules").objects(24).map { rule ->
                val declarations = rule.optJSONArray("declarations").objects(24).map {
                    val priority = if (it.optBoolean("important")) " !important" else ""
                    "${it.optString("name").take(256)}: ${it.optString("value").take(512)}$priority"
                }
                ElementStyles.Rule(rule.optString("selector").take(512), rule.optString("source").take(512), declarations)
            }
            return ElementStyles(rules, data?.optBoolean("limited") == true)
        }

        private fun properties(row: JSONObject, field: String, limit: Int) =
            row.optJSONArray(field).objects(limit).map { ElementProperty(it.optString("name").take(256), it.optString("value").take(1024)) }

        private fun JSONArray?.objects(limit: Int): List<JSONObject> =
            if (this == null) emptyList() else (0 until minOf(length(), limit)).mapNotNull(::optJSONObject)
    }
}

internal data class InspectorStorage(
    val ticket: String,
    val origin: WebsiteOrigin,
    val local: List<String>,
    val session: List<String>,
    val databases: List<String>,
    val caches: List<String>,
    val workers: List<String>,
    val cacheAvailable: Boolean,
    val workerAvailable: Boolean,
    val more: Boolean,
    val omitted: Int,
) {
    companion object {
        fun read(data: JSONObject): InspectorStorage? {
            val ticket = (data.opt("ticket") as? String)?.takeIf { it.length == 32 && it.all { c -> c in '0'..'9' || c in 'a'..'f' } }
                ?: return null
            val rawOrigin = data.opt("origin") as? String ?: return null
            val origin = WebsiteOrigin.from(BrowserPolicy.webUrl(rawOrigin))?.takeIf { it.address == rawOrigin } ?: return null
            fun names(field: String, exact: Boolean = false): List<String> {
                val values = data.optJSONArray(field) ?: return emptyList()
                return (0 until minOf(values.length(), 100)).mapNotNull {
                    val name = values.opt(it) as? String ?: return@mapNotNull null
                    if (exact) name.takeIf { it.length <= 1024 } else name.take(1024)
                }
            }
            return InspectorStorage(ticket, origin, names("local", exact = true), names("session", exact = true),
                names("databases"), names("caches", exact = true), names("workers", exact = true),
                data.optBoolean("cacheAvailable"), data.optBoolean("workerAvailable"),
                data.optBoolean("more"), data.optInt("omitted").coerceIn(0, 400))
        }
    }
}

internal data class InspectorStorageItem(val revision: Int, val value: String?)

/** Per WebView. The reply proxy addresses the same frame and isolated world that sent the message. */
internal class ElementInspector(
    view: WebView,
    script: String,
    private val isAttached: () -> Boolean,
    private val canInspect: () -> Boolean,
    private val currentOrigin: () -> WebsiteOrigin?,
    private val changed: () -> Unit,
    private val openContextMenu: () -> Unit,
) {
    enum class Section { ELEMENTS, STORAGE, PERFORMANCE }
    enum class SearchMode(val title: String, val wireName: String) { TEXT("Text", "text"), CSS("CSS", "css"), XPATH("XPath", "xpath") }
    private data class Request(val id: Int, val frame: JavaScriptReplyProxy, val action: String, val reply: ((JSONObject?) -> Unit)?)

    private var main: JavaScriptReplyProxy? = null
    private val frames = linkedSetOf<JavaScriptReplyProxy>()
    private var selectedFrame: JavaScriptReplyProxy? = null
    private var contextFrame: JavaScriptReplyProxy? = null
    private var contextTime = 0L
    private var secondaryClick = 0L
    private var serial = 0
    private var awaiting: Request? = null
    private var picker: Int? = null
    private var section: Section? = null
    private var removingResource = false
    private val ui = Handler(Looper.getMainLooper())
    private val requestTimeout = Runnable {
        val pending = clearRequest() ?: return@Runnable
        pending.reply?.invoke(null)
        if (pending.frame != main) forgetFrame(pending.frame) else {
            unavailable = true
            changed()
        }
    }

    var snapshot: ElementSnapshot? = null
        private set
    var storage: InspectorStorage? = null
        private set
    private var performanceSnapshot: InspectorPerformance? = null
    val performance: InspectorPerformance?
        get() = performanceSnapshot?.takeIf {
            section == Section.PERFORMANCE && !unavailable && canInspect() && currentOrigin() != null
        }
    var storageOffset = 0
        private set
    var unavailable = false
        private set
    var frameRevision = 0
        private set
    val picking get() = picker != null
    val canSearch get() = section == Section.ELEMENTS && !picking && canInspect() &&
        (selectedFrame ?: main) != null && currentOrigin() != null

    init {
        val world = WebViewCompat.getExecutionWorld(view, "PouBrowser.Elements")
        val origins = setOf("*")
        WebViewCompat.addWebMessageListener(view, "pouElements", origins, world) { _, message, origin, isMain, frame ->
            val source = BrowserPolicy.webUrl(origin.toString())
            if (isAttached() && source != null) {
                message.data?.let { receive(it, isMain, frame, WebsiteOrigin.from(source)) }
            }
        }
        try {
            WebViewCompat.addJavaScriptOnEvent(view, script, WebViewCompat.INJECTION_EVENT_DOCUMENT_END, origins, world)
        } catch (error: RuntimeException) {
            WebViewCompat.removeWebMessageListener(view, world, "pouElements")
            throw error
        }
    }

    fun resetDocument() {
        cancelPicker()
        main = null
        frames.clear()
        selectedFrame = null
        frameRevision++
        contextFrame = null
        secondaryClick = 0L
        clearRequest()
        removingResource = false
        snapshot = null
        storage = null
        performanceSnapshot = null
        storageOffset = 0
        unavailable = false
        changed()
    }

    fun show(value: Section?) {
        if (section == value) return
        cancelPicker()
        section = value
        clearRequest()
        removingResource = false
        snapshot = null
        selectedFrame = null
        storage = null
        performanceSnapshot = null
        storageOffset = 0
        unavailable = false
        if (value != null) refresh() else changed()
    }

    fun refresh() {
        if (!canInspect() || removingResource) return
        when (section) {
            Section.ELEMENTS -> (selectedFrame ?: main)?.let {
                val clearingSearch = snapshot?.search != null
                if (clearingSearch) snapshot = null
                request("snapshot", it)
                if (clearingSearch) changed()
            }
            Section.STORAGE -> main?.let { request("storage", it, JSONObject().put("offset", storageOffset)) }
            Section.PERFORMANCE -> refreshPerformance()
            null -> return
        }
    }

    fun refreshPerformance() {
        if (section == Section.PERFORMANCE && canInspect() && currentOrigin() != null) {
            if (unavailable) performanceSnapshot = null
            main?.let { request("performance", it) }
        }
    }

    fun startPicker(): Boolean {
        val primary = main ?: return false
        if (!canInspect() || section != Section.ELEMENTS) return false
        if (picking) {
            cancelPicker()
            changed()
            return true
        }
        clearRequest()
        val id = ++serial
        if (!post(primary, "start", id)) return false
        picker = id
        for (frame in frames) post(frame, "start", id)
        changed()
        return true
    }

    fun contextAction(): (() -> Boolean)? {
        val frame = contextFrame ?: return null
        val opened = contextTime
        if (!canInspect() || SystemClock.uptimeMillis() - opened > 1500) return null
        return {
            if (!canInspect() || section != Section.ELEMENTS || contextFrame != frame ||
                contextTime != opened || SystemClock.uptimeMillis() - opened > 30_000
            ) {
                false
            } else {
                contextFrame = null
                cancelPicker()
                readFrame("context", frame)
                true
            }
        }
    }

    fun noteSecondaryClick() {
        secondaryClick = SystemClock.uptimeMillis()
    }

    fun select(id: Int) {
        if (section != Section.ELEMENTS || picking || !canInspect() || snapshot?.rows?.any { it.id == id } != true) return
        (selectedFrame ?: main)?.let { request("select", it, JSONObject().put("id", id)) }
    }

    fun search(mode: SearchMode, query: String): Boolean {
        if (!canSearch || query.isBlank() || query.length > 512) return false
        val frame = selectedFrame ?: main ?: return false
        snapshot = null
        request("search", frame, JSONObject().put("mode", mode.wireName).put("query", query))
        changed()
        return true
    }

    fun edit(expected: ElementSnapshot, kind: String, name: String, value: String) {
        val id = expected.detail?.id ?: return
        if (snapshot !== expected || picking || !canInspect() || section != Section.ELEMENTS ||
            kind !in setOf("style", "attribute", "html") || name.length > 256 || value.length > 32768
        ) return
        (selectedFrame ?: main)?.let { frame ->
            request("edit", frame, JSONObject().put("id", id).put("kind", kind).put("name", name).put("value", value))
        }
    }

    fun readHTML(expected: ElementSnapshot, done: (String?) -> Unit) {
        val id = expected.detail?.id
        val frame = selectedFrame ?: main
        if (id == null || frame == null || snapshot !== expected || picking || !canInspect() || section != Section.ELEMENTS) {
            done(null)
            return
        }
        request("outerHTML", frame, JSONObject().put("id", id)) { data ->
            done((data?.opt("html") as? String)?.takeIf { it.length <= 32768 })
        }
    }

    fun showsStorage(expected: InspectorStorage): Boolean {
        val current = storage ?: return false
        return section == Section.STORAGE && canInspect() && currentOrigin() == expected.origin &&
            current.ticket == expected.ticket && current.origin == expected.origin
    }

    fun showStoragePage(offset: Int) {
        if (section != Section.STORAGE || !canInspect() || removingResource || offset !in 0..2_000_000) return
        storageOffset = offset
        storage = null
        refresh()
        changed()
    }

    fun readStorageItem(expected: InspectorStorage, area: String, name: String, done: (InspectorStorageItem?) -> Unit) {
        val frame = main
        if (frame == null || removingResource || !showsStorage(expected) || name.length > 1024) return done(null)
        request("storageItem", frame, storageArgs(expected, area, name)) { data ->
            val value = (data?.opt("value") as? String)?.takeIf { it.length <= 32768 }
            val revision = data?.optInt("revision", 0)?.takeIf { it > 0 }
            done(revision?.let { InspectorStorageItem(it, value) })
        }
    }

    fun setStorageItem(expected: InspectorStorage, area: String, name: String, revision: Int?, value: String?, done: (String?) -> Unit) {
        val frame = main
        if (frame == null || removingResource || !showsStorage(expected) || name.length > 1024 ||
            (value?.length ?: 0) > 32768) return done(null)
        val args = storageArgs(expected, area, name).put("expected", revision ?: JSONObject.NULL).put("value", value ?: JSONObject.NULL)
        request("setStorageItem", frame, args) { data -> done(data?.optString("status")) }
    }

    fun removeStorageResource(expected: InspectorStorage, area: String, name: String, done: (String?) -> Unit) {
        val frame = main
        val names = when (area) {
            "cache" -> storage?.caches
            "worker" -> storage?.workers
            else -> null
        }
        if (frame == null || removingResource || !showsStorage(expected) || names?.contains(name) != true) return done(null)
        removingResource = true
        request("removeStorageResource", frame, storageArgs(expected, area, name)) { data ->
            removingResource = false
            done(data?.optString("status")?.takeIf { showsStorage(expected) })
        }
    }

    private fun storageArgs(expected: InspectorStorage, area: String, name: String) = JSONObject()
        .put("ticket", expected.ticket).put("origin", expected.origin.address).put("area", area).put("name", name)

    private fun readFrame(action: String, frame: JavaScriptReplyProxy) {
        if ((selectedFrame ?: main) != frame) frameRevision++
        selectedFrame = frame
        snapshot = null
        request(action, frame)
        changed()
    }

    private fun receive(text: String, isMain: Boolean, frame: JavaScriptReplyProxy, source: WebsiteOrigin?) {
        if (text == "ready") {
            if (isMain) {
                main = frame
                refresh()
                changed()
            } else {
                if (frames.size == 64) frames.remove(frames.first())
                frames.add(frame)
                picker?.let { post(frame, "start", it) }
            }
            return
        }
        if (text == "depart") {
            if (frame == main) resetDocument() else forgetFrame(frame)
            return
        }
        if (text == "context") {
            if (canInspect()) {
                contextFrame = frame
                contextTime = SystemClock.uptimeMillis()
                if (secondaryClick > 0 && contextTime - secondaryClick <= 650) {
                    secondaryClick = 0
                    openContextMenu()
                }
            }
            return
        }
        if (section == null || !canInspect() || text.length > 2_000_000) return
        val message = runCatching { JSONObject(text) }.getOrNull() ?: return
        val id = message.optInt("request", -1)
        val event = message.optString("event")
        if (event.isNotEmpty()) {
            if (picker != id || (frame != main && frame !in frames)) return
            if (event == "pick") {
                cancelPicker()
                readFrame("snapshot", frame)
            } else if (event == "cancel") {
                cancelPicker()
            }
            changed()
            return
        }
        val pending = awaiting ?: return
        if (id != pending.id || frame != pending.frame) return
        clearRequest()
        val data = message.optJSONObject("data")
        if (pending.reply != null) {
            pending.reply.invoke(data)
            return
        }
        if (pending.action == "performance") {
            performanceSnapshot = if (isMain && source != null && source == currentOrigin()) {
                data?.let { InspectorPerformance.read(it, source) }
            } else null
            unavailable = performanceSnapshot == null
            changed()
            return
        }
        unavailable = data == null
        if (data != null) {
            when (pending.action) {
                "select" -> snapshot = snapshot?.copy(detail = ElementSnapshot.detail(data))
                "storage" -> storage = InspectorStorage.read(data)?.takeIf { isMain && it.origin == source }
                else -> snapshot = ElementSnapshot.read(data)
            }
        }
        if (pending.action == "storage" && (data == null || storage == null)) {
            storage = null
            unavailable = true
        }
        changed()
    }

    private fun request(action: String, frame: JavaScriptReplyProxy, args: JSONObject = JSONObject(), reply: ((JSONObject?) -> Unit)? = null) {
        clearRequest()
        val id = ++serial
        awaiting = Request(id, frame, action, reply)
        unavailable = !post(frame, action, id, args)
        if (unavailable) {
            clearRequest()
            reply?.invoke(null)
            changed()
        } else ui.postDelayed(requestTimeout, 2500)
    }

    private fun clearRequest(): Request? {
        ui.removeCallbacks(requestTimeout)
        val pending = awaiting
        awaiting = null
        return pending
    }

    private fun forgetFrame(frame: JavaScriptReplyProxy) {
        frames.remove(frame)
        if (contextFrame == frame) contextFrame = null
        if (awaiting?.frame == frame) clearRequest()
        if (selectedFrame == frame) {
            frameRevision++
            selectedFrame = null
            snapshot = null
            refresh()
            changed()
        }
    }

    fun stopPicking() {
        if (!picking) return
        cancelPicker()
        changed()
    }

    private fun cancelPicker() {
        val id = picker ?: return
        picker = null
        main?.let { post(it, "cancel", id) }
        for (frame in frames) post(frame, "cancel", id)
    }

    private fun post(frame: JavaScriptReplyProxy, action: String, id: Int, args: JSONObject = JSONObject()): Boolean =
        runCatching { frame.postMessage(args.put("action", action).put("request", id).toString()) }.isSuccess

    companion object {
        fun supported() = WebViewFeature.isFeatureSupported(WebViewFeature.JS_INJECTION_IN_FRAME_AND_WORLD)
    }
}
