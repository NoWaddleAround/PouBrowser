package com.nowaddlearound.poubrowser

import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import java.net.URI

internal object BrowserPolicy {
    class SearchEngine private constructor(val id: String, val name: String, val custom: SearchEngineDraft?,
        private val base: HttpUrl, private val prefix: String, private val suffix: String, private val fillsPath: Boolean) {
        fun url(query: String): HttpUrl? {
            val raw = prefix + percentEncode(query, "-._~") + suffix
            if (fillsPath) {
                val path = runCatching { URI(raw).rawPath }.getOrNull() ?: return null
                if (path.split('/').any(::isDotSegment)) return null
            }
            return webUrl(raw)?.takeIf { it.isHttps && it.host == base.host && it.port == base.port }
        }

        companion object {
            private const val MARKER = "poubrowser-search-placeholder"
            private val malformedEscape = Regex("%(?![0-9a-f]{2})", RegexOption.IGNORE_CASE)
            private val keywordPattern = Regex("[a-z0-9_-]{0,24}")

            fun builtin(name: String, template: String) = requireNotNull(fromTemplate(name, name, template, null))

            fun custom(draft: SearchEngineDraft): SearchEngine? {
                val entry = draft.copy(name = draft.name.trim(), keyword = draft.keyword.trim().lowercase(), template = draft.template.trim())
                if (entry.name.isEmpty() || entry.name.length > 60 || entry.name.any(::isControlOrFormat) ||
                    !keywordPattern.matches(entry.keyword)) return null
                return fromTemplate(entry.id.toString(), entry.name, entry.template, entry)
            }

            private fun fromTemplate(id: String, name: String, template: String, custom: SearchEngineDraft?): SearchEngine? {
                val pieces = template.split("%s")
                if (template.toByteArray().size > 2048 || pieces.size != 2 || !template.startsWith("https://", ignoreCase = true) ||
                    template.any { it == '\\' || it.isWhitespace() || isControlOrFormat(it) }) return null
                var marker = MARKER
                while (template.contains(marker)) marker += "-"
                val raw = pieces.joinToString(marker)
                if (malformedEscape.containsMatchIn(raw)) return null
                val uri = runCatching { URI(raw) }.getOrNull() ?: return null
                val authority = uri.rawAuthority ?: return null
                if (authority.contains('@') || authority.endsWith(':') ||
                    uri.rawPath.split('/').any(::isDotSegment)) return null
                val base = webUrl(raw)?.takeIf { it.isHttps } ?: return null
                val canonical = base.toString().split(marker)
                val fillsPath = base.encodedPath.contains(marker)
                val fillsValue = base.encodedQuery?.split('&')?.any { it.substringAfter('=', "").contains(marker) } == true
                if (canonical.size != 2 || !(fillsPath || fillsValue)) return null
                return SearchEngine(id, name, custom, base, canonical[0], canonical[1], fillsPath)
            }

            private fun isControlOrFormat(char: Char) = char.isISOControl() || char in '\u2028'..'\u2029' ||
                Character.getType(char) == Character.FORMAT.toInt()

            private fun isDotSegment(segment: String): Boolean {
                val value = segment.replace("%2e", ".", ignoreCase = true)
                return value == "." || value == ".."
            }

        }
    }

    private val webScheme = Regex("^https?://", RegexOption.IGNORE_CASE)

    /** The first is the default. */
    val searchEngines = listOf(
        SearchEngine.builtin("DuckDuckGo", "https://duckduckgo.com/?q=%s"),
        SearchEngine.builtin("Google", "https://www.google.com/search?q=%s"),
        SearchEngine.builtin("Brave Search", "https://search.brave.com/search?q=%s"),
        SearchEngine.builtin("Startpage", "https://www.startpage.com/sp/search?query=%s"),
        SearchEngine.builtin("Ecosia", "https://www.ecosia.org/search?q=%s"),
        SearchEngine.builtin("Bing", "https://www.bing.com/search?q=%s"),
    )
    private val otherScheme = Regex("^[a-z][a-z0-9+.-]*:", RegexOption.IGNORE_CASE)
    private val trackingParams = setOf(
        "utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content", "utm_id",
        "fbclid", "gclid", "dclid", "gbraid", "wbraid", "msclkid",
        "twclid", "ttclid", "yclid", "mc_eid", "igshid", "_hsenc", "_hsmi", "mkt_tok",
    )

