package com.faria2177.pdf_studio

import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDResources
import com.tom_roush.pdfbox.pdmodel.font.PDType0Font
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDButton
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDCheckBox
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDChoice
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDField
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDRadioButton
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDSignatureField
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDTextField
import java.io.File
import java.io.FileInputStream

/**
 * Fillable PDF forms (AcroForm): lists the fields and writes values back,
 * optionally flattening them into the page.
 */
object FormFiller {

    /** [{name, label, type, value, options, multiline, readOnly, page, maxLen}] */
    fun fields(doc: PDDocument): List<Map<String, Any?>> {
        val acro = doc.documentCatalog.acroForm ?: return emptyList()
        val out = ArrayList<Map<String, Any?>>()
        for (f in acro.fieldTree) {
            val type = typeOf(f) ?: continue
            val page = pageOf(doc, f)
            val options: List<String> = when (f) {
                is PDChoice -> f.optionsDisplayValues.ifEmpty { f.optionsExportValues }
                is PDRadioButton -> f.exportValues.ifEmpty { f.onValues.toList() }
                else -> emptyList()
            }
            val value: String = when (f) {
                is PDCheckBox -> f.isChecked.toString()
                is PDRadioButton -> f.value ?: ""
                is PDChoice -> f.value.firstOrNull() ?: ""
                else -> f.valueAsString ?: ""
            }
            out.add(mapOf(
                "name" to f.fullyQualifiedName,
                "label" to (f.alternateFieldName?.takeIf { it.isNotBlank() } ?: f.partialName ?: f.fullyQualifiedName),
                "type" to type,
                "value" to value,
                "options" to options,
                "multiline" to ((f as? PDTextField)?.isMultiline ?: false),
                "readOnly" to f.isReadOnly,
                "page" to page,
                "maxLen" to ((f as? PDTextField)?.maxLen ?: -1),
            ))
        }
        return out
    }

    private fun typeOf(f: PDField): String? = when (f) {
        is PDTextField -> "text"
        is PDCheckBox -> "check"
        is PDRadioButton -> "radio"
        is PDChoice -> "choice"
        is PDSignatureField -> null
        is PDButton -> null // push buttons
        else -> null
    }

    private fun pageOf(doc: PDDocument, f: PDField): Int {
        val w = f.widgets.firstOrNull() ?: return 0
        w.page?.let { p -> doc.pages.indexOf(p).let { if (it >= 0) return it } }
        for ((i, p) in doc.pages.withIndex()) {
            if (p.annotations.any { it.cosObject == w.cosObject }) return i
        }
        return 0
    }

    /** Writes [values] (field name -> value). Returns names that couldn't be set. */
    fun fill(doc: PDDocument, values: Map<String, String>, flatten: Boolean, unicodeFont: File?): List<String> {
        val acro = doc.documentCatalog.acroForm ?: return values.keys.toList()
        acro.setNeedAppearances(false)
        var fontName: String? = null
        fun unicode(): String? {
            fontName?.let { return it }
            val file = unicodeFont ?: return null
            val font: PDType0Font = FileInputStream(file).use { PDType0Font.load(doc, it, false) }
            val res = acro.defaultResources ?: PDResources().also { acro.defaultResources = it }
            val n = res.add(font).name
            fontName = n
            return n
        }
        val failed = ArrayList<String>()
        for ((name, v) in values) {
            val f = acro.getField(name)
            if (f == null) {
                failed.add(name)
                continue
            }
            try {
                when (f) {
                    is PDCheckBox -> if (v == "true") f.check() else f.unCheck()
                    is PDRadioButton -> if (v.isNotEmpty()) f.setValue(v)
                    is PDChoice -> f.setValue(v)
                    is PDTextField -> try {
                        f.setValue(v)
                    } catch (e: Exception) {
                        // The form's font has no glyphs for this text (e.g. Bangla): use a Unicode font.
                        val fn = unicode() ?: throw e
                        val size = Regex("""([\d.]+)\s+Tf""").find(f.defaultAppearance ?: "")?.groupValues?.get(1) ?: "0"
                        f.defaultAppearance = "/$fn $size Tf 0 g"
                        f.setValue(v)
                    }
                    else -> f.setValue(v)
                }
            } catch (e: Exception) {
                failed.add(name)
            }
        }
        if (flatten) {
            try {
                acro.refreshAppearances()
            } catch (_: Exception) {}
            acro.flatten()
        }
        return failed
    }

    /** A system font that covers Bangla (and Latin), if the phone has one. */
    fun systemUnicodeFont(): File? {
        val dir = File("/system/fonts")
        val names = listOf(
            "NotoSansBengali-Regular.ttf", "NotoSansBengaliUI-Regular.ttf",
            "NotoSerifBengali-Regular.ttf", "Lohit-Bengali.ttf",
        )
        for (n in names) File(dir, n).takeIf { it.exists() }?.let { return it }
        return dir.listFiles()?.firstOrNull { it.name.contains("Bengali", true) && it.name.endsWith(".ttf", true) }
    }
}
