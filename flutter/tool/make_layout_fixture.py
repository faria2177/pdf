#!/usr/bin/env python3
"""PDF -> layout JSON in the same shape PdfBoxChannel.layout() returns on
the phone, for host-side tests of the exact-layout Word/Excel converter.

  python3 tool/make_layout_fixture.py in.pdf out.json
"""
import base64, io, json, sys
import pdfplumber

# --anonymize x0,y0,x1,y1;... : letters/digits of characters whose baseline
# falls inside one of these boxes are replaced (widths kept, so the layout is
# identical), and every image becomes a plain grey JPEG of the same size.
# Use it before committing a fixture made from a real document.
ANON = []


def _anon_text(t):
    if t.isdigit():
        return '7'
    if t.isalpha():
        return 'X' if t.isupper() else 'x'
    return t


def _grey_jpeg(w, h):
    from PIL import Image
    buf = io.BytesIO()
    Image.new('RGB', (int(w), int(h)), (180, 186, 196)).save(buf, 'JPEG', quality=70)
    return buf.getvalue()

def main(src, dst):
    pages = []
    with pdfplumber.open(src) as pdf:
        for p in pdf.pages:
            H = float(p.height)
            chars = []
            for c in p.chars:
                base = H - c['matrix'][5]
                text = c['text']
                if any(x0 <= c['x0'] <= x1 and y0 <= base <= y1 for x0, y0, x1, y1 in ANON):
                    text = _anon_text(text)
                chars.append([round(c['x0'], 2), round(base, 2), round(c['x1'] - c['x0'], 2),
                              round(c['size'], 2), c['fontname'], text])
            segs = []
            for l in p.lines:
                segs.append([round(l['x0'], 2), round(l['top'], 2), round(l['x1'], 2), round(l['bottom'], 2)])
            for r in p.rects:
                x0, t, x1, b = r['x0'], r['top'], r['x1'], r['bottom']
                if r.get('stroke'):
                    segs += [[x0, t, x1, t], [x0, b, x1, b], [x0, t, x0, b], [x1, t, x1, b]]
                elif r.get('fill') and (b - t < 2.5 or x1 - x0 < 2.5):
                    segs.append([x0, (t + b) / 2, x1, (t + b) / 2] if b - t < 2.5 else [(x0 + x1) / 2, t, (x0 + x1) / 2, b])
            images = []
            for im in p.images:
                data = im['stream'].get_rawdata()
                if ANON:
                    data = _grey_jpeg(*im['srcsize'])
                images.append({'x': round(im['x0'], 2), 'y': round(im['top'], 2),
                               'w': round(im['x1'] - im['x0'], 2), 'h': round(im['bottom'] - im['top'], 2),
                               'pw': im['srcsize'][0], 'ph': im['srcsize'][1],
                               'ext': 'jpg', 'data': base64.b64encode(data).decode()})
            pages.append({'w': float(p.width), 'h': H, 'chars': chars, 'segs': segs, 'images': images})
    json.dump({'pages': pages}, open(dst, 'w'))

if __name__ == '__main__':
    args = sys.argv[1:]
    if '--anonymize' in args:
        i = args.index('--anonymize')
        ANON = [tuple(float(v) for v in box.split(',')) for box in args[i + 1].split(';')]
        del args[i:i + 2]
    main(args[0], args[1])