    fun webUrl(raw: String): HttpUrl? {
        if (!webScheme.containsMatchIn(raw) || raw.any { it == '\\' || it.isISOControl() }) return null
        return raw.toHttpUrlOrNull()?.takeIf { it.username.isEmpty() && it.password.isEmpty() }
    }

    /**
     * Bounce links that only pass the visitor on, as Brave's debouncing skips them: host test, path test and the
     * parameter that holds the real address.
     */
    private class Bounce(val host: (String) -> Boolean, val path: (String) -> Boolean, val parameters: List<String>)
    private val google = Regex("""^(www\.)?google\.[a-z.]+$""")
    private val bounces = listOf(
        Bounce({ google.matches(it) }, { it == "/url" }, listOf("q", "url")),
        Bounce({ it == "l.facebook.com" || it == "lm.facebook.com" }, { it == "/l.php" }, listOf("u")),
        Bounce({ it == "l.instagram.com" }, { true }, listOf("u")),
        Bounce({ it == "out.reddit.com" }, { true }, listOf("url")),
        Bounce({ it == "youtube.com" || it == "www.youtube.com" || it == "m.youtube.com" }, { it == "/redirect" }, listOf("q")),
        Bounce({ it.endsWith(".safelinks.protection.outlook.com") }, { true }, listOf("url")),
        Bounce({ it == "steamcommunity.com" }, { it.startsWith("/linkfilter") }, listOf("url", "u")),
        Bounce({ it == "vk.com" || it == "m.vk.com" }, { it == "/away.php" }, listOf("to")),
        Bounce({ it == "slack-redir.net" }, { it == "/link" }, listOf("url")),
    )

    /** The address a bounce link passes on to, or null when `url` is none. */
    fun unbounced(url: HttpUrl): HttpUrl? {
        val host = url.host.lowercase()
        val path = url.encodedPath.lowercase()
        val bounce = bounces.firstOrNull { it.host(host) && it.path(path) } ?: return null
        return bounce.parameters.firstNotNullOfOrNull { name -> url.queryParameter(name)?.trim()?.let(::webUrl) }
    }

    /** Strips known ad and campaign click-ID parameters while leaving login/OAuth callbacks untouched. */
    fun cleanUrl(url: HttpUrl): HttpUrl {
        if (url.querySize == 0) return url
        unbounced(url)?.let { return cleanUrl(it) }
        val lowerPath = url.encodedPath.lowercase()
        if ("oauth" in lowerPath || "callback" in lowerPath || "login" in lowerPath ||
            "signin" in lowerPath || "authorize" in lowerPath || "sso" in lowerPath
        ) return url
        var stripped = false
        val builder = url.newBuilder().query(null)
        for (index in 0 until url.querySize) {
            val name = url.queryParameterName(index)
            if (name.lowercase() in trackingParams) {
                stripped = true
            } else {
                builder.addQueryParameter(name, url.queryParameterValue(index))
            }
        }
        return if (stripped) builder.build() else url
    }

    fun searchUrl(query: String, engine: SearchEngine = searchEngines[0]): HttpUrl? = engine.url(query)

