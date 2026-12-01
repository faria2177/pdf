"""Checks the LaMa inpainting model the app downloads: loads it with the same
session option as the app, inpaints a document-like sample (text on a tinted
table cell and on a photo-like gradient), prints timing and value ranges and
writes before/after pictures for review."""
import sys, time
import numpy as np
import onnxruntime as ort
from PIL import Image, ImageDraw, ImageFont

model = sys.argv[1]
so = ort.SessionOptions()
so.add_session_config_entry("session.disable_quant_qdq", "1")
so.intra_op_num_threads = 4
t = time.time()
sess = ort.InferenceSession(model, so, providers=["CPUExecutionProvider"])
print("load s", round(time.time() - t, 2), [(i.name, i.shape) for i in sess.get_inputs()], [(o.name, o.shape) for o in sess.get_outputs()])

W = H = 512
im = Image.new("RGB", (W, H), (244, 242, 236))
d = ImageDraw.Draw(im)
for y in range(H // 2, H):  # photo-like gradient in the lower half
    for x in range(W):
        im.putpixel((x, y), (int(120 + 100 * x / W), int(150 + 60 * np.sin(x / 40)), int(200 - 80 * y / H)))
d.rectangle([40, 60, 470, 200], fill=(222, 235, 250), outline=(40, 40, 40), width=2)  # tinted table cell
d.line([40, 130, 470, 130], fill=(40, 40, 40), width=2)
f = ImageFont.truetype("/usr/share/fonts/truetype/liberation/LiberationSerif-Bold.ttf", 34)
d.text((60, 75), "Amount 75,250/=", font=f, fill=(20, 20, 20))
d.text((60, 140), "Rental Income", font=f, fill=(20, 20, 20))
d.text((80, 330), "WATERMARK", font=f, fill=(255, 255, 255))
src = np.array(im).astype(np.float32)
mask = np.zeros((H, W), np.float32)
a = (src.mean(axis=2) < 90) | (np.abs(src - 255).sum(axis=2) < 40)
ys, xs = np.nonzero(a)
mask[ys, xs] = 1
# grow the mask 3 px like the app
from scipy.ndimage import binary_dilation  # noqa
mask = binary_dilation(mask > 0, iterations=3).astype(np.float32)
mask[128:134, :] = 0  # keep the table rule (the app erases text, not rules)
img_in = (src / 255.0).transpose(2, 0, 1)[None]
t = time.time()
out = sess.run(None, {"image": img_in.astype(np.float32), "mask": mask[None, None]})[0]
print("run s", round(time.time() - t, 2), "out range", float(out.min()), float(out.max()), out.shape)
res = out[0].transpose(1, 2, 0)
if res.max() <= 1.5:
    res = res * 255
res = np.clip(res, 0, 255).astype(np.uint8)
comp = np.where(mask[..., None] > 0, res, src.astype(np.uint8))
Image.fromarray(np.concatenate([src.astype(np.uint8), comp], axis=1)).save("lama_check.png")
# residual ink inside the cleared text areas (should be ~none)
cell = comp[62:128, 42:468].astype(np.float32).mean(axis=2)
print("dark pixels left in cell", int((cell < 120).sum()))
