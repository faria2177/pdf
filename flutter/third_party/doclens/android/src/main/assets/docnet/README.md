# DocNet model (DocScanner's own)

- `docnet.param` / `docnet.bin`: ncnn format, exported by `tool/docnet/export.py`
  from weights trained by `tool/docnet/train.py` on images made by
  `tool/docnet/make_data.py` (fully synthetic: no real photos, no personal data).
- Input 1×3×160×160 RGB in [0, 1] (photo squashed to a square), output 1×1×80×80
  logits of "document pixel". About 0.13 M parameters.
- Run by `libds_docnet.so` (third_party/doclens/android/src/main/cpp/ds_docnet_jni.cpp).

## ncnn

The inference engine is Tencent ncnn 20241226 (BSD 3-Clause License,
https://github.com/Tencent/ncnn), linked statically. CMake downloads its source
release at build time (pinned by SHA-256) and compiles only the layers and
features DocNet needs (float32 CPU, no Vulkan/int8/bf16/OpenMP).

## Recipe (v0.5.64)

    python3 tool/docnet/make_data.py c.npz 7000 21
    python3 tool/docnet/make_data.py d.npz 7000 22
    python3 tool/docnet/train.py c.npz d.npz --out docnet.pt --epochs 16
    python3 tool/docnet/average.py swa.pt docnet.pt.e1{0,1,2,3,4,5,6}
    python3 tool/docnet/export.py swa.pt third_party/doclens/android/src/main/assets/docnet

Synthetic validation mIoU 0.95; quad IoU on the 12 emulator scenes 0.94 (mean).

## PDF Studio retrain (stack scenes)

Retrained by `.github/workflows/train-docnet.yml` with `flutter/tool/docnet/`
(make_data.py adds pages lying on 2–5 other white pages/forms, STACK_RATE):
c.npz 7000 (seed 21), d.npz 7000 (22), s.npz 6000 (23, STACK_RATE=0.85),
16 epochs, average of epochs 10–16. Held-out mean IoU, old → new:
plain scenes 0.927 → 0.937, white page on white pages 0.835 → 0.939.
