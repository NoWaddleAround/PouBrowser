package com.nowaddlearound.poubrowser

import android.app.Activity
import android.app.AlertDialog
import android.app.Dialog
import android.content.pm.PackageManager
import android.os.Build
import android.text.Editable
import android.text.InputType
import android.text.TextUtils
import android.text.TextWatcher
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.webkit.WebView
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.Switch
import android.widget.TextView
import android.widget.Toast
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat

internal class SettingsDialog(
    private val activity: Activity,
    private val session: BrowserSession,
    private val library: Library,
    private val profiles: BrowserProfiles,
    private val filterLists: TrackerBlocker,
    private val isDefaultBrowser: () -> Boolean,
    private val onOpenDefaultBrowserSettings: () -> Unit,
    private val onOpenProfiles: () -> Unit,
    private val onOpenSearchEngine: () -> Unit,
    private val onOpenSync: () -> Unit,
    private val onOpenTabShares: () -> Unit,
    private val onOpenSiteExceptions: () -> Unit,
    private val onOpenPasswords: () -> Unit,
    private val onOpenPasskeys: () -> Unit,
    private val onOpenDownloads: () -> Unit,
    private val onOpenStartPageShortcuts: () -> Unit,
    private val onShareLog: () -> Unit,
    private val onShowLicenses: () -> Unit,
    private val onClearAllData: () -> Unit,
    private val onStateChanged: () -> Unit,
) {
    private data class SearchEntry(
        val view: View,
        val keywords: String,
        val visibleWhenUnfiltered: () -> Boolean = { true },
    )

    private data class SectionHolder(
        val container: LinearLayout,
        val card: LinearLayout,
        val entries: MutableList<SearchEntry> = mutableListOf(),
        val dividers: MutableList<View> = mutableListOf(),
    )

    private var dialog: Dialog? = null
    private val sections = mutableListOf<SectionHolder>()
    private var searchInput: EditText? = null
    private var startupAddressRow: View? = null
    private var startupAddressValue: TextView? = null
    private var startupModeValue: TextView? = null
    private var trackingValue: TextView? = null
    private var trackingSummaryView: TextView? = null
    private var filterStatusView: TextView? = null
    private var defaultBrowserValue: TextView? = null
    private var profileValue: TextView? = null

    fun show() {
        dismiss()
        sections.clear()

        val root = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(activity.getColor(R.color.surface))
        }

        ViewCompat.setOnApplyWindowInsetsListener(root) { view, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.ime())
            view.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }

        val header = LinearLayout(activity).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(activity.dp(8), activity.dp(8), activity.dp(16), activity.dp(8))
            addView(
                activity.icon(R.drawable.ic_close, L("Schließen", "Close")) { dismiss() },
                LinearLayout.LayoutParams(activity.dp(48), activity.dp(48)),
            )
            addView(
                activity.label(L("Einstellungen", "Settings"), 22f, R.color.ink, bold = true).apply {
                    setPadding(activity.dp(8), 0, 0, 0)
                },
                LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f),
            )
        }
        root.addView(header, LinearLayout.LayoutParams(-1, -2))

        val search = EditText(activity).apply {
            background = activity.rounded(activity.getColor(R.color.field), 12)
            hint = L("Einstellungen durchsuchen …", "Search settings …")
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
                override fun afterTextChanged(s: Editable?) = applyFilter(s?.toString().orEmpty())
            })
        }
        searchInput = search
        root.addView(search, LinearLayout.LayoutParams(-1, -2).apply {
            setMargins(activity.dp(16), 0, activity.dp(16), activity.dp(12))
        })

        val content = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(activity.dp(16), 0, activity.dp(16), activity.dp(24))
        }

        buildBrowserAndProfileSection(content)
        buildStartupAndTabsSection(content)
        buildSearchAndToolsSection(content)
        buildPrivacyAndSecuritySection(content)
        buildDataAndStorageSection(content)
        buildAboutSection(content)

        val scroll = ScrollView(activity).apply {
            isFillViewport = true
            addView(content, ViewGroup.LayoutParams(-1, -2))
        }
        root.addView(scroll, LinearLayout.LayoutParams(-1, 0, 1f))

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
        d.show()
        applyFilter("")
    }

    fun dismiss() {
        dialog?.dismiss()
        dialog = null
    }

    private fun buildBrowserAndProfileSection(parent: LinearLayout) {
        val section = addSection(parent, L("Standardbrowser & Profil", "Default Browser & Profile"))
        val isDefault = isDefaultBrowser()
        val (defaultRow, defaultSub) = makeActionRow(
            title = L("Standardbrowser", "Default browser"),
            subtitle = if (isDefault) L("Aktiv", "Active") else L("Nicht aktiv", "Not active"),
            onClick = {
                onOpenDefaultBrowserSettings()
                refreshDynamicLabels()
            },
        )
        defaultBrowserValue = defaultSub
        addEntry(section, defaultRow, "standardbrowser default browser app aktiv")

        val profileCount = profiles.all.size
        val profileSubtitle = if (profileCount > 1) {
            "${session.profile.title} · $profileCount"
        } else {
            session.profile.title
        }
        val (profileRow, profSub) = makeActionRow(
            title = L("Aktives Profil", "Active profile"),
            subtitle = profileSubtitle,
            tabularSubtitle = true,
            onClick = {
                dismiss()
                onOpenProfiles()
            },
        )
        profileValue = profSub
        addEntry(section, profileRow, "profil profile browserprofile kontos account")
    }

    private fun buildStartupAndTabsSection(parent: LinearLayout) {
        val section = addSection(parent, L("Start & Tabs", "Startup & Tabs"))

        val (modeRow, modeSub) = makeActionRow(
            title = L("Beim Start", "On startup"),
            subtitle = startupModeLabel(session.startupMode),
            onClick = { showStartupModePicker() },
        )
        startupModeValue = modeSub
        addEntry(section, modeRow, "start startup sitzung session startseite start page adresse address")

        val (addrRow, addrSub) = makeActionRow(
            title = L("Startadresse", "Startup address"),
            subtitle = session.startupAddress.ifBlank { L("Nicht festgelegt", "Not set") },
            onClick = { showStartupAddressEditor() },
        )
        startupAddressRow = addrRow
        startupAddressValue = addrSub
        addEntry(
            section,
            addrRow,
            "startadresse startup address url homepage startseite",
            visibleWhenUnfiltered = { session.startupMode == StartupMode.ADDRESS },
        )

        val pinsRow = makeSwitchRow(
            title = L("Angeheftete Tabs auf Domain halten", "Keep pinned tabs on domain"),
            subtitle = L(
                "Externe Links aus angehefteten Tabs öffnen in einem neuen Tab",
                "External links from pinned tabs open in a new tab",
            ),
            checked = session.pinsStayOnDomain,
        ) { checked ->
            session.pinsStayOnDomain = checked
            onStateChanged()
        }
        addEntry(section, pinsRow, "angeheftet pinned tabs domain links")

        val shortcutsToggleRow = makeSwitchRow(
            title = L("Schnellzugriffe auf Startseite", "Shortcuts on start page"),
            subtitle = L("Häufige Seiten auf neuen Tabs anzeigen", "Show frequent sites on new tabs"),
            checked = session.showsStartPageShortcuts,
        ) { checked ->
            session.showsStartPageShortcuts = checked
            onStateChanged()
        }
        addEntry(section, shortcutsToggleRow, "schnellzugriffe shortcuts startseite start page")

        val (shortcutsRow, _) = makeActionRow(
            title = L("Startseiten-Verknüpfungen", "Start page shortcuts"),
            subtitle = L(
                "${library.effectiveStartPageShortcuts().size} Einträge",
                "${library.effectiveStartPageShortcuts().size} items",
            ),
            tabularSubtitle = true,
            onClick = {
                dismiss()
                onOpenStartPageShortcuts()
            },
        )
        addEntry(section, shortcutsRow, "startseite start page verknüpfungen shortcuts schnellzugriffe")
    }

    private fun buildSearchAndToolsSection(parent: LinearLayout) {
        val section = addSection(parent, L("Suche & Werkzeuge", "Search & Tools"))

        val (searchRow, _) = makeActionRow(
            title = L("Suchmaschine", "Search engine"),
            subtitle = session.searchSettings.selected.name,
            onClick = {
                dismiss()
                onOpenSearchEngine()
            },
        )
        addEntry(section, searchRow, "suche search engine suchmaschine duckduckgo google startpage ecosia")

        val (downloadsRow, _) = makeActionRow(
            title = L("Downloads", "Downloads"),
            subtitle = L("Heruntergeladene Dateien verwalten", "Manage downloaded files"),
            onClick = {
                dismiss()
                onOpenDownloads()
            },
        )
        addEntry(section, downloadsRow, "downloads dateien files")

        val (syncRow, _) = makeActionRow(
            title = L("Synchronisierung", "Sync"),
            subtitle = L("Lesezeichen und Ausnahmen abgleichen", "Sync bookmarks and site lists"),
            onClick = {
                dismiss()
                onOpenSync()
            },
        )
        addEntry(section, syncRow, "sync synchronisierung geräte devices")

        val (sharesRow, _) = makeActionRow(
            title = L("Tab-Freigaben", "Tab shares"),
            subtitle = L("Offene Tabs exportieren oder öffnen", "Export or open shared tabs"),
            onClick = {
                dismiss()
                onOpenTabShares()
            },
        )
        addEntry(section, sharesRow, "tabs tab-freigaben tab shares export import")
    }

    private fun buildPrivacyAndSecuritySection(parent: LinearLayout) {
        val section = addSection(parent, L("Datenschutz & Sicherheit", "Privacy & Security"))

        val (trackingRow, tValue) = makeActionRow(
            title = L("Schutz vor Tracking", "Tracking protection"),
            subtitle = session.trackingProtection.label(),
            onClick = { showTrackingProtectionPicker() },
        )
        trackingValue = tValue
        addEntry(section, trackingRow, "tracking schutz datenschutz privacy cookies skripte scripts werbeblocker")

        val summaryView = activity.label(session.trackingProtection.summary(), 13f, R.color.muted).apply {
            setPadding(activity.dp(16), activity.dp(8), activity.dp(16), activity.dp(10))
        }
        trackingSummaryView = summaryView
        addEntry(section, summaryView, "tracking schutz datenschutz privacy cookies skripte scripts")

        val cookieBannerRow = makeSwitchRow(
            title = L("Cookie-Banner ablehnen", "Reject cookie banners"),
            subtitle = L("Lehnt Einwilligungsbanner automatisch ab", "Automatically declines consent banners"),
            checked = session.rejectCookies,
        ) { checked ->
            session.rejectCookies = checked
            onStateChanged()
        }
        addEntry(section, cookieBannerRow, "cookie cookies banner autoconsent datenschutz privacy")

        val httpsRow = makeSwitchRow(
            title = L("Nur HTTPS", "HTTPS only"),
            subtitle = L("Bevorzugt verschlüsselte Verbindungen", "Prefer encrypted connections"),
            checked = session.httpsOnly,
        ) { checked ->
            session.httpsOnly = checked
            onStateChanged()
        }
        addEntry(section, httpsRow, "https tls ssl sicherheit security verschlüsselt")

        val darkRow = makeSwitchRow(
            title = L("Seiten abdunkeln", "Darken pages"),
            subtitle = L("Stellt helle Webseiten dunkel dar", "Applies a dark theme to light pages"),
            checked = session.darkPages,
        ) { checked ->
            session.darkPages = checked
            onStateChanged()
        }
        addEntry(section, darkRow, "dunkel dark mode seiten abdunkeln erscheinungsbild")

        if (activity.packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)) {
            val pipRow = makeSwitchRow(
                title = L("Bild-in-Bild", "Picture in Picture"),
                subtitle = L("Videos beim Wechseln der App weiterzeigen", "Keep video playing when leaving the app"),
                checked = session.pipEnabled,
            ) { checked ->
                session.pipEnabled = checked
                onStateChanged()
            }
            addEntry(section, pipRow, "pip bild-in-bild picture in picture video")
        }

        val (exceptionsRow, _) = makeActionRow(
            title = L("Website-Ausnahmen", "Site exceptions"),
            subtitle = L("Gesperrte Seiten, Filter- und Skript-Ausnahmen", "Blocked sites, filter and script exceptions"),
            onClick = {
                dismiss()
                onOpenSiteExceptions()
            },
        )
        addEntry(section, exceptionsRow, "website ausnahmen exceptions sperrliste blocklist javascript")

        if (!session.current.isPrivate && session.current.opener == null) {
            val (passwordsRow, _) = makeActionRow(
                title = L("Passwörter", "Passwords"),
                subtitle = L("Gespeicherte Zugangsdaten verwalten", "Manage saved logins"),
                onClick = {
                    dismiss()
                    onOpenPasswords()
                },
            )
            addEntry(section, passwordsRow, "passwort passwörter password vault zugangsdaten login")
        }

        val (passkeysRow, _) = makeActionRow(
            title = L("Passkeys", "Passkeys"),
            subtitle = L("Anmeldung ohne Passwort", "Passwordless sign-in"),
            onClick = {
                dismiss()
                onOpenPasskeys()
            },
        )
        addEntry(section, passkeysRow, "passkey passkeys webauthn anmeldung")
    }

    private fun buildDataAndStorageSection(parent: LinearLayout) {
        val section = addSection(parent, L("Daten & Speicher", "Data & Storage"))

        val filterRow = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = activity.dp(56)
            setPadding(activity.dp(16), activity.dp(10), activity.dp(12), activity.dp(10))
            val textColumn = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                addView(activity.label(L("Filterlisten", "Filter lists"), 15f, R.color.ink, bold = true))
                val status = activity.label(filterLists.status, 13f, R.color.muted).apply {
                    fontFeatureSettings = "tnum"
                }
                filterStatusView = status
                addView(status)
            }
            addView(textColumn, LinearLayout.LayoutParams(0, -2, 1f).apply { marginEnd = activity.dp(8) })
            addView(
                activity.actionLabel(L("Jetzt aktualisieren", "Update now"), primary = false) {
                    filterLists.refresh(force = true)
                    filterStatusView?.text = filterLists.status
                    Toast.makeText(
                        activity,
                        L("Filterlisten werden aktualisiert …", "Updating filter lists …"),
                        Toast.LENGTH_SHORT,
                    ).show()
                },
                LinearLayout.LayoutParams(-2, -2),
            )
        }
        addEntry(section, filterRow, "filter filterlisten werbeblocker adblock aktualisieren update")

        val (clearCacheRow, _) = makeActionRow(
            title = L("Website-Daten und Cache löschen …", "Clear website data and cache …"),
            subtitle = L(
                "Entfernt Cookies, Web-Speicher und Cache",
                "Removes cookies, web storage and cache",
            ),
            onClick = { confirmClearWebsiteData() },
        )
        addEntry(section, clearCacheRow, "cache cookies website-daten speicher storage löschen clear")

        val hasLog = session.log.isNotEmpty()
        val (logRow, _) = makeActionRow(
            title = L("Diagnoseprotokoll teilen", "Share diagnostic log"),
            subtitle = if (hasLog) L("Aktuelle Sitzungsereignisse exportieren", "Export current session events")
            else L("Noch keine Einträge", "No entries yet"),
            enabled = hasLog,
            onClick = {
                dismiss()
                onShareLog()
            },
        )
        addEntry(section, logRow, "diagnose protokoll log teilen share fehler")

        val (licensesRow, _) = makeActionRow(
            title = L("Lizenzen", "Licenses"),
            subtitle = L("Hinweise zu Open-Source-Komponenten", "Open-source component notices"),
            onClick = {
                dismiss()
                onShowLicenses()
            },
        )
        addEntry(section, licensesRow, "lizenzen licenses open source mit")

        val (wipeRow, _) = makeActionRow(
            title = L("Alle Browserdaten löschen …", "Clear all browsing data …"),
            subtitle = L(
                "Löscht Tabs, Chronik, Cookies und Web-Speicher",
                "Deletes tabs, history, cookies and web storage",
            ),
            titleColor = R.color.danger,
            onClick = {
                dismiss()
                onClearAllData()
            },
        )
        addEntry(section, wipeRow, "alle daten löschen wipe reset zurücksetzen chronik history")
    }

    private fun buildAboutSection(parent: LinearLayout) {
        val section = addSection(parent, L("Über PouBrowser", "About PouBrowser"))

        val appVersion = readAppVersion()
        val (appRow, _) = makeActionRow(
            title = L("App-Version", "App version"),
            subtitle = appVersion,
            tabularSubtitle = true,
            onClick = null,
        )
        addEntry(section, appRow, "version über about poubrowser build")

        val webViewVersion = runCatching { WebView.getCurrentWebViewPackage()?.versionName }.getOrNull()
            ?: L("Unbekannt", "Unknown")
        val (wvRow, _) = makeActionRow(
            title = "Android System WebView",
            subtitle = webViewVersion,
            tabularSubtitle = true,
            onClick = null,
        )
        addEntry(section, wvRow, "version webview chromium engine über about")
    }

    private fun addSection(parent: LinearLayout, title: String): SectionHolder {
        val container = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
        }
        val heading = activity.label(title, 13f, R.color.muted, bold = true).apply {
            setPadding(activity.dp(4), activity.dp(12), activity.dp(4), activity.dp(6))
        }
        val card = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = activity.rounded(activity.getColor(R.color.panel), 12, activity.getColor(R.color.line))
            clipToOutline = true
        }
        container.addView(heading, LinearLayout.LayoutParams(-1, -2))
        container.addView(card, LinearLayout.LayoutParams(-1, -2))
        parent.addView(container, LinearLayout.LayoutParams(-1, -2).apply {
            bottomMargin = activity.dp(8)
        })
        return SectionHolder(container, card).also { sections += it }
    }

    private fun addEntry(
        section: SectionHolder,
        view: View,
        keywords: String,
        visibleWhenUnfiltered: () -> Boolean = { true },
    ) {
        if (section.entries.isNotEmpty()) {
            val divider = View(activity).apply {
                setBackgroundColor(activity.getColor(R.color.line))
            }
            section.dividers += divider
            section.card.addView(divider, LinearLayout.LayoutParams(-1, activity.dp(1)).apply {
                marginStart = activity.dp(16)
            })
        }
        section.card.addView(view, LinearLayout.LayoutParams(-1, -2))
        section.entries += SearchEntry(view, keywords.lowercase(), visibleWhenUnfiltered)
    }

    private fun makeActionRow(
        title: String,
        subtitle: String? = null,
        titleColor: Int = R.color.ink,
        tabularSubtitle: Boolean = false,
        enabled: Boolean = true,
        onClick: (() -> Unit)?,
    ): Pair<LinearLayout, TextView?> {
        var subView: TextView? = null
        val row = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = activity.dp(52)
            setPadding(activity.dp(16), activity.dp(10), activity.dp(16), activity.dp(10))
            if (onClick != null && enabled) {
                background = activity.pressable(android.graphics.Color.TRANSPARENT, 0)
                isClickable = true
                isFocusable = true
                setOnClickListener { onClick() }
            }
            alpha = if (enabled) 1f else 0.5f
            addView(activity.label(title, 15f, titleColor, bold = false).apply {
                maxLines = 2
                ellipsize = TextUtils.TruncateAt.END
            })
            if (subtitle != null) {
                subView = activity.label(subtitle, 13f, R.color.muted).apply {
                    if (tabularSubtitle) fontFeatureSettings = "tnum"
                    maxLines = 2
                    ellipsize = TextUtils.TruncateAt.END
                }
                addView(subView)
            }
        }
        return row to subView
    }

    private fun makeSwitchRow(
        title: String,
        subtitle: String?,
        checked: Boolean,
        onToggle: (Boolean) -> Unit,
    ): LinearLayout {
        val toggle = Switch(activity).apply {
            isChecked = checked
            minimumWidth = activity.dp(48)
            minimumHeight = activity.dp(48)
            contentDescription = title
            setOnCheckedChangeListener { _, isChecked -> onToggle(isChecked) }
        }
        return LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = activity.dp(56)
            setPadding(activity.dp(16), activity.dp(8), activity.dp(12), activity.dp(8))
            background = activity.pressable(android.graphics.Color.TRANSPARENT, 0)
            isClickable = true
            isFocusable = true
            setOnClickListener { toggle.toggle() }
            val textColumn = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                addView(activity.label(title, 15f, R.color.ink))
                if (subtitle != null) {
                    addView(activity.label(subtitle, 13f, R.color.muted))
                }
            }
            addView(textColumn, LinearLayout.LayoutParams(0, -2, 1f).apply { marginEnd = activity.dp(12) })
            addView(toggle, LinearLayout.LayoutParams(-2, -2))
        }
    }

    private fun applyFilter(rawQuery: String) {
        val tokens = rawQuery.trim().lowercase().split(Regex("\\s+")).filter { it.isNotEmpty() }
        for (section in sections) {
            val visibleFlags = section.entries.map { entry ->
                val baseVisible = entry.visibleWhenUnfiltered()
                if (!baseVisible) false
                else if (tokens.isEmpty()) true
                else tokens.all { token -> entry.keywords.contains(token) }
            }
            section.entries.forEachIndexed { idx, entry ->
                entry.view.visibility = if (visibleFlags[idx]) View.VISIBLE else View.GONE
            }
            var seenVisible = false
            section.entries.forEachIndexed { idx, _ ->
                if (idx > 0) {
                    section.dividers[idx - 1].visibility =
                        if (visibleFlags[idx] && seenVisible) View.VISIBLE else View.GONE
                }
                if (visibleFlags[idx]) seenVisible = true
            }
            section.container.visibility = if (seenVisible) View.VISIBLE else View.GONE
        }
    }

    private fun refreshDynamicLabels() {
        defaultBrowserValue?.text =
            if (isDefaultBrowser()) L("Aktiv", "Active") else L("Nicht aktiv", "Not active")
        startupModeValue?.text = startupModeLabel(session.startupMode)
        startupAddressValue?.text = session.startupAddress.ifBlank { L("Nicht festgelegt", "Not set") }
        trackingValue?.text = session.trackingProtection.label()
        trackingSummaryView?.text = session.trackingProtection.summary()
        filterStatusView?.text = filterLists.status
        val profileCount = profiles.all.size
        profileValue?.text = if (profileCount > 1) "${session.profile.title} · $profileCount" else session.profile.title
        applyFilter(searchInput?.text?.toString().orEmpty())
    }

    private fun startupModeLabel(mode: StartupMode): String = when (mode) {
        StartupMode.PREVIOUS -> L("Letzte Sitzung", "Last session")
        StartupMode.START_PAGE -> L("Startseite", "Start page")
        StartupMode.ADDRESS -> L("Bestimmte Adresse", "Specific address")
    }

    private fun showStartupModePicker() {
        val options = StartupMode.entries
        val labels = options.map(::startupModeLabel).toTypedArray()
        AlertDialog.Builder(activity)
            .setTitle(L("Beim Start", "On startup"))
            .setSingleChoiceItems(labels, session.startupMode.ordinal) { chooser, index ->
                session.startupMode = options[index]
                refreshDynamicLabels()
                onStateChanged()
                chooser.dismiss()
                if (options[index] == StartupMode.ADDRESS && session.startupAddress.isBlank()) {
                    showStartupAddressEditor()
                }
            }
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .show()
    }

    private fun showStartupAddressEditor() {
        val field = EditText(activity).apply {
            hint = "https://example.com"
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            setSingleLine(true)
            minHeight = activity.dp(48)
            setText(session.startupAddress)
            setSelection(text.length)
        }
        val wrap = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(activity.dp(20), activity.dp(8), activity.dp(20), 0)
            addView(field, LinearLayout.LayoutParams(-1, -2))
        }
        val editor = AlertDialog.Builder(activity)
            .setTitle(L("Startadresse", "Startup address"))
            .setView(wrap)
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .setPositiveButton(L("Speichern", "Save"), null)
            .show()
        editor.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
            val raw = field.text.toString().trim()
            if (raw.isEmpty()) {
                session.startupAddress = ""
                refreshDynamicLabels()
                onStateChanged()
                editor.dismiss()
                return@setOnClickListener
            }
            val parsed = BrowserPolicy.webUrl(raw) ?: normalizeQuickLinkUrl(raw)
            if (parsed == null) {
                field.error = L("Bitte eine gültige Webadresse eingeben.", "Enter a valid web address.")
                return@setOnClickListener
            }
            session.startupAddress = parsed.toString()
            refreshDynamicLabels()
            onStateChanged()
            editor.dismiss()
        }
    }

    private fun showTrackingProtectionPicker() {
        val options = TrackingProtection.entries
        val labels = options.map { "${it.label()}\n${it.summary()}" }.toTypedArray()
        AlertDialog.Builder(activity)
            .setTitle(L("Schutz vor Tracking", "Tracking protection"))
            .setSingleChoiceItems(labels, session.trackingProtection.ordinal) { chooser, index ->
                session.trackingProtection = options[index]
                refreshDynamicLabels()
                onStateChanged()
                chooser.dismiss()
            }
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .show()
    }

    private fun confirmClearWebsiteData() {
        AlertDialog.Builder(activity)
            .setTitle(L("Website-Daten und Cache löschen?", "Clear website data and cache?"))
            .setMessage(
                L(
                    "Cookies, Web-Speicher und Cache werden gelöscht. Offene Tabs, Lesezeichen, Chronik und Passwörter bleiben erhalten.",
                    "Cookies, web storage and cache will be cleared. Open tabs, bookmarks, history and passwords remain untouched.",
                ),
            )
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .setPositiveButton(L("Löschen", "Clear")) { _, _ ->
                Toast.makeText(
                    activity,
                    L("Website-Daten werden gelöscht …", "Clearing website data …"),
                    Toast.LENGTH_SHORT,
                ).show()
                session.clearWebsiteData {
                    activity.runOnUiThread {
                        Toast.makeText(
                            activity,
                            L("Website-Daten und Cache gelöscht", "Website data and cache cleared"),
                            Toast.LENGTH_SHORT,
                        ).show()
                        onStateChanged()
                    }
                }
            }
            .show()
    }

    @Suppress("DEPRECATION")
    private fun readAppVersion(): String {
        return runCatching {
            val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                activity.packageManager.getPackageInfo(activity.packageName, PackageManager.PackageInfoFlags.of(0))
            } else {
                activity.packageManager.getPackageInfo(activity.packageName, 0)
            }
            val code = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) info.longVersionCode else info.versionCode.toLong()
            val name = info.versionName.orEmpty().ifBlank { "?" }
            "$name ($code)"
        }.getOrDefault("–")
    }
}
