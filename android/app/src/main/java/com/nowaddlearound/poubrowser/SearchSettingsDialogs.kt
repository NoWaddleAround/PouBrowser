package com.nowaddlearound.poubrowser

import android.app.AlertDialog
import android.content.Context
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.view.View
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView

internal class SearchSettingsDialogs(private val context: Context, private val settings: SearchSettings,
    private val isPrivate: Boolean, private val active: () -> Boolean) {
    fun choose() {
        if (!active()) return
        val engines = settings.entries
        AlertDialog.Builder(context)
            .setTitle(L("Standard-Suchmaschine", "Default search engine"))
            .setSingleChoiceItems(engines.map { it.name }.toTypedArray(), engines.indexOfFirst { it.id == settings.selected.id }) { dialog, which ->
                if (active()) settings.select(engines[which].id)
                dialog.dismiss()
            }
            .setNeutralButton(L("Verwalten …", "Manage …")) { _, _ -> manage() }
            .setNegativeButton(L("Abbrechen", "Cancel"), null)
            .showProtected()
    }

    private fun manage() {
        if (!active()) return
        val engines = settings.entries.mapNotNull { it.custom }
        val labels = listOf(L("Suchmaschine hinzufügen …", "Add Search Engine …")) + engines.map {
            if (it.keyword.isEmpty()) it.name else "${it.name} (@${it.keyword})"
        }
        AlertDialog.Builder(context)
            .setTitle(L("Eigene Suchmaschinen", "Custom Search Engines"))
            .setItems(labels.toTypedArray()) { _, which -> edit(engines.getOrNull(which - 1)) }
            .setNegativeButton(L("Zurück", "Back")) { _, _ -> choose() }
            .showProtected()
    }

    private fun edit(original: SearchEngineDraft?) {
        if (!active()) return
        val draft = original ?: SearchEngineDraft(name = "", keyword = "", template = "")
        fun current() = active() && settings.entries.firstOrNull { it.custom?.id == draft.id }?.custom == original
        val form = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(context.dp(24), context.dp(14), context.dp(24), context.dp(12))
        }
        fun field(title: String, value: String, example: String? = null, variation: Int = 0): EditText {
            val input = EditText(context).apply {
                id = View.generateViewId()
                hint = example
                setSingleLine(true)
                inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS or variation
                imeOptions = EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
                importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
                setText(value)
            }
            form.addView(context.label(title, 14f).apply { labelFor = input.id })
            form.addView(input)
            return input
        }
        val name = field(L("Name", "Name"), draft.name)
        val keyword = field(L("Kürzel (optional)", "Shortcut (optional)"), draft.keyword, "wiki")
        val template = field(L("Suchadresse", "Search URL"), draft.template, "https://example.com/search?q=%s", InputType.TYPE_TEXT_VARIATION_URI)
        form.addView(context.label(L("Setze %s an die Stelle des Suchbegriffs. Ein Kürzel wie @wiki Suche verwendet diese Suchmaschine einmalig.",
            "Put %s where the search term goes. A shortcut like @wiki query uses this engine once."), 14f))
        val preview = context.label("", 14f)
        form.addView(preview)
        fun entered() = draft.copy(name = name.text.toString(), keyword = keyword.text.toString(), template = template.text.toString())
        val builder = AlertDialog.Builder(context)
            .setTitle(if (original == null) L("Suchmaschine hinzufügen", "Add Search Engine") else L("Suchmaschine bearbeiten", "Edit Search Engine"))
            .setView(ScrollView(context).apply { addView(form) })
            .setNegativeButton(L("Abbrechen", "Cancel")) { _, _ -> manage() }
            .setPositiveButton(L("Speichern", "Save"), null)
        if (original != null) builder.setNeutralButton(L("Entfernen", "Remove")) { _, _ ->
            if (current() && settings.remove(original.id)) choose()
        }
        val dialog = builder.showProtected()
        val save = dialog.getButton(AlertDialog.BUTTON_POSITIVE)
        save.setOnClickListener {
            if (current() && settings.save(entered())) {
                dialog.dismiss()
                choose()
            }
        }
        fun update() {
            val candidate = if (current()) settings.candidate(entered()) else null
            val url = candidate?.url(L("Beispiel", "example"))
            save.isEnabled = url != null
            preview.text = when {
                url != null -> L("Zielvorschau\n$url", "Destination preview\n$url")
                name.text.isBlank() || template.text.isBlank() -> ""
                else -> L("Prüfe die HTTPS-Adresse mit genau einem %s sowie Name und Kürzel. Beide müssen eindeutig sein.",
                    "Check the HTTPS address for exactly one %s and use a unique name and shortcut.")
            }
        }
        for (input in listOf(name, keyword, template)) input.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(text: CharSequence?, start: Int, count: Int, after: Int) = Unit
            override fun onTextChanged(text: CharSequence?, start: Int, before: Int, count: Int) = Unit
            override fun afterTextChanged(text: Editable?) = update()
        })
        update()
    }

    private fun AlertDialog.Builder.showProtected(): AlertDialog = create().apply {
        if (isPrivate) window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        show()
    }
}
