package com.nowaddlearound.poubrowser

import android.os.Handler
import android.webkit.WebView
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import org.json.JSONObject
import java.util.UUID

internal enum class PasswordFillResult { FILLED, NO_FORM, NOT_CONFIRMED, PAGE_CHANGED }

internal class PasswordFillTarget(
    val origin: String,
    val isCurrent: () -> Boolean,
    private val send: (VaultLogin, (PasswordFillResult) -> Unit) -> Unit,
) {
    fun fill(login: VaultLogin, done: (PasswordFillResult) -> Unit) {
        if (login.origin == origin && isCurrent()) send(login, done) else done(PasswordFillResult.PAGE_CHANGED)
    }
}

internal class PasswordFill(
    private val view: WebView,
    script: String,
    private val main: Handler,
    private val isAttached: () -> Boolean,
) {
    private class Document(val origin: String, val token: String, val reply: JavaScriptReplyProxy)
    private class Request(val id: String, val document: Document, val current: () -> Boolean, val done: (PasswordFillResult) -> Unit)

    private var document: Document? = null
    private var pending: Request? = null
    private val timeout = Runnable { finish(PasswordFillResult.NOT_CONFIRMED) }

    init {
        val world = WebViewCompat.getExecutionWorld(view, "PouBrowser.PasswordFill")
        val rules = setOf("*")
        WebViewCompat.addWebMessageListener(view, "pouPasswordFill", rules, world) { sender, message, source, isMain, reply ->
            if (sender === view && isMain && isAttached()) {
                val origin = VaultLogin.allowedOrigin(BrowserPolicy.webUrl(source.toString()))
                val data = message.data
                if (origin != null && data != null && data.length <= 192) receive(origin, data, reply)
            }
        }
        try {
            WebViewCompat.addJavaScriptOnEvent(view, script, WebViewCompat.INJECTION_EVENT_DOCUMENT_END, rules, world)
        } catch (error: RuntimeException) {
            WebViewCompat.removeWebMessageListener(view, world, "pouPasswordFill")
            throw error
        }
    }

    fun resetDocument() {
        document = null
        finish(PasswordFillResult.PAGE_CHANGED)
    }

    fun target(origin: String, url: String, stillCurrent: () -> Boolean): PasswordFillTarget? {
        val source = document?.takeIf { it.origin == origin } ?: return null
        fun current() = document === source && isAttached() && stillCurrent()
        if (!current()) return null
        return PasswordFillTarget(origin, ::current) { login, done ->
            if (pending != null) {
                done(PasswordFillResult.NOT_CONFIRMED)
            } else {
                val id = UUID.randomUUID().toString()
                val payload = JSONObject().put("id", id).put("token", source.token)
                    .put("origin", origin).put("url", url).put("user", login.user).put("password", login.password)
                pending = Request(id, source, ::current, done)
                main.postDelayed(timeout, 2500)
                if (runCatching { source.reply.postMessage(payload.toString()) }.isFailure) finish(PasswordFillResult.NOT_CONFIRMED)
            }
        }
    }

    private fun receive(origin: String, raw: String, reply: JavaScriptReplyProxy) {
        val message = runCatching { JSONObject(raw) }.getOrNull() ?: return
        val token = message.opt("token") as? String ?: return
        if (token.length != 32 || token.any { it !in '0'..'9' && it !in 'a'..'f' }) return
        if (message.length() == 1) {
            val previous = document
            if (previous?.token != token || previous.origin != origin || previous.reply != reply) {
                document = Document(origin, token, reply)
                finish(PasswordFillResult.PAGE_CHANGED)
            }
            return
        }
        val request = pending ?: return
        val source = request.document
        if (source.reply == reply && source.token == token && source.origin == origin &&
            message.opt("id") == request.id && message.opt("filled") is Boolean) {
            finish(if (message.getBoolean("filled")) PasswordFillResult.FILLED else PasswordFillResult.NO_FORM)
        }
    }

    private fun finish(result: PasswordFillResult) {
        main.removeCallbacks(timeout)
        val request = pending
        pending = null
        if (request != null) request.done(if (request.current()) result else PasswordFillResult.PAGE_CHANGED)
    }

    companion object {
        fun supported() = WebViewFeature.isFeatureSupported(WebViewFeature.JS_INJECTION_IN_FRAME_AND_WORLD)
    }
}
