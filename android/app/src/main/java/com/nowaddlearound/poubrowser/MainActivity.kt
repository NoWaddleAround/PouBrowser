package com.nowaddlearound.poubrowser

import android.annotation.SuppressLint
import android.app.Activity
import android.app.AlertDialog
import android.app.Dialog
import android.app.PictureInPictureParams
import android.app.PictureInPictureUiState
import android.app.role.RoleManager
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.net.Uri
import android.webkit.ValueCallback
import android.content.pm.PackageManager
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.print.PrintManager
import android.provider.Settings
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.view.ActionMode
import android.text.Editable
import android.text.InputType
import android.text.TextUtils
import android.text.TextWatcher
import android.transition.ChangeBounds
import android.transition.Slide
import android.transition.TransitionManager
import android.transition.TransitionSet
import android.util.Rational
import android.view.Gravity
import android.view.InputDevice
import android.view.KeyEvent
import android.view.KeyboardShortcutGroup
import android.view.KeyboardShortcutInfo
import android.view.Menu
import android.view.MenuItem
import android.view.SubMenu
import android.view.MotionEvent
import android.view.PixelCopy
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.view.accessibility.AccessibilityManager
import android.view.inputmethod.EditorInfo
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.AdapterView
import android.widget.ArrayAdapter
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ListPopupWindow
import android.widget.PopupMenu
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.Spinner
import android.widget.TextView
import android.widget.Toast
import android.window.OnBackInvokedDispatcher
import androidx.core.content.pm.ShortcutInfoCompat
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.core.graphics.drawable.IconCompat
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import okhttp3.HttpUrl
import org.json.JSONObject
import org.json.JSONTokener
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.text.DateFormat
import java.text.NumberFormat
import kotlin.concurrent.thread

class MainActivity : Activity(), BrowserSession.Events {
    private lateinit var session: BrowserSession
    private lateinit var sync: Sync
    private lateinit var passwordVault: PasswordVaultFlow
    private lateinit var blocker: TrackerBlocker
    private lateinit var iconCache: SiteIconCache
    private lateinit var networkReconnect: NetworkReconnect
    private lateinit var tabShares: TabSharesController
    private lateinit var root: FrameLayout
    private lateinit var browser: LinearLayout
    private lateinit var webHost: FrameLayout
    private lateinit var primaryFocusBar: View
    private lateinit var splitDivider: View
    private lateinit var splitPane: FrameLayout
    private lateinit var splitWebHost: FrameLayout
    private lateinit var splitFocusBar: View
    private var splitFocused = false
    private lateinit var emptyPage: View
    private lateinit var startNormalBox: LinearLayout
    private lateinit var startPrivateBox: LinearLayout
    private lateinit var startHint: TextView
    private lateinit var favourites: LinearLayout
    private lateinit var blockedTotal: TextView
    private lateinit var errorOverlay: View
    private lateinit var errorIcon: ImageView
    private lateinit var errorTitle: TextView
    private lateinit var errorDesc: TextView
    private lateinit var errorHost: TextView
    private lateinit var errorPrimaryBtn: View
    private lateinit var errorSecondaryRow: LinearLayout
    private lateinit var hoverPill: TextView
    private lateinit var downloadProgressButton: TextView
    private lateinit var settingsButton: ImageButton
    private lateinit var blockedBadge: TextView
    private lateinit var suggestions: ListPopupWindow
    private lateinit var overview: TabOverview
    private lateinit var videoHost: FrameLayout
    private lateinit var pipButton: View
    private lateinit var exitFullscreenButton: View
    private lateinit var address: EditText
    private lateinit var addressField: LinearLayout
    private lateinit var siteConnectionButton: ImageButton
    private var siteConnectionDialog: AlertDialog? = null
    private var recentlyClosedDialog: AlertDialog? = null
    private var displayedClosedIds = emptyList<String>()
    private var displayedConnection: SiteConnectionPage? = null
    private data class HistoryPick(val session: BrowserSession, val deletionGeneration: Long)
    private var historyPick: HistoryPick? = null
    private var historyReader: CancellationSignal? = null
    private lateinit var findBar: LinearLayout
    private lateinit var devTools: DevToolsPanel
    private var downloadsDialog: DownloadsDialog? = null
    private val downloadFinished: (MediaDownloads.Item) -> Unit = ::showDownloadResult
    private lateinit var findInput: EditText
    private lateinit var findCount: TextView
    private var findingView: WebView? = null
    private lateinit var tabSwitcher: TextView
    private lateinit var cancelAddress: View
    private lateinit var back: View
    private lateinit var forward: View
    private lateinit var reload: ImageButton
    private lateinit var progress: ProgressBar
    private lateinit var noticeBar: LinearLayout
    private lateinit var bars: List<View>
    private var barsHidden = false
    /** Where the finger was, and how far it has moved in one direction. */
    private var touchY = 0f
    private var travel = 0f
    private lateinit var noticeText: TextView
    private lateinit var noticeOpen: View
    private val main = Handler(Looper.getMainLooper())
    private var noticeDestination: HttpUrl? = null
    private var noticeRun: (() -> Unit)? = null
    private val hideNotice = Runnable {
        noticeBar.visibility = View.GONE
        noticeDestination = null
        noticeRun = null
    }
    private val downloadProgressTick = object : Runnable {
        override fun run() {
            if (isDestroyed || !::downloadProgressButton.isInitialized) return
            updateDownloadProgressButton()
        }
    }
    private var fullscreenCallback: WebChromeClient.CustomViewCallback? = null
    private var showingTabs = false
    private var openingTabs = false
    private var focusTabSearch = false
    private var overviewRequest = 0
    private var wiping = false
    private var switchingProfile = false
    private var enteringPip = false
    private val heldShortcuts = mutableSetOf<Pair<Int, Int>>()