    fun destination(raw: String, engine: SearchEngine = searchEngines[0]): HttpUrl? {
        val input = raw.trim()
        if (input.isEmpty()) return null
        if (webScheme.containsMatchIn(input)) return webUrl(input)?.let(::cleanUrl)
        if (input.contains("://")) return null
        val authority = input.takeWhile { it !in "/?#" }
        val looksLikeHost = authority.contains('.') || authority.startsWith('[') ||
            authority.substringBefore(':').equals("localhost", ignoreCase = true)
        if (looksLikeHost && input.none(Char::isWhitespace)) {
            // Servers on this device or the home network rarely speak HTTPS, as in Chrome's address bar.
            val scheme = if (webUrl("http://$input")?.let { isLocal(it.host) } == true) "http" else "https"
            return webUrl("$scheme://$input")?.let(::cleanUrl)
        }
        if (otherScheme.containsMatchIn(input) && input.none(Char::isWhitespace)) return null
        return searchUrl(input, engine)
    }

    fun homeShortcutLabel(title: String, fallback: String, max: Int): String {
        val label = buildString {
            title.codePoints().forEach { scalar ->
                when {
                    Character.isWhitespace(scalar) || Character.isSpaceChar(scalar) -> append(' ')
                    Character.isISOControl(scalar) || scalar in 0xd800..0xdfff -> Unit
                    Character.getType(scalar) == Character.FORMAT.toInt() && scalar != 0x200c && scalar != 0x200d -> Unit
                    else -> appendCodePoint(scalar)
                }
            }
        }.trim()
        val length = minOf(max, label.codePointCount(0, label.length))
        val shortened = label.substring(0, label.offsetByCodePoints(0, length)).trimEnd()
        return shortened.takeIf { it.codePoints().anyMatch { scalar ->
            val type = Character.getType(scalar)
            !Character.isSpaceChar(scalar) && type != Character.FORMAT.toInt() && type != Character.NON_SPACING_MARK.toInt()
        } } ?: fallback.take(max)
    }

    /**
     * Whether a navigation goes where the user tapped. A link must match up to the fragment. A form
     * adds its fields as the query, so there only the page counts.
     */
    fun sameTarget(tapped: HttpUrl, to: HttpUrl, form: Boolean): Boolean {
        val a = tapped.newBuilder().fragment(null)
        val b = to.newBuilder().fragment(null)
        if (form) {
            a.query(null)
            b.query(null)
        }
        return a.build() == b.build()
    }

    /**
     * Cookie lines that expire every cookie named in `header` (a `Cookie` header as CookieManager gives it),
     * once host-only and once for the host and each parent domain up to `site`.
     * shortcut: only cookies with `Path=/` are matched; others need the platform's per-site delete.
     */
    fun expiringCookies(header: String?, host: String, site: String): List<String> {
        val names = header.orEmpty().split(';').map { it.substringBefore('=').trim() }.filter { it.isNotEmpty() }.distinct()
        val domains = generateSequence(host) { it.substringAfter('.', "") }.takeWhile { it == site || it.endsWith(".$site") }
        val scopes = listOf("") + domains.map { "; Domain=$it" }
        return names.flatMap { name -> scopes.map { "$name=; Max-Age=0; Path=/; Secure$it" } }
    }

    /** One rule per selector, so a selector the browser cannot parse does not void the others. */
    fun hidingCss(selectors: Collection<String>): String =
        selectors.filter { it.isNotBlank() && '{' !in it && '}' !in it }.sorted().joinToString("\n") { "$it { display: none !important }" }

    /**
     * A link that opens `url` with `selected` marked (Chrome's and Safari's "Copy link to highlight"):
     * short selections whole, longer ones by their first and last five words.
     */
    fun textFragment(url: HttpUrl, selected: String): String? {
        val words = selected.trim().split(Regex("\\s+")).filter { it.isNotEmpty() }
        if (words.isEmpty()) return null
        val whole = words.joinToString(" ")
        val directive = if (whole.length <= 300 && words.size <= 10) encodeFragment(whole)
            else encodeFragment(words.take(5).joinToString(" ")) + "," + encodeFragment(words.takeLast(5).joinToString(" "))
        return url.newBuilder().fragment(null).build().toString() + "#:~:text=" + directive
    }

