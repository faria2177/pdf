package com.faria2177.pdf_studio

import android.graphics.Bitmap
import android.graphics.Path
import android.graphics.PointF
import com.tom_roush.pdfbox.contentstream.PDFGraphicsStreamEngine
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.graphics.image.PDImage
import com.tom_roush.pdfbox.pdmodel.graphics.image.PDImageXObject
import com.tom_roush.pdfbox.text.PDFTextStripper
import com.tom_roush.pdfbox.text.TextPosition
import java.io.File
import java.io.FileOutputStream
import java.util.IdentityHashMap
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * Everything the exact-layout Word/Excel converter needs from a PDF page,
 * in top-left page coordinates (points):
 *
 *  - chars:  [x, baseline, width, fontSize, fontName, text, flags(1 bold, 2 italic)]
 *  - segs:   [x0, y0, x1, y1] horizontal / vertical ruling lines (table
 *            borders, underlines), including hairline filled rectangles
 *  - images: {x, y, w, h, pw, ph, ext, file} placed images, saved to [outDir]
 *
 * The layout analysis itself runs in Dart (lib/convert/), so it can be
 * tested on the host with fixtures made by tool/make_layout_fixture.py.
 */
internal class LayoutExtractor(private val doc: PDDocument, private val outDir: File) {

    fun pages(from: Int, to: Int): List<Map<String, Any>> {
        outDir.mkdirs()
        val out = ArrayList<Map<String, Any>>()
        for (n in from..to) {
            val page = doc.getPage(n - 1)
            val box = page.cropBox
            val rotated = page.rotation % 180 != 0
            val w = (if (rotated) box.height else box.width).toDouble()
            val h = (if (rotated) box.width else box.height).toDouble()
            val chars = textOf(n)
            val graphics = Graphics(page, box.lowerLeftX, box.upperRightY, n)
            if (page.rotation % 360 == 0) {
                try { graphics.processPage(page) } catch (_: Exception) { /* text still converts */ }
            }
            out.add(mapOf(
                "w" to w, "h" to h,
                "chars" to chars,
                "segs" to graphics.segs,
                "images" to graphics.images,
            ))
        }
        return out
    }

    private fun textOf(pageNumber: Int): List<List<Any>> {
        val chars = ArrayList<List<Any>>()
        val stripper = object : PDFTextStripper() {
            override fun processTextPosition(text: TextPosition) {
                val t = text.unicode ?: return
                if (t.isEmpty()) return
                val font = text.font
                var flags = 0
                val fd = font?.fontDescriptor
                if (fd != null) {
                    if (fd.isForceBold || fd.fontWeight >= 600f) flags = flags or 1
                    if (fd.isItalic || abs(fd.italicAngle) > 4f) flags = flags or 2
                }
                chars.add(listOf(
                    text.xDirAdj.toDouble(), text.yDirAdj.toDouble(), text.widthDirAdj.toDouble(),
                    text.fontSizeInPt.toDouble(), font?.name ?: "", t, flags,
                ))
            }
        }
        stripper.sortByPosition = false
        stripper.startPage = pageNumber
        stripper.endPage = pageNumber
        stripper.getText(doc)
        return chars
    }

