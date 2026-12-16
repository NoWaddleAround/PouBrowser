package com.nowaddlearound.poubrowser

import android.app.Activity
import android.app.AlertDialog
import android.graphics.Color
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.Switch
import java.text.DateFormat
import java.text.NumberFormat

internal class SiteProtectionDialog(
    private val activity: Activity,
    private val session: BrowserSession,
    private val onOpenPermissions: () -> Unit,
    private val onOpenSiteExceptions: () -> Unit,
    private val onForgetSite: (String) -> Unit,
    private val onBlockSite: (String) -> Unit,
    private val onStateChanged: () -> Unit,
) {
    private var dialog: AlertDialog? = null

    fun show() {
        dismiss()
        val tab = session.current
        val url = tab.address ?: return
        val site = BrowserPolicy.site(url)
        val details = session.siteConnectionDetails()
        val blockedCount = NumberFormat.getIntegerInstance().format(tab.blocked.get())

        val root = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(activity.getColor(R.color.surface))
            setPadding(activity.dp(16), activity.dp(16), activity.dp(16), activity.dp(16))
        }

        // Header: Host + Close button
        val header = LinearLayout(activity).apply {
            gravity = Gravity.CENTER_VERTICAL
            val titleCol = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                addView(activity.label(tab.host ?: site, 20f, R.color.ink, bold = true).apply {
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                })
                addView(
                    activity.label(
                        details?.status ?: if (url.isHttps) L("HTTPS", "HTTPS") else L("HTTP", "HTTP"),
                        13f,
                        if (details != null && (!details.origin.usesHttps || details.page.certificateErrorOrigin == details.origin)) {
                            R.color.warn
                        } else {
                            R.color.muted
                        },
                    ),
                )
            }
            addView(titleCol, LinearLayout.LayoutParams(0, -2, 1f).apply { marginEnd = activity.dp(8) })
            addView(
                activity.icon(R.drawable.ic_close, L("Schließen", "Close")) { dismiss() },
                LinearLayout.LayoutParams(activity.dp(48), activity.dp(48)),
            )
        }
        root.addView(header, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = activity.dp(12) })

        // Connection & TLS summary card
        if (details != null) {
            val connCard = makeCard()
            connCard.addView(
                activity.label(details.origin.address, 13f, R.color.muted).apply {
                    setPadding(activity.dp(16), activity.dp(12), activity.dp(16), activity.dp(4))
                    setTextIsSelectable(true)
                },
            )
            val cert = details.certificate
            if (cert != null) {
                val dateFormat = DateFormat.getDateInstance(DateFormat.MEDIUM)
                val certSummary = buildList {
                    if (cert.issuer.isNotBlank()) add(L("Aussteller: ", "Issuer: ") + cert.issuer)
                    cert.validUntil?.let { add(L("Gültig bis: ", "Valid until: ") + dateFormat.format(it)) }
                }.joinToString("\n")
                if (certSummary.isNotEmpty()) {
                    connCard.addView(
                        activity.label(certSummary, 12f, R.color.muted).apply {
                            fontFeatureSettings = "tnum"
                            setPadding(activity.dp(16), activity.dp(2), activity.dp(16), activity.dp(8))
                        },
                    )
                }
                if (!cert.sha256.isNullOrBlank()) {
                    connCard.addView(
                        activity.label("SHA-256: ${cert.sha256}", 11f, R.color.muted).apply {
                            fontFeatureSettings = "tnum"
                            setPadding(activity.dp(16), 0, activity.dp(16), activity.dp(12))
                            setTextIsSelectable(true)
                        },
                    )
                }
            } else {
                connCard.addView(View(activity), LinearLayout.LayoutParams(-1, activity.dp(8)))
            }
            root.addView(connCard, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = activity.dp(12) })
        }

        // Ad & Tracker shield card
        val shieldCard = makeCard()
        val canFilter = session.canChangeSiteFiltering(tab)
        val filterSubtitle = when {
            !canFilter -> L(
                "Filterlisten sind im Modus „System“ deaktiviert",
                "Filter lists are off in System mode",
            )
            session.filteringAllowed(url) -> L(
                "Blockiert auf dieser Seite: $blockedCount",
                "Blocked on this page: $blockedCount",
            )
            else -> L(
                "Werbeblocker für diese Seite pausiert",
                "Ad blocker paused for this site",
            )
        }
        shieldCard.addView(
            makeSwitchRow(
                title = L("Werbung & Tracker", "Ads & Trackers"),
                subtitle = filterSubtitle,
                checked = canFilter && session.filteringAllowed(url),
                enabled = canFilter,
                tabularSubtitle = true,
            ) {
                session.toggleFiltering()
                onStateChanged()
            },
        )
        root.addView(shieldCard, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = activity.dp(12) })

        // Quick site toggles card
        val togglesCard = makeCard()
        addToggleWithDivider(
            card = togglesCard,
            first = true,
            title = "JavaScript",
            subtitle = L("Skripte auf dieser Website erlauben", "Allow scripts on this site"),
            checked = session.scriptsAllowed(url),
        ) {
            session.toggleScripts()
            onStateChanged()
        }
        addToggleWithDivider(
            card = togglesCard,
            first = false,
            title = L("Pop-ups", "Pop-ups"),
            subtitle = L("Anmelde- und Zusatzfenster erlauben", "Allow sign-in and extra windows"),
            checked = session.popupsAllowed(url),
        ) {
            session.togglePopups()
            onStateChanged()
        }
        val canToggleThirdPartyCookies = !tab.isPrivate
        addToggleWithDivider(
            card = togglesCard,
            first = false,
            title = L("Drittanbieter-Cookies", "Third-party cookies"),
            subtitle = if (tab.isPrivate) {
                L("In privaten Tabs immer blockiert", "Always blocked in private tabs")
            } else {
                L("Ausnahme für diese Website zulassen", "Allow exception for this site")
            },
            checked = canToggleThirdPartyCookies && session.permitsThirdPartyCookies(site),
            enabled = canToggleThirdPartyCookies,
        ) { allowed ->
            session.setThirdPartyCookiesAllowed(allowed, site)
            onStateChanged()
        }
        addToggleWithDivider(
            card = togglesCard,
            first = false,
            title = L("Desktop-Ansicht", "Desktop site"),
            subtitle = L("Desktop-Version dieser Website anfordern", "Request desktop version of this site"),
            checked = session.desktopAllowed(url),
        ) {
            session.toggleDesktop()
            onStateChanged()
        }
        addToggleWithDivider(
            card = togglesCard,
            first = false,
            title = L("Beim Schließen vergessen", "Forget when closed"),
            subtitle = L("Cookies und Speicher nach letztem Tab löschen", "Clear cookies and storage after last tab"),
            checked = session.forgetsWhenClosed(url),
        ) {
            session.toggleForgetWhenClosed()
            onStateChanged()
        }
        root.addView(togglesCard, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = activity.dp(12) })

        // Actions card
        val actionsCard = makeCard()
        var hasAction = false
        if (session.editablePermissionOrigin() != null) {
            addActionRow(actionsCard, first = true, title = L("Website-Berechtigungen", "Site permissions")) {
                dismiss()
                onOpenPermissions()
            }
            hasAction = true
        }
        addActionRow(actionsCard, first = !hasAction, title = L("Alle Website-Ausnahmen", "All site exceptions")) {
            dismiss()
            onOpenSiteExceptions()
        }
        addActionRow(actionsCard, first = false, title = L("Website vergessen", "Forget site")) {
            dismiss()
            onForgetSite(site)
        }
        addActionRow(
            actionsCard,
            first = false,
            title = L("Website blockieren", "Block site"),
            titleColor = R.color.danger,
        ) {
            dismiss()
            onBlockSite(site)
        }
        root.addView(actionsCard, LinearLayout.LayoutParams(-1, -2))

        val scroll = ScrollView(activity).apply {
            addView(root, ViewGroup.LayoutParams(-1, -2))
        }

        val d = AlertDialog.Builder(activity)
            .setView(scroll)
            .create()
        if (tab.isPrivate) {
            d.window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
        d.setOnDismissListener {
            if (dialog === d) dialog = null
        }
        dialog = d
        d.show()
    }

    fun dismiss() {
        dialog?.dismiss()
        dialog = null
    }

    private fun makeCard() = LinearLayout(activity).apply {
        orientation = LinearLayout.VERTICAL
        background = activity.rounded(activity.getColor(R.color.panel), 12, activity.getColor(R.color.line))
        clipToOutline = true
    }

    private fun addDivider(card: LinearLayout) {
        card.addView(
            View(activity).apply { setBackgroundColor(activity.getColor(R.color.line)) },
            LinearLayout.LayoutParams(-1, activity.dp(1)).apply { marginStart = activity.dp(16) },
        )
    }

    private fun addToggleWithDivider(
        card: LinearLayout,
        first: Boolean,
        title: String,
        subtitle: String,
        checked: Boolean,
        enabled: Boolean = true,
        onToggle: (Boolean) -> Unit,
    ) {
        if (!first) addDivider(card)
        card.addView(makeSwitchRow(title, subtitle, checked, enabled, false, onToggle))
    }

    private fun makeSwitchRow(
        title: String,
        subtitle: String,
        checked: Boolean,
        enabled: Boolean,
        tabularSubtitle: Boolean,
        onToggle: (Boolean) -> Unit,
    ): LinearLayout {
        val toggle = Switch(activity).apply {
            isChecked = checked
            isEnabled = enabled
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
            alpha = if (enabled) 1f else 0.55f
            if (enabled) {
                background = activity.pressable(Color.TRANSPARENT, 0)
                isClickable = true
                isFocusable = true
                setOnClickListener { toggle.toggle() }
            }
            val textCol = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                addView(activity.label(title, 15f, R.color.ink))
                addView(activity.label(subtitle, 13f, R.color.muted).apply {
                    if (tabularSubtitle) fontFeatureSettings = "tnum"
                })
            }
            addView(textCol, LinearLayout.LayoutParams(0, -2, 1f).apply { marginEnd = activity.dp(12) })
            addView(toggle, LinearLayout.LayoutParams(-2, -2))
        }
    }

    private fun addActionRow(
        card: LinearLayout,
        first: Boolean,
        title: String,
        titleColor: Int = R.color.ink,
        onClick: () -> Unit,
    ) {
        if (!first) addDivider(card)
        val row = LinearLayout(activity).apply {
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = activity.dp(52)
            setPadding(activity.dp(16), activity.dp(10), activity.dp(16), activity.dp(10))
            background = activity.pressable(Color.TRANSPARENT, 0)
            isClickable = true
            isFocusable = true
            setOnClickListener { onClick() }
            addView(activity.label(title, 15f, titleColor, bold = false))
        }
        card.addView(row, LinearLayout.LayoutParams(-1, -2))
    }
}