    /** Percent-encoding for a text directive: only letters, digits and `._~` stay; `-`, `,` and `&` have meaning there. */
    private fun encodeFragment(text: String) = percentEncode(text, "._~")

    private fun percentEncode(text: String, safePunctuation: String) = buildString {
        for (byte in text.toByteArray(Charsets.UTF_8)) {
            val value = byte.toInt() and 0xff
            val char = value.toChar()
            if (char in 'a'..'z' || char in 'A'..'Z' || char in '0'..'9' || char in safePunctuation) append(char)
            else append('%').append("0123456789ABCDEF"[value ushr 4]).append("0123456789ABCDEF"[value and 0xf])
        }
    }

    /**
     * The https address to try first for an http page, as in Chrome's HTTPS-First mode; null for the home
     * network, single names ("router") and plain IP addresses, which rarely have certificates.
     */
    fun httpsFirst(url: HttpUrl): HttpUrl? {
        if (url.scheme != "http" || url.port != 80 || isLocal(url.host) || '.' !in url.host ||
            url.host.all { it.isDigit() || it == '.' } || ':' in url.host) return null
        return url.newBuilder().scheme("https").build()
    }

    /** Text in pieces the speech engine takes (`limit` characters), cut at paragraph or sentence ends where possible. */
    fun speechPieces(text: String, limit: Int): List<String> {
        val pieces = mutableListOf<String>()
        var rest = text.trim()
        while (rest.isNotEmpty()) {
            if (rest.length <= limit) {
                pieces += rest
                break
            }
            val window = rest.substring(0, limit)
            val cut = listOf(window.lastIndexOf('\n'), window.lastIndexOf(". "), window.lastIndexOf(' ')).firstOrNull { it > limit / 2 } ?: limit
            val end = if (cut == limit) limit else cut + 1
            pieces += rest.substring(0, end).trim()
            rest = rest.substring(end).trim()
        }
        return pieces.filter { it.isNotEmpty() }
    }

    fun site(url: HttpUrl): String = url.topPrivateDomain() ?: url.host.trimEnd('.')

    fun permissionOrigin(url: HttpUrl): String? {
        if (!url.isHttps && url.host !in setOf("localhost", "127.0.0.1", "::1")) return null
        return url.newBuilder().username("").password("").encodedPath("/").query(null).fragment(null).build().toString()
    }

    /** This device or the local network: loopback, private IPv4 ranges, link-local, localhost, .local. */
    fun isLocal(host: String): Boolean {
        val name = host.lowercase().trimEnd('.')
        if (name == "localhost" || name.endsWith(".localhost") || name.endsWith(".local")) return true
        if (name == "::1" || name.startsWith("fe80:") || name.startsWith("fc") || name.startsWith("fd")) return ':' in name
        val parts = name.split('.').map { it.toIntOrNull() ?: return false }
        if (parts.size != 4) return false
        val (a, b) = parts
        return a == 127 || a == 10 || a == 192 && b == 168 || a == 172 && b in 16..31 || a == 169 && b == 254
    }

    /** The entry of `sites` that `host` is, or is a subdomain of. */
    fun blockedSite(host: String, sites: Set<String>): String? =
        generateSequence(host.lowercase().trimEnd('.')) { it.substringAfter('.', "") }
            .takeWhile { it.isNotEmpty() }.firstOrNull { it in sites }

    /** A typed address as a site key: "https://www.Example.com/x" → "example.com"; null when it is none. */
    fun siteOf(raw: String): String? {
        val input = raw.trim()
        if (input.isEmpty() || input.any(Char::isWhitespace)) return null
        val url = webUrl(if (webScheme.containsMatchIn(input)) input else "https://$input") ?: return null
        return site(url).takeIf { '.' in it }
    }

    fun allowsNavigation(
        from: HttpUrl?,
        to: HttpUrl,
        userGesture: Boolean,
        serverRedirect: Boolean,
        trustedChain: Boolean,
    ): Boolean = from == null || site(from) == site(to) || userGesture || (serverRedirect && trustedChain)
}