    private inner class Graphics(page: PDPage, private val left: Float, private val top: Float, private val pageNo: Int) :
        PDFGraphicsStreamEngine(page) {
        val segs = ArrayList<List<Double>>()
        val images = ArrayList<Map<String, Any>>()
        private val saved = IdentityHashMap<Any, Triple<String, Int, Int>>()
        private val path = ArrayList<Pair<PointF, PointF>>()
        private var start: PointF? = null
        private var current = PointF()

        private fun X(x: Float) = (x - left).toDouble()
        private fun Y(y: Float) = (top - y).toDouble()

        override fun appendRectangle(p0: PointF, p1: PointF, p2: PointF, p3: PointF) {
            path.add(PointF(p0.x, p0.y) to PointF(p1.x, p1.y))
            path.add(PointF(p1.x, p1.y) to PointF(p2.x, p2.y))
            path.add(PointF(p2.x, p2.y) to PointF(p3.x, p3.y))
            path.add(PointF(p3.x, p3.y) to PointF(p0.x, p0.y))
            current = PointF(p0.x, p0.y)
        }

        override fun drawImage(pdImage: PDImage) {
            val m = graphicsState.currentTransformationMatrix
            val x = m.translateX; val y = m.translateY
            val w = m.scalingFactorX; val h = m.scalingFactorY
            if (w < 2f || h < 2f) return
            val file = try { save(pdImage) } catch (_: Throwable) { null } ?: return
            images.add(mapOf(
                "x" to X(x), "y" to Y(y + h), "w" to w.toDouble(), "h" to h.toDouble(),
                "pw" to file.second, "ph" to file.third,
                "ext" to (if (file.first.endsWith(".png")) "png" else "jpg"),
                "file" to file.first,
            ))
        }

        private fun save(img: PDImage): Triple<String, Int, Int>? {
            saved[img.cosObject]?.let { return it }
            val name = "p${pageNo}_${images.size}_${System.nanoTime()}"
            val result: Triple<String, Int, Int>
            if (img is PDImageXObject && img.suffix == "jpg") {
                val f = File(outDir, "$name.jpg")
                img.createInputStream(listOf(COSName.DCT_DECODE.name)).use { input ->
                    FileOutputStream(f).use { input.copyTo(it) }
                }
                result = Triple(f.absolutePath, img.width, img.height)
            } else {
                val bmp: Bitmap = img.image ?: return null
                val f = File(outDir, "$name.png")
                FileOutputStream(f).use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
                result = Triple(f.absolutePath, bmp.width, bmp.height)
                bmp.recycle()
            }
            saved[img.cosObject] = result
            return result
        }

        override fun clip(windingRule: Path.FillType) {}

        override fun moveTo(x: Float, y: Float) {
            current = PointF(x, y); start = PointF(x, y)
        }

        override fun lineTo(x: Float, y: Float) {
            path.add(PointF(current.x, current.y) to PointF(x, y))
            current = PointF(x, y)
        }

        override fun curveTo(x1: Float, y1: Float, x2: Float, y2: Float, x3: Float, y3: Float) {
            current = PointF(x3, y3)
        }

        override fun getCurrentPoint(): PointF = current

        override fun closePath() {
            val s = start ?: return
            path.add(PointF(current.x, current.y) to PointF(s.x, s.y))
            current = PointF(s.x, s.y)
        }

        override fun endPath() { path.clear() }

        override fun strokePath() {
            for ((a, b) in path) addSeg(a, b)
            path.clear()
        }

        override fun fillPath(windingRule: Path.FillType) {
            // Thin filled rectangles are drawn lines (table borders, rules).
            if (path.size == 4) {
                val xs = path.flatMap { listOf(it.first.x, it.second.x) }
                val ys = path.flatMap { listOf(it.first.y, it.second.y) }
                val x0 = xs.min(); val x1 = xs.max(); val y0 = ys.min(); val y1 = ys.max()
                if (y1 - y0 < 2.5f && x1 - x0 > 3f) {
                    val y = (y0 + y1) / 2
                    addSeg(PointF(x0, y), PointF(x1, y))
                } else if (x1 - x0 < 2.5f && y1 - y0 > 3f) {
                    val x = (x0 + x1) / 2
                    addSeg(PointF(x, y0), PointF(x, y1))
                }
            }
            path.clear()
        }

        override fun fillAndStrokePath(windingRule: Path.FillType) = strokePath()

        override fun shadingFill(shadingName: COSName) {}

        private fun addSeg(a: PointF, b: PointF) {
            val horizontal = abs(a.y - b.y) < 1.5f && abs(a.x - b.x) > 2f
            val vertical = abs(a.x - b.x) < 1.5f && abs(a.y - b.y) > 2f
            if (!horizontal && !vertical) return
            segs.add(listOf(
                X(min(a.x, b.x)), Y(max(a.y, b.y)), X(max(a.x, b.x)), Y(min(a.y, b.y)),
            ))
        }
    }
}
