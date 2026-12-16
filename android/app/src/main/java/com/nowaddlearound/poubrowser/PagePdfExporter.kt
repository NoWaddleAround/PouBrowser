package com.nowaddlearound.poubrowser

import android.content.Context
import android.graphics.pdf.PdfDocument
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.webkit.WebView
import kotlin.math.roundToInt

/** Renders the current WebView into an A4 PDF written to a user-selected document URI. */
object PagePdfExporter {
    private const val PAGE_WIDTH = 595
    private const val PAGE_HEIGHT = 842
    private const val MARGIN = 20
    private const val MAX_PAGES = 100

    fun export(
        context: Context,
        webView: WebView,
        @Suppress("UNUSED_PARAMETER") title: String,
        targetUri: Uri,
        onDone: (Boolean) -> Unit,
    ) {
        val main = Handler(Looper.getMainLooper())
        val render = Runnable {
            val viewWidth = webView.width
            if (viewWidth <= 0) {
                onDone(false)
                return@Runnable
            }
            val printableWidth = PAGE_WIDTH - MARGIN * 2
            val printableHeight = PAGE_HEIGHT - MARGIN * 2
            val scale = printableWidth.toFloat() / viewWidth.toFloat()
            val pageStepPx = (printableHeight / scale).toInt().coerceAtLeast(1)
            val contentHeightPx = (webView.contentHeight * webView.resources.displayMetrics.density)
                .roundToInt().coerceAtLeast(webView.height.coerceAtLeast(1))
            val pageCount = ((contentHeightPx + pageStepPx - 1) / pageStepPx).coerceIn(1, MAX_PAGES)

            val savedScrollX = webView.scrollX
            val savedScrollY = webView.scrollY
            val pdf = PdfDocument()
            try {
                for (index in 0 until pageCount) {
                    val offsetY = index * pageStepPx
                    webView.scrollTo(0, offsetY)
                    val info = PdfDocument.PageInfo.Builder(PAGE_WIDTH, PAGE_HEIGHT, index + 1).create()
                    val page = pdf.startPage(info)
                    val canvas = page.canvas
                    canvas.save()
                    canvas.translate(MARGIN.toFloat(), MARGIN.toFloat())
                    canvas.clipRect(0f, 0f, printableWidth.toFloat(), printableHeight.toFloat())
                    canvas.scale(scale, scale)
                    canvas.translate(-webView.scrollX.toFloat(), -offsetY.toFloat())
                    webView.draw(canvas)
                    canvas.restore()
                    pdf.finishPage(page)
                }
            } catch (_: Throwable) {
                pdf.close()
                onDone(false)
                return@Runnable
            } finally {
                webView.scrollTo(savedScrollX, savedScrollY)
            }

            val resolver = context.applicationContext.contentResolver
            Thread {
                val ok = try {
                    resolver.openOutputStream(targetUri)?.use { out ->
                        pdf.writeTo(out)
                        out.flush()
                        true
                    } ?: false
                } catch (_: Throwable) {
                    false
                } finally {
                    pdf.close()
                }
                main.post { onDone(ok) }
            }.start()
        }
        if (Looper.myLooper() == Looper.getMainLooper()) render.run() else main.post(render)
    }
}
