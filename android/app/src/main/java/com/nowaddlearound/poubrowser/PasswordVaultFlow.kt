package com.nowaddlearound.poubrowser

import android.app.Activity
import android.app.AlertDialog
import android.app.KeyguardManager
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PersistableBundle
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.text.InputType
import android.view.View
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

internal class PasswordVaultFlow(
    private val host: Activity,
    profile: BrowserProfile,
    private val allowed: () -> Boolean,
    private val notice: (String) -> Unit,
) {
    private val vault = PasswordVault(host.applicationContext, profile)
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var dialog: AlertDialog? = null
    private var pending: Action? = null
    private var authenticating = false
    private var choosing: ImportSource? = null
    private var pickerEligible = false
    private var exportFile: ByteArray? = null
    private var work: AtomicBoolean? = null
    private var reader: CancellationSignal? = null
    private var foreground = false
    private var afterResume: (() -> Unit)? = null
    private fun canPresent() = foreground && allowed()

    private enum class ImportSource { CSV, APPLE_SYNC, TRANSFER }

    private sealed interface Action {
        data object Show : Action
        data class Import(val preview: PasswordCsv.Preview) : Action
        data class Save(val edit: VaultEdit) : Action
        data class Remove(val login: VaultLogin) : Action
        data class Fill(val target: PasswordFillTarget) : Action
        class Export(val passphrase: CharArray) : Action
    }

    fun show() {
        if (!canPresent()) return
        if (work != null || authenticating || choosing != null || exportFile != null) {
            notice(L("Der Passwortvorgang läuft bereits.", "A password operation is already in progress."))
            return
        }
        open(AlertDialog.Builder(host).setTitle(L("Passwörter", "Passwords"))
            .setItems(arrayOf(L("Gespeicherte Passwörter anzeigen", "Show saved passwords"),
                L("Passwort hinzufügen …", "Add password …"),
                L("Passwörter aus CSV importieren …", "Import passwords from CSV …"),
                L("Passwörter aus PouBrowser-Sync importieren …", "Import passwords from PouBrowser Sync …"),
                L("Passwörter aus verschlüsselter PouBrowser-Datei importieren …", "Import passwords from an encrypted PouBrowser file …"),
                L("Passwörter verschlüsselt exportieren …", "Export encrypted passwords …"))) { _, index ->
                when (index) {
                    0 -> authorize(Action.Show)
                    1 -> editLogin(null)
                    2 -> pick(ImportSource.CSV)
                    3 -> pick(ImportSource.APPLE_SYNC)
                    4 -> pick(ImportSource.TRANSFER)
                    5 -> promptExportPassword()
                }
            }
            .setNegativeButton(L("Schließen", "Close"), null))
    }

    fun requestFill(target: PasswordFillTarget) {
        if (!canPresent() || work != null || choosing != null || authenticating || exportFile != null) return
        if (!target.isCurrent()) return pageChanged()
        authorize(Action.Fill(target))
    }

    fun handleResult(request: Int, result: Int, data: Intent?): Boolean {
        when (request) {
            PICK_PASSWORDS -> {
                val source = choosing.takeIf { pickerEligible }
                choosing = null
                pickerEligible = false
                if (result == Activity.RESULT_OK && allowed()) {
                    val uri = data?.data
                    whenForeground {
                        if (source != null && uri?.scheme == "content") importFrom(uri, source)
                        else notice(L("Wähle die Datei im aktuellen Profil erneut.", "Choose the file again in the current profile."))
                    }
                }
            }
            CONFIRM_DEVICE -> {
                val action = pending
                authenticating = false
                pending = null
                if (result == Activity.RESULT_OK && allowed() && action != null) {
                    if (action is Action.Export) pendingExportAuthorization = action
                    whenForeground {
                        pendingExportAuthorization = null
                        perform(action)
                    }
                } else clearExportPassphrase(action)
            }
            CREATE_TRANSFER -> {
                val file = exportFile
                exportFile = null
                val uri = data?.data
                if (result == Activity.RESULT_OK && allowed()) {
                    whenForeground {
                        if (file != null && uri?.scheme == "content") writeTransfer(uri, file)
                        else notice(L("Der Export wurde unterbrochen. Starte ihn erneut.", "The export was interrupted. Start it again."))
                    }
                }
            }
            else -> return false
        }
        return true
    }

    private var pendingExportAuthorization: Action.Export? = null

    private fun clearExportPassphrase(action: Action?) {
        if (action is Action.Export) action.passphrase.fill('\u0000')
    }

    private fun promptExportPassword() {
        val password = secretField(L("Dateipasswort", "File password"))
        val confirmation = secretField(L("Dateipasswort wiederholen", "Repeat file password"))
        val fields = LinearLayout(host).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(host.dp(24), 0, host.dp(24), 0)
            addView(password)
            addView(confirmation)
        }
        val prompt = open(AlertDialog.Builder(host)
            .setTitle(L("Verschlüsselten Export erstellen", "Create encrypted export"))
            .setMessage(L("Wähle ein eigenes Dateipasswort mit mindestens 12 Zeichen. Du brauchst es beim Import.",
                "Choose a separate file password with at least 12 characters. You will need it to import."))
            .setView(fields)
            .setPositiveButton(L("Weiter", "Continue"), null)
            .setNegativeButton(L("Abbrechen", "Cancel"), null),
            onDismiss = { password.text.clear(); confirmation.text.clear() },
        ) ?: return
        prompt.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
            if (!canPresent()) return@setOnClickListener
            val text = password.text
            if (Character.codePointCount(text, 0, text.length) < PasswordTransfer.MIN_PASSWORD_LENGTH) {
                password.error = L("Mindestens 12 Zeichen eingeben.", "Enter at least 12 characters.")
                return@setOnClickListener
            }
            if (!android.text.TextUtils.equals(text, confirmation.text)) {
                confirmation.error = L("Die Passwörter stimmen nicht überein.", "The passwords do not match.")
                return@setOnClickListener
            }
            val passphrase = CharArray(text.length) { text[it] }
            prompt.dismiss()
            authorize(Action.Export(passphrase))
        }
    }

    private fun secretField(label: String) = editField(label, InputType.TYPE_TEXT_VARIATION_PASSWORD).apply {
        importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        if (Build.VERSION.SDK_INT >= 29) importantForContentCapture = View.IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
    }

    private fun chooseTransferDestination(file: ByteArray) {
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
            .setType("application/json").putExtra(Intent.EXTRA_TITLE, PasswordTransfer.FILE_NAME)
            .addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
        exportFile = file
        if (runCatching { host.startActivityForResult(intent, CREATE_TRANSFER) }.isFailure) {
            exportFile = null
            notice(L("Die Dateiauswahl konnte nicht geöffnet werden.", "Could not open the file picker."))
        }
    }

    private fun writeTransfer(uri: Uri, file: ByteArray) {
        if (!canPresent() || work != null) return
        val signal = CancellationSignal()
        reader = signal
        val timeout = Runnable { cancelSignal(signal) }
        main.postDelayed(timeout, 30_000)
        runWork(L("Die Transferdatei konnte nicht vollständig gespeichert werden. Im Zielordner kann eine unvollständige Datei liegen.",
            "Could not save the complete transfer file. An incomplete file may remain in the destination folder."),
            operation = { current ->
                try {
                    check(current())
                    val descriptor = requireNotNull(host.contentResolver.openAssetFileDescriptor(uri, "wt", signal))
                    descriptor.use { destination ->
                        destination.createOutputStream().use { output ->
                            signal.setOnCancelListener { runCatching { output.close() } }
                            try {
                                check(current())
                                output.write(file)
                                output.flush()
                                signal.throwIfCanceled()
                            } finally {
                                signal.setOnCancelListener(null)
                            }
                        }
                    }
                } finally {
                    main.removeCallbacks(timeout)
                }
            },
        ) { notice(L("Verschlüsselte Transferdatei gespeichert", "Encrypted transfer file saved")) }
    }

    private fun pick(source: ImportSource) {
        if (!canPresent()) return
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
            .setType("*/*").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        pickerEligible = runCatching { host.startActivityForResult(intent, PICK_PASSWORDS) }.isSuccess
        choosing = source.takeIf { pickerEligible }
        if (!pickerEligible) notice(L("Keine Dateiauswahl auf diesem Gerät", "No file picker on this device"))
    }

    private fun importFrom(uri: Uri, source: ImportSource) {
        when (source) {
            ImportSource.CSV -> read(uri, PasswordCsv.MAX_BYTES, L(
                "CSV konnte nicht gelesen werden. Wähle eine UTF-8-Datei mit url, username und password, bis 4 MiB und 3.000 Datensätze.",
                "Could not read the CSV. Choose a UTF-8 file with url, username and password, up to 4 MiB and 3,000 records.",
            ), PasswordCsv::decode) { showImportPreview(it, source) }
            ImportSource.APPLE_SYNC -> read(uri, SyncMerge.MAX_FILE_BYTES, L(
                "Die Sync-Datei konnte nicht gelesen werden. Wähle eine PouBrowser-Sync-Datei bis 16 MiB.",
                "Could not read the sync file. Choose a PouBrowser sync file up to 16 MiB.",
            ), EncryptedPasswordImport::readAppleSync) { envelope ->
                if (envelope == null) {
                    notice(L("Diese Sync-Datei enthält keine Passwörter mit genauer Website-Adresse.",
                        "This sync file contains no passwords with an exact website address."))
                } else promptFilePassword(envelope, source)
            }
            ImportSource.TRANSFER -> read(uri, PasswordTransfer.MAX_FILE_BYTES, L(
                "Die Transferdatei konnte nicht gelesen werden. Wähle eine verschlüsselte PouBrowser-Transferdatei bis 16 MiB.",
                "Could not read the transfer file. Choose an encrypted PouBrowser transfer file up to 16 MiB.",
            ), EncryptedPasswordImport::readTransfer) { promptFilePassword(it, source) }
        }
    }

    private fun <T> read(uri: Uri, limit: Int, failed: String, decode: (ByteArray) -> T, done: (T) -> Unit) {
        if (!canPresent() || work != null) return
        val signal = CancellationSignal()
        reader = signal
        val timeout = Runnable { cancelSignal(signal) }
        main.postDelayed(timeout, 30_000)
        runWork(failed, operation = { current ->
            try {
                val file = requireNotNull(host.contentResolver.openAssetFileDescriptor(uri, "r", signal))
                file.use { descriptor ->
                    descriptor.createInputStream().use { input ->
                        signal.setOnCancelListener { runCatching { input.close() } }
                        try {
                            val bytes = PasswordVault.readBounded(input, limit)
                            try {
                                check(current())
                                decode(bytes)
                            } finally { bytes.fill(0) }
                        } finally {
                            signal.setOnCancelListener(null)
                        }
                    }
                }
            } finally {
                main.removeCallbacks(timeout)
            }
        }, done = done)
    }

    private fun promptFilePassword(envelope: EncryptedPasswordImport.Envelope, source: ImportSource) {
        val sync = source == ImportSource.APPLE_SYNC
        val password = secretField(if (sync) L("Sync-Passwort", "Sync password") else L("Dateipasswort", "File password"))
        val prompt = open(AlertDialog.Builder(host)
            .setTitle(if (sync) L("PouBrowser-Sync-Datei entsperren", "Unlock PouBrowser Sync file")
                else L("PouBrowser-Transferdatei entsperren", "Unlock PouBrowser transfer file"))
            .setMessage(if (sync) L("Gib das Sync-Passwort ein, das auf dem Apple-Gerät eingestellt wurde.",
                "Enter the sync password set on your Apple device.")
                else L("Gib das beim Export gewählte Dateipasswort ein.", "Enter the file password chosen during export."))
            .setView(password)
            .setPositiveButton(L("Entsperren", "Unlock"), null)
            .setNegativeButton(L("Abbrechen", "Cancel"), null),
            onDismiss = { password.text.clear() },
        ) ?: return
        prompt.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
            if (!canPresent() || work != null) return@setOnClickListener
            val text = password.text
            if (text.isEmpty()) {
                password.error = L("Gib das Passwort ein.", "Enter the password.")
                return@setOnClickListener
            }
            val passphrase = CharArray(text.length) { text[it] }
            prompt.dismiss()
            runWork(L("Passwörter konnten nicht entschlüsselt oder gelesen werden. Prüfe das Passwort und die Datei.",
                "Could not decrypt or read the passwords. Check the password and the file."),
                operation = { current ->
                    try {
                        check(current())
                        envelope.unlock(passphrase)
                    } finally { passphrase.fill('\u0000') }
                },
            ) { showImportPreview(it, source) }
        }
    }

    private fun showImportPreview(preview: PasswordCsv.Preview, source: ImportSource) {
        if (preview.entries.isEmpty()) {
            notice(L("Die Datei enthält keine unterstützten Passwörter.", "The file contains no supported passwords."))
            return
        }
        val summary = L(
            "${preview.entries.size} lesbare Einträge. ${preview.duplicates} Duplikate und ${preview.skipped} ungültige Einträge werden übersprungen. Der Import legt nur neue Einträge an.",
            "${preview.entries.size} readable entries. ${preview.duplicates} duplicates and ${preview.skipped} invalid entries will be skipped. This adds new entries only.",
        )
        val message = if (source == ImportSource.CSV) summary + L(" Die CSV-Datei enthält Passwörter im Klartext.",
            " The CSV file contains passwords in plain text.") else summary
        open(AlertDialog.Builder(host).setTitle(L("Passwörter importieren?", "Import passwords?"))
            .setMessage(message)
            .setPositiveButton(L("Neue Einträge importieren", "Import new entries")) { _, _ -> authorize(Action.Import(preview)) }
            .setNegativeButton(L("Abbrechen", "Cancel"), null))
    }

    @Suppress("DEPRECATION")
    private fun authorize(action: Action) {
        if (!canPresent() || authenticating) return clearExportPassphrase(action)
        val keyguard = host.getSystemService(KeyguardManager::class.java)
        val intent = if (keyguard?.isDeviceSecure == true) {
            keyguard.createConfirmDeviceCredentialIntent(L("PouBrowser-Passwörter", "PouBrowser passwords"),
                L("Bestätige die Gerätesperre.", "Confirm your device credential."))
        } else null
        if (intent == null) {
            clearExportPassphrase(action)
            notice(L("Richte zuerst eine sichere Gerätesperre ein.", "Set up a secure device lock first."))
            return
        }
        pending = action
        authenticating = runCatching { host.startActivityForResult(intent, CONFIRM_DEVICE) }.isSuccess
        if (!authenticating) {
            pending = null
            clearExportPassphrase(action)
            notice(L("Die Gerätebestätigung konnte nicht geöffnet werden.", "Could not open device authentication."))
        }
    }

    private fun perform(action: Action) {
        val failed = L("Der Passworttresor konnte nicht geöffnet oder gespeichert werden.",
            "Could not open or save the password vault.")
        when (action) {
            Action.Show -> runWork(failed, operation = { vault.all() }, done = ::showLogins)
            is Action.Export -> {
                if (!canPresent() || work != null) return clearExportPassphrase(action)
                runWork(L("Der Export konnte nicht erstellt werden. Er unterstützt bis zu 3.000 Einträge und 8 MiB.",
                    "Could not create the export. It supports up to 3,000 entries and 8 MiB."),
                    operation = { current ->
                        try {
                            check(current())
                            val entries = vault.all()
                            check(current())
                            if (entries.isEmpty()) null else PasswordTransfer.export(entries, action.passphrase)
                        } finally {
                            clearExportPassphrase(action)
                        }
                    },
                ) { file ->
                    if (file == null) notice(L("Keine gespeicherten Passwörter.", "No saved passwords."))
                    else chooseTransferDestination(file)
                }
            }
            is Action.Import -> runWork(failed, operation = { current -> vault.importNew(action.preview.entries, current) }) { added ->
                val existing = action.preview.entries.size - added
                notice(L("$added Passwörter importiert · $existing bereits vorhanden",
                    "$added passwords imported · $existing already saved"))
            }
            is Action.Save -> runWork(failed, operation = { current -> vault.save(action.edit, current) }) { saved ->
                notice(if (saved) L("Passwort gespeichert", "Password saved") else L(
                    "Das Konto existiert bereits oder der Eintrag wurde inzwischen geändert. Öffne die Passwortliste erneut.",
                    "The account already exists or the entry has changed. Reopen the password list.",
                ))
            }
            is Action.Remove -> runWork(failed, operation = { current -> vault.remove(action.login, current) }, done = ::showLogins)
            is Action.Fill -> {
                val target = action.target
                if (!target.isCurrent()) {
                    pageChanged()
                    return
                }
                runWork(failed, operation = { vault.all().filter { it.origin == target.origin } }) { logins ->
                    chooseLogin(target, logins)
                }
            }
        }
    }

    private fun chooseLogin(target: PasswordFillTarget, logins: List<VaultLogin>) {
        if (!target.isCurrent()) return pageChanged()
        if (logins.isEmpty()) {
            notice(L("Kein Passwort für diese Website gespeichert.", "No password is saved for this website."))
            return
        }
        val ordered = logins.sortedBy(VaultLogin::user)
        open(AlertDialog.Builder(host).setTitle(target.origin)
            .setItems(ordered.map(::accountLabel).toTypedArray()) { _, index ->
                if (!canPresent()) return@setItems
                if (!target.isCurrent()) return@setItems pageChanged()
                target.fill(ordered[index]) { result ->
                    if (!canPresent()) return@fill
                    when (result) {
                        PasswordFillResult.FILLED -> notice(L("Passwort eingesetzt", "Password filled"))
                        PasswordFillResult.NO_FORM -> notice(L("Das Passwort konnte in keinem passenden Formular eingesetzt werden.",
                            "The password could not be entered in a matching form."))
                        PasswordFillResult.NOT_CONFIRMED -> notice(L("Das Einsetzen wurde von der Seite nicht bestätigt.",
                            "The page did not confirm the fill."))
                        PasswordFillResult.PAGE_CHANGED -> pageChanged()
                    }
                }
            }
            .setNegativeButton(L("Abbrechen", "Cancel"), null))
    }

    private fun pageChanged() {
        notice(L("Die Seite hat sich geändert. Wähle das Passwort erneut.", "The page changed. Choose the password again."))
    }

    private fun showLogins(logins: List<VaultLogin>) {
        val sorted = logins.sortedWith(compareBy(VaultLogin::origin, VaultLogin::user))
        val builder = AlertDialog.Builder(host).setTitle(L("Gespeicherte Passwörter", "Saved passwords"))
            .setNegativeButton(L("Fertig", "Done"), null)
        if (sorted.isEmpty()) builder.setMessage(L("Keine gespeicherten Passwörter.", "No saved passwords."))
        else builder.setItems(sorted.map { "${it.origin}\n${accountLabel(it)}" }.toTypedArray()) { _, index ->
            if (canPresent()) showLogin(sorted[index])
        }
        open(builder)
    }

    private fun showLogin(login: VaultLogin) {
        val account = "${login.origin}\n${accountLabel(login)}"
        val choices = arrayOf(L("Benutzername kopieren", "Copy username"), L("Passwort kopieren", "Copy password"),
            L("Bearbeiten …", "Edit …"),
            L("Löschen …", "Delete …"))
        open(AlertDialog.Builder(host).setTitle(account).setItems(choices) { _, choice ->
            if (!canPresent()) return@setItems
            when (choice) {
                0 -> copy(L("Benutzername", "Username"), login.user, L("Benutzername kopiert", "Username copied"))
                1 -> copy(L("Passwort", "Password"), login.password, L("Passwort kopiert", "Password copied"))
                2 -> editLogin(login)
                3 -> open(AlertDialog.Builder(host).setTitle(L("Gespeichertes Passwort löschen?", "Delete saved password?"))
                    .setMessage(account)
                    .setNegativeButton(L("Abbrechen", "Cancel"), null)
                    .setPositiveButton(L("Löschen", "Delete")) { _, _ ->
                        authorize(Action.Remove(login))
                    })
            }
        }.setNegativeButton(L("Schließen", "Close"), null))
    }

    private fun editLogin(original: VaultLogin?) {
        if (!canPresent()) return
        val website = if (original == null) editField(L("Website, z. B. https://example.org", "Website, e.g. https://example.org"),
            InputType.TYPE_TEXT_VARIATION_URI) else null
        val username = editField(L("Benutzername (optional)", "Username (optional)"), InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS)
        username.setText(original?.user.orEmpty())
        val password = editField(
            if (original == null) L("Passwort", "Password") else L("Neues Passwort (optional)", "New password (optional)"),
            InputType.TYPE_TEXT_VARIATION_PASSWORD,
        )
        val fields = LinearLayout(host).apply {
            orientation = LinearLayout.VERTICAL
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
            if (Build.VERSION.SDK_INT >= 29) importantForContentCapture = View.IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
            val inset = (24 * resources.displayMetrics.density).toInt()
            setPadding(inset, 0, inset, 0)
            website?.let { addView(it) }
            addView(username)
            addView(password)
        }
        val form = ScrollView(host).apply { addView(fields) }
        val editor = open(AlertDialog.Builder(host)
            .setTitle(if (original == null) L("Passwort hinzufügen", "Add password") else L("Eintrag bearbeiten", "Edit login"))
            .setMessage(original?.origin)
            .setView(form)
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .setPositiveButton(L("Speichern", "Save"), null),
            onDismiss = {
                password.text.clear()
                username.text.clear()
                website?.text?.clear()
            },
        ) ?: return
        editor.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
            if (!canPresent()) return@setOnClickListener
            val origin = original?.origin ?: VaultLogin.inputOrigin(website?.text?.toString().orEmpty())
            if (origin == null) {
                website?.error = L("Gib eine gültige HTTPS-Adresse ein.", "Enter a valid HTTPS address.")
                return@setOnClickListener
            }
            val user = username.text.toString()
            if (!VaultLogin.validField(user)) {
                username.error = L("Der Benutzername ist zu lang oder enthält ungültige Zeichen.",
                    "The username is too long or contains invalid characters.")
                return@setOnClickListener
            }
            val secret = password.text.toString().ifEmpty { original?.password.orEmpty() }
            if (secret.isEmpty() || !VaultLogin.validField(secret)) {
                password.error = L("Gib ein Passwort mit bis zu 4.096 Bytes ein.", "Enter a password up to 4,096 bytes.")
                return@setOnClickListener
            }
            editor.dismiss()
            authorize(Action.Save(VaultEdit(original, VaultLogin(origin, user, secret))))
        }
    }

    private fun editField(prompt: String, variation: Int) = EditText(host).apply {
        hint = prompt
        setSingleLine()
        inputType = InputType.TYPE_CLASS_TEXT or variation
        imeOptions = EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING or EditorInfo.IME_FLAG_NO_EXTRACT_UI
        isSaveEnabled = false
    }

    private fun accountLabel(login: VaultLogin) = login.userLabel().ifEmpty { L("(ohne Namen)", "(no username)") }

    private fun copy(label: String, text: String, copied: String) {
        val result = runCatching {
            val content = ClipData.newPlainText(label, text)
            content.description.extras = PersistableBundle().apply {
                putBoolean("android.content.extra.IS_SENSITIVE", true)
            }
            requireNotNull(host.getSystemService(ClipboardManager::class.java)).setPrimaryClip(content)
        }
        notice(if (result.isSuccess) copied else L("Kopieren fehlgeschlagen", "Could not copy"))
    }

    private fun open(builder: AlertDialog.Builder, onDismiss: () -> Unit = {}): AlertDialog? {
        if (!canPresent()) return null
        hideDialog()
        dialog = builder.create().also { next ->
            next.window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
            next.setOnDismissListener {
                if (dialog === next) dialog = null
                onDismiss()
            }
            next.show()
        }
        return dialog
    }

    private fun <T> runWork(failed: String, operation: (() -> Boolean) -> T, done: (T) -> Unit) {
        if (!canPresent() || work != null) return
        val token = AtomicBoolean(true)
        work = token
        worker.execute {
            val result = runCatching { operation(token::get) }
            main.post {
                if (work !== token) return@post
                work = null
                reader = null
                if (canPresent() && token.get()) result.fold(done) { notice(failed) }
            }
        }
    }

    private fun cancelSignal(signal: CancellationSignal) {
        Thread({ signal.cancel() }, "PouBrowser password import cancel").start()
    }

    private fun hideDialog() {
        dialog?.dismiss()
        dialog = null
    }

    fun cancelIfUnavailable() {
        if (!allowed()) invalidate()
    }

    private fun whenForeground(action: () -> Unit) {
        if (canPresent()) action() else afterResume = action
    }

    fun resumed() {
        foreground = true
        val action = afterResume
        afterResume = null
        if (allowed()) action?.invoke() else {
            clearExportPassphrase(pendingExportAuthorization)
            pendingExportAuthorization = null
        }
    }

    fun paused() {
        foreground = false
        hideDialog()
        cancelWork()
    }

    fun invalidate() {
        hideDialog()
        clearExportPassphrase(pending)
        clearExportPassphrase(pendingExportAuthorization)
        pendingExportAuthorization = null
        pending = null
        exportFile = null
        afterResume = null
        pickerEligible = false
        cancelWork()
    }

    private fun cancelWork() {
        work?.set(false)
        work = null
        reader?.let(::cancelSignal)
        reader = null
    }

    fun close() {
        foreground = false
        invalidate()
        worker.shutdownNow()
    }

    private companion object {
        const val PICK_PASSWORDS = 48
        const val CONFIRM_DEVICE = 49
        const val CREATE_TRANSFER = 50
    }
}