    private val supportsPip get() = packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)
    private val inFullscreen get() = fullscreenCallback != null
    private val fillFrame get() = FrameLayout.LayoutParams(-1, -1)
    private val barItem get() = LinearLayout.LayoutParams(dp(48), dp(48))

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        val app = application as PouBrowserApp
        blocker = app.blocker
        val selected = app.profiles.selected
        val profile = selected?.takeIf(::prepareProfile) ?: BrowserProfile.Default
        iconCache = SiteIconCache(profile.files(this, "site-icons"))
        networkReconnect = NetworkReconnect(this)
        session = BrowserSession(this, blocker, this, profile)
        tabShares = TabSharesController(
            activity = this,
            canShare = { session.canShareTabs },
            tabsForSharing = { session.tabsForSharing().map { it.toString() } },
            allowsUrl = { raw -> BrowserPolicy.webUrl(raw)?.let(session::allowsRetainingAddress) == true },
            profileName = { session.profile.title },
            onOpenTabs = { urls -> session.openSharedTabs(urls) },
            onPickImport = {
                val pick = Intent(Intent.ACTION_OPEN_DOCUMENT)
                    .addCategory(Intent.CATEGORY_OPENABLE)
                    .setType("application/json")
                pickDocument(pick, PICK_TAB_SHARE_IMPORT)
            },
            onCreateExport = { fileName ->
                val create = Intent(Intent.ACTION_CREATE_DOCUMENT)
                    .addCategory(Intent.CATEGORY_OPENABLE)
                    .setType("application/json")
                    .putExtra(Intent.EXTRA_TITLE, fileName.ifBlank { "PouBrowser-Tabs.json" })
                pickDocument(create, PICK_TAB_SHARE_EXPORT)
            },
        )
        if (selected == profile && state?.getString(HISTORY_PICK_PROFILE) == profile.storageName("library")) {
            historyPick = HistoryPick(session, session.library.historyDeletionGeneration)
        }
        sync = Sync(this, session) { pageChanged() }
        passwordVault = PasswordVaultFlow(this, profile, {
            !wiping && !switchingProfile && !isFinishing && !isDestroyed &&
                app.profiles.selected == session.profile && !session.current.isPrivate && session.current.opener == null
        }) { notice(it) }
        buildScreen()
        if (Build.VERSION.SDK_INT >= 33) {
            onBackInvokedDispatcher.registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_DEFAULT, ::handleBack)
        }
        val parkedLinks = app.pendingProfileUrls.toList()
        app.pendingProfileUrls.clear()
        if (selected == profile) {
            if (parkedLinks.isNotEmpty()) parkedLinks.forEach(session::openExternal)
            else if (state == null) handleIncomingIntent(intent)
        }
        pageChanged()
        if (selected != profile) notice(L("Das gewählte Profil ist auf diesem WebView nicht verfügbar.",
            "The selected profile is unavailable in this WebView."), lasting = true)
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        val pick = historyPick ?: return
        if (canChangeHistory(pick.session) && pick.deletionGeneration == pick.session.library.historyDeletionGeneration) {
            outState.putString(HISTORY_PICK_PROFILE, pick.session.profile.storageName("library"))
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (switchingProfile) {
            if (intent.action == Intent.ACTION_VIEW) intent.dataString?.let {
                (application as PouBrowserApp).pendingProfileUrls.addLast(it)
            }
            return
        }
        if (!wiping) {
            closeOverview()
            handleIncomingIntent(intent)
        }
    }

    private fun handleIncomingIntent(intent: Intent?) {
        if (intent?.action == Intent.ACTION_VIEW && (application as PouBrowserApp).profiles.selected == session.profile) {
            session.openExternal(intent.dataString)
        }
    }

    private fun buildScreen() {
        root = FrameLayout(this).apply {
            isFocusableInTouchMode = true
            setBackgroundColor(getColor(R.color.panel))
        }
        browser = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        bars = listOf(topBar(), addressBar())
        browser.addView(bars[0])
        browser.addView(makeFindBar())
        val page = FrameLayout(this)
        val panes = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        webHost = FrameLayout(this)
        primaryFocusBar = View(this).apply {
            setBackgroundColor(getColor(R.color.accent))
            visibility = View.GONE
        }
        val primaryPane = object : FrameLayout(this) {
            override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
                if (ev.actionMasked == MotionEvent.ACTION_DOWN && splitFocused) {
                    splitFocused = false
                    updateSplitFocusBars()
                }
                return super.dispatchTouchEvent(ev)
            }
        }.apply {
            addView(webHost, fillFrame)
            addView(primaryFocusBar, FrameLayout.LayoutParams(-1, dp(2), Gravity.TOP))
        }
        splitDivider = View(this).apply {
            setBackgroundColor(getColor(R.color.line))
            visibility = View.GONE
        }
        splitWebHost = FrameLayout(this)
        splitFocusBar = View(this).apply {
            setBackgroundColor(getColor(R.color.accent))
            visibility = View.GONE
        }
        val closeSplitBtn = icon(R.drawable.ic_close, L("Geteilte Ansicht schließen", "Close split view")) {
            session.closeSplit()
        }.apply {
            background = pressable(getColor(R.color.panel), 24, getColor(R.color.line))
        }
        splitPane = object : FrameLayout(this) {
            override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
                if (ev.actionMasked == MotionEvent.ACTION_DOWN && !splitFocused) {
                    splitFocused = true
                    updateSplitFocusBars()
                }
                return super.dispatchTouchEvent(ev)
            }
        }.apply {
            visibility = View.GONE
            addView(splitWebHost, fillFrame)
            addView(splitFocusBar, FrameLayout.LayoutParams(-1, dp(2), Gravity.TOP))
            addView(closeSplitBtn, FrameLayout.LayoutParams(dp(48), dp(48), Gravity.TOP or Gravity.END).apply {
                topMargin = dp(8)
                marginEnd = dp(8)
            })
        }
        panes.addView(primaryPane, LinearLayout.LayoutParams(0, -1, 1f))
        panes.addView(splitDivider, LinearLayout.LayoutParams(dp(1), -1))
        panes.addView(splitPane, LinearLayout.LayoutParams(0, -1, 1f))
        emptyPage = startPage()
        errorOverlay = makeErrorOverlay()
        hoverPill = label("", 12f, R.color.muted).apply {
            background = rounded(getColor(R.color.panel), 8, getColor(R.color.line))
            setPadding(dp(10), dp(4), dp(10), dp(4))
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.MIDDLE
            visibility = View.GONE
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        page.addView(panes, fillFrame)
        page.addView(emptyPage, fillFrame)
        page.addView(errorOverlay, fillFrame)
        page.addView(hoverPill, FrameLayout.LayoutParams(-2, -2, Gravity.BOTTOM or Gravity.START).apply {
            setMargins(dp(8), dp(8), dp(8), dp(8))
        })
        page.addView(makeNotice(), FrameLayout.LayoutParams(-1, -2, Gravity.TOP).apply {
            setMargins(dp(10), dp(8), dp(10), 0)
        })
        browser.addView(page, LinearLayout.LayoutParams(-1, 0, 1f))
        // Under the page, as Chrome docks them, so "Inspect element" can still reach the page.
        devTools = DevToolsPanel(this, session, ::closeDevTools).apply { visibility = View.GONE }
        browser.addView(devTools, LinearLayout.LayoutParams(-1, 0, 0.8f))
        progress = ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal).apply {
            max = 100
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        browser.addView(progress, LinearLayout.LayoutParams(-1, dp(2)))
        browser.addView(bars[1])

        overview = TabOverview(
            this, session,
            onSelect = { tab ->
                showingTabs = false
                clearNotice()
                closeFindBar()
                session.select(tab)
                syncLayers()
            },
            onClose = { tab ->
                clearNotice()
                session.close(tab)
                overview.refresh()
            },
            onNew = { groupId ->
                showingTabs = false
                clearNotice()
                closeFindBar()
                session.newTab(groupId)
                syncLayers()
                address.post { focusAddress() }
            },
            onReopen = ::showRecentlyClosed,
            onDone = ::closeOverview,
            iconCache = iconCache,
            onOpenTabShares = {
                closeOverview()
                tabShares.show()
            },
            onOpenSplit = { tab ->
                showingTabs = false
                clearNotice()
                closeFindBar()
                session.showSplit(tab)
                syncLayers()
            },
        )
        videoHost = FrameLayout(this).apply { setBackgroundColor(Color.BLACK) }
        val videoActions = LinearLayout(this)
        exitFullscreenButton = fullscreenIcon(R.drawable.ic_close, L("Vollbild beenden", "Exit full screen"), ::hideFullscreen)
        pipButton = fullscreenIcon(R.drawable.ic_pip, L("Bild-in-Bild", "Picture in Picture"), ::enterPip)
        videoActions.addView(exitFullscreenButton, barItem.apply { marginEnd = dp(6) })
        videoActions.addView(pipButton, barItem)
        videoHost.addView(videoActions, FrameLayout.LayoutParams(-2, -2, Gravity.TOP or Gravity.START).apply {
            marginStart = dp(12)
            topMargin = dp(12)
        })
        videoHost.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> updatePipParams() }
        root.addView(browser, fillFrame)
        root.addView(overview, fillFrame)
        root.addView(videoHost, fillFrame)
        setContentView(root)
        val lightBars = (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) != Configuration.UI_MODE_NIGHT_YES
        WindowCompat.getInsetsController(window, root).apply {
            isAppearanceLightStatusBars = lightBars
            isAppearanceLightNavigationBars = lightBars
        }
        ViewCompat.setOnApplyWindowInsetsListener(root) { view, insets ->
            if (inFullscreen || isInPictureInPictureMode) {
                view.setPadding(0, 0, 0, 0)
            } else {
                val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
                val keyboard = insets.getInsets(WindowInsetsCompat.Type.ime()).bottom
                view.setPadding(bars.left, bars.top, bars.right, maxOf(bars.bottom, keyboard))
            }
            insets
        }
        syncLayers()
    }

    private fun topBar() = LinearLayout(this).apply {
        gravity = Gravity.CENTER_VERTICAL
        setPadding(dp(8), 0, dp(8), 0)
        setBackgroundColor(getColor(R.color.panel))
        back = icon(R.drawable.ic_back, L("Zurück", "Back")) { session.goBack() }
        forward = icon(R.drawable.ic_forward, L("Vorwärts", "Forward")) { session.goHistory(1) }
        addView(back, barItem.apply { marginEnd = dp(4) })
        addView(forward, barItem)
        addView(View(this@MainActivity), LinearLayout.LayoutParams(0, dp(1), 1f))
        downloadProgressButton = actionLabel("0%", action = ::openDownloads).apply {
            textSize = 12f
            minWidth = dp(48)
            minimumWidth = dp(48)
            setPadding(dp(8), 0, dp(8), 0)
            fontFeatureSettings = "'tnum'"
            background = pressable(Color.TRANSPARENT, 12)
            leadingIcon(R.drawable.ic_download)
            visibility = View.GONE
        }
        addView(downloadProgressButton, LinearLayout.LayoutParams(-2, dp(48)).apply { marginEnd = dp(4) })
        // The settings button carries the number of requests stopped on the page in front, as on iOS.
        addView(FrameLayout(this@MainActivity).apply {
            settingsButton = icon(R.drawable.ic_settings, L("Einstellungen", "Settings"), ::showSettings)
            addView(settingsButton, FrameLayout.LayoutParams(-1, -1))
            blockedBadge = TextView(this@MainActivity).apply {
                textSize = 9f
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                setTextColor(Color.WHITE)
                background = android.graphics.drawable.GradientDrawable().apply {
                    setColor(Color.rgb(0xE5, 0x48, 0x4D))
                    cornerRadius = dp(8).toFloat()
                }
                setPadding(dp(4), 0, dp(4), 0)
                visibility = View.GONE
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            }
            addView(blockedBadge, FrameLayout.LayoutParams(-2, -2, Gravity.TOP or Gravity.END).apply {
                topMargin = dp(4)
                marginEnd = dp(2)
            })
        }, barItem.apply { marginEnd = dp(4) })
        addView(icon(R.drawable.ic_clear, L("Alles löschen", "Clear everything")) { confirmWipe() }.apply {
            imageTintList = ColorStateList.valueOf(getColor(R.color.danger))
        }, barItem)
    }

    private fun makeFindBar() = LinearLayout(this).apply {
        findBar = this
        gravity = Gravity.CENTER_VERTICAL
        setPadding(dp(8), dp(2), dp(8), dp(6))
        setBackgroundColor(getColor(R.color.panel))
        visibility = View.GONE

        val field = LinearLayout(this@MainActivity).apply {
            gravity = Gravity.CENTER_VERTICAL
            background = rounded(getColor(R.color.field), 12)
        }
        findInput = EditText(this@MainActivity).apply {
            background = null
            hint = L("Auf der Seite suchen", "Find on page")
            textSize = 15f
            setHintTextColor(getColor(R.color.muted))
            setTextColor(getColor(R.color.ink))
            inputType = InputType.TYPE_CLASS_TEXT
            imeOptions = EditorInfo.IME_ACTION_SEARCH or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
            setSingleLine(true)
            setPadding(dp(12), 0, dp(8), 0)
            setOnEditorActionListener { _, action, _ ->
                if (action == EditorInfo.IME_ACTION_SEARCH) {
                    session.activeView.findNext(true)
                    true
                } else false
            }
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(text: CharSequence?, start: Int, count: Int, after: Int) = Unit
                override fun onTextChanged(text: CharSequence?, start: Int, before: Int, count: Int) = Unit
                override fun afterTextChanged(text: Editable?) {
                    val query = text?.toString().orEmpty()
                    if (query.isEmpty()) {
                        session.activeView.clearMatches()
                        findCount.text = ""
                    } else {
                        session.activeView.findAllAsync(query)
                    }
                }
            })
        }
        findCount = label("", 13f, R.color.muted).apply {
            fontFeatureSettings = "'tnum'"
            setPadding(0, 0, dp(10), 0)
        }
        field.addView(findInput, LinearLayout.LayoutParams(0, dp(48), 1f))
        field.addView(findCount, LinearLayout.LayoutParams(-2, -2))
        addView(field, LinearLayout.LayoutParams(0, -2, 1f))
        addView(icon(R.drawable.ic_up, L("Vorheriger Treffer", "Previous match")) { session.activeView.findNext(false) }, barItem)
        addView(icon(R.drawable.ic_down, L("Nächster Treffer", "Next match")) { session.activeView.findNext(true) }, barItem)
        addView(icon(R.drawable.ic_close, L("Suche schließen", "Close search")) { closeFindBar() }, barItem)
    }

    private fun openFindBar(showKeyboard: Boolean = true) {
        if (session.current.address == null) return
        hideBars(false)
        findBar.visibility = View.VISIBLE
        val query = findInput.text.toString()
        if (query.isNotEmpty()) session.activeView.findAllAsync(query)
        findInput.requestFocus()
        findInput.selectAll()
        if (showKeyboard) WindowCompat.getInsetsController(window, findInput).show(WindowInsetsCompat.Type.ime())
    }

    private fun closeFindBar() {
        if (findBar.visibility != View.VISIBLE) return
        findBar.visibility = View.GONE
        findingView?.clearMatches()
        WindowCompat.getInsetsController(window, findInput).hide(WindowInsetsCompat.Type.ime())
        root.requestFocus()
    }

    private fun fullscreenIcon(symbol: Int, title: String, action: () -> Unit) = icon(symbol, title) { action() }.apply {
        background = pressable(0xD923302D.toInt(), 24)
        setColorFilter(Color.WHITE)
    }

    private fun addressBar() = LinearLayout(this).apply {
        gravity = Gravity.CENTER_VERTICAL
        setPadding(dp(8), dp(6), dp(8), dp(6))
        setBackgroundColor(getColor(R.color.panel))
        val field = LinearLayout(this@MainActivity).apply {
            gravity = Gravity.CENTER_VERTICAL
            background = rounded(getColor(R.color.field), 12)
        }
        addressField = field
        siteConnectionButton = icon(R.drawable.ic_shield, L("Website-Schutz", "Site protection")) {
            showSiteProtection()
        }
        field.addView(siteConnectionButton, barItem)
        address = EditText(this@MainActivity).apply {
            id = R.id.browser_address
            background = null
            hint = L("Adresse oder Suche", "Address or search")
            textSize = 16f
            setHintTextColor(getColor(R.color.muted))
            setTextColor(getColor(R.color.ink))
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            imeOptions = EditorInfo.IME_ACTION_GO or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
            setSingleLine(true)
            setSelectAllOnFocus(true)
            setPadding(dp(12), 0, dp(4), 0)
            setOnFocusChangeListener { _, focused ->
                if (focused) {
                    val fullAddress = session.current.address?.toString().orEmpty()
                    setText(fullAddress)
                    // The same tap can move the caret after the focus callback.
                    post { if (hasFocus() && text.toString() == fullAddress) selectAll() }
                } else setText(shownAddress())
                updateAddressControls()
            }
            setOnEditorActionListener { _, action, key ->
                if (action != EditorInfo.IME_ACTION_GO &&
                    !(key?.keyCode == KeyEvent.KEYCODE_ENTER && key.action == KeyEvent.ACTION_DOWN)
                ) return@setOnEditorActionListener false
                val entered = text.toString()
                val calc = AddressCalculator.evaluate(entered)
                if (calc != null) {
                    getSystemService(ClipboardManager::class.java)
                        ?.setPrimaryClip(ClipData.newPlainText("Result", calc))
                    endEditing()
                    notice(L("= $calc (kopiert)", "= $calc (copied)"))
                    return@setOnEditorActionListener true
                }
                endEditing()
                clearNotice()
                closeFindBar()
                session.openInput(entered)
                true
            }
        }
        field.addView(address, LinearLayout.LayoutParams(0, dp(48), 1f))
        reload = icon(R.drawable.ic_refresh, L("Neu laden", "Reload")) {
            if (address.hasFocus()) address.text.clear()
            else if (session.current.progress < 100) {
                session.activeView.stopLoading()
                session.current.progress = 100
                pageChanged()
            } else session.reload()
        }
        field.addView(reload, barItem)
        addView(field, LinearLayout.LayoutParams(0, -2, 1f))
        tabSwitcher = actionLabel("1", action = ::openOverview).apply {
            textSize = 12f
            minWidth = dp(48)
            minimumWidth = dp(48)
            setPadding(dp(6), 0, dp(6), 0)
            fontFeatureSettings = "'tnum'"
            background = pressable(Color.TRANSPARENT, 12)
            leadingIcon(R.drawable.ic_tabs)
        }
        addView(tabSwitcher, LinearLayout.LayoutParams(-2, dp(48)).apply { marginStart = dp(4) })
        cancelAddress = actionLabel(L("Abbrechen", "Cancel"), action = ::endEditing).apply {
            minWidth = 0
            minimumWidth = dp(48)
            background = pressable(Color.TRANSPARENT, 12)
            setPadding(dp(8), 0, dp(8), 0)
            visibility = View.GONE
        }
        addView(cancelAddress, LinearLayout.LayoutParams(-2, dp(48)).apply { marginStart = dp(4) })
        address.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(text: CharSequence?, start: Int, count: Int, after: Int) = Unit
            override fun onTextChanged(text: CharSequence?, start: Int, before: Int, count: Int) = Unit
            override fun afterTextChanged(text: Editable?) {
                updateAddressControls()
                updateSuggestions()
            }
        })
        suggestions = ListPopupWindow(this@MainActivity).apply {
            anchorView = field
            inputMethodMode = ListPopupWindow.INPUT_METHOD_NEEDED
            setOnItemClickListener { parent, _, position, _ ->
                if (switchingProfile || wiping) return@setOnItemClickListener
                when (val row = parent.getItemAtPosition(position) as? SuggestionRow ?: return@setOnItemClickListener) {
                    is SuggestionRow.Calc -> {
                        getSystemService(ClipboardManager::class.java)
                            ?.setPrimaryClip(ClipData.newPlainText("Result", row.result))
                        endEditing()
                        notice(L("Ergebnis kopiert: ${row.result}", "Result copied: ${row.result}"))
                    }
                    is SuggestionRow.Entry -> {
                        val query = address.text.toString()
                        if (!session.current.isPrivate) {
                            session.library.recordInputChoice(query, row.item.page.url)
                        }
                        endEditing()
                        clearNotice()
                        closeFindBar()
                        if (row.item.isOpenTab) {
                            val targetKey = bookmarkKey(row.item.page.url) ?: row.item.page.url
                            val openTab = session.tabs.firstOrNull { tab ->
                                !tab.isPrivate && (tab.address?.let(::pageKey) == targetKey || tab.address?.toString() == row.item.page.url)
                            }
                            if (openTab != null) {
                                session.select(openTab)
                                return@setOnItemClickListener
                            }
                        }
                        BrowserPolicy.webUrl(row.item.page.url)?.let(session::open)
                    }
                }
            }
        }
    }

    private sealed class SuggestionRow {
        data class Calc(val result: String) : SuggestionRow()
        data class Entry(val item: SuggestionItem) : SuggestionRow()
    }

    /** Matches from open tabs, bookmarks, history, and local calculator only: typed text never leaves the device. */
    private fun updateSuggestions() {
        val text = address.text.toString()
        // Focusing fills in the current address; suggestions start once the user types.
        if (!address.hasFocus() || text.isBlank() || text == session.current.address?.toString()) {
            clearSuggestions()
            return
        }
        val rows = ArrayList<SuggestionRow>()
        AddressCalculator.evaluate(text)?.let { rows += SuggestionRow.Calc(it) }
        if (!session.current.isPrivate) {
            val openTabs = session.tabs.mapNotNull { tab ->
                if (tab.isPrivate) return@mapNotNull null
                val url = tab.address?.toString() ?: return@mapNotNull null
                Page(url, tab.title, 0L)
            }
            for (item in session.library.suggestEntries(text, openTabs = openTabs)) {
                rows += SuggestionRow.Entry(item)
            }
        }
        if (rows.isEmpty()) {
            clearSuggestions()
            return
        }
        suggestions.setAdapter(suggestionAdapter(rows))
        suggestions.show()
    }

    private fun clearSuggestions() {
        suggestions.dismiss()
        suggestions.setAdapter(null)
    }

    private fun suggestionAdapter(rows: List<SuggestionRow>) = object : ArrayAdapter<SuggestionRow>(this, 0, rows) {
        override fun getView(position: Int, convertView: View?, parent: ViewGroup): View {
            return when (val row = getItem(position)!!) {
                is SuggestionRow.Calc -> LinearLayout(context).apply {
                    setPadding(dp(16), dp(8), dp(12), dp(8))
                    minimumHeight = dp(60)
                    gravity = Gravity.CENTER_VERTICAL
                    addView(label("= ${row.result}", 18f, R.color.accent, bold = true).apply {
                        fontFeatureSettings = "'tnum'"
                        maxLines = 1
                        ellipsize = TextUtils.TruncateAt.END
                    }, LinearLayout.LayoutParams(0, -2, 1f).apply { marginEnd = dp(10) })
                    addView(actionLabel(L("Kopieren", "Copy")) {
                        getSystemService(ClipboardManager::class.java)
                            ?.setPrimaryClip(ClipData.newPlainText("Result", row.result))
                        endEditing()
                        notice(L("Ergebnis kopiert: ${row.result}", "Result copied: ${row.result}"))
                    }.apply {
                        isFocusable = false
                        isFocusableInTouchMode = false
                    })
                }
                is SuggestionRow.Entry -> {
                    val page = row.item.page
                    val host = BrowserPolicy.webUrl(page.url)?.host?.removePrefix("www.") ?: page.url
                    val text = LinearLayout(context).apply {
                        orientation = LinearLayout.VERTICAL
                        addView(label(page.title.ifBlank { host }, 16f).apply {
                            maxLines = 1
                            ellipsize = TextUtils.TruncateAt.END
                        })
                        addView(label(host, 13f, R.color.muted).apply {
                            maxLines = 1
                            ellipsize = TextUtils.TruncateAt.END
                        })
                    }
                    LinearLayout(context).apply {
                        setPadding(dp(16), dp(8), dp(16), dp(8))
                        minimumHeight = dp(60)
                        gravity = Gravity.CENTER_VERTICAL
                        addView(siteBadge(host, 36, page.url), LinearLayout.LayoutParams(dp(36), dp(36)).apply { marginEnd = dp(14) })
                        addView(text, LinearLayout.LayoutParams(0, -2, 1f))
                        if (row.item.isOpenTab) {
                            addView(label(L("Zum Tab wechseln", "Switch to tab"), 12f, R.color.accent, bold = true).apply {
                                background = rounded(getColor(R.color.field), 10)
                                setPadding(dp(8), dp(4), dp(8), dp(4))
                            }, LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(8) })
                        }
                    }
                }
            }
        }
    }

    private fun pageAdapter(pages: List<Page>) = object : ArrayAdapter<Page>(this, 0, pages) {
        override fun getView(position: Int, convertView: View?, parent: ViewGroup): View {
            val page = getItem(position)!!
            val host = BrowserPolicy.webUrl(page.url)?.host?.removePrefix("www.") ?: page.url
            val text = LinearLayout(context).apply {
                orientation = LinearLayout.VERTICAL
                addView(label(page.title.ifBlank { host }, 16f).apply {
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                })
                addView(label(host, 13f, R.color.muted).apply {
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                })
            }
            return LinearLayout(context).apply {
                setPadding(dp(16), dp(8), dp(16), dp(8))
                minimumHeight = dp(60)
                gravity = Gravity.CENTER_VERTICAL
                addView(siteBadge(host, 36, page.url), LinearLayout.LayoutParams(dp(36), dp(36)).apply { marginEnd = dp(14) })
                addView(text, LinearLayout.LayoutParams(0, -2, 1f))
            }
        }
    }

    private fun isTablet() = resources.configuration.screenWidthDp >= 600

    private fun isNightMode() =
        (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES

    private fun startPage(): View = ScrollView(this).apply {
        setBackgroundColor(getColor(R.color.surface))
        isFillViewport = true
        val maxContainerWidth = dp(640)
        val container = object : FrameLayout(this@MainActivity) {
            override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
                val width = MeasureSpec.getSize(widthMeasureSpec)
                val spec = if (width > maxContainerWidth) {
                    MeasureSpec.makeMeasureSpec(maxContainerWidth, MeasureSpec.getMode(widthMeasureSpec))
                } else widthMeasureSpec
                super.onMeasure(spec, heightMeasureSpec)
            }
        }
        startNormalBox = LinearLayout(this@MainActivity).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(24), dp(24), dp(24), dp(24))
            addView(ImageView(this@MainActivity).apply {
                setImageResource(R.mipmap.ic_launcher)
                scaleType = ImageView.ScaleType.CENTER_CROP
                background = rounded(getColor(R.color.panel), 22)
                clipToOutline = true
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            }, LinearLayout.LayoutParams(dp(64), dp(64)))   // the 192 px icon stays sharp at this size
            addView(label(getString(R.string.app_name), 26f, bold = true).center(), LinearLayout.LayoutParams(-1, -2).apply {
                topMargin = dp(10)
            })
            val searchPill = label(L("Adresse oder Suchbegriff eingeben", "Enter an address or a search"), 15f, R.color.muted).apply {
                gravity = Gravity.CENTER_VERTICAL
                minHeight = dp(48)
                minimumHeight = dp(48)
                setPadding(dp(16), dp(12), dp(16), dp(12))
                background = pressable(getColor(R.color.field), 14, getColor(R.color.line))
                leadingIcon(R.drawable.ic_search, getColor(R.color.muted))
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
                isFocusable = true
                setOnClickListener { focusAddress() }
            }
            addView(searchPill, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(18) })
            startHint = label(L("Tippe oben, um eine Adresse oder Suche einzugeben", "Tap above to enter an address or search"), 14f, R.color.muted).center()
            addView(startHint, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) })
            favourites = LinearLayout(this@MainActivity).apply { orientation = LinearLayout.VERTICAL }
            addView(favourites, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(20) })
            blockedTotal = label("", 13f, R.color.muted).center()
                .leadingIcon(R.drawable.ic_shield).apply { fontFeatureSettings = "'tnum'" }
            addView(blockedTotal, LinearLayout.LayoutParams(-2, -2).apply { topMargin = dp(20) })
        }
        startPrivateBox = LinearLayout(this@MainActivity).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setPadding(dp(28), dp(36), dp(28), dp(36))
            visibility = View.GONE
            addView(ImageView(this@MainActivity).apply {
                setImageResource(R.drawable.ic_private)
                imageTintList = ColorStateList.valueOf(getColor(R.color.private_ink))
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            }, LinearLayout.LayoutParams(dp(56), dp(56)))
            addView(label(L("Privater Tab", "Private tab"), 24f, bold = true).center(), LinearLayout.LayoutParams(-1, -2).apply {
                topMargin = dp(14)
            })
            addView(
                label(
                    L(
                        "Chronik, Cookies und Cache werden in diesem Tab nicht gespeichert.",
                        "History, cookies, and cache are not saved in this tab.",
                    ),
                    15f,
                    R.color.muted,
                ).center(),
                LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) },
            )
        }
        container.addView(startNormalBox, FrameLayout.LayoutParams(-1, -2, Gravity.CENTER))
        container.addView(startPrivateBox, FrameLayout.LayoutParams(-1, -2, Gravity.CENTER))
        addView(container, FrameLayout.LayoutParams(-1, -2, Gravity.CENTER))
    }

    private fun fillStartPage() {
        val isPrivate = session.current.isPrivate
        startPrivateBox.visibility = if (isPrivate) View.VISIBLE else View.GONE
        startNormalBox.visibility = if (isPrivate) View.GONE else View.VISIBLE
        if (isPrivate) return
        val library = session.library
        val links = if (session.showsStartPageShortcuts) library.effectiveStartPageShortcuts() else emptyList()
        val total = NumberFormat.getIntegerInstance().format(session.blockedTotal)
        blockedTotal.text = blocker.status + "\n" + L("$total Werbung und Tracker blockiert", "$total ads and trackers blocked")
        favourites.removeAllViews()
        startHint.visibility = if (links.isEmpty()) View.VISIBLE else View.GONE
        if (links.isEmpty()) return
        val hasCustom = library.quickLinks != null
        val hasBookmarks = library.bookmarks.isNotEmpty()
        favourites.addView(
            label(
                when {
                    hasCustom -> L("Verknüpfungen", "Shortcuts")
                    hasBookmarks -> L("Favoriten", "Favourites")
                    else -> L("Häufig besucht", "Frequently visited")
                },
                17f,
                bold = true,
            ).leadingIcon(if (hasCustom || hasBookmarks) R.drawable.ic_star else R.drawable.ic_history, getColor(R.color.muted)),
            LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(12); marginStart = dp(4) },
        )
        val columns = if (isTablet()) 6 else 4
        val indexed = links.withIndex().toList()
        for (row in indexed.chunked(columns)) {
            val line = LinearLayout(this)
            for ((index, link) in row) line.addView(tile(link.page, index, links.size), LinearLayout.LayoutParams(0, -2, 1f))
            repeat(columns - row.size) { line.addView(View(this), LinearLayout.LayoutParams(0, 0, 1f)) }
            favourites.addView(line, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(8) })
        }
    }

    /** The same site gets the same colour as on iOS (hue from the sum of its letters). */
    private fun tileColour(host: String) =
        Color.HSVToColor(floatArrayOf((host.sumOf { it.code } % 360).toFloat(), 0.55f, 0.7f))

    private fun cachedSiteIcon(url: String?, host: String): Pair<Bitmap?, Boolean> {
        var icon = iconCache.get(url)
        if (icon == null) {
            val file = session.iconFile(host)
            if (file.exists()) {
                icon = android.graphics.BitmapFactory.decodeFile(file.path)
                if (icon != null && url != null) iconCache.put(url, icon)
            }
        }
        val dark = icon != null && iconCache.isDark(url)
        return icon to dark
    }

    /** The site's own icon when one was seen, else its first letter on its colour: tiles, lists and suggestions. */
    private fun siteBadge(host: String, size: Int, url: String? = null): View {
        val (icon, dark) = cachedSiteIcon(url, host)
        val radius = size / 4
        val backdrop = if (isNightMode() && dark) Color.rgb(0xE8, 0xEE, 0xEA) else getColor(R.color.field)
        return (if (icon != null) ImageView(this).apply {
            setImageBitmap(icon)
            scaleType = ImageView.ScaleType.FIT_CENTER
            val inset = dp(size) / 5
            setPadding(inset, inset, inset, inset)
            background = rounded(backdrop, radius)
        } else label(host.take(1).uppercase(), size * 0.4f, bold = true).center().apply {
            setTextColor(Color.WHITE)
            background = rounded(tileColour(host), radius)
        }).apply { importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO }
    }

    private fun tile(page: Page, index: Int, totalCount: Int): View {
        val url = BrowserPolicy.webUrl(page.url)
        val host = url?.host?.removePrefix("www.") ?: page.url
        val title = page.title.ifBlank { host }
        return LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(4), dp(8), dp(4), dp(8))
            background = pressable(Color.TRANSPARENT, 12)
            contentDescription = title
            isFocusable = true
            addView(siteBadge(host, 56, page.url), LinearLayout.LayoutParams(dp(56), dp(56)))
            addView(label(title, 12f).center().apply {
                maxLines = 2
                ellipsize = TextUtils.TruncateAt.END
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(6) })
            setOnClickListener {
                clearNotice()
                url?.let(session::open)
            }
            setOnLongClickListener { view ->
                PopupMenu(this@MainActivity, view).apply {
                    menu.add(0, 1, 0, L("Entfernen", "Remove"))
                    if (index > 0) menu.add(0, 2, 1, L("Nach links", "Move left"))
                    if (index < totalCount - 1) menu.add(0, 3, 2, L("Nach rechts", "Move right"))
                    menu.add(0, 4, 3, L("Verknüpfungen verwalten …", "Manage shortcuts …"))
                    setOnMenuItemClickListener { item ->
                        when (item.itemId) {
                            1 -> {
                                session.library.removeQuickLinkAt(index)
                                fillStartPage()
                            }
                            2 -> {
                                session.library.moveQuickLink(index, index - 1)
                                fillStartPage()
                            }
                            3 -> {
                                session.library.moveQuickLink(index, index + 1)
                                fillStartPage()
                            }
                            4 -> showStartPageShortcutsDialog()
                        }
                        true
                    }
                }.show()
                true
            }
        }
    }

    private fun showStartPageShortcutsDialog() {
        val content = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(16), dp(8), dp(16), dp(8))
        }
        lateinit var fill: () -> Unit
        fill = {
            content.removeAllViews()
            val links = session.library.effectiveStartPageShortcuts()
            if (links.isEmpty()) {
                content.addView(label(L("Keine Verknüpfungen vorhanden.", "No shortcuts yet."), 15f, R.color.muted).apply {
                    setPadding(dp(8), dp(12), dp(8), dp(12))
                })
            } else {
                links.forEachIndexed { index, link ->
                    val host = BrowserPolicy.webUrl(link.page.url)?.host?.removePrefix("www.") ?: link.page.url
                    content.addView(LinearLayout(this).apply {
                        gravity = Gravity.CENTER_VERTICAL
                        minimumHeight = dp(56)
                        setPadding(dp(4), dp(4), dp(4), dp(4))
                        addView(siteBadge(host, 36, link.page.url), LinearLayout.LayoutParams(dp(36), dp(36)).apply { marginEnd = dp(12) })
                        addView(LinearLayout(this@MainActivity).apply {
                            orientation = LinearLayout.VERTICAL
                            addView(label(link.page.title.ifBlank { host }, 15f).apply {
                                maxLines = 1
                                ellipsize = TextUtils.TruncateAt.END
                            })
                            addView(label(host, 12f, R.color.muted).apply {
                                maxLines = 1
                                ellipsize = TextUtils.TruncateAt.END
                            })
                        }, LinearLayout.LayoutParams(0, -2, 1f))
                        if (index > 0) {
                            addView(icon(R.drawable.ic_up, L("Nach oben", "Move up")) {
                                session.library.moveQuickLink(index, index - 1)
                                fillStartPage()
                                fill()
                            }, barItem)
                        }
                        if (index < links.lastIndex) {
                            addView(icon(R.drawable.ic_down, L("Nach unten", "Move down")) {
                                session.library.moveQuickLink(index, index + 1)
                                fillStartPage()
                                fill()
                            }, barItem)
                        }
                        addView(icon(R.drawable.ic_close, L("Entfernen", "Remove")) {
                            session.library.removeQuickLinkAt(index)
                            fillStartPage()
                            fill()
                        }, barItem)
                    })
                }
            }
        }
        fill()
        AlertDialog.Builder(this)
            .setTitle(L("Startseiten-Verknüpfungen", "Start page shortcuts"))
            .setView(ScrollView(this).apply { addView(content) })
            .setPositiveButton(L("Fertig", "Done"), null)
            .setNeutralButton(L("Hinzufügen …", "Add …")) { _, _ -> promptAddStartPageShortcut() }
            .setNegativeButton(L("Zurücksetzen", "Reset")) { _, _ ->
                session.library.resetQuickLinks()
                fillStartPage()
                notice(L("Verknüpfungen zurückgesetzt", "Shortcuts reset"))
            }
            .show()
    }

    private fun promptAddStartPageShortcut() {
        val urlInput = EditText(this).apply {
            hint = "https://example.com"
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            setSingleLine(true)
        }
        val titleInput = EditText(this).apply {
            hint = L("Titel (optional)", "Title (optional)")
            setSingleLine(true)
        }
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(8), dp(20), 0)
            addView(urlInput)
            addView(titleInput)
        }
        val dialog = AlertDialog.Builder(this)
            .setTitle(L("Verknüpfung hinzufügen", "Add shortcut"))
            .setView(box)
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .setPositiveButton(L("Hinzufügen", "Add"), null)
            .show()
        dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
            val rawUrl = urlInput.text.toString().trim()
            if (normalizeQuickLinkUrl(rawUrl) == null) {
                urlInput.error = L("Ungültige Webadresse", "Invalid web address")
                return@setOnClickListener
            }
            session.library.addQuickLink(rawUrl, titleInput.text.toString().trim().ifEmpty { null })
            fillStartPage()
            dialog.dismiss()
            showStartPageShortcutsDialog()
        }
    }

    private fun makeErrorOverlay(): View = ScrollView(this).apply {
        setBackgroundColor(getColor(R.color.surface))
        isFillViewport = true
        isClickable = true
        visibility = View.GONE
        val box = LinearLayout(this@MainActivity).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setPadding(dp(28), dp(32), dp(28), dp(32))
            errorIcon = ImageView(this@MainActivity).apply {
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            }
            addView(errorIcon, LinearLayout.LayoutParams(dp(48), dp(48)))
            errorTitle = label("", 22f, bold = true).center()
            addView(errorTitle, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(14) })
            errorHost = label("", 14f, R.color.muted).center().apply {
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
            }
            addView(errorHost, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(6) })
            errorDesc = label("", 15f, R.color.muted).center()
            addView(errorDesc, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(10) })
            errorPrimaryBtn = actionLabel(L("Erneut laden", "Reload"), primary = true) {
                val tab = session.current
                val failedUrl = tab.pageFailure?.url
                session.clearPageFailure(tab)
                if (tab.address != null) session.reload()
                else failedUrl?.let(BrowserPolicy::webUrl)?.let(session::open)
            }
            addView(errorPrimaryBtn, LinearLayout.LayoutParams(-2, -2).apply { topMargin = dp(20) })
            errorSecondaryRow = LinearLayout(this@MainActivity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER
            }
            addView(errorSecondaryRow, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(10) })
        }
        addView(box, FrameLayout.LayoutParams(-1, -2, Gravity.CENTER))
    }

    private fun updateErrorOverlay() {
        val tab = session.current
        val failure = tab.pageFailure
        if (failure == null) {
            errorOverlay.visibility = View.GONE
            return
        }
        errorOverlay.visibility = View.VISIBLE
        val host = BrowserPolicy.webUrl(failure.url)?.host?.removePrefix("www.") ?: failure.url
        errorHost.text = host
        val iconRes: Int
        val tintRes: Int
        val title: String
        val desc: String
        when (failure.reason) {
            PageFailure.Reason.OFFLINE -> {
                iconRes = R.drawable.ic_globe
                tintRes = R.color.muted
                title = L("Keine Internetverbindung", "No internet connection")
                desc = L("Die Seite konnte nicht geladen werden. Sobald wieder eine Verbindung besteht, wird automatisch neu geladen.",
                    "The page could not be loaded. It will reload automatically once you are back online.")
            }
            PageFailure.Reason.HOST_NOT_FOUND -> {
                iconRes = R.drawable.ic_search
                tintRes = R.color.muted
                title = L("Seite nicht gefunden", "Site not found")
                desc = L("Die Adresse konnte nicht aufgelöst werden. Prüfe die Schreibweise oder versuche es später erneut.",
                    "The address could not be resolved. Check the spelling or try again later.")
            }
            PageFailure.Reason.TIMEOUT -> {
                iconRes = R.drawable.ic_refresh
                tintRes = R.color.muted
                title = L("Zeitüberschreitung", "Connection timed out")
                desc = L("Der Server hat zu lange nicht geantwortet.", "The server took too long to respond.")
            }
            PageFailure.Reason.CERTIFICATE -> {
                iconRes = R.drawable.ic_shield
                tintRes = R.color.danger
                title = L("Verbindung nicht sicher", "Connection not secure")
                desc = L("Das Sicherheitszertifikat dieser Website ist ungültig oder nicht vertrauenswürdig.",
                    "This site's security certificate is invalid or untrusted.")
            }
            PageFailure.Reason.CRASHED -> {
                iconRes = R.drawable.ic_close
                tintRes = R.color.danger
                title = L("Tab abgestürzt", "Tab crashed")
                desc = L("Der Webprozess dieses Tabs wurde unerwartet beendet.", "The web process for this tab ended unexpectedly.")
            }
        }
        errorIcon.setImageResource(iconRes)
        errorIcon.imageTintList = ColorStateList.valueOf(getColor(tintRes))
        errorTitle.text = title
        errorDesc.text = desc
        errorSecondaryRow.removeAllViews()
        fun addSecondary(label: String, action: () -> Unit) {
            errorSecondaryRow.addView(
                actionLabel(label, primary = false, action = action),
                LinearLayout.LayoutParams(-2, -2).apply { setMargins(dp(6), 0, dp(6), 0) },
            )
        }
        if (failure.reason == PageFailure.Reason.CERTIFICATE) {
            addSecondary(L("Zertifikatsdetails", "Certificate details")) {
                showSiteConnection(failedNavigation = true)
            }
        }
        if (failure.reason == PageFailure.Reason.HOST_NOT_FOUND) {
            addSecondary(L("Im Webarchiv suchen", "Search Web Archive")) {
                BrowserPolicy.webUrl("https://web.archive.org/web/*/${failure.url}")?.let { archive ->
                    session.clearPageFailure(tab)
                    session.open(archive)
                }
            }
        }
        if (session.canDismissPageFailure(tab)) {
            addSecondary(L("Zurück", "Back")) {
                session.clearPageFailure(tab)
            }
        }
    }

    private fun updateSplitFocusBars() {
        val activeSplit = isTablet() && session.splitTab != null
        primaryFocusBar.visibility = if (activeSplit && !splitFocused) View.VISIBLE else View.GONE
        splitFocusBar.visibility = if (activeSplit && splitFocused) View.VISIBLE else View.GONE
    }

    private fun syncWebHosts(active: WebView) {
        val split = if (isTablet()) session.splitTab else null
        val splitView = split?.webView
        if (split != null && splitView != null && splitView !== active) {
            if (active.parent !== webHost) {
                (active.parent as? ViewGroup)?.removeView(active)
                webHost.addView(active, fillFrame)
            }
            for (i in 0 until webHost.childCount) {
                val child = webHost.getChildAt(i)
                child.visibility = if (child === active) View.VISIBLE else View.GONE
            }
            if (splitView.parent !== splitWebHost) {
                (splitView.parent as? ViewGroup)?.removeView(splitView)
                while (splitWebHost.childCount > 0) {
                    val old = splitWebHost.getChildAt(0)
                    splitWebHost.removeViewAt(0)
                    if (old.parent == null) {
                        old.visibility = View.GONE
                        webHost.addView(old, fillFrame)
                    }
                }
                splitWebHost.addView(splitView, fillFrame)
            }
            splitView.visibility = View.VISIBLE
            splitDivider.visibility = View.VISIBLE
            splitPane.visibility = View.VISIBLE
            updateSplitFocusBars()
        } else {
            splitFocused = false
            while (splitWebHost.childCount > 0) {
                val child = splitWebHost.getChildAt(0)
                splitWebHost.removeViewAt(0)
                child.visibility = View.GONE
                webHost.addView(child, fillFrame)
            }
            splitDivider.visibility = View.GONE
            splitPane.visibility = View.GONE
            updateSplitFocusBars()
            if (active.parent !== webHost) {
                (active.parent as? ViewGroup)?.removeView(active)
                webHost.addView(active, fillFrame)
            }
            for (i in 0 until webHost.childCount) {
                val child = webHost.getChildAt(i)
                child.visibility = if (child === active) View.VISIBLE else View.GONE
            }
        }
    }

    private fun updateDownloadProgressButton() {
        main.removeCallbacks(downloadProgressTick)
        val fraction = session.downloads.activeProgress()
        if (fraction == null) {
            downloadProgressButton.visibility = View.GONE
            return
        }
        val pct = (fraction * 100f).toInt().coerceIn(0, 100)
        downloadProgressButton.text = "$pct%"
        downloadProgressButton.contentDescription = L("Downloads · $pct %", "Downloads · $pct%")
        downloadProgressButton.visibility = View.VISIBLE
        main.postDelayed(downloadProgressTick, 400L)
    }

    private fun renderChrome() {
        pageChanged()
    }

    private fun openAddress(url: String) {
        clearNotice()
        closeFindBar()
        BrowserPolicy.webUrl(url)?.let(session::open)
    }

    private fun makeNotice() = LinearLayout(this).apply {
        noticeBar = this
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        setPadding(dp(13), dp(6), dp(6), dp(6))
        background = rounded(getColor(R.color.panel), 14, getColor(R.color.line))
        elevation = dp(3).toFloat()
        visibility = View.GONE
        setOnClickListener { clearNotice() }   // lasting notices have no timer
        noticeText = label("", 14f).apply {
            maxLines = 2
            ellipsize = TextUtils.TruncateAt.END
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        }
        addView(noticeText, LinearLayout.LayoutParams(0, -2, 1f))
        noticeOpen = actionLabel(L("Öffnen", "Open")) {
            val destination = noticeDestination
            val run = noticeRun
            clearNotice()
            if (run != null) run() else if (destination != null) session.open(destination)
        }
        addView(noticeOpen)
    }

    /**
     * The bars slide away while the reader scrolls down and come back on the first bit of scrolling up.
     * This follows the finger, not the page position: hiding the bars resizes the page, which shifts
     * the position too and would bring the bars straight back at the end of a page.
     */
    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_DOWN) {
            touchY = event.rawY
            travel = 0f
        } else if (event.actionMasked == MotionEvent.ACTION_MOVE && !showingTabs && !inFullscreen && findBar.visibility != View.VISIBLE &&
            devTools.visibility != View.VISIBLE
        ) {
            val step = event.rawY - touchY
            touchY = event.rawY
            travel = if ((step > 0) == (travel > 0)) travel + step else step
            val scrolled = session.activeView.scrollY
            // Further down than the bars are tall: the page grows by their height when they go, and a
            // short page must not land back at the top, where they return.
            if (travel > dp(8) || scrolled == 0) hideBars(false)
            else if (travel < -dp(40) && scrolled > bars.sumOf { it.height } && !address.hasFocus()) hideBars(true)
        }
        return super.dispatchTouchEvent(event)
    }

    private fun hideBars(hide: Boolean) {
        // TalkBack needs the buttons in reach.
        if (hide == barsHidden || hide && getSystemService(AccessibilityManager::class.java).isTouchExplorationEnabled) return
        barsHidden = hide
        TransitionManager.beginDelayedTransition(
            browser,
            TransitionSet().setDuration(220)
                .addTransition(Slide(Gravity.TOP).addTarget(bars[0]))
                .addTransition(Slide(Gravity.BOTTOM).addTarget(bars[1]))
                .addTransition(ChangeBounds()),
        )
        for (bar in bars) bar.visibility = if (hide) View.GONE else View.VISIBLE
    }

    override fun blockedChanged() {
        if (isDestroyed) return
        val count = if (session.current.address == null) 0 else session.current.blocked.get()
        blockedBadge.visibility = if (count > 0) View.VISIBLE else View.GONE
        blockedBadge.text = if (count > 99) "99+" else count.toString()
        settingsButton.contentDescription = if (count > 0) L("Einstellungen, $count blockiert", "Settings, $count blocked")
            else L("Einstellungen", "Settings")
    }

    override fun devChanged() {
        if (!isDestroyed) devTools.update()
    }

    private fun openDevTools() {
        hideBars(false)
        devTools.visibility = View.VISIBLE
        devTools.update()
    }

    private fun closeDevTools() {
        devTools.visibility = View.GONE
        devTools.hidden()
        WindowCompat.getInsetsController(window, devTools).hide(WindowInsetsCompat.Type.ime())
        root.requestFocus()
    }

    override fun pageChanged() {
        if (::passwordVault.isInitialized) passwordVault.cancelIfUnavailable()
        if (wiping || switchingProfile || isDestroyed) return
        val private = session.current.isPrivate
        val privacyChanged = addressField.tag != private
        if (privacyChanged) {
            val wasPrivate = addressField.tag == true
            addressField.tag = private
            if (private) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
            address.isSaveEnabled = !private
            if (private || wasPrivate) {
                clearSuggestions()
                if (address.hasFocus()) endEditing()
            }
            addressField.background = rounded(getColor(if (private) R.color.private_field else R.color.field), 12)
            address.hint = if (private) L("Privat: Adresse oder Suche", "Private: address or search") else L("Adresse oder Suche", "Address or search")
        }
        if (recentlyClosedDialog != null && displayedClosedIds != session.recentlyClosed.map(ClosedTab::id)) {
            recentlyClosedDialog?.dismiss()
        }
        displayedConnection?.let { if (it != session.siteConnectionPage()) siteConnectionDialog?.dismiss() }
        sitePermissionInvalidated()
        if (downloadsDialog?.isPrivate?.let { it != session.current.isPrivate } == true) {
            downloadsDialog?.dismiss()
            downloadsDialog = null
        }
        blockedChanged()
        devTools.update()
        if (session.current.progress < 100) hideBars(false)   // a new page starts with the bars
        val active = session.activeView
        if (findingView !== active) {
            findingView?.setFindListener(null)
            findingView = active
            active.setFindListener { activeOrdinal, count, done ->
                if (!done) return@setFindListener
                findCount.text = if (findInput.text.isEmpty()) ""
                else if (count == 0) "0/0"
                else "${activeOrdinal + 1}/$count"
            }
        }
        syncWebHosts(active)
        // A popup starts without an address (about:blank, a form posted into it) and must stay visible.
        emptyPage.visibility = if (session.current.address == null && session.current.opener == null && session.current.pageFailure == null) View.VISIBLE else View.GONE
        if (session.current.address == null) fillStartPage()
        if (session.current.address == null) closeFindBar()
        updateErrorOverlay()
        hoverLinkChanged(session.current.hoverLink)
        updateDownloadProgressButton()
        if (!address.hasFocus() && address.text.toString() != shownAddress()) address.setText(shownAddress())
        back.isEnabled = active.canGoBack() || session.canDismissPageFailure(session.current)
        forward.isEnabled = active.canGoForward()
        back.alpha = if (back.isEnabled) 1f else 0.38f
        forward.alpha = if (forward.isEnabled) 1f else 0.38f
        progress.progress = session.current.progress
        progress.visibility = if (session.current.progress < 100) View.VISIBLE else View.INVISIBLE
        val count = NumberFormat.getIntegerInstance().format(session.tabs.size)
        tabSwitcher.text = count
        tabSwitcher.contentDescription = L("Tabübersicht · $count offen", "Tab overview · $count open")
        updateAddressControls()
        if (privacyChanged && !private) window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
    }

    override fun tabDisposed(view: WebView) {
        if (isDestroyed) return
        (view.parent as? ViewGroup)?.removeView(view)
        if (findingView === view) {
            findingView?.setFindListener(null)
            findingView = null
        }
    }

    override fun hoverLinkChanged(url: String) {
        if (isDestroyed || !::hoverPill.isInitialized) return
        if (url.isBlank()) {
            hoverPill.visibility = View.GONE
        } else {
            hoverPill.text = url
            hoverPill.visibility = View.VISIBLE
        }
    }

    override fun notice(text: String, destination: HttpUrl?, lasting: Boolean) {
        if (wiping || isDestroyed) return
        noticeText.text = text
        noticeDestination = destination
        noticeRun = null
        (noticeOpen as TextView).apply {
            this.text = L("Öffnen", "Open")
            leadingIcon(R.drawable.ic_open)
        }
        noticeOpen.visibility = if (destination != null) View.VISIBLE else View.GONE
        noticeBar.visibility = View.VISIBLE
        main.removeCallbacks(hideNotice)
        if (!lasting) main.postDelayed(hideNotice, 6500)
    }

    override fun noticeAction(text: String, action: String, lasting: Boolean, run: () -> Unit) {
        notice(text, null, lasting)
        if (wiping || isDestroyed) return
        noticeRun = run
        (noticeOpen as TextView).apply {
            this.text = action
            setCompoundDrawablesRelative(null, null, null, null)
        }
        noticeOpen.visibility = View.VISIBLE
    }

    override fun askLogin(host: String, realm: String, done: (Pair<String, String>?) -> Unit) {
        if (wiping || isDestroyed) return done(null)
        val user = EditText(this).apply {
            hint = L("Benutzername", "Username")
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            isSingleLine = true
        }
        val password = EditText(this).apply {
            hint = L("Passwort", "Password")
            isSingleLine = true   // before the input type: it would drop the password mask again
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
        }
        val fields = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(4), dp(20), 0)
            addView(user)
            addView(password)
        }
        var answered = false
        AlertDialog.Builder(this)
            .setTitle(L("Anmelden", "Sign in"))
            .setMessage(host + if (realm.isNotBlank()) " · $realm" else "")
            .setView(fields)
            .setPositiveButton(L("Anmelden", "Sign in")) { _, _ ->
                answered = true
                done(user.text.toString() to password.text.toString())
            }
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .setOnDismissListener { if (!answered) done(null) }
            .show()
    }

    override fun askUnresponsive(done: (Boolean) -> Unit) {
        if (wiping || isDestroyed) return done(false)
        var answered = false
        AlertDialog.Builder(this)
            .setTitle(L("Seite reagiert nicht", "Page unresponsive"))
            .setMessage(session.current.host.orEmpty())
            .setPositiveButton(L("Warten", "Wait")) { _, _ -> }
            .setNegativeButton(L("Beenden", "End")) { _, _ ->
                answered = true
                done(true)
            }
            .setOnDismissListener { if (!answered) done(false) }
            .show()
    }

    override fun showLinkActions(link: HttpUrl?, image: HttpUrl?) {
        if (wiping || isDestroyed) return
        val tab = session.current
        val page = tab.committed
        val inspectTarget = tab.elementInspector?.contextAction()
        val cleaned = link?.let(BrowserPolicy::cleanUrl)
        val options = buildList<Triple<String, Int, () -> Unit>> {
            if (cleaned != null) {
                add(Triple(L("In neuem Tab öffnen", "Open in new tab"), R.drawable.ic_add) { session.openInNewTab(cleaned, inBackground = false) })
                add(Triple(L("Im Hintergrund öffnen", "Open in background"), R.drawable.ic_tabs) { session.openInNewTab(cleaned, inBackground = true) })
                if (session.supportsPrivate) {
                    add(Triple(L("In privatem Tab öffnen", "Open in private tab"), R.drawable.ic_private) {
                        session.newPrivateTab()
                        session.open(cleaned)
                    })
                }
                add(Triple(L("Link kopieren", "Copy link"), R.drawable.ic_copy) {
                    getSystemService(ClipboardManager::class.java)
                        ?.setPrimaryClip(ClipData.newPlainText("URL", cleaned.toString()))
                    notice(L("Link kopiert", "Link copied"))
                })
                add(Triple(L("Link teilen", "Share link"), R.drawable.ic_share) { shareUrl(cleaned.toString(), cleaned.host) })
            }
            if (image != null) add(Triple(L("Bild laden", "Save image"), R.drawable.ic_download) { session.downloadMedia(image, audioOnly = false) })
            add(Triple(L("Element untersuchen", "Inspect element"), R.drawable.ic_inspect) {
                if (session.current === tab && tab.committed == page) {
                    openDevTools()
                    devTools.inspect(inspectTarget)
                }
            })
        }
        showActions((cleaned ?: image)?.host, options)
    }

    override fun offerDownload(url: HttpUrl, name: String) {
        if (wiping || isDestroyed) return
        val tab = session.current
        val page = tab.committed
        val file = MediaDownloads.safeFileName(name)
        val warning = if (MediaDownloads.isExecutable(file))
            L("\n\nDiese Datei kann Programme oder Skripte enthalten.", "\n\nThis file may contain software or scripts.") else ""
        AlertDialog.Builder(this)
            .setTitle(L("Datei laden?", "Download file?"))
            .setMessage(file + "\n" + url.host + warning)
            .setPositiveButton(L("Laden", "Download")) { _, _ ->
                if (session.current === tab && tab.committed == page) session.downloadMedia(url, audioOnly = false, name = file)
            }
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .show()
    }

    private var filePick: ValueCallback<Array<Uri>?>? = null

    override fun pickFiles(params: WebChromeClient.FileChooserParams, done: ValueCallback<Array<Uri>?>): Boolean {
        filePick?.onReceiveValue(null)
        val pick = params.createIntent()
        if (params.mode == WebChromeClient.FileChooserParams.MODE_OPEN_MULTIPLE) pick.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        filePick = done
        return runCatching { startActivityForResult(pick, PICK_FILES) }.onFailure { filePick = null }.isSuccess
    }

    override fun showMediaActions(kind: String, url: HttpUrl) {
        if (wiping || isDestroyed) return
        val options = buildList<Triple<String, Int, () -> Unit>> {
            add(Triple(if (kind == "video") L("Video laden", "Save video") else L("Audio laden", "Save audio"), R.drawable.ic_download) {
                session.downloadMedia(url, audioOnly = false)
            })
            if (kind == "video") add(Triple(L("Nur Ton laden (m4a)", "Sound only (m4a)"), R.drawable.ic_download) { session.downloadMedia(url, audioOnly = true) })
        }
        showActions(url.host, options, cancel = true)
    }

    /** A list of actions with leading icons, as the long-press menus show them. */
    private fun showActions(title: String?, options: List<Triple<String, Int, () -> Unit>>, cancel: Boolean = false) {
        val rows = object : ArrayAdapter<String>(this, android.R.layout.simple_list_item_1, options.map { it.first }) {
            override fun getView(position: Int, convertView: View?, parent: ViewGroup): View =
                (super.getView(position, convertView, parent) as TextView)
                    .leadingIcon(options[position].second, getColor(R.color.muted))
        }
        AlertDialog.Builder(this)
            .setTitle(title)
            .setAdapter(rows) { _, which -> options[which].third() }
            .apply { if (cancel) setNegativeButton(L("Abbrechen", "Cancel"), null) }
            .show()
    }

    override fun share(text: String, title: String?) = shareUrl(text, title)

    private fun shareUrl(url: String, title: String?) {
        val share = Intent(Intent.ACTION_SEND).setType("text/plain")
            .putExtra(Intent.EXTRA_TEXT, url)
        if (!title.isNullOrBlank()) share.putExtra(Intent.EXTRA_SUBJECT, title)
        startActivity(Intent.createChooser(share, L("Teilen", "Share")))
    }

    override fun clearNotice() {
        main.removeCallbacks(hideNotice)
        hideNotice.run()
    }

    private fun focusAddress(showKeyboard: Boolean = true) {
        hideBars(false)
        address.requestFocus()
        address.selectAll()
        if (showKeyboard) WindowCompat.getInsetsController(window, address).show(WindowInsetsCompat.Type.ime())
    }

    private fun endEditing() {
        WindowCompat.getInsetsController(window, address).hide(WindowInsetsCompat.Type.ime())
        root.requestFocus()
    }

    /** The host, as in Chrome with "Nicht sicher" in front for unencrypted pages off the home network. */
    private fun shownAddress(): String {
        val url = session.current.address ?: return ""
        val warning = if (url.scheme == "http" && !BrowserPolicy.isLocal(url.host)) L("Nicht sicher · ", "Not secure · ") else ""
        return warning + session.current.host.orEmpty()
    }

    private fun updateAddressControls() {
        val editing = address.hasFocus()
        val loading = session.current.progress < 100
        val origin = WebsiteOrigin.from(session.current.address)
        val showConnection = !editing && origin != null
        siteConnectionButton.visibility = if (showConnection) View.VISIBLE else View.GONE
        siteConnectionButton.setImageResource(when {
            session.current.isPrivate -> R.drawable.ic_private
            origin?.usesHttps == false -> R.drawable.ic_globe
            else -> R.drawable.ic_shield
        })
        siteConnectionButton.imageTintList = ColorStateList.valueOf(getColor(when {
            origin?.usesHttps == false -> R.color.danger
            session.current.isPrivate -> R.color.private_ink
            else -> R.color.muted
        }))
        val addressIcon = when {
            showConnection -> 0
            session.current.isPrivate -> R.drawable.ic_private
            else -> R.drawable.ic_search
        }
        if (address.tag != addressIcon) {
            address.tag = addressIcon
            address.setPaddingRelative(dp(if (showConnection) 0 else 12), 0, dp(4), 0)
            if (showConnection) address.setCompoundDrawablesRelative(null, null, null, null)
            else address.leadingIcon(addressIcon, getColor(if (session.current.isPrivate) R.color.private_ink else R.color.muted))
        }
        tabSwitcher.visibility = if (editing) View.GONE else View.VISIBLE
        cancelAddress.visibility = if (editing) View.VISIBLE else View.GONE
        val showAction = if (editing) address.text.isNotEmpty() else session.current.address != null
        reload.visibility = if (showAction) View.VISIBLE else View.GONE
        reload.setImageResource(when {
            editing -> R.drawable.ic_clear_text
            loading -> R.drawable.ic_close
            else -> R.drawable.ic_refresh
        })
        reload.contentDescription = when {
            editing -> L("Eingabe leeren", "Clear text")
            loading -> L("Laden abbrechen", "Stop loading")
            else -> L("Neu laden", "Reload")
        }
    }

    override fun showFailedConnectionDetails() = showSiteConnection(failedNavigation = true)

    private fun showSiteConnection(failedNavigation: Boolean = false) {
        val details = session.siteConnectionDetails(failedNavigation) ?: return
        val message = buildString {
            appendLine(details.origin.address)
            append(details.status)
            details.certificate?.let { certificate ->
                val dateFormat = DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT)
                val fields = listOf(
                    L("Ausgestellt für", "Issued to") to certificate.subject,
                    L("Ausgestellt von", "Issued by") to certificate.issuer,
                    L("Gültig ab", "Valid from") to certificate.validFrom?.let(dateFormat::format),
                    L("Gültig bis", "Valid until") to certificate.validUntil?.let(dateFormat::format),
                    L("SHA-256-Fingerabdruck", "SHA-256 fingerprint") to certificate.sha256,
                )
                append("\n\n")
                append(L("Serverzertifikat", "Server Certificate"))
                for ((label, value) in fields) {
                    if (!value.isNullOrEmpty()) append("\n\n$label\n$value")
                }
            }
        }
        siteConnectionDialog?.dismiss()
        val dialog = AlertDialog.Builder(this).setTitle(L("Verbindungsdetails", "Connection Details"))
            .setMessage(message).setPositiveButton(L("Fertig", "Done"), null).create()
        if (details.page.tab.isPrivate) dialog.window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        siteConnectionDialog = dialog
        displayedConnection = details.page
        dialog.setOnDismissListener {
            if (siteConnectionDialog === dialog) {
                siteConnectionDialog = null
                displayedConnection = null
            }
        }
        dialog.show()
        dialog.findViewById<TextView>(android.R.id.message)?.setTextIsSelectable(true)
    }

    private fun openOverview() {
        if (openingTabs || showingTabs || wiping) return
        endEditing()
        closeFindBar()
        openingTabs = true
        val request = ++overviewRequest
        val tab = session.current
        val view = session.activeView
        val url = tab.address
        val width = minOf(view.width, view.height * 4 / 3)
        if (url == null || tab.committed != url || width < 16 || !view.isShown) {
            presentOverview(request)
            return
        }
        val location = IntArray(2)
        view.getLocationInWindow(location)
        val left = location[0] + (view.width - width) / 2
        val top = location[1]
        val source = Rect(left, top, left + width, top + width * 3 / 4)
        val thumbnail = Bitmap.createBitmap(240, 180, Bitmap.Config.ARGB_8888)
        val deadline = Runnable { presentOverview(request) }
        main.postDelayed(deadline, 400)
        try {
            PixelCopy.request(window, source, thumbnail, { result ->
                main.removeCallbacks(deadline)
                if (openingTabs && request == overviewRequest && !isDestroyed &&
                    result == PixelCopy.SUCCESS && session.current === tab && tab.address == url
                ) {
                    tab.preview = ByteArrayOutputStream().use { buffer ->
                        thumbnail.compress(Bitmap.CompressFormat.JPEG, 72, buffer)
                        buffer.toByteArray()
                    }
                }
                thumbnail.recycle()
                presentOverview(request)
            }, main)
        } catch (_: IllegalArgumentException) {
            thumbnail.recycle()
            main.removeCallbacks(deadline)
            presentOverview(request)
        }
    }

    private fun presentOverview(request: Int) {
        if (!openingTabs || request != overviewRequest || isDestroyed) return
        openingTabs = false
        showingTabs = true
        overview.refresh(showCurrent = true)
        syncLayers()
        if (focusTabSearch) {
            focusTabSearch = false
            overview.focusSearch()
        }
    }

    private fun closeOverview() {
        recentlyClosedDialog?.dismiss()
        if (openingTabs) {
            openingTabs = false
            overviewRequest++
        }
        focusTabSearch = false
        showingTabs = false
        syncLayers()
    }

    /** The licences of the app and everything it bundles or downloads; the file is shared with iOS. */
    private fun showLicenses() {
        val text = assets.open("licenses.txt").bufferedReader().use { it.readText() }
        AlertDialog.Builder(this)
            .setTitle(L("Lizenzen", "Licenses"))
            .setMessage(text)
            .setPositiveButton(L("Fertig", "Done"), null)
            .show()
    }

    private fun showRecentlyClosed() {
        val source = session
        val entries = source.recentlyClosed
        if (entries.isEmpty() || wiping || switchingProfile) return
        val labels = entries.map { entry ->
            val host = entry.url?.host
            val title = entry.title.ifBlank { host ?: L("Neuer Tab", "New Tab") }
            val subtitle = listOfNotNull(host?.takeIf { it != title }, entry.group?.name).joinToString(" · ")
            if (subtitle.isEmpty()) title else "$title\n$subtitle"
        }
        recentlyClosedDialog?.dismiss()
        val dialog = AlertDialog.Builder(this).setTitle(L("Kürzlich geschlossen", "Recently Closed"))
            .setItems(labels.toTypedArray()) { _, index ->
                if (session !== source || wiping || switchingProfile || !showingTabs) return@setItems
                if (source.reopenClosedTab(entries[index].id)) {
                    clearNotice()
                    closeFindBar()
                    closeOverview()
                } else overview.refresh()
            }
            .setNegativeButton(L("Fertig", "Done"), null).create()
        recentlyClosedDialog = dialog
        displayedClosedIds = entries.map(ClosedTab::id)
        dialog.setOnDismissListener {
            if (recentlyClosedDialog === dialog) {
                recentlyClosedDialog = null
                displayedClosedIds = emptyList()
            }
        }
        dialog.show()
    }

    /** Tap a history row to open it in this tab, or long-press to remove it. */
    private fun showLibrary(history: Boolean = false) {
        if (!history) return showBookmarks(emptyList())
        val library = session.library
        val pages = library.history.toMutableList()
        val rows = pageAdapter(pages)
        val builder = AlertDialog.Builder(this)
            .setTitle(L("Verlauf", "History"))
            .setIcon(getDrawable(R.drawable.ic_history)?.mutate()?.apply {
                setTint(getColor(R.color.muted))
            })
            .setPositiveButton(L("Fertig", "Done"), null)
            .setNeutralButton(L("Lesezeichen", "Bookmarks")) { _, _ -> showBookmarks(emptyList()) }
            .setOnDismissListener { pageChanged() }
        if (pages.isEmpty()) builder.setMessage(L("Noch kein Verlauf.", "No history yet."))
        else builder.setAdapter(rows) { _, which ->
            clearNotice()
            closeFindBar()
            BrowserPolicy.webUrl(pages[which].url)?.let(session::open)
        }
        val source = session
        if (canChangeHistory(source)) {
            builder.setNegativeButton(L("Verlauf verwalten", "Manage history")) { _, _ -> manageHistory(source) }
        }
        val dialog = builder.show()
        dialog.listView?.onItemLongClickListener = AdapterView.OnItemLongClickListener { _, _, position, _ ->
            val page = pages[position]
            library.removeVisit(page.url)
            rows.remove(page)
            notice(L("Entfernt", "Removed"))
            true
        }
    }

    private fun manageHistory(source: BrowserSession) {
        val actions = mutableListOf<Pair<String, () -> Unit>>()
        if (canChangeHistory(source)) actions += L("Verlauf aus Brave oder Chrome importieren …", "Import history from Brave or Chrome …") to {
            pickHistory(source)
        }
        if (canChangeHistory(source) && (source.library.history.isNotEmpty() || source.hasClosedTabs)) {
            actions += L("Verlauf löschen …", "Clear history …") to { chooseHistoryRange(source) }
        }
        if (actions.isNotEmpty()) AlertDialog.Builder(this).setTitle(L("Verlauf verwalten", "Manage history"))
            .setItems(actions.map { it.first }.toTypedArray()) { _, index -> actions[index].second() }
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .show()
    }

    private fun chooseHistoryRange(source: BrowserSession) {
        if (!canChangeHistory(source)) return
        val ranges = HistoryRange.entries
        var selected = HistoryRange.HOUR
        AlertDialog.Builder(this).setTitle(L("Zeitraum zum Löschen", "Time range to clear"))
            .setSingleChoiceItems(ranges.map { it.title }.toTypedArray(), selected.ordinal) { _, index -> selected = ranges[index] }
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .setPositiveButton(L("Weiter", "Continue")) { _, _ -> confirmClearHistory(source, selected) }
            .show()
    }

    private fun confirmClearHistory(source: BrowserSession, range: HistoryRange) {
        if (!canChangeHistory(source)) return
        val confirmation = L("Löscht Verlaufsadressen nach letztem Besuch und geschlossene Tabs nach Schließzeit. Ältere Einträge ohne Schließzeit fallen unter „Gesamter Zeitraum“.",
            "Removes history by last visit and closed tabs by closing time. Older tabs without a closing time are cleared with All time.")
        AlertDialog.Builder(this).setTitle(L("Verlauf löschen · ${range.title}", "Clear History · ${range.title}"))
            .setMessage(confirmation)
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .setPositiveButton(L("Löschen", "Clear")) { _, _ ->
                if (canChangeHistory(source)) {
                    if (source.clearHistory(range)) notice(L("Verlauf gelöscht", "History cleared"))
                    else notice(L("Verlauf und geschlossene Tabs konnten nicht vollständig gelöscht werden.",
                        "History and closed tabs could not be fully removed."))
                }
            }.show()
    }

    private fun showBookmarks(requestedFolder: List<String>) {
        val library = session.library
        val collection = library.bookmarkCollection
        val folder = generateSequence(requestedFolder) { if (it.isEmpty()) null else it.dropLast(1) }
            .first(collection::containsFolder)
        val children = collection.children(folder)
        val pages = collection.pages.filter { it.folder == folder }
        val labels = children.map { "▸  $it" } + pages.map { it.title.ifBlank { it.url } + "\n" + it.url }
        val dialog = AlertDialog.Builder(this)
            .setTitle(folder.lastOrNull() ?: L("Lesezeichen", "Bookmarks"))
            .setPositiveButton(L("Fertig", "Done"), null)
            .setNegativeButton(L("Neuer Ordner", "New Folder")) { _, _ -> editBookmarkFolder(library, collection, folder, null) }
            .setNeutralButton(if (folder.isEmpty()) L("Verlauf", "History") else L("Übergeordneter Ordner", "Parent Folder")) { _, _ ->
                if (folder.isEmpty()) showLibrary(history = true) else showBookmarks(folder.dropLast(1))
            }
            .setOnDismissListener { pageChanged() }
            .apply {
                if (labels.isEmpty()) setMessage(if (folder.isEmpty()) L("Noch keine Lesezeichen.", "No bookmarks yet.")
                    else L("Dieser Ordner ist leer.", "This folder is empty."))
                else setItems(labels.toTypedArray()) { _, index ->
                    if (index < children.size) {
                        showBookmarks(folder + children[index])
                    } else {
                        clearNotice()
                        closeFindBar()
                        BrowserPolicy.webUrl(pages[index - children.size].url)?.let(session::open)
                    }
                }
            }
            .show()
        dialog.listView?.setOnItemLongClickListener { _, _, index, _ ->
            if (index < children.size) {
                dialog.dismiss()
                showBookmarkFolderActions(library, collection, folder, folder + children[index])
                return@setOnItemLongClickListener true
            }
            val page = pages.getOrNull(index - children.size) ?: return@setOnItemLongClickListener false
            dialog.dismiss()
            val actions = arrayOf(L("Bearbeiten", "Edit"), L("Entfernen", "Remove"))
            AlertDialog.Builder(this).setTitle(page.title.ifBlank { page.url })
                .setItems(actions) { _, choice ->
                    if (choice == 0) editBookmark(page) { showBookmarks(folder) }
                    else {
                        library.removeBookmark(page.url)
                        showBookmarks(folder)
                    }
                }
                .setOnCancelListener { showBookmarks(folder) }.show()
            true
        }
    }

    private fun showBookmarkFolderActions(library: Library, snapshot: BookmarkCollection, parent: List<String>, path: List<String>) {
        val actions = arrayOf(L("Umbenennen oder verschieben", "Rename or Move"), L("Ordner löschen …", "Delete Folder …"))
        fun back() { if (session.library === library) showBookmarks(parent) }
        AlertDialog.Builder(this).setTitle(path.last()).setItems(actions) { _, choice ->
            if (choice == 0) {
                editBookmarkFolder(library, snapshot, parent, path)
            } else {
                AlertDialog.Builder(this).setTitle(L("Ordner und Inhalt löschen?", "Delete Folder and Contents?"))
                    .setMessage(path.joinToString(" › "))
                    .setPositiveButton(L("Löschen", "Delete")) { _, _ ->
                        if (session.library !== library) return@setPositiveButton
                        if (library.bookmarkCollection !== snapshot) {
                            notice(L("Die Lesezeichen wurden inzwischen geändert. Wähle den Ordner erneut aus.",
                                "Bookmarks changed while the dialog was open. Select the folder again."))
                        } else if (!library.deleteBookmarkFolder(path)) {
                            notice(L("Ordner konnte nicht gelöscht werden.", "Could not delete the folder."))
                        }
                    }
                    .setNegativeButton(L("Abbrechen", "Cancel"), null)
                    .setOnDismissListener { back() }.show()
            }
        }.setOnCancelListener { back() }.show()
    }

    private fun editBookmarkFolder(library: Library, snapshot: BookmarkCollection, parent: List<String>, path: List<String>?) {
        if (session.library !== library) return
        val parents = snapshot.availableParents(path)
        val name = EditText(this).apply {
            id = View.generateViewId()
            hint = L("Ordnername", "Folder Name")
            setSingleLine()
            setText(path?.last().orEmpty())
        }
        val target = Spinner(this).apply {
            id = View.generateViewId()
            adapter = ArrayAdapter(this@MainActivity, android.R.layout.simple_spinner_item, parents.map {
                if (it.isEmpty()) L("Lesezeichen", "Bookmarks") else it.joinToString(" › ")
            }).apply { setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item) }
            setSelection(parents.indexOf(parent).coerceAtLeast(0))
        }
        val fields = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), 0, dp(20), 0)
            addView(name)
            addView(label(L("Übergeordneter Ordner", "Parent Folder"), 14f).apply { labelFor = target.id })
            addView(target)
        }
        val dialog = AlertDialog.Builder(this)
            .setTitle(if (path == null) L("Neuer Ordner", "New Folder") else L("Ordner bearbeiten", "Edit Folder"))
            .setView(ScrollView(this).apply { addView(fields) })
            .setPositiveButton(L("Sichern", "Save"), null)
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .setOnDismissListener { if (session.library === library) showBookmarks(parent) }.show()
        dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
            if (session.library !== library || library.bookmarkCollection !== snapshot) {
                if (session.library === library) notice(L("Die Lesezeichen wurden inzwischen geändert. Öffne das Fenster erneut.",
                    "Bookmarks changed while the dialog was open. Reopen this window."))
                dialog.dismiss()
                return@setOnClickListener
            }
            val destination = parents.getOrNull(target.selectedItemPosition) ?: return@setOnClickListener
            val text = name.text.toString()
            val saved = if (path == null) library.createBookmarkFolder(destination, text) else library.moveBookmarkFolder(path, destination, text)
            if (saved) dialog.dismiss() else name.error = L("Ordner konnte nicht gespeichert werden. Prüfe Namen und Ziel.",
                "Could not save folder. Check the name and destination.")
        }
    }

    private fun editBookmark(page: Page, finished: () -> Unit) {
        val name = EditText(this).apply {
            hint = L("Titel", "Title")
            setSingleLine()
            setText(page.title)
        }
        val address = EditText(this).apply {
            hint = L("Webadresse", "Web Address")
            inputType = android.text.InputType.TYPE_CLASS_TEXT or android.text.InputType.TYPE_TEXT_VARIATION_URI
            setSingleLine()
            setText(page.url)
        }
        val path = EditText(this).apply {
            hint = L("Ordner (eine Ebene pro Zeile)", "Folder (one level per line)")
            inputType = android.text.InputType.TYPE_CLASS_TEXT or android.text.InputType.TYPE_TEXT_FLAG_MULTI_LINE
            setText(page.folder.joinToString("\n"))
        }
        val fields = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), 0, dp(20), 0)
            addView(name)
            addView(address)
            addView(path)
        }
        val dialog = AlertDialog.Builder(this).setTitle(L("Lesezeichen bearbeiten", "Edit Bookmark"))
            .setView(ScrollView(this).apply { addView(fields) })
            .setPositiveButton(L("Sichern", "Save"), null)
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .setOnDismissListener { finished() }.show()
        dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
            if (session.library.editBookmark(page, address.text.toString(), name.text.toString(), path.text.toString().lines())) {
                dialog.dismiss()
            } else {
                address.error = L("Ungültige Adresse, Duplikat oder inzwischen geändertes Lesezeichen.",
                    "Invalid address, duplicate, or bookmark changed since opening.")
            }
        }
    }

    private fun showSettings(anchor: View) {
        if (wiping || switchingProfile) return
        PopupMenu(this, anchor).apply {
            // Icons as in the iOS menu and in Chrome, Firefox and Brave; Android shows them from API 29 on.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) setForceShowIcon(true)
            val ink = getColor(R.color.muted)
            fun MenuItem.symbol(id: Int, color: Int = ink): MenuItem = setIcon(getDrawable(id)?.mutate()?.apply { setTint(color) })
            fun SubMenu.symbol(id: Int): SubMenu = setIcon(getDrawable(id)?.mutate()?.apply { setTint(ink) })
            val url = session.current.address
            val shortcutPage = currentHomeShortcutPage()
            val passwordTarget = session.passwordFillTarget()
            // Used often on top; zoom, the protection switches and the app settings one level down (as on iOS).
            if (url != null) {
                if (passwordTarget != null) {
                    menu.add(0, 79, 0, L("Gespeichertes Passwort einsetzen …", "Fill saved password …")).symbol(R.drawable.ic_private)
                }
                val zoom = session.zoom(url)
                menu.addSubMenu(0, 30, 0, L("Zoom: $zoom %", "Zoom: $zoom %")).symbol(R.drawable.ic_zoom).apply {
                    add(0, 13, 0, L("Größer", "Larger")).symbol(R.drawable.ic_zoom).isEnabled = zoom < 300
                    add(0, 14, 0, L("Kleiner", "Smaller")).symbol(R.drawable.ic_zoom_out).isEnabled = zoom > 50
                    if (zoom != 100) add(0, 15, 0, L("Zurücksetzen auf 100 %", "Reset to 100 %"))
                }
                val marked = session.library.isBookmarked(url)
                menu.add(0, 11, 0, if (marked) L("Lesezeichen entfernen", "Remove bookmark")
                    else L("Lesezeichen hinzufügen", "Add bookmark")).symbol(if (marked) R.drawable.ic_star_filled else R.drawable.ic_star)
                menu.add(0, 7, 0, L("Seite teilen", "Share page")).symbol(R.drawable.ic_share)
                menu.add(0, 82, 0, L("Bereinigten Link kopieren", "Copy clean link")).symbol(R.drawable.ic_copy)
                menu.add(0, 83, 0, L("Als PDF speichern …", "Save as PDF …")).symbol(R.drawable.ic_download)
                menu.add(0, 28, 0, L("Drucken …", "Print …")).symbol(R.drawable.ic_reader)
                menu.add(0, 84, 0, L("Tab wach halten", "Keep tab awake")).symbol(R.drawable.ic_eye).apply {
                    isCheckable = true
                    isChecked = session.current.keepsAwake
                }
                if (shortcutPage != null) menu.add(0, 29, 0, L("Zum Startbildschirm hinzufügen", "Add to Home screen")).symbol(R.drawable.ic_add)
                menu.add(0, 8, 0, L("Auf der Seite suchen", "Find on page")).symbol(R.drawable.ic_search)
                menu.add(0, 20, 0, L("Lesemodus", "Reader mode")).symbol(R.drawable.ic_reader)
                if (session.current.hasMedia) {
                    menu.addSubMenu(0, 36, 0, L("Video", "Video")).symbol(R.drawable.ic_pip).apply {
                        for ((index, speed) in videoSpeeds.withIndex())
                            add(0, 40 + index, 0, L("Tempo ", "Speed ") + NumberFormat.getNumberInstance().format(speed) + "×")
                        add(0, 37, 0, "−10 s")
                        add(0, 38, 0, "+10 s")
                        add(0, 39, 0, L("+85 s (Intro überspringen)", "+85 s (skip intro)"))
                        for ((index, boost) in videoBoosts.withIndex()) add(0, 50 + index, 0, L("Lautstärke ", "Volume ") + boost + " %")
                    }
                }
                if (session.canToggleTabMute) {
                    val muteLabel = if (session.supportsNativeTabMute) {
                        if (session.current.muted) L("Tab-Ton einschalten", "Unmute tab") else L("Tab stummschalten", "Mute tab")
                    } else {
                        if (session.current.muted) L("Medienton einschalten", "Unmute media") else L("Medien stummschalten", "Mute media")
                    }
                    menu.add(0, 46, 0, muteLabel).symbol(R.drawable.ic_close)
                }
                menu.add(0, 25, 0, L("Entwicklertools", "Developer tools")).symbol(R.drawable.ic_code)
                val blocked = NumberFormat.getIntegerInstance().format(session.current.blocked.get())
                menu.addSubMenu(0, 31, 0, L("Schutz · $blocked blockiert", "Protection · $blocked blocked")).symbol(R.drawable.ic_shield).apply {
                    add(0, 1, 0, L("JavaScript auf dieser Seite", "JavaScript on this site")).symbol(R.drawable.ic_code).apply {
                        isCheckable = true
                        isChecked = session.scriptsAllowed(url)
                    }
                    add(0, 27, 0, L("Popups auf dieser Seite", "Popups on this site")).symbol(R.drawable.ic_tabs).apply {
                        isCheckable = true
                        isChecked = session.popupsAllowed(url)
                    }
                    add(0, 5, 0, L("Werbeblocker auf dieser Seite", "Ad blocker on this site")).symbol(R.drawable.ic_shield).apply {
                        isCheckable = true
                        isChecked = session.filteringAllowed(url)
                    }
                    if (session.editablePermissionOrigin() != null)
                        add(0, 70, 0, L("Website-Berechtigungen …", "Site permissions …")).symbol(R.drawable.ic_shield)
                    add(0, 9, 0, L("Desktop-Webseite", "Desktop site")).symbol(R.drawable.ic_desktop).apply {
                        isCheckable = true
                        isChecked = session.desktopAllowed(url)
                    }
                    if (session.supportsHiding && session.scriptsAllowed(url))
                        add(0, 21, 0, L("Element ausblenden", "Hide element")).symbol(R.drawable.ic_private)
                    val hidden = session.hidden(url).size
                    if (hidden > 0)
                        add(0, 22, 0, L("Ausgeblendete Elemente zurücksetzen ($hidden)", "Restore hidden elements ($hidden)"))
                            .symbol(R.drawable.ic_eye)
                    add(0, 18, 0, L("Beim Schließen vergessen", "Forget when closed")).symbol(R.drawable.ic_clear).apply {
                        isCheckable = true
                        isChecked = session.forgetsWhenClosed(url)
                    }
                    add(0, 17, 0, L("Seite vergessen …", "Forget this site …")).symbol(R.drawable.ic_clear, getColor(R.color.danger))
                    add(0, 23, 0, L("Seite sperren …", "Block this site …")).symbol(R.drawable.ic_close, getColor(R.color.danger))
                }
            }
            menu.add(0, 12, 0, L("Lesezeichen", "Bookmarks")).symbol(R.drawable.ic_star)
            if (session.canViewHistory) {
                menu.add(0, 85, 0, L("Chronik", "History")).symbol(R.drawable.ic_history)
            }
            menu.add(0, 33, 0, L("Downloads", "Downloads")).symbol(R.drawable.ic_download)
            menu.add(0, 86, 0, L("Tab-Freigaben …", "Tab shares …")).symbol(R.drawable.ic_tabs)
            if (session.supportsPrivate) menu.add(0, 19, 0, L("Neuer privater Tab", "New private tab")).symbol(R.drawable.ic_private)
            menu.add(0, 32, 0, L("Einstellungen", "Settings")).symbol(R.drawable.ic_settings)
            setOnMenuItemClickListener {
                when (it.itemId) {
                    1 -> session.toggleScripts()
                    2 -> {
                        session.pipEnabled = !session.pipEnabled
                        updatePipParams()
                    }
                    3 -> {
                        blocker.refresh(force = true)
                        notice(L("Filterlisten werden aktualisiert …", "Updating filter lists …"))
                    }
                    5 -> session.toggleFiltering()
                    27 -> session.togglePopups()
                    6 -> session.darkPages = !session.darkPages
                    7 -> session.current.address?.let { page -> shareUrl(page.toString(), session.current.title) }
                    8 -> openFindBar()
                    9 -> session.toggleDesktop()
                    10 -> showLicenses()
                    11 -> session.current.address?.let { page ->
                        val added = session.library.toggleBookmark(page, session.current.title)
                        notice(if (added) L("Lesezeichen hinzugefügt", "Bookmark added") else L("Lesezeichen entfernt", "Bookmark removed"))
                    }
                    12 -> showLibraryDialog(0)
                    85 -> if (session.canViewHistory) showLibraryDialog(1)
                    86 -> tabShares.show()
                    32 -> showSettingsDialog()
                    82 -> session.current.address?.let { page ->
                        val cleaned = BrowserPolicy.cleanUrl(page).toString()
                        if (BrowserSession.copyLocalLink(this@MainActivity, cleaned)) {
                            notice(L("Bereinigter Link kopiert", "Clean link copied"))
                        }
                    }
                    83 -> {
                        val base = MediaDownloads.safeFileName(session.current.title.ifBlank { session.current.host ?: "Seite" })
                        val fileName = if (base.endsWith(".pdf", ignoreCase = true)) base else "$base.pdf"
                        val create = Intent(Intent.ACTION_CREATE_DOCUMENT)
                            .addCategory(Intent.CATEGORY_OPENABLE)
                            .setType("application/pdf")
                            .putExtra(Intent.EXTRA_TITLE, fileName)
                        pickDocument(create, PICK_PDF_EXPORT)
                    }
                    84 -> {
                        session.current.keepsAwake = !session.current.keepsAwake
                        notice(if (session.current.keepsAwake) L("Tab bleibt wach", "Tab stays awake")
                            else L("Tab darf schlafen", "Tab can sleep"))
                    }
                    13 -> session.changeZoom(10)
                    14 -> session.changeZoom(-10)
                    15 -> session.changeZoom(0)
                    16 -> chooseSearchEngine()
                    17 -> session.current.address?.let(::confirmForget)
                    18 -> session.toggleForgetWhenClosed()
                    19 -> {
                        clearNotice()
                        closeFindBar()
                        session.newPrivateTab()
                        address.post { focusAddress() }
                    }
                    20 -> showReader()
                    21 -> {
                        closeFindBar()
                        session.pickElement()
                        notice(L("Tippe auf das Element, das verschwinden soll", "Tap the element to hide"), lasting = true)
                    }
                    22 -> session.restoreHidden()
                    23 -> session.current.address?.let(::confirmBlock)
                    24 -> showSiteLists()
                    25 -> openDevTools()
                    26 -> showSync()
                    77 -> showSharedTabs()
                    78 -> passwordVault.show()
                    80 -> showPasskeys()
                    81 -> {
                        session.showsStartPageShortcuts = !session.showsStartPageShortcuts
                        if (emptyPage.visibility == View.VISIBLE) fillStartPage()
                    }
                    79 -> passwordTarget?.let(passwordVault::requestFill)
                    28 -> printPage()
                    29 -> shortcutPage?.let(::addToHomeScreen)
                    in 40 until 40 + videoSpeeds.size -> session.videoAction("speed", videoSpeeds[it.itemId - 40])
                    37 -> session.videoAction("seek", -10.0)
                    38 -> session.videoAction("seek", 10.0)
                    39 -> session.videoAction("seek", 85.0)
                    in 50 until 50 + videoBoosts.size -> session.videoAction("boost", videoBoosts[it.itemId - 50] / 100.0)
                    46 -> session.toggleMute()
                    47 -> session.rejectCookies = !session.rejectCookies
                    48 -> session.httpsOnly = !session.httpsOnly
                    70 -> session.editablePermissionOrigin()?.let { showSitePermissions(it) }
                    75 -> showPermissionOrigins()
                    76 -> showBrowserProfiles()
                    73 -> chooseDefaultBrowser()
                    33 -> openDownloads()
                    74 -> requestShowKeyboardShortcuts()
                    34 -> pickDocument(Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                        .setType("*/*")
                        .putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("text/html", "application/json", "application/octet-stream")),
                        PICK_BOOKMARKS_IMPORT)
                    35 -> pickDocument(Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                        .setType("text/html").putExtra(Intent.EXTRA_TITLE, "bookmarks.html"), PICK_BOOKMARKS_EXPORT)
                    4 -> {
                        val share = Intent(Intent.ACTION_SEND).setType("text/plain")
                            .putExtra(Intent.EXTRA_TEXT, session.log)
                        startActivity(Intent.createChooser(share, L("PouBrowser-Protokoll", "PouBrowser log")))
                    }
                    else -> return@setOnMenuItemClickListener false
                }
                true
            }
            show()
        }
    }

    private fun showSettingsDialog() {
        if (wiping || switchingProfile || isDestroyed) return
        val app = application as PouBrowserApp
        SettingsDialog(
            activity = this,
            session = session,
            library = session.library,
            profiles = app.profiles,
            filterLists = blocker,
            isDefaultBrowser = { isDefaultBrowser() },
            onOpenDefaultBrowserSettings = { chooseDefaultBrowser() },
            onOpenProfiles = { showBrowserProfiles() },
            onOpenSearchEngine = { chooseSearchEngine() },
            onOpenSync = { showSync() },
            onOpenTabShares = { tabShares.show() },
            onOpenSiteExceptions = { showSiteLists() },
            onOpenPasswords = { passwordVault.show() },
            onOpenPasskeys = { showPasskeys() },
            onOpenDownloads = { openDownloads() },
            onOpenStartPageShortcuts = { showStartPageShortcutsDialog() },
            onShareLog = {
                if (session.log.isNotEmpty()) {
                    val share = Intent(Intent.ACTION_SEND).setType("text/plain")
                        .putExtra(Intent.EXTRA_TEXT, session.log)
                    startActivity(Intent.createChooser(share, L("PouBrowser-Protokoll", "PouBrowser log")))
                }
            },
            onShowLicenses = { showLicenses() },
            onClearAllData = { confirmWipe() },
            onStateChanged = { renderChrome() },
        ).show()
    }

    private fun showSiteProtection() {
        if (wiping || switchingProfile || isDestroyed) return
        SiteProtectionDialog(
            activity = this,
            session = session,
            onOpenPermissions = {
                session.editablePermissionOrigin()?.let(::showSitePermissions) ?: showPermissionOrigins()
            },
            onOpenSiteExceptions = ::showSiteLists,
            onForgetSite = { host ->
                BrowserPolicy.webUrl("https://$host")?.let(::confirmForget) ?: run {
                    clearNotice()
                    closeFindBar()
                    iconCache.removeSite(host)
                    session.forget(host)
                }
            },
            onBlockSite = { host ->
                BrowserPolicy.webUrl("https://$host")?.let(::confirmBlock) ?: blockSite(host)
            },
            onStateChanged = { renderChrome() },
        ).show()
    }

    private fun showLibraryDialog(initialTab: Int) {
        if (wiping || switchingProfile || isDestroyed) return
        val tabIndex = if (initialTab == 1 && !session.canViewHistory) 0 else initialTab
        LibraryDialog(
            activity = this,
            session = session,
            library = session.library,
            iconCache = iconCache,
            onOpenUrl = { url -> openAddress(url) },
            onImportBookmarksHtml = {
                pickDocument(
                    Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                        .setType("*/*")
                        .putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("text/html", "application/octet-stream")),
                    PICK_BOOKMARKS_IMPORT,
                )
            },
            onImportChromiumBookmarks = {
                pickDocument(
                    Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                        .setType("*/*")
                        .putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("application/json", "application/octet-stream")),
                    PICK_BOOKMARKS_IMPORT,
                )
            },
            onImportChromiumHistory = { pickHistory(session) },
            onExportBookmarksHtml = {
                pickDocument(
                    Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                        .setType("text/html")
                        .putExtra(Intent.EXTRA_TITLE, "bookmarks.html"),
                    PICK_BOOKMARKS_EXPORT,
                )
            },
        ).show(initialTab = tabIndex)
    }

    private fun showPasskeys() {
        val message = when (BrowserPasskeys.status(session.activeView)) {
            BrowserPasskeys.BROWSER_MODE -> L(
                "Der WebView-Browsermodus ist aktiv. Ob eine Anmeldung möglich ist, hängt von der Website und deinem Passkey-Anbieter ab. Passkeys gehören zum Anbieter und können dort auch nach dem Schließen privater Tabs gespeichert bleiben.",
                "WebView browser mode is active. Sign-in depends on the website and your passkey provider. The provider can keep passkeys after private tabs close.",
            )
            BrowserPasskeys.WEBVIEW_UNSUPPORTED -> L(
                "Die installierte Android System WebView unterstützt diese Funktion nicht.",
                "The installed Android System WebView does not support this feature.",
            )
            BrowserPasskeys.ORIGIN_PERMISSION_MISSING -> L(
                "Diese Installation hat keine Android-Berechtigung für Passkeys auf Websites.",
                "This installation lacks the Android permission for website passkeys.",
            )
            BrowserPasskeys.WEBVIEW_DECLINED -> L(
                "Die WebView konnte den Browsermodus für Passkeys nicht aktivieren.",
                "WebView could not enable browser mode for passkeys.",
            )
        }
        AlertDialog.Builder(this).setTitle(L("Passkeys", "Passkeys"))
            .setMessage(message).setPositiveButton("OK", null).show()
    }

    private fun showBrowserProfiles() {
        val app = application as PouBrowserApp
        val title = L("Browserprofile", "Browser Profiles")
        val profiles = app.profiles.all
        AlertDialog.Builder(this).setTitle(title).setNegativeButton(L("Fertig", "Done"), null).apply {
            if (!app.supportsProfiles) {
                setMessage(L("Browserprofile benötigen ein neueres Android System WebView.",
                    "Browser profiles need a newer Android System WebView."))
                if (app.profiles.selected != BrowserProfile.Default) {
                    setPositiveButton(L("Standardprofil verwenden", "Use Default Profile")) { _, _ -> switchProfile(BrowserProfile.Default) }
                }
            } else {
                setSingleChoiceItems(profiles.map { it.title }.toTypedArray(), profiles.indexOf(session.profile)) { dialog, index ->
                    dialog.dismiss()
                    switchProfile(profiles[index])
                }
                setPositiveButton(L("Neues Profil …", "New Profile …")) { _, _ -> createBrowserProfile() }
            }
        }.show()
    }

    private fun createBrowserProfile() {
        val profiles = (application as PouBrowserApp).profiles
        val input = EditText(this).apply {
            hint = L("Profilname", "Profile Name")
            setSingleLine()
        }
        val dialog = AlertDialog.Builder(this).setTitle(L("Neues Profil", "New Profile"))
            .setView(FrameLayout(this).apply {
                setPadding(dp(20), dp(6), dp(20), 0)
                addView(input)
            })
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .setPositiveButton(L("Erstellen", "Create"), null).show()
        dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
            val name = BrowserProfiles.availableName(input.text.toString(), profiles.all)
            if (name == null) {
                input.error = L("Gib einen freien Profilnamen ein.", "Enter an available profile name.")
                return@setOnClickListener
            }
            val profile = BrowserProfile(java.util.UUID.randomUUID(), name)
            if (!prepareProfile(profile) || !profiles.add(profile)) {
                input.error = L("Profil konnte nicht eingerichtet werden.", "Could not set up the profile.")
                return@setOnClickListener
            }
            dialog.dismiss()
            switchProfile(profile)
        }
    }

    private fun prepareProfile(profile: BrowserProfile): Boolean {
        val name = profile.webViewName ?: return true
        val app = application as PouBrowserApp
        return app.supportsProfiles && runCatching { app.webProfile(name) }.isSuccess
    }

    private fun switchProfile(profile: BrowserProfile) {
        val profiles = (application as PouBrowserApp).profiles
        if (switchingProfile || wiping || (session.profile == profile && profiles.selected == profile)) return
        fun switch() {
            passwordVault.invalidate()
            if (!prepareProfile(profile) || !profiles.select(profile)) {
                notice(L("Profil konnte nicht geöffnet werden.", "Could not open the profile."))
                return
            }
            session.save()
            recentlyClosedDialog?.dismiss()
            clearSuggestions()
            switchingProfile = true
            recreate()
        }
        if (session.tabs.any { it.isPrivate }) {
            AlertDialog.Builder(this)
                .setMessage(L("Beim Profilwechsel werden die privaten Tabs geschlossen.", "Switching profiles closes the private tabs."))
                .setNegativeButton(L("Abbrechen", "Cancel"), null)
                .setPositiveButton(L("Profil wechseln", "Switch Profile")) { _, _ -> switch() }
                .show()
        } else switch()
    }

    private fun showPermissionOrigins() {
        val origins = session.permissionOrigins()
        AlertDialog.Builder(this).setTitle(L("Website-Berechtigungen", "Site permissions"))
            .setPositiveButton(L("Fertig", "Done"), null)
            .apply {
                if (origins.isEmpty()) setMessage(L("Für Kamera, Mikrofon und Standort sind keine Regeln gespeichert.",
                    "There are no saved rules for camera, microphone, or location."))
                else setItems(origins.map { it.removeSuffix("/") }.toTypedArray()) { _, index ->
                    showSitePermissions(origins[index], ::showPermissionOrigins)
                }
            }.show()
    }

    private fun showSitePermissions(origin: String, onClose: () -> Unit = {}) {
        fun SitePermission.title() = when (this) {
            SitePermission.LOCATION -> L("Standort", "Location")
            SitePermission.CAMERA -> L("Kamera", "Camera")
            SitePermission.MICROPHONE -> L("Mikrofon", "Microphone")
        }
        fun PermissionChoice.title() = when (this) {
            PermissionChoice.ASK -> L("Nachfragen", "Ask")
            PermissionChoice.ALLOW -> L("Zulassen", "Allow")
            PermissionChoice.BLOCK -> L("Blockieren", "Block")
        }
        val rows = SitePermission.entries.map { "${it.title()} · ${session.permissionChoice(origin, it).title()}" }
        val title = origin.removeSuffix("/")
        AlertDialog.Builder(this).setTitle(title)
            .setPositiveButton(L("Fertig", "Done")) { _, _ -> onClose() }
            .setOnCancelListener { onClose() }
            .setItems(rows.toTypedArray()) { _, index ->
                val permission = SitePermission.entries[index]
                val choices = PermissionChoice.entries
                val selected = choices.indexOf(session.permissionChoice(origin, permission))
                AlertDialog.Builder(this).setTitle("${permission.title()} · $title")
                    .setSingleChoiceItems(choices.map { it.title() }.toTypedArray(), selected) { dialog, choice ->
                        session.setPermissionChoice(origin, permission, choices[choice])
                        dialog.dismiss()
                    }
                    .setNegativeButton(L("Abbrechen", "Cancel"), null)
                    .setOnDismissListener { if (!isFinishing && !isDestroyed) showSitePermissions(origin, onClose) }
                    .show()
            }.show()
    }

    private var sitePermissionDialog: AlertDialog? = null
    private var sitePermissionIsCurrent: (() -> Boolean)? = null
    private var browserStarted = false
    private var permissionAnswer: ((Boolean) -> Unit)? = null
    private var permissionsAsked = emptyArray<String>()

    override fun sitePermissionInvalidated() {
        if (sitePermissionIsCurrent?.invoke() == false) sitePermissionDialog?.dismiss()
    }

    /** Location counts when either the precise or the approximate one is granted. */
    private fun granted(permissions: Array<String>): Boolean {
        val (location, other) = permissions.partition { it.endsWith("_LOCATION") }
        fun has(permission: String) = checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
        return other.all(::has) && (location.isEmpty() || location.any(::has))
    }

    override fun askSitePermission(origin: String, what: String, permissions: Array<String>, needsConsent: Boolean,
                                   isCurrent: () -> Boolean, done: (Boolean) -> Unit) {
        fun active() = browserStarted && !isFinishing && !isDestroyed && !wiping && !switchingProfile && !showingTabs &&
            !openingTabs && !isInPictureInPictureMode && isCurrent()
        if (!active() || sitePermissionDialog != null || permissionAnswer != null) return done(false)

        fun authorize() {
            if (!active()) return done(false)
            if (granted(permissions)) return done(true)
            permissionAnswer = { done(it && active()) }
            permissionsAsked = permissions
            requestPermissions(permissions, SITE_PERMISSION)
        }
        if (!needsConsent) return authorize()

        var accepted = false
        val address = origin.removeSuffix("/")
        val dialog = AlertDialog.Builder(this)
            .setMessage(L("$address möchte $what verwenden.", "$address wants to use $what."))
            .setPositiveButton(L("Einmal zulassen", "Allow once")) { _, _ ->
                accepted = true
                authorize()
            }
            .setNegativeButton(L("Ablehnen", "Deny"), null)
            .setOnDismissListener {
                sitePermissionDialog = null
                sitePermissionIsCurrent = null
                if (!accepted) done(false)
            }.create()
        sitePermissionDialog = dialog
        sitePermissionIsCurrent = ::active
        dialog.show()
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != SITE_PERMISSION) return
        val answer = permissionAnswer
        val allowed = grantResults.isNotEmpty() && granted(permissionsAsked)
        permissionAnswer = null
        permissionsAsked = emptyArray()
        answer?.invoke(allowed)
    }

    /** Print or "Save as PDF" through Android's print dialog, as in Chrome. */
    private fun printPage() {
        val name = session.current.title.ifBlank { session.current.host ?: "PouBrowser" }
        runCatching { getSystemService(PrintManager::class.java).print(name, session.activeView.createPrintDocumentAdapter(name), null) }
            .onFailure { notice(L("Drucken ist auf diesem Gerät nicht möglich", "Printing is not available on this device")) }
    }

    private fun openDownloads() {
        downloadsDialog?.dismiss()
        val source = session
        downloadsDialog = DownloadsDialog(this, source.downloads, source.current.isPrivate) { item ->
            session === source && !wiping && !switchingProfile && !isDestroyed && source.resumeDownload(item)
        }.also { dialog ->
            dialog.show(onPickFolder = {
                val pick = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                        Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
                )
                pickDocument(pick, PICK_DOWNLOAD_FOLDER)
            })
        }
    }

    private fun showDownloadResult(item: MediaDownloads.Item) {
        updateDownloadProgressButton()
        if (item.isPrivate != session.current.isPrivate || wiping || isDestroyed) return
        val text = when (item.state) {
            DownloadState.COMPLETE -> L("Download gespeichert: ${item.name}", "Download saved: ${item.name}")
            DownloadState.CANCELLED -> L("Download abgebrochen", "Download cancelled")
            DownloadState.PAUSED -> L("Download pausiert", "Download paused")
            DownloadState.FAILED -> if (item.audioUnavailable)
                L("Der Ton dieses Videos lässt sich nicht als m4a speichern", "This video's sound can't be saved as m4a")
            else L("Download fehlgeschlagen", "Download failed")
            else -> return
        }
        noticeAction(text, L("Downloads", "Downloads"), lasting = false, run = ::openDownloads)
    }

    private data class HomeShortcutPage(val owner: BrowserSession, val tab: BrowserSession.Tab, val document: Any, val address: HttpUrl)

    private fun currentHomeShortcutPage(): HomeShortcutPage? {
        val tab = session.current
        if (wiping || switchingProfile || isFinishing || isDestroyed || tab.isPrivate || tab.opener != null ||
            tab.failed || !tab.connectionCommitted || tab.progress < 100) return null
        val document = tab.permissionDocument ?: return null
        val address = tab.address ?: return null
        val visible = tab.webView?.url?.let(BrowserPolicy::webUrl)
        val origin = WebsiteOrigin.from(address) ?: return null
        if (address != visible || origin != WebsiteOrigin.from(tab.committed)) return null
        return HomeShortcutPage(session, tab, document, address)
    }

    /** A launcher shortcut that opens the selected page in PouBrowser, with the site's icon or its letter. */
    private fun addToHomeScreen(page: HomeShortcutPage) {
        if (page != currentHomeShortcutPage()) return
        if (!runCatching { ShortcutManagerCompat.isRequestPinShortcutSupported(this) }.getOrDefault(false)) {
            notice(L("Der Startbildschirm nimmt keine Verknüpfungen an", "The Home screen does not accept shortcuts"))
            return
        }
        val url = page.address
        val host = url.host.removePrefix("www.")
        val size = dp(48)
        val picture = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val canvas = android.graphics.Canvas(picture)
        val paint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)
        val icon = session.iconFile(host).takeIf { it.exists() }?.let { android.graphics.BitmapFactory.decodeFile(it.path) }
        paint.color = if (icon != null) Color.WHITE else tileColour(host)
        canvas.drawCircle(size / 2f, size / 2f, size / 2f, paint)
        if (icon != null) {
            val inset = size / 5
            canvas.drawBitmap(icon, null, Rect(inset, inset, size - inset, size - inset), paint)
        } else {
            paint.color = Color.WHITE
            paint.textSize = size * 0.45f
            paint.textAlign = android.graphics.Paint.Align.CENTER
            paint.typeface = android.graphics.Typeface.DEFAULT_BOLD
            canvas.drawText(host.take(1).uppercase(), size / 2f, size / 2f - (paint.descent() + paint.ascent()) / 2, paint)
        }
        val requested = runCatching {
            val title = page.tab.title
            val shortcut = ShortcutInfoCompat.Builder(this, url.toString())
                .setShortLabel(BrowserPolicy.homeShortcutLabel(title, host, 24))
                .setLongLabel(BrowserPolicy.homeShortcutLabel(title, host, 64))
                .setIcon(IconCompat.createWithBitmap(picture))
                .setIntent(Intent(Intent.ACTION_VIEW, Uri.parse(url.toString()), this, MainActivity::class.java))
                .build()
            ShortcutManagerCompat.requestPinShortcut(this, shortcut, null)
        }.getOrDefault(false)
        if (!requested) notice(L("Die Verknüpfung konnte nicht angefragt werden", "Could not request the Home screen shortcut"))
    }

    private fun pickDocument(intent: Intent, request: Int): Boolean {
        return runCatching { startActivityForResult(intent, request) }
            .onFailure { notice(L("Keine Dateiauswahl auf diesem Gerät", "No file picker on this device")) }.isSuccess
    }

    private fun canChangeHistory(source: BrowserSession): Boolean =
        session === source && !wiping && !switchingProfile && !isFinishing && !isDestroyed &&
            !source.current.isPrivate && source.current.opener == null

    private fun pickHistory(source: BrowserSession) {
        if (!canChangeHistory(source)) return
        if (historyPick != null || historyReader != null) {
            notice(L("Der Verlaufsimport läuft bereits.", "A history import is already in progress."))
            return
        }
        AlertDialog.Builder(this).setTitle(L("Verlauf importieren", "Import history"))
            .setMessage(L(
                "Beende Brave oder Chrome auf dem Computer und wähle eine Kopie der Datei „History“ des gewünschten Profils. PouBrowser liest Dateien bis 64 MiB ein und behält höchstens die 1.000 neuesten Seiten im Verlauf.",
                "Quit Brave or Chrome on the computer and choose a copy of the History file for the profile you want. PouBrowser accepts files up to 64 MiB and keeps up to the 1,000 most recent pages in history.",
            ))
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .setPositiveButton(L("History-Datei wählen …", "Choose History file …")) { _, _ ->
                if (!canChangeHistory(source)) return@setPositiveButton
                historyPick = HistoryPick(source, source.library.historyDeletionGeneration)
                val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*")
                if (!pickDocument(intent, PICK_HISTORY_IMPORT)) historyPick = null
            }.show()
    }

    private fun importHistory(file: Uri, pick: HistoryPick) {
        val source = pick.session
        val library = source.library
        if (!canChangeHistory(source) || pick.deletionGeneration != library.historyDeletionGeneration || historyReader != null) return
        val existing = library.history.mapNotNull { BrowserPolicy.webUrl(it.url)?.let(::pageKey) }.toSet()
        val allowsAddress = source.historyImportFilter()
        val cancellation = CancellationSignal()
        historyReader = cancellation
        var timedOut = false
        val timeout = Runnable {
            timedOut = true
            thread(name = "PouBrowser history cancel") { cancellation.cancel() }
        }
        main.postDelayed(timeout, 30_000)
        notice(L("Verlauf wird eingelesen …", "Reading browsing history …"))
        thread(name = "PouBrowser history import") {
            val result = runCatching {
                if (file.scheme != "content") throw IOException("History file is not a document")
                val descriptor = contentResolver.openAssetFileDescriptor(file, "r", cancellation)
                    ?: throw IOException("Cannot open history file")
                descriptor.use { asset ->
                    asset.createInputStream().use { input ->
                        ChromiumHistory.read(input, cacheDir, cancellation) { url ->
                            pageKey(url) !in existing && allowsAddress(url)
                        }
                    }
                }
            }
            main.post {
                main.removeCallbacks(timeout)
                historyReader = null
                if (!canChangeHistory(source) || pick.deletionGeneration != library.historyDeletionGeneration) return@post
                if (timedOut) {
                    notice(L("Die History-Datei konnte nicht rechtzeitig gelesen werden.", "Reading the History file timed out."))
                    return@post
                }
                val entries = result.getOrNull()
                if (entries == null || cancellation.isCanceled) {
                    notice(L("Die History-Datei ließ sich nicht lesen. Wähle eine Datei aus einem beendeten Browser.",
                        "Could not read the History file. Choose a file from a browser that has been closed."))
                    return@post
                }
                val count = library.importHistory(entries.filter { page ->
                    BrowserPolicy.webUrl(page.url)?.let(source::allowsRetainingAddress) == true
                })
                notice(when (count) {
                    null -> L("Der Verlauf konnte nicht gespeichert werden.", "The history could not be saved.")
                    0 -> L("Keine neuen Seiten im Verlauf.", "No new pages in history.")
                    else -> L("$count Seiten zum Verlauf hinzugefügt.", "Added $count pages to history.")
                })
                if (count != null && count > 0) pageChanged()
            }
        }
    }

    private fun importBookmarks(file: Uri) {
        val collection = runCatching {
            val input = contentResolver.openInputStream(file) ?: error("Cannot open bookmarks")
            val text = input.bufferedReader(Charsets.UTF_8).use { reader ->
                val data = StringBuilder()
                val buffer = CharArray(8192)
                while (true) {
                    val count = reader.read(buffer)
                    if (count < 0) break
                    check(count > 0 && data.length + count <= 16 * 1024 * 1024) { "Bookmark file is too large" }
                    data.append(buffer, 0, count)
                }
                data.toString()
            }
            if (text.trimStart().startsWith('{')) BookmarkFile.parseChromium(text) else BookmarkFile.readHtml(text)
        }.getOrNull()
        if (collection == null) {
            notice(L("Die Datei ließ sich nicht lesen", "The file could not be read"))
            return
        }
        val library = session.library
        val before = library.bookmarkCollection.folders.size
        val added = library.addBookmarks(collection.pages, collection.folders) ?: run {
            notice(L("Die Lesezeichen konnten nicht gespeichert werden", "The bookmarks could not be saved"))
            return
        }
        val folders = library.bookmarkCollection.folders.size - before
        notice(L("$added Lesezeichen und $folders Ordner importiert", "Imported $added bookmarks and $folders folders"))
        pageChanged()
    }

    private fun exportBookmarks(file: Uri) {
        val collection = session.library.bookmarkCollection
        val saved = runCatching {
            contentResolver.openOutputStream(file, "wt")!!.use { it.write(BookmarkFile.write(collection.pages, collection.folders).toByteArray()) }
        }.isSuccess
        notice(if (saved) L("${collection.pages.size} Lesezeichen und ${collection.folders.size} Ordner exportiert",
            "Exported ${collection.pages.size} bookmarks and ${collection.folders.size} folders")
            else L("Die Datei ließ sich nicht schreiben", "The file could not be written"))
    }

    /** Settings › Sync: the folder, "Sync now", another folder, stop. */
    private fun showSync() {
        val folder = sync.folder
        val message = buildString {
            if (folder != null) append(L("Ordner: ", "Folder: ") + (sync.folderName() ?: "?") + "\n")
            if (sync.status.isNotEmpty()) append(sync.status + "\n")
            if (isNotEmpty()) append("\n")
            append(L("Wähle auf jedem Gerät denselben Cloud-Ordner, z. B. in Google Drive oder Dropbox. Abgeglichen werden Lesezeichen, " +
                "gesperrte Seiten und Ausnahmen. Zugangsdaten aus PouBrowser-Sync importierst du unter Einstellungen → Passwörter.",
                "Pick the same cloud folder on every device, e.g. in Google Drive or Dropbox. Bookmarks, blocked sites and " +
                "exceptions are synced. Import credentials from PouBrowser Sync in Settings → Passwords."))
        }
        val builder = AlertDialog.Builder(this).setTitle(L("Synchronisierung", "Sync")).setMessage(message)
        if (folder == null) builder
            .setPositiveButton(L("Sync-Ordner wählen …", "Choose sync folder …")) { _, _ -> pickSyncFolder() }
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
        else builder
            .setPositiveButton(L("Jetzt abgleichen", "Sync now")) { _, _ -> sync.run { if (!isDestroyed) showSync() } }
            .setNeutralButton(L("Anderen Ordner wählen", "Choose another folder")) { _, _ -> pickSyncFolder() }
            .setNegativeButton(L("Synchronisierung beenden", "Stop syncing")) { _, _ -> sync.stop() }
        builder.show()
    }

    private fun pickSyncFolder() {
        val pick = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
            Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
        runCatching { startActivityForResult(pick, PICK_SYNC_FOLDER) }
            .onFailure { notice(L("Keine Ordnerauswahl auf diesem Gerät", "No folder picker on this device")) }
    }

    private fun showSharedTabs() {
        val source = sync
        val folder = source.folder ?: return
        if (!session.canShareTabs) return
        fun current() = !switchingProfile && !isFinishing && !isDestroyed &&
            sync === source && source.folder == folder && session.canShareTabs
        fun write(remove: Boolean) {
            if (!current()) return
            source.writeSharedTabs(remove) { saved ->
                if (current()) notice(when {
                    !saved -> L("Freigabe konnte nicht geändert werden", "Could not change your shared tabs")
                    remove -> L("Eigene Freigabe entfernt", "Your shared tabs were removed")
                    else -> L("Tabs geteilt", "Tabs shared")
                })
            }
        }
        AlertDialog.Builder(this).setTitle(L("Tabs von anderen Geräten", "Tabs from other devices"))
            .setMessage(L(
                "Geteilte Adressen und Pfade sind für alle mit Zugriff auf den Sync-Ordner lesbar. Abfragen und Sprungmarken werden entfernt. Entferne deine Freigabe vor einem Ordnerwechsel, wenn sie dort nicht mehr sichtbar sein soll.",
                "Shared addresses and paths are readable by anyone with access to the sync folder. Query strings and fragments are removed. Remove your shared tabs before changing folders if they should disappear from the old folder."))
            .setPositiveButton(L("Geräte anzeigen", "Show devices")) { _, _ ->
                if (current()) source.readSharedTabs { result ->
                    if (current()) result.onSuccess { shares -> showSharedTabDevices(shares, ::current) }.onFailure {
                        notice(L("Geteilte Tabs konnten nicht gelesen werden", "Could not read shared tabs"))
                    }
                }
            }
            .setNeutralButton(L("Tabs teilen", "Share tabs")) { _, _ -> write(false) }
            .setNegativeButton(L("Eigene Freigabe entfernen", "Remove my shared tabs")) { _, _ -> write(true) }
            .show()
    }

    private fun showSharedTabDevices(loaded: List<Sync.TabShare>, current: () -> Boolean) {
        val shares = loaded.mapNotNull { share ->
            val urls = share.urls.filter(session::allowsRetainingAddress)
            if (urls.isEmpty()) null else share.copy(urls = urls)
        }
        if (shares.isEmpty()) {
            notice(L("Keine geteilten Tabs gefunden", "No shared tabs found"))
            return
        }
        fun title(share: Sync.TabShare) = L("Gerät", "Device") + " " + share.id.toString().take(8)
        AlertDialog.Builder(this).setTitle(L("Tabs von anderen Geräten", "Tabs from other devices"))
            .setItems(shares.map(::title).toTypedArray()) { _, index ->
                if (current()) {
                    val share = shares[index]
                    AlertDialog.Builder(this).setTitle(title(share))
                        .setItems(share.urls.map { it.toString() }.toTypedArray()) { _, item ->
                            if (current()) session.openSharedTab(share.urls[item])
                        }
                        .setNegativeButton(L("Zurück", "Back")) { _, _ -> if (current()) showSharedTabDevices(loaded, current) }
                        .show()
                }
            }
            .setNegativeButton(L("Fertig", "Done"), null)
            .show()
    }

    private fun isDefaultBrowser(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            val webLink = Intent(Intent.ACTION_VIEW, Uri.parse("https://example.com")).addCategory(Intent.CATEGORY_BROWSABLE)
            return webLink.resolveActivity(packageManager)?.packageName == packageName
        }
        val roles = getSystemService(RoleManager::class.java) ?: return false
        return roles.isRoleAvailable(RoleManager.ROLE_BROWSER) && roles.isRoleHeld(RoleManager.ROLE_BROWSER)
    }

    private fun chooseDefaultBrowser() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val roles = getSystemService(RoleManager::class.java)
            if (roles != null && roles.isRoleAvailable(RoleManager.ROLE_BROWSER)) {
                if (roles.isRoleHeld(RoleManager.ROLE_BROWSER)) return
                val requested = runCatching {
                    startActivityForResult(roles.createRequestRoleIntent(RoleManager.ROLE_BROWSER), CHOOSE_DEFAULT_BROWSER)
                }.isSuccess
                if (requested) return
            }
        }
        runCatching { startActivity(Intent(Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS)) }
            .onFailure { notice(L("Standard-Apps lassen sich auf diesem Gerät nicht öffnen", "Could not open default apps on this device")) }
    }

    @Deprecated("Activity results without AndroidX")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (passwordVault.handleResult(requestCode, resultCode, data)) return
        if (requestCode == CHOOSE_DEFAULT_BROWSER) {
            if (resultCode == RESULT_OK && isDefaultBrowser()) {
                notice(L("PouBrowser ist jetzt dein Standardbrowser", "PouBrowser is now your default browser"))
            }
            return
        }
        if (requestCode == PICK_FILES) {
            val clips = data?.clipData
            val files = if (resultCode != RESULT_OK) null else if (clips != null) Array(clips.itemCount) { clips.getItemAt(it).uri }
                else WebChromeClient.FileChooserParams.parseResult(resultCode, data)
            filePick?.onReceiveValue(files)
            filePick = null
            return
        }
        val tree = data?.data
        if (requestCode == PICK_HISTORY_IMPORT) {
            val pick = historyPick
            historyPick = null
            if (resultCode == RESULT_OK) {
                if (tree != null && pick != null) importHistory(tree, pick)
                else if (canChangeHistory(session)) notice(L("Wähle die History-Datei im aktuellen Profil erneut.",
                    "Choose the History file again in the current profile."))
            }
            return
        }
        if (requestCode == PICK_BOOKMARKS_IMPORT && resultCode == RESULT_OK && tree != null) importBookmarks(tree)
        if (requestCode == PICK_BOOKMARKS_EXPORT && resultCode == RESULT_OK && tree != null) exportBookmarks(tree)
        if (requestCode == PICK_SYNC_FOLDER && resultCode == RESULT_OK && tree != null) sync.choose(tree) { if (!isDestroyed) showSync() }
        if (requestCode == PICK_DOWNLOAD_FOLDER && resultCode == RESULT_OK && tree != null) {
            val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            runCatching { contentResolver.takePersistableUriPermission(tree, flags) }
            session.downloads.chooseFolder(tree)
            notice(L("Download-Ordner gespeichert", "Download folder saved"))
        }
        if (requestCode == PICK_TAB_SHARE_IMPORT && resultCode == RESULT_OK && tree != null) tabShares.handleImportUri(tree)
        if (requestCode == PICK_TAB_SHARE_EXPORT && resultCode == RESULT_OK && tree != null) tabShares.handleExportUri(tree)
        if (requestCode == PICK_PDF_EXPORT && resultCode == RESULT_OK && tree != null) {
            val title = session.current.title.ifBlank { session.current.host ?: "PouBrowser" }
            PagePdfExporter.export(this, session.activeView, title, tree) { ok ->
                if (isDestroyed) return@export
                Toast.makeText(
                    this,
                    if (ok) L("Als PDF gespeichert", "Saved as PDF")
                    else L("PDF konnte nicht gespeichert werden", "Could not save PDF"),
                    Toast.LENGTH_SHORT,
                ).show()
            }
        }
    }

    private fun chooseSearchEngine() {
        val source = session
        SearchSettingsDialogs(this, source.searchSettings, source.current.isPrivate) {
            session === source && !wiping && !switchingProfile && !isFinishing && !isDestroyed
        }.choose()
    }

    private fun confirmForget(url: HttpUrl) {
        val site = BrowserPolicy.site(url)
        AlertDialog.Builder(this)
            .setMessage(L("Alle Daten von $site löschen und ihre Tabs schließen?", "Delete all data of $site and close its tabs?"))
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .setPositiveButton(L("Vergessen", "Forget")) { _, _ ->
                clearNotice()
                closeFindBar()
                iconCache.removeSite(site)
                session.forget(site)
            }
            .show()
            .getButton(AlertDialog.BUTTON_POSITIVE)
            .setTextColor(getColor(R.color.danger))
    }

    private fun confirmBlock(url: HttpUrl) {
        val site = BrowserPolicy.site(url)
        AlertDialog.Builder(this)
            .setMessage(L("$site sperren? Seiten, Popups, Weiterleitungen und eingebettete Inhalte von dort laden dann nicht mehr.",
                "Block $site? Its pages, popups, redirects and embedded content will no longer load."))
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .setPositiveButton(L("Sperren", "Block")) { _, _ -> blockSite(site) }
            .show()
            .getButton(AlertDialog.BUTTON_POSITIVE)
            .setTextColor(getColor(R.color.danger))
    }

    private fun blockSite(site: String) {
        clearNotice()
        closeFindBar()
        session.blockSite(site)
    }

    /** Site exceptions and blocked sites; the trailing icon or a long press removes an entry. */
    private fun showSiteLists() {
        val content = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(0, dp(4), 0, dp(8))
        }
        val dialog = AlertDialog.Builder(this)
            .setTitle(L("Ausnahmen und Sperrliste", "Exceptions and block list"))
            .setView(ScrollView(this).apply { addView(content) })
            .setPositiveButton(L("Fertig", "Done"), null)
            .setNeutralButton(L("Seite sperren …", "Block a site …")) { _, _ ->
                addSite(L("Seite sperren", "Block a site"), L("Sperren", "Block"), ::blockSite)
            }
            .create()
        fun fill() {
            content.removeAllViews()
            fun section(title: String, sites: List<String>, showBadges: Boolean = true, remove: (String) -> Unit) {
                content.addView(label(title, 15f, R.color.muted, bold = true).apply {
                    setPadding(dp(24), dp(12), dp(24), dp(4))
                })
                if (sites.isEmpty()) content.addView(label(L("Keine", "None"), 15f, R.color.muted).apply {
                    setPadding(dp(24), dp(6), dp(24), dp(6))
                })
                for (site in sites) {
                    val drop = {
                        remove(site)
                        notice(L("Entfernt", "Removed"))
                        fill()
                    }
                    content.addView(LinearLayout(this).apply {
                        gravity = Gravity.CENTER_VERTICAL
                        setPadding(dp(24), dp(4), dp(12), dp(4))
                        minimumHeight = dp(56)
                        if (showBadges) {
                            addView(siteBadge(site, 36), LinearLayout.LayoutParams(dp(36), dp(36)).apply { marginEnd = dp(14) })
                        }
                        addView(label(site, 16f).apply {
                            maxLines = 1
                            ellipsize = TextUtils.TruncateAt.END
                        }, LinearLayout.LayoutParams(0, -2, 1f))
                        addView(icon(R.drawable.ic_close, L("$site entfernen", "Remove $site")) { drop() }, barItem)
                        setOnLongClickListener {
                            drop()
                            true
                        }
                    })
                }
            }
            section(L("Seiten ohne JavaScript", "Sites without JavaScript"), session.scriptlessList, showBadges = false) { site ->
                session.setScripts(site, allowed = true)
            }
            content.addView(actionLabel(L("Seite ohne JavaScript hinzufügen", "Add a site without JavaScript")) {
                dialog.dismiss()
                addSite(L("JavaScript für Domain ausschalten", "Turn off JavaScript for a domain"), L("Hinzufügen", "Add")) { site ->
                    session.setScripts(site, allowed = false)
                }
            }, LinearLayout.LayoutParams(-1, -2).apply { setMargins(dp(20), dp(4), dp(20), dp(8)) })
            section(L("Popups erlaubt auf", "Popups allowed on"), session.popupList) { site -> session.setPopups(site, allowed = false) }
            section(L("Werbeblocker aus auf", "Ad blocker off on"), session.unfilteredList, remove = session::allowFiltering)
            section(L("Gesperrte Seiten", "Blocked sites"), session.blockedList, remove = session::unblockSite)
        }
        fill()
        dialog.show()
    }

    private fun addSite(title: String, actionTitle: String, add: (String) -> Unit) {
        val field = EditText(this).apply {
            hint = "example.com"
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            imeOptions = EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
            setSingleLine(true)
        }
        val dialog = AlertDialog.Builder(this)
            .setTitle(title)
            .setView(FrameLayout(this).apply {
                setPadding(dp(20), dp(8), dp(20), 0)
                addView(field)
            })
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .setPositiveButton(actionTitle, null)
            .create()
        dialog.setOnDismissListener { if (!isFinishing && !isDestroyed) showSiteLists() }
        dialog.window?.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_VISIBLE)
        dialog.show()
        dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
            val site = BrowserPolicy.siteOf(field.text.toString())
            if (site == null) {
                field.error = L("Ungültige Webadresse", "Not a web address")
            } else {
                add(site)
                dialog.dismiss()
            }
        }
        field.requestFocus()
    }

    /** Mozilla Readability (Apache-2.0, the iOS app's copy) runs on a copy of the page, so the page itself stays as it is. */
    private val readerScript by lazy {
        "(() => {\nconst module = {};\n" + assets.open("readability.js").bufferedReader().use { it.readText() } +
            "\nconst article = new Readability(document.cloneNode(true)).parse();" +
            "\nreturn article && JSON.stringify({ title: article.title, byline: article.byline, content: article.content," +
            " lang: article.lang || document.documentElement.lang || '' });\n})()"
    }

    private fun showReader() {
        val tab = session.current
        val page = tab.address ?: return
        session.activeView.evaluateJavascript(readerScript) { result ->
            if (isDestroyed || session.current !== tab || tab.address != page) return@evaluateJavascript
            // The script's value comes back as JSON: a string holding the article's JSON, or null.
            val article = runCatching { JSONObject(JSONTokener(result).nextValue() as String) }.getOrNull()
            if (article == null) notice(L("Kein Artikeltext gefunden", "No article text found"))
            else openReader(page, article, tab)
        }
    }

    private fun openReader(page: HttpUrl, article: JSONObject, tab: BrowserSession.Tab) {
        fun text(key: String) = if (article.isNull(key)) "" else TextUtils.htmlEncode(article.optString(key).trim())
        fun hex(color: Int) = String.format("#%06X", getColor(color) and 0xFFFFFF)
        val dialog = Dialog(this, R.style.Theme_PouBrowser)
        val reader = WebView(this)
        session.bindWebProfile(reader, tab)
        reader.settings.apply {
            allowFileAccess = false
            allowContentAccess = false
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
        }
        // The reader runs no scripts: a new look reloads the page and keeps the reading position.
        var keepScroll = 0
        reader.webViewClient = object : WebViewClient() {
            override fun onPageFinished(view: WebView, url: String) {
                if (keepScroll > 0) view.postVisualStateCallback(0, object : WebView.VisualStateCallback() {
                    override fun onComplete(requestId: Long) {
                        view.scrollTo(0, keepScroll)
                        keepScroll = 0
                    }
                })
            }

            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                val url = BrowserPolicy.webUrl(request.url.toString()) ?: return true
                if (BrowserPolicy.sameTarget(page, url, form = false)) return false   // footnotes and anchors
                dialog.dismiss()
                clearNotice()
                session.open(url)
                return true
            }

            // Shares the pages' process; without this answer its end would take the app down.
            override fun onRenderProcessGone(view: WebView, detail: android.webkit.RenderProcessGoneDetail): Boolean {
                dialog.dismiss()
                return true
            }
        }
        val byline = text("byline").takeIf { it.isNotEmpty() }?.let { "<p class=\"byline\">$it</p>" }.orEmpty()
        val looks = session.profile.preferences(this, "reader")
        // Text size, colours and font, as in Safari's and Chrome's reader; kept for the next article.
        fun look(): String {
            val (background, ink, muted, link) = when (looks.getString("theme", "default")) {
                "sepia" -> listOf("#F4ECD8", "#5B4636", "#8A7560", "#8B4513")
                "dark" -> listOf("#1E1E1E", "#DDDDDD", "#9A9A9A", "#8AB4F8")
                "black" -> listOf("#000000", "#C8C8C8", "#8A8A8A", "#8AB4F8")
                else -> listOf(hex(R.color.surface), hex(R.color.ink), hex(R.color.muted), hex(R.color.accent))
            }
            val font = if (looks.getBoolean("serif", false)) "Georgia, 'Noto Serif', serif" else "system-ui, sans-serif"
            return "body { background: $background; color: $ink; font-family: $font; font-size: ${18 * looks.getInt("size", 100) / 100}px; }" +
                " .byline { color: $muted; } a { color: $link; }"
        }
        fun html() = """<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
            <style>
            body { margin: 0 auto; padding: 20px 20px 48px; max-width: 40em; line-height: 1.6; overflow-wrap: break-word; }
            h1 { font-size: 1.6em; line-height: 1.25; margin: 0 0 .4em; }
            .byline { font-size: .85em; margin-top: 0; }
            img, video, svg, iframe, figure { max-width: 100%; height: auto; }
            table { display: block; max-width: 100%; overflow-x: auto; }
            pre { white-space: pre-wrap; }
            </style><style id="pou-look">${look()}</style></head><body><h1>${text("title")}</h1>$byline${article.optString("content")}</body></html>"""
        reader.loadDataWithBaseURL(page.toString(), html(), "text/html", "utf-8", null)
        fun restyle() {
            keepScroll = reader.scrollY
            reader.loadDataWithBaseURL(page.toString(), html(), "text/html", "utf-8", null)
        }

        // Read aloud with the phone's own voice, in the article's language when the phone has it.
        var speech: TextToSpeech? = null
        lateinit var speak: ImageButton
        fun showSpeaking(on: Boolean) {
            speak.setImageResource(if (on) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play)
            speak.contentDescription = if (on) L("Vorlesen beenden", "Stop reading") else L("Vorlesen", "Read aloud")
        }
        fun stopSpeaking() {
            speech?.stop()
            speech?.shutdown()
            speech = null
            showSpeaking(false)
        }
        fun startSpeaking() {
            run {
                val body = article.optString("title") + ".\n" +
                    android.text.Html.fromHtml(article.optString("content"), android.text.Html.FROM_HTML_MODE_COMPACT).toString().replace('\uFFFC', ' ')
                if (body.isBlank()) return@run
                showSpeaking(true)
                lateinit var voice: TextToSpeech
                voice = TextToSpeech(this) { status ->
                    if (speech !== voice) return@TextToSpeech
                    if (status != TextToSpeech.SUCCESS) return@TextToSpeech stopSpeaking()
                    val wanted = article.optString("lang").takeIf { it.isNotBlank() }?.let(java.util.Locale::forLanguageTag)
                    voice.language = wanted?.takeIf { voice.isLanguageAvailable(it) >= TextToSpeech.LANG_AVAILABLE } ?: java.util.Locale.getDefault()
                    voice.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                        override fun onStart(id: String) = Unit
                        override fun onDone(id: String) { if (id == "last") main.post { if (speech === voice) stopSpeaking() } }
                        @Deprecated("Deprecated in Java") override fun onError(id: String) { main.post { if (speech === voice) stopSpeaking() } }
                    })
                    val pieces = BrowserPolicy.speechPieces(body, TextToSpeech.getMaxSpeechInputLength() - 1)
                    pieces.forEachIndexed { index, piece ->
                        voice.speak(piece, TextToSpeech.QUEUE_ADD, null, if (index == pieces.lastIndex) "last" else "p$index")
                    }
                }
                speech = voice
            }
        }
        speak = icon(android.R.drawable.ic_media_play, L("Vorlesen", "Read aloud")) { if (speech == null) startSpeaking() else stopSpeaking() }
        fun showLooks() {
            fun choice(title: String, action: () -> Unit) = actionLabel(title) {
                action()
                restyle()
            }
            val rows = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(dp(20), dp(8), dp(20), 0)
                fun row(vararg buttons: View) = addView(LinearLayout(this@MainActivity).apply {
                    for (button in buttons) addView(button, LinearLayout.LayoutParams(0, -2, 1f).apply { marginEnd = dp(6) })
                }, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(8) })
                fun size(step: Int) = looks.edit().putInt("size", (looks.getInt("size", 100) + step).coerceIn(70, 200)).apply()
                row(choice(L("Schrift −", "Text −")) { size(-10) }, choice(L("Schrift +", "Text +")) { size(10) })
                fun theme(name: String) = looks.edit().putString("theme", name).apply()
                row(choice(L("Standard", "Default")) { theme("default") }, choice("Sepia") { theme("sepia") })
                row(choice(L("Dunkel", "Dark")) { theme("dark") }, choice(L("Schwarz", "Black")) { theme("black") })
                row(choice(L("Serifen an/aus", "Serif on/off")) { looks.edit().putBoolean("serif", !looks.getBoolean("serif", false)).apply() })
            }
            AlertDialog.Builder(this).setTitle(L("Darstellung", "Appearance")).setView(rows)
                .setPositiveButton(L("Fertig", "Done"), null).show()
        }
        val content = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(getColor(R.color.panel))
            addView(LinearLayout(this@MainActivity).apply {
                gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(16), 0, dp(8), 0)
                addView(label(L("Lesemodus", "Reader mode"), 17f, bold = true), LinearLayout.LayoutParams(0, -2, 1f))
                addView(speak, barItem)
                addView(label("Aa", 17f, R.color.accent, bold = true).center().apply {
                    contentDescription = L("Darstellung", "Appearance")
                    background = pressable(Color.TRANSPARENT, 16)
                    setOnClickListener { showLooks() }
                }, barItem)
                addView(icon(R.drawable.ic_close, L("Lesemodus schließen", "Close reader mode")) { dialog.dismiss() }, barItem)
            }, LinearLayout.LayoutParams(-1, dp(56)))
            addView(reader, LinearLayout.LayoutParams(-1, 0, 1f))
        }
        ViewCompat.setOnApplyWindowInsetsListener(content) { view, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            view.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }
        dialog.setContentView(content)
        dialog.window?.setLayout(-1, -1)
        dialog.setOnDismissListener {
            stopSpeaking()
            (reader.parent as? ViewGroup)?.removeView(reader)
            reader.destroy()
        }
        dialog.show()
    }

    private fun confirmWipe() {
        if (wiping) return
        AlertDialog.Builder(this)
            .setTitle(L("Browserdaten löschen?", "Clear browsing data?"))
            .setMessage(if (session.supportsFullWipe)
                L("Cookies, Cache, Websitedaten, Verlauf und Tabs des aktuellen Profils werden gelöscht.",
                    "Cookies, cache, site data, history and tabs in the current profile will be deleted.")
                else L("Cookies, Verlauf und Tabs des aktuellen Profils werden gelöscht. Für die vollständige Bereinigung ist ein WebView-Update nötig.",
                    "Cookies, history and tabs in the current profile will be deleted. Full clean-up requires a WebView update."))
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .setPositiveButton(L("Alles löschen", "Clear everything")) { _, _ ->
                clearNotice()
                closeFindBar()
                passwordVault.invalidate()
                iconCache.clearAll()
                wiping = true
                browser.isEnabled = false
                browser.visibility = View.GONE
                session.wipe { result ->
                    if (isDestroyed) return@wipe
                    wiping = false
                    browser.isEnabled = true
                    syncLayers()
                    pageChanged()
                    when (result) {
                        BrowserSession.WipeResult.COMPLETE -> notice(L("Browserdaten gelöscht", "Browsing data cleared"))
                        BrowserSession.WipeResult.PARTIAL -> notice(L("Cookies, Verlauf und Tabs gelöscht.", "Cookies, history and tabs cleared."))
                        BrowserSession.WipeResult.SAVE_FAILED -> notice(L("Verlauf und Tabs konnten nicht vollständig gelöscht werden. Bitte erneut versuchen.",
                            "History and tabs could not be fully removed. Please try again."))
                    }
                }
            }
            .show()
            .getButton(AlertDialog.BUTTON_POSITIVE)
            .setTextColor(getColor(R.color.danger))
    }

    override fun showFullscreen(view: View, callback: WebChromeClient.CustomViewCallback) {
        if (inFullscreen || wiping) {
            callback.onCustomViewHidden()
            return
        }
        endEditing()
        closeFindBar()
        openingTabs = false
        showingTabs = false
        fullscreenCallback = callback
        (view.parent as? ViewGroup)?.removeView(view)
        videoHost.addView(view, 0, fillFrame)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        syncLayers()
        updatePipParams()
    }

    override fun hideFullscreen() {
        val callback = fullscreenCallback ?: return
        fullscreenCallback = null
        videoHost.removeViewAt(0)
        callback.onCustomViewHidden()
        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        enteringPip = false
        syncLayers()
        updatePipParams()
    }

    private fun syncLayers() {
        val floating = isInPictureInPictureMode || enteringPip
        videoHost.visibility = if (inFullscreen) View.VISIBLE else View.GONE
        browser.visibility = if (!showingTabs && !inFullscreen && !floating && !wiping) View.VISIBLE else View.GONE
        overview.visibility = if (showingTabs && !floating) View.VISIBLE else View.GONE
        if (!showingTabs) overview.closeKeyboard()
        pipButton.visibility = if (supportsPip && session.pipEnabled && !floating) View.VISIBLE else View.GONE
        exitFullscreenButton.visibility = if (!floating) View.VISIBLE else View.GONE
        val controller = WindowCompat.getInsetsController(window, root)
        val bars = WindowInsetsCompat.Type.systemBars()
        if (inFullscreen) {
            controller.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            controller.hide(bars)
        } else controller.show(bars)
        ViewCompat.requestApplyInsets(root)
    }

    private fun pipParams(): PictureInPictureParams {
        val builder = PictureInPictureParams.Builder().setAspectRatio(Rational(16, 9))
        val source = Rect()
        if (inFullscreen && videoHost.getGlobalVisibleRect(source)) {
            val height = minOf(source.height(), source.width() * 9 / 16)
            val width = height * 16 / 9
            if (width > 0 && height > 0) {
                val left = source.centerX() - width / 2
                val top = source.centerY() - height / 2
                builder.setSourceRectHint(Rect(left, top, left + width, top + height))
            }
        }
        if (Build.VERSION.SDK_INT >= 31) builder.setAutoEnterEnabled(inFullscreen && session.pipEnabled)
        return builder.build()
    }

    private fun updatePipParams() {
        if (supportsPip && !isInPictureInPictureMode && !enteringPip) setPictureInPictureParams(pipParams())
    }

    private fun enterPip() {
        if (!supportsPip || !session.pipEnabled || !inFullscreen || isInPictureInPictureMode) return
        val params = pipParams()
        enteringPip = true
        syncLayers()
        val entered = runCatching { enterPictureInPictureMode(params) }.getOrDefault(false)
        if (!entered) {
            enteringPip = false
            syncLayers()
        }
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (Build.VERSION.SDK_INT < 31) enterPip()
    }

    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        enteringPip = false
        syncLayers()
    }

    override fun onPictureInPictureUiStateChanged(pipState: PictureInPictureUiState) {
        super.onPictureInPictureUiStateChanged(pipState)
        if (Build.VERSION.SDK_INT >= 35 && pipState.isTransitioningToPip) {
            enteringPip = true
            syncLayers()
        }
    }

    // Android 13 and later dispatch through the OnBackInvokedCallback registered in onCreate.
    @SuppressLint("GestureBackNavigation")
    @Deprecated("Android 12 and earlier")
    override fun onBackPressed() = handleBack()

    override fun onProvideKeyboardShortcuts(groups: MutableList<KeyboardShortcutGroup>?, menu: Menu?, deviceId: Int) {
        super.onProvideKeyboardShortcuts(groups, menu, deviceId)
        if (!::session.isInitialized) return
        val keys = BrowserShortcuts.bindings
            .filter { it.action != BrowserAction.PRIVATE_TAB || session.supportsPrivate }
            .map { KeyboardShortcutInfo(it.title, it.key, it.modifiers) }
        val characters = BrowserShortcuts.zoomCharacters.map { (key, action) ->
            KeyboardShortcutInfo(L(action.german, action.english), key, KeyEvent.META_CTRL_ON)
        }
        groups?.add(KeyboardShortcutGroup("PouBrowser", keys + characters))
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus) heldShortcuts.clear()
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean =
        handleBrowserKey(event) || super.dispatchKeyEvent(event)

    override fun dispatchKeyShortcutEvent(event: KeyEvent): Boolean =
        handleBrowserKey(event) || super.dispatchKeyShortcutEvent(event)

    private fun handleBrowserKey(event: KeyEvent): Boolean {
        if (!event.isFromSource(InputDevice.SOURCE_KEYBOARD)) return false
        val pressed = event.deviceId to event.keyCode
        if (event.action == KeyEvent.ACTION_UP) return heldShortcuts.remove(pressed)
        if (event.action != KeyEvent.ACTION_DOWN || event.isCanceled) return false
        if (pressed in heldShortcuts) return true
        if (event.repeatCount != 0 || !::address.isInitialized || wiping || enteringPip || isInPictureInPictureMode || !hasWindowFocus()) return false
        val character = if (event.isCtrlPressed && !event.isAltPressed)
            event.getUnicodeChar(event.metaState and KeyEvent.META_CTRL_MASK.inv()) else 0
        val shortcut = BrowserShortcuts.find(event.keyCode, event.metaState, character) ?: return false
        if (shortcut.action == BrowserAction.BACK || shortcut.action == BrowserAction.FORWARD) {
            // WebView reports true here when an HTML input or contenteditable node has focus.
            if (currentFocus?.onCheckIsTextEditor() == true) return false
        }
        if (!performBrowserShortcut(shortcut)) return false
        if (hasWindowFocus()) heldShortcuts.add(pressed)
        return true
    }

    private fun performBrowserShortcut(shortcut: BrowserShortcut): Boolean {
        val action = shortcut.action
        if (action == BrowserAction.DISMISS) {
            if (dismissBrowserLayer(stopPickerFirst = true)) return true
            if (session.current.progress >= 100) return false
            session.activeView.stopLoading()
            return true
        }
        if (inFullscreen || (showingTabs || openingTabs) && !action.worksInTabOverview) return false
        val tab = session.current
        when (action) {
            BrowserAction.ADDRESS -> {
                closeOverview()
                closeFindBar()
                focusAddress(showKeyboard = false)
            }
            BrowserAction.NEW_TAB, BrowserAction.PRIVATE_TAB -> {
                if (action == BrowserAction.PRIVATE_TAB && !session.supportsPrivate) return false
                prepareKeyboardTabChange()
                if (action == BrowserAction.PRIVATE_TAB) session.newPrivateTab() else session.newTab()
                focusAddress(showKeyboard = false)
            }
            BrowserAction.CLOSE_TAB -> {
                prepareKeyboardTabChange()
                session.close(tab)
            }
            BrowserAction.REOPEN_TAB -> if (session.hasClosedTabs) {
                prepareKeyboardTabChange()
                session.reopenClosedTab()
            }
            BrowserAction.NEXT_TAB, BrowserAction.PREVIOUS_TAB, BrowserAction.NUMBERED_TAB -> {
                val tabs = session.tabs
                val target = shortcut.tabIndex(tabs.indexOf(tab), tabs.size)?.let(tabs::get)
                if (target != null) {
                    prepareKeyboardTabChange()
                    if (target !== tab) session.select(target)
                }
            }
            BrowserAction.TAB_OVERVIEW -> {
                if (showingTabs) overview.focusSearch()
                else {
                    focusTabSearch = true
                    openOverview()
                }
            }
            BrowserAction.BACK -> session.goHistory(-1)
            BrowserAction.FORWARD -> session.goHistory(1)
            BrowserAction.RELOAD -> session.reload()
            BrowserAction.FIND, BrowserAction.FIND_NEXT, BrowserAction.FIND_PREVIOUS -> {
                closeOverview()
                if (action == BrowserAction.FIND || findBar.visibility != View.VISIBLE || findInput.text.isEmpty()) openFindBar(showKeyboard = false)
                else session.activeView.findNext(action == BrowserAction.FIND_NEXT)
            }
            BrowserAction.BOOKMARK -> tab.address?.let { url ->
                if (!session.library.isBookmarked(url)) {
                    session.library.toggleBookmark(url, tab.title)
                    notice(L("Lesezeichen hinzugefügt", "Bookmark added"))
                }
            }
            BrowserAction.BOOKMARKS, BrowserAction.HISTORY -> {
                if (action == BrowserAction.HISTORY && !session.canViewHistory) return false
                closeOverview()
                showLibraryDialog(if (action == BrowserAction.HISTORY) 1 else 0)
            }
            BrowserAction.DOWNLOADS -> openDownloads()
            BrowserAction.PRINT -> if (tab.committed != null) printPage()
            BrowserAction.ZOOM_IN -> session.changeZoom(10)
            BrowserAction.ZOOM_OUT -> session.changeZoom(-10)
            BrowserAction.ZOOM_RESET -> session.changeZoom(0)
            BrowserAction.DEVELOPER_TOOLS -> {
                closeOverview()
                if (devTools.visibility == View.VISIBLE) closeDevTools() else openDevTools()
            }
            BrowserAction.CONSOLE, BrowserAction.INSPECT, BrowserAction.SOURCE -> {
                closeOverview()
                openDevTools()
                when (action) {
                    BrowserAction.CONSOLE -> devTools.showConsole()
                    BrowserAction.INSPECT -> devTools.inspect()
                    else -> devTools.showSource()
                }
            }
            BrowserAction.DISMISS -> return false
        }
        return true
    }

    private fun prepareKeyboardTabChange() {
        closeOverview()
        endEditing()
        closeFindBar()
        clearNotice()
    }

    private fun dismissBrowserLayer(stopPickerFirst: Boolean = false): Boolean {
        when {
            inFullscreen -> hideFullscreen()
            showingTabs || openingTabs -> closeOverview()
            findBar.visibility == View.VISIBLE -> closeFindBar()
            devTools.visibility == View.VISIBLE -> if (!stopPickerFirst || !devTools.stopPicking()) closeDevTools()
            address.hasFocus() -> endEditing()
            else -> return false
        }
        return true
    }

    private fun handleBack() {
        if (wiping || dismissBrowserLayer()) return
        if (session.goBack()) clearNotice()
        // Like Chrome: to the background, not closed. finish() would end private tabs and every back stack.
        else moveTaskToBack(true)
    }

    override fun onStart() {
        super.onStart()
        browserStarted = true
        session.downloads.onFinished = downloadFinished
        updateDownloadProgressButton()
        networkReconnect.start {
            if (isDestroyed || wiping || switchingProfile) return@start
            val tab = session.current
            if (tab.pageFailure?.retryOnReconnect == true) {
                session.clearPageFailure(tab)
                session.reload()
            }
        }
        sync.run()   // other devices may have written while the app was away
    }

    override fun onPostResume() {
        super.onPostResume()
        passwordVault.resumed()
    }

    override fun onPause() {
        passwordVault.paused()
        super.onPause()
    }

    override fun onStop() {
        browserStarted = false
        networkReconnect.stop()
        main.removeCallbacks(downloadProgressTick)
        sitePermissionDialog?.dismiss()
        if (session.downloads.onFinished === downloadFinished) session.downloads.onFinished = null
        if (!wiping) {
            session.flushPendingSave()
            session.save()
        }
        session.discardSpareWebView()
        super.onStop()
    }

    @Suppress("DEPRECATION")
    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (level >= android.content.ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW &&
            level != android.content.ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN && !wiping
        ) {
            session.trim()
            if (showingTabs) overview.refresh()
        }
    }

    /** The page's text selection menu gets Chrome's "Copy link to highlight". */
    override fun onActionModeStarted(mode: ActionMode) {
        super.onActionModeStarted(mode)
        val tab = session.current
        val view = tab.webView ?: return
        if (!view.hasFocus() || tab.address == null || mode.menu.findItem(HIGHLIGHT) != null) return
        mode.menu.add(0, HIGHLIGHT, 200, L("Link zur Textstelle kopieren", "Copy link to highlight")).setOnMenuItemClickListener {
            view.evaluateJavascript("String(getSelection())") { result ->
                mode.finish()
                val page = tab.address ?: return@evaluateJavascript
                val selected = runCatching { JSONTokener(result).nextValue() as String }.getOrDefault("")
                val link = BrowserPolicy.textFragment(page, selected)
                if (link == null) return@evaluateJavascript notice(L("Diese Markierung lässt sich nicht verlinken", "This selection can't be linked"))
                getSystemService(ClipboardManager::class.java)?.setPrimaryClip(ClipData.newPlainText("URL", link))
                notice(L("Link zur Textstelle kopiert", "Link to highlight copied"))
            }
            true
        }
    }

    override fun mediaChanged() {
        if (switchingProfile || isDestroyed) return
        val tab = session.mediaTab
        MediaService.player = tab?.let {
            object : MediaService.Player {
                override val title get() = if (it.isPrivate) L("Privater Tab", "Private tab") else it.label
                override val site get() = if (it.isPrivate) "" else it.host.orEmpty()
                override val playing get() = it.playing
                override fun toggle() = session.togglePlayback()
                override fun pause() = session.pausePlayback()
            }
        }
        MediaService.update(this)
    }

    override fun onDestroy() {
        passwordVault.close()
        historyPick = null
        historyReader?.let { reader -> thread(name = "PouBrowser history cancel") { reader.cancel() } }
        recentlyClosedDialog?.dismiss()
        siteConnectionDialog?.dismiss()
        sitePermissionDialog?.dismiss()
        val answer = permissionAnswer
        permissionAnswer = null
        answer?.invoke(false)
        downloadsDialog?.dismiss()
        downloadsDialog = null
        if (::tabShares.isInitialized) tabShares.dismiss()
        MediaService.player = null
        MediaService.update(this)
        main.removeCallbacksAndMessages(null)
        findingView?.setFindListener(null)
        findingView = null
        hideFullscreen()
        devTools.destroy()
        sync.close()
        session.destroy()
        super.onDestroy()
    }

    private companion object {
        val videoSpeeds = listOf(0.5, 1.0, 1.25, 1.5, 2.0, 3.0)
        val videoBoosts = listOf(100, 200, 300)
        const val HIGHLIGHT = 0x7071
        const val PICK_SYNC_FOLDER = 41
        const val PICK_FILES = 42
        const val PICK_BOOKMARKS_IMPORT = 43
        const val PICK_BOOKMARKS_EXPORT = 44
        const val SITE_PERMISSION = 45
        const val CHOOSE_DEFAULT_BROWSER = 46
        const val PICK_HISTORY_IMPORT = 47
        const val PICK_DOWNLOAD_FOLDER = 48
        const val PICK_TAB_SHARE_IMPORT = 49
        const val PICK_TAB_SHARE_EXPORT = 50
        const val PICK_PDF_EXPORT = 51
        const val HISTORY_PICK_PROFILE = "historyPickProfile"
    }
}
