"""Mean mask IoU of an ncnn DocNet on a make_data.py set.

    python3 tool/docnet/evaluate.py MODEL_DIR val.npz [val2.npz ...]
"""
import sys

import ncnn
import numpy as np


def main():
    d = sys.argv[1].rstrip('/') + '/'
    net = ncnn.Net()
    net.opt.use_vulkan_compute = False
    net.load_param(d + 'docnet.param')
    net.load_model(d + 'docnet.bin')
    for path in sys.argv[2:]:
        data = np.load(path)
        ious = []
        for x, y in zip(data['x'], data['y']):
            m = ncnn.Mat.from_pixels(np.ascontiguousarray(x), ncnn.Mat.PixelType.PIXEL_RGB, 160, 160)
            m.substract_mean_normalize([], [1 / 255., 1 / 255., 1 / 255.])
            ex = net.create_extractor()
            ex.input('in0', m)
            _, out = ex.extract('out0')
            p = np.array(out).reshape(80, 80) > 0
            t = y > 0
            u = (p | t).sum()
            ious.append((p & t).sum() / u if u else 1.0)
        print(f'{path}: mean IoU {np.mean(ious):.4f}  (<0.8: {np.mean(np.array(ious) < .8):.3f})')


if __name__ == '__main__':
    main()
